import AppKit
import QuartzCore

/// Read-only Release probe for the width, appearance and document revision
/// held fixed by the scroll benchmark. TextKit still owns layout and editing.
@MainActor
final class TextKitFragmentPrototype: NSView {
    private struct Surface {
        let layer: CALayer
        let bounds: CGRect
        let bytes: Int
    }

    private let documentLayer = CALayer()
    private weak var nativeClip: NSClipView?
    private var clipWasLayerBacked = false
    private var surfaces: [Int: Surface] = [:]
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private(set) var reuseCount = 0
    private(set) var renderCount = 0
    private(set) var peakBytes = 0
    private(set) var badFrames = 0

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func attach(to scroll: NSScrollView, background: NSColor) {
        let clip = scroll.contentView
        frame = clip.frame
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = background.cgColor
        documentLayer.anchorPoint = .zero
        documentLayer.bounds = CGRect(origin: .zero, size: clip.bounds.size)
        layer?.addSublayer(documentLayer)
        scroll.addSubview(self, positioned: .above, relativeTo: clip)
        nativeClip = clip
        clipWasLayerBacked = clip.wantsLayer
        clip.wantsLayer = true
    }

    func detach() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        nativeClip?.layer?.isHidden = false
        nativeClip?.wantsLayer = clipWasLayerBacked
        nativeClip = nil
        removeFromSuperview()
        for surface in surfaces.values { surface.layer.removeFromSuperlayer() }
        surfaces.removeAll()
        CATransaction.commit()
    }

    func drawViewport(of editor: MarkdownTextView, clip: NSClipView) {
        guard let manager = editor.textLayoutManager, let storage = manager.textContentManager else {
            badFrames += 1
            return
        }
        manager.textViewportLayoutController.layoutViewport()
        guard let range = manager.textViewportLayoutController.viewportRange else {
            badFrames += 1
            return
        }

        let origin = editor.textContainerOrigin
        let visible = clip.bounds
        let scale = window?.backingScaleFactor ?? 1
        let documentStart = storage.documentRange.location
        var next: [Int: Surface] = [:]
        var renderedBytes = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if frame != clip.frame { frame = clip.frame }
        documentLayer.position = CGPoint(x: -visible.minX, y: visible.maxY)
        clip.layer?.isHidden = true

        manager.enumerateTextLayoutFragments(from: range.location, options: []) { fragment in
            let location = fragment.rangeInElement.location
            guard location.compare(range.endLocation) == .orderedAscending else { return false }
            let fragmentOrigin = CGPoint(x: origin.x + fragment.layoutFragmentFrame.minX,
                                         y: origin.y + fragment.layoutFragmentFrame.minY)
            let box = fragment.renderingSurfaceBounds.offsetBy(dx: fragmentOrigin.x, dy: fragmentOrigin.y)
            guard box.intersects(visible), !box.isEmpty, !box.isInfinite else { return true }
            let bounds = pixelAligned(box, scale: scale)
            let key = storage.offset(from: documentStart, to: location)
            let surface: Surface
            if let cached = surfaces[key], cached.bounds == bounds {
                surface = cached
                reuseCount += 1
            } else {
                if let cached = surfaces[key] { cached.layer.removeFromSuperlayer() }
                guard let built = render(fragment, at: fragmentOrigin, bounds: bounds, scale: scale) else {
                    badFrames += 1
                    return true
                }
                surface = built
                built.layer.frame = CGRect(x: bounds.minX, y: -bounds.maxY, width: bounds.width, height: bounds.height)
                documentLayer.addSublayer(built.layer)
                renderCount += 1
            }
            renderedBytes += surface.bytes
            next[key] = surface
            return true
        }

        for (key, surface) in surfaces where next[key] == nil {
            surface.layer.removeFromSuperlayer()
        }
        if next.isEmpty { badFrames += 1 }
        surfaces = next
        peakBytes = max(peakBytes, renderedBytes)
    }

    private func pixelAligned(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let x = floor(rect.minX * scale)
        let y = floor(rect.minY * scale)
        return CGRect(x: x / scale, y: y / scale,
                      width: (ceil(rect.maxX * scale) - x) / scale,
                      height: (ceil(rect.maxY * scale) - y) / scale)
    }

    private func render(_ fragment: NSTextLayoutFragment, at point: CGPoint,
                        bounds: CGRect, scale: CGFloat) -> Surface? {
        let width = Int((bounds.width * scale).rounded())
        let height = Int((bounds.height * scale).rounded())
        guard let context = bitmapContext(width: width, height: height) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        fragment.draw(at: point, in: context)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { return nil }
        let surface = CALayer()
        surface.contents = image
        surface.contentsScale = scale
        return Surface(layer: surface, bounds: bounds, bytes: image.bytesPerRow * image.height)
    }

    private func bitmapContext(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, width <= 8192, height <= 8192 else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Capture the native editor only after timing, for a bounded visual comparison.
    func visualDifference(from editor: MarkdownTextView, clip: NSClipView, export: URL?) -> Double? {
        let visible = clip.bounds
        let scale = window?.backingScaleFactor ?? 1
        guard let baseline = editor.bitmapImageRepForCachingDisplay(in: visible) else { return nil }
        editor.cacheDisplay(in: visible, to: baseline)
        guard let original = baseline.cgImage, let layer else { return nil }
        let width = original.width
        let height = original.height
        guard let expected = bitmapContext(width: width, height: height),
              let actual = bitmapContext(width: width, height: height),
              let expectedBytes = expected.data?.assumingMemoryBound(to: UInt8.self),
              let actualBytes = actual.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        expected.draw(original, in: CGRect(x: 0, y: 0, width: width, height: height))
        actual.scaleBy(x: scale, y: scale)
        layer.render(in: actual)
        if let export {
            for (name, context) in [("native", expected), ("fragments", actual)] {
                if let image = context.makeImage(),
                   let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                    try? png.write(to: export.appendingPathComponent("\(name)-\(Int(visible.minY)).png"))
                }
            }
        }
        var changed = 0
        for row in 0..<height {
            let expectedRow = expectedBytes + row * expected.bytesPerRow
            let actualRow = actualBytes + row * actual.bytesPerRow
            for x in stride(from: 0, to: width * 4, by: 4) {
                if abs(Int(expectedRow[x]) - Int(actualRow[x])) > 16 ||
                    abs(Int(expectedRow[x + 1]) - Int(actualRow[x + 1])) > 16 ||
                    abs(Int(expectedRow[x + 2]) - Int(actualRow[x + 2])) > 16 {
                    changed += 1
                }
            }
        }
        return Double(changed) / Double(width * height)
    }
}
