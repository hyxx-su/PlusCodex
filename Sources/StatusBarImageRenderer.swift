import AppKit

/// Owns only the current menu-bar presentation's bitmap frames. Task state and
/// animation timing stay in the provider controllers.
final class StatusBarImageRenderer {
    private let provider: AIProvider
    private var title = NSAttributedString(string: "")
    private var unavailable = false
    private var hasColorGlyph = false
    private var preparationUnavailable = false
    private var appearanceKey: String?
    private var scale = 0
    private var canvas: NSSize?
    private var iconOrigin = NSPoint.zero
    private var titleOrigin = NSPoint.zero
    // Keep one full-width template. Only the leading icon changes on each tick.
    private var surface: NSImage?
    private var planes: [NSBitmapImageRep] = []
    private var frames: [Int: [NSBitmapImageRep]] = [:]
    private var displayedFrame: Int?
    private var iconRedrawRect = NSRect.zero
    private(set) var bitmapBytes = 0
    var cachedFrameCount: Int { frames.count }

    init(provider: AIProvider) { self.provider = provider }

    func configure(title: NSAttributedString, unavailable: Bool) {
        guard !self.title.isEqual(to: title) || self.unavailable != unavailable else { return }
        self.title = title
        self.unavailable = unavailable
        hasColorGlyph = title.string.unicodeScalars.contains {
            $0.properties.isEmojiPresentation || $0.value == 0xFE0F
        }
        reset()
    }

    func reset() {
        frames.removeAll()
        surface = nil
        planes.removeAll()
        displayedFrame = nil
        iconRedrawRect = .zero
        canvas = nil
        appearanceKey = nil
        bitmapBytes = 0
        preparationUnavailable = false
    }

    func display(on button: NSStatusBarButton, frame: Int?) {
        // Color emoji cannot be represented faithfully by a monochrome template.
        guard let frame, !unavailable, title.length > 0, !hasColorGlyph else {
            reset()
            showNative(on: button, frame: frame)
            return
        }
        let appearance = button.effectiveAppearance
        let key = appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua,
            .accessibilityHighContrastAqua, .darkAqua, .aqua])?.rawValue ?? appearance.name.rawValue
        let currentScale = max(1, Int(ceil(button.window?.backingScaleFactor ?? 2)))
        if appearanceKey != key || scale != currentScale {
            reset()
            appearanceKey = key
            scale = currentScale
        }
        let index = ((frame % CodexStatusIcon.spinFrameCount) + CodexStatusIcon.spinFrameCount)
            % CodexStatusIcon.spinFrameCount
        if frames[index] == nil && !preparationUnavailable {
            appearance.performAsCurrentDrawingAppearance {
                if canvas == nil { prepareGeometry(on: button) }
                if !prepareFrame(index) { preparationUnavailable = true }
            }
        }
        guard !preparationUnavailable, let surface, let tiles = frames[index] else {
            showNative(on: button, frame: frame)
            return
        }
        if displayedFrame == index && button.image === surface { return }
        for (tile, plane) in zip(tiles, planes) {
            guard let source = tile.bitmapData, let destination = plane.bitmapData,
                  tile.pixelsHigh == plane.pixelsHigh, tile.pixelsWide <= plane.pixelsWide,
                  tile.bitsPerPixel == 32, plane.bitsPerPixel == 32 else {
                preparationUnavailable = true
                showNative(on: button, frame: frame)
                return
            }
            // Bitmap rows may have different trailing padding at 1x and 2x.
            let width = tile.pixelsWide * 4
            for row in 0..<tile.pixelsHigh {
                memcpy(destination + row * plane.bytesPerRow, source + row * tile.bytesPerRow, width)
            }
        }
        displayedFrame = index
        surface.recache()
        if button.image !== surface {
            button.image = surface
            if let imageBounds = button.cell?.imageRect(forBounds: button.bounds),
               let tile = tiles.first, imageBounds.size == surface.size {
                iconRedrawRect = NSRect(origin: imageBounds.origin, size: tile.size)
                    .insetBy(dx: -1, dy: 0).intersection(button.bounds)
            }
        } else if !iconRedrawRect.isEmpty {
            button.setNeedsDisplay(iconRedrawRect)
        } else {
            button.needsDisplay = true
        }
    }

    private func showNative(on button: NSStatusBarButton, frame: Int?) {
        let image = frame != nil && !unavailable
            ? CodexStatusIcon.spinningImage(size: 18, frame: frame!, provider: provider)
            : CodexStatusIcon.image(size: 18, offline: unavailable, provider: provider)
        if button.image !== image { button.image = image }
        let position: NSControl.ImagePosition = title.length == 0 ? .imageOnly : .imageLeading
        if button.imagePosition != position { button.imagePosition = position }
        if !button.attributedTitle.isEqual(to: title) { button.attributedTitle = title }
    }

    private func prepareGeometry(on button: NSStatusBarButton) {
        showNative(on: button, frame: 0)
        guard let cell = button.cell else { return }
        let originalBounds = button.bounds
        let originalIcon = cell.imageRect(forBounds: originalBounds)
        let originalTitle = cell.titleRect(forBounds: originalBounds)
        // Measure AppKit's native padding rather than baking in an OS-specific
        // gap. Both temporary assignments complete before the next screen draw.
        button.attributedTitle = NSAttributedString(string: "")
        button.imagePosition = .imageOnly
        button.image = NSImage(size: originalBounds.size)
        let padding = button.bounds.width - originalBounds.width
        let width = originalBounds.width - padding
        let height = originalBounds.height
        let scales = Set([1, scale])
        let estimatedBytes = width * height * 4 * CGFloat(scales.reduce(0) { $0 + $1 * $1 })
            * CGFloat(CodexStatusIcon.spinFrameCount)
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              estimatedBytes <= 8 * 1024 * 1024 else { return }
        canvas = NSSize(width: ceil(width), height: ceil(height))
        iconOrigin = NSPoint(x: originalIcon.minX - padding / 2,
                             y: button.isFlipped ? height - originalIcon.maxY : originalIcon.minY)
        titleOrigin = NSPoint(x: originalTitle.minX - padding / 2, y: (height - title.size().height) / 2)
    }

    private func prepareFrame(_ frame: Int) -> Bool {
        guard let canvas,
              let icon = CodexStatusIcon.spinningImage(size: 18, frame: frame, provider: provider) else { return false }
        let width = min(canvas.width, ceil(iconOrigin.x + 19))
        guard width > 0 else { return false }
        let monochromeTitle = NSMutableAttributedString(attributedString: title)
        monochromeTitle.addAttribute(.foregroundColor, value: NSColor.black,
                                     range: NSRange(location: 0, length: title.length))
        func raster(width: CGFloat, includeIcon: Bool) -> [NSBitmapImageRep]? {
            var result: [NSBitmapImageRep] = []
            for factor in Set([1, scale]).sorted() {
                guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                    pixelsWide: Int(width) * factor, pixelsHigh: Int(canvas.height) * factor,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                    let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
                rep.size = NSSize(width: width, height: canvas.height)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                let transform = NSAffineTransform()
                transform.scale(by: CGFloat(factor))
                transform.concat()
                if includeIcon {
                    icon.draw(in: NSRect(origin: iconOrigin, size: NSSize(width: 18, height: 18)))
                }
                if titleOrigin.x < width { monochromeTitle.draw(at: titleOrigin) }
                NSGraphicsContext.restoreGraphicsState()
                result.append(rep)
            }
            return result
        }
        if surface == nil {
            guard let pixels = raster(width: canvas.width, includeIcon: false) else { return false }
            let image = NSImage(size: canvas)
            image.addRepresentations(pixels)
            image.isTemplate = true
            planes = pixels
            surface = image
            bitmapBytes = pixels.reduce(0) { $0 + $1.bytesPerRow * $1.pixelsHigh }
        }
        guard let tiles = raster(width: width, includeIcon: true), tiles.count == planes.count else { return false }
        let bytes = tiles.reduce(0) { $0 + $1.bytesPerRow * $1.pixelsHigh }
        guard bitmapBytes + bytes <= 8 * 1024 * 1024 else { return false }
        frames[frame] = tiles
        bitmapBytes += bytes
        return true
    }
}
