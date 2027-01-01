import AppKit

@main struct GeminiActivityChecks {
    static let id = "a2ae409d-dd14-4a11-a5bf-b4679c2cbe54"

    static func snapshot(input: Double = 1000, modified: Double = 1010, viewed: Double = 1001,
                         running: Bool = false, step: Int = 0, reason: String = "",
                         waiting: Bool = false, unread: Bool = false,
                         taskID: String = id) -> (activities: [ThreadActivity], viewedAt: [String: Double]) {
        ExternalUsageClient.parseAntigravityTrajectories(["trajectorySummaries": [taskID: [
            "summary": "Fixture task", "status": running ? "CASCADE_RUN_STATUS_RUNNING" : "CASCADE_RUN_STATUS_IDLE",
            "trajectoryId": "stable-trajectory", "lastUserInputTime": input,
            "lastModifiedTime": modified, "lastUserInputStepIndex": step,
            "latestExecutorTerminationReason": reason,
            "annotations": ["lastUserViewTime": viewed, "markedAsUnread": unread],
            "waitingSteps": waiting ? [["stepIndex": 4, "step": ["requestedInteraction": ["askQuestion": [:]]]]] : []
        ]]])
    }

    private static func checkMixedTimestamps() {
        let cases: [(Any, Any, Any, Any)] = [
            ("2026-12-25T12:30:01.015Z", "2026-12-25T12:31:00Z", "2026-12-25T21:31:01.000+09:00", 500),
            ("2026-12-25T12:30:01Z", "2026-12-25T12:31:00.000546Z", "invalid", 500),
            ("invalid", NSNull(), 1_800_000_000_000 as Int, "2026-01-01T00:00:00.123456789Z"),
            (1_800_000_000_000 as Int, "1800000001", 1_800_000_002, NSNull())
        ]
        var entries = [String: Any]()
        for (index, item) in cases.enumerated() {
            let key = String(format: "00000000-0000-4000-8000-%012d", index)
            entries[key] = ["summary": "Test", "lastUserInputTime": item.0, "lastModifiedTime": item.1,
                "annotations": ["lastUserViewTime": item.2], "createdTime": item.3] as [String: Any]
        }
        let output = ExternalUsageClient.parseAntigravityTrajectories(["trajectorySummaries": entries])
        precondition(output.activities.count == cases.count)
        for (index, row) in output.activities.sorted(by: { $0.id < $1.id }).enumerated() {
            let (input, modified, viewed, created) = cases[index]
            let start = ExternalUsageClient.timestamp(input) ?? ExternalUsageClient.timestamp(created) ?? 0
            let end = ExternalUsageClient.timestamp(modified) ?? ExternalUsageClient.timestamp(created) ?? 0
            let read = ExternalUsageClient.timestamp(viewed)
            precondition(row.latestTurn?.id == "step-0-" + String(start.bitPattern, radix: 16))
            precondition(row.updatedAt == end && output.viewedAt[row.id] == read)
            precondition(row.unread == (read.map { end > $0 + 0.05 } != false))
        }
    }

    static func main() {
        _ = NSApplication.shared
        checkMixedTimestamps()
        let suite = "PlusCodex.GeminiActivityChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ProviderSettings(defaults: defaults)
        settings.setEnabled(false, for: .gemini)
        let controller = ProviderStatusController(provider: .gemini, settings: settings,
            activityDefaults: defaults)
        var completed: [ThreadActivity] = [], failed: [ThreadActivity] = [], read: [ThreadActivity] = []
        var attention: [ThreadAttentionEvent] = []
        controller.onCompletion = { completed.append($0) }
        controller.onFailure = { failed.append($0) }
        controller.onRead = { read.append($0) }
        controller.onAttention = { attention.append($0) }
        func apply(_ value: (activities: [ThreadActivity], viewedAt: [String: Double]), connected: Bool = true) {
            controller.testHookApplyActivities(value.activities, viewedAt: value.viewedAt, connected: connected)
        }
        apply(snapshot(modified: 1000, viewed: 1000, running: true))
        let terminal = snapshot(viewed: 1010)
        apply(terminal)
        precondition(completed.count == 1 && read.isEmpty,
                     "Completion must emit before an already-open result is acknowledged")
        precondition(!controller.testHookActivityItem.isHidden)
        apply(terminal)
        precondition(read.count == 1 && controller.testHookActivityItem.isHidden,
                     "Equal view/completion timestamps must clear the row without another view update")
        apply(terminal)
        precondition(completed.count == 1 && read.count == 1, "No duplicate alerts or cleanup")
        let next = snapshot(input: 1020, modified: 1021, viewed: 1010, running: true)
        precondition(next.activities[0].latestTurn?.id != terminal.activities[0].latestTurn?.id,
                     "Reused step zero must still identify a new user turn")
        let laterRunning = snapshot(input: 1020, modified: 1025, viewed: 1010, running: true)
        precondition(next.activities[0].latestTurn?.id == laterRunning.activities[0].latestTurn?.id,
                     "Progress timestamps must not change task notification identity")
        apply(next)
        let second = snapshot(input: 1020, modified: 1030, viewed: 1010)
        apply(second)
        precondition(completed.count == 2 && !controller.testHookActivityItem.isHidden,
                     "The next task must notify despite an identical step index")
        apply(snapshot(input: 1020, modified: 1030, viewed: 1030.2))
        precondition(read.count == 2 && controller.testHookActivityItem.isHidden,
                     "Reading within one second of completion must clear the row")
        apply(snapshot(input: 1040, modified: 1041, viewed: 1030, running: true))
        apply(snapshot(input: 1040, modified: 1042, viewed: 1030, waiting: true))
        precondition(attention.count == 1 && completed.count == 2,
                     "Question/approval waits must not be mistaken for completion")
        apply(snapshot(input: 1040, modified: 1042, viewed: 1030, waiting: true))
        precondition(attention.count == 1)
        apply(snapshot(input: 1040, modified: 1050, viewed: 1030, reason: "EXECUTOR_TERMINATION_REASON_ERROR"))
        precondition(failed.count == 1 && completed.count == 2, "Failures need a separate callback")
        apply(snapshot(input: 1060, modified: 1061, viewed: 1050, running: true))
        apply(snapshot(input: 1060, modified: 1070, viewed: 1050, reason: "EXECUTOR_TERMINATION_REASON_CANCEL"))
        precondition(failed.count == 1 && completed.count == 2, "Cancellation is not success/failure")
        let firstRead = ProviderStatusController(provider: .gemini, settings: settings, activityDefaults: defaults)
        var initialReads = 0
        firstRead.onRead = { _ in initialReads += 1 }
        firstRead.testHookApplyActivities(terminal.activities, viewedAt: terminal.viewedAt)
        precondition(initialReads == 1 && firstRead.testHookActivityItem.isHidden,
                     "A read first snapshot should also clean old notifications")
        let unread = snapshot(input: 1100, modified: 1110, viewed: 1120, unread: true)
        firstRead.testHookApplyActivities(unread.activities, viewedAt: unread.viewedAt)
        precondition(initialReads == 1 && !firstRead.testHookActivityItem.isHidden,
                     "Explicit unread overrides a later view timestamp")
        let preferences = ThreadNotificationPreferences(defaults: defaults)
        preferences.setEnabled(false, for: terminal.activities[0])
        precondition(!preferences.enabled(terminal.activities[0]) && preferences.enabled(next.activities[0]),
                     "A mute/read marker must not leak into the next task")
        let parse = AntigravityConversationReader.conversationID(from:)
        precondition(parse("http://127.0.0.1:62399/c/\(id)?section=outside-of-project") == id)
        precondition(parse("localhost:62399/c/\(id.uppercased())") == id)
        for address in ["https://example.com/c/\(id)", "http://127.0.0.1.evil.test/c/\(id)",
                        "http://user@localhost/c/\(id)", "http://localhost/c/not-a-uuid",
                        "http://localhost/projects/\(id)", "http://localhost/c/\(id)/other",
                        "http://localhost/?next=/c/\(id)", "file:///c/\(id)"] {
            precondition(parse(address) == nil, "Only the verified local conversation route may acknowledge a chat")
        }
        // Isolate the AX fallback cases from receipt state in the preceding tests.
        let axSuite = suite + ".foreground"
        let axDefaults = UserDefaults(suiteName: axSuite)!
        defer { axDefaults.removePersistentDomain(forName: axSuite) }
        let ax = ProviderStatusController(provider: .gemini, settings: settings, activityDefaults: axDefaults)
        var axReads = 0, axCompletions = 0
        ax.onRead = { _ in axReads += 1 }
        ax.onCompletion = { _ in axCompletions += 1 }
        func applyVisible(input: Double = 2000, modified: Double = 2010, running: Bool = false,
                          visible: String? = id, time: Double, connected: Bool = true) {
            let value = snapshot(input: input, modified: modified, viewed: 1990, running: running)
            ax.testHookApplyActivities(value.activities, viewedAt: value.viewedAt, connected: connected,
                                      visibleConversationID: visible, observedAt: time)
        }
        applyVisible(running: true, time: 0)
        applyVisible(time: 2)
        precondition(axCompletions == 1 && axReads == 0, "A fresh completion still submits first")
        precondition((0.8...1.1).contains(ax.testHookReadConfirmationDelay ?? -1),
                     "A visible completion must schedule confirmation before the next two-second poll")
        applyVisible(time: 2.1)
        precondition(axReads == 0, "Repeated immediate menu refreshes are not evidence of reading")
        applyVisible(time: 3)
        precondition(axReads == 1 && ax.testHookActivityItem.isHidden,
                     "An open chat must clear despite Antigravity's stale view timestamp")
        precondition(ax.testHookReadConfirmationDelay == nil,
                     "Acknowledged chats must not keep the extra confirmation timer running")
        applyVisible(time: 6)
        precondition(axReads == 1 && axCompletions == 1)
        applyVisible(input: 2020, modified: 2021, running: true, time: 8)
        applyVisible(input: 2020, modified: 2030, visible: UUID().uuidString, time: 10)
        applyVisible(input: 2020, modified: 2030, visible: nil, time: 12)
        precondition(axReads == 1 && axCompletions == 2 && !ax.testHookActivityItem.isHidden,
                     "Another chat, absent permission, or another foreground app must not clear the result")
        applyVisible(input: 2020, modified: 2030, time: 14)
        applyVisible(input: 2020, modified: 2030, visible: nil, time: 16)
        precondition(ax.testHookReadConfirmationDelay == nil,
                     "Leaving the visible conversation must cancel its confirmation")
        applyVisible(input: 2020, modified: 2030, time: 18)
        precondition(axReads == 1, "Switching away resets the reading observation")
        applyVisible(input: 2020, modified: 2030, time: 20, connected: false)
        precondition(ax.testHookReadConfirmationDelay == nil)
        applyVisible(input: 2020, modified: 2030, time: 22)
        precondition(axReads == 1, "Disconnection resets the observation")
        applyVisible(input: 2020, modified: 2030, time: 40)
        precondition(axReads == 1, "A stale observation after sleep cannot acknowledge a result")
        applyVisible(input: 2020, modified: 2031, time: 42)
        precondition(axReads == 1, "A changed result needs a new observation")
        applyVisible(input: 2020, modified: 2031, time: 44)
        precondition(axReads == 2 && ax.testHookActivityItem.isHidden)
        ax.onCheckForUpdates = {}
        precondition(ax.testHookContextMenu.items.filter { !$0.isSeparatorItem }.map(\.title)
            == [L10n.text("%@ 끄기", "Gemini"), L10n.text("설정") + "…",
                L10n.text("업데이트 확인") + "…", L10n.text("PlusCodex 종료")],
            "Accessibility setup belongs to Gemini activation, not its context menu")
        verifyAccountIsolation(defaults: defaults)
        verifyPolling(defaults: defaults)
        verifyMonitoringSignals()
        print("PASS: foreground URL validation, stale-view cleanup, reading dwell, other-chat isolation, permission fallback, reconnect/sleep guards and new-turn notifications")
        print("PASS: Gemini completion/failure/attention callbacks, same-step new turns, stable task identity, external reads, no duplicate alerts, initial cleanup and explicit unread")
    }

    private static func waitFor(_ condition: () -> Bool) {
        let end = Date().addingTimeInterval(3)
        while !condition() && Date() < end {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        precondition(condition(), "Gemini fixture did not finish")
    }

    private static func verifyAccountIsolation(defaults: UserDefaults) {
        let settings = ProviderSettings(defaults: defaults)
        settings.setEnabled(true, for: .gemini)
        defer { settings.setEnabled(false, for: .gemini) }
        var email: String?
        var revision = Data([1])
        let controller = ProviderStatusController(provider: .gemini, settings: settings,
            fetchUsage: { _ in
                let quota = QuotaSnapshot(quota: Quota(primary: nil, secondary: nil),
                                          account: CodexAccount(email: email, planType: nil))
                return .init(snapshot: quota, activityEmail: email)
            }, authenticationRevision: { _ in revision }, activitySource: .init(loginRevision: { nil }),
            activityDefaults: defaults)
        func select(_ next: String?) {
            email = next
            controller.presentation(offline: true, checking: false)
            controller.presentation(offline: false, checking: false)
            waitFor { !controller.testHookFetching }
        }
        var reads = 0, attention = 0, completions = 0
        controller.onRead = { _ in reads += 1 }
        controller.onAttention = { _ in attention += 1 }
        controller.onCompletion = { _ in completions += 1 }
        let pending = snapshot(waiting: true, taskID: UUID().uuidString).activities[0]
        let request = pending.pendingRequests.first!.identity
        let read = snapshot(viewed: 1010)
        let unread = snapshot(unread: true)
        select("a@example.com")
        controller.testHookApplyActivities(read.activities + [pending], viewedAt: read.viewedAt)
        precondition(reads == 1 && attention == 1 && controller.isAttentionRequestCurrent(id: pending.id, identity: request))
        select("b@example.com")
        precondition(controller.testHookActivityItem.isHidden && !controller.isAttentionRequestCurrent(id: pending.id, identity: request))
        controller.testHookApplyActivities(unread.activities)
        precondition(!controller.testHookActivityItem.isHidden && completions == 0,
                     "An identical conversation and turn must not inherit account A's receipt")
        controller.testHookApplyActivities(unread.activities + [pending])
        precondition(attention == 2, "Pending request deduplication must be account-specific")
        select(" A@EXAMPLE.COM ")
        controller.testHookApplyActivities(unread.activities)
        precondition(controller.testHookActivityItem.isHidden, "Switching back must restore only A's receipt")
        select(nil)
        controller.testHookApplyActivities(read.activities + [pending], viewedAt: read.viewedAt)
        revision = Data([2])
        select(nil)
        precondition(controller.testHookActivityItem.isHidden)
        controller.testHookApplyActivities(unread.activities)
        precondition(!controller.testHookActivityItem.isHidden, "Anonymous credentials cannot share receipts")
        controller.testHookApplyActivities([pending])
        settings.setEnabled(false, for: .gemini)
        controller.startActivityMonitoring()
        settings.setEnabled(true, for: .gemini)
        controller.testHookApplyActivities([pending])
        precondition(attention == 5, "Disabling must also end an unidentified notification session")
    }

    private static func verifyMonitoringSignals() {
        let suite = "PlusCodex.GeminiActivityChecks.signals.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ProviderSettings(defaults: defaults)
        settings.setEnabled(true, for: .gemini)
        let running = snapshot(modified: 1000, running: true)
        let finished = snapshot(viewed: 1010)
        let other = snapshot(running: true, taskID: UUID().uuidString).activities
        let pending = snapshot(input: 1040, modified: 1042, waiting: true)
        var now: TimeInterval = 10
        var probes = 0, fetches = 0, loginChecks = 0
        let source = ProviderStatusController.GeminiActivitySource(uptime: { now },
            running: { probes += 1; return true }, foregroundPID: { nil },
            loginRevision: { loginChecks += 1; return nil }, fetch: {
                fetches += 1
                switch fetches {
                case 1: return running
                case 2: return (finished.activities + other, finished.viewedAt)
                case 3: return (other + finished.activities, finished.viewedAt)
                case 4: return nil
                default: return pending
                }
            })
        let controller = ProviderStatusController(provider: .gemini, settings: settings,
            geminiAvailability: { .readyToCheck }, geminiAccessibilityGranted: { true },
            fetchUsage: { _ in preconditionFailure("Offline fixture must not request quota") },
            authenticationRevision: { _ in preconditionFailure("Unexpected credential check") },
            activitySource: source, activityDefaults: defaults)
        controller.presentation(offline: true, checking: false)
        var completions = 0, reads = 0, requests = 0
        controller.onCompletion = { _ in completions += 1 }
        controller.onRead = { _ in reads += 1 }
        controller.onAttention = { _ in requests += 1 }
        func signal() {
            controller.startActivityMonitoring()
            waitFor { !controller.testHookActivityPolling }
        }
        signal()
        now += 0.125
        for _ in 0..<60 { signal() }
        precondition(probes == 1 && fetches == 1 && loginChecks == 2)
        now += 0.125
        signal()
        precondition(completions == 1 && reads == 0)
        signal()
        precondition(fetches == 3 && reads == 1 && completions == 1,
                     "Reordering identical rows must still acknowledge a fresh completion once")
        now += 0.25
        signal()
        signal()
        precondition(fetches == 5 && requests == 1, "An unsuccessful poll must allow immediate recovery")
        controller.menuWillOpen(controller.testHookMenu)
        waitFor { !controller.testHookActivityPolling }
        controller.menuDidClose(controller.testHookMenu)
        precondition(fetches == 6 && requests == 1, "A menu poll is immediate without repeating the alert")
        let request = pending.activities[0].pendingRequests.first!.identity
        precondition(controller.isAttentionRequestCurrent(id: id, identity: request))
        settings.setEnabled(false, for: .gemini)
        controller.synchronize(background: true)
        precondition(!controller.isAttentionRequestCurrent(id: id, identity: request))
        settings.setEnabled(true, for: .gemini)
        signal()
        precondition(probes == 7 && fetches == 7 && loginChecks == 14 && requests == 2,
                     "Re-enabling starts a fresh session with both login checks")
        settings.setEnabled(false, for: .gemini)
        controller.synchronize(background: true)
    }

    private static func verifyPolling(defaults: UserDefaults) {
        let settings = ProviderSettings(defaults: defaults)
        for changeAccount in [false, true] {
            settings.setEnabled(true, for: .gemini)
            let started = DispatchSemaphore(value: 0), finish = DispatchSemaphore(value: 0)
            let lock = NSLock()
            var calls = 0, active = 0, peak = 0
            let source = ProviderStatusController.GeminiActivitySource(running: { true }, foregroundPID: { nil },
                loginRevision: { nil }, fetch: {
                    lock.lock()
                    calls += 1
                    active += 1
                    peak = max(peak, active)
                    let first = calls == 1
                    lock.unlock()
                    defer { lock.lock(); active -= 1; lock.unlock() }
                    if first {
                        started.signal()
                        precondition(finish.wait(timeout: .now() + 3) == .success)
                        return snapshot(waiting: true)
                    }
                    return snapshot(viewed: 1010)
                })
            let controller = ProviderStatusController(provider: .gemini, settings: settings,
                fetchUsage: { _ in
                    .init(snapshot: QuotaSnapshot(quota: Quota(primary: nil, secondary: nil), account: nil),
                          activityEmail: "new@example.com")
                }, authenticationRevision: { _ in nil }, activitySource: source, activityDefaults: defaults)
            var stale = 0, reads = 0
            controller.onAttention = { _ in stale += 1 }
            controller.onRead = { _ in reads += 1 }
            controller.startActivityMonitoring()
            precondition(started.wait(timeout: .now() + 3) == .success)
            if changeAccount {
                controller.refresh()
                waitFor { !controller.testHookFetching }
            } else {
                settings.setEnabled(false, for: .gemini)
                controller.startActivityMonitoring()
                precondition(controller.testHookActivityPolling, "Disabling cannot release an unfinished worker")
                settings.setEnabled(true, for: .gemini)
            }
            controller.startActivityMonitoring()
            finish.signal()
            waitFor { !controller.testHookActivityPolling }
            precondition(calls == 2 && peak == 1, "Exactly one fresh poll must follow the obsolete worker")
            precondition(stale == 0 && reads == 1 && controller.testHookActivityItem.isHidden,
                         "A stale worker cannot emit events or overwrite the new account")
            settings.setEnabled(false, for: .gemini)
            controller.startActivityMonitoring()
        }
    }
}
