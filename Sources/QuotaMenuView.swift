import AppKit

/// Presentation-only menu content; the menu retains native refresh and quit actions.
final class QuotaMenuView: NSView {
    static let panelWidth: CGFloat = 280
    private var quota: Quota?
    private var account: CodexAccount?
    private var updatedAt: Date?
    private var displayedPercents: [Double] = []
    private var animationTimer: Timer?
    private var countdownTimer: Timer?
    private(set) var failure: String?
    let showsFailureScreen: Bool
    let intro: Bool
    let checkingForUpdates: Bool
    let offline: Bool
    let missingExecutable: Bool
    private let provider: AIProvider
    let showRemaining: Bool
    private var headerIcon: NSImage? { CodexStatusIcon.image(size: 18, offline: false, provider: provider) }
    override var isFlipped: Bool { true }

    /// A transient lookup error must not replace recently confirmed limits with
    /// an error panel. Bound their lifetime so an old reset window is not shown
    /// indefinitely if subsequent refreshes also fail.
    static func canShowPreviousUsage(_ quota: Quota?, updatedAt: Date?, now: Date = Date()) -> Bool {
        guard let quota, !quota.windows.isEmpty, let updatedAt else { return false }
        let age = now.timeIntervalSince(updatedAt)
        return age >= 0 && age <= 10 * 60
    }

    // The overlay and its caption are fixed at creation. Only a matching
    // presentation can consume a data-only update while a menu is open.
    func matchesStatus(offline: Bool, missingExecutable: Bool = false,
                       failureScreen: Bool, failure: String?) -> Bool {
        self.offline == offline && self.missingExecutable == missingExecutable
            && showsFailureScreen == failureScreen && (!failureScreen || self.failure == failure)
    }

    init(quota: Quota?, account: CodexAccount? = nil, updatedAt: Date?, failure: String?, intro: Bool = false,
         checkingForUpdates: Bool = false, offline: Bool = false, missingExecutable: Bool = false,
         preservedHeight: CGFloat? = nil,
         provider: AIProvider = .codex, showRemaining: Bool = true) {
        let quota = provider == .codex ? quota?.effectiveQuota(account: account) : quota
        self.provider = provider
        self.showRemaining = showRemaining
        self.quota = quota
        self.account = account
        self.updatedAt = updatedAt
        self.failure = failure
        showsFailureScreen = failure != nil && !Self.canShowPreviousUsage(quota, updatedAt: updatedAt)
        self.intro = intro
        self.checkingForUpdates = checkingForUpdates
        self.offline = offline
        self.missingExecutable = missingExecutable
        let baseHeight = preservedHeight ?? Self.panelHeight(quota: quota, intro: intro)
        let height = showsFailureScreen && !offline && !missingExecutable ? max(280, baseHeight) : baseHeight
        super.init(frame: NSRect(x: 0, y: 0, width: Self.panelWidth, height: height))
        displayedPercents = quota?.windows.map { Double($0.displayPercent(showRemaining: showRemaining)) } ?? []
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        // Only the first opening's intro panel carries the tiny logo loader;
        // after it expires the dashboard renders immediately, even without data.
        if intro || checkingForUpdates || offline || missingExecutable || showsFailureScreen {
            let stateLabel = offline ? "네트워크 연결 없음" : missingExecutable ? "Codex를 찾을 수 없음"
                : showsFailureScreen ? "사용량 조회 실패"
                : checkingForUpdates ? "업데이트 확인 중. 최신 버전인지 확인하고 있어요." : "사용량을 불러오는 중"
            setAccessibilityLabel(L10n.text(stateLabel) + (failure.map { ". " + $0 } ?? ""))
            addSubview(QuotaLoadingView(frame: bounds,
                                       logoSize: checkingForUpdates || offline || missingExecutable || showsFailureScreen ? 40 : 28,
                                       checkingForUpdates: checkingForUpdates, offline: offline,
                                       missingExecutable: missingExecutable, failure: failure, provider: provider))
        } else {
            let windows = quota?.windows ?? []
            setAccessibilityLabel(([L10n.text(showRemaining ? "%@ 남은 사용량" : "%@ 사용량", provider.name)] + windows.enumerated().map { index, window in
                L10n.text(showRemaining ? "%@ %d%% 남음" : "%@ %d%% 사용됨", provider == .codex ? window.displayLabel(planType: account?.planType, isPrimary: index == 0 && quota?.primary != nil) : window.label, window.displayPercent(showRemaining: showRemaining))
            } + [failure ?? ""]).joined(separator: ", "))
        }
    }

    required init?(coder: NSCoder) { nil }
    deinit {
        countdownTimer?.invalidate()
        animationTimer?.invalidate()
    }
    var testHookDisplayedPercents: [Double] { displayedPercents }

    func update(quota: Quota?, account: CodexAccount?, updatedAt: Date?, failure: String?, preserveHeight: Bool = false) {
        let quota = provider == .codex ? quota?.effectiveQuota(account: account) : quota
        let target = quota?.windows.map { Double($0.displayPercent(showRemaining: showRemaining)) } ?? []
        let sameAccount = self.account?.email == account?.email
        let sameWindows = self.quota?.windows.map(\.windowDurationMins) == quota?.windows.map(\.windowDurationMins)
        if !sameAccount || !sameWindows || target != self.quota?.windows.map({ Double($0.displayPercent(showRemaining: showRemaining)) }) {
            animatePercents(to: target, allowed: sameAccount && sameWindows)
        }
        self.quota = quota
        self.account = account
        self.updatedAt = updatedAt
        self.failure = failure
        guard !intro && !checkingForUpdates && !offline && !missingExecutable && !showsFailureScreen else { return }
        let naturalHeight = Self.panelHeight(quota: quota, intro: false)
        let height = preserveHeight ? max(bounds.height, naturalHeight) : naturalHeight
        if bounds.height != height {
            setFrameSize(NSSize(width: Self.panelWidth, height: height))
            needsDisplay = true
        }
        let windows = quota?.windows ?? []
        setAccessibilityLabel(([L10n.text(showRemaining ? "%@ 남은 사용량" : "%@ 사용량", provider.name)] + windows.enumerated().map { index, window in
            L10n.text(showRemaining ? "%@ %d%% 남음" : "%@ %d%% 사용됨", provider == .codex ? window.displayLabel(planType: account?.planType, isPrimary: index == 0 && quota?.primary != nil) : window.label, window.displayPercent(showRemaining: showRemaining))
        } + [failure ?? ""]).joined(separator: ", "))
        setNeedsDisplay(NSRect(x: 116, y: 12, width: Self.panelWidth - 132, height: 38))
        setNeedsDisplay(NSRect(x: 12, y: 62, width: Self.panelWidth - 24, height: max(62, bounds.height - 62)))
    }

    private func animatePercents(to target: [Double], allowed: Bool) {
        animationTimer?.invalidate()
        animationTimer = nil
        guard allowed, window != nil, displayedPercents.count == target.count,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            displayedPercents = target
            return
        }
        let start = displayedPercents
        let began = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self, self.window != nil else { timer.invalidate(); return }
            let t = min(1, (ProcessInfo.processInfo.systemUptime - began) / 0.25)
            let eased = 1 - pow(1 - t, 3)
            self.displayedPercents = zip(start, target).map { $0 + ($1 - $0) * eased }
            // Only the fill moves. Keep account text and reset-date formatting
            // out of the 60 Hz animation path; normal updates still redraw them.
            for index in target.indices {
                self.setNeedsDisplay(NSRect(x: 23, y: 62 + CGFloat(index) * 92 + 37,
                                            width: Self.panelWidth - 46, height: 8))
            }
            if t >= 1 { timer.invalidate(); self.animationTimer = nil }
        }
        animationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        countdownTimer?.invalidate()
        countdownTimer = nil
        if window == nil {
            animationTimer?.invalidate()
            animationTimer = nil
            displayedPercents = quota?.windows.map { Double($0.displayPercent(showRemaining: showRemaining)) } ?? []
        } else if !intro && !checkingForUpdates && !offline && !missingExecutable && !showsFailureScreen {
            // One lightweight timer per visible menu, never per card or background window.
            let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.needsDisplay = true }
            countdownTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .eventTracking)
        }
    }

    static func resetCountdown(timestamp: Double?, now: Date = Date(), language: AppLanguage = L10n.language) -> String? {
        guard let timestamp, timestamp.isFinite else { return nil }
        let remaining = timestamp - now.timeIntervalSince1970
        guard remaining.isFinite, remaining > 0 else { return nil }
        let roundedMinutes = ceil(remaining / 60)
        guard roundedMinutes < Double(Int.max) else { return nil }
        let minutes = Int(roundedMinutes)
        let key = minutes >= 60 ? "%d시간 %d분 남음" : "%d분 남음"
        let format = L10n.translation(key, language: language)
        return minutes >= 60
            ? String(format: format, locale: language.locale, minutes / 60, minutes % 60)
            : String(format: format, locale: language.locale, minutes)
    }

    /// Intro state: `until` is the moment the tiny logo-only panel reverts.
    static func introVisible(until deadline: Date?, now: Date) -> Bool {
        guard let deadline else { return false }
        return now < deadline
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !intro && !checkingForUpdates && !offline && !missingExecutable && !showsFailureScreen else { return }
        if needsToDraw(NSRect(x: 0, y: 0, width: bounds.width, height: 58)), let headerIcon {
            let tintedIcon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
                headerIcon.draw(in: rect)
                NSColor.labelColor.setFill()
                rect.fill(using: .sourceIn)
                return true
            }
            tintedIcon.draw(in: NSRect(x: 16, y: 15, width: 16, height: 16),
                            from: .zero, operation: .sourceOver, fraction: 1,
                            respectFlipped: true, hints: nil)
        }
        text(provider.name, x: 38, y: 12, size: provider == .claude ? 13 : 16, weight: .bold, width: 88)
        text(L10n.text(showRemaining ? "남은 사용량" : "사용량"), x: 16, y: 35, size: 10, color: .secondaryLabelColor)
        let accountLabel = account?.email ?? (provider == .claude && quota != nil ? L10n.text("Claude 연결됨")
            : quota == nil && failure == nil ? L10n.text("계정 정보 확인 중") : L10n.text("계정 정보 없음"))
        text(accountLabel, x: Self.panelWidth - 148, y: 15, size: 10,
             color: .secondaryLabelColor, width: 132, height: 14, align: .right,
             lineBreak: .byTruncatingMiddle)
        let planName = provider == .codex ? account?.codexPlanDisplayName : account?.planType?.capitalized
        text(planName ?? "—", x: 116, y: 32, size: 10,
             weight: .medium, color: .secondaryLabelColor, width: Self.panelWidth - 132, height: 14, align: .right)

        let windows = quota?.windows ?? []
        if windows.isEmpty {
            let message = failure ?? (quota == nil ? L10n.text("사용량을 확인하고 있어요.")
                : provider == .claude ? L10n.text("Claude Desktop에서 사용량 비율을 제공하지 않습니다.")
                : L10n.text("현재 계정에서 제공되는 한도 정보가 없습니다."))
            text(message, x: 16, y: 70, size: 11, color: .secondaryLabelColor, width: Self.panelWidth - 32, height: 42)
        } else {
            for (index, window) in windows.enumerated() {
                card(window, title: provider == .codex ? window.displayLabel(planType: account?.planType,
                     isPrimary: index == 0 && quota?.primary != nil) : window.label, y: 62 + CGFloat(index) * 92,
                     displayedPercent: displayedPercents.indices.contains(index) ? displayedPercents[index] : nil)
            }
        }
    }

    static func panelHeight(quota: Quota?, intro: Bool) -> CGFloat {
        if intro { return 250 }
        let count = quota?.windows.count ?? 0
        // The activity section supplies its own top inset; avoid doubling that gap.
        return count == 0 ? 124 : 58 + CGFloat(count) * 92
    }

    // Preserve a single line for localized status labels between the title and percentage.
    static let cardStatusTextFrame = NSRect(x: panelWidth - 149, y: 14, width: 72, height: 16)

    private func card(_ window: QuotaWindow?, title: String, y: CGFloat, displayedPercent: Double?) {
        let rect = NSRect(x: 12, y: y, width: Self.panelWidth - 24, height: 84)
        guard needsToDraw(rect) else { return }
        NSColor.labelColor.withAlphaComponent(0.025).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).fill()
        NSColor.labelColor.withAlphaComponent(0.07).setStroke()
        let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 13.5, yRadius: 13.5)
        border.lineWidth = 1
        border.stroke()
        let stale = failure != nil
        let remaining = window?.displayPercent(showRemaining: showRemaining)
        let tint: NSColor = stale || remaining == nil ? .secondaryLabelColor : .labelColor
        text(title, x: 24, y: y + 11, size: 12, weight: .semibold, width: 100)
        let statusFrame = Self.cardStatusTextFrame.offsetBy(dx: 0, dy: y)
        text(stale ? L10n.text("이전 조회") : L10n.text(showRemaining ? "남음" : "사용됨"),
             x: statusFrame.minX, y: statusFrame.minY, size: 10, color: .secondaryLabelColor,
             width: statusFrame.width, height: statusFrame.height, align: .right,
             lineBreak: .byTruncatingTail)
        text(remaining.map { "\($0)%" } ?? "--%", x: Self.panelWidth - 72, y: y + 10, size: 15, weight: .medium,
             color: tint, width: 48, align: .right, numeric: true)
        let track = NSRect(x: 24, y: y + 38, width: Self.panelWidth - 48, height: 6)
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: track, xRadius: 4.5, yRadius: 4.5).fill()
        if let remaining = displayedPercent, remaining > 0 {
            let fill = NSRect(x: track.minX, y: track.minY,
                              width: track.width * CGFloat(remaining) / 100, height: track.height)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: track, xRadius: 4.5, yRadius: 4.5).addClip()
            tint.setFill()
            NSBezierPath(roundedRect: fill, xRadius: 4.5, yRadius: 4.5).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        guard needsToDraw(NSRect(x: 24, y: y + 57, width: Self.panelWidth - 48, height: 18)) else { return }
        let reset = window?.resetsAt.map { timestamp -> String in
            let date = Date(timeIntervalSince1970: timestamp)
            let day = Calendar.current.isDateInToday(date) ? L10n.text("오늘") : date.formatted(.dateTime.month().day().locale(L10n.locale))
            let time = date.formatted(.dateTime.hour().minute().locale(L10n.locale))
            return L10n.text("%@ 초기화", "\(day) \(time)")
        } ?? window?.resetDescription.map { L10n.text("초기화: %@", $0) } ?? L10n.text("한도 정보 대기 중")
        let countdown = Self.resetCountdown(timestamp: window?.resetsAt)
        let countdownWidth = countdown.map {
            ceil(($0 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 9)]).width)
        } ?? 0
        let footerWidth = Self.panelWidth - 48
        let reservedWidth = countdown == nil ? 0 : min(countdownWidth, footerWidth / 2) + 8
        text(reset, x: 24, y: y + 57, size: 10, color: .secondaryLabelColor,
             width: footerWidth - reservedWidth, height: 18, lineBreak: .byTruncatingTail)
        if let countdown {
            text(countdown, x: 24 + footerWidth - reservedWidth + 8, y: y + 57, size: 9,
                 color: .tertiaryLabelColor, width: reservedWidth - 8, height: 18, align: .right,
                 lineBreak: .byTruncatingTail)
        }
    }

    private func text(_ value: String, x: CGFloat, y: CGFloat, size: CGFloat,
                      weight: NSFont.Weight = .regular, color: NSColor = .labelColor,
                      width: CGFloat = 190, height: CGFloat = 32, align: NSTextAlignment = .left,
                      numeric: Bool = false, lineBreak: NSLineBreakMode = .byWordWrapping) {
        let rect = NSRect(x: x, y: y, width: width, height: height)
        guard needsToDraw(rect) else { return }
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = lineBreak
        (value as NSString).draw(in: rect, withAttributes: [
            .font: numeric ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                : NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color, .paragraphStyle: style
        ])
    }
}

/// API-key mode only receives task status. It never consumes the ChatGPT quota or account.
final class CodexAPIKeyMenuView: NSView {
    let language = L10n.language
    private let openUsage: (URL) -> Void
    private let usageButton = NSButton(frame: .zero)
    private let badge = NSAttributedString(string: L10n.text("API 키"), attributes: [
        .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.labelColor
    ])
    private var status = NSAttributedString(string: "")
    private var showsTaskDivider = false
    override var isFlipped: Bool { true }

    init(openUsage: @escaping (URL) -> Void = { _ = NSWorkspace.shared.open($0) }) {
        self.openUsage = openUsage
        super.init(frame: NSRect(x: 0, y: 0, width: QuotaMenuView.panelWidth, height: 58))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        let link = L10n.text("API 사용량 보기")
        usageButton.isBordered = false
        usageButton.attributedTitle = NSAttributedString(string: link, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.linkColor
        ])
        usageButton.image = NSImage(systemSymbolName: "arrow.up.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        usageButton.imagePosition = .imageTrailing
        usageButton.contentTintColor = .linkColor
        usageButton.setAccessibilityRole(.link)
        usageButton.setAccessibilityLabel(link)
        usageButton.target = self
        usageButton.action = #selector(showUsage)
        usageButton.sizeToFit()
        let width = ceil(usageButton.frame.width) + 8
        usageButton.frame = NSRect(x: bounds.width - 12 - width, y: 35, width: width, height: 23)
        usageButton.autoresizingMask = [.minXMargin]
        addSubview(usageButton)
        update(runningCount: nil, incompatible: false)
    }

    required init?(coder: NSCoder) { nil }

    func update(runningCount: Int?, incompatible: Bool, hasActivities: Bool = false) {
        let label: String
        if incompatible {
            label = L10n.text("작업 감지 미지원")
        } else if let runningCount {
            label = runningCount > 0 ? L10n.text("작업 %d개 진행 중", runningCount) : L10n.text("작업 대기 중")
        } else {
            label = L10n.text("작업 확인 중")
        }
        guard status.string != label || showsTaskDivider != hasActivities else { return }
        showsTaskDivider = hasActivities
        status = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor
        ])
        setAccessibilityLabel("Codex, \(badge.string), \(label)")

        // Keep the full hit area clear of long localized counts.
        let contentHeight: CGFloat = 16 + ceil(status.size().width) + 4 > usageButton.frame.minX ? 80 : 58
        let height = contentHeight + (hasActivities ? 6 : 0)
        if bounds.height != height {
            setFrameSize(NSSize(width: bounds.width, height: height))
            usageButton.setFrameOrigin(NSPoint(x: usageButton.frame.minX, y: contentHeight - usageButton.frame.height))
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        CodexStatusIcon.image(size: 16, offline: false)?.draw(
            in: NSRect(x: 16, y: 15, width: 16, height: 16), from: .zero,
            operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        ("Codex" as NSString).draw(at: NSPoint(x: 39, y: 13), withAttributes: [
            .font: NSFont.systemFont(ofSize: 16, weight: .bold), .foregroundColor: NSColor.labelColor
        ])
        let width = ceil(badge.size().width) + 18
        let pill = NSRect(x: bounds.width - 16 - width, y: 13, width: width, height: 21)
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 10.5, yRadius: 10.5).fill()
        badge.draw(at: NSPoint(x: pill.minX + 9, y: floor(pill.midY - badge.size().height / 2)))
        status.draw(at: NSPoint(x: 16, y: floor(46.5 - status.size().height / 2)))
        if showsTaskDivider {
            NSColor.separatorColor.setFill()
            NSRect(x: 14, y: bounds.maxY - 1, width: bounds.width - 28, height: 1 / (window?.backingScaleFactor ?? 2)).fill()
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(usageButton.frame, cursor: .pointingHand)
    }

    @objc private func showUsage() {
        enclosingMenuItem?.menu?.cancelTracking()
        openUsage(URL(string: "https://platform.openai.com/analytics/usage")!)
    }
}
