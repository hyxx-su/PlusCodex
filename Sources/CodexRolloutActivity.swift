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
        var hasRootUserStart = false
    }

    struct Snapshot {
        let turns: [Turn]
        let updatedAt: TimeInterval
        var deferred = false
    }

    private struct ScanPosition {
        var scannedTo: Int64
        var lineStart: Int64
        var markerOffset: Int64 = 0
        var markerPrefix = Data()
        var turns: [Turn] = []
    }

    private struct Cursor {
        let device: dev_t
        let inode: ino_t
        var fileSize: Int64
        var modified: TimeInterval
        var live: ScanPosition
        var startedInTail: Bool
        var replay: ScanPosition?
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
        let timestamp: String?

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

                func isRootUserStart(for turnID: String) -> Bool {
                    root_turn_id == turnID && parent_turn_id == nil
                        && ["composer", "resume_interrupted_task", "send_user_message_async_question"].contains(turn_trigger)
                }
            }
        }

        var turn: Turn? {
            guard type == "event_msg", UUID(uuidString: payload.turn_id) != nil, payload.started_at > 0 else { return nil }
            switch payload.type {
            case "task_started":
                return Turn(id: payload.turn_id, status: "inProgress", started: payload.started_at,
                            completed: nil, hasRootUserStart: payload.turn_attribution?.isRootUserStart(for: payload.turn_id) == true)
            case "task_complete", "turn_aborted":
                // Interrupted turns can carry their end time only on the enclosing event.
                var end = payload.completed_at
                if end == nil, payload.type == "turn_aborted", let timestamp {
                    let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp))
                        ?? (try? Date.ISO8601FormatStyle().parse(timestamp))
                    end = date?.timeIntervalSince1970
                }
                guard let ended = end, ended >= payload.started_at else { return nil }
                let status = payload.type == "task_complete" ? "completed" : "interrupted"
                return Turn(id: payload.turn_id, status: status, started: payload.started_at, completed: ended)
            default:
                return nil
            }
        }
    }

    private static let limit = 8 * 1024 * 1024
    private static let blockSize = 64 * 1024
    private static let eventPrefix: StaticString = #""type":"event_msg","payload":{"type":""#
    private let decoder = JSONDecoder()
    private var cursors: [String: Cursor] = [:]
    // A poll can exhaust its budget before a newly discovered chat has a visible turn.
    var deferredHistoryIDs: Set<String> = []
    var staleHistoryProbeOffset = 0

    func hasCursor(for path: String) -> Bool { cursors[path] != nil }

    func read(path: String, home: URL, projectedOffset: Int64, desktopThreadID: String? = nil,
              budget: inout Int) -> Snapshot? {
        guard path.hasPrefix("/") else { return nil }
        // Most SQL projections already cover their files. No contents or
        // cached state are used on this fast path. Recheck the opened file
        // below whenever recovery is actually needed.
        if desktopThreadID == nil && !hasCursor(for: path) {
            guard projectedOffset > 0 else { return nil }
            var projectedFile = stat()
            if path.hasPrefix(home.path + "/sessions/"), lstat(path, &projectedFile) == 0,
               (projectedFile.st_mode & S_IFMT) == S_IFREG, projectedFile.st_size >= projectedOffset {
                return nil
            }
        }
        let sessions = home.resolvingSymlinksInPath().appendingPathComponent("sessions").path + "/"
        let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(sessions), file.pathExtension == "jsonl" else { return nil }
        let fd = Darwin.open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
              desktopThreadID != nil || projectedOffset > info.st_size || cursors[path] != nil else {
            return nil
        }
        let size = info.st_size
        let updated = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        var cursor: Cursor
        if let saved = cursors[path], saved.device == info.st_dev, saved.inode == info.st_ino,
           size >= saved.fileSize,
           (size == saved.fileSize ? updated == saved.modified : Self.markerStillMatches(saved, fd: fd)) {
            cursor = saved
        } else {
            cursors.removeValue(forKey: path)
            guard desktopThreadID != nil || projectedOffset > size else { return nil }
            let from = max(0, size - Int64(Self.limit))
            // A line beginning exactly at the tail boundary is complete.
            let aligned = from == 0 || Self.bytes(fd, at: from - 1, count: 1)?.first == 10
            cursor = Cursor(device: info.st_dev, inode: info.st_ino, fileSize: -1,
                            modified: updated, live: ScanPosition(scannedTo: from, lineStart: aligned ? from : -1),
                            startedInTail: from > 0)
        }
        if let desktopThreadID, cursor.verifiedDesktopThread != desktopThreadID {
            guard verifiesDesktop(fd, size: size, id: desktopThreadID) else { return nil }
            cursor.verifiedDesktopThread = desktopThreadID
        }
        if cursor.fileSize == size && cursor.live.scannedTo == size && cursor.replay == nil {
            return Snapshot(turns: cursor.live.turns, updatedAt: updated)
        }
        let allowance = min(max(0, budget), Self.limit)
        var remaining = allowance
        defer { budget -= allowance - remaining }
        guard advance(fd, to: size, position: &cursor.live, budget: &remaining) else { return nil }
        if cursor.live.scannedTo == size && (cursor.startedInTail || cursor.replay != nil) {
            let latest = cursor.live.turns.last
            let missingStart = latest == nil || (desktopThreadID != nil && latest?.status != "inProgress" && latest?.hasRootUserStart == false)
            if missingStart {
                // Recover a cold start outside the tail with spare budget only.
                // A new event at EOF can resolve the current turn on the next poll.
                var replay = cursor.replay ?? ScanPosition(scannedTo: 0, lineStart: 0)
                guard advance(fd, to: size, position: &replay, budget: &remaining) else { return nil }
                if replay.scannedTo == size {
                    cursor.live = replay
                    cursor.replay = nil
                } else {
                    cursor.replay = replay
                }
            } else {
                cursor.replay = nil
            }
            cursor.startedInTail = false
        }
        var after = stat()
        guard fstat(fd, &after) == 0, after.st_size >= size else { return nil }
        cursor.fileSize = size
        cursor.modified = updated
        // Store lifecycle metadata only. Multiple concurrently active files may need
        // several polls to consume their suffixes under the shared byte budget.
        if cursors.count >= 128, cursors[path] == nil,
           let oldest = cursors.min(by: { $0.value.modified < $1.value.modified })?.key {
            cursors.removeValue(forKey: oldest)
        }
        cursors[path] = cursor
        return Snapshot(turns: cursor.replay == nil ? cursor.live.turns : [], updatedAt: updated,
                        deferred: cursor.replay != nil || cursor.live.scannedTo < size)
    }

    private func verifiesDesktop(_ fd: Int32, size: Int64, id: String) -> Bool {
        let maximum = Int(min(size, 1024 * 1024))
        var count = min(maximum, 4096)
        while count > 0 {
            guard let prefix = Self.bytes(fd, at: 0, count: count) else { return false }
            if let newline = prefix.firstIndex(of: 10) {
                guard let session = try? decoder.decode(Session.self, from: prefix[..<newline]) else { return false }
                return session.type == "session_meta" && session.payload.id == id
                    && session.payload.originator == "Codex Desktop" && session.payload.source == "vscode"
            }
            if count == maximum { break }
            count = min(count * 4, maximum)
        }
        return false
    }

    private static func markerStillMatches(_ cursor: Cursor, fd: Int32) -> Bool {
        let marker = cursor.live.markerPrefix.isEmpty ? cursor.replay : cursor.live
        guard let marker, !marker.markerPrefix.isEmpty else { return true }
        return bytes(fd, at: marker.markerOffset, count: marker.markerPrefix.count) == marker.markerPrefix
    }

    private static func bytes(_ fd: Int32, at offset: Int64, count: Int) -> Data? {
        var bytes = Data(count: count)
        let ok = bytes.withUnsafeMutableBytes { buffer in
            pread(fd, buffer.baseAddress, count, offset) == count
        }
        return ok ? bytes : nil
    }

    private func advance(_ fd: Int32, to size: Int64, position cursor: inout ScanPosition, budget: inout Int) -> Bool {
        let count = min(Int64(budget), size - cursor.scannedTo)
        let end = cursor.scannedTo + count
        budget -= Int(count)
        guard cursor.scannedTo < end else { return true }
        var chunk = [UInt8](repeating: 0, count: Int(min(end - cursor.scannedTo, Int64(Self.blockSize))))
        return chunk.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return false }
            while cursor.scannedTo < end {
                let offset = cursor.scannedTo
                let count = Int(min(end - offset, Int64(buffer.count)))
                guard pread(fd, base, count, offset) == count else { return false }
                var index = 0
                while index < count, let newline = memchr(base + index, 10, count - index) {
                    let stop = base.distance(to: newline)
                    let lineEnd = offset + Int64(stop)
                    let start = cursor.lineStart
                    if start >= 0, start < lineEnd, lineEnd - start <= Int64(Self.limit) {
                        if start >= offset {
                            let line = UnsafeRawBufferPointer(start: base + Int(start - offset), count: Int(lineEnd - start))
                            if Self.isLifecycle(line) { record(Data(line), at: start, cursor: &cursor) }
                        } else {
                            // A line spanning buffers needs only its prefix unless it carries a lifecycle event.
                            let length = Int(lineEnd - start)
                            guard let prefix = Self.bytes(fd, at: start, count: min(length, 256)) else { return false }
                            if prefix.withUnsafeBytes(Self.isLifecycle) {
                                guard let line = Self.bytes(fd, at: start, count: length) else { return false }
                                record(line, at: start, cursor: &cursor)
                            }
                        }
                    }
                    cursor.lineStart = lineEnd + 1
                    index = stop + 1
                }
                cursor.scannedTo += Int64(count)
            }
            return true
        }
    }

    private static func isLifecycle(_ line: UnsafeRawBufferPointer) -> Bool {
        let count = min(line.count, 256)
        let prefix = eventPrefix
        guard let base = line.baseAddress, count > prefix.utf8CodeUnitCount,
              let match = memmem(base, count, prefix.utf8Start, prefix.utf8CodeUnitCount) else { return false }
        let start = UnsafeRawPointer(match) + prefix.utf8CodeUnitCount
        let available = start.distance(to: base + count)
        func matches(_ type: StaticString) -> Bool {
            available >= type.utf8CodeUnitCount && memcmp(start, type.utf8Start, type.utf8CodeUnitCount) == 0
        }
        return matches(#"task_started""#) || matches(#"task_complete""#) || matches(#"turn_aborted""#)
    }

    private func record(_ line: Data, at offset: Int64, cursor: inout ScanPosition) {
        guard var turn = (try? decoder.decode(Event.self, from: line))?.turn else { return }
        if let index = cursor.turns.firstIndex(where: { $0.id == turn.id }) {
            let prior = cursor.turns[index]
            guard prior.status == "inProgress" else { return }
            if prior.started == turn.started {
                turn.hasRootUserStart = turn.hasRootUserStart || prior.hasRootUserStart
            }
            cursor.turns[index] = turn
        } else {
            cursor.turns.append(turn)
            if cursor.turns.count > 8 { cursor.turns.removeFirst() }
        }
        cursor.markerOffset = offset
        // A Data slice may hold the entire JSON line alive in every cached cursor.
        cursor.markerPrefix = line.withUnsafeBytes { Data(bytes: $0.baseAddress!, count: min(256, $0.count)) }
    }
}
