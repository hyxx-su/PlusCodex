import AppKit

@main struct SettingsDockChecks {
    static func main() throws {
        let app = NSApplication.shared
        let previousPolicy = app.activationPolicy()
        app.setActivationPolicy(.accessory)
        if CommandLine.arguments.contains("--cover-settings") {
            let cover = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 620),
                                 styleMask: [.titled], backing: .buffered, defer: false)
            cover.center()
            DispatchQueue.main.async {
                app.activate()
                cover.makeKeyAndOrderFront(nil)
                cover.orderFrontRegardless()
                FileHandle.standardOutput.write(Data(String(cover.windowNumber).utf8))
            }
            // Also release the helper if a failed precondition terminates the parent.
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { app.terminate(nil) }
            app.run()
            return
        }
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
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap(descendants)
        }
        let languagePicker = descendants(window.contentView!).compactMap { $0 as? NSButton }
            .first { $0.identifier?.rawValue == "appLanguage" }!
        precondition(languagePicker.acceptsFirstMouse(for: nil),
                     "The first click must reach the picker in a non-key settings panel")

        func verifyAnchoredPicker(_ panel: NSWindow, searchLabel: String) {
            precondition(panel.isVisible && panel.parent === window && panel.canBecomeKey)
            precondition(panel.styleMask.contains(.nonactivatingPanel)
                         && panel.collectionBehavior.contains(.fullScreenAuxiliary),
                         "The picker must follow settings into the fullscreen Space")
            let search = panel.contentView!.subviews.compactMap { $0 as? NSTextField }
                .first { $0.accessibilityLabel() == L10n.text(searchLabel) }!
            precondition(search.isEditable && (panel.firstResponder === search || search.currentEditor() != nil),
                         "The picker must focus its search field")
        }
        languagePicker.performClick(nil)
        let languagePanel = window.childWindows!.first!
        verifyAnchoredPicker(languagePanel, searchLabel: "언어 검색")
        let options = languagePanel.contentView!.subviews.compactMap { $0 as? NSScrollView }
            .first!.documentView!.subviews.compactMap { $0 as? NSButton }
        precondition(options.count == 2, "The language picker must show both options")
        languagePicker.performClick(nil)
        precondition(!languagePanel.isVisible && languagePanel.parent == nil,
                     "Closing the picker must detach it from settings")

        let sounds = NotificationSoundPopover()
        sounds.show(from: languagePicker, sounds: [], selectedID: nil)
        let soundPanel = window.childWindows!.first!
        verifyAnchoredPicker(soundPanel, searchLabel: "알림 소리 검색")
        sounds.close()
        precondition(!soundPanel.isVisible && soundPanel.parent == nil)

        settings.present(inFullscreenSpace: false)
        assertOpen()
        precondition(window.level == .normal, "Regular settings must return to the standard window level")

        // A key panel can stay behind another app even when it rises above
        // all windows in its own process. Compare just these two window IDs.
        let cover = Process()
        let ready = Pipe()
        cover.executableURL = Bundle.main.executableURL
        cover.arguments = ["--cover-settings"]
        cover.standardOutput = ready
        try cover.run()
        guard let coverID = Int(String(decoding: ready.fileHandleForReading.availableData, as: UTF8.self)) else {
            preconditionFailure("The helper must publish its window number")
        }
        let pair = [window.windowNumber, coverID]
        func visibleOrder() -> [Int] {
            NSWindow.windowNumbers(options: .allApplications)?.map(\.intValue).filter { pair.contains($0) } ?? []
        }
        func waitForOrder(_ expected: [Int], _ message: String) {
            let deadline = Date().addingTimeInterval(2)
            while visibleOrder() != expected && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            precondition(visibleOrder() == expected, message)
        }
        window.order(.below, relativeTo: coverID)
        waitForOrder([coverID, window.windowNumber], "The helper must first cover settings")
        let settingsItem = menu.items.first { $0.keyEquivalent == "," }!
        precondition(app.sendAction(settingsItem.action!, to: settingsItem.target, from: settingsItem))
        waitForOrder(pair, "Choosing Settings again must raise the existing window above another app")
        assertOpen()

        languagePicker.performClick(nil)
        verifyAnchoredPicker(languagePanel, searchLabel: "언어 검색")
        languagePicker.performClick(nil)
        precondition(!languagePanel.isVisible && languagePanel.parent == nil)
        completeWindowTransition(NSWindow.didMiniaturizeNotification) { window.miniaturize(nil) }
        precondition(app.activationPolicy() == .regular,
                     "Minimizing settings must not remove the Dock entry needed to restore it")
        completeWindowTransition(NSWindow.didDeminiaturizeNotification) {
            precondition(app.sendAction(item.action!, to: item.target, from: item))
        }
        waitForOrder(pair, "The context menu must restore minimized settings above the other app")
        precondition(!window.isMiniaturized)
        assertOpen()
        cover.terminate()
        cover.waitUntilExit()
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
        print("PASS: settings above another app, fullscreen pickers, menu-tracking deferral, Dock visibility and minimize/restore")
    }
}
