import Foundation
import Darwin

/// Recover lifecycle metadata when Codex's saved projection offset no longer fits
/// its rollout file. Owned by the history monitor's serial queue.
final class CodexRolloutActivity {
    struct Turn {
        let id: String
        let status: String
        let started: TimeInterval
        let completed: TimeInterval?
        var startedByComposer = false
    }

    struct Snapshot {
        let turns: [Turn]
        let updatedAt: TimeInterval
    }

    private struct Cursor {
        let device: dev_t
        let inode: ino_t
        var fileSize: Int64
        var nextLine: Int64
        var modified: TimeInterval
        var turns: [Turn] = []
        var verifiedDesktopThread: String?
    }

    private struct Session: Decodable {
        let type: String
        let payload: Metadata
        struct Metadata: Decodable {
            let id: String
            let originator: String
            let source: String
        }
    }

    private struct Event: Decodable {
        let type: String
        let payload: Payload

        struct Payload: Decodable {
            let type: String
            let turn_id: String
            let started_at: TimeInterval
            let completed_at: TimeInterval?
            let turn_attribution: Attribution?

            struct Attribution: Decodable {
                let turn_trigger: String
                let root_turn_id: String?
                let parent_turn_id: String?
            }
        }

        var turn: Turn? {
            guard type == "event_msg", UUID(uuidString: payload.turn_id) != nil, payload.started_at > 0 else { return nil }
            switch payload.type {
            case "task_started":
                let attribution = payload.turn_attribution
                let composer = attribution?.turn_trigger == "composer"
                    && attribution?.root_turn_id == payload.turn_id && attribution?.parent_turn_id == nil
                return Turn(id: payload.turn_id, status: "inProgress", started: payload.started_at,
                            completed: nil, startedByComposer: composer)
            case "task_complete", "turn_aborted":
                guard let ended = payload.completed_at, ended >= payload.started_at else { return nil }
                let status = payload.type == "task_complete" ? "completed" : "interrupted"
                return Turn(id: payload.turn_id, status: status, started: payload.started_at, completed: ended)
            default:
                return nil
            }
        }
    }

    private static let limit = 8 * 1024 * 1024
    private static let markers = ["task_started", "task_complete", "turn_aborted"].map {
        Data("\"type\":\"event_msg\",\"payload\":{\"type\":\"\($0)\"".utf8)
    }
    private let decoder = JSONDecoder()
    private var cursors: [String: Cursor] = [:]

    func read(path: String, home: URL, projectedOffset: Int64, desktopThreadID: String? = nil,
              budget: inout Int) -> Snapshot? {
        guard path.hasPrefix("/") else { return nil }
        let sessions = home.resolvingSymlinksInPath().appendingPathComponent("sessions").path + "/"
        let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(sessions), file.pathExtension == "jsonl" else { return nil }
        let fd = Darwin.open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
              desktopThreadID != nil || projectedOffset > info.st_size else {
            cursors.removeValue(forKey: path)
            return nil
        }
        let updated = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        let size = info.st_size
        var cursor = cursors[path] ?? Cursor(device: info.st_dev, inode: info.st_ino, fileSize: -1,
                                             nextLine: -1, modified: updated)
        if cursor.device != info.st_dev || cursor.inode != info.st_ino || size < cursor.fileSize
            || (size == cursor.fileSize && cursor.modified != updated) {
            cursor = Cursor(device: info.st_dev, inode: info.st_ino, fileSize: -1, nextLine: -1, modified: updated)
        }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        if let desktopThreadID, cursor.verifiedDesktopThread != desktopThreadID {
            // The state DB maps IDs to files, but require the file to identify
            // the same desktop chat before trusting a resumed old-account turn.
            let headerLimit = 64 * 1024
            guard let prefix = try? stream.read(upToCount: headerLimit),
                  let end = prefix.firstIndex(of: 10),
                  let session = try? decoder.decode(Session.self, from: Data(prefix[..<end])),
                  session.type == "session_meta", session.payload.id == desktopThreadID,
                  session.payload.originator == "Codex Desktop", session.payload.source == "vscode" else { return nil }
            cursor.verifiedDesktopThread = desktopThreadID
        }
        if cursor.fileSize == size { return Snapshot(turns: cursor.turns, updatedAt: updated) }

        let lowerBound = max(0, size - Int64(Self.limit))
        let start = max(lowerBound, cursor.nextLine)
        let count = Int(size - start)
        guard count <= budget else { return nil }
        budget -= count
        if start != cursor.nextLine { cursor.turns.removeAll() }
        // Read only the changed suffix. An incomplete last line belongs to the
        // following poll; a partial first line cannot contain a trusted marker.
        do {
            try stream.seek(toOffset: UInt64(start))
            let bytes = try stream.read(upToCount: count) ?? Data()
            guard bytes.count == count else { return nil }
            var after = stat()
            guard fstat(fd, &after) == 0, after.st_size >= size else { return nil }
            let first = (start > 0 && start != cursor.nextLine)
                ? bytes.firstIndex(of: 10).map { $0 + 1 } ?? bytes.endIndex : bytes.startIndex
            if let last = bytes.lastIndex(of: 10), first <= last {
                for line in bytes[first...last].split(separator: 10) {
                    let header = line.prefix(256)
                    guard Self.markers.contains(where: { header.range(of: $0) != nil }),
                          var turn = (try? decoder.decode(Event.self, from: Data(line)))?.turn else { continue }
                    if let index = cursor.turns.firstIndex(where: { $0.id == turn.id }) {
                        // A replayed start, or completion following an abort, cannot reopen the turn.
                        guard cursor.turns[index].status == "inProgress" else { continue }
                        turn.startedByComposer = turn.startedByComposer || cursor.turns[index].startedByComposer
                        cursor.turns[index] = turn
                    } else { cursor.turns.append(turn) }
                    if cursor.turns.count > 8 { cursor.turns.removeFirst() }
                }
                cursor.nextLine = start + Int64(last + 1)
            } else { cursor.nextLine = start == 0 || start == cursor.nextLine ? start : -1 }
            cursor.fileSize = size
            cursor.modified = updated
            if cursors.count >= 8, cursors[path] == nil,
               let oldest = cursors.min(by: { $0.value.modified < $1.value.modified })?.key {
                cursors.removeValue(forKey: oldest)
            }
            cursors[path] = cursor
            return Snapshot(turns: cursor.turns, updatedAt: updated)
        } catch { return nil }
    }
}
