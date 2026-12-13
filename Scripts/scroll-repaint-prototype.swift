import AppKit
import QuartzCore

/// Release probe only. TextKit still lays out the native viewport. The overlay
/// keeps intersecting strip images and asks AppKit to draw just the exposed edges.
@MainActor
final class ScrollRepaintPrototype: NSView {
    private struct Strip {
        let frame: CGRect
        let layer: CALayer
        let bytes: Int
    }

    private var strips: [Strip] = []
    private var previous = CGRect.null
    private weak var nativeClip: NSClipView?
    private var clipWasLayerBacked = false
    private(set) var paintedArea: CGFloat = 0
    private(set) var viewportArea: CGFloat = 0
    private(set) var peakStripBytes = 0
    private(set) var captureFailures = 0

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func attach(to scroll: NSScrollView) {
        let clip = scroll.contentView
        frame = clip.frame
        wantsLayer = true
        layer?.masksToBounds = true
        scroll.addSubview(self, positioned: .above, relativeTo: clip)
        nativeClip = clip
        clipWasLayerBacked = clip.wantsLayer
        clip.wantsLayer = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.layer?.isHidden = true
        CATransaction.commit()
    }

    func detach() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        nativeClip?.layer?.isHidden = false
        nativeClip?.wantsLayer = clipWasLayerBacked
        nativeClip = nil
        removeFromSuperview()
        for strip in strips { strip.layer.removeFromSuperlayer() }
        strips.removeAll()
        previous = .null
        CATransaction.commit()
    }

    func drawViewport(of editor: MarkdownTextView, clip: NSClipView) {
        let visible = clip.bounds
        viewportArea += visible.width * visible.height
        let overlap = previous.intersection(visible)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if frame != clip.frame { frame = clip.frame }

        let scale = window?.backingScaleFactor ?? 1
        let countBefore = captureFailures
        if overlap.isEmpty || visible.minX != previous.minX || visible.width != previous.width {
            for strip in strips { strip.layer.removeFromSuperlayer() }
            strips.removeAll()
            append(visible, editor: editor, scale: scale)
        } else {
            strips.removeAll { strip in
                guard !strip.frame.intersects(visible) else { return false }
                strip.layer.removeFromSuperlayer()
                return true
            }
            if visible.minY < overlap.minY {
                append(CGRect(x: visible.minX, y: visible.minY, width: visible.width,
                              height: overlap.minY - visible.minY), editor: editor, scale: scale)
            }
            if visible.maxY > overlap.maxY {
                append(CGRect(x: visible.minX, y: overlap.maxY, width: visible.width,
                              height: visible.maxY - overlap.maxY), editor: editor, scale: scale)
            }
        }
        for strip in strips {
            strip.layer.frame = CGRect(x: strip.frame.minX - visible.minX, y: visible.maxY - strip.frame.maxY,
                                       width: strip.frame.width, height: strip.frame.height)
        }
        previous = captureFailures == countBefore ? visible : .null
        clip.layer?.isHidden = captureFailures == countBefore
        isHidden = captureFailures != countBefore
        let bytes = strips.reduce(0) { $0 + $1.bytes }
        peakStripBytes = max(peakStripBytes, bytes)
    }

    private func append(_ rect: CGRect, editor: NSView, scale: CGFloat) {
        guard let image = capture(rect, from: editor, scale: scale) else {
            captureFailures += 1
            return
        }
        let strip = CALayer()
        strip.contents = image
        strip.contentsScale = scale
        strip.isOpaque = true
        layer?.addSublayer(strip)
        strips.append(Strip(frame: rect, layer: strip, bytes: image.bytesPerRow * image.height))
        paintedArea += rect.width * rect.height
    }

    private func capture(_ rect: CGRect, from view: NSView, scale: CGFloat) -> CGImage? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int((rect.width * scale).rounded()),
            pixelsHigh: Int((rect.height * scale).rounded()),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        bitmap.size = rect.size
        view.cacheDisplay(in: rect, to: bitmap)
        return bitmap.cgImage
    }

    func compare(to editor: MarkdownTextView, clip: NSClipView) -> Bool {
        let scale = window?.backingScaleFactor ?? 1
        guard let original = capture(clip.bounds, from: editor, scale: scale) else { return false }
        let width = original.width
        let height = original.height
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        func context() -> CGContext? {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: width * 4, space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let actual = context(), let expected = context(), let layer,
              let actualBytes = actual.data, let expectedBytes = expected.data else { return false }
        expected.draw(original, in: CGRect(x: 0, y: 0, width: width, height: height))
        actual.scaleBy(x: scale, y: scale)
        layer.render(in: actual)
        return memcmp(actualBytes, expectedBytes, width * height * 4) == 0
    }
}
