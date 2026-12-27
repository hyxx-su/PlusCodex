import AppKit
import ServiceManagement
import UserNotifications

@main struct SettingsChecks {
    static func main() throws {
        _ = NSApplication.shared
        verifyCodexAPIKeyMode()
        verifyNotificationPermissionActivation()
        verifyGeminiPermissionActivation()
        let suite = "PlusCodex.settings.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var status: SMAppService.Status = .notRegistered
        var registrations = 0, removals = 0
        let login = LoginLaunchController(defaults: defaults, readStatus: { status }, register: {
            registrations += 1; status = .enabled
        }, unregister: { removals += 1; status = .notRegistered })
        try login.applyInitialDefault()
        try login.applyInitialDefault()
        precondition(login.requested && registrations == 1)
        try login.setEnabled(false)
        try login.applyInitialDefault()
        precondition(!login.requested && removals == 1 && registrations == 1)
        status = .requiresApproval
        precondition(!login.requested && login.requiresApproval && login.message.contains("허용"))
        let settings = ProviderSettings(defaults: defaults)
        let wakeSettings = CodexWakeSettings(defaults: defaults)
        var openedDiscordURL: URL?
        let window = AISettingsWindow(settings: settings, permissionOnboarding: passivePermissions(defaults),
                                      wakeSettings: wakeSettings, login: login,
                                      claudeAvailability: { .availableOrUnknown },
                                      grokAvailability: { .readyToCheck },
                                      geminiAvailability: { .readyToCheck },
                                      openDiscordURL: { openedDiscordURL = $0 })
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap(descendants)
        }
        func hasOnlyRequestedTooltips(_ views: [NSView]) -> Bool {
            views.allSatisfy {
                $0.toolTip == nil || $0.identifier?.rawValue.hasPrefix("menuBarFormat-help-") == true
            }
        }
        let root = window.window!.contentView!
        func verifyPickerHitTargets(_ button: NSButton, in root: NSView) {
            root.layoutSubtreeIfNeeded()
            let decorations = button.subviews.filter { $0 is NSTextField || $0 is NSImageView }
            precondition(decorations.count == 2, "Exercise both the visible title and chevron")
            var points = [NSPoint(x: button.bounds.midX, y: button.bounds.midY),
                          NSPoint(x: 1, y: button.bounds.midY),
                          NSPoint(x: button.bounds.maxX - 1, y: button.bounds.midY)]
            points += decorations.map {
                $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: button)
            }
            for point in points {
                let windowPoint = button.convert(point, to: nil)
                let hit = root.superview?.hitTest(windowPoint)
                precondition(hit === button,
                             "Picker decoration must route to its button: \(button.accessibilityLabel() ?? "")")
                precondition(hit?.mouseDownCanMoveWindow == false,
                             "A picker click must not become a settings-window drag")
            }
            let outside = button.convert(NSPoint(x: -2, y: button.bounds.midY), to: button.superview)
            precondition(button.hitTest(outside) == nil, "A picker must not capture adjacent controls")
            button.isHidden = true
            let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            precondition(root.superview?.hitTest(center) !== button, "A hidden picker must not capture clicks")
            button.isHidden = false
        }
        precondition(window.window!.isMovableByWindowBackground,
                     "Cover picker hits with the production window-drag configuration")
        for identifier in ["appLanguage", "codexWakeModel"] {
            let picker = descendants(root).compactMap { $0 as? NSButton }
                .first { $0.identifier?.rawValue == identifier }!
            verifyPickerHitTargets(picker, in: root)
        }
        precondition(window.window is SettingsTextEditingWindow,
                     "The actual settings window must route field-editor shortcuts without an Edit menu")
        let discord = descendants(root).compactMap { $0 as? NSButton }
            .first { $0.identifier?.rawValue == "settings-discord" }!
        precondition(discord.title == "디스코드 커뮤니티" && discord.accessibilityLabel() == "디스코드 커뮤니티")
        precondition(discord.image?.size == NSSize(width: 12, height: 12))
        precondition(discord.frame.height <= 24 && discord.frame.midX == 105,
                     "Keep the Discord button small and centered in the sidebar")
        let footer = root.subviews.compactMap { $0 as? NSTextField }
            .first { $0.stringValue == "Copyright 2026 hyxx-su" }!
        precondition(discord.frame.minY > footer.frame.maxY && discord.frame.maxX < 210,
                     "The Discord button must sit above the version/copyright footer")
        let discordPoint = discord.convert(NSPoint(x: discord.bounds.midX, y: discord.bounds.midY), to: nil)
        let discordHit = root.superview?.hitTest(discordPoint)
        precondition(discordHit === discord || discordHit?.isDescendant(of: discord) == true)
        discord.performClick(nil)
        precondition(openedDiscordURL?.absoluteString == "https://discord.gg/jR87pagNRG")
        try verifyDiscordLocalization(in: window, button: discord, settings: settings)
        precondition(hasOnlyRequestedTooltips(descendants(root)),
                     "Only the explicitly requested provider help buttons may show hover tooltips")
        wakeSettings.lastFailure = "Wake failure detail"
        window.synchronize()
        precondition(hasOnlyRequestedTooltips(descendants(root)),
                     "A failed wake must not restore its old tooltip")
        let wakeDescription = descendants(root).compactMap { $0 as? NSTextField }
            .first { $0.accessibilityHelp() == "Wake failure detail" }!
        wakeSettings.lastFailure = nil
        window.synchronize()
        precondition(wakeDescription.toolTip == nil && wakeDescription.accessibilityHelp()?.contains("사용량이 소모") == true,
                     "Recovery must restore accessible guidance without a hover tooltip")
        let toggles = descendants(window.window!.contentView!).compactMap { $0 as? NSSwitch }
        let providerToggles = toggles.filter { AIProvider(rawValue: $0.identifier?.rawValue ?? "") != nil }
        precondition(providerToggles.count == 4)
        let notificationToggles = toggles.filter {
            guard let raw = $0.identifier?.rawValue, raw.hasPrefix("notification-") else { return false }
            return NotificationKind(rawValue: String(raw.dropFirst("notification-".count))) != nil
        }
        precondition(notificationToggles.count == NotificationKind.allCases.count)
        let taskNotificationToggle = notificationToggles.first {
            $0.identifier?.rawValue == "notification-completion"
        }!
        precondition(taskNotificationToggle.accessibilityLabel() == "작업 알림")
        let settingsText = descendants(window.window!.contentView!).compactMap { $0 as? NSTextField }
        precondition(settingsText.contains { $0.stringValue == "작업 알림" })
        precondition(settingsText.contains { $0.stringValue == "새 작업의 완료 알림을 자동으로 활성화합니다." })
        precondition(descendants(window.window!.contentView!).compactMap { $0 as? NSButton }
            .contains { $0.accessibilityLabel() == "작업 알림" }, "Settings search must use the updated task-notification title")
        precondition(L10n.translation(NotificationKind.completion.titleKey, language: .english) == "Task notifications")
        precondition(L10n.translation(NotificationKind.completion.descriptionKey, language: .english)
            == "Automatically enable completion notifications for new tasks.")
        let expirySettings = NotificationSettings(defaults: defaults)
        let expiryWindow = AISettingsWindow(settings: settings, notificationSettings: expirySettings,
                                            permissionOnboarding: passivePermissions(defaults), login: login,
                                            claudeAvailability: { .availableOrUnknown },
                                            grokAvailability: { .readyToCheck },
                                            geminiAvailability: { .readyToCheck })
        let expiryToggle = descendants(expiryWindow.window!.contentView!).compactMap { $0 as? NSSwitch }
            .first { $0.identifier?.rawValue == "notification-resetCreditExpiry" }!
        precondition(expiryToggle.state == .on && expiryToggle.accessibilityLabel() == "초기화권 만료")
        expiryToggle.state = .off
        _ = expiryToggle.sendAction(expiryToggle.action, to: expiryToggle.target)
        precondition(!expirySettings.isEnabled(.resetCreditExpiry), "The expiry setting must use the existing notification controls")
        let cleanupToggle = descendants(expiryWindow.window!.contentView!).compactMap { $0 as? NSSwitch }
            .first { $0.identifier?.rawValue == "notification-autoCleanup" }!
        precondition(cleanupToggle.state == .off && cleanupToggle.accessibilityLabel() == "알림 자동 정리")
        precondition(cleanupToggle.toolTip == nil && cleanupToggle.accessibilityHelp()?.contains("알림센터 기록") == true)
        precondition(descendants(expiryWindow.window!.contentView!).compactMap { $0 as? NSTextField }
            .contains { $0.stringValue == "표시된 알림을 일정 시간이 지나면 자동으로 지웁니다." })
        cleanupToggle.state = .on
        _ = cleanupToggle.sendAction(cleanupToggle.action, to: cleanupToggle.target)
        precondition(expirySettings.autoCleanupEnabled && expirySettings.autoCleanupStartedAt != nil)
        let persistedSettings = NotificationSettings(defaults: defaults)
        precondition(persistedSettings.autoCleanupStartedAt == expirySettings.autoCleanupStartedAt)
        cleanupToggle.state = .off
        _ = cleanupToggle.sendAction(cleanupToggle.action, to: cleanupToggle.target)
        precondition(!expirySettings.autoCleanupEnabled && expirySettings.autoCleanupStartedAt == nil)
        precondition(hasOnlyRequestedTooltips(descendants(expiryWindow.window!.contentView!)),
                     "Toggling notification settings must not reintroduce hover tooltips")
        precondition(L10n.translation("알림 자동 정리", language: .english) == "Auto-clear notifications")
        if CommandLine.arguments.contains("--render-auto-cleanup") {
            let root = expiryWindow.window!.contentView!
            let navigation = descendants(root).compactMap { $0 as? NSButton }
                .first { $0.tag == 2 && $0.accessibilityLabel() == "알림" }!
            navigation.performClick(nil)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                cleanupToggle.state = appearance == .darkAqua ? .on : .off
                _ = cleanupToggle.sendAction(cleanupToggle.action, to: cleanupToggle.target)
                NSApp.appearance = NSAppearance(named: appearance)
                try snapshot(root, appearance: appearance,
                             path: "build/notification-auto-cleanup-\(appearance.rawValue).png")
            }
            cleanupToggle.state = .off
            _ = cleanupToggle.sendAction(cleanupToggle.action, to: cleanupToggle.target)
            NSApp.appearance = nil
        }
        let scrolls = descendants(window.window!.contentView!).compactMap { $0 as? NSScrollView }
        precondition(scrolls.contains { ($0.documentView?.frame.height ?? 0) > $0.frame.height },
                     "Additional notification options must remain scrollable")
        precondition(providerToggles.first { $0.identifier?.rawValue == "codex" }?.state == .on)
        precondition(providerToggles.first { $0.identifier?.rawValue == "claude" }?.state == .off)
        precondition(providerToggles.first { $0.identifier?.rawValue == "grok" }?.state == .off)
        precondition(providerToggles.first { $0.identifier?.rawValue == "gemini" }?.state == .off)
        precondition(toggles.first { $0.identifier?.rawValue == "launchAtLogin" }?.state == .off)
        precondition(window.window!.title == "설정")
        precondition(window.window!.contentView!.frame.size == NSSize(width: 680, height: 600))
        precondition(providerToggles.allSatisfy { $0.frame.width <= 54 })
        func verifyNotificationControls(in controller: AISettingsWindow, expectedCount: Int) {
            let root = controller.window!.contentView!
            let notificationNavigation = descendants(root).compactMap { $0 as? NSButton }
                .first { $0.tag == 2 && $0.accessibilityLabel() == "알림" }!
            notificationNavigation.performClick(nil)
            root.layoutSubtreeIfNeeded()
            let scroll = descendants(root).compactMap { $0 as? NSScrollView }
                .first { scroll in descendants(scroll).contains {
                    $0.identifier?.rawValue == "notification-permission"
                } }!
            let controls = descendants(scroll.documentView!).filter { view in
                guard !view.isHidden else { return false }
                return ["notification-permission", "notification-autoCleanup", "notification-completion"].contains(view.identifier?.rawValue ?? "")
                    || ["알림 소리", "재생 시간", "음량", "알림 테스트"].contains(view.accessibilityLabel() ?? "")
                        && (view is NSButton || view is NSSlider)
            }
            precondition(controls.count == expectedCount)
            let permissionCard = controls.first { $0.identifier?.rawValue == "notification-permission" }!.superview!
            let cleanupCard = controls.first { $0.identifier?.rawValue == "notification-autoCleanup" }!.superview!
            let optionsCard = controls.first { $0.identifier?.rawValue == "notification-completion" }!.superview!
            precondition(cleanupCard.frame.minY > permissionCard.frame.maxY)
            precondition(optionsCard.frame.minY > cleanupCard.frame.maxY,
                         "The cleanup card must sit between permission and notification-kind sections")
            for control in controls {
                // New sections extend the document beyond the viewport. Check
                // hit targets after bringing each control into the visible area.
                control.scrollToVisible(control.bounds)
                scroll.reflectScrolledClipView(scroll.contentView)
                root.layoutSubtreeIfNeeded()
                let point = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
                let hit = root.superview?.hitTest(point)
                precondition(hit === control || hit?.isDescendant(of: control) == true,
                             "\(control.accessibilityLabel() ?? "알림 컨트롤") click intercepted by \(String(describing: hit))")
                if let picker = control as? NSButton,
                   ["알림 소리", "재생 시간"].contains(picker.accessibilityLabel() ?? "") {
                    verifyPickerHitTargets(picker, in: root)
                }
            }
        }
        verifyNotificationControls(in: window, expectedCount: 5)
        let soundDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlusCodex-control-hit-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: soundDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: soundDirectory) }
        try Data("fixture".utf8).write(to: soundDirectory.appendingPathComponent("selected.caf"))
        defaults.set("selected.caf", forKey: "notifications.sound.customName")
        let customSoundSettings = NotificationSettings(defaults: defaults, soundDirectory: soundDirectory)
        let expandedWindow = AISettingsWindow(settings: settings,
                                              notificationSettings: customSoundSettings,
                                              permissionOnboarding: passivePermissions(defaults), login: login,
                                              claudeAvailability: { .availableOrUnknown },
                                              grokAvailability: { .readyToCheck },
                                              geminiAvailability: { .readyToCheck })
        verifyNotificationControls(in: expandedWindow, expectedCount: 7)
        precondition(hasOnlyRequestedTooltips(descendants(expandedWindow.window!.contentView!)))
        let volumeSlider = descendants(expandedWindow.window!.contentView!).compactMap { $0 as? NSSlider }
            .first { $0.accessibilityLabel() == "음량" }!
        precondition(volumeSlider.minValue == 0 && volumeSlider.maxValue == 200)
        precondition(volumeSlider.doubleValue == 100)
        precondition(volumeSlider.isContinuous, "Volume percentage must update during dragging")
        let claude = toggles.first { $0.identifier?.rawValue == "claude" }!
        claude.state = .on
        _ = claude.sendAction(claude.action, to: claude.target)
        precondition(settings.enabled(.claude))
        claude.state = .off
        _ = claude.sendAction(claude.action, to: claude.target)
        precondition(!settings.enabled(.claude))
        for provider in [AIProvider.claude, .grok, .gemini] {
            settings.setEnabled(false, for: provider)
            let controller = ProviderStatusController(provider: provider, settings: settings)
            let settingsRow = controller.testHookMenu.items.first { $0.title == "설정" }
            precondition(settingsRow != nil && settingsRow?.image == nil)
            precondition(settingsRow?.keyEquivalent == ",")
            let previousView = controller.testHookMenu.items[0].view
            controller.menuWillOpen(controller.testHookMenu)
            controller.testHookPresentation(quota: nil, fetching: true, checking: false, offline: false)
            precondition(controller.testHookMenu.items[0].view === previousView,
                         "Tracking must keep the provider menu view stable")
            controller.menuDidClose(controller.testHookMenu)
            precondition((controller.testHookMenu.items[0].view as? QuotaMenuView)?.intro == true)
            let quota = Quota(primary: QuotaWindow(usedPercent: 45, windowDurationMins: 300, resetsAt: nil), secondary: nil)
            controller.testHookPresentation(quota: quota, fetching: false, checking: false, offline: false)
            let height = controller.testHookMenu.size.height
            for (offline, checking) in [(false, true), (true, true), (true, false), (false, false)] {
                controller.testHookPresentation(quota: quota, fetching: false, checking: checking, offline: offline)
                precondition(abs(controller.testHookMenu.size.height - height) < 1)
                precondition(controller.testHookMenu.items.filter { !$0.isHidden }.count == ((offline || checking) ? 1 : 4))
                let view = controller.testHookMenu.items[0].view!
                precondition(view.subviews.contains { $0 is QuotaLoadingView } == (offline || checking))
            }
            controller.presentation(offline: false, checking: true)
            controller.menuWillOpen(controller.testHookMenu)
            precondition((controller.testHookMenu.items[0].view as? QuotaMenuView)?.checkingForUpdates == true)
            controller.presentation(offline: false, checking: false)
            let activeDashboard = controller.testHookMenu.items[0].view as? QuotaMenuView
            precondition(activeDashboard?.checkingForUpdates == false,
                         "An open provider menu must leave the update-checking overlay as soon as checking finishes")
            let updatedQuota = Quota(primary: QuotaWindow(usedPercent: 20, windowDurationMins: 300, resetsAt: nil), secondary: nil)
            controller.testHookPresentation(quota: updatedQuota, fetching: false, checking: false, offline: false)
            let task = ThreadActivity(id: "gemini-task", title: "Test Gemini Task", runtime: "active",
                                      unread: false, updatedAt: 100, stateConfirmed: true, provider: .gemini)
            controller.testHookSetActivities([task], connected: true)
            precondition(!controller.testHookActivityItem.isHidden, "Activity item must be visible when tasks exist")
            precondition(controller.testHookMenu.items.filter { !$0.isHidden }.count == 5)
            controller.menuDidClose(controller.testHookMenu)
        }
        print("PASS: login, native switches, notification hit targets, Discord footer, Claude/Grok loading, stable overlays and task row")
    }

    private static func passivePermissions(_ defaults: UserDefaults) -> PermissionOnboarding {
        PermissionOnboarding(defaults: defaults, notificationsNeeded: { false },
            readAuthorization: { $0(.authorized, .banner) },
            requestAuthorization: { _ in preconditionFailure("Unexpected notification consent") },
            openSystemSettings: { _ in preconditionFailure("Unexpected System Settings") })
    }

    private static func verifyCodexAPIKeyMode() {
        let suite = "PlusCodex.CodexAPIKeyMode.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ProviderSettings(defaults: defaults)
        settings.setEnabled(true, for: .claude)
        precondition(settings.setMenuBarFormat("{5h}% | {5h_time}", for: .codex))
        let notifications = NotificationSettings(defaults: defaults)
        notifications.setEnabled(false, for: .reset)
        let wake = CodexWakeSettings(defaults: defaults)
        wake.setEnabled(true)
        wake.setMessage("Saved message")
        wake.selectAccount("first")
        wake.lastFailure = "Previous wake failure"
        let modelRequested = DispatchSemaphore(value: 0)
        var claude = ClaudeAvailability.State.availableOrUnknown
        let controller = AISettingsWindow(settings: settings, notificationSettings: notifications,
            permissionOnboarding: passivePermissions(defaults), wakeSettings: wake,
            loadWakeModels: {
                modelRequested.signal()
                return [CodexWakeModel(id: "gpt-6-luna", model: nil, displayName: "Stale model",
                    defaultReasoningEffort: nil, supportedReasoningEfforts: [.init(reasoningEffort: "low")], hidden: false)]
            },
            login: LoginLaunchController(defaults: defaults, readStatus: { .notRegistered }),
            language: LanguageSettings(defaults: defaults), claudeAvailability: { claude },
            grokAvailability: { .readyToCheck }, geminiAvailability: { .readyToCheck },
            geminiAccessibilityGranted: { false })
        controller.onWakeSettingsChanged = { preconditionFailure("A mode change cannot reschedule wake-up") }
        let window = controller.window!
        let root = window.contentView!
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap(descendants)
        }
        let views = descendants(root)
        func view(_ id: String) -> NSView { views.first { $0.identifier?.rawValue == id }! }
        let wakeToggle = view("codexWakeEnabled") as! NSSwitch
        let model = view("codexWakeModel") as! NSButton
        let message = view("codexWakeMessage") as! NSTextField
        let format = view("menuBarFormat-codex") as! NSTextField
        let help = view("menuBarFormat-help-codex") as! NSButton
        let claudeFormat = view("menuBarFormat-claude") as! NSTextField
        let wakeDescription = views.compactMap { $0 as? NSTextField }.first { $0.accessibilityHelp() == wake.lastFailure }!
        let formats = views.compactMap { $0 as? MenuBarFormatSettingsView }.first!
        let search = views.compactMap { $0 as? NSTextField }.first { $0.placeholderString == L10n.text("설정 검색") }!
        func searchFor(_ key: String) -> NSButton {
            search.stringValue = L10n.text(key)
            controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
            return root.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == search.stringValue }!
        }
        func send(_ control: NSControl) {
            precondition(NSApp.sendAction(control.action!, to: control.target, from: control))
        }
        let saved = NSDictionary(dictionary: defaults.persistentDomain(forName: suite)!)
        let quotaKinds: Set<NotificationKind> = [.quota, .reset, .resetCreditExpiry]
        let wakeResult = searchFor("깨우기 모델")
        precondition(!wakeResult.isHidden && wakeToggle.state == .on)
        let quota = Quota(primary: QuotaWindow(usedPercent: 45, windowDurationMins: 300, resetsAt: nil), secondary: nil)
        controller.updateMenuBarQuota(.codex, quota: quota)
        precondition(help.accessibilityHelp()?.contains("{5h}") == true)
        controller.update(.codex, status: "fixture@example.invalid")
        let status = views.compactMap { $0 as? NSTextField }.first { $0.stringValue == "fixture@example.invalid" }!
        // Keep the main queue busy until the old model request has started, then switch before it can apply.
        send(model)
        precondition(modelRequested.wait(timeout: .now() + 3) == .success)
        let panel = window.childWindows!.first!
        controller.setCodexAPIKeyMode(true)
        controller.update(.codex, status: L10n.text("API 키"))
        controller.updateMenuBarQuota(.codex, quota: quota)
        controller.setCodexAPIKeyMode(true)
        precondition(panel.parent == nil && !panel.isVisible && wakeResult.isHidden)
        precondition(!wakeToggle.isEnabled && wakeToggle.state == .off && !model.isEnabled)
        precondition(!message.isEnabled && message.stringValue.isEmpty)
        precondition((view("codex") as! NSSwitch).state == .on)
        precondition(format.superview!.isHidden && !claudeFormat.superview!.isHidden && formats.frame.height == 144)
        send(wakeToggle)
        send(model)
        precondition(window.childWindows?.isEmpty != false)
        message.stringValue = "Late edit"
        controller.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: message))
        format.stringValue = "{1w}%"
        formats.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: format))
        send(view("menuBarFormat-reset-codex") as! NSButton)
        for kind in NotificationKind.allCases {
            let toggle = view("notification-\(kind.rawValue)") as! NSSwitch
            let blocked = quotaKinds.contains(kind)
            precondition(toggle.isEnabled == !blocked && toggle.state == (blocked ? .off : .on))
            precondition(searchFor(kind.titleKey).isHidden == blocked)
            if blocked {
                toggle.state = notifications.isEnabled(kind) ? .off : .on
                send(toggle)
                precondition(toggle.state == .off)
            }
        }
        let formatResult = searchFor("메뉴바 표시 형식")
        precondition(!formatResult.isHidden)
        claude = .notInstalled
        controller.synchronize()
        precondition(formats.isHidden && formatResult.isHidden)
        claude = .availableOrUnknown
        controller.synchronize()
        precondition(!formats.isHidden && !formatResult.isHidden)

        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        for language in AppLanguage.allCases {
            var localized = arguments
            localized["appLanguage"] = language.rawValue
            UserDefaults.standard.setVolatileDomain(localized, forName: UserDefaults.argumentDomain)
            controller.reloadLocalization()
            precondition(status.stringValue == L10n.text("API 키") && !message.isEnabled && !model.isEnabled)
            precondition(wakeDescription.stringValue == L10n.text("API 키 모드에서는 사용할 수 없습니다."))
            precondition(searchFor("깨우기 모델").isHidden && searchFor("사용량 부족").isHidden)
            precondition(!searchFor("작업 알림").isHidden && !searchFor("승인 요청").isHidden)
        }
        let resetResult = searchFor("사용량 초기화")
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        controller.setCodexAPIKeyMode(false)
        controller.update(.codex, status: "fixture@example.invalid")
        precondition(status.stringValue == "fixture@example.invalid" && !resetResult.isHidden)
        precondition(wakeToggle.isEnabled && wakeToggle.state == .on && model.isEnabled)
        precondition(wakeDescription.accessibilityHelp() == "Previous wake failure")
        precondition(help.accessibilityHelp()?.contains("{5h}") == false)
        precondition(message.isEnabled && message.stringValue == "Saved message")
        precondition(!format.superview!.isHidden && format.stringValue == "{5h}% | {5h_time}")
        precondition(formats.frame.height == 252 && !claudeFormat.superview!.isHidden)
        for kind in quotaKinds {
            let toggle = view("notification-\(kind.rawValue)") as! NSSwitch
            precondition(toggle.isEnabled && toggle.state == (kind == .reset ? .off : .on))
        }
        precondition(saved.isEqual(to: defaults.persistentDomain(forName: suite)!),
                     "Mode transitions and late events must leave persisted preferences untouched")
        message.stringValue = "Unsaved edit"
        wake.selectAccount("second", windowAvailable: false)
        controller.synchronizeCodexControls()
        precondition(wakeDescription.stringValue == L10n.text("사용량이 초기화될 때마다 Codex를 자동으로 깨웁니다.")
                     && wakeDescription.accessibilityHelp() != "Previous wake failure")
        wake.selectAccount("first")
        controller.synchronizeCodexControls()
        precondition(wakeDescription.accessibilityHelp() == "Previous wake failure"
                     && message.stringValue == "Unsaved edit" && wake.message == "Saved message")
    }

    private static func verifyNotificationPermissionActivation() {
        let suite = "PlusCodex.NotificationPermission.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = NotificationSettings(defaults: defaults)
        for kind in NotificationKind.allCases { settings.setEnabled(false, for: kind) }
        var status = UNAuthorizationStatus.notDetermined
        var requests: [() -> Void] = []
        var opened: [URL] = []
        let onboarding = PermissionOnboarding(defaults: defaults, notificationsNeeded: { settings.anyEnabled },
            readAuthorization: { $0(status, .banner) },
            requestAuthorization: { requests.append($0) },
            openSystemSettings: { opened.append($0); return true })
        let controller = AISettingsWindow(settings: ProviderSettings(defaults: defaults),
            notificationSettings: settings, permissionOnboarding: onboarding,
            login: LoginLaunchController(defaults: defaults, readStatus: { .notRegistered }),
            claudeAvailability: { .availableOrUnknown }, grokAvailability: { .readyToCheck },
            geminiAvailability: { .readyToCheck }, geminiAccessibilityGranted: { false })
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap(descendants)
        }
        let switches = descendants(controller.window!.contentView!).compactMap { $0 as? NSSwitch }
        let permission = switches.first { $0.identifier?.rawValue == "notification-permission" }!
        let quota = switches.first { $0.identifier?.rawValue == "notification-quota" }!
        func toggle(_ control: NSSwitch, _ state: NSControl.StateValue) {
            control.state = state
            precondition(control.sendAction(control.action, to: control.target))
        }
        func drain() {
            // The native request completion schedules a second read on the main queue.
            var done = false
            DispatchQueue.main.async { DispatchQueue.main.async { done = true } }
            let deadline = Date().addingTimeInterval(3)
            while !done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(done)
        }

        onboarding.checkIfNeeded()
        toggle(permission, .on)
        drain()
        precondition(!settings.anyEnabled && requests.count == 1 && opened.isEmpty,
                     "Request consent directly even when no notification kinds are enabled")
        toggle(quota, .on)
        onboarding.checkIfNeeded()
        drain()
        precondition(settings.isEnabled(.quota) && requests.count == 1 && opened.isEmpty)
        status = .authorized
        requests.removeFirst()()
        drain()
        precondition(permission.state == .on && opened.isEmpty)

        toggle(permission, .off)
        drain()
        precondition(opened.count == 1 && permission.state == .on && settings.isEnabled(.quota),
                     "Only macOS can revoke access")
        status = .denied
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        drain()
        precondition(permission.state == .off && opened.count == 1)
        toggle(permission, .on)
        drain()
        precondition(permission.state == .off && opened.count == 2 && requests.isEmpty)
        toggle(quota, .off)
        drain()
        precondition(!settings.isEnabled(.quota) && opened.count == 2 && requests.isEmpty)
        toggle(quota, .on)
        drain()
        precondition(opened.count == 3 && requests.isEmpty, "Denied kinds reopen Settings on explicit enable")
        status = .provisional
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: controller.window))
        drain()
        precondition(permission.state == .on && opened.count == 3)
        toggle(permission, .off)
        drain()
        precondition(permission.state == .on && opened.count == 4)

        status = .notDetermined
        toggle(quota, .off)
        toggle(quota, .on)
        toggle(quota, .off)
        drain()
        precondition(requests.isEmpty && opened.count == 4, "An immediately disabled kind must not prompt")
        toggle(quota, .on)
        drain()
        precondition(requests.count == 1 && opened.count == 4 && permission.state == .off)
        status = .denied
        requests.removeFirst()()
        drain()
        precondition(opened.count == 4 && permission.state == .off, "Respect the native refusal")
        toggle(permission, .on)
        drain()
        precondition(opened.count == 5 && permission.state == .off && settings.isEnabled(.quota))
        precondition(opened.allSatisfy { $0 == PermissionOnboarding.notificationSettingsURL() })
        print("PASS: native permission and kind switches, shared startup consent, refusal, revoke and return refresh")
    }

    private static func verifyGeminiPermissionActivation() {
        let suite = "PlusCodex.GeminiPermission.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ProviderSettings(defaults: defaults)
        var granted = false
        var availability = GeminiAvailability.State.readyToCheck
        var opens = 0
        var canOpen = true
        let controller = AISettingsWindow(settings: settings,
            permissionOnboarding: passivePermissions(defaults),
            login: LoginLaunchController(defaults: defaults, readStatus: { .notRegistered }),
            claudeAvailability: { .availableOrUnknown }, grokAvailability: { .readyToCheck },
            geminiAvailability: { availability }, openGeminiURL: { _ in },
            geminiAccessibilityGranted: { granted },
            openGeminiAccessibility: { opens += 1; return canOpen })
        settings.onChange = { [weak controller] in controller?.synchronize() }
        precondition(L10n.translation("손쉬운 사용 권한이 필요합니다", language: .english)
            == "Accessibility permission is required")
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap(descendants)
        }
        let controls = descendants(controller.window!.contentView!)
        let toggle = controls.compactMap { $0 as? NSSwitch }
            .first { $0.identifier?.rawValue == "gemini" }!
        func enable() {
            toggle.state = .on
            precondition(toggle.sendAction(toggle.action, to: toggle.target))
        }
        func wait(_ seconds: TimeInterval) {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }
        func warning(_ key: String) -> NSTextField? {
            controls.compactMap { $0 as? NSTextField }.first { $0.stringValue == L10n.text(key) }
        }

        enable()
        precondition(toggle.state == .off && !settings.enabled(.gemini) && opens == 0)
        let message = warning("손쉬운 사용 권한이 필요합니다")!
        precondition(message.textColor == .systemRed && message.alphaValue == 1,
                     "Show the permission requirement in red before requesting native consent")
        controller.update(.gemini, status: "Background update")
        precondition(message.stringValue == L10n.text("손쉬운 사용 권한이 필요합니다"),
                     "Background status must not erase the activation warning")
        enable()
        wait(0.85)
        precondition(opens == 1 && !settings.enabled(.gemini) && toggle.state == .off,
                     "Repeated clicks must dispatch one consent request and never enable without consent")
        enable()
        enable()
        precondition(opens == 1 && toggle.state == .off,
                     "A retry still waits for the warning display delay and coalesces rapid clicks")
        wait(0.85)
        precondition(opens == 2 && !settings.enabled(.gemini) && toggle.state == .off,
                     "Clicking again while the red warning remains must dispatch a fresh consent request")
        granted = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        precondition(settings.enabled(.gemini) && toggle.state == .on)
        precondition(message.textColor == .secondaryLabelColor && message.alphaValue == 1)
        precondition(ProviderSettings(defaults: defaults).enabled(.gemini), "Persist ON only after consent")
        wait(0.8)
        precondition(opens == 2, "Granted permission must stop further requests")
        toggle.state = .off
        _ = toggle.sendAction(toggle.action, to: toggle.target)
        enable()
        precondition(settings.enabled(.gemini) && toggle.state == .on && opens == 2,
                     "Already-granted permission enables immediately")

        granted = false
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        precondition(!settings.enabled(.gemini) && toggle.state == .off,
                     "Revoked permission must not leave a saved ON value")
        enable()
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: controller.window))
        granted = true
        wait(0.85)
        controller.synchronize()
        precondition(!settings.enabled(.gemini) && opens == 2,
                     "Closing settings cancels both delayed redirect and automatic activation")

        granted = false
        enable()
        availability = .notAuthenticated
        granted = true
        controller.synchronize()
        precondition(!settings.enabled(.gemini) && toggle.state == .off,
                     "Permission alone must not bypass a changed login state")
        availability = .readyToCheck
        granted = false
        enable()
        wait(0.8)
        granted = true
        wait(0.65)
        precondition(settings.enabled(.gemini) && toggle.state == .on && opens == 3,
                     "Polling completes activation even without an app-activation notification")

        granted = false
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        canOpen = false
        enable()
        wait(0.85)
        precondition(!settings.enabled(.gemini) && opens == 4)
        precondition(warning("손쉬운 사용 설정을 열지 못했습니다. 시스템 설정에서 PlusCodex 권한을 확인해 주세요.")?.textColor == .systemRed)
        enable()
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: controller.window))

        settings.setEnabled(true, for: .gemini)
        var fetches = 0
        let status = ProviderStatusController(provider: .gemini, settings: settings,
            geminiAvailability: { .readyToCheck }, geminiAccessibilityGranted: { false },
            fetchUsage: { _ in fetches += 1; throw QuotaError.missingExecutable })
        status.synchronize()
        precondition(!settings.enabled(.gemini) && !status.testHookHasStatusItem && fetches == 0,
                     "A saved setting cannot start Gemini without OS permission")
        print("PASS: Gemini red warning retry, rapid-click coalescing, delayed native consent, consent-only persistence, grant polling and close/login guards")
    }

    private static func verifyDiscordLocalization(in controller: AISettingsWindow, button: NSButton,
                                                 settings: ProviderSettings) throws {
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let appearance = NSApp.appearance
        let providers = [AIProvider.claude, .grok, .gemini].map {
            ProviderStatusController(provider: $0, settings: settings,
                                     claudeAvailability: { .availableOrUnknown },
                                     grokAvailability: { .readyToCheck },
                                     geminiAvailability: { .readyToCheck })
        }
        defer {
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            NSApp.appearance = appearance
            controller.window?.appearance = nil
            controller.reloadLocalization()
        }
        for language in AppLanguage.allCases {
            var localizedArguments = arguments
            localizedArguments["appLanguage"] = language.rawValue
            defaults.setVolatileDomain(localizedArguments, forName: UserDefaults.argumentDomain)
            controller.reloadLocalization()
            let title = L10n.translation("디스코드 커뮤니티", language: language)
            precondition(title == (language == .korean ? "디스코드 커뮤니티" : "Discord community"))
            precondition(button.title == title && button.accessibilityLabel() == title)
            precondition(button.toolTip == nil && button.image?.size == NSSize(width: 12, height: 12))
            let titleWidth = (title as NSString).size(withAttributes: [.font: button.font!]).width
            precondition(titleWidth + 12 < button.frame.width && button.frame.width <= 186,
                         "The localized community label and icon must fit inside the sidebar")
            precondition(button.frame.midX == 105 && button.frame.height == 24)
            for provider in providers {
                provider.reloadLocalization()
                let rows = provider.testHookMenu.items.filter { $0.action != nil }
                precondition(rows.map(\.title) == [L10n.text("설정"), L10n.text("PlusCodex 종료")],
                             "Provider menus must not restore Discord after a language change")
                precondition(rows.map(\.keyEquivalent) == [",", "q"])
            }
            if CommandLine.arguments.contains("--render-discord-footer") {
                for theme in [NSAppearance.Name.aqua, .darkAqua] {
                    NSApp.appearance = NSAppearance(named: theme)
                    try snapshot(controller.window!.contentView!, appearance: theme,
                                 path: "build/settings-discord-\(language.rawValue)-\(theme.rawValue).png")
                }
            }
        }
    }

    private static func snapshot(_ view: NSView, appearance: NSAppearance.Name, path: String) throws {
        view.window?.appearance = NSAppearance(named: appearance)
        view.layoutSubtreeIfNeeded()
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = NSImage(size: view.bounds.size)
        image.lockFocus()
        NSColor(calibratedWhite: appearance == .aqua ? 0.96 : 0.15, alpha: 1).setFill()
        view.bounds.fill()
        let content = NSImage(size: view.bounds.size)
        content.addRepresentation(bitmap)
        content.draw(in: view.bounds)
        image.unlockFocus()
        let opaque = NSBitmapImageRep(data: image.tiffRepresentation!)!
        try opaque.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }
}
