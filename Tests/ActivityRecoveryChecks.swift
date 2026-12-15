import Foundation

/// Run with Tests/ActivityRecoveryFixture.py, never the user's desktop.
@main
struct ActivityRecoveryChecks {
    static func main() {
        guard let home = ProcessInfo.processInfo.environment["CODEX_HOME"],
              URL(fileURLWithPath: home).resolvingSymlinksInPath().lastPathComponent.hasPrefix("pluscodex-activity-recovery.") else {
            fatalError("Run only with the isolated activity recovery fixture")
        }
        let suite = "PlusCodex.ActivityRecovery.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = "00000000-0000-4000-8000-000000000001"
        var sawRunning = false
        var sawCompleted = false
        var removedAfterCompletion = false
        var readIDs = [String]()
        let monitor = ThreadActivityMonitor(defaults: defaults) { rows, connected in
            guard connected else { return }
            if rows.contains(where: { $0.id == id && $0.isRunning && $0.stateConfirmed }) {
                sawRunning = true
            }
            if rows.contains(where: { $0.id == id && !$0.isRunning && $0.unread && $0.stateConfirmed }) {
                precondition(sawRunning, "Recovery must restore the running task before completion")
                sawCompleted = true
            }
            if sawCompleted && rows.isEmpty { removedAfterCompletion = true }
        }
        monitor.onRead = { readIDs.append($0.id) }
        // The IPC subscription query matches both creator columns in the fixture's threads table.
        monitor.selectAccount("recovery@example.invalid",
                              principal: CodexActivityPrincipal(userID: "fixture-user", accountID: "fixture-account"))
        monitor.start()
        let deadline = Date().addingTimeInterval(45)
        while (!removedAfterCompletion || readIDs.isEmpty) && Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }
        precondition(sawRunning && sawCompleted && removedAfterCompletion && readIDs == [id],
                     "Lost initial snapshots must recover running, unread completion and read removal")
        print("PASS: lost initial snapshot recovery, running task, unread completion and read removal")
    }
}
