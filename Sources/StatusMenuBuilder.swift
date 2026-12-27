import AppKit

/// Builds the status-bar menu. During the 2 second launch intro only the logo
/// panel is visible; chat rows and the menu actions remain but are hidden.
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
        quit.view = StatusMenuActionButton(item: quit, symbol: "power")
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

/// Keep the menu item as the owner of the localized title, shortcut and action.
final class StatusMenuActionButton: NSButton {
    private weak var item: NSMenuItem?
    private var showsKeyboardSelection = false {
        didSet { if oldValue != showsKeyboardSelection { needsDisplay = true } }
    }

    init(item: NSMenuItem, symbol: String) {
        self.item = item
        super.init(frame: NSRect(x: 0, y: 0, width: QuotaMenuView.panelWidth, height: 28))
        autoresizingMask = [.width]
        isBordered = false
        // The menu draws selection itself. The default ring follows the hidden button cell.
        focusRingType = .none
        title = item.title
        let style = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            .applying(.init(paletteColors: [.labelColor]))
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(style)
        target = self
        action = #selector(activateItem)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityLabel() -> String? { item?.title }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let item { title = item.title }
        showsKeyboardSelection = false
        highlight(false)
        needsDisplay = true
    }

    // A non-key status menu can track rows without activating their cursor rects.
    static func willHighlight(_ item: NSMenuItem?, in menu: NSMenu) {
        let previous = menu.highlightedItem?.view as? StatusMenuActionButton
        let next = item?.view as? StatusMenuActionButton
        previous?.showsKeyboardSelection = false
        next?.showsKeyboardSelection = NSApp.currentEvent?.type == .keyDown
        if let next, next.isEnabled, item?.isEnabled == true, !next.showsKeyboardSelection {
            NSCursor.pointingHand.set()
        } else if previous != nil, NSCursor.current == .pointingHand {
            NSCursor.arrow.set()
        }
    }

    override func mouseEntered(with event: NSEvent) { showsKeyboardSelection = false }
    override func mouseExited(with event: NSEvent) {
        highlight(false)
    }

    // A drag starting on the status icon enters this row without a mouseDown.
    override func mouseDown(with event: NSEvent) { highlight(containsPointer(event)) }
    override func mouseDragged(with event: NSEvent) { highlight(containsPointer(event)) }

    override func mouseUp(with event: NSEvent) {
        let activate = isHighlighted && containsPointer(event)
        highlight(false)
        if activate { activateItem() }
    }

    private func containsPointer(_ event: NSEvent) -> Bool {
        isEnabled && item?.isEnabled == true && visibleRect.contains(convert(event.locationInWindow, from: nil))
    }

    override func resetCursorRects() {
        if isEnabled, item?.isEnabled == true {
            addCursorRect(visibleRect, cursor: .pointingHand)
        }
    }

    @objc private func activateItem() {
        guard let item, item.isEnabled, !item.isHidden, let menu = item.menu,
              let action = item.action else { return }
        menu.cancelTracking()
        NSApp.sendAction(action, to: item.target, from: item)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let item else { return }
        if item.isEnabled && (isHighlighted || showsKeyboardSelection) {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.12 : 0.06).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 9, dy: 1), xRadius: 7, yRadius: 7).fill()
        }
        let inset: CGFloat = 16
        if let image {
            // Account for the symbols' leading padding so the strokes line up with the separator.
            let origin = NSPoint(x: inset - 1, y: bounds.midY - image.size.height / 2)
            image.draw(in: NSRect(origin: origin, size: image.size), from: .zero, operation: .sourceOver,
                       fraction: item.isEnabled ? 0.8 : 0.4, respectFlipped: true, hints: nil)
        }
        let shortcut = NSRect(x: bounds.maxX - inset - 27, y: bounds.midY - 7, width: 27, height: 14)
        NSColor.labelColor.withAlphaComponent(0.055).setFill()
        NSBezierPath(roundedRect: shortcut, xRadius: 4, yRadius: 4).fill()
        let keys = NSAttributedString(string: "⌘ " + item.keyEquivalent.uppercased(), attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .medium),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.65)
        ])
        keys.draw(at: NSPoint(x: shortcut.midX - keys.size().width / 2, y: bounds.midY - keys.size().height / 2))
        let label = NSAttributedString(string: item.title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: item.isEnabled ? NSColor.labelColor : NSColor.disabledControlTextColor
        ])
        label.draw(at: NSPoint(x: inset + 18, y: bounds.midY - label.size().height / 2))
    }
}
