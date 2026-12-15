import AppKit
import SQLite3

@main
struct CodexHistoryActivityChecks {
    static func main() throws {
        if CommandLine.arguments.contains("--live-history") {
            guard let launch = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")
                .first?.launchDate else { fatalError("Desktop is not running") }
            let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
            guard let principal = try QuotaClient.fetchSnapshot().activityPrincipal else {
                fatalError("Account metadata unavailable")
            }
            let start = Date()
            let rollout = CodexRolloutActivity()
            let now = CommandLine.arguments.firstIndex(of: "--at").flatMap {
                CommandLine.arguments.dropFirst($0 + 1).first.flatMap(Double.init)
            }.map(Date.init(timeIntervalSince1970:)) ?? start
            var snapshot: CodexHistoryActivity.Snapshot?
            for _ in 0..<20 {
                snapshot = try CodexHistoryActivity.read(home: home, desktopLaunchedAt: launch, principal: principal,
                    rollout: rollout, now: now)
            }
            let rows = snapshot!.activities
            print("LIVE: samples=20 meanMs=\(Date().timeIntervalSince(start) * 1000 / 20) running=\(rows.filter { $0.isRunning && $0.stateConfirmed }.count) unconfirmed=\(rows.filter { !$0.stateConfirmed }.count) unread=\(rows.filter(\.unread).count) read=\(snapshot!.readIDs.count)")
            if let index = CommandLine.arguments.firstIndex(of: "--live-history"),
               CommandLine.arguments.indices.contains(index + 1) {
                let title = CommandLine.arguments[index + 1]
                for row in rows where row.title == title {
                    print("LIVE match: status=\(row.latestTurn?.status ?? "unknown") confirmed=\(row.stateConfirmed)")
                }
            }
            return
        }
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("pluscodex-history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        try checkFileChangeWakeups(home: fixture)
        try checkRolloutBlockBoundaries(home: fixture)
        try checkAPIKeyHistory(home: fixture.appendingPathComponent("api-key"))
        let state = fixture.appendingPathComponent("state_5.sqlite")
        let history = fixture.appendingPathComponent("thread_history_1.sqlite")
        let id = "00000000-0000-4000-8000-000000000001"
        let other = "00000000-0000-4000-8000-000000000002"
        let now = Date()
        let seconds = Int(now.timeIntervalSince1970)
        let launch = now.addingTimeInterval(-60)
        let principal = CodexActivityPrincipal(userID: "fixture-user", accountID: "fixture-account")
        try execute(state, """
            CREATE TABLE threads (id TEXT PRIMARY KEY, name TEXT, title TEXT, archived INTEGER,
                source TEXT, history_mode TEXT, updated_at INTEGER, recency_at_ms INTEGER,
                creator_user_id TEXT, creator_account_id TEXT);
            CREATE TABLE thread_read_receipts (thread_id TEXT PRIMARY KEY, first_unread_turn TEXT, last_published_turn TEXT);
            INSERT INTO threads VALUES ('\(id)', 'Fixture', 'Title', 0, 'vscode', 'paginated', \(seconds), \(seconds * 1000), 'fixture-user', 'fixture-account');
            INSERT INTO threads VALUES ('\(other)', 'Subagent', 'Title', 0, '{"subagent":{}}', 'paginated', \(seconds), \(seconds * 1000), 'fixture-user', 'fixture-account');
            INSERT INTO thread_read_receipts VALUES ('\(id)', NULL, 'old-turn');
            """)
        try execute(history, """
            CREATE TABLE thread_turns (thread_id TEXT, turn_id TEXT, status TEXT, started_at INTEGER,
                completed_at INTEGER, rollout_ordinal INTEGER, PRIMARY KEY(thread_id, turn_id));
            CREATE INDEX idx_thread_turns_page ON thread_turns(thread_id, rollout_ordinal);
            INSERT INTO thread_turns VALUES ('\(id)', 'old-turn', 'inProgress', \(seconds - 6000), NULL, 1);
            INSERT INTO thread_turns VALUES ('\(id)', 'current-turn', 'inProgress', \(seconds - 10), NULL, 2);
            INSERT INTO thread_turns VALUES ('\(other)', 'subagent-turn', 'inProgress', \(seconds - 10), NULL, 1);
            """)
        func read(observedTurns: [String: ThreadTurnState] = [:], at date: Date? = nil) throws -> CodexHistoryActivity.Snapshot {
            try CodexHistoryActivity.read(home: fixture, desktopLaunchedAt: launch, principal: principal,
                                          retainingIDs: [id, other], observedTurns: observedTurns, now: date ?? now)
        }
        var snapshot = try read()
        precondition(snapshot.activities.count == 1)
        precondition(snapshot.activities[0].isRunning && snapshot.activities[0].stateConfirmed)
        precondition(snapshot.activities[0].latestTurn?.id == "current-turn")
        precondition(snapshot.activities[0].latestTurn?.startedAtMs == Double(seconds - 10) * 1000)
        precondition(snapshot.readIDs.isEmpty, "A previous turn's receipt is not current read evidence")

        var completions = 0, failures = 0, reads = 0, archived = 0
        var visible: [ThreadActivity] = []
        let monitor = ThreadActivityMonitor { rows, connected in
            precondition(connected)
            visible = rows
        }
        monitor.onCompletion = { _ in completions += 1 }
        monitor.onFailure = { _ in failures += 1 }
        monitor.onRead = { _ in reads += 1 }
        monitor.onArchive = { _ in archived += 1 }
        func apply(_ snapshot: CodexHistoryActivity.Snapshot) {
            monitor.testHookHistorySnapshot(snapshot)
            let deadline = Date().addingTimeInterval(0.03)
            while Date() < deadline { _ = RunLoop.main.run(mode: .default, before: deadline) }
        }
        apply(snapshot)
        precondition(visible.first?.isRunning == true && completions == 0)
        let lastWrite = Date(timeIntervalSince1970: Double(seconds))
        apply(try read(at: lastWrite.addingTimeInterval(120)))
        precondition(visible.first?.stateConfirmed == true && visible.first?.isQuietHistoryTurn == false)
        for age in [121.0, 148.0, 900.0] {
            apply(try read(at: lastWrite.addingTimeInterval(age)))
            precondition(visible.first?.stateConfirmed == false && visible.first?.isQuietHistoryTurn == true
                         && completions == 0 && failures == 0 && reads == 0,
                         "Quiet in-progress history is display-only, even after \(age) seconds")
        }
        try execute(history, "UPDATE thread_turns SET status='completed' WHERE turn_id='current-turn';")
        snapshot = try read()
        precondition(!snapshot.activities[0].isRunning && !snapshot.activities[0].isQuietHistoryTurn,
                     "Completed rows may lack completed_at")
        precondition(snapshot.readIDs.isEmpty && !snapshot.activities[0].unread,
                     "Mismatched read pointers are unknown, not affirmative unread evidence")
        apply(snapshot)
        apply(snapshot)
        precondition(completions == 1 && reads == 0 && visible.first?.unread == true,
                     "An observed completion must survive delayed read publication and notify once")
        try execute(state, "UPDATE thread_read_receipts SET first_unread_turn='current-turn', last_published_turn='current-turn';")
        snapshot = try read()
        precondition(snapshot.activities[0].unread)
        apply(snapshot)
        try execute(state, "UPDATE thread_read_receipts SET first_unread_turn=NULL;")
        snapshot = try read()
        precondition(snapshot.readIDs == [id])
        apply(snapshot)
        apply(snapshot)
        precondition(reads == 1 && visible.isEmpty && completions == 1)

        let completedTurn = snapshot.activities[0].latestTurn!
        try execute(history, "INSERT INTO thread_turns VALUES ('\(id)', 'interrupted-turn', 'inProgress', \(seconds - 5), NULL, 3);")
        let overlap = try read(observedTurns: [id: completedTurn])
        precondition(overlap.previousReadTurnIDs == [id: "current-turn"] && overlap.previousTurns.isEmpty,
                     "A receipt for the last completed turn must not replay its completion")
        apply(try read())
        try execute(history, "UPDATE thread_turns SET status='interrupted' WHERE turn_id='interrupted-turn';")
        apply(try read())
        precondition(completions == 1 && failures == 0 && reads == 1 && visible.isEmpty)
        try execute(history, "INSERT INTO thread_turns VALUES ('\(id)', 'failed-turn', 'inProgress', \(seconds - 3), NULL, 4);")
        apply(try read())
        try execute(history, "UPDATE thread_turns SET status='failed' WHERE turn_id='failed-turn';")
        apply(try read())
        apply(try read())
        precondition(failures == 1 && completions == 1)
        try execute(history, "UPDATE thread_turns SET status='inProgress', started_at=\(seconds - 300) WHERE turn_id='failed-turn';")
        snapshot = try read()
        precondition(snapshot.activities.isEmpty, "Pre-restart inProgress rows must not be revived")
        try execute(history, "UPDATE thread_turns SET started_at=\(seconds - 3) WHERE turn_id='failed-turn';")
        try execute(state, "UPDATE threads SET updated_at=\(seconds - 180) WHERE id='\(id)';")
        snapshot = try read()
        precondition(snapshot.activities[0].isRunning && !snapshot.activities[0].stateConfirmed)
        apply(snapshot)
        precondition(visible.first?.stateConfirmed == false && completions == 1)
        try execute(state, "UPDATE threads SET archived=1 WHERE id='\(id)';")
        snapshot = try read()
        precondition(snapshot.activities.isEmpty && snapshot.archivedIDs == [id])
        apply(snapshot)
        precondition(archived == 1)

        try execute(state, "UPDATE threads SET archived=0, updated_at=\(seconds) WHERE id='\(id)';")
        try execute(history, "INSERT INTO thread_turns VALUES ('\(id)', 'fast-turn', 'inProgress', \(seconds - 2), NULL, 5);")
        snapshot = try read()
        apply(snapshot)
        let observed = snapshot.activities[0].latestTurn!
        try execute(history, """
            UPDATE thread_turns SET status='completed' WHERE turn_id='fast-turn';
            INSERT INTO thread_turns VALUES ('\(id)', 'next-turn', 'inProgress', \(seconds - 1), NULL, 6);
            """)
        snapshot = try read(observedTurns: [id: observed])
        precondition(snapshot.previousTurns.count == 1 && snapshot.previousTurns[0].latestTurn?.id == "fast-turn")
        apply(snapshot)
        precondition(completions == 2 && visible.first?.latestTurn?.id == "next-turn" && visible.first?.isRunning == true,
                     "A new turn between polls must not hide the previously observed completion")
        try execute(state, "UPDATE threads SET creator_account_id='other-account' WHERE id='\(id)';")
        snapshot = try read()
        precondition(snapshot.activities.isEmpty && snapshot.archivedIDs.isEmpty,
                     "Even retained IDs must not expose another account")
        try execute(state, "UPDATE threads SET archived=1 WHERE id='\(id)';")
        snapshot = try read()
        precondition(snapshot.archivedIDs.isEmpty, "Another account's archive must not clear local records")
        try execute(state, "UPDATE threads SET archived=0, creator_user_id=NULL, creator_account_id=NULL WHERE id='\(id)';")
        snapshot = try read()
        precondition(snapshot.activities.count == 1, "Recent shared legacy chats remain discoverable")
        let switched = try CodexHistoryActivity.read(home: fixture, desktopLaunchedAt: launch, principal: principal,
            legacyNotBefore: now.addingTimeInterval(60), now: now)
        precondition(switched.activities.isEmpty, "An account switch must not revive earlier shared legacy work")
        try execute(history, "UPDATE thread_turns SET status='completed' WHERE turn_id='next-turn';")
        let afterRestart = try CodexHistoryActivity.read(home: fixture, desktopLaunchedAt: now.addingTimeInterval(10),
            principal: principal, legacyNotBefore: now.addingTimeInterval(-90), now: now.addingTimeInterval(11))
        precondition(afterRestart.activities.isEmpty, "An earlier login must not override a newer desktop launch")

        // Optional account metadata can disappear during a quota refresh even
        // though the selected account has not changed. Keep its observed work.
        let fixtureAccount = "history-metadata-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: fixtureAccount)!
        defer { defaults.removePersistentDomain(forName: fixtureAccount) }
        var recoveredCompletions = 0
        var recoveredRows: [ThreadActivity] = []
        var verificationTime = now.addingTimeInterval(-45)
        let recovering = ThreadActivityMonitor(defaults: defaults, eventClock: { verificationTime }) { rows, _ in
            recoveredRows = rows
        }
        recovering.onCompletion = { _ in recoveredCompletions += 1 }
        func drain() {
            let deadline = Date().addingTimeInterval(0.03)
            while Date() < deadline { _ = RunLoop.main.run(mode: .default, before: deadline) }
        }
        try execute(history, "UPDATE thread_turns SET status='inProgress', started_at=\(seconds - 30) WHERE turn_id='next-turn';")
        recovering.selectAccount(fixtureAccount)
        recovering.testHookDisconnected()
        drain()
        recovering.selectAccount(fixtureAccount, principal: principal)
        recovering.testHookHistorySnapshot(try read())
        drain()
        let originalBoundary = recovering.testHookLegacyHistoryNotBefore
        precondition(originalBoundary == verificationTime, "Unknown history needs a verified initial boundary")
        verificationTime = now
        recovering.selectAccount(fixtureAccount)
        recovering.testHookDisconnected()
        drain()
        precondition(recovering.testHookLegacyHistoryNotBefore == originalBoundary)
        precondition(recoveredRows.first?.stateConfirmed == false && recoveredCompletions == 0)
        try execute(history, "UPDATE thread_turns SET status='completed' WHERE turn_id='next-turn';")
        recovering.selectAccount(fixtureAccount, principal: principal)
        recovering.testHookDisconnected()
        precondition(recovering.testHookLegacyHistoryNotBefore == originalBoundary)
        let recovered = try CodexHistoryActivity.read(home: fixture, desktopLaunchedAt: launch, principal: principal,
            legacyNotBefore: recovering.testHookLegacyHistoryNotBefore, now: now)
        precondition(recovered.activities.count == 1, "Metadata recovery must rediscover older legacy turns")
        recovering.testHookHistorySnapshot(recovered)
        drain()
        recovering.testHookHistorySnapshot(recovered)
        drain()
        precondition(recoveredCompletions == 1 && recoveredRows.first?.unread == true,
                     "A completion during metadata loss must be delivered exactly once after recovery")
        let otherPrincipal = CodexActivityPrincipal(userID: "fixture-user", accountID: "other-account")
        recovering.selectAccount(fixtureAccount, principal: otherPrincipal)
        recovering.selectAccount(fixtureAccount, principal: principal)
        recovering.testHookDisconnected()
        drain()
        precondition(recoveredRows.isEmpty && recovering.testHookLegacyHistoryNotBefore != originalBoundary,
                     "A real same-email A -> B -> A switch must clear history and advance the legacy boundary")

        let decoded = try JSONDecoder().decode(AccountResponse.self, from: Data("""
            {"account":{"email":"fixture@example.invalid","planType":"plus"},"userId":"fixture-user",
             "workspaceRouting":{"chatgptAccountId":"fixture-account"}}
            """.utf8))
        precondition(decoded.activityPrincipal == principal)
        let legacyAccount = try JSONDecoder().decode(AccountResponse.self, from: Data("{\"account\":null}".utf8))
        precondition(legacyAccount.activityPrincipal == nil)

        // An A -> B -> A change still invalidates callbacks queued in A's old
        // generation. Use no account string so tests never persist preferences.
        var deliveries = 0
        let isolated = ThreadActivityMonitor { _, _ in deliveries += 1 }
        isolated.testHookHistorySnapshot(snapshot)
        isolated.selectAccount(nil, principal: principal)
        isolated.selectAccount(nil)
        let deadline = Date().addingTimeInterval(0.03)
        while Date() < deadline { _ = RunLoop.main.run(mode: .default, before: deadline) }
        precondition(deliveries == 0)
        isolated.testHookHistorySnapshot(snapshot)
        let nextDeadline = Date().addingTimeInterval(0.03)
        while Date() < nextDeadline { _ = RunLoop.main.run(mode: .default, before: nextDeadline) }
        precondition(deliveries == 1, "A new account generation must publish even an identical snapshot")
        isolated.selectAccount(nil, principal: principal)
        isolated.testHookDisconnected()
        let disconnectedDeadline = Date().addingTimeInterval(0.03)
        while Date() < disconnectedDeadline { _ = RunLoop.main.run(mode: .default, before: disconnectedDeadline) }
        precondition(deliveries == 2, "An empty disconnected generation must clear the previous account's UI")

        try checkTruncatedRollout(home: fixture, state: state, history: history, id: id, principal: principal, now: now)
        try checkResumedDesktopChat(home: fixture, state: state, history: history, id: id, principal: principal, now: now)

        try checkRecoveryBudget(home: fixture, state: state, history: history, principal: principal, now: now)
        try checkIntermediateHistory(home: fixture, state: state, history: history, principal: principal)

        // File replacement must be picked up on the next poll, and an absent or
        // incompatible database must fail closed without creating any files.
        try FileManager.default.removeItem(at: history)
        do { _ = try read(); preconditionFailure("Missing history must fail") } catch { }
        precondition(!FileManager.default.fileExists(atPath: history.path))
        try execute(history, "CREATE TABLE different_schema (id TEXT);")
        do { _ = try read(); preconditionFailure("Unknown schema must fail") } catch { }
        print("PASS: history lifecycle, read matching, fast turns, dedupe, interruption, failures, stale state, subagents, account isolation, legacy discovery and schema failure")
    }

    private static func checkAPIKeyHistory(home: URL) throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let state = home.appendingPathComponent("state_5.sqlite")
        let history = home.appendingPathComponent("thread_history_1.sqlite")
        let seconds = 1_750_000_000
        let now = Date(timeIntervalSince1970: Double(seconds))
        let launch = now.addingTimeInterval(-60)
        let boundary = now.addingTimeInterval(-30)
        try execute(state, """
            CREATE TABLE threads (id TEXT PRIMARY KEY, name TEXT, title TEXT, archived INTEGER,
                source TEXT, history_mode TEXT, updated_at INTEGER, recency_at_ms INTEGER,
                creator_user_id TEXT, creator_account_id TEXT, originator TEXT);
            CREATE TABLE thread_read_receipts (thread_id TEXT PRIMARY KEY, first_unread_turn TEXT, last_published_turn TEXT);
            """)
        try execute(history, """
            CREATE TABLE thread_turns (thread_id TEXT, turn_id TEXT, status TEXT, started_at INTEGER,
                completed_at INTEGER, rollout_ordinal INTEGER, PRIMARY KEY(thread_id, turn_id));
            """)
        func insert(_ turn: String, age: Int = 10, user: String? = nil, account: String? = nil,
                    originator: String = "Codex Desktop", source: String = "vscode",
                    mode: String = "paginated") throws -> String {
            let id = UUID().uuidString
            let userSQL = user.map { "'\($0)'" } ?? "NULL"
            let accountSQL = account.map { "'\($0)'" } ?? "NULL"
            try execute(state, """
                INSERT INTO threads VALUES ('\(id)', NULL, '\(turn)', 0, '\(source)', '\(mode)',
                    \(seconds), \(seconds * 1000), \(userSQL), \(accountSQL), '\(originator)');
                INSERT INTO thread_read_receipts VALUES ('\(id)', NULL, '\(turn)');
                """)
            try execute(history, """
                INSERT INTO thread_turns VALUES ('\(id)', '\(turn)', 'inProgress', \(seconds - age), NULL, 1);
                """)
            return id
        }
        let current = try insert("current")
        let earlier = try insert("earlier", age: 31)
        let probes = try [
            current: "current",
            insert("owned", user: "fixture-user", account: "fixture-account"): "owned",
            insert("user-only", user: "fixture-user"): "user-only",
            insert("account-only", account: "fixture-account"): "account-only",
            insert("other-origin", originator: "Other"): "other-origin",
            insert("other-source", source: "cli"): "other-source",
            insert("other-mode", mode: "legacy"): "other-mode"
        ]
        let retained = Set(probes.keys).union([earlier])
        func read(_ since: Date?, launched: Date, retaining: Set<String> = [],
                  observed: [String: ThreadTurnState] = [:]) throws -> CodexHistoryActivity.Snapshot {
            try CodexHistoryActivity.read(home: home, desktopLaunchedAt: launched, principal: .apiKey,
                retainingIDs: retaining, observedTurns: observed, legacyNotBefore: since, now: now)
        }
        let unverified = try read(nil, launched: launch)
        precondition(unverified.activities.isEmpty, "An API key login without a boundary cannot discover history")
        let running = try read(boundary, launched: launch)
        precondition(running.activities.map(\.id) == [current] && running.activities[0].isRunning
                     && running.activities[0].latestTurn?.id == "current",
                     "Only a new ownerless Desktop turn may enter API key history")
        let observed = [current: running.activities[0].latestTurn!]
        precondition(running.activities[0].title == L10n.text("Codex 채팅"),
                     "An ownerless chat without creation metadata must not disclose a previous title")
        try execute(state, """
            ALTER TABLE threads ADD COLUMN created_at INTEGER;
            UPDATE threads SET created_at = \(seconds - 60) WHERE id = '\(current)';
            """)
        let reused = try read(boundary, launched: launch, observed: observed)
        precondition(reused.activities.first?.title == L10n.text("Codex 채팅"))
        try execute(state, "UPDATE threads SET created_at = \(seconds - 15) WHERE id = '\(current)';")
        let fresh = try read(boundary, launched: launch, observed: observed)
        precondition(fresh.activities.first?.title == "current")
        try execute(state, """
            ALTER TABLE threads ADD COLUMN created_at_ms INTEGER;
            UPDATE threads SET created_at_ms = \(Int64(boundary.timeIntervalSince1970 * 1000) - 1) WHERE id = '\(current)';
            """)
        let prior = try read(boundary, launched: launch, observed: observed)
        precondition(prior.activities.first?.title == L10n.text("Codex 채팅"))
        let missing = try read(nil, launched: launch, retaining: retained, observed: observed)
        precondition(missing.activities.isEmpty && missing.previousTurns.isEmpty && missing.readIDs.isEmpty,
                     "Even an observed API key turn requires a login boundary")
        // The older turn is one second before the later boundary in either order.
        let restarted = try read(launch, launched: boundary, retaining: retained)
        precondition(restarted.activities.map(\.id) == [current],
                     "Retention must not bypass a newer Desktop launch or the creator and client filters")

        let pending = try CodexHistoryActivity.terminalTurns(home: home, principal: .apiKey, observed: probes)
        precondition(pending.isEmpty, "SQL recovery cannot complete an in-progress API key turn")
        try execute(history, "UPDATE thread_turns SET status='completed', completed_at=\(seconds);")
        let completed = try read(boundary, launched: launch, retaining: retained, observed: observed)
        precondition(completed.activities.map(\.id) == [current] && completed.readIDs == [current]
                     && completed.previousTurns.isEmpty && completed.resumedIDs.isEmpty
                     && completed.activities[0].latestTurn?.id == "current"
                     && completed.activities[0].latestTurn?.status == "completed" && !completed.activities[0].isRunning,
                     "A fresh completion or receipt cannot admit a retained pre-login or foreign turn")
        var tracker = CompletionTracker()
        precondition(tracker.update(running.activities, connected: true, now: now).isEmpty)
        let results = tracker.update(completed.activities, connected: true, now: now)
        precondition(results.map(\.activity.id) == [current] && results[0].kind == .completed)
        precondition(tracker.update(completed.activities, connected: true, now: now).isEmpty,
                     "Replaying an API key completion must not notify twice")

        let terminals = try CodexHistoryActivity.terminalTurns(home: home, principal: .apiKey, observed: probes)
        precondition(Set(terminals.keys) == [current] && terminals[current]?.id == "current"
                     && terminals[current]?.status == "completed" && terminals[current]?.wasRead == true,
                     "SQL recovery must recheck both creator IDs, Desktop origin, source and history mode")
        let mismatch = try CodexHistoryActivity.terminalTurns(home: home, principal: .apiKey, observed: [current: "earlier"])
        precondition(mismatch.isEmpty, "A completion must match the observed thread and turn together")
    }

    private static func checkFileChangeWakeups(home: URL) throws {
        let wal = home.appendingPathComponent("thread_history_1.sqlite-wal")
        defer { try? FileManager.default.removeItem(at: wal) }
        guard let watcher = CodexHistoryChangeWatcher(home: home) else { fatalError("Cannot watch history") }
        watcher.synchronizeWatches()
        precondition(!watcher.wait(upTo: 0.02), "Idle history must wait for the safety poll")
        try Data([0]).write(to: wal)
        precondition(watcher.wait(upTo: 1), "Creating the WAL must wake the monitor")
        watcher.synchronizeWatches()
        try Data([1]).write(to: wal, options: .atomic)
        precondition(watcher.wait(upTo: 1), "Replacing the WAL must wake the monitor")
        watcher.synchronizeWatches()
        let log = try FileHandle(forWritingTo: wal)
        defer { try? log.close() }
        try log.seekToEnd()
        try log.write(contentsOf: Data([2]))
        precondition(watcher.wait(upTo: 1), "Appending to a new WAL inode must wake the monitor")
        precondition(!watcher.wait(upTo: 0.02), "Consumed writes must not cause repeated refreshes")
    }

    private static func checkResumedDesktopChat(home: URL, state: URL, history: URL, id: String,
                                                principal: CodexActivityPrincipal, now: Date) throws {
        let seconds = Int(now.timeIntervalSince1970)
        let turn = "00000000-0000-4000-8000-000000000012"
        let child = "00000000-0000-4000-8000-000000000013"
        let log = home.appendingPathComponent("sessions/rollout.jsonl")
        try execute(state, """
            ALTER TABLE threads ADD COLUMN originator TEXT;
            UPDATE threads SET creator_user_id='old-user', creator_account_id='old-account',
                originator='Codex Desktop' WHERE id='\(id)';
            """)
        try execute(history, """
            UPDATE thread_turns SET started_at=\(seconds - 6000) WHERE thread_id='\(id)';
            """)
        func header(_ thread: String) -> String {
            """
            {"type":"session_meta","payload":{"id":"\(thread)","originator":"Codex Desktop","source":"vscode"}}
            """ + "\n"
        }
        func start(_ turnID: String, at timestamp: Int, trigger: String, root: String, parent: String? = nil) -> String {
            let parentID = parent.map { "\"\($0)\"" } ?? "null"
            return """
                {"type":"event_msg","payload":{"type":"task_started","turn_id":"\(turnID)","started_at":\(timestamp),"turn_attribution":{"turn_trigger":"\(trigger)","root_turn_id":"\(root)","parent_turn_id":\(parentID)}}}
                """ + "\n"
        }
        let started = start(turn, at: seconds - 9, trigger: "composer", root: turn)
        let completed = """
            {"type":"event_msg","payload":{"type":"task_complete","turn_id":"\(turn)","started_at":\(seconds - 9),"completed_at":\(seconds - 5)}}
            """ + "\n"
        let notRoot = start(child, at: seconds - 3, trigger: "composer", root: turn, parent: turn)
        func write(_ text: String, headerID: String? = nil) throws {
            try Data((header(headerID ?? id) + text).utf8).write(to: log, options: .atomic)
        }
        let reader = CodexRolloutActivity()
        func read(switchAt: Date? = nil, observed: ThreadTurnState? = nil,
                  at timestamp: Date? = nil) throws -> CodexHistoryActivity.Snapshot {
            try CodexHistoryActivity.read(home: home, desktopLaunchedAt: now.addingTimeInterval(-60), principal: principal,
                retainingIDs: observed == nil ? [] : [id], observedTurns: observed.map { [id: $0] } ?? [:],
                legacyNotBefore: switchAt, rollout: reader, now: timestamp ?? now)
        }
        try write(started, headerID: child)
        var snapshot = try read()
        precondition(snapshot.activities.isEmpty, "The file must identify the same local desktop chat")
        try write(started)
        snapshot = try read()
        precondition(snapshot.activities.first?.latestTurn?.id == turn && snapshot.activities.first?.isRunning == true,
                     "A current local user turn is visible even if the chat was created by an older login")
        let suite = "history-cold-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let cold = ThreadActivityMonitor(defaults: defaults, eventClock: { now }) { _, _ in }
        cold.selectAccount("fresh@example.invalid", principal: principal)
        cold.testHookDisconnected()
        let beforeLaunch = try read(switchAt: cold.testHookLegacyHistoryNotBefore)
        precondition(beforeLaunch.activities.isEmpty, "First selection must not claim earlier work from another login")
        try write(start(turn, at: seconds + 1, trigger: "composer", root: turn))
        let resumedAfterLaunch = try read(switchAt: cold.testHookLegacyHistoryNotBefore, at: now.addingTimeInterval(2))
        precondition(resumedAfterLaunch.activities.first?.latestTurn?.id == turn,
                     "Old chats resumed after verification must remain visible")
        try write(started)
        snapshot = try read(switchAt: now.addingTimeInterval(-3))
        precondition(snapshot.activities.isEmpty, "A turn started before the current account window is excluded")
        try write(completed)
        snapshot = try read()
        precondition(snapshot.activities.isEmpty, "A terminal record without a verified start cannot admit an old-account chat")
        try write(started + completed + notRoot)
        snapshot = try read()
        precondition(snapshot.activities.isEmpty, "A new child turn cannot reopen a verified local chat")
        try write(started)
        let running = try read().activities.first?.latestTurn
        precondition(running?.status == "inProgress")
        try write(started + completed)
        let afterRecency = now.addingTimeInterval(180)
        snapshot = try read(observed: running, at: afterRecency)
        let finished = snapshot.activities.first?.latestTurn
        precondition(finished?.id == turn && finished?.status == "completed")
        snapshot = try read(observed: finished, at: afterRecency)
        precondition(snapshot.activities.first?.latestTurn == finished,
                     "A verified old-account completion must remain visible across stale polls")
        let undiscovered = try read(at: afterRecency)
        precondition(undiscovered.activities.isEmpty,
                     "Retaining a verified turn must not rediscover an unobserved stale old-account chat")
        try execute(state, "UPDATE thread_read_receipts SET last_published_turn='\(turn)', first_unread_turn=NULL;")
        snapshot = try read(observed: finished, at: afterRecency)
        precondition(snapshot.activities.first?.latestTurn?.status == "completed" && snapshot.readIDs == [id],
                     "A verified resumed turn completes and honors its matching read receipt")

        let aborted = """
            {"type":"event_msg","payload":{"type":"turn_aborted","turn_id":"\(turn)","started_at":\(seconds - 9),"completed_at":\(seconds - 5)}}
            """ + "\n"
        let interruptedLog = started + aborted
        try write(interruptedLog)
        let interrupted = try read().activities.first?.latestTurn
        precondition(interrupted?.id == turn && interrupted?.status == "interrupted",
                     "The original composer turn must be interrupted before resumption")

        let resumedID = "00000000-0000-4000-8000-000000000015"
        let resumeTime = seconds - 3
        let resumedLog = interruptedLog + start(resumedID, at: resumeTime, trigger: "resume_interrupted_task", root: resumedID)
        try write(resumedLog)
        let resumed = try read().activities.first?.latestTurn
        precondition(resumed?.id == resumedID && resumed?.status == "inProgress",
                     "A new root resume must be discovered as its own running turn")
        let resumeCompletion = """
            {"type":"event_msg","payload":{"type":"task_complete","turn_id":"\(resumedID)","started_at":\(resumeTime),"completed_at":\(seconds - 1)}}
            """ + "\n"
        try write(resumedLog + resumeCompletion)
        let resumedFinished = try read(observed: resumed).activities.first?.latestTurn
        precondition(resumedFinished?.id == resumedID && resumedFinished?.status == "completed",
                     "Completion must belong to the resumed root turn")

        try write(interruptedLog + start(child, at: resumeTime, trigger: "resume_interrupted_task", root: turn, parent: turn))
        snapshot = try read()
        precondition(snapshot.activities.isEmpty, "A child resume cannot reopen an interrupted desktop chat")
        try write(interruptedLog + start(resumedID, at: resumeTime, trigger: "unknown_trigger", root: resumedID))
        snapshot = try read()
        precondition(snapshot.activities.isEmpty, "An unknown root trigger cannot reopen an interrupted desktop chat")
    }

    private static func checkTruncatedRollout(home: URL, state: URL, history: URL, id: String,
                                              principal: CodexActivityPrincipal, now: Date) throws {
        let seconds = Int(now.timeIntervalSince1970)
        let first = "00000000-0000-4000-8000-000000000010"
        let next = "00000000-0000-4000-8000-000000000011"
        let sessions = home.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let log = sessions.appendingPathComponent("rollout.jsonl")
        let escapedPath = log.path.replacingOccurrences(of: "'", with: "''")
        try execute(state, """
            ALTER TABLE threads ADD COLUMN rollout_path TEXT;
            UPDATE threads SET rollout_path='\(escapedPath)' WHERE id='\(id)';
            """)
        try execute(history, """
            CREATE TABLE thread_history_projection_state (thread_id TEXT PRIMARY KEY, next_rollout_byte_offset INTEGER);
            INSERT INTO thread_history_projection_state VALUES ('\(id)', 20000000);
            UPDATE thread_turns SET started_at=\(seconds - 6000), status='interrupted' WHERE turn_id='next-turn';
            """)
        func event(_ type: String, _ turn: String, started: Int, ended: Int? = nil) -> String {
            let completion = ended.map { ",\"completed_at\":\($0)" } ?? ""
            return """
            {"type":"event_msg","payload":{"type":"\(type)","turn_id":"\(turn)","started_at":\(started)\(completion)}}
            """ + "\n"
        }
        func append(_ text: String) throws {
            let file = try FileHandle(forWritingTo: log)
            defer { try? file.close() }
            try file.seekToEnd()
            try file.write(contentsOf: Data(text.utf8))
        }
        let reader = CodexRolloutActivity()
        func read(observed: ThreadTurnState? = nil, at timestamp: Date? = nil) throws -> CodexHistoryActivity.Snapshot {
            try CodexHistoryActivity.read(home: home, desktopLaunchedAt: now.addingTimeInterval(-60), principal: principal,
                retainingIDs: observed == nil ? [] : [id], observedTurns: observed.map { [id: $0] } ?? [:],
                rollout: reader, now: timestamp ?? now)
        }
        // Place a lifecycle marker near the end of a file larger than the read
        // cap, as with Codex compacting a long-running conversation.
        let padding = String(repeating: "x", count: 9 * 1024 * 1024) + "\n"
        try Data((padding + event("task_started", first, started: seconds - 30)).utf8).write(to: log)
        var rows = try read()
        let observed = rows.activities.first?.latestTurn
        precondition(observed?.id == first && rows.activities.first?.isRunning == true)
        var completions = 0
        let monitor = ThreadActivityMonitor { _, _ in }
        monitor.onCompletion = { _ in completions += 1 }
        func apply(_ snapshot: CodexHistoryActivity.Snapshot) {
            monitor.testHookHistorySnapshot(snapshot)
            let deadline = Date().addingTimeInterval(0.03)
            while Date() < deadline { _ = RunLoop.main.run(mode: .default, before: deadline) }
        }
        apply(rows)
        let completion = event("task_complete", first, started: seconds - 30, ended: seconds - 10)
        try append(String(completion.dropLast()))
        rows = try read(observed: observed)
        precondition(rows.activities.first?.isRunning == true, "A partial line cannot finish a task")
        try append("\n" + event("task_started", next, started: seconds - 8))
        rows = try read(observed: observed)
        precondition(rows.activities.first?.latestTurn?.id == next && rows.activities.first?.isRunning == true)
        precondition(rows.previousTurns.first?.latestTurn?.id == first && rows.previousTurns.first?.latestTurn?.status == "completed",
                     "A new turn must not hide the recovered completion of an observed turn")
        apply(rows)
        apply(try read(observed: rows.activities.first?.latestTurn))
        precondition(completions == 1, "The recovered completion should notify once")
        try append(event("turn_aborted", next, started: seconds - 8, ended: seconds - 2))
        rows = try read()
        precondition(rows.activities.first?.latestTurn?.status == "interrupted" && rows.readIDs.isEmpty)
        try Data().write(to: log, options: .atomic)
        rows = try read()
        precondition(rows.activities.isEmpty, "Replacing a rollout must discard the cached turn")
        try append(event("task_started", next, started: seconds - 90))
        rows = try read()
        precondition(rows.activities.isEmpty, "A rollout cannot revive a task predating desktop launch")
        try append(event("task_started", first, started: seconds - 3))
        try execute(history, """
            INSERT INTO thread_turns VALUES ('\(id)', '\(first)', 'failed', \(seconds - 3), \(seconds - 1), 100);
            """)
        rows = try read()
        precondition(rows.activities.first?.latestTurn?.status == "failed",
                     "A known terminal database result wins over a matching rollout start")

        let retained = "00000000-0000-4000-8000-000000000014"
        try append(event("task_started", retained, started: seconds - 2))
        try execute(history, """
            INSERT INTO thread_turns VALUES ('\(id)', '\(retained)', 'inProgress', \(seconds - 2), NULL, 101);
            """)
        let running = try read().activities.first?.latestTurn
        precondition(running?.id == retained && running?.status == "inProgress")
        try append(event("task_complete", retained, started: seconds - 2, ended: seconds - 1))
        let afterRecency = now.addingTimeInterval(180)
        let finished = try read(observed: running, at: afterRecency).activities.first?.latestTurn
        precondition(finished?.id == retained && finished?.status == "completed")
        rows = try read(observed: finished, at: afterRecency)
        precondition(rows.activities.first?.latestTurn == finished,
                     "Stale projected running state must not replace an observed rollout completion")
        try execute(history, """
            UPDATE thread_turns SET status='failed', completed_at=\(seconds - 1) WHERE turn_id='\(retained)';
            """)
        rows = try read(observed: finished, at: afterRecency)
        precondition(rows.activities.first?.latestTurn?.status == "failed",
                     "SQL takes over once it records a terminal outcome for this turn")

        let middle = UUID().uuidString, current = UUID().uuidString
        let prior = rows.activities.first!.latestTurn!
        try append(event("task_started", middle, started: seconds - 1)
                   + event("task_complete", middle, started: seconds - 1, ended: seconds - 1)
                   + event("task_started", current, started: seconds - 1))
        rows = try read(observed: prior)
        precondition(rows.previousTurns.compactMap { $0.latestTurn?.id } == [middle])
        precondition(rows.activities.first?.latestTurn?.id == current,
                     "The exact file order resolves two unprojected turns within the same second")
    }

    private static func checkIntermediateHistory(home: URL, state: URL, history: URL,
                                                 principal: CodexActivityPrincipal) throws {
        let id = UUID().uuidString, first = UUID().uuidString
        let middle = UUID().uuidString, current = UUID().uuidString
        var completed: [String] = [], readTurns: [String] = [], archived: [String] = []
        let monitor = ThreadActivityMonitor { _, _ in }
        monitor.onCompletion = { completed.append($0.latestTurn!.id) }
        monitor.onRead = { readTurns.append($0.latestTurn!.id) }
        monitor.onArchive = { archived.append($0) }
        let now = Date(), start = now.timeIntervalSince1970
        func poll(_ observed: ThreadTurnState? = nil) throws -> CodexHistoryActivity.Snapshot {
            let snapshot = try CodexHistoryActivity.read(home: home, desktopLaunchedAt: now.addingTimeInterval(-60),
                principal: principal, retainingIDs: [id], observedTurns: observed.map { [id: $0] } ?? [:])
            monitor.testHookHistorySnapshot(snapshot)
            let deadline = Date().addingTimeInterval(0.03)
            while Date() < deadline { _ = RunLoop.main.run(mode: .default, before: deadline) }
            return snapshot
        }
        try execute(state, """
            UPDATE threads SET archived=1;
            INSERT INTO threads(id, title, archived, source, history_mode, updated_at, recency_at_ms,
                                creator_user_id, creator_account_id)
              VALUES ('\(id)','intermediate',0,'vscode','paginated',\(start),0,'fixture-user','fixture-account');
            INSERT INTO thread_read_receipts VALUES ('\(id)',NULL,'\(middle)');
            """)
        try execute(history, "INSERT INTO thread_turns VALUES ('\(id)','\(first)','inProgress',\(start),NULL,1);")
        let observed = try poll().activities.first!.latestTurn!
        try execute(history, """
            UPDATE thread_turns SET status='completed' WHERE thread_id='\(id)';
            INSERT INTO thread_turns VALUES ('\(id)','\(middle)','completed',\(start),\(start),2);
            INSERT INTO thread_turns VALUES ('\(id)','\(current)','inProgress',\(start),NULL,3);
            """)
        let recovered = try poll(observed)
        precondition(recovered.previousTurns.compactMap { $0.latestTurn?.id } == [first, middle])
        precondition(recovered.activities.first?.latestTurn?.id == current)
        precondition(recovered.previousReadTurnIDs == [id: middle] && recovered.readIDs.isEmpty)
        let running = recovered.activities.first!.latestTurn!
        _ = try poll(running)
        precondition(completed == [first, middle] && readTurns == [middle],
                     "Intervening completions and the exact read receipt must reach the monitor once, in order")
        var inserts = "UPDATE thread_turns SET status='completed' WHERE thread_id='\(id)' AND turn_id='\(current)';"
        for ordinal in 4...15 {
            let status = ordinal == 15 ? "inProgress" : "completed"
            inserts += "INSERT INTO thread_turns VALUES ('\(id)','burst-\(ordinal)','\(status)',\(start),NULL,\(ordinal));"
        }
        try execute(history, inserts)
        let burst = try poll(running)
        precondition(burst.previousTurns.compactMap { $0.latestTurn?.id } == [current] + (7...14).map { "burst-\($0)" },
                     "A bounded page must also resolve the previously observed turn outside the page")
        try execute(state, "DELETE FROM threads WHERE id='\(id)';")
        let removed = try poll(burst.activities.first!.latestTurn)
        precondition(removed.activities.isEmpty && removed.archivedIDs == [id] && archived == [id])
    }

    private static func checkRecoveryBudget(home: URL, state: URL, history: URL,
                                            principal: CodexActivityPrincipal, now: Date) throws {
        let seconds = Int(now.timeIntervalSince1970)
        let ids = [UUID().uuidString, UUID().uuidString], turns = ids.map { _ in UUID().uuidString }
        let paths = ids.map { home.appendingPathComponent("sessions/\($0).jsonl") }
        let reader = CodexRolloutActivity()
        func event(_ index: Int, type: String, ended: Bool = false) -> Data {
            let end = ended ? ",\"completed_at\":\(seconds)" : ""
            return Data((#"{"type":"event_msg","payload":{"type":"\#(type)","turn_id":"\#(turns[index])","started_at":\#(seconds - 5)\#(end)}}"# + "\n").utf8)
        }
        func read(_ observed: [String: ThreadTurnState] = [:], after delay: Double = 0) throws -> CodexHistoryActivity.Snapshot {
            try CodexHistoryActivity.read(home: home, desktopLaunchedAt: now.addingTimeInterval(-60), principal: principal,
                retainingIDs: Set(observed.keys), observedTurns: observed, rollout: reader, now: now.addingTimeInterval(delay))
        }
        func states(_ snapshot: CodexHistoryActivity.Snapshot) -> [String: ThreadTurnState] {
            Dictionary(uniqueKeysWithValues: snapshot.activities.map { ($0.id, $0.latestTurn!) })
        }
        try execute(state, "UPDATE threads SET archived=1;")
        for index in ids.indices {
            let path = paths[index].path.replacingOccurrences(of: "'", with: "''")
            try execute(state, """
                INSERT INTO threads(id,title,archived,source,history_mode,updated_at,recency_at_ms,
                                    creator_user_id,creator_account_id,rollout_path)
                VALUES ('\(ids[index])','budget',0,'vscode','paginated',\(seconds),\(seconds * 1000 - index),
                        'fixture-user','fixture-account','\(path)');
                """)
            try execute(history, """
                INSERT INTO thread_history_projection_state VALUES ('\(ids[index])',20000000);
                INSERT INTO thread_turns VALUES ('\(ids[index])','old-\(index)','completed',\(seconds - 5),\(seconds - 5),1);
                """)
            try event(index, type: "task_started").write(to: paths[index])
        }
        let running = states(try read())
        precondition(Set(running.values.map(\.id)) == Set(turns), "Same-second unprojected starts supersede the SQL prefix")
        var padding = Data(repeating: 32, count: 5 * 1024 * 1024)
        padding.append(10)
        for index in ids.indices {
            let file = try FileHandle(forWritingTo: paths[index])
            try file.seekToEnd()
            try file.write(contentsOf: padding)
            try file.write(contentsOf: event(index, type: "task_complete", ended: true))
            try file.close()
        }
        let contested = try read(running, after: 1)
        precondition(Set(states(contested).values.map(\.id)) == Set(turns) && contested.previousTurns.isEmpty)
        precondition(contested.activities.filter { !$0.stateConfirmed && $0.isRunning }.count == 1)
        precondition(!contested.activities.contains(where: \.isQuietHistoryTurn),
                     "An unread file suffix may contain a completion, even for a retained active turn")
        let caughtUp = try read(states(contested), after: 180)
        precondition(caughtUp.activities.count == 2 && caughtUp.activities.allSatisfy { $0.latestTurn?.status == "completed" })
        try execute(history, """
            UPDATE thread_history_projection_state SET next_rollout_byte_offset=0;
            INSERT INTO thread_turns VALUES ('\(ids[0])','\(turns[0])','completed',\(seconds - 5),\(seconds),2);
            INSERT INTO thread_turns VALUES ('\(ids[0])','later-sql','failed',\(seconds - 5),\(seconds),3);
            """)
        let projected = states(try read(states(caughtUp), after: 181))
        precondition(projected[ids[0]]?.id == "later-sql" && projected[ids[1]]?.id == turns[1],
                     "A higher SQL ordinal wins ties, while stale SQL cannot replace the other file's warm turn")

        // Recreate a cold budget miss at the exact last eligible poll.
        var cold = CodexRolloutActivity()
        let boundary = Date(timeIntervalSince1970: Double(seconds + 120))
        func coldPoll(_ delay: Double) throws -> CodexHistoryActivity.Snapshot {
            try CodexHistoryActivity.read(home: home, desktopLaunchedAt: now.addingTimeInterval(-60), principal: principal,
                rollout: cold, now: boundary.addingTimeInterval(delay))
        }
        try execute(history, "UPDATE thread_history_projection_state SET next_rollout_byte_offset=20000000;")
        let firstPoll = try coldPoll(0)
        precondition(firstPoll.activities.count == 1 && cold.deferredHistoryIDs == [ids[1]])
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-180)], ofItemAtPath: paths[1].path)
        let nextPoll = try coldPoll(2)
        precondition(nextPoll.activities.first { $0.id == ids[1] }?.latestTurn?.id == turns[1])
        precondition(cold.deferredHistoryIDs.isEmpty)
        cold = CodexRolloutActivity()
        _ = try coldPoll(0)
        // A never-observed retry is not a stored menu item.
        precondition(cold.deferredHistoryIDs == [ids[1]])
        try execute(state, "DELETE FROM threads WHERE id='\(ids[1])';")
        let deletedRetry = try coldPoll(2)
        precondition(!deletedRetry.archivedIDs.contains(ids[1]) && cold.deferredHistoryIDs.isEmpty)

        // A stale ninth candidate gets an mtime probe on the second pass.
        try execute(state, "UPDATE threads SET updated_at=\(seconds - 3600) WHERE id='\(ids[0])';")
        try execute(history, "DELETE FROM thread_turns WHERE thread_id='\(ids[0])' AND turn_id!='old-0';")
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: paths[0].path)
        for index in 0..<8 {
            try execute(state, """
                INSERT INTO threads(id,title,archived,source,history_mode,updated_at,recency_at_ms,
                                    creator_user_id,creator_account_id,rollout_path)
                VALUES ('\(UUID().uuidString)','stale',0,'vscode','paginated',\(seconds - 3600),
                        \(seconds * 1000 + index + 1),'fixture-user','fixture-account',
                        '\(home.appendingPathComponent("sessions/missing-\(index).jsonl").path)');
                """)
        }
        cold = CodexRolloutActivity()
        let beforeProbe = states(try coldPoll(-118))
        let afterProbe = states(try coldPoll(-118))
        precondition(beforeProbe[ids[0]]?.id == "old-0" && afterProbe[ids[0]]?.id == turns[0])

    }

    private static func execute(_ url: URL, _ sql: String) throws {
        var db: OpaquePointer?
        precondition(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
}

private extension CodexHistoryActivityChecks {
    static func checkRolloutBlockBoundaries(home: URL) throws {
        let directory = home.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("block-boundaries.jsonl")
        let reader = CodexRolloutActivity()
        func read(_ budget: Int) -> CodexRolloutActivity.Snapshot? {
            var remaining = budget
            return reader.read(path: file.path, home: home, projectedOffset: .max, budget: &remaining)
        }
        let id = UUID().uuidString
        let start = #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"\#(id)","started_at":100,"turn_attribution":{"turn_trigger":"send_user_message_async_question","root_turn_id":"\#(id)"}}}"#
        let abort = #"{"timestamp":"1970-01-01T00:01:42.500Z","type":"event_msg","payload":{"type":"turn_aborted","turn_id":"\#(id)","started_at":100}}"#
        let block = 64 * 1024
        var bytes = Data(repeating: 32, count: block - 4)
        bytes.append(10)
        bytes.append(contentsOf: start.utf8)
        bytes.append(10)
        bytes.append(contentsOf: abort.utf8)
        try bytes.write(to: file)
        let partial = read(block)
        precondition(partial?.deferred == true && partial?.turns.isEmpty == true)
        let running = read(block)?.turns.last
        precondition(running?.id == id && running?.hasRootUserStart == true && running?.status == "inProgress")
        let stream = try FileHandle(forWritingTo: file)
        try stream.seekToEnd()
        try stream.write(contentsOf: Data([10]))
        try stream.close()
        let stopped = read(block)?.turns.last
        precondition(stopped?.id == id && stopped?.status == "interrupted" && stopped?.completed == 102.5)

        // The first byte of the bounded tail is the first byte of a complete start record.
        var aligned = Data("padding\n".utf8)
        aligned.append(contentsOf: (start + "\n").utf8)
        aligned.append(Data(repeating: 32, count: 8 * 1024 * 1024 - start.utf8.count - 1))
        try aligned.write(to: file, options: .atomic)
        precondition(read(8 * 1024 * 1024)?.turns.last?.status == "inProgress")

        var longRunning = Data((start + "\n").utf8)
        longRunning.append(Data(repeating: 32, count: 8 * 1024 * 1024))
        longRunning.append(10)
        try longRunning.write(to: file, options: .atomic)
        let cold = read(8 * 1024 * 1024)
        precondition(cold?.deferred == true && cold?.turns.isEmpty == true)
        let replay = read(8 * 1024 * 1024)
        precondition(replay?.deferred == true && replay?.turns.isEmpty == true)
        let caughtUp = read(block)
        precondition(caughtUp?.deferred == false && caughtUp?.turns.last?.id == id)

        try longRunning.write(to: file, options: .atomic)
        let pending = read(8 * 1024 * 1024)
        precondition(pending?.deferred == true)
        let tail = try FileHandle(forWritingTo: file)
        try tail.seekToEnd()
        try tail.write(contentsOf: Data((abort + "\n").utf8))
        try tail.close()
        let liveEnd = read(block)
        precondition(liveEnd?.deferred == false && liveEnd?.turns.last?.status == "interrupted",
                     "A newly appended terminal must be checked before a large cold replay")
    }
}
