import Foundation
import UserNotifications

@main struct ThreadNotificationChecks {
    static func main() throws {
        let suite = "PlusCodex.ThreadNotificationChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ThreadNotificationPreferences(defaults: defaults)
        func task(thread: String, turn: String?) -> ThreadActivity {
            ThreadActivity(id: thread, title: "작업", runtime: "active",
                latestTurn: turn.flatMap { ThreadTurnState(key: $0, value: [
                    "turnId": $0, "status": "inProgress", "turnStartedAtMs": 1000
                ]) }, unread: false, updatedAt: 1)
        }
        let first = task(thread: "one", turn: "first")
        let next = task(thread: "one", turn: "next")
        let other = task(thread: "two", turn: "first")
        defaults.set(["one"], forKey: "mutedThreadNotifications")
        precondition(preferences.enabled(first), "Legacy chat mutes must not mute a new task")
        preferences.setEnabled(false, for: first)
        precondition(!preferences.enabled(first) && preferences.enabled(next) && preferences.enabled(other),
                     "Muting a task must not mute the next turn or another chat")
        let restored = ThreadNotificationPreferences(defaults: defaults)
        precondition(!restored.enabled(first) && restored.enabled(next))
        var completedFirst = first
        completedFirst.runtime = "idle"
        completedFirst.unread = true
        completedFirst.updatedAt = 42
        completedFirst.latestTurn?.status = "completed"
        precondition(!restored.enabled(completedFirst), "Completion and refresh must retain the same task's mute")
        let originalNotificationScope = ThreadNotificationPreferences.scope(for: first)
        preferences.setEnabled(false, for: next)
        preferences.setEnabled(true, for: next)
        precondition(!preferences.enabled(scope: originalNotificationScope) && preferences.enabled(next),
                     "An old notification retry must use its original task's mute")
        preferences.setEnabled(true, for: first)
        precondition(preferences.enabled(first))
        var uncertain = first
        uncertain.stateConfirmed = false
        precondition(!preferences.hasEnabledOverride(in: [completedFirst, uncertain, other]))
        precondition(preferences.hasEnabledOverride(in: [first], matching: originalNotificationScope))
        precondition(!preferences.hasEnabledOverride(in: [next], matching: originalNotificationScope),
                     "Pending permission checks cannot transfer to another turn")
        let unknown = task(thread: "one", turn: nil)
        preferences.setEnabled(false, for: unknown)
        precondition(preferences.enabled(unknown) && preferences.enabled(next),
                     "Missing turn metadata must not create a chat-wide mute")

        let settings = NotificationSettings(defaults: defaults)
        let inherited = task(thread: "default", turn: "one")
        let inheritedNext = task(thread: "default", turn: "two")
        var defaultChanges = 0
        let observer = NotificationCenter.default.addObserver(forName: .threadNotificationPreferenceChanged,
                                                               object: nil, queue: nil) { notification in
            if notification.object == nil { defaultChanges += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        settings.setEnabled(false, for: .completion)
        precondition(defaultChanges == 1, "A default change must immediately refresh menu task rows")
        settings.setEnabled(false, for: .completion)
        precondition(defaultChanges == 1, "An unchanged default must not refresh task rows again")
        precondition(!preferences.enabled(inherited) && !preferences.enabled(inheritedNext)
            && !preferences.enabled(other) && !preferences.enabled(unknown),
            "Unselected tasks and missing scopes inherit the disabled default")
        precondition(preferences.enabled(first) && preferences.enabled(next),
                     "Explicit ON choices remain on when the global default turns off")
        preferences.setEnabled(true, for: inherited)
        precondition(preferences.enabled(inherited) && !preferences.enabled(inheritedNext),
                     "Manual ON overrides the disabled default for only this turn")
        let originalScope = ThreadNotificationPreferences.scope(for: inherited)
        let restoredOverride = ThreadNotificationPreferences(defaults: defaults)
        precondition(restoredOverride.enabled(scope: originalScope)
            && !restoredOverride.enabled(inheritedNext), "Explicit ON persists after relaunch without leaking to a new turn")
        preferences.setEnabled(false, for: inherited)
        settings.setEnabled(true, for: .completion)
        precondition(!preferences.enabled(inherited) && preferences.enabled(inheritedNext),
                     "Explicit OFF remains off when the default turns on")
        preferences.setEnabled(true, for: other) // Store ON even when the default is already ON.
        settings.setEnabled(false, for: .completion)
        precondition(preferences.enabled(other) && !preferences.enabled(inheritedNext),
                     "An explicit choice matching the old default must survive a later default change")
        let choicesBeforeMissingTurn = defaults.dictionary(forKey: "turnNotificationOverrides.v2") as? [String: Bool]
        preferences.setEnabled(true, for: unknown)
        precondition(!preferences.enabled(unknown)
            && defaults.dictionary(forKey: "turnNotificationOverrides.v2") as? [String: Bool] == choicesBeforeMissingTurn,
            "A missing turn must neither override the default nor save a chat-wide choice")

        let legacy = task(thread: "legacy", turn: "muted")
        let legacyScope = ThreadNotificationPreferences.scope(for: legacy)!
        defaults.set([legacyScope], forKey: "mutedTurnNotifications.v1")
        settings.setEnabled(true, for: .completion)
        precondition(!restoredOverride.enabled(legacy), "Previously saved per-turn mutes must still be honored")
        preferences.setEnabled(true, for: legacy)
        precondition(restoredOverride.enabled(legacy), "An explicit ON may override a legacy mute")
        precondition(defaults.stringArray(forKey: "mutedTurnNotifications.v1") == [legacyScope],
                     "Legacy records must remain intact for rollback")
        let raw: [String: Any] = ["id": 42, "method": "item/commandExecution/requestApproval",
                                 "params": ["command": "echo test", "cwd": "/tmp"]]
        let request = ThreadActivityMonitor.pendingRequests(in: [raw]).first!
        precondition(request.kind == .approval)
        var completed = raw
        completed["completed"] = true
        precondition(ThreadActivityMonitor.pendingRequests(in: [completed]).isEmpty)
        checkCodexBannerSessions()
        checkAPIKeyNotifications()
        try checkExplicitLogout()
        checkCodexSubmissionGeneration(defaults: defaults)
        checkReadCleanup()
        checkImmediateReadCleanup()
        checkApprovalFallbackSettings()
        print("PASS: inherited task defaults, explicit ON/OFF persistence, new-turn isolation, legacy mutes, retry scopes, missing-turn guards")
    }

    private static func checkApprovalFallbackSettings() {
        let suite = "PlusCodex.approval-fallback.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = ["notifications.approval.enabled", "notifications.appApproval.enabled", "notifications.completion.enabled"]
        let preferences = ThreadNotificationPreferences(defaults: defaults)
        let dispatcher = AppNotifications(settings: NotificationSettings(defaults: defaults),
                                          threadPreferences: preferences, resetDefaults: defaults)
        defaults.set(true, forKey: keys[2])
        for general in [false, true] {
            for app in [false, true] {
                defaults.set(general, forKey: keys[0])
                defaults.set(app, forKey: keys[1])
                for delay in [0.25, 0.5, 0.75] {
                    var tracker = AttentionTracker(preferences: preferences)
                    var row = ThreadActivity(id: "approval", title: "", runtime: "active",
                        activeFlags: ["waitingOnApproval"], unread: false, updatedAt: 0)
                    _ = tracker.update([row], connected: true, now: 0)
                    var events = tracker.update([row], connected: true, now: min(delay, 0.5))
                    row.pendingRequests = [PendingThreadRequest(identity: "first", kind: .appApproval)]
                    events += tracker.update([row], connected: true, now: delay)
                    let allowed = events.filter {
                        dispatcher.isThreadNotificationEnabled($0.kind == .approval ? .approval : .appApproval, scope: nil)
                    }
                    let expected: [ThreadAttentionKind] = delay >= 0.5 && general ? [.approval] : app ? [.appApproval] : []
                    precondition(allowed.map(\.kind) == expected, "A disabled fallback must not consume an app approval")
                    precondition(tracker.update([row], connected: true, now: 1).isEmpty)
                    row.pendingRequests.insert(.init(identity: "second", kind: .appApproval))
                    precondition(tracker.update([row], connected: true, now: 2).map(\.requestIdentity) == ["second"])
                }
            }
        }
        print("PASS: delayed app approvals respect all four combinations of notification settings")
    }

    private static func checkCodexBannerSessions() {
        let id = UUID().uuidString, previous = UUID(), login = UUID(), next = UUID()
        let workspace = ThreadRecordScope.activityAccount("test@example.com", .init(userID: "user", accountID: "A"))
        let other = ThreadRecordScope.activityAccount("test@example.com", .init(userID: "user", accountID: "B"))
        func request(_ info: [String: Any], _ prefix: String = "completion") -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            content.userInfo = info
            return UNNotificationRequest(identifier: "\(prefix)-\(id)-\(UUID().uuidString)", content: content, trigger: nil)
        }
        func banner(_ workspace: String, _ session: UUID) -> UNNotificationRequest {
            request(["threadID": id, "threadProvider": "codex", "codexWorkspace": workspace,
                     "codexActivitySession": session.uuidString])
        }
        let pending = banner(workspace, previous), delivered = banner(workspace, previous)
        let foreign = banner(other, previous)
        let legacy = request(["threadID": id], "failure")
        let oldURL = request(["threadID": id, "threadURL": "codex://threads/\(id)"])
        let oldSession = request(["threadID": id, "codexActivitySession": previous.uuidString])
        let unrelated = [request(["updateAvailable": true], "update"), request(["resetAt": 100], "reset"),
                         request(["threadID": id, "threadURL": "antigravity://conversations/\(id)"], "attention")]
            + [AIProvider.gemini, .claude, .grok].map {
                request(["threadID": id, "threadProvider": $0.rawValue, "threadURL": "codex://threads/\(id)"], "attention")
            }
        var queries: [([UNNotificationRequest]) -> Void] = []
        var removed: [String] = []
        let notifications = AppNotifications(readPendingResets: { $0([]) }, readThreadRequests: { queries.append($0) },
            removeThreadRequests: { removed += $0 })
        func drain() { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        func checkRemoval(_ expected: [UNNotificationRequest]) {
            drain()
            precondition(removed.sorted() == expected.map(\.identifier).sorted())
            removed.removeAll()
        }

        notifications.start()
        let startup = queries.removeFirst()
        startup([pending, legacy] + unrelated)
        startup([delivered, oldSession, oldURL])
        checkRemoval([legacy, oldSession, oldURL])
        precondition(!notifications.isCurrentSession(delivered))
        notifications.selectCodexAccount(.workspace(workspace, generation: login, verified: true))
        let verified = queries.removeFirst()
        verified([pending, foreign] + unrelated)
        verified([delivered])
        checkRemoval([foreign])
        precondition(notifications.isCurrentSession(delivered) && unrelated.allSatisfy(notifications.isCurrentSession))
        precondition(notifications.isCurrentSession(request(["codexActivitySession": login.uuidString])))

        notifications.selectCodexAccount(.workspace(workspace, generation: login, verified: false))
        precondition(queries.isEmpty && !notifications.isCurrentSession(delivered))
        verified([pending, delivered])
        checkRemoval([])
        notifications.selectCodexAccount(.workspace(workspace, generation: login, verified: true))
        precondition(queries.isEmpty && notifications.isCurrentSession(delivered))

        notifications.selectCodexAccount(.workspace(other, generation: next, verified: true))
        let switched = queries.removeFirst()
        let b = banner(other, next)
        switched([pending, b, foreign] + unrelated)
        switched([delivered])
        checkRemoval([pending, delivered])
        notifications.selectCodexAccount(.signedOut)
        let logout = queries.removeFirst()
        logout([b] + unrelated)
        checkRemoval([b])
        let newLogin = UUID(), fresh = banner(workspace, newLogin)
        notifications.selectCodexAccount(.workspace(workspace, generation: newLogin, verified: true))
        logout([pending, fresh] + unrelated)
        switched([delivered, fresh])
        checkRemoval([pending, delivered])
        precondition(notifications.isCurrentSession(fresh) && !notifications.isCurrentSession(delivered))
        print("PASS: same-workspace relaunch and renewal preserve pending/delivered banners; logout, workspace changes and legacy cleanup")
    }

    private static func checkAPIKeyNotifications() {
        let suite = "PlusCodex.APIKeyNotifications.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let thread = UUID().uuidString
        CodexWakeSettings(defaults: defaults).recordThreadID(thread)
        let chat = AppNotifications.CodexBannerAccount.workspace("chat", generation: UUID(), verified: true)
        let api = AppNotifications.CodexBannerAccount.workspace("api", generation: UUID(), verified: true, apiKey: true)
        var queries: [([UNNotificationRequest]) -> Void] = []
        var removed: [String] = []
        var tasks: [UNNotificationRequest] = []
        var authorizationReads = 0
        var held: (request: UNNotificationRequest, finish: (Error?) -> Void)?
        let notifications = AppNotifications(settings: NotificationSettings(defaults: defaults),
            threadPreferences: ThreadNotificationPreferences(defaults: defaults), resetDefaults: defaults,
            readResetAuthorization: { authorizationReads += 1; $0(true) },
            addReset: { held = ($0, $1) },
            readThreadRequests: { queries.append($0) }, removeThreadRequests: { removed += $0 },
            addThreadRequest: { tasks.append($0); $1(nil) },
            currentAuthRevision: { CodexAuthRevision(modifiedAt: nil, size: nil, fileNumber: nil) })
        func drain() { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        func request(_ id: String, _ info: [String: Any] = [:]) -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            content.userInfo = info
            return UNNotificationRequest(identifier: id, content: content, trigger: nil)
        }
        let usage = ["quota-old", "reset-primary", "reset-secondary", "reset-primary-account-1",
                     "reset-secondary-account-2", "reset-credit-expiry-old"].map { request($0) }
        let unrelated = [request("update-1", ["updateAvailable": true]), request("reset-primaryOther"),
                         request("quota-foreign", ["threadProvider": "gemini"]),
                         request("attention-other", ["threadProvider": "claude", "threadID": thread])]
        let account = CodexAccount(email: "fixture@example.com", planType: "plus")
        let low = Quota(primary: QuotaWindow(usedPercent: 95, windowDurationMins: 300, resetsAt: nil), secondary: nil)
        var row = ThreadActivity(id: thread, title: "Fixture", runtime: "idle",
            latestTurn: ThreadTurnState(key: "turn", id: "turn", status: "completed"), unread: true, updatedAt: 1)
        var validations = 0
        notifications.onValidateCodexLogin = {
            precondition(Thread.isMainThread)
            validations += 1
        }
        notifications.selectCodexAccount(chat)
        queries.removeFirst()(usage)
        notifications.completed(row)
        notifications.checkThresholds(low, account: account)
        drain()
        precondition(tasks.isEmpty && removed.isEmpty && usage.allSatisfy(notifications.isCurrentSession))
        guard let late = held, late.request.identifier.hasPrefix("quota-") else {
            preconditionFailure("Expected an in-flight ChatGPT quota notification")
        }
        held = nil

        notifications.selectCodexAccount(api)
        notifications.checkThresholds(low, account: account)
        row.apiKeyScope = "api"
        notifications.completed(row)
        row.runtime = "waitingOnApproval"
        row.latestTurn = ThreadTurnState(key: "next", id: "next", status: "inProgress")
        notifications.attentionNeeded(ThreadAttentionEvent(activity: row, kind: .approval, requestIdentity: "approval"))
        precondition(tasks.count == 2 && tasks[0].identifier.hasPrefix("completion-")
            && tasks[1].identifier.hasPrefix("attention-"), "The ChatGPT wake ID must not suppress API tasks")
        let snapshot = queries.removeFirst()
        snapshot(Array(usage.prefix(3)) + unrelated)
        snapshot(Array(usage.dropFirst(3)) + tasks)
        drain()
        precondition(authorizationReads == 1 && removed.sorted() == usage.map(\.identifier).sorted())
        precondition(usage.allSatisfy { !notifications.isCurrentSession($0) })
        precondition(unrelated.allSatisfy(notifications.isCurrentSession) && validations == 0)
        late.finish(nil)
        drain()
        precondition(removed.count == usage.count + 1 && removed.last == late.request.identifier,
                     "A quota add accepted after both cleanup snapshots must also be removed")
        precondition(tasks.allSatisfy(notifications.isCurrentSession) && validations == 2)
        notifications.onValidateCodexLogin = { [weak notifications] in
            precondition(Thread.isMainThread)
            notifications?.selectCodexAccount(chat)
        }
        precondition(!notifications.isCurrentSession(tasks[0]), "Validate login before accepting a task interaction")
        snapshot(usage)
        drain()
        precondition(usage.allSatisfy(notifications.isCurrentSession) && removed.count == usage.count + 1,
                     "A stale API cleanup callback must not remove ChatGPT alerts after switching back")
        print("PASS: API quota cleanup, delayed submission, wake ID isolation and task interaction validation")
    }

    private static func checkExplicitLogout() throws {
        let cli = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: cli) }
        func status(_ message: String, exit: Int) throws -> Bool {
            let script = """
            #!/bin/sh
            [ "$1 $2" = "login status" ] || exit 2
            echo '\(message)' >&2
            exit \(exit)
            """
            try Data(script.utf8).write(to: cli)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
            return AppDelegate.codexIsSignedOut(binary: cli.path)
        }
        let logout = try status("Not logged in", exit: 1)
        let failure = try status("Could not check credentials", exit: 1)
        let active = try status("Logged in", exit: 0)
        precondition(logout && !failure && !active && !AppDelegate.codexIsSignedOut(binary: nil))
    }

    private static func checkCodexSubmissionGeneration(defaults: UserDefaults) {
        let settings = NotificationSettings(defaults: defaults)
        settings.setEnabled(true, for: .completion)
        var sent: [(UNNotificationRequest, (Error?) -> Void)] = []
        var removed: [String] = []
        let notifications = AppNotifications(settings: settings, threadPreferences: ThreadNotificationPreferences(defaults: defaults),
            resetDefaults: defaults, readThreadRequests: { _ in }, removeThreadRequests: { removed += $0 },
            addThreadRequest: { sent.append(($0, $1)) })
        var retryValidations = 0
        notifications.onValidateCodexLogin = {
            precondition(Thread.isMainThread)
            retryValidations += 1
        }
        let generation = UUID()
        let active = AppNotifications.CodexBannerAccount.workspace("owner", generation: generation, verified: true)
        let suspended = AppNotifications.CodexBannerAccount.workspace("owner", generation: generation, verified: false)
        let row = ThreadActivity(id: UUID().uuidString, title: "", runtime: "idle", unread: true, updatedAt: 1)
        func drain() { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        notifications.selectCodexAccount(active)
        notifications.completed(row)
        notifications.completed(row)
        precondition(sent.count == 2 && sent[0].0.content.userInfo["codexWorkspace"] as? String == "owner")
        precondition(sent[0].0.content.userInfo["codexActivitySession"] as? String == generation.uuidString)
        notifications.selectCodexAccount(suspended)
        notifications.completed(row)
        sent[0].1(nil)
        sent[1].1(NSError(domain: "retry-fixture", code: 1))
        drain()
        precondition(sent.count == 2 && removed.isEmpty && retryValidations == 0)

        var oldLoginAdds: [(UNNotificationRequest, (Error?) -> Void)] = []
        let switched = AppNotifications(settings: settings, threadPreferences: ThreadNotificationPreferences(defaults: defaults),
            resetDefaults: defaults, readThreadRequests: { _ in }, removeThreadRequests: { removed += $0 },
            addThreadRequest: { oldLoginAdds.append(($0, $1)) })
        switched.selectCodexAccount(active)
        switched.completed(row)
        switched.completed(row)
        oldLoginAdds[0].1(NSError(domain: "retry-fixture", code: 1))
        drain()
        switched.selectCodexAccount(.workspace("other", generation: UUID(), verified: true))
        switched.selectCodexAccount(.workspace("owner", generation: UUID(), verified: true))
        oldLoginAdds[1].1(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(5.2))
        precondition(oldLoginAdds.count == 2 && removed == [oldLoginAdds[1].0.identifier])
        precondition(sent.count == 2 && retryValidations == 1, "A due retry validates login and waits for verification")
        notifications.selectCodexAccount(active)
        precondition(retryValidations == 2 && sent.count == 3 && sent[2].0.identifier == sent[1].0.identifier)
        sent[2].1(nil)
        drain()
        precondition(removed == [oldLoginAdds[1].0.identifier])
        print("PASS: in-flight completion survives renewal, verified retry resumes, A/B/A rejects late submissions and retries")
    }

    private static func checkImmediateReadCleanup() {
        let now = Date(timeIntervalSince1970: 1000)
        var activity = ThreadActivity(id: "fast-thread", title: "", runtime: "idle",
            latestTurn: ThreadTurnState(key: "turn", value: ["turnId": "turn", "status": "completed"]),
            unread: false, updatedAt: 999)
        let scope = ThreadNotificationPreferences.scope(for: activity)!
        typealias Entry = ThreadNotificationReadCleanup.Entry
        var fetched: (([Entry]) -> Void)?
        var queries = 0
        var removed: [String] = []
        let cleanup = ThreadNotificationReadCleanup(now: { now }, fetch: {
            queries += 1
            fetched = $0
        }, remove: { removed += $0 })
        func record(_ id: String, thread: String = "fast-thread", scope: String?, scheduled: Bool = false) {
            let content = UNMutableNotificationContent()
            content.userInfo["threadID"] = thread
            if let scope { content.userInfo["notificationScope"] = scope }
            let trigger = scheduled ? UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false) : nil
            cleanup.recordSubmission(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
        for id in ["completion", "failure", "attention"] { record(id, scope: scope) }
        record("next-turn", scope: "fast-thread:next")
        record("other-chat", thread: "other", scope: scope)
        record("no-scope", scope: nil)
        record("scheduled", scope: scope, scheduled: true)
        activity.stateConfirmed = false
        cleanup.read(activity)
        precondition(removed.isEmpty && queries == 0)
        activity.stateConfirmed = true
        activity.runtime = "active"
        cleanup.read(activity)
        precondition(removed.isEmpty, "An active turn must not lose alerts before delivery is verified")
        activity.runtime = "idle"
        cleanup.read(activity)
        precondition(Set(removed) == ["completion", "failure", "attention"] && queries == 0,
                     "Known completed-turn IDs must clear synchronously before any OS query")
        cleanup.read(activity)
        precondition(removed.count == 3, "Repeated reads must not repeat the immediate removal")
        let deadline = Date().addingTimeInterval(0.05)
        while Date() < deadline { _ = RunLoop.main.run(mode: .default, before: deadline) }
        precondition(queries == 1)
        fetched!([Entry(identifier: "before-relaunch", userInfo: ["threadID": activity.id,
            "notificationScope": scope], deliveredAt: now)])
        let finish = Date().addingTimeInterval(0.05)
        while Date() < finish { _ = RunLoop.main.run(mode: .default, before: finish) }
        precondition(Set(removed) == ["completion", "failure", "attention", "before-relaunch"],
                     "Notifications from before relaunch must still use the snapshot fallback")

        var boundedRemoved: [String] = []
        let bounded = ThreadNotificationReadCleanup(now: { now }, fetch: { _ in }, remove: { boundedRemoved += $0 })
        for index in 0..<513 {
            let content = UNMutableNotificationContent()
            content.userInfo = ["threadID": activity.id, "notificationScope": scope]
            bounded.recordSubmission(UNNotificationRequest(identifier: "bounded-\(index)", content: content, trigger: nil))
        }
        bounded.read(activity)
        precondition(boundedRemoved.count == 512, "Fast cleanup metadata must remain bounded")
        print("PASS: immediate task-read removal before OS lookup, next-turn/other-chat isolation, pending guards, restart fallback and bounded metadata")
    }

    private static func checkReadCleanup() {
        let now = Date(timeIntervalSince1970: 1000)
        let thread = UUID().uuidString
        let turn = "read-turn"
        var readTask = ThreadActivity(id: thread, title: "읽은 작업", runtime: "idle",
            latestTurn: ThreadTurnState(key: turn, value: ["turnId": turn, "status": "completed"]),
            unread: false, updatedAt: 999)
        let scope = ThreadNotificationPreferences.scope(for: readTask)!
        typealias Entry = ThreadNotificationReadCleanup.Entry
        let entries = [
            Entry(identifier: "completion", userInfo: ["threadID": thread, "notificationScope": scope], deliveredAt: now),
            Entry(identifier: "failure", userInfo: ["threadID": thread, "notificationScope": scope], deliveredAt: now),
            Entry(identifier: "attention", userInfo: ["threadID": thread, "notificationScope": scope], deliveredAt: now),
            Entry(identifier: "other", userInfo: ["threadID": "other", "notificationScope": scope], deliveredAt: now),
            Entry(identifier: "next-turn", userInfo: ["threadID": thread, "notificationScope": thread + ":next"], deliveredAt: now),
            Entry(identifier: "late", userInfo: ["threadID": thread, "notificationScope": scope], deliveredAt: now.addingTimeInterval(1)),
            Entry(identifier: "legacy", userInfo: ["threadID": thread], deliveredAt: now),
            Entry(identifier: "quota", userInfo: [:], deliveredAt: now)
        ]
        var queries = 0
        var fetched: (([Entry]) -> Void)?
        var removed: [String] = []
        let cleanup = ThreadNotificationReadCleanup(now: { now }, fetch: {
            queries += 1
            fetched = $0
        }, remove: { removed += $0 })
        func drain() {
            let deadline = Date().addingTimeInterval(0.05)
            while Date() < deadline { _ = RunLoop.main.run(mode: .default, before: deadline) }
        }
        func request(_ scope: String) -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            content.userInfo = ["threadID": thread, "notificationScope": scope]
            return UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        }
        readTask.stateConfirmed = false
        cleanup.read(readTask)
        drain()
        precondition(queries == 0 && !cleanup.wasRead(request(scope)), "Unconfirmed states must not clear alerts")
        readTask.stateConfirmed = true
        cleanup.read(readTask)
        cleanup.read(readTask)
        drain()
        precondition(queries == 1, "Repeated read events must share one OS query")
        precondition(cleanup.wasRead(request(scope)) && !cleanup.wasRead(request(thread + ":next")),
                     "Late submission and retry suppression must not leak into the next turn")
        fetched!(entries)
        drain()
        precondition(Set(removed) == ["completion", "failure", "attention", "legacy"],
                     "Only the read task's existing alerts may be deleted")
        precondition(!ThreadNotificationReadCleanup.matches(entries[0], threadID: thread, scope: nil, readAt: now),
                     "A missing turn ID must not clear scoped alerts speculatively")
        var running = readTask
        running.runtime = "active"
        running.latestTurn = ThreadTurnState(key: "running", value: ["turnId": "running", "status": "inProgress"])
        cleanup.read(running)
        precondition(!cleanup.wasRead(request(ThreadNotificationPreferences.scope(for: running)!)),
                     "Reading a running task must not silence its eventual completion")
        drain()
        fetched!([])
        drain()
        print("PASS: task-read alert cleanup, batched queries, delayed delivery guards and new-turn isolation")
    }
}
