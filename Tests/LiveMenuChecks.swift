import AppKit

@main struct LiveMenuChecks {
    static func main() {
        _ = NSApplication.shared
        checkMenuReadCoalescing()
        checkDisplaySuspension()
        checkProviderPanelReuse()
        checkAPIKeyLogin()
        func quota(_ used: Double) -> Quota {
            Quota(primary: QuotaWindow(usedPercent: used, windowDurationMins: 300, resetsAt: nil), secondary: nil)
        }
        let delegate = AppDelegate()
        delegate.testHookSetActivities([], connected: true)
        delegate.testHookSetQuota(quota(10))
        delegate.testHookRenderForMenu()
        precondition(!delegate.testHookSettingsLoaded, "A background menu refresh must not build the settings window")
        let menu = delegate.testHookMenu!
        let panel = delegate.testHookDashboardView as! QuotaMenuView
        let list = menu.items.compactMap { $0.view as? ThreadActivityView }.first!
        precondition(panel.frame.width == 280 && list.frame.width == panel.frame.width,
                     "Usage and task panels must share the compact menu width")
        let actionRows = menu.items.filter { $0.action != nil }
        precondition(actionRows.map(\.title) == ["설정", "PlusCodex 종료"] && menu.items.count == 5,
                     "Only Settings and Quit must remain after removing Discord: \(actionRows.map(\.title))")
        precondition(actionRows.map(\.keyEquivalent) == [",", "q"],
                     "Removing Discord must retain Settings and Quit shortcuts")
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        func assertNoTooltips() {
            precondition(menu.items.allSatisfy { $0.toolTip == nil })
            precondition(menu.items.compactMap(\.view).flatMap(descendants).allSatisfy { $0.toolTip == nil },
                         "Menu content and controls must not show hover tooltips")
        }
        assertNoTooltips()
        let height = list.frame.height
        precondition(height == 0, "No task must reserve no visible area")
        let emptyMenuHeight = menu.size.height
        delegate.testHookSetActivities([], connected: false)
        precondition(list.frame.height == 0 && menu.size.height == emptyMenuHeight,
                     "An empty recovering connection must not add a banner or menu space")
        delegate.testHookSetActivities([], connected: true)
        delegate.testHookSetMenuTracking(true)
        delegate.testHookSetQuota(quota(40))
        delegate.testHookRenderForMenu()
        precondition(delegate.testHookDashboardView === panel)
        precondition(panel.accessibilityLabel()!.contains("60%"))
        let weekly = QuotaWindow(usedPercent: 20, windowDurationMins: 10080, resetsAt: nil)
        let plus = Quota(primary: quota(40).primary, secondary: weekly, planType: "plus")
        var pro = plus
        pro.planType = "pro_20x"
        delegate.testHookSetQuota(plus)
        delegate.testHookRenderForMenu()
        let expanded = menu.size.height
        precondition(panel.bounds.height == 242)
        delegate.testHookSetQuota(pro)
        delegate.testHookRenderForMenu()
        precondition(delegate.testHookDashboardView === panel && delegate.testHookMenu === menu)
        precondition(panel.bounds.height == 150 && menu.size.height == expanded - 92,
                     "An open menu must shrink when the five-hour limit disappears")
        precondition(!panel.accessibilityLabel()!.contains("5시간") && panel.accessibilityLabel()!.contains("주간"))
        precondition(panel.testHookDisplayedPercents == [80], "Do not animate a removed five-hour bar into the weekly bar")
        delegate.testHookSetQuota(plus)
        delegate.testHookRenderForMenu()
        precondition(menu.size.height == expanded && panel.accessibilityLabel()!.contains("5시간"))
        delegate.testHookSetQuota(quota(40))
        delegate.testHookRenderForMenu()
        var task = ThreadActivity(id: UUID().uuidString, title: "실시간 작업", runtime: "active", unread: false, updatedAt: 1)
        delegate.testHookSetActivities([task])
        assertNoTooltips()
        precondition(list.frame.height == 42 && menu.size.height > emptyMenuHeight,
                     "A new task must expand the existing menu content")
        let scroll = list.subviews.first as! NSScrollView
        let row = scroll.documentView!.subviews.first!
        precondition(row.frame.width == 256 && scroll.frame.maxX <= list.bounds.width,
                     "Task rows must stay inside the narrowed menu")
        task.runtime = "idle"
        task.unread = true
        delegate.testHookSetActivities([task])
        precondition(scroll.documentView!.subviews.first === row)
        task.unread = false
        delegate.testHookSetActivities([task])
        precondition(scroll.documentView!.subviews.isEmpty)
        precondition(list.frame.height == height && delegate.testHookMenu === menu)
        precondition(menu.size.height == emptyMenuHeight, "Reading the last task must restore the empty menu height")

        task.unread = true
        let otherTask = ThreadActivity(id: UUID().uuidString, title: "남은 작업", runtime: "active",
                                       unread: false, updatedAt: 2)
        delegate.testHookSetMenuTracking(false)
        delegate.testHookSetActivities([task, otherTask])
        delegate.testHookSetMenuTracking(true)
        let twoTaskHeight = menu.size.height
        let retainedRow = scroll.documentView!.subviews.compactMap { $0 as? ThreadActivityButton }
            .first { $0.accessibilityLabel()?.contains("실시간 작업") == true }!
        let bell = retainedRow.subviews.compactMap { $0 as? NSButton }.first!
        let bellImage = bell.image
        task.updatedAt = 3
        delegate.testHookSetActivities([task, otherTask])
        precondition(retainedRow.superview === scroll.documentView && bell.image === bellImage,
                     "Timestamp-only refresh must retain the row and bell image")
        precondition(menu.size.height == twoTaskHeight)
        task.unread = false
        delegate.testHookSetActivities([task, otherTask])
        precondition(list.frame.height == 42 && menu.size.height == twoTaskHeight - 34,
                     "Reading one of two tasks must shrink the open menu by one row")
        delegate.testHookSetActivities([])
        precondition(menu.size.height == emptyMenuHeight)
        var recovering = otherTask
        recovering.stateConfirmed = false
        delegate.testHookSetActivities([recovering], connected: true)
        assertNoTooltips()
        precondition(list.frame.height == 64, "A recovering row must retain its status banner")
        delegate.testHookSetActivities([], connected: false)
        assertNoTooltips()
        precondition(list.frame.height == 0 && menu.size.height == emptyMenuHeight,
                     "Removing the last recovering row must shrink the open menu immediately")
        delegate.testHookSetActivities([], connected: true)

        let window = NSWindow(contentRect: panel.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = panel
        panel.update(quota: quota(70), account: nil, updatedAt: Date(), failure: nil)
        let deadline = Date().addingTimeInterval(0.4)
        while Date() < deadline {
            _ = RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(0.02))
        }
        precondition(panel.testHookDisplayedPercents == [30], "Animation must finish in menu tracking mode")
        panel.update(quota: quota(80), account: nil, updatedAt: Date(), failure: nil)
        panel.update(quota: quota(5), account: CodexAccount(email: "new@example.invalid", planType: "plus"),
                     updatedAt: Date(), failure: nil)
        precondition(panel.testHookDisplayedPercents == [95], "Account switch must cancel old-account animation")

        // The signed test app owns its own defaults domain; preserve it while
        // exercising the same shared preferences used by production menu rows.
        let defaults = UserDefaults.standard
        let preferenceKeys = ["notifications.completion.enabled", "mutedTurnNotifications.v1", "turnNotificationOverrides.v2"]
        let saved = Dictionary(uniqueKeysWithValues: preferenceKeys.compactMap { key in
            defaults.object(forKey: key).map { (key, $0) }
        })
        defer {
            for key in preferenceKeys {
                if let value = saved[key] { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        let settings = NotificationSettings(defaults: defaults)
        settings.setEnabled(true, for: .completion)
        func scopedTask(_ title: String) -> ThreadActivity {
            let turn = UUID().uuidString
            return ThreadActivity(id: UUID().uuidString, title: title, runtime: "active",
                latestTurn: ThreadTurnState(key: turn, value: ["turnId": turn, "status": "inProgress"]),
                unread: false, updatedAt: 1)
        }
        let explicitOn = scopedTask("직접 켠 작업")
        let inherited = scopedTask("기본값 작업")
        ThreadNotificationPreferences.shared.setEnabled(true, for: explicitOn)
        let taskView = ThreadActivityView(activities: [explicitOn, inherited])
        let taskScroll = taskView.subviews.first as! NSScrollView
        let taskRows = taskScroll.documentView!.subviews.compactMap { $0 as? ThreadActivityButton }
        let explicitRow = taskRows.first { $0.accessibilityLabel()?.contains(explicitOn.title) == true }!
        let inheritedRow = taskRows.first { $0.accessibilityLabel()?.contains(inherited.title) == true }!
        let explicitBell = explicitRow.subviews.compactMap { $0 as? NSButton }.first!
        let inheritedBell = inheritedRow.subviews.compactMap { $0 as? NSButton }.first!
        let explicitIcon = explicitBell.image
        let preferenceObserver = NotificationCenter.default.addObserver(forName: .threadNotificationPreferenceChanged,
                                                                          object: nil, queue: nil) { _ in
            taskView.update(activities: [explicitOn, inherited], preserveHeight: true)
        }
        defer { NotificationCenter.default.removeObserver(preferenceObserver) }
        settings.setEnabled(false, for: .completion)
        precondition(inheritedBell.state == .off && explicitBell.state == .on,
                     "Changing the default must immediately mute only unselected menu rows")
        precondition(taskScroll.documentView!.subviews.contains { $0 === inheritedRow }
            && explicitBell.image === explicitIcon, "Default changes must update existing rows without rebuilding them")
        inheritedBell.performClick(nil)
        precondition(inheritedBell.state == .on && ThreadNotificationPreferences.shared.enabled(inherited),
                     "The actual menu bell must enable a task despite the disabled default")
        precondition(inheritedBell.toolTip == nil && inheritedBell.accessibilityHelp()?.contains("클릭하여 끄기") == true,
                     "Bell state help must remain accessible without a hover popup")
        explicitBell.performClick(nil)
        precondition(explicitBell.toolTip == nil && explicitBell.accessibilityHelp()?.contains("클릭하여 켜기") == true)
        settings.setEnabled(true, for: .completion)
        precondition(explicitBell.state == .off && inheritedBell.state == .on,
                     "Explicit OFF and ON must survive changing the default")
        settings.setEnabled(false, for: .completion)
        var nextTurn = inherited
        nextTurn.latestTurn = ThreadTurnState(key: "next", value: ["turnId": UUID().uuidString, "status": "inProgress"])
        taskView.update(activities: [explicitOn, nextTurn], preserveHeight: true)
        precondition(inheritedBell.state == .off && inheritedRow.superview === taskScroll.documentView,
                     "A new turn must inherit OFF while retaining the same menu row")
        let running = ThreadActivity(id: UUID().uuidString, title: "진행", runtime: "active", unread: false, updatedAt: 1)
        var unconfirmed = running
        unconfirmed.stateConfirmed = false
        let finished = ThreadActivity(id: UUID().uuidString, title: "완료", runtime: "idle", unread: true, updatedAt: 1)
        func spins(_ rows: [ThreadActivity], connected: Bool = true, wake: String? = nil,
                   unavailable: Bool = false, reduceMotion: Bool = false) -> Bool {
            AppDelegate.shouldSpinStatusIcon(activities: rows, connected: connected, wakeThreadID: wake,
                                             unavailable: unavailable, reduceMotion: reduceMotion)
        }
        precondition(spins([finished, running]), "An in-progress task must spin the menu bar icon")
        precondition(!spins([finished]) && !spins([]), "Only in-progress tasks spin the icon")
        precondition(!spins([unconfirmed]) && !spins([running], connected: false),
                     "Unconfirmed or disconnected task state must not spin the icon")
        precondition(!spins([running], wake: running.id), "Automatic wake runs must not spin the icon")
        precondition(!spins([running], unavailable: true) && !spins([running], reduceMotion: true),
                     "Offline icons and Reduce Motion must keep the icon still")
        let still = CodexStatusIcon.image(size: 18, offline: false)
        precondition(CodexStatusIcon.spinningImage(size: 18, frame: 0) === still
            && CodexStatusIcon.spinningImage(size: 18, frame: CodexStatusIcon.spinFrameCount) === still,
                     "A full turn must return to the regular icon")
        let rotated = CodexStatusIcon.spinningImage(size: 18, frame: 6)
        precondition(rotated != nil && rotated !== still && rotated?.isTemplate == true
            && rotated?.size == NSSize(width: 18, height: 18),
                     "Rotated frames must keep the template menu bar icon size")
        print("PASS: open-menu identity, live quota, task status, animation, task defaults and manual bell overrides, status icon spinner")
    }
}

private func checkAPIKeyLogin() {
    let delegate = AppDelegate()
    let previous = Quota(primary: QuotaWindow(usedPercent: 25, windowDurationMins: 300, resetsAt: nil),
                         secondary: nil)
    delegate.testHookSetQuota(previous)
    delegate.testHookRenderForMenu()
    let menu = delegate.testHookMenu!
    let list = menu.items.compactMap { $0.view as? ThreadActivityView }.first!
    let task = ThreadActivity(id: UUID().uuidString, title: "작업", runtime: "active", unread: false, updatedAt: 1)
    delegate.testHookSetActivities([task])
    delegate.testHookSetMenuTracking(true)
    // Even an inconsistent snapshot must never show a ChatGPT limit on the API surface.
    let key = QuotaSnapshot(quota: previous, account: .init(email: nil, planType: nil, type: "apiKey"))
    delegate.testHookApplySnapshot(key)
    let api = delegate.testHookDashboardView as! CodexAPIKeyMenuView
    precondition(delegate.testHookMenuBarText == "API" && list.frame.height == 0)
    precondition(api.accessibilityLabel()?.contains("작업 확인 중") == true)
    precondition(menu.items.filter { $0.action != nil && !$0.isHidden }.map(\.keyEquivalent) == [",", "q"])
    delegate.testHookSetActivities([])
    precondition(api.accessibilityLabel()?.contains("작업 대기 중") == true)
    let idleHeight = menu.size.height
    delegate.testHookSetActivities([task])
    delegate.testHookApplySnapshot(key)
    precondition(delegate.testHookDashboardView === api && list.frame.height == 42)
    precondition(api.accessibilityLabel()?.contains("작업 1개 진행 중") == true)
    precondition(menu.size.height > idleHeight + list.frame.height)
    delegate.testHookSetActivities([task], connected: false)
    precondition(api.accessibilityLabel()?.contains("작업 확인 중") == true)
    delegate.testHookApplyFailure(.timedOut(.account))
    precondition(delegate.testHookDashboardView === api && menu.size.height == idleHeight)
    precondition(delegate.testHookMenuBarText == "API" && list.frame.height == 0)
    delegate.testHookApplySnapshot(key)
    delegate.testHookSetActivities([task])
    delegate.testHookSetMenuTracking(false)
    delegate.testHookSetPresentation(offline: false, checking: true)
    precondition((delegate.testHookDashboardView as? QuotaMenuView)?.checkingForUpdates == true)
    delegate.testHookSetPresentation(offline: false, checking: false)
    precondition(delegate.testHookDashboardView is CodexAPIKeyMenuView && list.frame.height == 42)
    delegate.testHookSetPresentation(offline: true, checking: false)
    precondition((delegate.testHookDashboardView as? QuotaMenuView)?.offline == true)
    delegate.testHookSetPresentation(offline: false, checking: false)
    precondition(delegate.testHookDashboardView is CodexAPIKeyMenuView && list.frame.height == 42)
    delegate.testHookSetMenuTracking(true)
    delegate.testHookApplySnapshot(QuotaSnapshot(quota: previous, account: nil))
    precondition(delegate.testHookMenu === menu && list.frame.height == 0)
    precondition(delegate.testHookMenuBarText != "API")
    precondition((delegate.testHookDashboardView as? QuotaMenuView)?.testHookDisplayedPercents == [75])
    precondition(menu.items.filter { $0.action != nil && !$0.isHidden }.count == 2)
    delegate.testHookApplySnapshot(key)
    delegate.testHookSetActivities([task])
    delegate.testHookApplySnapshot(key, signedOut: true)
    precondition((delegate.testHookDashboardView as? QuotaMenuView)?.showsFailureScreen == true)
    precondition(delegate.testHookMenuBarText != "API" && list.frame.height == 0)
    print("PASS: API key menu, task counts, repeated refresh, unknown identity and sign-out")
}

private func checkDisplaySuspension() {
    let delegate = AppDelegate()
    delegate.testHookRenderForMenu()
    delegate.testHookSetActivities([ThreadActivity(id: "running", title: "Test", runtime: "active",
                                                   unread: false, updatedAt: 1)])
    let menu = delegate.testHookMenu!
    let view = menu.items.compactMap { $0.view as? ThreadActivityView }.first!
    let before = view.frame
    func apply(_ name: Notification.Name, suspended: Bool) {
        delegate.statusDisplayChanged(Notification(name: name))
        precondition(delegate.statusMotionSuspended == suspended)
        precondition(delegate.testHookMenu === menu && view.frame == before && !delegate.testHookSettingsLoaded)
    }
    apply(NSWorkspace.screensDidSleepNotification, suspended: true)
    apply(NSWorkspace.sessionDidResignActiveNotification, suspended: true)
    apply(NSWorkspace.screensDidWakeNotification, suspended: true)
    apply(NSWorkspace.sessionDidBecomeActiveNotification, suspended: false)
    apply(NSWorkspace.screensDidSleepNotification, suspended: true)
    apply(NSWorkspace.screensDidWakeNotification, suspended: false)
    print("PASS: screen sleep and session changes only suspend menu motion, including overlapping events")
}

private func checkMenuReadCoalescing() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let stable = CodexAuthRevision(modifiedAt: start, size: 100, fileNumber: 1)
    let unknown = CodexAuthRevision(modifiedAt: nil, size: nil, fileNumber: nil)
    func reuse(_ elapsed: Double, result: Double? = 0.2,
               previous: CodexAuthRevision? = nil, current: CodexAuthRevision? = nil,
               verified: Bool = true, failed: Bool = false) -> Bool {
        AppDelegate.canReuseMenuRead(startedAt: start, updatedAt: result.map { start.addingTimeInterval($0) },
            now: start.addingTimeInterval(elapsed), revision: previous ?? stable, current: current ?? stable,
            verified: verified, failed: failed)
    }
    precondition(reuse(0.3) && !reuse(1) && !reuse(2))
    precondition(!reuse(0.3, result: nil) && !reuse(0.3, result: -1) && !reuse(0.3, result: 1))
    precondition(!reuse(0.3, verified: false) && !reuse(0.3, failed: true))
    precondition(!reuse(0.3, previous: unknown, current: unknown))
    precondition(!reuse(0.3, current: CodexAuthRevision(modifiedAt: start, size: 100, fileNumber: 2)))
    print("PASS: only successful, recent, same-login reads can be shared with a menu")
}

private func checkProviderPanelReuse() {
    let suite = "PlusCodex.panel-reuse.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = ProviderSettings(defaults: defaults)
    let initial = Quota(primary: QuotaWindow(usedPercent: 25, windowDurationMins: 300,
                                            resetsAt: Date().timeIntervalSince1970 + 3600), secondary: nil)
    let changed = Quota(primary: QuotaWindow(usedPercent: 50, windowDurationMins: 300, resetsAt: nil),
                        secondary: QuotaWindow(usedPercent: 20, windowDurationMins: 10080, resetsAt: nil))
    for provider in [AIProvider.claude, .grok, .gemini] {
        let controller = ProviderStatusController(provider: provider, settings: settings, activityDefaults: defaults)
        func render(_ quota: Quota?, loading: Bool = false, checking: Bool = false, offline: Bool = false) {
            controller.testHookPresentation(quota: quota, fetching: loading, checking: checking, offline: offline)
        }
        func panel() -> QuotaMenuView { controller.testHookMenu.items[0].view as! QuotaMenuView }
        render(initial)
        let actions = controller.testHookMenu.items.filter { $0.action != nil }
        precondition(actions.map(\.keyEquivalent) == [",", "q"])
        precondition(actions.allSatisfy { $0.view is StatusMenuActionButton && $0.target === controller })
        var opened = 0
        controller.onSettings = { opened += 1 }
        (actions[0].view as! NSButton).performClick(nil)
        precondition(opened == 1, "The provider's custom button must open settings exactly once")
        let original = panel()
        let started = ProcessInfo.processInfo.systemUptime
        var replacements = 0
        for _ in 0..<500 {
            let previous = panel()
            render(initial)
            if panel() !== previous { replacements += 1 }
        }
        print("PERF: \(provider.rawValue) 500 unchanged renders, panel replacements=\(replacements), elapsed=\(ProcessInfo.processInfo.systemUptime - started)s")
        precondition(replacements == 0, "Unchanged polling must reuse the existing usage panel")
        render(changed)
        precondition(panel() === original && original.testHookDisplayedPercents == [50, 80])
        precondition(original.frame.height > QuotaMenuView.panelHeight(quota: initial, intro: false))
        render(initial)
        precondition(panel() === original && original.testHookDisplayedPercents == [75])
        precondition(original.frame.height == QuotaMenuView.panelHeight(quota: initial, intro: false))
        settings.setShowRemaining(false, for: provider)
        render(initial)
        precondition(panel() !== original && panel().testHookDisplayedPercents == [25])
        settings.setShowRemaining(true, for: provider)
        render(initial, offline: true)
        precondition(panel().offline && actions.allSatisfy { $0.isHidden })
        render(initial)
        precondition(actions.allSatisfy { !$0.isHidden && $0.view is StatusMenuActionButton })
        precondition(!panel().offline && panel().testHookDisplayedPercents == [75])
        render(initial, checking: true)
        precondition(panel().checkingForUpdates)
        render(initial)
        precondition(!panel().checkingForUpdates)
        render(nil, loading: true)
        precondition(panel().intro)
        render(initial)
        precondition(!panel().intro)
        controller.testHookSetFailure("test failure")
        precondition(panel().showsFailureScreen)
        let menu = controller.testHookMenu
        controller.menuWillOpen(menu)
        controller.testHookSetFailure(nil)
        precondition(!panel().showsFailureScreen && panel().testHookDisplayedPercents == [75])
        render(initial, offline: true)
        precondition(panel().offline)
        render(initial)
        precondition(!panel().offline && controller.testHookMenu === menu)
        controller.menuDidClose(menu)
    }
}
