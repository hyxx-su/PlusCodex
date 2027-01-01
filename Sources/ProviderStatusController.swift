import AppKit

/// Owns one additional provider's status item and independent refresh lifecycle.
final class ProviderStatusController: NSObject, NSMenuDelegate {
    struct GeminiActivitySource {
        var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        var running: () -> Bool = {
            AntigravityConversationReader.bundleIDs.contains {
                !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
            }
        }
        var foregroundPID: () -> pid_t? = { AntigravityConversationReader.foregroundPID }
        var loginRevision: () -> Data? = ExternalUsageClient.antigravityLoginRevision
        var fetch: () -> (activities: [ThreadActivity], viewedAt: [String: Double])? = ExternalUsageClient.fetchAntigravityTrajectories
    }

    let provider: AIProvider
    private let settings: ProviderSettings
    private let claudeAvailability: () -> ClaudeAvailability.State
    private let grokAvailability: () -> GrokAvailability.State
    private let geminiAvailability: () -> GeminiAvailability.State
    private let geminiAccessibilityGranted: () -> Bool
    private let fetchUsage: (AIProvider) throws -> ExternalUsageClient.FetchResult
    private let authenticationRevision: (AIProvider) -> Data?
    private let activitySource: GeminiActivitySource
    private var item: NSStatusItem?
    private let menu = NSMenu()
    private let dashboard = NSMenuItem()
    private let activityItem = NSMenuItem()
    private var actions: [NSMenuItem] = []
    private var snapshot: QuotaSnapshot?
    private var snapshotAt: Date?
    private var snapshotRevision: Data?
    private var snapshotLoginRevision: Data?
    private var failure: String?
    private var fetching = false
    private var nextFetch = Date.distantPast
    private var throttledUntil: [Data?: Date] = [:]
    private var overlayHeight: CGFloat?
    private var offline = false
    private var checking = false
    private var menuTracking = false
    private var lastSync: (enabled: Bool, generation: Int)?
    private var activities: [ThreadActivity] = []
    private var activityConnected = false
    private var activityMonitoringStarted = false
    private var activityPolling = false
    private var lastActivityPoll: (started: TimeInterval, generation: Int)?
    private var activityGeneration = 0
    private var activityLoginRevision: Data?
    private var activityCredentialRevision: Data?
    private var activityTimer: Timer?
    private var visibleReadConfirmationTimer: Timer?
    private var completionTracker = CompletionTracker()
    private var attentionTracker = AttentionTracker()
    private var readReceipts = ThreadActivityReadReceipts()
    private let activityDefaults: UserDefaults
    private var acknowledgedReadTurns: [String: String] = [:]
    private var visibleReadCandidate: (id: String, turn: String, updatedAt: Double, since: Double)?
    private var selectedActivityAccount: String?
    private var iconUnavailable = false
    private var spinTimer: Timer?
    var statusMotionSuspended = false {
        didSet { if oldValue != statusMotionSuspended { updateStatusSpinner() } }
    }
    private lazy var statusImageRenderer = StatusBarImageRenderer(provider: provider)
    private var spinFrame = 0
    var onOpen: (() -> Void)?
    var onSettings: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onState: ((String) -> Void)?
    var onQuota: ((Quota?) -> Void)?
    var onVisibilityChange: (() -> Void)?
    var onActivityUpdate: (() -> Void)?
    func hasEnabledNotificationOverride(matching scope: String?) -> Bool {
        activityConnected && settings.enabled(provider)
            && ThreadNotificationPreferences.shared.hasEnabledOverride(in: activities, matching: scope)
    }
    var onCompletion: ((ThreadActivity) -> Void)?
    var onFailure: ((ThreadActivity) -> Void)?
    var onAttention: ((ThreadAttentionEvent) -> Void)?
    var onRead: ((ThreadActivity) -> Void)?
    var hasVisibleStatusItem: Bool { item?.isVisible ?? false }

    init(provider: AIProvider, settings: ProviderSettings,
         claudeAvailability: @escaping () -> ClaudeAvailability.State = { ClaudeAvailability.current() },
         grokAvailability: @escaping () -> GrokAvailability.State = { GrokAvailability.current() },
         geminiAvailability: @escaping () -> GeminiAvailability.State = { GeminiAvailability.current() },
         geminiAccessibilityGranted: @escaping () -> Bool = { AntigravityConversationReader.hasPermission },
         fetchUsage: @escaping (AIProvider) throws -> ExternalUsageClient.FetchResult = ExternalUsageClient.fetch,
         authenticationRevision: @escaping (AIProvider) -> Data? = ExternalUsageClient.authenticationRevision,
         activitySource: GeminiActivitySource = GeminiActivitySource(),
         activityDefaults: UserDefaults = .standard) {
        self.provider = provider
        self.settings = settings
        self.claudeAvailability = claudeAvailability
        self.grokAvailability = grokAvailability
        self.geminiAvailability = geminiAvailability
        self.geminiAccessibilityGranted = geminiAccessibilityGranted
        self.fetchUsage = fetchUsage
        self.authenticationRevision = authenticationRevision
        self.activitySource = activitySource
        self.activityDefaults = activityDefaults
        super.init()
        if provider == .gemini {
            NSWorkspace.shared.notificationCenter.addObserver(self,
                selector: #selector(foregroundApplicationChanged),
                name: NSWorkspace.didActivateApplicationNotification, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(threadNotificationChanged),
            name: .threadNotificationPreferenceChanged, object: nil)
        menu.autoenablesItems = false
        menu.delegate = self
        menu.addItem(dashboard)
        activityItem.isHidden = true
        menu.addItem(activityItem)
        let separator = NSMenuItem.separator()
        menu.addItem(separator)
        actions = [separator]
        for (title, selector, shortcut, symbol) in [
            (L10n.text("설정"), #selector(settingsClicked), ",", "gearshape"),
            (L10n.text("PlusCodex 종료"), #selector(quit), "q", "power")
        ] {
            let row = NSMenuItem(title: title, action: selector, keyEquivalent: shortcut)
            row.target = self
            row.view = StatusMenuActionButton(item: row, symbol: symbol)
            menu.addItem(row)
            actions.append(row)
        }
        render()
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        activityTimer?.invalidate()
        visibleReadConfirmationTimer?.invalidate()
        spinTimer?.invalidate()
    }

    private func resetVisibleReadCandidate() {
        visibleReadCandidate = nil
        visibleReadConfirmationTimer?.invalidate()
        visibleReadConfirmationTimer = nil
    }

    @objc private func foregroundApplicationChanged() {
        resetVisibleReadCandidate()
        guard activityMonitoringStarted, !activityPolling, settings.enabled(.gemini),
              let pid = activitySource.foregroundPID() else { return }
        // Reuse the guarded poll: activation must not start overlapping requests.
        pollActivities(activatedPID: pid)
    }

    private func scheduleVisibleReadConfirmation(observedAt: Double) {
        visibleReadConfirmationTimer?.invalidate()
        visibleReadConfirmationTimer = nil
        guard let candidate = visibleReadCandidate,
              acknowledgedReadTurns[candidate.id] != candidate.turn else { return }
        // Preserve the one-second reading dwell without waiting for the next
        // two-second background poll. Only an unacknowledged visible result gets
        // this one-shot request; pollActivities still checks enablement/overlap.
        let delay = max(0.05, 1 - (observedAt - candidate.since))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.visibleReadConfirmationTimer = nil
            self.pollActivities()
        }
        visibleReadConfirmationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
    }

    func startActivityMonitoring() {
        guard provider == .gemini else { return }
        activityMonitoringStarted = true
        updateActivityMonitoring(background: true)
    }

    func isAttentionRequestCurrent(id: String, identity: String?) -> Bool {
        guard activityConnected,
              let activity = activities.first(where: { $0.id == id }),
              activity.stateConfirmed else { return false }
        if let identity { return activity.pendingRequests.contains { $0.identity == identity } }
        return activity.isWaitingForApproval
    }

    private func selectActivityAccount(_ email: String?, loginRevision: Data?, resetSession: Bool = false) {
        guard provider == .gemini else { return }
        let trimmed = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let resolved = trimmed.isEmpty ? nil : "gemini:" + trimmed
        guard resetSession || selectedActivityAccount != resolved || activityLoginRevision != loginRevision else { return }
        activityGeneration += 1
        lastActivityPoll = nil
        activityLoginRevision = loginRevision
        selectedActivityAccount = resolved
        // An unidentified session must not inherit another account's persistent receipts.
        if let resolved {
            completionTracker = CompletionTracker(defaults: activityDefaults, account: resolved)
            readReceipts = ThreadActivityReadReceipts(defaults: activityDefaults, account: resolved)
        } else {
            completionTracker = CompletionTracker()
            readReceipts = ThreadActivityReadReceipts()
        }
        attentionTracker = AttentionTracker()
        activities.removeAll()
        activityConnected = false
        acknowledgedReadTurns.removeAll()
        resetVisibleReadCandidate()
        updateActivityView()
    }

    private func updateActivityMonitoring(background: Bool) {
        guard provider == .gemini else { return }
        if activityMonitoringStarted && settings.enabled(.gemini) {
            if activityTimer == nil {
                let timer = Timer(fire: Date().addingTimeInterval(2), interval: 2, repeats: true) { [weak self] _ in
                    self?.pollActivities()
                }
                activityTimer = timer
                RunLoop.main.add(timer, forMode: .common)
                RunLoop.main.add(timer, forMode: .eventTracking)
            } else if background, !attentionTracker.hasPendingFallback, let lastActivityPoll,
                      lastActivityPoll.generation == settings.generation(.gemini),
                      activitySource.uptime() - lastActivityPoll.started < 0.25 {
                // Only redundant background signals share a recent poll. The periodic
                // timer, foreground, menu, read confirmation and stale-worker retry never wait.
                return
            }
            pollActivities()
        } else if activityTimer != nil || activityConnected || !activities.isEmpty || selectedActivityAccount != nil {
            activityTimer?.invalidate()
            activityTimer = nil
            // The outstanding worker owns activityPolling until it actually finishes.
            selectActivityAccount(nil, loginRevision: nil, resetSession: true)
        }
    }

    private func pollActivities(activatedPID: pid_t? = nil) {
        guard activityMonitoringStarted, provider == .gemini, !activityPolling, settings.enabled(.gemini) else { return }
        lastActivityPoll = nil
        let started = activitySource.uptime()
        let generation = settings.generation(.gemini)
        guard activitySource.running() else {
            lastActivityPoll = (started, generation)
            resetVisibleReadCandidate()
            if activityConnected || !activities.isEmpty {
                activities = []
                activityConnected = false
                acknowledgedReadTurns.removeAll()
                updateActivityView()
            }
            return
        }
        activityPolling = true
        let accountGeneration = activityGeneration
        let source = activitySource
        let foregroundPID = activatedPID ?? source.foregroundPID()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let login = source.loginRevision()
            let fetched = source.fetch()
            let visibleID = foregroundPID.flatMap { AntigravityConversationReader.currentConversationID(pid: $0) }
            let currentLogin = source.loginRevision()
            RunLoop.main.perform(inModes: [.default, .eventTracking, .modalPanel]) { [weak self] in
                guard let self else { return }
                self.activityPolling = false
                guard self.activityMonitoringStarted, self.settings.enabled(.gemini) else { return }
                guard self.settings.generation(.gemini) == generation, self.activityGeneration == accountGeneration else {
                    self.pollActivities()
                    return
                }
                if login != currentLogin || currentLogin != self.activityLoginRevision {
                    self.selectActivityAccount(nil, loginRevision: currentLogin)
                    self.nextFetch = .distantPast
                    self.refresh()
                    return
                }
                if let fetched {
                    self.lastActivityPoll = (started, generation)
                    let stillVisible = foregroundPID != nil
                        && source.foregroundPID() == foregroundPID
                    self.applyPolledActivities(fetched.activities, viewedAt: fetched.viewedAt, connected: true,
                        visibleConversationID: stillVisible ? visibleID : nil)
                } else if self.activityConnected {
                    self.resetVisibleReadCandidate()
                    self.activityConnected = false
                    self.updateActivityView()
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    private func applyPolledActivities(_ rows: [ThreadActivity], viewedAt: [String: Double], connected: Bool,
                                      visibleConversationID: String? = nil,
                                      observedAt: Double = ProcessInfo.processInfo.systemUptime) {
        let previousCandidate = visibleReadCandidate
        visibleReadCandidate = nil
        var foregroundReadID: String?
        if connected, let visibleConversationID,
           let row = rows.first(where: { $0.id.caseInsensitiveCompare(visibleConversationID) == .orderedSame }),
           row.stateConfirmed, !row.isRunning, let turn = row.latestTurn?.id {
            let sameResult = previousCandidate.map {
                $0.id == row.id && $0.turn == turn && $0.updatedAt == row.updatedAt
                    && observedAt >= $0.since && observedAt - $0.since <= 6
            } ?? false
            if sameResult, let previousCandidate, observedAt - previousCandidate.since >= 1 {
                foregroundReadID = row.id
            }
            visibleReadCandidate = (row.id, turn, row.updatedAt,
                                    sameResult ? previousCandidate!.since : observedAt)
        }
        var unchanged = connected && activityConnected && activities.count == rows.count
        if activities != rows {
            // Trajectory summaries come from a dictionary. A different enumeration
            // order alone changes neither the tracked requests nor the sorted menu.
            var previous = Dictionary(activities.enumerated().lazy.map { ($0.element.id, $0.offset) },
                                      uniquingKeysWith: { _, last in last })
            for row in rows {
                guard let index = previous.removeValue(forKey: row.id) else {
                    unchanged = false
                    continue
                }
                if unchanged && activities[index] != row { unchanged = false }
            }
            for removedID in previous.keys {
                readReceipts.forget(removedID)
                acknowledgedReadTurns.removeValue(forKey: removedID)
            }
        }
        // Completion records expire and an unidentified approval may now be due.
        let turnResults = completionTracker.update(rows, connected: connected)
        let attentionEvents = unchanged && !attentionTracker.hasPendingFallback
            ? [] : attentionTracker.update(rows, connected: connected)
        activities = rows
        activityConnected = connected
        if connected && !rows.isEmpty { onActivityUpdate?() }
        var needsViewUpdate = !unchanged || !turnResults.isEmpty
        for result in turnResults {
            switch result.kind {
            case .completed:
                readReceipts.markCompleted(result.activity)
                onCompletion?(result.activity)
            case .failed:
                onFailure?(result.activity)
            }
        }
        for event in attentionEvents {
            onAttention?(event)
        }
        let justFinished = Set(turnResults.lazy.map { $0.activity.id })
        for activity in rows {
            guard connected, activity.stateConfirmed,
                  !activity.unread || foregroundReadID == activity.id else { continue }
            let identity = activity.latestTurn?.id ?? String(activity.updatedAt)
            guard acknowledgedReadTurns[activity.id] != identity else { continue }
            let timestampRead = !activity.unread
                && viewedAt[activity.id].map { $0 + 0.05 >= activity.updatedAt } == true
            guard timestampRead || foregroundReadID == activity.id, !activity.isRunning,
                  !justFinished.contains(activity.id) else { continue }
            // Let a fresh completion submit first. The next poll can acknowledge
            // an already-open result without requiring another view-time change.
            acknowledgedReadTurns[activity.id] = identity
            readReceipts.acknowledgeExternally(activity)
            needsViewUpdate = true
            onRead?(activity)
        }
        scheduleVisibleReadConfirmation(observedAt: observedAt)
        updateActivityView(rowsUnchanged: !needsViewUpdate)
        if !turnResults.isEmpty {
            // Even an identical next snapshot can now acknowledge the result.
            lastActivityPoll = nil
            nextFetch = .distantPast
            refresh()
        }
    }

    func synchronize(background: Bool = false) {
        let enabled = settings.enabled(provider)
        if background, !enabled, lastSync?.enabled == false, lastSync?.generation == settings.generation(provider),
           item == nil, activityTimer == nil, !activityConnected, activities.isEmpty,
           selectedActivityAccount == nil { return }
        let wasVisible = hasVisibleStatusItem
        defer {
            // Availability or permission checks can disable the provider during this call.
            lastSync = (settings.enabled(provider), settings.generation(provider))
            updateActivityMonitoring(background: background)
            updateStatusSpinner()
            if wasVisible != hasVisibleStatusItem { onVisibilityChange?() }
        }
        // An explicit retry may clear an expired delay, but must not bypass
        // a server-provided Retry-After window.
        if enabled && lastSync?.enabled != true { nextFetch = .distantPast }
        if provider == .claude {
            let availability = claudeAvailability()
            if availability != .availableOrUnknown {
                if settings.enabled(provider) { settings.setEnabled(false, for: provider) }
                if let item {
                    StatusMenuPresentation.unregister(item)
                    NSStatusBar.system.removeStatusItem(item)
                }
                item = nil
                snapshot = nil
                failure = nil
                onState?(L10n.text(availability.guidance ?? "메뉴바에서 꺼짐"))
                return
            }
        }
        if provider == .grok, let guidance = grokAvailability().guidance {
            if enabled { settings.setEnabled(false, for: provider) }
            if let item {
                StatusMenuPresentation.unregister(item)
                NSStatusBar.system.removeStatusItem(item)
            }
            item = nil
            snapshot = nil
            failure = nil
            onState?(L10n.text(guidance))
            return
        }
        let geminiGuidance = provider == .gemini ? geminiAvailability().guidance
            ?? (enabled && !geminiAccessibilityGranted() ? "손쉬운 사용 권한이 필요합니다" : nil) : nil
        if let guidance = geminiGuidance {
            if enabled { settings.setEnabled(false, for: provider) }
            if let item {
                StatusMenuPresentation.unregister(item)
                NSStatusBar.system.removeStatusItem(item)
            }
            item = nil
            snapshot = nil
            failure = nil
            onState?(L10n.text(guidance))
            return
        }
        if settings.enabled(provider) {
            if provider == .grok && !settings.grokUsageVerified {
                if let item {
                    StatusMenuPresentation.unregister(item)
                    NSStatusBar.system.removeStatusItem(item)
                }
                item = nil
                refresh()
                return
            }
            if item == nil {
                let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                status.autosaveName = "PlusCodex.\(provider.rawValue)"
                status.button?.configureMenuTracking(target: self, action: #selector(clicked))
                item = status
            }
            refresh()
            render()
        } else {
            if let item {
                StatusMenuPresentation.unregister(item)
                NSStatusBar.system.removeStatusItem(item)
            }
            self.item = nil
            snapshot = nil
            snapshotAt = nil
            failure = nil
            nextFetch = .distantPast
            onState?(L10n.text("메뉴바에서 꺼짐"))
        }
    }

    func reloadLocalization() {
        guard actions.count >= 3 else { return }
        actions[1].title = L10n.text("설정")
        actions[2].title = L10n.text("PlusCodex 종료")
        updateActivityView()
        // Recompute the current status text as well; otherwise a status
        // emitted before the language change can remain in the old language.
        synchronize()
    }

    func presentation(offline: Bool, checking: Bool) {
        let reconnected = self.offline && !offline
        let wasChecking = self.checking
        self.offline = offline
        self.checking = checking
        render(allowingTrackedUpdateTransition: menuTracking && wasChecking != checking)
        if reconnected {
            nextFetch = .distantPast
            refresh()
        }
    }

    func refresh() {
        guard settings.enabled(provider), !fetching, !offline else { return }
        guard Date() >= nextFetch else {
            if snapshot == nil && failure == nil { onState?(L10n.text("다음 사용량 조회 대기 중")) }
            return
        }
        fetching = true
        throttledUntil = throttledUntil.filter { $0.value > Date() }
        let deadlines = throttledUntil
        if deadlines.isEmpty {
            onState?(L10n.text("사용량 확인 중"))
            render()
        }
        let provider = self.provider
        let fetchUsage = self.fetchUsage
        let authenticationRevision = self.authenticationRevision
        let loginRevision = activitySource.loginRevision
        let generation = settings.generation(provider)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let revision = authenticationRevision(provider)
            let login = provider == .gemini ? loginRevision() : nil
            let delayed = deadlines[revision].map { $0 > Date() } ?? false
            let result = delayed ? nil : Result { try fetchUsage(provider) }
            let currentRevision = delayed ? revision : authenticationRevision(provider)
            let unchanged = revision == currentRevision
            let currentLogin = provider == .gemini && !delayed ? loginRevision() : login
            RunLoop.main.perform(inModes: [.default, .eventTracking, .modalPanel]) { [weak self] in
                guard let self else { return }
                self.fetching = false
                // A settings change invalidates the presentation, not the server's
                // deadline. Never transfer that deadline to a different credential.
                if unchanged, let result {
                    switch result {
                    case .success(let usage):
                        if let date = usage.throttledUntil { self.throttledUntil[revision] = date }
                    case .failure(UsageFailure.throttled(let date)):
                        self.throttledUntil[revision] = date
                    default: break
                    }
                }
                guard self.settings.enabled(provider) else { return }
                if provider == .gemini {
                    // CLI credentials can invalidate an anonymous session, but can
                    // never name or replace a verified Antigravity account.
                    let anonymousChange = self.selectedActivityAccount == nil && self.activityCredentialRevision != currentRevision
                    self.activityCredentialRevision = currentRevision
                    if anonymousChange || self.activityLoginRevision != currentLogin {
                        self.selectActivityAccount(nil, loginRevision: currentLogin, resetSession: true)
                    }
                }
                guard unchanged, login == currentLogin, self.settings.generation(provider) == generation else {
                    self.snapshot = nil
                    self.snapshotAt = nil
                    self.failure = nil
                    self.nextFetch = .distantPast
                    self.refresh()
                    return
                }
                guard let result else {
                    if self.snapshotRevision != revision || self.snapshotLoginRevision != login {
                        self.snapshot = nil
                        self.snapshotAt = nil
                        self.onQuota?(nil)
                    }
                    if self.snapshot == nil && self.failure == nil { self.onState?(L10n.text("다음 사용량 조회 대기 중")) }
                    self.render()
                    return
                }
                switch result {
                case .success(let usage):
                    let snapshot = usage.snapshot
                    if provider == .grok {
                        guard self.grokAvailability() == .readyToCheck else {
                            self.settings.setEnabled(false, for: provider)
                            self.onState?(L10n.text("Grok에 로그인하세요."))
                            return
                        }
                        guard GrokAvailability.hasDisplayableUsage(snapshot) else {
                            self.settings.setEnabled(false, for: provider)
                            self.onState?(L10n.text("이 계정에서 사용량 퍼센트를 제공하지 않습니다."))
                            return
                        }
                    }
                    self.selectActivityAccount(usage.activityEmail, loginRevision: login)
                    self.snapshot = snapshot
                    self.onQuota?(snapshot.quota)
                    self.snapshotAt = Date()
                    self.snapshotRevision = revision
                    self.snapshotLoginRevision = login
                    self.failure = nil
                    self.nextFetch = Date().addingTimeInterval(provider == .claude ? 300 : 60)
                    if provider == .grok { self.settings.setGrokUsageVerified(true) }
                    self.onState?(snapshot.quota.windows.isEmpty && provider == .claude
                        ? L10n.text("Claude Desktop 연결됨 · 사용량 수치 미제공")
                        : snapshot.account?.email ?? L10n.text("연결됨 · 사용량 조회 완료"))
                case .failure(let error):
                    let noSubscriptionUsage = (error as? UsageFailure).map {
                        if case .subscriptionUsageUnavailable = $0 { return true }
                        return false
                    } ?? false
                    if provider == .grok && noSubscriptionUsage {
                        self.settings.setEnabled(false, for: provider)
                        self.onState?(error.localizedDescription)
                        return
                    }
                    self.failure = error.localizedDescription
                    let invalidCredentials: Bool
                    switch error as? UsageFailure {
                    case .authentication?, .credentialsUnavailable?, .missingScope?, .subscriptionUsageUnavailable?:
                        invalidCredentials = true
                    default: invalidCredentials = false
                    }
                    // Only a confirmed unchanged credential revision may retain old usage.
                    if invalidCredentials || (revision == nil && login == nil)
                        || revision != self.snapshotRevision || login != self.snapshotLoginRevision
                        || !QuotaMenuView.canShowPreviousUsage(self.snapshot?.quota, updatedAt: self.snapshotAt) {
                        self.snapshot = nil
                        self.onQuota?(nil)
                        self.snapshotAt = nil
                    }
                    if case UsageFailure.throttled = error { self.nextFetch = .distantPast }
                    else { self.nextFetch = Date().addingTimeInterval(provider == .claude ? 300 : 60) }
                    self.onState?(error.localizedDescription)
                }
                self.render()
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    private func render(allowingTrackedUpdateTransition: Bool = false) {
        // Claude Desktop can be connected without providing a usage percentage.
        // Keep that state in Settings, but do not occupy the menu bar with an empty item.
        if provider == .claude {
            let wasVisible = hasVisibleStatusItem
            let visible = failure != nil || offline || snapshot?.quota.windows.isEmpty == false
            item?.isVisible = visible
            item?.button?.isHidden = !visible
            if wasVisible != hasVisibleStatusItem { onVisibilityChange?() }
        }
        let showRemaining = settings.showRemaining(provider)
        let formatted = MenuBarFormat.render(settings.menuBarFormat(provider), quota: snapshot?.quota,
                                             showRemaining: showRemaining)
        let percent = formatted.isEmpty ? "" : " " + formatted
        let showingPreviousUsage = failure != nil
            && QuotaMenuView.canShowPreviousUsage(snapshot?.quota, updatedAt: snapshotAt)
        let unavailable = offline || (failure != nil && !showingPreviousUsage)
        iconUnavailable = unavailable
        updateStatusSpinner()
        let title = NSAttributedString(string: unavailable ? "" : percent, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.labelColor])
        statusImageRenderer.configure(title: title, unavailable: unavailable)
        updateStatusImage()
        let unavailableTitle = L10n.text(offline ? "네트워크 연결 없음" : "사용량 조회 실패")
        let usageAccessibility = provider.name + percent
        item?.button?.setAccessibilityLabel(unavailable ? provider.name + " " + unavailableTitle
            : showingPreviousUsage ? L10n.text("이전 조회") + " · " + usageAccessibility : usageAccessibility)
        let overlay = unavailable || checking
        let intro = fetching && snapshot == nil && !overlay
        if menuTracking && !allowingTrackedUpdateTransition,
           let panel = dashboard.view as? QuotaMenuView, !panel.intro || intro,
           panel.matchesStatus(offline: offline, failureScreen: failure != nil && !showingPreviousUsage, failure: failure) {
            panel.update(quota: snapshot?.quota, account: snapshot?.account,
                         updatedAt: snapshotAt, failure: failure, preserveHeight: true)
            updateActivityView()
            return
        }
        if overlay, overlayHeight == nil, let view = dashboard.view {
            let probe = NSMenu()
            let row = NSMenuItem()
            row.view = NSView(frame: view.frame)
            probe.addItem(row)
            overlayHeight = menu.size.height - (probe.size.height - view.frame.height)
        }
        if !overlay { overlayHeight = nil }
        // Reuse ordinary usage panels across polling and menu opens. Rebuild
        // state screens so their immutable captions and layout stay correct.
        if !overlay, !intro, let panel = dashboard.view as? QuotaMenuView,
           !panel.intro, !panel.checkingForUpdates, !panel.offline, !panel.showsFailureScreen,
           panel.showRemaining == showRemaining {
            panel.update(quota: snapshot?.quota, account: snapshot?.account,
                         updatedAt: snapshotAt, failure: failure)
        } else {
            dashboard.view = QuotaMenuView(quota: snapshot?.quota, account: snapshot?.account,
                updatedAt: snapshotAt, failure: failure, intro: intro,
                checkingForUpdates: checking, offline: offline,
                preservedHeight: overlayHeight, provider: provider, showRemaining: showRemaining)
        }
        actions.filter { $0.isHidden != overlay }.forEach { $0.isHidden = overlay }
        updateActivityView()
    }

    private func updateActivityView(rowsUnchanged: Bool = false) {
        updateStatusSpinner()
        let showingPreviousUsage = failure != nil
            && QuotaMenuView.canShowPreviousUsage(snapshot?.quota, updatedAt: snapshotAt)
        let unavailable = offline || (failure != nil && !showingPreviousUsage)
        let overlay = unavailable || checking
        if overlay {
            if !activityItem.isHidden { activityItem.isHidden = true }
            return
        }
        if rowsUnchanged && !menuTracking { return }
        let visible = readReceipts.visibleRows(activities)
        if visible.isEmpty {
            if let view = activityItem.view as? ThreadActivityView {
                view.update(activities: [], preserveHeight: menuTracking, connected: activityConnected, incompatible: false)
            }
            if !activityItem.isHidden { activityItem.isHidden = true }
            return
        }
        if let view = activityItem.view as? ThreadActivityView {
            view.update(activities: visible, preserveHeight: menuTracking, connected: activityConnected, incompatible: false)
        } else {
            activityItem.view = ThreadActivityView(activities: visible) { [weak self] opened in
                guard let self else { return }
                self.readReceipts.acknowledge(opened)
                self.onRead?(opened)
                self.updateActivityView()
            }
            (activityItem.view as? ThreadActivityView)?.update(activities: visible, connected: activityConnected, incompatible: false)
        }
        let rowView = activityItem.view
        let alpha: CGFloat = activityConnected ? 1 : 0.55
        if rowView?.alphaValue != alpha { rowView?.alphaValue = alpha }
        if activityItem.isHidden { activityItem.isHidden = false }
    }

    private var statusIconSpinning: Bool {
        AppDelegate.shouldSpinStatusIcon(
            activities: activities,
            connected: activityConnected,
            wakeThreadID: nil,
            unavailable: iconUnavailable,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func updateStatusImage() {
        guard let button = item?.button else { statusImageRenderer.reset(); return }
        statusImageRenderer.display(on: button, frame: spinTimer != nil && !iconUnavailable ? spinFrame : nil)
    }

    private func updateStatusSpinner() {
        let spinning = !statusMotionSuspended && item != nil && statusIconSpinning
        if spinning, spinTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 16, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.spinFrame = (self.spinFrame + 1) % CodexStatusIcon.spinFrameCount
                self.updateStatusImage()
            }
            spinTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .eventTracking)
        } else if !spinning, let timer = spinTimer {
            timer.invalidate()
            spinTimer = nil
            spinFrame = 0
            updateStatusImage()
        }
    }

    @objc private func threadNotificationChanged() { updateActivityView() }

    @objc private func clicked() {
        guard let button = item?.button else { return }
        if StatusMenuPresentation.isRightClick {
            contextMenu().popUpFollowingSystemAppearance(from: button)
        } else {
            // Prepare the existing full-size checking screen before AppKit starts menu tracking.
            onOpen?()
            render()
            menu.popUpFollowingSystemAppearance(from: button)
        }
    }
    private func contextMenu() -> NSMenu {
        let updateAction = onCheckForUpdates == nil ? nil : #selector(checkForUpdates)
        return StatusMenuBuilder.makeContextMenu(disableTitle: L10n.text("%@ 끄기", provider.name), target: self,
                                                 settingsAction: #selector(settingsClicked), updateAction: updateAction,
                                                 disableAction: #selector(disable), quitAction: #selector(quit))
    }
    func menuWillOpen(_ menu: NSMenu) {
        menuTracking = true
        refresh()
        pollActivities()
    }
    func menuDidClose(_ menu: NSMenu) {
        menuTracking = false
        render()
        updateActivityView()
    }
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        StatusMenuActionButton.willHighlight(item, in: menu)
        (activityItem.view as? ThreadActivityView)?.refreshHover()
    }
    func dismissMenu() { menu.cancelTracking() }
    @objc private func disable() {
        // Remove the status item only after AppKit finishes tracking its context menu.
        DispatchQueue.main.async { self.settings.setEnabled(false, for: self.provider) }
    }
    @objc private func settingsClicked() { onSettings?() }
    @objc private func checkForUpdates() { onCheckForUpdates?() }
    @objc private func quit() { NSApp.terminate(nil) }

    var testHookMenu: NSMenu { menu }
    var testHookContextMenu: NSMenu { contextMenu() }
    var testHookHasStatusItem: Bool { item != nil }
    var testHookFetching: Bool { fetching }
    var testHookActivityPolling: Bool { activityPolling }
    var testHookStatusItemVisible: Bool { hasVisibleStatusItem }
    var testHookActivityItem: NSMenuItem { activityItem }
    var testHookReadConfirmationDelay: TimeInterval? { visibleReadConfirmationTimer?.fireDate.timeIntervalSinceNow }
    func testHookSetActivities(_ value: [ThreadActivity], connected: Bool = true) {
        activities = value
        activityConnected = connected
        updateActivityView()
    }
    func testHookApplyActivities(_ value: [ThreadActivity], viewedAt: [String: Double] = [:], connected: Bool = true,
                                 visibleConversationID: String? = nil,
                                 observedAt: Double = ProcessInfo.processInfo.systemUptime) {
        applyPolledActivities(value, viewedAt: viewedAt, connected: connected,
                              visibleConversationID: visibleConversationID, observedAt: observedAt)
    }
    func testHookPresentation(quota: Quota?, fetching: Bool, checking: Bool, offline: Bool) {
        snapshot = quota.map { QuotaSnapshot(quota: $0, account: nil) }
        self.fetching = fetching; self.checking = checking; self.offline = offline
        render()
    }
    func testHookSetFailure(_ value: String?) {
        failure = value
        render()
    }
}
