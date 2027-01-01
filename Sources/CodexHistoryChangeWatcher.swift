import Darwin
import Foundation

/// Owned by the monitor's serial queue. Observe SQLite writes without opening
/// a second database connection or polling faster when Codex is idle.
final class CodexHistoryChangeWatcher {
    private static let invalidated = UInt32(NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE)
    static let coalescingInterval: TimeInterval = 0.25
    private var lastChangeWake = -TimeInterval.infinity

    private let descriptor: Int32
    private let paths: [String]
    private var watches: [String: Int32] = [:]
    private var events: [kevent]

    init?(home: URL) {
        let descriptor = kqueue()
        guard descriptor >= 0 else { return nil }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        self.descriptor = descriptor
        // A directory watch also notices a WAL being created or replaced.
        paths = [home.path] + ["state_5.sqlite", "state_5.sqlite-wal", "thread_history_1.sqlite", "thread_history_1.sqlite-wal"]
            .map { home.appendingPathComponent($0).path }
        events = Array(repeating: kevent(), count: paths.count)
    }

    deinit {
        watches.values.forEach { _ = Darwin.close($0) }
        Darwin.close(descriptor)
    }

    func synchronizeWatches() {
        for path in paths where watches[path] == nil {
            let fd = open(path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == getuid(),
                  (info.st_mode & S_IFMT) == (path == paths[0] ? S_IFDIR : S_IFREG) else {
                Darwin.close(fd)
                continue
            }
            var change = kevent(ident: UInt(fd), filter: Int16(EVFILT_VNODE), flags: UInt16(EV_ADD | EV_CLEAR),
                                fflags: UInt32(NOTE_WRITE | NOTE_EXTEND) | Self.invalidated, data: 0, udata: nil)
            if kevent(descriptor, &change, 1, nil, 0, nil) == 0 { watches[path] = fd }
            else { Darwin.close(fd) }
        }
    }

    /// Returns true for a change and false on the safety poll deadline.
    @discardableResult func wait(upTo interval: TimeInterval) -> Bool {
        guard interval > 0 else { return false }
        let deadline = ProcessInfo.processInfo.systemUptime + interval
        let count = receive(upTo: interval)
        if count < 0 {
            Thread.sleep(forTimeInterval: max(0, deadline - ProcessInfo.processInfo.systemUptime))
            return false
        }
        guard count > 0 else { return false }
        // A single write after a quiet period should not wait a full polling
        // interval. Still let SQLite finish its burst and rate-limit busy logs.
        let now = ProcessInfo.processInfo.systemUptime
        let wake = max(now + 0.025, lastChangeWake + Self.coalescingInterval)
        let delay = min(wake, deadline) - now
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        _ = receive(upTo: 0)
        lastChangeWake = ProcessInfo.processInfo.systemUptime
        return true
    }

    private func receive(upTo interval: TimeInterval) -> Int32 {
        let seconds = Int(interval)
        var timeout = timespec(tv_sec: seconds, tv_nsec: Int((interval - Double(seconds)) * 1_000_000_000))
        let capacity = Int32(events.count)
        let count = kevent(descriptor, nil, 0, &events, capacity, &timeout)
        if count > 0 {
            for event in events.prefix(Int(count)) where event.fflags & Self.invalidated != 0 {
                if let path = watches.first(where: { UInt($0.value) == event.ident })?.key,
                   let fd = watches.removeValue(forKey: path) { Darwin.close(fd) }
            }
        }
        return count
    }
}
