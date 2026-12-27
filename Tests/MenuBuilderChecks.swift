import AppKit

private final class MenuActionWindow: NSWindow {
    var pointer = NSPoint(x: -1, y: -1)
    override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
}

/// Standalone check of the intro menu construction: builds the menu twice from
/// StatusMenuBuilder (intro active vs expired) and asserts exact titles and
/// visibility. No app binary, no logs — deterministic, direct calls only.
@main
struct MenuBuilderChecks {
    static func main() {
        _ = NSApplication.shared
        let target = MenuTarget()
        let panel = NSView(frame: NSRect(x: 0, y: 0, width: 336, height: 310))

        // During the 2 second launch intro: only the logo panel is visible.
        let intro = StatusMenuBuilder.make(intro: true, dashboardView: panel, delegate: nil,
                                           target: target, quitAction: #selector(MenuTarget.quit))
        assertVisible(intro, duringIntro: true)

        // After the window passes: every row becomes visible again.
        StatusMenuBuilder.apply(intro: false, activity: intro.activity, separator: intro.separator,
                                quit: intro.quit)
        assertVisible(intro, duringIntro: false)
        assertDashboardActions()
        assertContextMenus()
        print("PASS: intro menu shows only the logo panel; dashboard restores all rows")
        print("PASS: context menus place the update check below settings and route actions independently in Korean and English")
    }

    static func assertDashboardActions() {
        let delegate = AppDelegate()
        delegate.testHookRenderForMenu()
        let menu = delegate.testHookMenu!
        let rows = menu.items.filter { $0.action != nil }
        precondition(rows.map(\.action) == [NSSelectorFromString("openSettings"), NSSelectorFromString("quitApp")])
        precondition(rows.allSatisfy { $0.target === delegate })
        for (index, item) in rows.enumerated() {
            let target = MenuTarget()
            guard let button = item.view as? StatusMenuActionButton else { preconditionFailure("Expected custom action") }
            precondition(button.image != nil && button.frame.width == QuotaMenuView.panelWidth)
            precondition(button.frame.height == 28, "Settings and Quit should each occupy one compact menu row")
            precondition(button.accessibilityLabel() == item.title && button.toolTip == nil)
            item.target = target
            item.action = index == 0 ? #selector(MenuTarget.settings) : #selector(MenuTarget.quit)
            item.isHidden = true
            button.performClick(nil)
            item.isHidden = false
            item.isEnabled = false
            button.performClick(nil)
            item.isEnabled = true
            precondition(target.settingsOpens == 0 && target.quits == 0, "Hidden or disabled actions must not run")
            button.performClick(nil)
            let key = index == 0 ? "," : "q"
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: index == 0 ? 43 : 12)!
            precondition(menu.performKeyEquivalent(with: event))
            precondition((target.settingsOpens, target.quits) == (index == 0 ? (2, 0) : (0, 2)),
                         "A click and a shortcut must each dispatch the original action once")
            let host = MenuActionWindow(contentRect: button.bounds, styleMask: .borderless, backing: .buffered, defer: false)
            host.contentView = button
            precondition(host.makeFirstResponder(button) && host.firstResponder === button,
                         "A custom menu button must still accept keyboard focus")
            precondition(button.focusRingType == .none,
                         "Focused Settings and Quit rows must only show the custom menu highlight")
            func mouse(_ type: NSEvent.EventType, y: CGFloat) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: 40, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            func rowImage() -> Data {
                let bitmap = button.bitmapImageRepForCachingDisplay(in: button.bounds)!
                button.cacheDisplay(in: button.bounds, to: bitmap)
                return bitmap.representation(using: .png, properties: [:])!
            }
            let originalCursor = NSCursor.current
            defer { originalCursor.set() }
            let idle = rowImage()
            host.pointer = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
            NSCursor.arrow.set()
            delegate.menu(menu, willHighlight: item)
            precondition(rowImage() == idle, "Hover must leave both menu action rows visually unchanged")
            precondition(NSCursor.current == .pointingHand, "Enabled menu actions need a pointing hand")
            button.mouseDown(with: mouse(.leftMouseDown, y: button.bounds.maxY - 1))
            precondition(button.isHighlighted)
            precondition(rowImage() != idle, "Click feedback must remain visible while pressed")
            button.mouseUp(with: mouse(.leftMouseUp, y: -5))
            precondition(!button.isHighlighted && target.settingsOpens + target.quits == 2)
            button.mouseDown(with: mouse(.leftMouseDown, y: 1))
            precondition(button.isHighlighted)
            button.mouseUp(with: mouse(.leftMouseUp, y: button.bounds.maxY + 1))
            precondition(!button.isHighlighted && target.settingsOpens + target.quits == 2,
                         "Releasing over the neighboring row must cancel the original press")
            button.mouseDragged(with: mouse(.leftMouseDragged, y: button.bounds.midY))
            button.mouseUp(with: mouse(.leftMouseUp, y: button.bounds.midY))
            button.mouseUp(with: mouse(.leftMouseUp, y: button.bounds.midY))
            precondition((target.settingsOpens, target.quits) == (index == 0 ? (3, 0) : (0, 3)),
                         "Dragging into a button and releasing inside must dispatch exactly once")
        }
        print("PASS: custom status buttons keep independent clicks, shortcuts and hidden-state guards")
    }

    static func assertContextMenus() {
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let suite = "PlusCodex.tests.contextMenus.\(UUID().uuidString)"
        let providerDefaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            providerDefaults.removePersistentDomain(forName: suite)
        }
        let settings = ProviderSettings(defaults: providerDefaults)
        let delegate = AppDelegate()
        delegate.testHookUpdateFallbackItem()
        let fallbackItem = delegate.testHookFallbackItem!
        defer {
            StatusMenuPresentation.unregister(fallbackItem)
            NSStatusBar.system.removeStatusItem(fallbackItem)
        }
        let fallbackButton = fallbackItem.button!
        let expectedEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        precondition(UInt(fallbackButton.sendAction(on: expectedEvents)) == expectedEvents.rawValue,
                     "The all-providers-off icon must receive both left and right clicks")
        precondition(fallbackButton.target === delegate
            && fallbackButton.action == NSSelectorFromString("fallbackStatusClicked"))
        let providers = [AIProvider.claude, .grok, .gemini].map {
            ProviderStatusController(provider: $0, settings: settings,
                                     claudeAvailability: { .availableOrUnknown },
                                     grokAvailability: { .readyToCheck })
        }
        let target = MenuTarget()
        for language in AppLanguage.allCases {
            var localizedArguments = arguments
            localizedArguments["appLanguage"] = language.rawValue
            defaults.setVolatileDomain(localizedArguments, forName: UserDefaults.argumentDomain)
            let fallbackMenu = delegate.testHookFallbackContextMenu
            let updateTitle = language == .korean ? "업데이트 확인…" : "Check for Updates…"
            precondition(fallbackMenu.items.map(\.title) == [
                L10n.text("설정") + "…", updateTitle, L10n.text("PlusCodex 종료")
            ], "The fallback icon must place the update check below settings")
            precondition(fallbackMenu.items.map(\.keyEquivalent) == [",", "", "q"])
            precondition(fallbackMenu.items[0].action == NSSelectorFromString("openSettings")
                && fallbackMenu.items[1].action == NSSelectorFromString("checkForUpdates")
                && fallbackMenu.items[2].action == NSSelectorFromString("quitApp")
                && fallbackMenu.items.allSatisfy { $0.target === delegate })
            assertContextMenu(delegate.testHookContextMenu, disableTitle: L10n.text("Codex 끄기"),
                              settingsAction: NSSelectorFromString("openSettings"),
                              updateAction: NSSelectorFromString("checkForUpdates"),
                              target: delegate, disableAction: NSSelectorFromString("disableCodex"),
                              quitAction: NSSelectorFromString("quitApp"))
            for controller in providers {
                var settingsOpened = false
                var updateChecks = 0
                controller.onSettings = { settingsOpened = true }
                controller.onCheckForUpdates = { updateChecks += 1 }
                let menu = controller.testHookContextMenu
                assertContextMenu(menu,
                                  disableTitle: L10n.text("%@ 끄기", controller.provider.name),
                                  settingsAction: NSSelectorFromString("settingsClicked"),
                                  updateAction: NSSelectorFromString("checkForUpdates"),
                                  target: controller, disableAction: NSSelectorFromString("disable"),
                                  quitAction: NSSelectorFromString("quit"))
                let settingsItem = menu.items[2], updateItem = menu.items[3]
                precondition(NSApp.sendAction(settingsItem.action!, to: settingsItem.target, from: settingsItem))
                precondition(settingsOpened && updateChecks == 0)
                precondition(NSApp.sendAction(updateItem.action!, to: updateItem.target, from: updateItem))
                precondition(updateChecks == 1, "Provider context menus must invoke the update callback")
            }
            let context = StatusMenuBuilder.makeContextMenu(disableTitle: L10n.text("Codex 끄기"),
                target: target, settingsAction: #selector(MenuTarget.settings),
                updateAction: #selector(MenuTarget.checkForUpdates),
                disableAction: #selector(MenuTarget.disable), quitAction: #selector(MenuTarget.quit))
            assertContextMenu(context, disableTitle: L10n.text("Codex 끄기"),
                              settingsAction: #selector(MenuTarget.settings),
                              updateAction: #selector(MenuTarget.checkForUpdates), target: target,
                              disableAction: #selector(MenuTarget.disable), quitAction: #selector(MenuTarget.quit))
            let previousDisables = target.disables
            let previousQuits = target.quits
            let previousSettings = target.settingsOpens
            let previousUpdates = target.updateChecks
            precondition(NSApp.sendAction(context.items[2].action!, to: context.items[2].target,
                                          from: context.items[2]))
            precondition(target.settingsOpens == previousSettings + 1 && target.disables == previousDisables
                && target.quits == previousQuits, "Opening settings must not disable a provider or quit")
            precondition(NSApp.sendAction(context.items[0].action!, to: context.items[0].target,
                                          from: context.items[0]))
            precondition(target.disables == previousDisables + 1 && target.quits == previousQuits,
                         "Hiding a provider must not quit PlusCodex")
            precondition(NSApp.sendAction(context.items[3].action!, to: context.items[3].target,
                                          from: context.items[3]))
            precondition(target.updateChecks == previousUpdates + 1 && target.settingsOpens == previousSettings + 1
                && target.disables == previousDisables + 1 && target.quits == previousQuits,
                         "Checking for updates must use its independent action")
            precondition(NSApp.sendAction(context.items[4].action!, to: context.items[4].target,
                                          from: context.items[4]))
            precondition(target.disables == previousDisables + 1 && target.quits == previousQuits + 1,
                         "Quit PlusCodex must use its independent quit action")
            let fallback = StatusMenuBuilder.makeContextMenu(target: target,
                settingsAction: #selector(MenuTarget.settings), updateAction: nil, quitAction: #selector(MenuTarget.quit))
            precondition(fallback.items.map(\.title) == [L10n.text("설정") + "…", L10n.text("PlusCodex 종료")])
            precondition(NSApp.sendAction(fallback.items[0].action!, to: target, from: fallback.items[0]))
            precondition(NSApp.sendAction(fallback.items[1].action!, to: target, from: fallback.items[1]))
            precondition(target.settingsOpens == previousSettings + 2 && target.quits == previousQuits + 2
                && target.disables == previousDisables + 1)
        }
    }

    static func assertContextMenu(_ menu: NSMenu, disableTitle: String, settingsAction: Selector,
                                  updateAction: Selector, target: NSObject, disableAction: Selector, quitAction: Selector) {
        precondition(menu.items.count == 5 && menu.items[1].isSeparatorItem,
                     "Separate provider hiding from quitting the whole app")
        let disable = menu.items[0], settings = menu.items[2], update = menu.items[3], quit = menu.items[4]
        precondition(settings.view == nil && quit.view == nil, "Right-click actions keep native context menu behavior")
        precondition(settings.title == (L10n.language == .korean ? "설정…" : "Settings…"))
        if settings.responds(to: NSSelectorFromString("setPreferredImageVisibility:")) {
            precondition((settings.value(forKey: "preferredImageVisibility") as? NSNumber)?.intValue == 2,
                         "System-supplied Settings icons must remain hidden")
        } else {
            precondition(settings.image == nil)
        }
        precondition(settings.keyEquivalent == "," && settings.keyEquivalentModifierMask == .command)
        precondition(settings.action == settingsAction && settings.target === target && target.responds(to: settingsAction))
        precondition(update.title == (L10n.language == .korean ? "업데이트 확인…" : "Check for Updates…"))
        precondition(update.keyEquivalent.isEmpty && update.action == updateAction
            && update.target === target && target.responds(to: updateAction))
        precondition(disable.title == disableTitle && disable.keyEquivalent.isEmpty)
        precondition(quit.title == (L10n.language == .korean ? "PlusCodex 종료" : "Quit PlusCodex"))
        precondition(quit.keyEquivalent == "q" && quit.keyEquivalentModifierMask == .command)
        precondition(disable.action == disableAction && quit.action == quitAction)
        precondition(disable.target === target && quit.target === target)
        precondition(target.responds(to: disableAction) && target.responds(to: quitAction))
    }

    static func assertVisible(_ items: StatusMenuBuilder.Items, duringIntro: Bool) {
        let expected: [(String, Bool)] = [
            ("dashboard", false), ("activity", duringIntro), ("separator", duringIntro),
            ("quit", duringIntro)
        ]
        let actual: [(String, NSMenuItem)] = [
            ("dashboard", items.dashboard), ("activity", items.activity),
            ("separator", items.separator), ("quit", items.quit)
        ]
        for (index, pair) in zip(expected, actual).enumerated() {
            precondition(pair.0.0 == pair.1.0, "case \(index) mismatch: \(pair.0.0) vs \(pair.1.0)")
            let hidden = pair.1.1.isHidden
            precondition(hidden == pair.1.1.isHidden, "inconsistent hidden state")
            let shouldHide = pair.0.1
            precondition(hidden == shouldHide,
                         "\(pair.1.0): hidden=\(hidden), expected hidden=\(shouldHide)")
        }
        // Action rows keep their titles and shortcuts; view/separator rows may carry
        // a default "NSMenuItem" title that is never drawn, so only actions are checked.
        let titled = items.menu.items.filter { $0.action != nil }
        precondition(titled == [items.quit] && items.menu.items.count == 4,
                     "The builder must not create a Discord menu row")
        precondition(items.quit.title == "PlusCodex 종료" && items.quit.keyEquivalent == "q")
        let shortcuts = items.menu.items.filter { $0.keyEquivalent == "r" || $0.keyEquivalent == "q" }
        precondition(shortcuts.count == 1, "shortcuts: \(items.menu.items.map { $0.keyEquivalent })")
        precondition(items.quit.action == #selector(MenuTarget.quit))
        precondition(!items.menu.items.contains { $0.title == "지금 새로고침" || $0.keyEquivalent == "r" })
    }
}

/// Selector target standing in for the app delegate.
final class MenuTarget: NSObject {
    var disables = 0
    var quits = 0
    var settingsOpens = 0
    var updateChecks = 0
    @objc func settings() { settingsOpens += 1 }
    @objc func checkForUpdates() { updateChecks += 1 }
    @objc func disable() { disables += 1 }
    @objc func quit() { quits += 1 }
}
