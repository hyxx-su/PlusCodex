import AppKit
import QuartzCore

private final class ThreadNotificationButton: NSButton {
    override var isFlipped: Bool { true }
    var rowColor: NSColor = .labelColor {
        didSet {
            contentTintColor = rowColor
            needsDisplay = true
        }
    }

    init(isOn: Bool, title: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        setButtonType(.toggle)
        isBordered = false
        focusRingType = .none
        state = isOn ? .on : .off
        imagePosition = .imageOnly
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(title)
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
        rowColor.withAlphaComponent(state == .on ? 0.09 : 0.035).setFill()
        circle.fill()
        rowColor.withAlphaComponent(state == .on ? 0.13 : 0.2).setStroke()
        circle.lineWidth = 0.8
        circle.stroke()
        super.draw(dirtyRect)
    }

    func updateAppearance() {
        let symbolName = state == .on ? "bell" : "bell.slash"
        let description = state == .on ? "알림 켜짐" : "알림 꺼짐"
        let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: description)?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = true
        contentTintColor = rowColor
        setAccessibilityValue(state == .on ? "켜짐" : "꺼짐")
        setAccessibilityHelp(!isEnabled ? L10n.text("작업 상태 확인 불가")
            : state == .on ? "알림 켜짐 · 클릭하여 끄기" : "알림 꺼짐 · 클릭하여 켜기")
        needsDisplay = true
    }
}

/// A transparent overlay sweeps the navigation icon and title, not the bell control.
private final class ThreadShimmerOverlay: NSView {
    override var isFlipped: Bool { true }

    let gradient = CAGradientLayer()
    private let maskLayer = CALayer()
    private let textMask = CATextLayer()
    private let navigationMask = CAShapeLayer()
    var iconBounds: CGRect { navigationMask.path?.boundingBoxOfPath ?? .zero }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        gradient.colors = [NSColor.clear.cgColor, NSColor.white.withAlphaComponent(0.9).cgColor, NSColor.clear.cgColor]
        gradient.locations = [0, 0.5, 1]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.mask = maskLayer
        maskLayer.addSublayer(textMask)
        navigationMask.fillColor = NSColor.clear.cgColor
        navigationMask.strokeColor = NSColor.white.cgColor
        navigationMask.lineWidth = 1.1
        navigationMask.lineJoin = .round
        maskLayer.addSublayer(navigationMask)
        layer?.addSublayer(gradient)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(title: String, titleFrame: NSRect, navigationPath: CGPath, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        maskLayer.frame = bounds
        textMask.frame = titleFrame
        textMask.contentsScale = scale
        textMask.string = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.white
        ])
        textMask.truncationMode = .end
        textMask.alignmentMode = .left
        navigationMask.contentsScale = scale
        navigationMask.frame = bounds
        navigationMask.path = navigationPath
        CATransaction.commit()
    }
}

/// A native button keeps keyboard activation and VoiceOver while drawing the compact row.
final class ThreadActivityButton: NSButton {
    private var activity: ThreadActivity
    private let shimmerOverlay = ThreadShimmerOverlay(frame: .zero)
    private let notificationButton: ThreadNotificationButton
    private var isHovered = false
    private let onOpened: (ThreadActivity) -> Void

    init(activity: ThreadActivity, frame: NSRect, onOpened: @escaping (ThreadActivity) -> Void = { _ in }) {
        self.activity = activity
        self.onOpened = onOpened
        notificationButton = ThreadNotificationButton(
            isOn: ThreadNotificationPreferences.shared.enabled(activity),
            title: "\(activity.title) 알림")
        super.init(frame: frame)
        isBordered = false
        title = ""
        target = self
        action = #selector(openThread)
        setAccessibilityLabel("\(activity.statusLabel), \(activity.title)")
        wantsLayer = true
        notificationButton.isEnabled = ThreadNotificationPreferences.scope(for: activity) != nil
        notificationButton.rowColor = activity.isRunning ? .secondaryLabelColor : .labelColor
        notificationButton.updateAppearance()
        notificationButton.target = self
        notificationButton.action = #selector(toggleNotifications)
        addSubview(notificationButton)
        addSubview(shimmerOverlay)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved,
            .activeAlways, .inVisibleRect, .enabledDuringMouseDrag], owner: self))
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHover()
    }

    func refreshHover() {
        if let document = superview as? ActivityDocumentView {
            document.refreshHover()
        } else {
            setHovered(pointerIsInside())
        }
    }

    fileprivate func setHovered(_ hovered: Bool) {
        if isHovered != hovered { isHovered = hovered; needsDisplay = true }
    }

    private func pointerIsInside() -> Bool {
        guard let window else { return false }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(point) && visibleRect.contains(point)
    }

    override func mouseEntered(with event: NSEvent) { refreshHover() }
    override func mouseMoved(with event: NSEvent) { refreshHover() }
    override func mouseExited(with event: NSEvent) { refreshHover() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        isHovered = false
        needsDisplay = true
        updateShimmer()
    }

    func update(activity: ThreadActivity) {
        let previous = self.activity
        let notificationState: NSControl.StateValue = ThreadNotificationPreferences.shared.enabled(activity) ? .on : .off
        let canToggleNotification = ThreadNotificationPreferences.scope(for: activity) != nil
        let rowColor: NSColor = activity.isRunning ? .secondaryLabelColor : .labelColor
        let notificationAppearanceChanged = notificationButton.state != notificationState
            || !notificationButton.rowColor.isEqual(rowColor)
            || notificationButton.isEnabled != canToggleNotification
        let shimmerChanged = Self.shouldShimmer(previous) != Self.shouldShimmer(activity)
        let presentationChanged = previous.title != activity.title
            || previous.stateConfirmed != activity.stateConfirmed
            || previous.isRunning != activity.isRunning
            || shimmerChanged
        self.activity = activity
        if notificationAppearanceChanged {
            notificationButton.isEnabled = canToggleNotification
            notificationButton.state = notificationState
            notificationButton.rowColor = rowColor
            notificationButton.updateAppearance()
            needsLayout = true
        }
        if previous.title != activity.title {
            notificationButton.setAccessibilityLabel("\(activity.title) 알림")
        }
        guard presentationChanged else { return }
        setAccessibilityLabel("\(activity.statusLabel), \(activity.title)")
        needsLayout = true
        needsDisplay = true
        if shimmerChanged { updateShimmer() }
    }

    private static func shouldShimmer(_ activity: ThreadActivity) -> Bool {
        activity.isRunning && (activity.stateConfirmed || activity.isQuietHistoryTurn)
    }

    private func updateShimmer() {
        shimmerOverlay.gradient.removeAllAnimations()
        shimmerOverlay.isHidden = !Self.shouldShimmer(activity) || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard window != nil, !shimmerOverlay.isHidden else { return }
        let animation = CABasicAnimation(keyPath: "locations")
        animation.fromValue = [-0.35, -0.18, 0]
        animation.toValue = [1, 1.18, 1.35]
        animation.duration = 2.2
        animation.repeatCount = .infinity
        shimmerOverlay.gradient.add(animation, forKey: "thinking")
    }

    override func layout() {
        super.layout()
        notificationButton.frame = NSRect(x: bounds.width - 30, y: 6, width: 22, height: 22)
        shimmerOverlay.frame = NSRect(x: 0, y: 0, width: max(0, bounds.width - 36), height: bounds.height)
        let titleFrame = NSRect(x: 36, y: 10, width: max(0, bounds.width - 78), height: 18)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shimmerOverlay.configure(
            title: activity.title,
            titleFrame: titleFrame,
            navigationPath: Self.navigationIconPath,
            scale: window?.backingScaleFactor ?? 2)
        CATransaction.commit()
    }

    static var navigationIconPath: CGPath {
        let arrow = CGMutablePath()
        arrow.move(to: CGPoint(x: 9.4, y: 10.5))
        arrow.addLine(to: CGPoint(x: 18.3, y: 13.7))
        arrow.addCurve(to: CGPoint(x: 18.4, y: 15), control1: CGPoint(x: 19.2, y: 14), control2: CGPoint(x: 19.2, y: 14.6))
        arrow.addLine(to: CGPoint(x: 14.8, y: 16.7))
        arrow.addLine(to: CGPoint(x: 13.1, y: 20.3))
        arrow.addCurve(to: CGPoint(x: 11.8, y: 20.2), control1: CGPoint(x: 12.7, y: 21.1), control2: CGPoint(x: 12.1, y: 21.1))
        arrow.addLine(to: CGPoint(x: 8.6, y: 11.3))
        arrow.addCurve(to: CGPoint(x: 9.4, y: 10.5), control1: CGPoint(x: 8.3, y: 10.5), control2: CGPoint(x: 8.6, y: 10.2))
        arrow.closeSubpath()
        var offset = CGAffineTransform(translationX: 6, y: 2)
        return arrow.copy(using: &offset)!
    }

    override func draw(_ dirtyRect: NSRect) {
        if (isHovered || isHighlighted) && pointerIsInside() {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.12 : 0.06).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 10, yRadius: 10).fill()
        }
        let color: NSColor = activity.isRunning ? .secondaryLabelColor : .labelColor
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(1.1)
            context.setLineJoin(.round)
            context.addPath(Self.navigationIconPath)
            context.strokePath()
            context.restoreGState()
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        (activity.title as NSString).draw(in: NSRect(x: 36, y: 10, width: max(0, bounds.width - 78), height: 18), withAttributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: color, .paragraphStyle: paragraph
        ])
    }

    @objc private func openThread() {
        guard let url = activity.url else { return }
        var ancestor: NSView? = self
        while let view = ancestor {
            if let menu = view.enclosingMenuItem?.menu { menu.cancelTracking(); break }
            ancestor = view.superview
        }
        if NSWorkspace.shared.open(url) { onOpened(activity) }
    }

    @objc private func toggleNotifications() {
        ThreadNotificationPreferences.shared.setEnabled(notificationButton.state == .on, for: activity)
        notificationButton.updateAppearance()
        needsLayout = true
    }

    var testHookHovered: Bool { isHovered }
    var testHookShimmerIconBounds: CGRect { shimmerOverlay.iconBounds }
    var testHookShimmerFrame: NSRect { shimmerOverlay.frame }
    var testHookShimmerAnimating: Bool {
        !shimmerOverlay.isHidden && shimmerOverlay.gradient.animation(forKey: "thinking") != nil
    }
    func testHookSetHovered(_ value: Bool) { isHovered = value }
}

final class ThreadActivityView: NSView {
    override var isFlipped: Bool { true }
    private let scroll = NSScrollView()
    private let document = ActivityDocumentView()
    private var buttons: [String: ThreadActivityButton] = [:]
    private var orderedIDs: [String] = []
    private let onOpened: (ThreadActivity) -> Void

    init(activities: [ThreadActivity], onOpened: @escaping (ThreadActivity) -> Void = { _ in }) {
        self.onOpened = onOpened
        super.init(frame: NSRect(x: 0, y: 0, width: QuotaMenuView.panelWidth, height: 0))
        scroll.drawsBackground = false
        // Keep wheel and trackpad scrolling without an indicator covering row controls.
        scroll.hasVerticalScroller = false
        scroll.documentView = document
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(document, selector: #selector(ActivityDocumentView.clipBoundsChanged),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        addSubview(scroll)
        connectionLabel.font = .systemFont(ofSize: 11)
        connectionLabel.textColor = .secondaryLabelColor
        addSubview(connectionLabel)
        update(activities: activities)
    }

    required init?(coder: NSCoder) { nil }

    private let connectionLabel = NSTextField(labelWithString: "")

    /// Keep the menu stable while tracking, but shrink promptly when rows are removed.
    func update(activities: [ThreadActivity], preserveHeight: Bool = false, connected: Bool = true, incompatible: Bool = false) {
        let showConnectionStatus = !activities.isEmpty
            && (!connected || incompatible || !activities.allSatisfy(\.stateConfirmed))
        let statusChanged = connectionLabel.isHidden == showConnectionStatus
        let connectionStatus = incompatible ? L10n.text("Codex 연결 형식 미지원 · 앱 업데이트를 확인하세요")
            : L10n.text("작업 상태 연결 복구 중 · 마지막 확인 정보")
        let statusTextChanged = connectionLabel.stringValue != connectionStatus
        if statusChanged { connectionLabel.isHidden = !showConnectionStatus }
        if statusTextChanged { connectionLabel.stringValue = connectionStatus }
        let statusHeight: CGFloat = showConnectionStatus ? 22 : 0
        let incoming = Set(activities.map(\.id))
        let previousOrder = orderedIDs
        let animate = window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for id in Array(buttons.keys) where !incoming.contains(id) {
            guard let button = buttons.removeValue(forKey: id) else { continue }
            button.setHovered(false)
            button.isEnabled = false
            if animate {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.15
                    button.animator().alphaValue = 0
                } completionHandler: { button.removeFromSuperview() }
            } else { button.removeFromSuperview() }
        }
        if preserveHeight {
            orderedIDs = orderedIDs.filter { incoming.contains($0) }
            let retained = Set(orderedIDs)
            orderedIDs += activities.lazy.map(\.id).filter { !retained.contains($0) }
        } else { orderedIDs = activities.map(\.id) }
        let orderChanged = orderedIDs != previousOrder
        for activity in activities {
            if let button = buttons[activity.id] { button.update(activity: activity) }
            else {
                let button = ThreadActivityButton(activity: activity, frame: .zero, onOpened: onOpened)
                buttons[activity.id] = button
                document.addSubview(button)
                if animate {
                    button.alphaValue = 0
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.15
                        button.animator().alphaValue = 1
                    }
                }
            }
        }
        var viewSizeChanged = false
        let rowsHeight: CGFloat = activities.isEmpty ? 0 : 8 + CGFloat(min(activities.count, 5)) * 34
        let targetSize = NSSize(width: QuotaMenuView.panelWidth, height: rowsHeight + statusHeight)
        let shouldShrinkWhileTracking = preserveHeight && targetSize.height < frame.height
        if activities.isEmpty || !preserveHeight || bounds.height == 0 || statusChanged || shouldShrinkWhileTracking {
            if frame.size != targetSize {
                setFrameSize(targetSize)
                viewSizeChanged = true
            }
        }
        let contentWidth = QuotaMenuView.panelWidth - 24
        let connectionFrame = NSRect(x: 12, y: 3, width: contentWidth, height: 18)
        if connectionLabel.frame != connectionFrame { connectionLabel.frame = connectionFrame }
        let scrollFrame = NSRect(x: 12, y: 4 + statusHeight, width: contentWidth,
                                 height: max(0, bounds.height - 8 - statusHeight))
        let scrollFrameChanged = scroll.frame != scrollFrame
        if scrollFrameChanged { scroll.frame = scrollFrame }
        let documentSize = NSSize(width: contentWidth, height: max(scroll.bounds.height, CGFloat(orderedIDs.count) * 34))
        let documentSizeChanged = document.frame.size != documentSize
        if documentSizeChanged { document.setFrameSize(documentSize) }
        for (index, id) in orderedIDs.enumerated() {
            let targetFrame = NSRect(x: 0, y: CGFloat(index) * 34, width: contentWidth, height: 34)
            if let button = buttons[id], button.frame != targetFrame { button.frame = targetFrame }
        }
        let currentOrigin = scroll.contentView.bounds.origin
        let targetOrigin = NSPoint(x: 0, y: min(currentOrigin.y,
            max(0, document.bounds.height - scroll.contentView.bounds.height)))
        let scrollPositionChanged = currentOrigin != targetOrigin
        if scrollPositionChanged { scroll.contentView.scroll(to: targetOrigin) }
        if scrollFrameChanged || documentSizeChanged || scrollPositionChanged {
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        if statusChanged || statusTextChanged || orderChanged || viewSizeChanged { needsDisplay = true }
        refreshHover()
    }

    func refreshHover() { document.refreshHover() }
}

private final class ActivityDocumentView: NSView {
    override var isFlipped: Bool { true }
    private weak var hoveredRow: ThreadActivityButton?

    @objc func clipBoundsChanged(_ notification: Notification) { refreshHover() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshHover()
    }

    // Menu tracking and scrolling can skip exits or deliver them out of order.
    // Reconcile one owner with the current pointer, including the bell subview.
    func refreshHover() {
        var next: ThreadActivityButton?
        if let window, let clip = superview, !isHiddenOrHasHiddenAncestor {
            let point = clip.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if clip.visibleRect.contains(point) {
                var target = hitTest(point)
                while let view = target, view !== self {
                    if let button = view as? ThreadActivityButton {
                        if button.isEnabled { next = button }
                        break
                    }
                    target = view.superview
                }
            }
        }
        if next !== hoveredRow {
            hoveredRow?.setHovered(false)
            hoveredRow = next
        }
        next?.setHovered(true)
    }
}
