import AppKit

@main struct QuotaLayoutChecks {
    static func main() throws {
        _ = NSApplication.shared
        let weekly = QuotaWindow(usedPercent: 30, windowDurationMins: 10080, resetsAt: nil)
        let short = QuotaWindow(usedPercent: 40, windowDurationMins: 300, resetsAt: nil)
        for plan in ["free", "plus", "pro", "pro_5x", "pro_20x", "prolite", "promax", "Pro 500"] {
            let account = CodexAccount(email: "test@example.com", planType: plan)
            let quota = Quota(primary: nil, secondary: weekly)
            let view = QuotaMenuView(quota: quota, account: account, updatedAt: nil, failure: nil)
            precondition(view.bounds.width == 280, "The compact menu must retain its width across quota changes")
            precondition(view.bounds.height == 150)
            precondition(quota.windows.map(\.label) == ["주간"])
            precondition(!(view.accessibilityLabel() ?? "").contains("5시간"))
            view.update(quota: Quota(primary: short, secondary: weekly), account: account, updatedAt: nil, failure: nil)
            let count = plan == "free" || plan == "plus" ? 2 : 1
            precondition(view.bounds.height == 58 + CGFloat(count) * 92)
            let lastCardBottom = CGFloat(62 + (count - 1) * 92 + 84)
            precondition(view.bounds.height - lastCardBottom == 4,
                         "Keep only a small trailing inset before the activity section")
            view.update(quota: Quota(primary: nil, secondary: nil), account: account, updatedAt: nil, failure: nil)
            precondition(view.bounds.height == 124)
            precondition(view.bounds.width == QuotaMenuView.panelWidth)
        }
        precondition(QuotaWindow(usedPercent: 1, windowDurationMins: 15, resetsAt: nil).label == "15분")
        let monthly = QuotaWindow(usedPercent: 40, windowDurationMins: 43200, resetsAt: 12345)
        precondition(monthly.displayLabel(planType: "free", isPrimary: true) == "1개월")
        for plan in ["pro", "pro_5x", "pro_20x", "pro-200"] {
            precondition(monthly.displayLabel(planType: plan, isPrimary: true) == "1개월",
                         "Never change the meaning of a server window to match a plan")
        }
        precondition(short.displayLabel(planType: "plus", isPrimary: true) == "5시간")
        precondition(weekly.displayLabel(planType: "free", isPrimary: false) == "주간")
        precondition(monthly.resetsAt == 12345 && monthly.remaining == 60)
        let cached = Quota(primary: short, secondary: weekly)
        let now = Date()
        let base = Date(timeIntervalSince1970: 1000)
        precondition(QuotaMenuView.resetCountdown(timestamp: nil, now: base) == nil)
        for timestamp in [Double.nan, Double.infinity, 999, 1000, Double.greatestFiniteMagnitude] {
            precondition(QuotaMenuView.resetCountdown(timestamp: timestamp, now: base) == nil)
        }
        precondition(QuotaMenuView.resetCountdown(timestamp: 1001, now: base, language: .korean) == "1분 남음")
        precondition(QuotaMenuView.resetCountdown(timestamp: 1061, now: base, language: .korean) == "2분 남음")
        precondition(QuotaMenuView.resetCountdown(timestamp: 5500, now: base, language: .korean) == "1시간 15분 남음")
        precondition(QuotaMenuView.resetCountdown(timestamp: 5500, now: base, language: .english) == "1h 15m left")
        for language in AppLanguage.allCases {
            let weeklyCountdown = QuotaMenuView.resetCountdown(timestamp: 1000 + 7 * 86400,
                now: base, language: language)!
            precondition((weeklyCountdown as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 9)
            ]).width <= (QuotaMenuView.panelWidth - 48) / 2,
                         "The weekly countdown must fit beside the reset timestamp")
        }
        precondition(QuotaMenuView.canShowPreviousUsage(cached, updatedAt: now.addingTimeInterval(-9 * 60), now: now))
        precondition(!QuotaMenuView.canShowPreviousUsage(cached, updatedAt: now.addingTimeInterval(-11 * 60), now: now))
        precondition(!QuotaMenuView.canShowPreviousUsage(cached, updatedAt: now.addingTimeInterval(60), now: now))
        precondition(!QuotaMenuView.canShowPreviousUsage(nil, updatedAt: now, now: now))
        let previous = QuotaMenuView(quota: cached, updatedAt: now.addingTimeInterval(-60),
                                     failure: "조회 시간 초과")
        precondition(!previous.showsFailureScreen && previous.bounds.height == 242)
        precondition(previous.subviews.allSatisfy { !($0 is QuotaLoadingView) })
        let expired = QuotaMenuView(quota: cached, updatedAt: now.addingTimeInterval(-11 * 60),
                                    failure: "조회 시간 초과")
        precondition(expired.showsFailureScreen)
        let claude = QuotaMenuView(quota: cached, updatedAt: now, failure: "조회 시간 초과", provider: .claude)
        precondition(!claude.showsFailureScreen && claude.bounds.height == 242,
                     "Recent Claude usage is retained during a transient lookup failure")
        let statusFrame = QuotaMenuView.cardStatusTextFrame
        precondition(statusFrame.minX > 124 && statusFrame.maxX == 203 && statusFrame.maxX < 208,
                     "Compact status labels must stay between the title and percentage")
        precondition(statusFrame.maxY < 38, "Status labels must not overlap the progress bar")
        let statusFont = NSFont.systemFont(ofSize: 10)
        for plan in ["prolite", "pro", "promax"] {
            let name = CodexAccount(email: nil, planType: plan).codexPlanDisplayName
            precondition((name as NSString).size(withAttributes: [.font: statusFont]).width
                <= QuotaMenuView.panelWidth - 132, "All numbered Pro tiers must fit the plan label")
        }
        let percentSize = ("100%" as NSString).size(withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        ])
        precondition(percentSize.width <= 48, "100% must fit without clipping in the compact card")
        for language in AppLanguage.allCases {
            for key in ["남음", "사용됨", "이전 조회"] {
                let label = L10n.translation(key, language: language) as NSString
                let size = label.size(withAttributes: [.font: statusFont])
                precondition(size.width <= statusFrame.width && size.height <= statusFrame.height,
                             "\(language.rawValue) \(label) must fit on one line without truncation")
            }
        }
        checkAPIKeyMenu()
        if CommandLine.arguments.contains("--render-card-localizations") {
            let countdownQuota = Quota(
                primary: QuotaWindow(usedPercent: 40, windowDurationMins: 300,
                    resetsAt: Date().addingTimeInterval(4500).timeIntervalSince1970),
                secondary: QuotaWindow(usedPercent: 30, windowDurationMins: 10080,
                    resetsAt: Date().addingTimeInterval(6 * 86400 + 19200).timeIntervalSince1970))
            try renderCardLocalizations(quota: countdownQuota)
        }
        print("PASS: missing windows, real limits on all plans, dynamic height, single-line localized status")
    }

    private static func checkAPIKeyMenu() {
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        for language in AppLanguage.allCases {
            var localizedArguments = arguments
            localizedArguments["appLanguage"] = language.rawValue
            defaults.setVolatileDomain(localizedArguments, forName: UserDefaults.argumentDomain)

            var opened: [URL] = []
            let view = CodexAPIKeyMenuView { opened.append($0) }
            let host = NSView(frame: view.bounds)
            host.addSubview(view)
            let link = view.subviews.compactMap { $0 as? NSButton }.first!
            precondition(link.accessibilityLabel() == L10n.text("API 사용량 보기"))
            precondition(link.accessibilityRole() == .link && link.isEnabled)
            precondition(link.attributedTitle.size().width + (link.image?.size.width ?? 0) <= link.bounds.width)
            let prefix = "Codex, " + L10n.text("API 키") + ", "
            precondition(view.accessibilityLabel() == prefix + L10n.text("작업 확인 중"))
            let cases: [(Int?, Bool, String)] = [
                (0, false, L10n.text("작업 대기 중")),
                (2, false, L10n.text("작업 %d개 진행 중", 2)),
                (2, true, L10n.text("작업 감지 미지원")),
                (nil, true, L10n.text("작업 감지 미지원")),
                (Int(Int32.max), false, L10n.text("작업 %d개 진행 중", Int(Int32.max))),
                (nil, false, L10n.text("작업 확인 중"))
            ]
            for (count, incompatible, label) in cases {
                view.update(runningCount: count, incompatible: incompatible)
                precondition(view.accessibilityLabel() == prefix + label)
                precondition(view.bounds.width == QuotaMenuView.panelWidth && view.bounds.contains(link.frame))
                let size = (label as NSString).size(withAttributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .semibold)
                ])
                precondition(16 + size.width <= link.frame.minX || 46.5 + size.height / 2 <= link.frame.minY,
                             "The full task status must stay clear of the clickable link")
            }
            let center = NSPoint(x: link.bounds.midX, y: link.bounds.midY)
            precondition(view.hitTest(link.convert(center, to: host)) === link)
            view.removeFromSuperview()
            let menu = NSMenu()
            menu.autoenablesItems = false
            let item = NSMenuItem()
            item.view = view
            menu.addItem(item)
            link.performClick(nil)
            precondition(opened.map(\.absoluteString) == ["https://platform.openai.com/analytics/usage"])
        }
    }

    private static func renderCardLocalizations(quota: Quota) throws {
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let appearance = NSApp.appearance
        defer {
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            NSApp.appearance = appearance
        }
        for language in AppLanguage.allCases {
            var localizedArguments = arguments
            localizedArguments["appLanguage"] = language.rawValue
            defaults.setVolatileDomain(localizedArguments, forName: UserDefaults.argumentDomain)
            for theme in [NSAppearance.Name.aqua, .darkAqua] {
                NSApp.appearance = NSAppearance(named: theme)
                for mode in ["remaining", "used", "cached"] {
                    let view = QuotaMenuView(quota: quota,
                        account: CodexAccount(email: "test@example.com", planType: "plus"),
                        updatedAt: Date(), failure: mode == "cached" ? "Lookup timed out" : nil,
                        showRemaining: mode != "used")
                    let window = NSWindow(contentRect: view.bounds, styleMask: .borderless,
                                          backing: .buffered, defer: false)
                    window.appearance = NSAppearance(named: theme)
                    window.contentView = view
                    view.layoutSubtreeIfNeeded()
                    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    let image = NSImage(size: view.bounds.size)
                    image.lockFocus()
                    NSColor(calibratedWhite: theme == .aqua ? 0.98 : 0.12, alpha: 1).setFill()
                    view.bounds.fill()
                    let content = NSImage(size: view.bounds.size)
                    content.addRepresentation(bitmap)
                    content.draw(in: view.bounds)
                    image.unlockFocus()
                    let opaque = NSBitmapImageRep(data: image.tiffRepresentation!)!
                    let path = "build/quota-layout-\(language.rawValue)-\(mode)-\(theme.rawValue).png"
                    try opaque.representation(using: .png, properties: [:])!
                        .write(to: URL(fileURLWithPath: path))
                }
            }
        }
    }
}
