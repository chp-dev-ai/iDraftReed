import AppKit
import QuartzCore

/// Lightweight GPU-backed tile snapshot overlay used exclusively during fast
/// vertical scrollbar knob scrubbing. Editing, IME, selection, and normal
/// trackpad/wheel scrolling remain 100% native TextKit 2.
@MainActor
final class ScrollTileOverlay: NSView {
    private static let tileHeight: CGFloat = 256
    private static let maxCacheBytes = 12 * 1024 * 1024
    private static let minimumCaptureInterval: TimeInterval = 0.25

    private struct TileEntry {
        let index: Int
        let rect: NSRect
        let image: CGImage
        let bytes: Int
        var lastUsed: UInt64
    }

    private var tiles: [Int: TileEntry] = [:]
    private var tileLayers: [Int: CALayer] = [:]
    private var totalBytes = 0
    private var useCounter: UInt64 = 0
    private var cachedWidth: CGFloat = 0
    private var cachedDocumentHeight: CGFloat = 0
    private var cachedBackgroundColor: CGColor?
    private var lastCaptureTime: TimeInterval = 0
    private(set) var isOverlayActive = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ScrollTileOverlay is created programmatically.") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func invalidateAll() {
        hide()
        tiles.removeAll()
        for sublayer in tileLayers.values {
            sublayer.contents = nil
            sublayer.removeFromSuperlayer()
        }
        tileLayers.removeAll()
        totalBytes = 0
        cachedWidth = 0
        cachedDocumentHeight = 0
        lastCaptureTime = 0
    }

    func captureVisibleTiles(of editor: MarkdownTextView, in scrollView: NSScrollView) {
        guard editor.window != nil, !editor.hasMarkedText(),
              scrollView.magnification == 1 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastCaptureTime < Self.minimumCaptureInterval { return }
        let visible = scrollView.contentView.bounds
        let docBounds = editor.bounds
        guard visible.width > 0, visible.height > 0, docBounds.width > 0, docBounds.height > 0 else { return }

        let bgColor = editor.editorTheme.background.cgColor
        if abs(cachedWidth - docBounds.width) > 0.5 || abs(cachedDocumentHeight - docBounds.height) > 1.0 {
            invalidateAll()
            cachedWidth = docBounds.width
            cachedDocumentHeight = docBounds.height
        }
        cachedBackgroundColor = bgColor

        let firstTile = max(0, Int(floor(visible.minY / Self.tileHeight)))
        let lastTile = max(firstTile, Int(floor(max(0, visible.maxY - 1) / Self.tileHeight)))
        var capturedAny = false
        for index in firstTile...lastTile {
            if var existing = tiles[index] {
                useCounter += 1
                existing.lastUsed = useCounter
                tiles[index] = existing
                continue
            }
            let minY = CGFloat(index) * Self.tileHeight
            let height = min(Self.tileHeight, docBounds.height - minY)
            guard height > 1 else { continue }
            let tileRect = NSRect(x: 0, y: minY, width: docBounds.width, height: height)
            // Only capture tiles completely inside the already-visible viewport so we never cache blank offscreen regions.
            guard tileRect.minY >= visible.minY - 1, tileRect.maxY <= visible.maxY + 1 else { continue }
            if let image = rasterizeTile(of: editor, rect: tileRect) {
                storeTile(index: index, rect: tileRect, image: image)
                capturedAny = true
            }
        }
        if capturedAny {
            lastCaptureTime = now
        }
    }

    func hasCoverage(for originY: CGFloat, viewportHeight: CGFloat, documentWidth: CGFloat, documentHeight: CGFloat) -> Bool {
        guard viewportHeight > 0, documentHeight > 0,
              abs(cachedWidth - documentWidth) <= 0.5,
              abs(cachedDocumentHeight - documentHeight) <= 1.0 else { return false }
        let clampedY = max(0, min(originY, max(0, documentHeight - viewportHeight)))
        let firstTile = max(0, Int(floor(clampedY / Self.tileHeight)))
        let lastTile = max(firstTile, Int(floor(max(0, clampedY + viewportHeight - 1) / Self.tileHeight)))
        for index in firstTile...lastTile {
            if tiles[index] == nil { return false }
        }
        return true
    }

    func show(at originY: CGFloat, in scrollView: NSScrollView) {
        guard let hostView = scrollView.superview else { return }
        let targetFrame = scrollView.convert(scrollView.contentView.frame, to: hostView)
        if superview !== hostView {
            hostView.addSubview(self, positioned: .above, relativeTo: scrollView)
        }
        if frame != targetFrame {
            frame = targetFrame
        }
        let clipFrame = scrollView.contentView.frame
        let clampedY = max(0, min(originY, max(0, cachedDocumentHeight - clipFrame.height)))
        let firstTile = max(0, Int(floor(clampedY / Self.tileHeight)))
        let lastTile = max(firstTile, Int(floor(max(0, clampedY + clipFrame.height - 1) / Self.tileHeight)))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let rootLayer = layer {
            rootLayer.masksToBounds = true
            if let bgColor = cachedBackgroundColor {
                rootLayer.backgroundColor = bgColor
            }
        }
        let needed = Set(firstTile...lastTile)
        for (index, sublayer) in tileLayers where !needed.contains(index) {
            sublayer.isHidden = true
        }
        for index in firstTile...lastTile {
            guard var entry = tiles[index] else { continue }
            useCounter += 1
            entry.lastUsed = useCounter
            tiles[index] = entry
            let sublayer: CALayer
            if let existing = tileLayers[index] {
                sublayer = existing
            } else {
                let created = CALayer()
                created.contentsGravity = .resize
                tileLayers[index] = created
                sublayer = created
            }
            if sublayer.superlayer !== layer { layer?.addSublayer(sublayer) }
            // The backing layer already uses the flipped view's coordinates.
            sublayer.frame = entry.rect.offsetBy(dx: 0, dy: -clampedY)
            sublayer.contents = entry.image
            sublayer.isHidden = false
        }
        if isHidden { isHidden = false }
        isOverlayActive = true
        CATransaction.commit()
    }

    func hide() {
        guard isOverlayActive || !isHidden || superview != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isHidden = true
        isOverlayActive = false
        CATransaction.commit()
        if superview != nil {
            removeFromSuperview()
        }
    }

    private func rasterizeTile(of editor: MarkdownTextView, rect: NSRect) -> CGImage? {
        autoreleasepool {
            let pixelWidth = max(1, Int(rect.width.rounded()))
            let pixelHeight = max(1, Int(rect.height.rounded()))
            guard pixelWidth <= 4_096, pixelHeight <= 4_096 else { return nil }
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelWidth,
                pixelsHigh: pixelHeight,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .calibratedRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { return nil }
            rep.size = rect.size
            editor.cacheDisplay(in: rect, to: rep)
            return rep.cgImage
        }
    }

    private func storeTile(index: Int, rect: NSRect, image: CGImage) {
        let bytes = image.bytesPerRow * image.height
        if let old = tiles.removeValue(forKey: index) {
            totalBytes = max(0, totalBytes - old.bytes)
        }
        useCounter += 1
        tiles[index] = TileEntry(index: index, rect: rect, image: image, bytes: bytes, lastUsed: useCounter)
        totalBytes += bytes
        evictIfNeeded(keeping: index)
    }

    private func evictIfNeeded(keeping protectedIndex: Int) {
        while totalBytes > Self.maxCacheBytes, tiles.count > 1 {
            guard let victim = tiles.values
                .filter({ $0.index != protectedIndex })
                .min(by: { $0.lastUsed < $1.lastUsed }) else { break }
            tiles.removeValue(forKey: victim.index)
            totalBytes = max(0, totalBytes - victim.bytes)
            if let sublayer = tileLayers.removeValue(forKey: victim.index) {
                sublayer.contents = nil
                sublayer.removeFromSuperlayer()
            }
        }
    }
}
