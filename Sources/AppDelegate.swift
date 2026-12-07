import AppKit
import Network

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem?
    private var fallbackItem: NSStatusItem?
    private var timer: Timer?
    private var fetching = false
    private var refreshPending = false
    private var completionRefreshTimer: Timer?
    private var lastRefreshStartedAt = Date.distantPast
    private var refreshGeneration = 0
    private var codexAuthRevision = CodexAuthRevision.current()
    private var quota: Quota?
    private var schedulingQuota: Quota?
    private let resetSchedule = CodexResetSchedule()
    private var account: CodexAccount?
    private var updatedAt: Date?
    private var failure: String?
    private var codexExecutableMissing = false
    private var activityMonitor: ThreadActivityMonitor?
    private var activities: [ThreadActivity] = []
    private var activityConnected = false
    private var activityCompatibilityIssue = false
    private var spinTimer: Timer?
    private let statusImageRenderer = StatusBarImageRenderer(provider: .codex)
    private var spinFrame = 0
    private var iconUnavailable = false
    private var activityItem: NSMenuItem?
    private var dashboardItem: NSMenuItem?
    private var quitItem: NSMenuItem?
    private var separatorItem: NSMenuItem?
    private var builtItems: StatusMenuBuilder.Items?
    private var readReceipts = ThreadActivityReadReceipts()
    private var recordAccount: String?
    private var recordScope: String?
    private var recordSession = UUID()
    private var recordSuspended = false

    private func selectRecordAccount(_ identity: String?, principal: CodexActivityPrincipal? = nil,
                                     signedOut: Bool = false) {
        let scope = identity.flatMap { email in principal.map { ThreadRecordScope.activityAccount(email, $0) } }
        let changed = recordAccount != identity || (scope != nil && scope != recordScope)
        let suspended = scope == nil
        if changed {
            recordAccount = identity
            recordScope = scope
            recordSession = UUID()
            readReceipts = scope.map { ThreadActivityReadReceipts(defaults: .standard, account: $0) } ?? ThreadActivityReadReceipts()
        }
        let updateMenu = changed || recordSuspended != suspended
        recordSuspended = suspended
        if let recordScope {
            notifications.selectCodexAccount(.workspace(recordScope, generation: recordSession, verified: !suspended))
        } else {
            notifications.selectCodexAccount(signedOut ? .signedOut : .unresolved)
        }
        if updateMenu {
            activities.removeAll()
            activityConnected = false
            updateActivityView()
        }
        activityMonitor?.selectAccount(identity, principal: principal)
    }

    // account/read is optional and quota failures also occur offline. Only the
    // CLI's explicit signed-out result authorizes removing stored task banners.
    static func codexIsSignedOut(binary: String? = CLIInstallation.executable(.codex)) -> Bool {
        guard let binary else { return false }
        let command = Process(), output = Pipe()
        command.executableURL = URL(fileURLWithPath: binary)
        command.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        command.arguments = ["login", "status"]
        command.standardInput = FileHandle.nullDevice
        command.standardOutput = output
        command.standardError = output
        let finished = DispatchSemaphore(value: 0)
        command.terminationHandler = { _ in finished.signal() }
        do { try command.run() } catch { return false }
        guard finished.wait(timeout: .now() + 3) == .success else {
            if command.isRunning { command.terminate() }
            return false
        }
        guard command.terminationStatus == 1 else { return false }
        return String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "Not logged in"
    }
    private let notificationSettings = NotificationSettings()
    private lazy var notifications = AppNotifications(settings: notificationSettings)
    private lazy var permissionOnboarding = PermissionOnboarding(
        notificationsNeeded: { [weak self] in
            self?.notificationSettings.anyEnabled == true || ThreadNotificationPreferences().hasEnabledOverrides
        },
        geminiEnabled: { [weak self] in self?.providerSettings.enabled(.gemini) == true })
    private let updater = AppUpdater()
    private var checkingForUpdates = false
    private var menuTracking = false
    private let networkMonitor = NWPathMonitor()
    private var offline = false
    private var stateScreenHeight: CGFloat?
    private let providerSettings = ProviderSettings()
    private let wakeSettings = CodexWakeSettings()
    private lazy var wakeScheduler = CodexWakeScheduler(settings: wakeSettings)
    private lazy var settingsWindow: AISettingsWindow = {
        let controller = AISettingsWindow(settings: providerSettings,
                                          notificationSettings: notificationSettings,
                                          wakeSettings: wakeSettings)
        controller.onWakeSettingsChanged = { [weak self] in
            guard let self else { return }
            self.wakeScheduler.tick(quota: self.quota, offline: self.offline)
        }
        controller.onVisibilityChanged = { visible in
            if visible {
                NSApp.setActivationPolicy(.regular)
                NSApp.unhideWithoutActivation()
            } else {
                // Hide before withdrawing the Dock entry so pending foreground
                // activation cannot restore the just-closed settings window.
                // The menu-bar process and its existing status items stay alive.
                NSApp.hide(nil)
                NSApp.setActivationPolicy(.accessory)
            }
        }
        return controller
    }()
    private var extraProviders: [ProviderStatusController] = []
    private var settingsItem: NSMenuItem?
    private lazy var statusWindow: StatusWindow = {
        let controller = StatusWindow()
        controller.onRefresh = { [weak self] in self?.refresh() }
        return controller
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(threadNotificationChanged),
            name: .threadNotificationPreferenceChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(languageDidChange),
                                               name: .plusCodexLanguageDidChange, object: nil)
        let duplicates = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "local.codexquota.menubar")
        if duplicates.contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            NSApp.terminate(nil)
            return
        }
        extraProviders = [AIProvider.claude, .grok, .gemini].map { provider in
            let controller = ProviderStatusController(provider: provider, settings: providerSettings)
            controller.onOpen = { [weak self] in self?.prepareMenuOpenUpdateCheck() }
            controller.onSettings = { [weak self] in self?.openSettings() }
            if AppUpdater.supportsUpdates {
                controller.onCheckForUpdates = { [weak self] in self?.checkForUpdates() }
            }
            controller.onState = { [weak self] in self?.settingsWindow.update(provider, status: $0) }
            controller.onQuota = { [weak self] in self?.settingsWindow.updateMenuBarQuota(provider, quota: $0) }
            controller.onVisibilityChange = { [weak self] in
                DispatchQueue.main.async { self?.updateFallbackItem() }
            }
            controller.onCompletion = { [weak self] activity in self?.notifications.completed(activity) }
            controller.onFailure = { [weak self] activity in self?.notifications.failed(activity) }
            controller.onAttention = { [weak self] event in self?.notifications.attentionNeeded(event) }
            controller.onRead = { [weak self] activity in self?.notifications.threadRead(activity) }
            controller.startActivityMonitoring()
            return controller
        }
        providerSettings.onChange = { [weak self] in
            self?.synchronizeProviders()
            self?.permissionOnboarding.checkIfNeeded()
        }
        synchronizeProviders()
        render()
        networkMonitor.pathUpdateHandler = { [weak self] path in
            let disconnected = path.status != .satisfied
            RunLoop.main.perform(inModes: [.default, .eventTracking, .modalPanel]) {
                guard let self, self.offline != disconnected else { return }
                self.offline = disconnected
                self.extraProviders.forEach { $0.presentation(offline: disconnected, checking: self.checkingForUpdates) }
                self.render()
                if !disconnected {
                    self.refresh()
                    self.updater.checkOnMenuOpen()
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        networkMonitor.start(queue: DispatchQueue(label: "PlusCodex.network"))
        updater.onCheckingChanged = { [weak self] checking in
            RunLoop.main.perform(inModes: [.default, .eventTracking, .modalPanel]) {
                guard let self else { return }
                let wasChecking = self.checkingForUpdates
                self.checkingForUpdates = checking
                self.extraProviders.forEach { $0.presentation(offline: self.offline, checking: checking) }
                if !self.menuTracking || wasChecking != checking {
                    self.render(allowingTrackedUpdateTransition: self.menuTracking)
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        updater.onUpdateAvailable = { [weak self] version, build in
            self?.notifications.updateAvailable(version: version, build: build)
        }
        notifications.onUpdateNotificationOpened = { [weak self] in
            self?.checkForUpdates()
        }
        updater.onWillPresentUpdate = { [weak self] in
            self?.builtItems?.menu.cancelTracking()
            self?.extraProviders.forEach { $0.dismissMenu() }
        }
        // Explain each permission first; only the guide's explicit action requests consent.
        notifications.start(requestAuthorization: false)
        do { try LoginLaunchController().applyInitialDefault() }
        catch { NSLog("PlusCodex login item: %@", error.localizedDescription) }
        updater.start()
        activityMonitor = ThreadActivityMonitor { [weak self] activities, connected in
            guard let self, !self.recordSuspended else { return }
            self.activities = activities
            self.activityConnected = connected
            self.updateActivityView()
        }
        activityMonitor?.onCompletion = { [weak self] activity in
            guard let self else { return }
            self.scheduleCompletionRefresh()
            // Automatic wake is maintenance work; do not pin its success as
            // an unread user task or generate a completion notification.
            guard activity.id != self.wakeSettings.threadID else { return }
            self.readReceipts.markCompleted(activity)
            self.notifications.completed(activity)
            self.updateActivityView()
        }
        activityMonitor?.onRead = { [weak self] activity in
            guard let self else { return }
            self.readReceipts.acknowledgeExternally(activity)
            self.notifications.threadRead(activity)
            self.updateActivityView()
        }
        activityMonitor?.onFailure = { [weak self] activity in self?.notifications.failed(activity) }
        activityMonitor?.onArchive = { [weak self] id in
            self?.readReceipts.forget(id)
            self?.activities.removeAll { $0.id == id }
            self?.updateActivityView()
        }
        activityMonitor?.onAttention = { [weak self] event in self?.notifications.attentionNeeded(event) }
        activityMonitor?.onCompatibilityChanged = { [weak self] incompatible in
            guard let self, self.activityCompatibilityIssue != incompatible else { return }
            self.activityCompatibilityIssue = incompatible
            self.updateActivityView()
        }
        notifications.isAttentionRequestCurrent = { [weak self] in self?.isAttentionRequestCurrent($0) == true }
        activityMonitor?.start()
        timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            self?.render()
            self?.checkCodexLoginChange()
            self?.requestRefresh(retryWhenBusy: false)
            self?.extraProviders.forEach { $0.synchronize() }
            if let self { self.wakeScheduler.tick(quota: self.quota, offline: self.offline) }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wokeFromSleep),
                                                         name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(codexApplicationActivated(_:)),
                                                         name: NSWorkspace.didActivateApplicationNotification, object: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.permissionOnboarding.checkIfNeeded()
        }
    }

    private func isAttentionRequestCurrent(_ event: ThreadAttentionEvent) -> Bool {
        let original = event.activity
        if original.provider == .codex {
            guard activityConnected, let turn = original.latestTurn?.id,
                  let row = activities.first(where: { $0.id == original.id }),
                  row.stateConfirmed, row.latestTurn?.id == turn else { return false }
            if let identity = event.requestIdentity {
                return row.pendingRequests.contains { $0.identity == identity && $0.kind == event.kind }
            }
            return row.isWaitingForApproval
        }
        return extraProviders.first { $0.provider == original.provider }?
            .isAttentionRequestCurrent(id: original.id, identity: event.requestIdentity) == true
    }

    @objc private func codexApplicationActivated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let bundleID = app.bundleIdentifier else { return }
        if bundleID == "com.openai.codex" {
            // The auth file may be written just after Codex regains focus from a browser sign-in.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.checkCodexLoginChange()
            }
        } else if ["com.anthropic.claudefordesktop", "com.google.antigravity"].contains(bundleID) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.extraProviders.forEach { $0.synchronize() }
            }
        }
    }

    private func checkCodexLoginChange() {
        let revision = CodexAuthRevision.current()
        guard revision != codexAuthRevision else { return }
        invalidateCodexRevision(revision)
        if providerSettings.enabled(.codex) { requestRefresh(retryWhenBusy: true) }
    }

    private func invalidateCodexRevision(_ revision: CodexAuthRevision) {
        codexAuthRevision = revision
        notifications.invalidateResetAccount()
        // A token refresh also replaces auth.json. Suspend delivery until the
        // next account/read can distinguish a rotation from a workspace switch.
        selectRecordAccount(recordAccount)
        if offline || !providerSettings.enabled(.codex) {
            // No quota fetch will check this revision while polling is disabled.
            let session = recordSession
            DispatchQueue.global(qos: .utility).async {
                guard Self.codexIsSignedOut() else { return }
                DispatchQueue.main.async {
                    guard self.recordSuspended, self.recordSession == session,
                          CodexAuthRevision.current() == revision else { return }
                    self.selectRecordAccount(nil, signedOut: true)
                }
            }
        }
        schedulingQuota = nil
        resetSchedule.invalidateAccount()
        quota = nil
        account = nil
        updatedAt = nil
        failure = nil
        render()
    }

    @objc private func wokeFromSleep() {
        refresh()
        extraProviders.forEach { $0.synchronize() }
        wakeScheduler.tick(quota: quota, offline: offline)
    }

    @objc private func refresh() { requestRefresh(retryWhenBusy: true) }

    private func scheduleCompletionRefresh() {
        // Batch simultaneous completions without delaying indefinitely under load.
        guard completionRefreshTimer == nil else { return }
        let delay = max(2, 10 - Date().timeIntervalSince(lastRefreshStartedAt))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            self?.completionRefreshTimer = nil
            self?.requestRefresh(retryWhenBusy: true)
        }
        completionRefreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
    }

    private func requestRefresh(retryWhenBusy: Bool) {
        guard providerSettings.enabled(.codex), !offline else { return }
        if fetching {
            if retryWhenBusy { refreshPending = true }
            return
        }
        let requestRevision = CodexAuthRevision.current()
        let requestStartedAt = Date()
        lastRefreshStartedAt = requestStartedAt
        if requestRevision != codexAuthRevision { invalidateCodexRevision(requestRevision) }
        refreshGeneration += 1
        let generation = refreshGeneration
        fetching = true
        statusWindow.update(quota: quota, fetching: true, failure: nil)
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try QuotaClient.fetchSnapshot { quota in
                RunLoop.main.perform(inModes: [.default, .eventTracking, .modalPanel]) {
                    guard self.refreshGeneration == generation,
                          CodexAuthRevision.current() == requestRevision,
                          self.providerSettings.enabled(.codex) else { return }
                    self.quota = quota
                    self.updatedAt = Date()
                    self.failure = nil
                    self.codexExecutableMissing = false
                    self.render()
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            } }
            let snapshot = try? result.get()
            let signedOut = snapshot?.account?.email == nil && snapshot?.activityPrincipal == nil && Self.codexIsSignedOut()
            RunLoop.main.perform(inModes: [.default, .eventTracking, .modalPanel]) {
                self.fetching = false
                let revision = CodexAuthRevision.current()
                if revision != requestRevision {
                    self.invalidateCodexRevision(revision)
                    self.refreshPending = true
                } else if self.providerSettings.enabled(.codex) {
                    if signedOut { self.selectRecordAccount(nil, signedOut: true) }
                    switch result {
                case .success(let snapshot):
                    self.notifications.checkThresholds(snapshot.quota, account: snapshot.account)
                    self.notifications.scheduleResetCreditExpiry(snapshot.rateLimitResetCredits,
                        account: snapshot.account, requestStartedAt: requestStartedAt)
                    // Notification validation must use the server response, not
                    // the deadline stabilized for menu display and wake scheduling.
                    self.notifications.scheduleResets(snapshot.quota, account: snapshot.account,
                                                       requestStartedAt: requestStartedAt)
                    self.quota = snapshot.quota
                    self.account = snapshot.account
                    let refreshedAt = Date()
                    let scheduledQuota = self.resetSchedule.update(snapshot.quota, account: snapshot.account,
                                                                   now: refreshedAt)
                    self.schedulingQuota = self.resetSchedule.resolvedAccount == nil ? nil : scheduledQuota
                    self.updatedAt = refreshedAt
                    self.failure = nil
                    self.codexExecutableMissing = false
                    self.settingsWindow.update(.codex, status: snapshot.account?.email ?? L10n.text("연결됨 · 사용량 조회 완료"))
                    if let identity = self.resetSchedule.resolvedAccount {
                        if !signedOut { self.selectRecordAccount(identity, principal: snapshot.activityPrincipal) }
                        self.wakeSettings.selectAccount(identity)
                        self.wakeScheduler.tick(quota: snapshot.quota, offline: self.offline,
                                                quotaFetchedAt: refreshedAt, now: refreshedAt)
                    }
                case .failure(let error):
                    self.notifications.invalidateResetAccount()
                    self.failure = error.localizedDescription
                    self.codexExecutableMissing = (error as? QuotaError)?.isMissingExecutable == true
                    self.settingsWindow.update(.codex, status: error.localizedDescription)
                    }
                }
                self.render()
                if self.refreshPending && self.providerSettings.enabled(.codex) && !self.offline {
                    self.refreshPending = false
                    self.requestRefresh(retryWhenBusy: false)
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    private func render(allowingTrackedUpdateTransition: Bool = false) {
        let effectiveQuota = quota?.effectiveQuota(account: account)
        settingsWindow.updateMenuBarQuota(.codex, quota: effectiveQuota)
        statusWindow.update(quota: quota, fetching: fetching, failure: failure)
        let showingPreviousUsage = failure != nil
            && QuotaMenuView.canShowPreviousUsage(quota, updatedAt: updatedAt)
        let failureScreen = failure != nil && !showingPreviousUsage
        let unavailable = offline || codexExecutableMissing || failureScreen
        let percent = unavailable ? "" : MenuBarFormat.render(providerSettings.menuBarFormat(.codex),
            quota: effectiveQuota, showRemaining: providerSettings.showRemaining(.codex))
        if let button = item?.button {
            iconUnavailable = unavailable
            updateStatusSpinner()
            let title = NSAttributedString(string: unavailable || percent.isEmpty ? "" : " " + percent, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: unavailable ? 9 : 11, weight: .medium),
                .foregroundColor: unavailable ? NSColor.systemGray : NSColor.labelColor
            ])
            statusImageRenderer.configure(title: title, unavailable: unavailable)
            updateStatusImage()
            let unavailableTitle = L10n.text(offline ? "네트워크 연결 없음"
                : codexExecutableMissing ? "Codex를 찾을 수 없음" : "사용량 조회 실패")
            let usageAccessibility = "Codex " + percent
            button.setAccessibilityLabel(unavailable ? unavailableTitle
                : showingPreviousUsage ? L10n.text("이전 조회") + " · " + usageAccessibility : usageAccessibility)
            let usageTitle = "Codex · " + percent
            button.setAccessibilityHelp(unavailable ? unavailableTitle
                : showingPreviousUsage ? L10n.text("이전 조회") + " · " + usageTitle : usageTitle)
        }
        // While tracking, mutate existing content only. Native menu restructuring
        // is deferred to close; update-check transitions keep their existing path.
        if menuTracking && !allowingTrackedUpdateTransition {
            if let panel = dashboardItem?.view as? QuotaMenuView {
                panel.update(quota: quota, account: account, updatedAt: updatedAt,
                             failure: failure)
            }
            updateActivityView()
            return
        }
        // Measure AppKit's native row heights before hiding them; the status panel
        // then occupies exactly the same menu content area, including action rows.
        let intro = false
        let oldPanel = dashboardItem?.view as? QuotaMenuView
        let stateScreen = (offline || codexExecutableMissing || failureScreen || checkingForUpdates)
            && builtItems != nil
        if stateScreen, stateScreenHeight == nil, let built = builtItems, let oldPanel {
            let probe = NSMenu()
            let row = NSMenuItem()
            row.view = NSView(frame: oldPanel.frame)
            probe.addItem(row)
            let padding = probe.size.height - oldPanel.frame.height
            stateScreenHeight = built.menu.size.height - padding
        }
        if !stateScreen { stateScreenHeight = nil }
        settingsItem?.isHidden = stateScreen
        if let panel = dashboardItem?.view as? QuotaMenuView, panel.intro == intro,
           panel.checkingForUpdates == checkingForUpdates, panel.offline == offline,
           panel.missingExecutable == codexExecutableMissing,
           panel.showsFailureScreen == failureScreen,
           panel.failure == failure,
           panel.showRemaining == providerSettings.showRemaining(.codex) {
            panel.update(quota: quota, account: account, updatedAt: updatedAt, failure: failure)
            return
        }
        let panel = QuotaMenuView(quota: quota, account: account, updatedAt: updatedAt,
                                  failure: failure, intro: intro, checkingForUpdates: stateScreen && checkingForUpdates,
                                  offline: stateScreen && offline,
                                  missingExecutable: stateScreen && codexExecutableMissing,
                                  preservedHeight: stateScreenHeight,
                                  showRemaining: providerSettings.showRemaining(.codex))
        if let dashboardItem, let built = builtItems {
            dashboardItem.view = panel
            StatusMenuBuilder.apply(intro: stateScreen, activity: built.activity,
                                    separator: built.separator, quit: built.quit)
            updateActivityView()
            return
        }
        let built = StatusMenuBuilder.make(intro: intro, dashboardView: panel, delegate: self,
                                           target: self, quitAction: #selector(quitApp))
        builtItems = built
        let settings = NSMenuItem(title: L10n.text("설정"), action: #selector(openSettings), keyEquivalent: ",")
        settings.image = nil
        settings.target = self
        built.menu.insertItem(settings, at: built.menu.index(of: built.quit))
        settingsItem = settings
        dashboardItem = built.dashboard
        activityItem = built.activity
        quitItem = built.quit
        separatorItem = built.separator
        updateActivityView()
        if offline || codexExecutableMissing || failure != nil || checkingForUpdates { render() }
    }

    @objc private func quitApp() { NSApp.terminate(nil) }

    @objc private func checkForUpdates() { updater.checkForUpdates() }

    @objc private func openSettings() {
        // A status menu can still own input while its item action is being
        // dispatched. Present on the normal run loop after tracking ends.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            guard let self else { return }
            self.checkCodexLoginChange()
            self.extraProviders.forEach { $0.synchronize() }
            self.settingsWindow.present()
        }
    }

    @objc private func languageDidChange() {
        quitItem?.title = L10n.text("PlusCodex 종료")
        settingsItem?.title = L10n.text("설정")
        extraProviders.forEach { $0.reloadLocalization() }
        updateFallbackItem()
        settingsWindow.reloadLocalization()
        statusWindow.reloadLocalization()
        updateActivityView()
        render()
    }

    private func synchronizeProviders() {
        if providerSettings.enabled(.codex) {
            if item == nil {
                item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                item?.autosaveName = "CodexQuota"
                item?.button?.configureMenuTracking(target: self, action: #selector(statusClicked))
                settingsWindow.update(.codex, status: account?.email ?? L10n.text("사용량 확인 중"))
                refresh()
            }
            render()
        } else {
            notifications.invalidateResetCreditExpiry()
            if let item {
                StatusMenuPresentation.unregister(item)
                NSStatusBar.system.removeStatusItem(item)
                self.item = nil
                settingsWindow.update(.codex, status: L10n.text("메뉴바에서 꺼짐"))
            }
        }
        extraProviders.forEach { $0.synchronize() }
        settingsWindow.synchronize()
        updateFallbackItem()
        updateStatusSpinner()
    }

    static func needsFallbackStatusItem(codexVisible: Bool, providerVisibility: [Bool]) -> Bool {
        !codexVisible && !providerVisibility.contains(true)
    }

    private func updateFallbackItem() {
        let needsFallback = Self.needsFallbackStatusItem(
            codexVisible: item?.isVisible ?? false,
            providerVisibility: extraProviders.map(\.hasVisibleStatusItem))
        if needsFallback {
            if fallbackItem == nil {
                let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                status.autosaveName = "PlusCodex.fallback"
                status.button?.image = CodexStatusIcon.plusCodexImage(size: 18)
                status.button?.imagePosition = .imageOnly
                status.button?.configureMenuTracking(target: self, action: #selector(fallbackStatusClicked))
                fallbackItem = status
            }
            let title = L10n.text("PlusCodex 설정")
            fallbackItem?.button?.setAccessibilityLabel(title)
        } else if let fallbackItem {
            StatusMenuPresentation.unregister(fallbackItem)
            NSStatusBar.system.removeStatusItem(fallbackItem)
            self.fallbackItem = nil
        }
    }

    private func prepareMenuOpenUpdateCheck() {
        if !offline { updater.checkOnMenuOpen() }
        let checking = updater.isChecking
        checkingForUpdates = checking
        extraProviders.forEach { $0.presentation(offline: offline, checking: checking) }
        render()
    }

    @objc private func fallbackStatusClicked() {
        guard let button = fallbackItem?.button else { return }
        if StatusMenuPresentation.isRightClick {
            fallbackContextMenu().popUpFollowingSystemAppearance(from: button)
        } else {
            openSettings()
        }
    }

    private func fallbackContextMenu() -> NSMenu {
        StatusMenuBuilder.makeContextMenu(target: self, settingsAction: #selector(openSettings),
                                          updateAction: updateCheckAction, quitAction: #selector(quitApp))
    }

    @objc private func statusClicked() {
        guard let button = item?.button else { return }
        if StatusMenuPresentation.isRightClick {
            contextMenu().popUpFollowingSystemAppearance(from: button)
        } else {
            // Prepare the existing full-size checking screen before AppKit starts menu tracking.
            prepareMenuOpenUpdateCheck()
            builtItems?.menu.popUpFollowingSystemAppearance(from: button)
        }
    }

    private func contextMenu() -> NSMenu {
        StatusMenuBuilder.makeContextMenu(disableTitle: L10n.text("Codex 끄기"), target: self,
                                          settingsAction: #selector(openSettings), updateAction: updateCheckAction,
                                          disableAction: #selector(disableCodex), quitAction: #selector(quitApp))
    }

    private var updateCheckAction: Selector? {
        AppUpdater.supportsUpdates ? #selector(checkForUpdates) : nil
    }

    @objc private func disableCodex() {
        DispatchQueue.main.async { self.providerSettings.setEnabled(false, for: .codex) }
    }

    func menuWillOpen(_ menu: NSMenu) {
        checkingForUpdates = updater.isChecking
        render()
        menuTracking = true
        refresh()
    }

    func menuDidClose(_ menu: NSMenu) {
        menuTracking = false
        render()
        updateActivityView()
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        (activityItem?.view as? ThreadActivityView)?.refreshHover()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Notification clicks also reopen the app. Settings must only open from the menu,
        // otherwise they steal focus before the notification delegate opens the Codex thread.
        refresh()
        extraProviders.forEach { $0.synchronize() }
        return false
    }

    // MARK: Test hooks (no production behavior change)
    func testHookSetActivities(_ value: [ThreadActivity], connected: Bool = true) {
        activities = value
        activityConnected = connected
        updateActivityView()
    }
    func testHookMenuWillOpen(_ menu: NSMenu) { menuWillOpen(menu) }
    func testHookRenderForMenu() { render() }
    var testHookDashboardView: NSView? { dashboardItem?.view }
    var testHookSettingsWindow: AISettingsWindow { settingsWindow }
    var testHookContextMenu: NSMenu { contextMenu() }
    var testHookFallbackContextMenu: NSMenu { fallbackContextMenu() }
    func testHookUpdateFallbackItem() { updateFallbackItem() }
    var testHookFallbackItem: NSStatusItem? { fallbackItem }
    var testHookMenu: NSMenu? { builtItems?.menu }
    var testHookMenuItemCount: Int {
        guard let built = builtItems else { return 0 }
        return [built.dashboard, built.activity, built.separator, built.quit]
            .filter { !$0.isHidden }.count
    }
    func testHookSetQuota(_ value: Quota?) { quota = value }
    func testHookSetMenuTracking(_ value: Bool) { menuTracking = value }
    func testHookSetUpdatedAt(_ value: Date?) { updatedAt = value }

    private func updateActivityView() {
        updateStatusSpinner()
        if stateScreenHeight != nil {
            if !menuTracking, activityItem?.isHidden == false { activityItem?.isHidden = true }
            return
        }
        let visible = recordSuspended ? [] : readReceipts.visibleRows(activities)
        if let view = activityItem?.view as? ThreadActivityView {
            view.update(activities: visible, preserveHeight: menuTracking, connected: activityConnected,
                        incompatible: activityCompatibilityIssue)
        } else if !menuTracking {
            activityItem?.view = ThreadActivityView(activities: visible) { [weak self] opened in
                guard let self else { return }
                self.readReceipts.acknowledge(opened)
                self.notifications.threadRead(opened)
                self.updateActivityView()
            }
            (activityItem?.view as? ThreadActivityView)?.update(activities: visible, connected: activityConnected,
                                                             incompatible: activityCompatibilityIssue)
        }
        let rowView = activityItem?.view
        let alpha: CGFloat = activityConnected ? 1 : 0.55
        if rowView?.alphaValue != alpha { rowView?.alphaValue = alpha }
        if !menuTracking, activityItem?.isHidden == true { activityItem?.isHidden = false }
    }

    /// A confirmed in-progress user task spins the Codex menu bar icon.
    /// Automatic wake runs are maintenance work and never spin it.
    static func shouldSpinStatusIcon(activities: [ThreadActivity], connected: Bool,
                                     wakeThreadID: String?, unavailable: Bool, reduceMotion: Bool) -> Bool {
        guard connected, !unavailable, !reduceMotion else { return false }
        return activities.contains { $0.stateConfirmed && $0.isRunning && $0.id != wakeThreadID }
    }

    private var statusIconSpinning: Bool {
        Self.shouldSpinStatusIcon(activities: activities, connected: activityConnected,
                                  wakeThreadID: wakeSettings.threadID, unavailable: iconUnavailable,
                                  reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func updateStatusImage() {
        guard let button = item?.button else { statusImageRenderer.reset(); return }
        statusImageRenderer.display(on: button, frame: spinTimer != nil && !iconUnavailable ? spinFrame : nil)
    }

    private func updateStatusSpinner() {
        let spinning = item != nil && statusIconSpinning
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

    func applicationWillTerminate(_ notification: Notification) { networkMonitor.cancel() }
    @objc private func threadNotificationChanged() { updateActivityView() }

    func testHookSetPresentation(offline: Bool, checking: Bool) {
        self.offline = offline
        checkingForUpdates = checking
        render()
    }
    func testHookSetMissingExecutable(_ value: Bool) {
        codexExecutableMissing = value
        render()
    }
    func testHookSetFailure(_ value: String?) {
        failure = value
        render()
    }
}
