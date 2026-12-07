import AppKit

/// Builds the status-bar menu. During the 2 second launch intro only the logo
/// panel is visible; chat rows and the native actions remain but are hidden.
enum StatusMenuBuilder {
    static func discordIcon() -> NSImage? {
        guard let url = Bundle.main.url(forResource: "Discord", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 12, height: 12)
        image.isTemplate = false
        return image
    }

    struct Items {
        let menu: NSMenu
        let dashboard: NSMenuItem
        let activity: NSMenuItem
        let separator: NSMenuItem
        let quit: NSMenuItem
    }

    static func makeContextMenu(disableTitle: String? = nil, target: AnyObject,
                                settingsAction: Selector, updateAction: Selector?,
                                disableAction: Selector? = nil, quitAction: Selector) -> NSMenu {
        let menu = NSMenu()
        if let disableTitle, let disableAction {
            let disable = NSMenuItem(title: disableTitle, action: disableAction, keyEquivalent: "")
            disable.target = target
            menu.addItem(disable)
            menu.addItem(.separator())
        }
        let settings = NSMenuItem(title: L10n.text("설정") + "…", action: settingsAction, keyEquivalent: ",")
        settings.target = target
        settings.image = nil
        // macOS 27 can supply a standard Settings image. Use its public visibility
        // property dynamically so builds with older SDKs remain supported.
        if settings.responds(to: NSSelectorFromString("setPreferredImageVisibility:")) {
            settings.setValue(2, forKey: "preferredImageVisibility") // NSMenuItemImageVisibilityHidden
        }
        menu.addItem(settings)
        if let updateAction {
            let update = NSMenuItem(title: L10n.text("업데이트 확인") + "…", action: updateAction, keyEquivalent: "")
            update.target = target
            menu.addItem(update)
        }
        let quit = NSMenuItem(title: L10n.text("PlusCodex 종료"), action: quitAction, keyEquivalent: "q")
        quit.target = target
        menu.addItem(quit)
        return menu
    }

    static func make(intro: Bool,
                     dashboardView: NSView,
                     delegate: NSMenuDelegate?,
                     target: AnyObject?,
                     quitAction: Selector) -> Items {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = delegate

        let dashboard = NSMenuItem()
        dashboard.view = dashboardView
        menu.addItem(dashboard)

        let activity = NSMenuItem()
        menu.addItem(activity)

        let separator = NSMenuItem.separator()
        menu.addItem(separator)

        let quit = NSMenuItem(title: L10n.text("PlusCodex 종료"), action: quitAction, keyEquivalent: "q")
        quit.target = target
        menu.addItem(quit)

        apply(intro: intro, activity: activity, separator: separator, quit: quit)
        return Items(menu: menu, dashboard: dashboard, activity: activity,
                     separator: separator, quit: quit)
    }

    /// The intro covers the whole panel: only the logo item stays visible.
    /// Every hidden row is set explicitly so ending the intro restores all rows.
    static func apply(intro: Bool, activity: NSMenuItem?, separator: NSMenuItem?,
                      quit: NSMenuItem?) {
        activity?.isHidden = intro
        quit?.isHidden = intro
        separator?.isHidden = intro
    }
}
