import AppKit
import SQLite3

private final class ActivityPointerWindow: NSWindow {
    var pointer = NSPoint(x: -20, y: -20)
    override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
}

@main
struct ActivityChecks {
    static func main() throws {
        try checkSilentTurnRecovery()
        try checkConnectedWorkspaceResume()
        for runtime in ["idle", "active"] {
            var row = ThreadActivity(id: "normal", title: "Task", runtime: runtime, unread: false, updatedAt: 0)
            precondition(!row.isWaitingForApproval && row.isRunning == (runtime == "active"))
            for flag in ["waiting_on_approval", "WAITING-for-PERMISSION", "awaitingApproval"] {
                row.activeFlags = [flag]
                precondition(row.isWaitingForApproval && row.isRunning,
                             "Standard runtime values must still respect approval flags")
            }
        }
        precondition(ThreadRecoveryPolicy.shouldRefreshReadState(runtime: "idle", unread: true,
            awaitingSnapshot: false, recoveryDue: false))
        precondition(!ThreadRecoveryPolicy.shouldRefreshReadState(runtime: "idle", unread: false,
            awaitingSnapshot: false, recoveryDue: true))
        precondition(!ThreadRecoveryPolicy.shouldRefreshReadState(runtime: "active", unread: true,
            awaitingSnapshot: false, recoveryDue: true))
        precondition(!ThreadRecoveryPolicy.shouldRefreshReadState(runtime: "idle", unread: true,
            awaitingSnapshot: true, recoveryDue: false))
        precondition(ThreadRecoveryPolicy.shouldRefreshReadState(runtime: nil, unread: nil,
            awaitingSnapshot: true, recoveryDue: true))
        precondition(ThreadRecoveryPolicy.shouldRefreshReadState(runtime: nil, unread: nil,
            awaitingSnapshot: false, recoveryDue: true),
            "A lost first snapshot must retry even when no activity row has ever been created")
        precondition(!ThreadRecoveryPolicy.shouldRefreshReadState(runtime: nil, unread: nil,
            awaitingSnapshot: false, recoveryDue: false),
            "Missing initial metadata must not cause a request on every five-second poll")
        precondition(ThreadRecoveryPolicy.shouldRefreshReadState(runtime: "active", unread: false,
            awaitingSnapshot: true, recoveryDue: true),
            "Reconnecting running tasks must remain eligible for recovery")
        let id = "01a0aa9a-48f3-7971-bbf0-1af8c1985b3c"
        var activity = ThreadActivity(id: id, title: "작업", runtime: "active", unread: false, updatedAt: 0)
        precondition(activity.isVisible && activity.isRunning)
        precondition(activity.url?.absoluteString == "codex://threads/\(id)")
        activity.runtime = "idle"
        precondition(!activity.isVisible)
        activity.unread = true
        precondition(activity.isVisible && !activity.isRunning)
        let readEvent: [String: Any] = ["type": "broadcast", "method": "thread-read-state-changed",
            "version": 3, "params": ["hostId": "local", "conversationId": id, "hasUnreadTurn": false]]
        let read = ThreadActivityMonitor.readStateChange(from: readEvent)
        precondition(read?.id == id && read?.unread == false)
        let otherID = UUID().uuidString
        let followed: Set<String> = [id, otherID]
        let reset: [String: Any] = ["type": "broadcast", "method": "ipc-connection-reset",
                                    "version": 1, "params": [:]]
        precondition(ThreadActivityMonitor.refollowIDs(for: reset, followed: followed,
                                                       clientID: "local-client") == followed.sorted())
        let requested: [String: Any] = ["type": "broadcast", "method": "thread-stream-following-status-requested",
                                        "version": 1, "sourceClientId": "owner",
                                        "params": ["hostId": "local", "conversationId": id]]
        precondition(ThreadActivityMonitor.refollowIDs(for: requested, followed: followed,
                                                       clientID: "local-client") == [id])
        var invalidRequest = requested
        invalidRequest["sourceClientId"] = "local-client"
        precondition(ThreadActivityMonitor.refollowIDs(for: invalidRequest, followed: followed,
                                                       clientID: "local-client").isEmpty)
        invalidRequest = requested
        invalidRequest["version"] = 2
        precondition(ThreadActivityMonitor.refollowIDs(for: invalidRequest, followed: followed,
                                                       clientID: "local-client").isEmpty)
        invalidRequest = requested
        invalidRequest["params"] = ["hostId": "remote", "conversationId": id]
        precondition(ThreadActivityMonitor.refollowIDs(for: invalidRequest, followed: followed,
                                                       clientID: "local-client").isEmpty)
        activity.unread = read!.unread
        precondition(!activity.isVisible, "Completed tasks disappear when read")
        activity.runtime = "active"
        precondition(activity.isVisible, "Reading must not hide running tasks")
        var unsupported = readEvent
        unsupported["version"] = 99
        precondition(ThreadActivityMonitor.readStateChange(from: unsupported) == nil)
        activity.runtime = "unknown"
        precondition(!activity.isVisible)
        let invalid = ThreadActivity(id: "invalid/path", title: "", runtime: "idle", unread: true, updatedAt: 0)
        precondition(invalid.url == nil)

        var receipts = ThreadActivityReadReceipts()
        var completed = ThreadActivity(id: id, title: "완료", runtime: "idle", unread: true, updatedAt: 10)
        receipts.acknowledge(completed)
        precondition(receipts.visibleRows([completed]).isEmpty)
        precondition(receipts.visibleRows([completed]).isEmpty, "Stale unread snapshots must not restore opened results")
        completed.updatedAt = 11
        precondition(receipts.visibleRows([completed]).count == 1, "New results must reappear")
        receipts.acknowledge(completed)
        completed.runtime = "active"
        precondition(receipts.visibleRows([completed]).count == 1)
        receipts.acknowledge(completed)
        completed.runtime = "idle"
        precondition(receipts.visibleRows([completed]).count == 1, "Opening running tasks must not hide their completion")

        var externallyCompleted = ThreadActivity(id: id, title: "외부에서 완료 확인", runtime: "idle",
                                                  unread: true, updatedAt: 20)
        receipts.markCompleted(externallyCompleted)
        precondition(receipts.visibleRows([externallyCompleted]).count == 1)
        receipts.acknowledgeExternally(externallyCompleted)
        precondition(receipts.visibleRows([externallyCompleted]).isEmpty,
                     "Codex에서 읽은 완료 작업은 메뉴바에서 사라져야 합니다")
        receipts.markCompleted(externallyCompleted)
        precondition(receipts.visibleRows([externallyCompleted]).isEmpty,
                     "A delayed completion must not restore an acknowledged result")
        externallyCompleted.unread = false
        receipts.acknowledgeExternally(externallyCompleted)
        precondition(receipts.visibleRows([externallyCompleted]).isEmpty,
                     "Repeated read receipts must remain effective")
        externallyCompleted.unread = true
        externallyCompleted.updatedAt = 21
        precondition(receipts.visibleRows([externallyCompleted]).count == 1,
                     "새로 갱신된 완료 작업은 다시 표시되어야 합니다")

        _ = NSApplication.shared
        var turnReceipts = ThreadActivityReadReceipts()
        var readTurn = externallyCompleted
        readTurn.latestTurn = ThreadTurnState(key: "read", value: ["turnId": "read", "status": "completed"])
        let receiptSuite = "PlusCodex.receipts.\(UUID().uuidString)"
        let receiptDefaults = UserDefaults(suiteName: receiptSuite)!
        defer { receiptDefaults.removePersistentDomain(forName: receiptSuite) }
        var persisted = ThreadActivityReadReceipts(defaults: receiptDefaults)
        persisted.acknowledge(readTurn)
        var restored = ThreadActivityReadReceipts(defaults: receiptDefaults)
        precondition(restored.visibleRows([readTurn]).isEmpty, "Read turns must stay hidden after relaunch")
        restored.forget(readTurn.id)
        var forgotten = ThreadActivityReadReceipts(defaults: receiptDefaults)
        precondition(forgotten.visibleRows([readTurn]).count == 1)
        var uncertain = readTurn
        uncertain.stateConfirmed = false
        forgotten.acknowledge(uncertain)
        precondition(forgotten.visibleRows([uncertain]).count == 1,
                     "Unconfirmed state must not be treated as read completion")
        precondition(uncertain.statusLabel == L10n.text("작업 상태 확인 불가"))
        turnReceipts.acknowledge(readTurn)
        readTurn.updatedAt += 100
        turnReceipts.markCompleted(readTurn)
        precondition(turnReceipts.visibleRows([readTurn]).isEmpty)
        turnReceipts.forget(readTurn.id)
        turnReceipts.markCompleted(readTurn)
        turnReceipts.forget(readTurn.id)
        precondition(turnReceipts.visibleRows([]).isEmpty)
        let empty = ThreadActivityView(activities: [])
        precondition(empty.frame.height == 0 && empty.subviews.first is NSScrollView)
        let populated = ThreadActivityView(activities: [activity])
        precondition(populated.frame.height == 42)
        precondition(populated.subviews.first is NSScrollView)
        empty.update(activities: [], connected: false)
        precondition(empty.frame.height == 0,
                     "An empty list must not reserve a connection recovery banner")
        precondition(empty.subviews.compactMap { $0 as? NSTextField }.allSatisfy(\.isHidden))
        empty.update(activities: [], preserveHeight: true, connected: false, incompatible: true)
        precondition(empty.frame.height == 0,
                     "Even an incompatible connection must not expand an empty task section")
        empty.update(activities: [], connected: true)
        precondition(empty.frame.height == 0)
        populated.update(activities: [uncertain], connected: true)
        precondition(populated.frame.height == 64,
                     "Per-task snapshot recovery must stay visible on a healthy connection")
        precondition(populated.subviews.compactMap { $0 as? NSTextField }.contains { !$0.isHidden })
        populated.update(activities: [], preserveHeight: true, connected: false)
        precondition(populated.frame.height == 0,
                     "Removing the last recovering task must also remove its banner immediately")
        populated.update(activities: [activity], connected: false)
        precondition(populated.frame.height == 64, "A disconnected nonempty list still warns")
        populated.update(activities: [activity], connected: true)
        precondition(populated.frame.height == 42)
        let scroll = populated.subviews.first as! NSScrollView
        let originalRow = scroll.documentView!.subviews.first!
        activity.runtime = "idle"
        activity.unread = true
        populated.update(activities: [activity], preserveHeight: true)
        precondition(scroll.documentView!.subviews.first === originalRow,
                     "Completion must update the existing row")
        precondition((originalRow as! ThreadActivityButton).accessibilityLabel()?.contains("완료") == true)
        populated.update(activities: [], preserveHeight: true)
        precondition(populated.frame.height == 0 && scroll.documentView!.subviews.isEmpty)
        populated.update(activities: [activity], preserveHeight: true)
        precondition(scroll.documentView!.subviews.count == 1 && populated.frame.height == 42)
        let overflowActivities = (0..<8).map { index in
            ThreadActivity(id: UUID().uuidString, title: "작업 \(index)", runtime: "active",
                           unread: false, updatedAt: Double(index))
        }
        populated.update(activities: overflowActivities)
        checkSingleHover(overflowActivities)
        precondition(!scroll.hasVerticalScroller && !scroll.hasHorizontalScroller,
                     "Overflow must not reveal an indicator over the notification controls")
        let lastRow = scroll.documentView!.subviews.compactMap { $0 as? ThreadActivityButton }
            .max { $0.frame.maxY < $1.frame.maxY }!
        precondition(!scroll.documentVisibleRect.intersects(lastRow.frame))
        scroll.documentView!.scroll(lastRow.frame.origin)
        precondition(scroll.documentVisibleRect.contains(lastRow.frame),
                     "Hiding the indicator must not prevent reaching the last task")
        populated.update(activities: overflowActivities, preserveHeight: true)
        precondition(scroll.documentVisibleRect.contains(lastRow.frame) && !scroll.hasVerticalScroller,
                     "Live refresh must preserve the scrolled position without restoring the indicator")
        let remaining = Array(overflowActivities.dropFirst().reversed())
        populated.update(activities: [activity] + remaining, preserveHeight: true)
        let labels = scroll.documentView!.subviews.compactMap { $0 as? ThreadActivityButton }
            .sorted { $0.frame.minY < $1.frame.minY }.compactMap { $0.accessibilityLabel() }
        let expected = Array(overflowActivities.dropFirst()) + [activity]
        precondition(labels.count == expected.count && zip(labels, expected).allSatisfy { $0.hasSuffix($1.title) },
                     "Tracking must preserve surviving rows and append new tasks in arrival order")
        populated.update(activities: [activity], preserveHeight: true)
        precondition(scroll.contentView.bounds.origin == .zero,
                     "Shrinking the list must restore a valid scroll position")
        let row = ThreadActivityButton(activity: activity,
            frame: NSRect(x: 0, y: 0, width: 276, height: 34))
        row.layout()
        precondition(row.testHookShimmerIconBounds == ThreadActivityButton.navigationIconPath.boundingBoxOfPath,
                     "The white sweep must follow the exact navigation icon outline")
        let bell = row.subviews.compactMap { $0 as? NSButton }.first!
        precondition(row.testHookShimmerIconBounds.minX > 0 && row.testHookShimmerIconBounds.maxX < 36)
        precondition(row.testHookShimmerFrame.maxX < bell.frame.minX,
                     "The notification button must stay outside the shimmer region")
        row.testHookSetHovered(true)
        row.refreshHover()
        precondition(!row.testHookHovered, "Menu highlight changes must clear stale hover")
        row.testHookSetHovered(true)
        row.updateTrackingAreas()
        precondition(!row.testHookHovered, "Detached tracking areas must clear stale hover")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 60),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView?.addSubview(row)
        let motionAllowed = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var running = ThreadActivity(id: id, title: "작업", runtime: "active",
            latestTurn: ThreadTurnState(key: "long", id: "long", status: "inProgress"),
            unread: false, updatedAt: 1)
        row.update(activity: running)
        precondition(row.testHookShimmerAnimating == motionAllowed)
        running.stateConfirmed = false
        running.isQuietHistoryTurn = true
        row.update(activity: running)
        precondition(row.testHookShimmerAnimating == motionAllowed, "Silence alone must not stop the sweep")
        running.isQuietHistoryTurn = false
        row.update(activity: running)
        precondition(!row.testHookShimmerAnimating, "A pending snapshot cannot animate a retained row")
        running.isQuietHistoryTurn = true
        row.update(activity: running)
        precondition(row.testHookShimmerAnimating == motionAllowed, "A complete read restores the sweep")
        row.update(activity: activity)
        precondition(!row.testHookShimmerAnimating, "An unread completion must stop the sweep")
        row.testHookSetHovered(true)
        row.removeFromSuperview()
        precondition(!row.testHookHovered, "Detaching a menu row must clear stale hover")
        print("PASS: visibility, deep links, empty/list layout")

        checkAccountDelivery()
        checkLongMetadataGap()
        checkWorkspaceRecords()
        checkHistorySession()
        checkWorkspaceResumeOwnership()

        if CommandLine.arguments.contains("--live") {
            var receivedRunning = false
            let monitor = ThreadActivityMonitor { rows, connected in
                if connected && rows.contains(where: \.isRunning) { receivedRunning = true }
            }
            monitor.start()
            let deadline = Date().addingTimeInterval(15)
            // Regression: callbacks must arrive without running the default loop mode.
            while !receivedRunning && Date() < deadline {
                _ = RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(0.1))
            }
            precondition(receivedRunning, "No running task received in menu tracking mode")
            print("PASS: live running task delivered in menu tracking mode")
        }
    }

    private static func checkHistorySession() {
        let suite = "history-session-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let email = "fixture@example.invalid"
        let a = CodexActivityPrincipal(userID: "User", accountID: "A")
        let b = CodexActivityPrincipal(userID: "User", accountID: "B")
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        let first = now
        let login = CodexAuthRevision(modifiedAt: first, size: 256, fileNumber: 1)
        let rotation = CodexAuthRevision(modifiedAt: first, size: 256, fileNumber: 2)
        func launch() -> ThreadActivityMonitor {
            ThreadActivityMonitor(defaults: defaults, eventClock: { now }) { _, _ in }
        }
        func verify(_ monitor: ThreadActivityMonitor, _ principal: CodexActivityPrincipal,
                    _ revision: CodexAuthRevision, since: Date) {
            monitor.selectAccount(email, principal: principal, authRevision: revision)
            monitor.testHookDisconnected()
            precondition(monitor.testHookLegacyHistoryNotBefore == since)
        }
        verify(launch(), a, login, since: first)
        now.addTimeInterval(10)
        let relaunched = launch()
        relaunched.selectAccount(email)
        verify(relaunched, a, login, since: first)
        relaunched.selectAccount(email, authRevision: rotation)
        now.addTimeInterval(10)
        verify(relaunched, a, rotation, since: first)
        verify(launch(), a, rotation, since: first)
        now.addTimeInterval(10)
        verify(launch(), a, login, since: now)
        now.addTimeInterval(10)
        let switched = launch()
        verify(switched, b, login, since: now)
        now.addTimeInterval(10)
        switched.selectAccount(nil)
        now.addTimeInterval(10)
        verify(switched, b, login, since: now)
        now.addTimeInterval(10)
        verify(launch(), b, .init(modifiedAt: nil, size: nil, fileNumber: nil), since: now)
        now.addTimeInterval(10)
        verify(launch(), b, login, since: now)
        let initialSession = ThreadRecordScope.apiKeySession(login, fallback: UUID())
        let renewedSession = ThreadRecordScope.apiKeySession(rotation, fallback: UUID())
        precondition(initialSession == ThreadRecordScope.apiKeySession(login, fallback: UUID()))
        precondition(initialSession != renewedSession)
        let unknown = CodexAuthRevision(modifiedAt: nil, size: nil, fileNumber: nil)
        precondition(ThreadRecordScope.apiKeySession(unknown, fallback: UUID())
                     != ThreadRecordScope.apiKeySession(unknown, fallback: UUID()))
        precondition(ThreadRecordScope.activityAccount(initialSession, .apiKey)
                     != ThreadRecordScope.activityAccount(initialSession, a))
        let api = launch()
        api.selectAccount(initialSession, principal: .apiKey, authRevision: login)
        api.testHookDisconnected()
        let apiStart = now
        now.addTimeInterval(20)
        api.selectAccount(initialSession, principal: .apiKey, authRevision: login)
        api.testHookDisconnected()
        precondition(api.testHookLegacyHistoryNotBefore == apiStart)
        api.selectAccount(renewedSession, principal: .apiKey, authRevision: rotation)
        api.testHookDisconnected()
        precondition(api.testHookLegacyHistoryNotBefore == now)
        print("PASS: workspace history boundary survives verified relaunch and rotation, rejects uncertain sessions")
    }

    private static func checkWorkspaceResumeOwnership() {
        let suite = "resume-ownership-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let email = "fixture@example.invalid"
        let a = CodexActivityPrincipal(userID: "user", accountID: "A")
        let b = CodexActivityPrincipal(userID: "user", accountID: "B")
        var rows: [ThreadActivity] = [], completed: [String] = [], read: [String] = []
        let start = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 31 * 86400 - 120)
        var now = start
        func launch() -> ThreadActivityMonitor {
            let monitor = ThreadActivityMonitor(defaults: defaults, eventClock: { now }) { incoming, _ in rows = incoming }
            monitor.onCompletion = { completed.append($0.latestTurn!.id) }
            monitor.onRead = { read.append($0.latestTurn!.id) }
            return monitor
        }
        var monitor = launch()
        let revision = CodexAuthRevision(modifiedAt: start, size: 256, fileNumber: 1)
        func apply(_ turn: String, at seconds: Double, chat: String = "chat",
                   completed: Bool = false, resumed: Bool = false, unread: Bool = false) {
            let stamp = start.addingTimeInterval(seconds).timeIntervalSince1970
            let row = ThreadActivity(id: chat, title: "fixture", runtime: completed ? "idle" : "active",
                latestTurn: ThreadTurnState(key: turn, id: turn, status: completed ? "completed" : "inProgress",
                                            startedAtMs: stamp * 1000),
                unread: unread, updatedAt: stamp)
            monitor.testHookHistorySnapshot(.init(activities: [row], readIDs: completed && !unread ? [chat] : [],
                                                  archivedIDs: [], resumedIDs: resumed ? [chat] : []))
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        monitor.selectAccount(email, principal: a, authRevision: revision)
        monitor.testHookDisconnected()
        now.addTimeInterval(20)
        apply("A-turn", at: 15, resumed: true)
        precondition(rows.count == 1)
        monitor.testHookHistorySnapshot(.init(activities: [], readIDs: [], archivedIDs: []))
        now.addTimeInterval(20)
        monitor.selectAccount(nil)
        monitor.testHookDisconnected()
        monitor.selectAccount(email, principal: b, authRevision: revision)
        apply("A-turn", at: 15)
        precondition(rows.isEmpty, "B created the chat but A resumed this turn")
        now.addTimeInterval(30)
        monitor = launch()
        monitor.selectAccount(email, principal: b, authRevision: revision)
        apply("A-turn", at: 15)
        precondition(rows.isEmpty)
        apply("A-late", at: 35)
        precondition(rows.isEmpty, "A later turn can surface in SQL only after the switch")
        apply("A-late", at: 35, completed: true)
        precondition(completed.isEmpty && read.isEmpty)
        now.addTimeInterval(31 * 86400)
        apply("other-resume", at: 31 * 86400 + 60, chat: "other-chat", resumed: true)
        let markers = defaults.stringArray(forKey: "codexResumedChats.v1") ?? []
        precondition(markers.count == 2 && markers.allSatisfy { Data(base64Encoded: $0)?.count == 32 })
        monitor = launch()
        monitor.selectAccount(email, principal: b, authRevision: revision)
        apply("A-late", at: 35, completed: true, unread: true)
        precondition(rows.isEmpty && completed.isEmpty && read.isEmpty,
                     "A new shared chat after 30 days must not uncover a previous workspace's unread title")
        apply("other", at: 10, chat: "B-owned")
        precondition(rows.map(\.id) == ["B-owned"], "Do not hide unrelated B-owned work")
        apply("B-turn", at: 50)
        precondition(rows.first?.latestTurn?.id == "B-turn")
        apply("B-turn", at: 50, completed: true)
        precondition(completed == ["B-turn"] && read == completed)
        print("PASS: changing to a resumed chat's creator does not transfer a previous turn")
    }

    private static func checkLongMetadataGap() {
        let email = UUID().uuidString
        let principal = CodexActivityPrincipal(userID: "user", accountID: "A")
        var now = Date()
        var delivered = [String]()
        let monitor = ThreadActivityMonitor(eventClock: { now }) { _, _ in }
        monitor.onArchive = { delivered.append($0) }
        func queue(_ id: String) {
            monitor.testHookHistorySnapshot(.init(activities: [], readIDs: [], archivedIDs: [id]))
        }
        func drain() { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }

        monitor.selectAccount(email)
        queue("never-verified")
        drain()
        monitor.selectAccount(email, principal: principal)
        precondition(delivered.isEmpty, "A legacy account cannot replay unverifiable callbacks")
        for index in 0..<140 { queue(String(index)) }
        monitor.selectAccount(email)
        drain()
        monitor.selectAccount(email, principal: principal)
        precondition(delivered == (12..<140).map(String.init))
        queue("expired")
        monitor.selectAccount(email)
        drain()
        now = now.addingTimeInterval(121)
        monitor.selectAccount(email, principal: principal)
        precondition(!delivered.contains("expired"))
        print("PASS: never-verified callbacks, bounded short-gap recovery and long-gap expiry")
    }

    private static func checkWorkspaceRecords() {
        let suite = "workspace-records." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let email = "same@example.invalid"
        let first = ThreadRecordScope.activityAccount(email, .init(userID: "user", accountID: "A"))
        let other = ThreadRecordScope.activityAccount(email, .init(userID: "user", accountID: "a"))
        let now = Date()
        let task = ThreadActivity(id: "chat", title: "task", runtime: "idle",
            latestTurn: .init(key: "turn", id: "turn", status: "completed",
                              startedAtMs: now.timeIntervalSince1970 * 1000),
            unread: true, updatedAt: now.timeIntervalSince1970)
        func observe(_ account: String) -> (alreadyRead: Bool, completions: Int) {
            var receipts = ThreadActivityReadReceipts(defaults: defaults, account: account)
            var tracker = CompletionTracker(defaults: defaults, account: account)
            let alreadyRead = receipts.visibleRows([task]).isEmpty
            receipts.acknowledge(task)
            var running = task
            running.runtime = "active"
            running.latestTurn?.status = "inProgress"
            _ = tracker.update([running], connected: true, now: now)
            return (alreadyRead, tracker.update([task], connected: true, now: now).count)
        }
        precondition(observe(email) == (false, 1))
        precondition(observe(first) == (false, 1))
        precondition(observe(first) == (true, 0))
        precondition(observe(other) == (false, 1))
        precondition(observe(email) == (true, 0), "Unscoped records remain intact for rollback")
        print("PASS: workspace persistence across relaunch, opaque ID case, isolated legacy email records")
    }

    private static func checkSingleHover(_ tasks: [ThreadActivity]) {
        let view = ThreadActivityView(activities: tasks)
        let window = ActivityPointerWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let scroll = view.subviews.first as! NSScrollView
        let rows = scroll.documentView!.subviews.compactMap { $0 as? ThreadActivityButton }
            .sorted { $0.frame.minY < $1.frame.minY }
        func hovered() -> [Int] { rows.indices.filter { rows[$0].testHookHovered } }
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.enterExitEvent(with: type, location: window.pointer, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, trackingNumber: 1, userData: nil)!
        }
        for index in 0..<4 {
            window.pointer = rows[index].convert(NSPoint(x: 40, y: 16), to: nil)
            rows[index].mouseEntered(with: event(.mouseEntered))
            precondition(hovered() == [index], "Crossing rows without an exit cannot leave a hover trail")
        }
        rows[0].mouseExited(with: event(.mouseExited))
        precondition(hovered() == [3], "A delayed exit must not remove a newer highlight")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 34))
        scroll.reflectScrolledClipView(scroll.contentView)
        precondition(hovered() == [4], "Scrolling under a stationary pointer must move the hover")
        let bell = rows[2].subviews.compactMap { $0 as? NSButton }.first!
        window.pointer = bell.convert(NSPoint(x: 11, y: 11), to: nil)
        view.refreshHover()
        precondition(hovered() == [2])
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        precondition(rows.allSatisfy { $0.testHookShimmerAnimating == animated })
        window.contentView = nil
        precondition(hovered().isEmpty)
        window.pointer = NSPoint(x: -20, y: -20)
        window.contentView = view
        view.refreshHover()
        precondition(hovered().isEmpty)
        print("PASS: one activity hover across missed exits, scrolling, bell, detachment and reopening")
    }

    private static func checkAccountDelivery() {
        let first = CodexActivityPrincipal(userID: "user", accountID: "workspace-A")
        let other = CodexActivityPrincipal(userID: "user", accountID: "workspace-B")
        for switchWorkspace in [false, true] {
            let email = "activity-\(UUID().uuidString)@example.invalid"
            let scope = ThreadRecordScope.activityAccount(email, first)
            defer { UserDefaults.standard.removeObject(forKey: "threadCompletionTurns.v2." + ThreadRecordScope.key(scope)) }
            var completed = [String](), approvals = [String]()
            let monitor = ThreadActivityMonitor { _, _ in }
            monitor.onCompletion = { completed.append($0.id) }
            monitor.onAttention = { approvals.append($0.activity.id) }
            monitor.selectAccount(email, principal: first)
            var task = ThreadActivity(id: UUID().uuidString, title: "first", runtime: "active",
                latestTurn: .init(key: "t", id: "t", status: "inProgress"), unread: false, updatedAt: 1)
            monitor.testHookHistorySnapshot(.init(activities: [task], readIDs: [], archivedIDs: []))
            task.runtime = "idle"
            task.unread = true
            task.latestTurn?.status = "completed"
            let waiting = ThreadActivity(id: UUID().uuidString, title: "pending", runtime: "active",
                pendingRequests: [.init(identity: "q", kind: .approval)], unread: false, updatedAt: 2)
            let batch = CodexHistoryActivity.Snapshot(activities: [task, waiting], readIDs: [], archivedIDs: [])
            monitor.testHookHistorySnapshot(batch)
            monitor.selectAccount(email)
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            precondition(completed.isEmpty && approvals.isEmpty)
            if switchWorkspace { monitor.selectAccount(email, principal: other) }
            monitor.selectAccount(email, principal: first)
            if !switchWorkspace { monitor.testHookHistorySnapshot(batch) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            precondition(completed == (switchWorkspace ? [] : [task.id]))
            precondition(approvals == (switchWorkspace ? [] : [waiting.id]))
        }
        print("PASS: queued completion and approval resume once for the same workspace and expire across A-B-A")
    }

    private static func checkConnectedWorkspaceResume() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = home.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        var state: OpaquePointer?, history: OpaquePointer?
        precondition(sqlite3_open(home.appendingPathComponent("state_5.sqlite").path, &state) == SQLITE_OK)
        precondition(sqlite3_open(home.appendingPathComponent("thread_history_1.sqlite").path, &history) == SQLITE_OK)
        defer { sqlite3_close(state); sqlite3_close(history) }
        func sql(_ db: OpaquePointer?, _ query: String) { precondition(sqlite3_exec(db, query, nil, nil, nil) == SQLITE_OK) }
        sql(state, """
            CREATE TABLE threads(id TEXT PRIMARY KEY, name, title, archived, source, history_mode,
                updated_at, recency_at_ms, creator_user_id, creator_account_id, originator, rollout_path);
            CREATE TABLE thread_read_receipts(thread_id TEXT PRIMARY KEY, first_unread_turn, last_published_turn);
            """)
        sql(history, "CREATE TABLE thread_turns(thread_id,turn_id,status,started_at,completed_at,rollout_ordinal)")
        let own = UUID().uuidString, chat = UUID().uuidString, turn = UUID().uuidString, other = UUID().uuidString
        let log = sessions.appendingPathComponent("resume.jsonl")
        let email = UUID().uuidString
        let a = CodexActivityPrincipal(userID: "u", accountID: "A")
        let b = CodexActivityPrincipal(userID: "u", accountID: "B")
        defer {
            for principal in [a, b] {
                let key = ThreadRecordScope.key(ThreadRecordScope.activityAccount(email, principal))
                UserDefaults.standard.removeObject(forKey: "threadCompletionTurns.v2." + key)
            }
        }
        var rows: [ThreadActivity] = [], approvals: [String] = [], completed: [String] = [], reads: [String] = []
        let monitor = ThreadActivityMonitor { incoming, _ in rows = incoming }
        monitor.onAttention = { approvals.append($0.activity.id) }
        monitor.onCompletion = { completed.append($0.latestTurn!.id) }
        monitor.onRead = { reads.append($0.latestTurn!.id) }
        monitor.selectAccount(email, principal: a)
        monitor.testHookDisconnected()
        monitor.selectAccount(email, principal: b)
        monitor.testHookDisconnected()
        let cutoff = monitor.testHookLegacyHistoryNotBefore!
        let now = cutoff.addingTimeInterval(1)
        let started = now.timeIntervalSince1970
        var launchChecks = 0
        func launch() -> Date {
            launchChecks += 1
            return cutoff.addingTimeInterval(-60)
        }
        func poll(at date: Date) {
            monitor.refreshConnectedActivity(state: state, home: home, desktopLaunchedAt: launch(), now: date)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let ownState: [String: Any] = ["title": "B-owned", "threadRuntimeStatus": ["type": "active"],
            "requests": [["id": 1, "method": "tool/requestUserInput"] as [String: Any]]]
        _ = try monitor.testHookReceive(["type": "broadcast", "method": "thread-stream-state-changed",
            "version": 13, "sourceClientId": "B", "params": ["hostId": "local", "conversationId": own,
            "change": ["type": "snapshot", "revision": 1, "conversationState": ownState] as [String: Any]] as [String: Any]], following: own)
        poll(at: now)
        precondition(launchChecks == 0 && rows.map(\.id) == [own] && approvals == [own])
        let path = log.path.replacingOccurrences(of: "'", with: "''")
        sql(state, """
            INSERT INTO threads VALUES ('\(chat)',NULL,'Tibo',0,'vscode','paginated',\(started),0,'u','A','Codex Desktop','\(path)');
            INSERT INTO threads VALUES ('\(other)',NULL,'A-private',0,'vscode','paginated',\(started),0,'u','A','Codex Desktop','\(path)');
            """)
        let header = #"{"type":"session_meta","payload":{"id":"\#(chat)","originator":"Codex Desktop","source":"vscode"}}"# + "\n"
        func start(_ timestamp: Double) -> String {
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"\#(turn)","started_at":\#(timestamp),"turn_attribution":{"turn_trigger":"composer","root_turn_id":"\#(turn)","parent_turn_id":null}}}"# + "\n"
        }
        try Data((header + start(started - 10)).utf8).write(to: log, options: .atomic)
        poll(at: now)
        precondition(rows.map(\.id) == [own], "A root turn before the workspace switch cannot expose either title")
        try Data((header + start(started)).utf8).write(to: log, options: .atomic)
        poll(at: now)
        precondition(Set(rows.map(\.id)) == [own, chat] && rows.first(where: { $0.id == chat })?.latestTurn?.id == turn)
        precondition(rows.first(where: { $0.id == own })?.pendingRequests.count == 1)
        let childID = UUID().uuidString
        let child = #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"\#(childID)","started_at":\#(started + 1),"turn_attribution":{"turn_trigger":"composer","root_turn_id":"\#(turn)","parent_turn_id":"\#(turn)"}}}"# + "\n"
        try Data((header + start(started) + child).utf8).write(to: log, options: .atomic)
        poll(at: now)
        precondition(rows.map(\.id) == [own] && completed.isEmpty, "Trust must not carry from a root into a later child turn")
        try Data((header + start(started)).utf8).write(to: log, options: .atomic)
        poll(at: now)
        poll(at: now.addingTimeInterval(148))
        precondition(rows.first { $0.id == chat }?.isQuietHistoryTurn == true && completed.isEmpty,
                     "A verified resumed turn keeps animating through a quiet interval")
        monitor.testHookDisconnected()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        precondition(rows.first { $0.id == chat }?.isQuietHistoryTurn == false)
        _ = try monitor.testHookReceive(["type": "response", "method": "initialize",
            "result": ["clientId": "reconnected"]], following: own)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        precondition(rows.first { $0.id == chat }?.isQuietHistoryTurn == false,
                     "A new socket alone must not restore a retained animation")
        poll(at: now.addingTimeInterval(148.5))
        precondition(rows.first { $0.id == chat }?.isQuietHistoryTurn == true)
        sql(history, "ALTER TABLE thread_turns RENAME TO unavailable")
        poll(at: now.addingTimeInterval(149))
        precondition(rows.first { $0.id == chat }?.isQuietHistoryTurn == false && completed.isEmpty,
                     "Database failure invalidates the previous history hint without completing the turn")
        sql(history, "ALTER TABLE unavailable RENAME TO thread_turns")
        let later = now.addingTimeInterval(150)
        let end = #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(turn)","started_at":\#(started),"completed_at":\#(later.timeIntervalSince1970)}}"# + "\n"
        try Data((header + start(started) + end).utf8).write(to: log, options: .atomic)
        sql(state, "INSERT INTO thread_read_receipts VALUES ('\(chat)','\(turn)','\(turn)')")
        poll(at: later)
        poll(at: later)
        precondition(completed == [turn] && rows.first(where: { $0.id == chat })?.unread == true)
        sql(state, "UPDATE thread_read_receipts SET first_unread_turn=NULL")
        poll(at: later)
        precondition(reads == [turn] && rows.map(\.id) == [own] && approvals == [own])
        print("PASS: healthy IPC retains B approval, verifies only the post-switch foreign root and tracks its completion/read")
    }

    private static func checkSilentTurnRecovery() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        func execute(_ file: String, _ sql: String) {
            var db: OpaquePointer?
            precondition(sqlite3_open(home.appendingPathComponent(file).path, &db) == SQLITE_OK)
            defer { sqlite3_close(db) }
            precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        let id = UUID().uuidString, foreign = UUID().uuidString, other = UUID().uuidString
        execute("state_5.sqlite", """
            CREATE TABLE threads (id TEXT PRIMARY KEY, creator_user_id TEXT, creator_account_id TEXT,
                                  archived INTEGER, source TEXT, history_mode TEXT);
            CREATE TABLE thread_read_receipts (thread_id TEXT PRIMARY KEY, first_unread_turn TEXT, last_published_turn TEXT);
            INSERT INTO threads VALUES ('\(id)','U','A',0,'vscode','paginated'),
                                       ('\(foreign)','U','B',0,'vscode','paginated'),
                                       ('\(other)','U','A',0,'vscode','paginated');
            INSERT INTO thread_read_receipts VALUES ('\(id)','seen','seen');
            """)
        execute("thread_history_1.sqlite", """
            CREATE TABLE thread_turns (thread_id TEXT, turn_id TEXT, status TEXT, completed_at INTEGER,
                                       PRIMARY KEY(thread_id, turn_id));
            INSERT INTO thread_turns VALUES ('\(id)','seen','completed',3),
                                            ('\(foreign)','seen','completed',3),
                                            ('\(other)','another','completed',3);
            """)
        var rows = [ThreadActivity]()
        var completions = [String]()
        let monitor = ThreadActivityMonitor { updates, _ in rows = updates }
        monitor.onCompletion = { row in completions.append(row.id) }
        let principal = CodexActivityPrincipal(userID: "U", accountID: "A")
        let account = UUID().uuidString
        let scope = ThreadRecordScope.activityAccount(account, principal)
        defer { UserDefaults.standard.removeObject(forKey: "threadCompletionTurns.v2." + ThreadRecordScope.key(scope)) }
        monitor.selectAccount(account, principal: principal)
        monitor.testHookDisconnected()
        func receive(_ id: String, change: [String: Any]) throws {
            _ = try monitor.testHookReceive(["type": "broadcast", "method": "thread-stream-state-changed",
                "version": 13, "sourceClientId": "fixture", "params": [
                    "hostId": "local", "conversationId": id, "change": change] as [String: Any]], following: id)
        }
        let state: [String: Any] = ["threadRuntimeStatus": ["type": "active"], "hasUnreadTurn": false,
            "turnHistory": ["history": ["entitiesByKey": ["key": [
                "turnId": "seen", "status": "inProgress", "turnStartedAtMs": 1000] as [String: Any]]]]]
        let snapshot: [String: Any] = ["type": "snapshot", "revision": 1, "conversationState": state]
        // A first probe before the ordinary ten-second deadline must not
        // delay recovery if the task finishes between those two checks.
        let suite = "PlusCodex.earlyProbe." + UUID().uuidString
        let isolated = UserDefaults(suiteName: suite)!
        defer { isolated.removePersistentDomain(forName: suite) }
        var recovered = [String]()
        let early = ThreadActivityMonitor(defaults: isolated) { _, _ in }
        early.onCompletion = { recovered.append($0.id) }
        early.selectAccount(account, principal: principal)
        early.testHookDisconnected()
        _ = try early.testHookReceive(["type": "broadcast", "method": "thread-stream-state-changed",
            "version": 13, "sourceClientId": "fixture", "params": [
                "hostId": "local", "conversationId": id, "change": snapshot] as [String: Any]], following: id)
        let firstProbe = ProcessInfo.processInfo.systemUptime
        early.refreshConnectedTurns(home: home.appendingPathComponent("unavailable"), now: firstProbe + 6)
        early.refreshConnectedTurns(home: home, now: firstProbe + 7)
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        precondition(recovered.isEmpty, "A failed early read is not evidence of completion")
        early.refreshConnectedTurns(home: home, now: firstProbe + 11)
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        precondition(recovered == [id], "The original recovery deadline must survive an early probe")
        for thread in [id, foreign, other] { try receive(thread, change: snapshot) }
        let now = ProcessInfo.processInfo.systemUptime
        func drain() { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        monitor.refreshConnectedTurns(home: home, now: now)
        drain()
        precondition(completions.isEmpty && rows.count == 3 && rows.allSatisfy(\.isRunning))
        monitor.refreshConnectedTurns(home: home.appendingPathComponent("unavailable"), now: now + 11)
        monitor.refreshConnectedTurns(home: home, now: now + 12)
        drain()
        precondition(completions.isEmpty && rows.allSatisfy(\.isRunning),
                     "An unavailable history database must preserve IPC state and respect the retry interval")
        monitor.refreshConnectedTurns(home: home, now: now + 22)
        drain()
        precondition(completions == [id])
        precondition(rows.contains { $0.id == id && $0.unread && !$0.isRunning && $0.latestTurn?.status == "completed" })
        precondition(Set(rows.filter(\.isRunning).map(\.id)) == [foreign, other],
                     "A foreign account or a different terminal turn cannot resolve a running turn")
        try receive(id, change: snapshot)
        drain()
        precondition(rows.contains { $0.id == id && $0.unread && !$0.isRunning },
                     "A replayed in-progress snapshot must not resurrect the recovered turn")
        try receive(id, change: ["type": "patches", "baseRevision": 1, "revision": 2, "patches": [
            ["path": ["turnHistory", "history", "entitiesByKey", "next"], "value": [
                "turnId": "next", "status": "inProgress", "turnStartedAtMs": 2000] as [String: Any]] as [String: Any]]])
        monitor.refreshConnectedTurns(home: home, now: now + 33)
        drain()
        precondition(completions == [id] && rows.contains { $0.id == id && $0.isRunning && $0.latestTurn?.id == "next" },
                     "The next partial IPC revision must retain its active runtime and its own turn identity")
        print("PASS: healthy IPC silent-turn recovery, account and turn isolation, stale replay and resumed patches")
    }
}
