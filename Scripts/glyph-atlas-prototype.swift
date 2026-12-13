import AppKit
import CoreText
import Metal
import IOSurface

/// One fixed-scale editor and one immutable projection per verification process.
/// Only device and shader setup are independent of the document.
@MainActor
final class GlyphAtlasPrototype {
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Quad { float4 rect, uv, color; };
    struct Vertex { float4 position [[position]]; float2 uv; float4 color; };
    vertex Vertex quadVertex(uint id [[vertex_id]], uint index [[instance_id]],
                             constant Quad *quads [[buffer(0)]], constant float2 &size [[buffer(1)]]) {
        Quad q = quads[index];
        float2 t = float2(id & 1, id >> 1);
        float2 p = (q.rect.xy + t * q.rect.zw) / size;
        return {float4(p.x*2-1, 1-p.y*2, 0, 1), q.uv.xy + t*q.uv.zw, q.color};
    }
    fragment half4 ink(Vertex v [[stage_in]], texture2d<half> atlas [[texture(0)]]) {
        constexpr sampler pixel(coord::pixel, filter::nearest);
        half a = half(v.color.a) * atlas.sample(pixel, v.uv).r;
        return half4(half3(v.color.rgb)*a, a);
    }
    """

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private struct Quad {
        let rect, uv, color: SIMD4<Float>
    }
    private struct Glyph: Hashable {
        let font: NSFont
        let id: CGGlyph
    }
    private struct Tile {
        let offset: CGPoint
        let uv: SIMD4<Float>
    }
    private static let side = 2048
    private var masks: MTLTexture?
    private var bitmap: CGContext?
    private var penX = 2, penY = 0, shelf = 0
    private var tiles = [Glyph: Tile]()
    private var quads = [Quad]()
    struct Surface {
        let layer: CALayer
        let bytes: Int
    }
    private var rowImages = [Int: Surface]()
    private var commandBuffer: MTLCommandBuffer?
    private let profile = CGColorSpace(name: CGColorSpace.sRGB)!.copyPropertyList()!
    private var outputs: [(layer: CALayer, pixels: IOSurface)] = []
    private(set) var failures = 0
    private(set) var waitMS = 0.0
    private(set) var hits = 0
    private(set) var bodyCTLines = 0
    private(set) var cellFrames = 0
    private(set) var preflightSkips = 0
    private(set) var lateSkips = 0
    private(set) var body = 0
    private(set) var rows = 0
    private final class Batch {
        var ids: [CGGlyph] = []
        var positions: [CGPoint] = []
    }
    private var pending = [NSFont: Batch]()
    private(set) var submissions = 0
    private(set) var gpuMS = 0.0
    var unique: Int { tiles.count }

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory,
              let queue = device.makeCommandQueue() else { throw CocoaError(.featureUnsupported) }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "quadVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "ink")
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = .bgra8Unorm
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    // The graphics context and Metal texture share storage. Writes are append-only.
    private func begin(scale: CGFloat) -> Bool {
        quads.removeAll(keepingCapacity: true)
        if masks != nil { return true }
        let n = Self.side
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: n, height: n, mipmapped: false)
        spec.storageMode = .shared
        spec.usage = .shaderRead
        guard let data = device.makeBuffer(length: n * n, options: .storageModeShared),
              let texture = data.makeTexture(descriptor: spec, offset: 0, bytesPerRow: n),
              let context = CGContext(data: data.contents(), width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return false }
        data.contents().storeBytes(of: UInt8.max, as: UInt8.self)
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(gray: 1, alpha: 1)
        context.setAllowsFontSubpixelPositioning(false)
        bitmap = context
        masks = texture
        return true
    }

    private func tile(font: NSFont, glyph: CGGlyph, scale: CGFloat) -> Tile? {
        let key = Glyph(font: font, id: glyph)
        if let old = tiles[key] {
            hits += 1
            return old
        }
        var id = glyph
        let box = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &id, nil, 1)
        if box.isEmpty {
            let blank = Tile(offset: .zero, uv: .zero)
            tiles[key] = blank
            return blank
        }
        let ink = box.applying(CGAffineTransform(scaleX: scale, y: scale)).integral.insetBy(dx: -2, dy: -2)
        let w = Int(ink.width), h = Int(ink.height)
        if penX + w > Self.side {
            penY += shelf
            penX = 0
            shelf = 0
        }
        guard w <= Self.side, penY + h <= Self.side else { return nil }
        let point = CGPoint(x: (CGFloat(penX) - ink.minX) / scale,
                            y: (CGFloat(Self.side - penY) - ink.maxY) / scale)
        let batch = pending[font] ?? Batch()
        batch.ids.append(id)
        batch.positions.append(point)
        pending[font] = batch
        let result = Tile(offset: CGPoint(x: ink.minX, y: -ink.maxY),
                          uv: SIMD4(Float(penX), Float(penY), Float(w), Float(h)))
        tiles[key] = result
        penX += w
        shelf = max(shelf, h)
        return result
    }

    private func rgba(_ color: NSColor) -> SIMD4<Float> {
        let c = color.usingColorSpace(.sRGB) ?? .black
        return SIMD4(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), Float(c.alphaComponent))
    }

    private func supportedFont(_ attributes: NSDictionary) -> NSFont? {
        guard let font = attributes[NSAttributedString.Key.font] as? NSFont,
              !CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs),
              attributes[NSAttributedString.Key.backgroundColor] == nil,
              attributes[NSAttributedString.Key.underlineStyle] == nil,
              attributes[NSAttributedString.Key.strikethroughStyle] == nil,
              attributes[NSAttributedString.Key.attachment] == nil else { return nil }
        return font
    }

    private func supports(_ text: NSAttributedString) -> Bool {
        var index = 0
        while index < text.length {
            var range = NSRange()
            let attributes = text.attributes(at: index, effectiveRange: &range)
            guard supportedFont(attributes as NSDictionary) != nil else { return false }
            index = NSMaxRange(range)
        }
        return true
    }

    private struct PreparedRun {
        let run: CTRun
        let font: NSFont
        let color: SIMD4<Float>
        let origin: CGPoint
        let clip: CGRect?
    }

    private func prepare(_ run: CTRun, at origin: CGPoint, clip: CGRect?) -> PreparedRun? {
        let attributes = CTRunGetAttributes(run) as NSDictionary
        guard let font = supportedFont(attributes) else { return nil }
        let color = rgba(attributes[NSAttributedString.Key.foregroundColor] as? NSColor ?? .textColor)
        return PreparedRun(run: run, font: font, color: color, origin: origin, clip: clip)
    }

    private func append(_ line: CTLine, at origin: CGPoint, scale: CGFloat, clip: CGRect? = nil) -> Bool {
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            guard let prepared = prepare(run, at: origin, clip: clip) else {
                lateSkips += 1
                return false
            }
            guard append(prepared, scale: scale) else { return false }
        }
        return true
    }

    private func append(_ prepared: PreparedRun, scale: CGFloat) -> Bool {
        let run = prepared.run, font = prepared.font, color = prepared.color
        let origin = prepared.origin, clip = prepared.clip
        if color.w == 0 { return true }
        let count = CTRunGetGlyphCount(run)
        var ids = [CGGlyph](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(), &ids)
        CTRunGetPositions(run, CFRange(), &positions)
        for i in 0..<count {
            guard let tile = tile(font: font, glyph: ids[i], scale: scale) else { return false }
            if tile.uv.z == 0 { continue }
            let x = ((origin.x + positions[i].x) * scale).rounded() + tile.offset.x
            let y = ((origin.y - positions[i].y) * scale).rounded() + tile.offset.y
            var rect = SIMD4(Float(x), Float(y), tile.uv.z, tile.uv.w)
            var uv = tile.uv
            if let clip {
                let part = CGRect(x: x, y: y, width: CGFloat(uv.z), height: CGFloat(uv.w)).intersection(clip)
                if part.isEmpty { continue }
                rect = SIMD4(Float(part.minX), Float(part.minY), Float(part.width), Float(part.height))
                uv = SIMD4(uv.x + rect.x - Float(x), uv.y + rect.y - Float(y), rect.z, rect.w)
            }
            quads.append(Quad(rect: rect, uv: uv, color: color))
        }
        return true
    }

    func paragraph(_ fragment: NSTextLayoutFragment, local: CGRect, scale: CGFloat) -> Surface? {
        guard begin(scale: scale) else { return nil }
        for line in fragment.textLineFragments {
            let range = line.characterRange
            guard NSMaxRange(range) <= line.attributedString.length else { return nil }
            let text = line.attributedString.attributedSubstring(from: range)
            let baseline = CGPoint(x: line.typographicBounds.minX + line.glyphOrigin.x - local.minX,
                                   y: line.typographicBounds.minY + line.glyphOrigin.y - local.minY)
            bodyCTLines += 1
            guard append(CTLineCreateWithAttributedString(text), at: baseline, scale: scale) else { return nil }
        }
        guard !quads.isEmpty, let image = composite(size: local.size, scale: scale) else { return nil }
        body += 1
        return image
    }

    func row(_ cell: MarkdownWrappedTableRow.Cell, key: Int, size: CGSize, scale: CGFloat) -> Surface? {
        if let old = rowImages[key] { return old }
        guard !cell.atlasCached, let style = cell.atlasStyle else { return nil }
        let labels = cell.atlasLabels
        let preflight = RevisitedParagraphPrototype.direct
        // Reject the entire row before building even the first cell's CTFrame.
        if preflight && !labels.allSatisfy({ supports($0.0) }) {
            preflightSkips += 1
            return nil
        }
        guard begin(scale: scale) else { return nil }
        var prepared: [PreparedRun] = []
        let bounds = cell.cellSize()
        func fill(_ rect: CGRect, _ color: NSColor) {
            let r = rect.applying(CGAffineTransform(scaleX: scale, y: scale))
            quads.append(Quad(rect: SIMD4(Float(r.minX), Float(r.minY), Float(r.width), Float(r.height)),
                              uv: SIMD4(0.5, 0.5, 0, 0), color: rgba(color)))
        }
        if let header = style.header { fill(CGRect(origin: .zero, size: bounds), header) }
        for (text, rect) in labels where text.length > 0 {
            let height = rect.height + 64
            let path = CGPath(rect: CGRect(x: 0, y: 0, width: rect.width, height: height), transform: nil)
            cellFrames += 1
            let setter = CTFramesetterCreateWithAttributedString(text)
            let frame = CTFramesetterCreateFrame(setter, CFRange(), path, nil)
            let lines = CTFrameGetLines(frame) as! [CTLine]
            guard CTFrameGetVisibleStringRange(frame).length == text.length else { return nil }
            var origins = [CGPoint](repeating: .zero, count: lines.count)
            CTFrameGetLineOrigins(frame, CFRange(), &origins)
            let clip = rect.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
            for (i, line) in lines.enumerated() {
                let base = CGPoint(x: rect.minX + origins[i].x, y: rect.minY + height - origins[i].y)
                if preflight {
                    // Core Text can substitute a color font even for a regular input font.
                    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                        guard let item = prepare(run, at: base, clip: clip) else {
                            preflightSkips += 1
                            return nil
                        }
                        prepared.append(item)
                    }
                } else if !append(line, at: base, scale: scale, clip: clip) { return nil }
            }
        }
        for item in prepared {
            guard append(item, scale: scale) else { return nil }
        }
        for edge in style.edges {
            let x = min(bounds.width - 1, max(0, edge - 0.5))
            fill(CGRect(x: x, y: 0, width: 1, height: bounds.height), style.border)
        }
        if style.header != nil { fill(CGRect(x: 0, y: 0, width: bounds.width, height: 1), style.border) }
        fill(CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1), style.border)
        guard let image = composite(size: size, scale: scale) else { return nil }
        rowImages[key] = image
        rows += 1
        return image
    }

    private func composite(size: CGSize, scale: CGFloat) -> Surface? {
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard w > 0, h > 0, w <= 8192, h <= 8192, let masks else { return nil }
        guard let bitmap else { return nil }
        for (font, batch) in pending {
            CTFontDrawGlyphs(font, batch.ids, batch.positions, batch.ids.count, bitmap)
        }
        pending.removeAll(keepingCapacity: true)
        // Let the render server consume the exact BGRA allocation used by Metal.
        let properties: [IOSurfacePropertyKey: Any] = [
            .width: w, .height: h, .bytesPerElement: 4, .pixelFormat: UInt32(0x42475241)
        ]
        guard let pixels = IOSurface(properties: properties) else { return nil }
        IOSurfaceSetValue(pixels, kIOSurfaceColorSpace, profile)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .renderTarget
        guard let target = device.makeTexture(descriptor: desc, iosurface: pixels, plane: 0),
              let command = commandBuffer ?? queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.setRenderPipelineState(pipeline)
        var extent = SIMD2(Float(w), Float(h))
        encoder.setVertexBytes(&extent, length: MemoryLayout.size(ofValue: extent), index: 1)
        encoder.setFragmentTexture(masks, index: 0)
        quads.withUnsafeBytes { bytes in
            let step = MemoryLayout<Quad>.stride
            let batch = 4096 / step
            for start in Swift.stride(from: 0, to: quads.count, by: batch) {
                let count = min(batch, quads.count - start)
                encoder.setVertexBytes(bytes.baseAddress! + start * step, length: count * step, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
            }
        }
        encoder.endEncoding()
        commandBuffer = command
        let layer = CALayer()
        layer.contentsScale = scale
        outputs.append((layer, pixels))
        return Surface(layer: layer, bytes: IOSurfaceGetAllocSize(pixels))
    }

    // TextKit configures multiple rendering surfaces before AppKit displays the viewport.
    // Keep the shared pixels private until all encoders have finished reading the atlas.
    func finishViewport() {
        guard let command = commandBuffer else { return }
        commandBuffer = nil
        defer { outputs.removeAll(keepingCapacity: true) }
        command.commit()
        let start = ProcessInfo.processInfo.systemUptime
        command.waitUntilCompleted()
        waitMS += (ProcessInfo.processInfo.systemUptime - start) * 1000
        guard command.status == .completed else { failures += 1; return }
        submissions += 1
        gpuMS += (command.gpuEndTime - command.gpuStartTime) * 1000
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for output in outputs { output.layer.contents = output.pixels }
        CATransaction.commit()
    }
}
