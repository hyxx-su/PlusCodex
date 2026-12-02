import AppKit

@main struct SettingsDockChecks {
    static func main() {
        let app = NSApplication.shared
        let previousPolicy = app.activationPolicy()
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        let settings = delegate.testHookSettingsWindow
        let window = settings.window!
        let applyVisibility = settings.onVisibilityChanged
        var closeTransitions = 0
        settings.onVisibilityChanged = { visible in
            if !visible {
                precondition(!window.isVisible,
                             "Hide settings before withdrawing foreground activation and the Dock entry")
                closeTransitions += 1
            }
            applyVisibility?(visible)
        }
        defer {
            settings.close()
            app.setActivationPolicy(previousPolicy)
        }
        precondition(!window.isVisible && app.activationPolicy() == .accessory,
                     "Creating settings for background updates must not show the Dock icon")
        precondition(window.collectionBehavior.contains(.moveToActiveSpace)
                     && window.collectionBehavior.contains(.fullScreenAuxiliary)
                     && window.collectionBehavior.contains(.canJoinAllApplications),
                     "Settings must be eligible to open in the current fullscreen Space")
        delegate.testHookRenderForMenu()
        let menu = delegate.testHookMenu!

        func assertOpen() {
            precondition(window.isVisible && app.activationPolicy() == .regular,
                         "Visible settings must use the regular app policy")
        }
        func assertClosed() {
            precondition(!window.isVisible && app.activationPolicy() == .accessory,
                         "Closing settings must immediately restore the menu-bar-only policy: visible=\(window.isVisible), policy=\(app.activationPolicy().rawValue), closes=\(closeTransitions), minimized=\(window.isMiniaturized), hidden=\(app.isHidden)")
            precondition(delegate.testHookMenu === menu,
                         "Dock transitions must retain the existing menu-bar menu")
        }
        func completeWindowTransition(_ name: Notification.Name, action: () -> Void) {
            var completed = false
            let observer = NotificationCenter.default.addObserver(forName: name, object: window,
                                                                   queue: .main) { _ in completed = true }
            defer { NotificationCenter.default.removeObserver(observer) }
            action()
            let deadline = Date().addingTimeInterval(3)
            while !completed && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            precondition(completed, "AppKit must complete \(name.rawValue) before the next user action")
        }

        // Exercise the menu action in AppKit's tracking run-loop mode. Window
        // activation has to wait until the normal event loop can receive clicks.
        let item = delegate.testHookContextMenu.items.first { $0.keyEquivalent == "," }!
        var handledMenuAction = false
        RunLoop.main.perform(inModes: [.eventTracking]) {
            handledMenuAction = app.sendAction(item.action!, to: item.target, from: item)
        }
        let trackingDeadline = Date().addingTimeInterval(1)
        while !handledMenuAction && Date() < trackingDeadline {
            _ = RunLoop.main.run(mode: .eventTracking, before: trackingDeadline)
        }
        precondition(handledMenuAction && !window.isVisible && app.activationPolicy() == .accessory,
                     "Settings must leave input with the menu while it tracks")
        let openingDeadline = Date().addingTimeInterval(1)
        while !window.isVisible && Date() < openingDeadline {
            _ = RunLoop.main.run(mode: .default, before: openingDeadline)
        }
        assertOpen()
        settings.present(inFullscreenSpace: true)
        assertOpen()
        precondition(window.level == .floating && window.canBecomeKey
                     && window.styleMask.contains(.nonactivatingPanel),
                     "Fullscreen settings must be able to take input without foreground activation")
        settings.present(inFullscreenSpace: false)
        assertOpen()
        precondition(window.level == .normal, "Regular settings must return to the standard window level")
        completeWindowTransition(NSWindow.didMiniaturizeNotification) { window.miniaturize(nil) }
        precondition(app.activationPolicy() == .regular,
                     "Minimizing settings must not remove the Dock entry needed to restore it")
        completeWindowTransition(NSWindow.didDeminiaturizeNotification) { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        let closeButton = window.contentView!.subviews.compactMap { $0 as? NSButton }
            .first { $0.accessibilityLabel() == L10n.text("닫기") }!
        closeButton.performClick(nil)
        assertClosed()

        settings.present()
        assertOpen()
        window.performClose(nil)
        assertClosed()
        settings.present()
        assertOpen()
        settings.close()
        assertClosed()
        precondition(closeTransitions == 3,
                     "Custom, native and programmatic closes must each withdraw the Dock entry")

        settings.present()
        completeWindowTransition(NSWindow.didMiniaturizeNotification) { window.miniaturize(nil) }
        settings.close()
        assertClosed()
        for _ in 0..<5 {
            settings.present()
            assertOpen()
            settings.close()
            assertClosed()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            assertClosed()
        }
        precondition(closeTransitions == 9)
        print("PASS: fullscreen eligibility, menu-tracking deferral, Dock visibility, reopen, minimize/close and retained menu")
    }
}
