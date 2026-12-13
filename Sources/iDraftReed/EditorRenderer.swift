import AppKit
import Compression
import Metal
import IOSurface
import QuartzCore

struct EditorPlacement {
    let line: MarkdownLiveLayout.Line
    let block: EditorBlock
    let rect: CGRect
    let range: NSRange
}

/// Core Text paints into shared GPU memory only on a tile miss. Blits preserve
/// the original BGRA pixels including text smoothing and colour emoji.
@MainActor
final class EditorRenderer {
    private struct Key: Hashable {
        let block: ObjectIdentifier
        let x: Int
        let y: Int
    }
    private struct Entry {
        weak var block: EditorBlock?
        let texture: MTLTexture
        var surface: IOSurface? = nil
        let bytes: Int
        var rows: Range<Int>
        var stamp: Int
    }
    private struct PackedTile {
        weak var block: EditorBlock?
        let pixels: Data
        let width: Int
        let height: Int
        let stride: Int
        var stamp: Int
    }
    private var packed: [Key: PackedTile] = [:]
    private var packedBytes = 0
    private static let queue = MTLCreateSystemDefaultDevice()?.makeCommandQueue()
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    // A smaller working set stays available for arbitrary jumps. Grow only
    // when all remaining bands fit and can be moved without another blit.
    private let budget = 64 * 1024 * 1024
    static let residentLimit = 128 * 1024 * 1024
    static let heightLimit: CGFloat = 16
    private var cache: [Key: Entry] = [:]
    private var clock = 0
    private var nextEvictionY = 0
    private(set) var bytes = 0
    private(set) var paints = 0
    private(set) var submissions = 0
    private let drawableLayer = CAMetalLayer()
    private(set) var surface: CALayer
    private var openingItems: [EditorPlacement] = []
    private var openingBytes = 0
    private(set) var metal = false
    #if REVISIT_PROBE
    private var attached: [CGFloat: CALayer] = [:]
    func attachment(at y: CGFloat) -> CALayer? { attached[y] }
    private(set) var restores = 0
    private(set) var encodes = 0
    private(set) var sharedDiagrams = 0
    private(set) var openingPaints = 0
    var hasOpeningSurface: Bool { surface !== drawableLayer && surface.contents is IOSurface }
    var capturePixels = false
    var fullWidthReference = false
    private(set) var snapshot: Data?
    func useSoftwareForTest() { fallback() }
    #endif
    private var last: CGRect?
    private var rasterScale: CGFloat = 0

    init() {
        surface = drawableLayer
        if let queue = Self.queue {
            let surface = drawableLayer
            surface.device = queue.device
            surface.pixelFormat = .bgra8Unorm
            surface.framebufferOnly = false
            surface.colorspace = colorSpace
            surface.isOpaque = true
            surface.presentsWithTransaction = true
            metal = true
        }
    }

    func invalidate(clear: Bool = false) {
        discardNeighbors()
        last = nil
        if clear {
            discardOpening()
            cache.removeAll()
            packed.removeAll()
            packedBytes = 0
            nextEvictionY = 0
            bytes = 0
        } else {
            for (key, tile) in packed where tile.block == nil { discardPacked(key) }
            for (key, entry) in cache where entry.block == nil {
                bytes -= entry.bytes
                cache[key] = nil
            }
        }
    }

    private func discardPacked(_ key: Key) {
        guard let old = packed.removeValue(forKey: key) else { return }
        packedBytes -= old.pixels.count
        bytes -= old.pixels.count
    }

    // Keep a bounded, lossless copy of evicted text tiles in memory. This
    // only runs under cache pressure. Both tiers share the same byte limit.
    private func evict(_ key: Key, _ entry: Entry) {
        cache[key] = nil
        bytes -= entry.bytes
        guard let block = entry.block, !block.rawMode, block.diagram == nil,
              packed[key]?.block !== block, entry.bytes >= 16384,
              let buffer = entry.texture.buffer else { return }
        let size = entry.bytes
        var data = Data(count: size / 2)
        let n = data.withUnsafeMutableBytes { dst in
            compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, dst.count,
                buffer.contents().assumingMemoryBound(to: UInt8.self), size, nil, COMPRESSION_LZ4)
        }
        guard n > 0 else { return }
        while packedBytes + n > budget / 4 || packed.count >= 512 {
            guard let oldest = packed.min(by: { $0.value.stamp < $1.value.stamp }) else { return }
            discardPacked(oldest.key)
        }
        discardPacked(key)
        let pixels = data.withUnsafeBytes { Data(bytes: $0.baseAddress!, count: n) }
        packed[key] = PackedTile(block: block, pixels: pixels, width: entry.texture.width,
                                 height: entry.texture.height, stride: entry.texture.bufferBytesPerRow, stamp: entry.stamp)
        packedBytes += n
        bytes += n
        #if REVISIT_PROBE
        encodes += 1
        #endif
    }

    private func restore(_ key: Key, block: EditorBlock, texture: MTLTexture, buffer: MTLBuffer) -> Bool {
        guard let cold = packed[key] else { return false }
        guard cold.block === block, cold.width == texture.width, cold.height == texture.height,
              cold.stride == texture.bufferBytesPerRow else { discardPacked(key); return false }
        let n = cold.pixels.withUnsafeBytes { src in
            compression_decode_buffer(buffer.contents().assumingMemoryBound(to: UInt8.self), buffer.length,
                src.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_LZ4)
        }
        guard n == buffer.length else { discardPacked(key); return false }
        packed[key]?.stamp = clock
        #if REVISIT_PROBE
        restores += 1
        #endif
        return true
    }

    // Stride by one viewport between evictions. A second scan should not
    // have to rebuild a whole strip of adjacent paragraphs at the same time.
    // Discarding an already backed-up texture also avoids a second encode.
    private func evictionCandidate(outside viewport: Range<Int>) -> Dictionary<Key, Entry>.Element? {
        var best: Dictionary<Key, Entry>.Element?
        var rank = (Int.max, Int.max, Int.max, Int.max)
        for item in cache {
            let entry = item.value
            let priority: Int
            if entry.rows.overlaps(viewport) { priority = 3 }
            else if entry.block?.diagram != nil { priority = 2 }
            else { priority = packed[item.key] == nil ? 1 : 0 }
            let top = entry.rows.lowerBound
            let score = (priority, top < nextEvictionY ? 1 : 0, top, entry.stamp)
            if score < rank {
                best = item
                rank = score
            }
        }
        return best
    }

    private func tile(_ block: EditorBlock, x: Int, y: Int, w: Int, h: Int,
                      top: Int, viewport: Range<Int>, background: CGColor, device: MTLDevice) -> MTLTexture? {
        let key = Key(block: ObjectIdentifier(block), x: x, y: y)
        clock &+= 1
        if var entry = cache[key], entry.block === block {
            entry.stamp = clock
            entry.rows = top..<(top + h)
            cache[key] = entry
            return entry.texture
        }
        if let old = cache.removeValue(forKey: key) { bytes -= old.bytes }
        let alignment = max(64, device.minimumLinearTextureAlignment(for: .bgra8Unorm))
        let stride = (w * 4 + alignment - 1) / alignment * alignment
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .shaderRead
        guard let buffer = device.makeBuffer(length: stride * h, options: .storageModeShared),
              let texture = buffer.makeTexture(descriptor: desc, offset: 0, bytesPerRow: stride) else { return nil }
        if !restore(key, block: block, texture: texture, buffer: buffer) {
            guard let cg = CGContext(data: buffer.contents(), width: w, height: h, bitsPerComponent: 8,
                                     bytesPerRow: stride, space: colorSpace,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue |
                                        CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            let scale = rasterScale
            cg.setFillColor(background)
            cg.fill(CGRect(x: 0, y: 0, width: w, height: h))
            cg.translateBy(x: -CGFloat(x), y: CGFloat(h + y))
            cg.scaleBy(x: scale, y: -scale)
            block.draw(in: cg, clip: cg.boundingBoxOfClipPath, scale: scale)
            cg.flush()
            paints += 1
        }
        bytes += buffer.length
        cache[key] = Entry(block: block, texture: texture, bytes: buffer.length, rows: top..<(top + h), stamp: clock)
        while bytes > budget, let victim = evictionCandidate(outside: viewport) {
            nextEvictionY = victim.value.rows.lowerBound + viewport.count
            evict(victim.key, victim.value)
        }
        return texture
    }

    func covers(_ rect: CGRect, scale: CGFloat) -> Bool {
        metal && rasterScale == scale && last?.contains(rect) == true
    }

    // The first frame remains in place. Adjacent blocks can extend
    // its coverage without acquiring and blitting another drawable.
    let extensionLayer = CALayer()
    private var neighbors: Preparation?
    private var nextLineTime: CFTimeInterval = 0
    private var canPrepare = false
    private var extraBytes = 0
    private static let profile = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList()

    private func discardNeighbors() {
        canPrepare = false
        neighbors = nil
        nextLineTime = 0
        if extraBytes > 0 || extensionLayer.sublayers?.isEmpty == false {
            #if REVISIT_PROBE
            attached.removeAll()
            #endif
            extensionLayer.sublayers = nil
            bytes -= extraBytes
            extraBytes = 0
        }
    }

    private func sharedPixels(for block: EditorBlock) -> IOSurface? {
        guard block.diagram != nil,
              let entry = cache[Key(block: ObjectIdentifier(block), x: 0, y: 0)],
              entry.block === block else { return nil }
        return entry.surface
    }

    // A tall PDF otherwise replays its vector drawing once per 1024-row tile.
    // Rasterize once at the final display scale. Both Metal and CA can read
    // this exact allocation, and the normal tile budget owns its lifetime.
    func prepareDiagram(_ item: EditorPlacement, theme: EditorTheme) {
        let key = Key(block: ObjectIdentifier(item.block), x: 0, y: 0)
        let scale = rasterScale
        guard metal, scale > 0, item.block.diagram != nil, cache[key] == nil,
              let device = Self.queue?.device,
              let background = theme.background.usingColorSpace(.sRGB)?.cgColor else { return }
        let w = Int(ceil(item.rect.width * scale)), h = Int(ceil(item.rect.height * scale))
        guard w > 0, w <= 2048, h > 1024, h <= 2048 else { return }
        let band = Band(rect: item.rect, items: [item])
        guard let drawing = PendingBand(band, scale: scale, background: background,
                                         space: colorSpace, limit: min(budget - bytes, 16 * 1024 * 1024)),
              drawing.step(until: .greatestFiniteMagnitude) else { return }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                   width: w, height: h, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor, iosurface: drawing.pixels, plane: 0)
        else { return }
        let cost = IOSurfaceGetAllocSize(drawing.pixels)
        let top = Int((item.rect.minY * scale).rounded())
        clock &+= 1
        cache[key] = Entry(block: item.block, texture: texture, surface: drawing.pixels,
                           bytes: cost, rows: top..<(top + h), stamp: clock)
        bytes += cost
        paints += 1
    }

    private func prepareNeighbors(_ placements: [EditorPlacement], document: CGRect, theme: EditorTheme,
                                  scrolling: Bool) {
        canPrepare = false
        guard let anchor = last, !placements.isEmpty, placements.count <= 384,
              document.height > anchor.height, document.height <= anchor.height * Self.heightLimit,
              let bg = theme.background.usingColorSpace(.sRGB)?.cgColor else { return }
        extensionLayer.anchorPoint = .zero
        extensionLayer.position = .zero
        extensionLayer.bounds = document
        let scale = rasterScale
        var strips: [Band] = []
        for item in placements where item.rect.minY < anchor.minY || item.rect.maxY > anchor.maxY {
            let w = ceil(item.block.rasterWidth * scale)
            let h = ceil(item.rect.height * scale)
            guard w <= 2048, h <= 2048 else { return }
            if w == 0 || h == 0 { continue }
            let ink = CGRect(origin: item.rect.origin, size: CGSize(width: w / scale, height: h / scale))
            let above = ink.minY < anchor.minY
            guard !above || ink.maxY <= anchor.maxY else { return }
            strips.append(Band(rect: ink, items: [item], surface: sharedPixels(for: item.block)))
        }
        let pages = grouped(strips, anchor: anchor, scale: scale, scrolling: scrolling)
        let split = pages.prefix { $0.rect.minY < anchor.minY }.count
        var remaining = Self.residentLimit - bytes
        for page in pages where page.surface == nil {
            remaining -= estimatedBytes(page.rect, scale: scale)
            guard remaining >= 0 else { return }
        }
        let ordered = Array(pages.dropFirst(split)) + pages.prefix(split).reversed()
        neighbors = Preparation(ordered, split: pages.count - split, document: document, background: bg)
    }

    private func estimatedBytes(_ rect: CGRect, scale: CGFloat) -> Int {
        let stride = (Int(ceil(rect.width * scale)) * 4 + 255) & ~255
        return stride * Int(ceil(rect.height * scale)) + 16384
    }

    // Keep the old 420 pt packing as a hard upper bound on the number
    // of layers. Move only the breaks between rows. A longer band can
    // absorb wide rows, freeing a short band to use a narrower surface.
    private func grouped(_ strips: [Band], anchor: CGRect, scale: CGFloat, scrolling: Bool) -> [Band] {
        let targetHeight: CGFloat = 420
        var greedy: [Band] = []
        func canJoin(_ rect: CGRect, _ next: CGRect) -> Bool {
            rect.minX == next.minX && rect.maxY <= next.minY &&
                (rect.minY < anchor.minY) == (next.minY < anchor.minY)
        }
        for part in strips {
            if let last = greedy.last, last.surface == nil, part.surface == nil,
               canJoin(last.rect, part.rect), part.rect.maxY - last.rect.minY <= targetHeight {
                greedy[greedy.count - 1].items.append(contentsOf: part.items)
                greedy[greedy.count - 1].rect = last.rect.union(part.rect)
            } else {
                greedy.append(part)
            }
        }
        let limit = greedy.count, n = strips.count
        guard limit > 1, limit <= 64, n > limit else { return greedy }
        // For each possible end, keep the cheapest prefix using k layers.
        // A shared diagram occupies one layer and has already been charged.
        let columns = limit + 1
        let entries = (n + 1) * columns
        var costs = [Int](repeating: .max, count: entries)
        var breaks = [Int](repeating: -1, count: entries)
        costs[0] = 0
        for end in 1...n {
            var rect = strips[end - 1].rect
            for start in (0..<end).reversed() {
                let part = strips[start]
                if start != end - 1 {
                    // A partially painted band cannot extend coverage. When
                    // scrolling from the top, keep the first band within the
                    // greedy height so the viewport is less likely to overtake it.
                    let first = scrolling && start == 0 && anchor.minY == 0
                    let limitHeight = first ? targetHeight : targetHeight * 2
                    guard part.surface == nil, strips[end - 1].surface == nil,
                          canJoin(part.rect, rect), rect.maxY - part.rect.minY <= limitHeight,
                          (rect.maxY - part.rect.minY) * scale <= 2048 else { break }
                    rect = part.rect.union(rect)
                }
                let charge = part.surface == nil ? estimatedBytes(rect, scale: scale) : 0
                for used in 0..<min(limit, start + 1) {
                    let prefix = costs[start * columns + used]
                    let dest = end * columns + used + 1
                    if prefix != .max, prefix + charge < costs[dest] {
                        costs[dest] = prefix + charge
                        breaks[dest] = start
                    }
                }
            }
        }
        guard let count = (1...limit).min(by: { costs[n * columns + $0] < costs[n * columns + $1] }),
              costs[n * columns + count] != .max else { return greedy }
        var result = [Band]()
        var end = n
        for k in stride(from: count, through: 1, by: -1) {
            let start = breaks[end * columns + k]
            var page = strips[start]
            for next in strips[(start + 1)..<end] {
                page.rect = page.rect.union(next.rect)
                page.items.append(contentsOf: next.items)
            }
            result.append(page)
            end = start
        }
        return result.reversed()
    }

    private struct Band {
        var rect: CGRect
        var items: [EditorPlacement]
        var surface: IOSurface? = nil

        func layer(pixels: IOSurface, scale: CGFloat) -> CALayer {
            let layer = CALayer()
            layer.frame = rect
            layer.contentsScale = scale
            layer.isOpaque = true
            layer.contents = pixels
            return layer
        }
    }

    // Never expose a partially painted block. One owner keeps its surface
    // locked until all the original CTLines (and table decorations) are ready.
    @MainActor
    private final class PendingBand {
        let pixels: IOSurface
        let cg: CGContext
        let band: Band
        private var index = 0
        let scale: CGFloat
        private var filled = 0
        private var line = 0
        private var locked = true

        init?(_ band: Band, scale: CGFloat, background: CGColor, space: CGColorSpace, limit: Int) {
            let w = Int(ceil(band.rect.width * scale))
            let h = Int(ceil(band.rect.height * scale))
            guard let profile = EditorRenderer.profile,
                  let pixels = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4,
                                                       .pixelFormat: UInt32(0x42475241)]),
                  IOSurfaceGetAllocSize(pixels) <= limit,
                  pixels.lock(options: [], seed: nil) == 0 else { return nil }
            IOSurfaceSetValue(pixels, kIOSurfaceColorSpace, profile)
            guard let cg = CGContext(data: pixels.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                     bytesPerRow: pixels.bytesPerRow, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue |
                                        CGBitmapInfo.byteOrder32Little.rawValue) else {
                pixels.unlock(options: [], seed: nil)
                return nil
            }
            self.pixels = pixels
            self.cg = cg
            self.band = band
            self.scale = scale
            cg.setFillColor(background)
        }

        deinit {
            if locked { pixels.unlock(options: [], seed: nil) }
        }

        // Charge allocation and first writes to the same slice as drawing.
        // Keep each background fill small even on high-density displays.
        func step(until deadline: CFTimeInterval) -> Bool {
            while filled < cg.height {
                guard CACurrentMediaTime() < deadline else { return false }
                let rows = min(64, cg.height - filled)
                cg.fill(CGRect(x: 0, y: filled, width: cg.width, height: rows))
                filled += rows
                if filled == cg.height {
                    cg.translateBy(x: 0, y: CGFloat(filled))
                    cg.scaleBy(x: scale, y: -scale)
                }
            }
            while CACurrentMediaTime() < deadline {
                let item = band.items[index]
                if line == 0 {
                    cg.saveGState()
                    cg.translateBy(x: item.rect.minX - band.rect.minX, y: item.rect.minY - band.rect.minY)
                    cg.clip(to: CGRect(x: 0, y: 0, width: ceil(item.block.rasterWidth * scale) / scale,
                                       height: item.rect.height))
                    item.block.drawBackground(in: cg, scale: scale)
                }
                let runs = item.block.runs
                if line < runs.count {
                    item.block.drawLine(runs[line], in: cg)
                    line += 1
                }
                if line == runs.count {
                    cg.restoreGState()
                    index += 1
                    line = 0
                    if index == band.items.count { break }
                }
            }
            guard index == band.items.count else { return false }
            cg.flush()
            pixels.unlock(options: [], seed: nil)
            locked = false
            return true
        }
    }

    @MainActor
    private final class Preparation {
        let items: [Band]
        let split: Int
        let document: CGRect
        let background: CGColor
        var index = 0
        var block: PendingBand?

        init(_ items: [Band], split: Int, document: CGRect, background: CGColor) {
            self.items = items
            self.split = split
            self.document = document
            self.background = background
        }
    }

    // For bounded documents with diagrams, do a finite pass after the
    // initial layout. Yield between batches. Scrolling takes over immediately.
    func prepareOpening(_ placements: [EditorPlacement], document: CGRect, theme: EditorTheme,
                        visible: @escaping () -> Bool) {
        guard canPrepare else { return }
        prepareNeighbors(placements, document: document, theme: theme, scrolling: false)
        guard let plan = neighbors else { return }
        continueOpening(plan, until: CACurrentMediaTime() + 0.65, visible: visible)
    }

    private func continueOpening(_ plan: Preparation, until deadline: CFTimeInterval,
                                 visible: @escaping () -> Bool) {
        let interval = plan.items.count > 16 ? 0.005 : 0.006
        DispatchQueue.main.asyncAfter(deadline: .now() + interval) { [weak self, weak plan] in
            guard let self, let plan, self.neighbors === plan, self.nextLineTime == 0,
                  CACurrentMediaTime() < deadline, visible() else { return }
            // A narrow band can finish well before the slice expires.
            // Spend the remainder on the next one without an extra wakeup.
            let end = min(deadline, CACurrentMediaTime() + 0.002)
            repeat {
                let index = plan.index
                self.step(plan, until: end)
                if plan.index == index { break }
            } while self.neighbors === plan && CACurrentMediaTime() + 0.00025 < end
            if self.neighbors === plan { self.continueOpening(plan, until: deadline, visible: visible) }
        }
    }

    // Only complete bands become visible. During interaction use the
    // existing scroll transaction and a shorter slice.
    func extendCoverage(_ placements: [EditorPlacement], document: CGRect, theme: EditorTheme) {
        guard canPrepare || neighbors != nil else { return }
        let now = CACurrentMediaTime()
        if canPrepare { prepareNeighbors(placements, document: document, theme: theme, scrolling: true) }
        guard let plan = neighbors else { return }
        guard now >= nextLineTime else { return }
        nextLineTime = now + 1.0 / 75
        let slice = plan.items.count > 16 ? 0.0004 : 0.00018
        step(plan, until: now + slice)
    }

    private func step(_ plan: Preparation, until deadline: CFTimeInterval) {
        guard var covered = last else { return }

        if plan.index < plan.items.count {
            let band = plan.items[plan.index]
            let layer: CALayer
            if let pixels = band.surface {
                layer = band.layer(pixels: pixels, scale: rasterScale)
                #if REVISIT_PROBE
                sharedDiagrams += 1
                #endif
            } else {
                if plan.block == nil {
                    guard let block = PendingBand(plan.items[plan.index], scale: rasterScale,
                                                   background: plan.background, space: colorSpace,
                                                   limit: Self.residentLimit - bytes) else {
                        neighbors = nil
                        return
                    }
                    plan.block = block
                    let cost = IOSurfaceGetAllocSize(block.pixels)
                    extraBytes += cost
                    bytes += cost
                }
                guard let block = plan.block, block.step(until: deadline) else { return }
                layer = band.layer(pixels: block.pixels, scale: rasterScale)
                paints += band.items.count
                plan.block = nil
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            extensionLayer.addSublayer(layer)
            CATransaction.commit()
            #if REVISIT_PROBE
            for item in plan.items[plan.index].items { attached[item.rect.minY] = layer }
            #endif
            plan.index += 1
        }
        if plan.index <= plan.split {
            let end = plan.index == plan.split ? plan.document.maxY : plan.items[plan.index].rect.minY
            covered.size.height = max(covered.height, end - covered.minY)
        }
        if plan.index >= plan.split {
            let start = plan.index == plan.items.count ? plan.document.minY : plan.items[plan.index].rect.maxY
            if start < covered.minY {
                covered.size.height = covered.maxY - start
                covered.origin.y = start
            }
        }
        last = covered
        if plan.index == plan.items.count { neighbors = nil }
    }

    private func discardOpening() {
        guard surface !== drawableLayer else { return }
        surface.superlayer?.replaceSublayer(surface, with: drawableLayer)
        surface.contents = nil
        surface = drawableLayer
        bytes -= openingBytes
        openingBytes = 0
        openingItems.removeAll()
    }

    // The first frame of a bounded document is stationary while the diagrams
    // resolve. Draw it at display scale into a single compositable surface.
    // A jump or edit outside this frame goes back to the Metal tile cache.
    func presentOpening(_ rect: CGRect, placements: ArraySlice<EditorPlacement>,
                        scale: CGFloat, theme: EditorTheme) -> Bool {
        guard metal, !placements.isEmpty, rect.origin == .zero,
              rect.width * scale <= 2048, rect.height * scale <= 2048,
              let bg = theme.background.usingColorSpace(.sRGB)?.cgColor else { return false }
        if rasterScale != scale {
            invalidate(clear: true)
            rasterScale = scale
        }
        discardNeighbors()
        let aligned = CGRect(x: 0, y: 0, width: ceil(rect.width * scale) / scale,
                             height: ceil(rect.height * scale) / scale)
        if surface === drawableLayer || surface.frame != aligned ||
            !openingItems.elementsEqual(placements, by: { $0.block === $1.block && $0.rect == $1.rect }) {
            let band = Band(rect: aligned, items: Array(placements))
            guard let image = PendingBand(band, scale: scale, background: bg, space: colorSpace,
                                          limit: budget - bytes + openingBytes),
                  image.step(until: .greatestFiniteMagnitude) else { return false }
            let layer = band.layer(pixels: image.pixels, scale: scale)
            surface.superlayer?.replaceSublayer(surface, with: layer)
            surface = layer
            bytes -= openingBytes
            openingBytes = IOSurfaceGetAllocSize(image.pixels)
            bytes += openingBytes
            openingItems = band.items
            paints += band.items.count
            #if REVISIT_PROBE
            openingPaints += 1
            #endif
        }
        canPrepare = true
        last = aligned
        return true
    }

    func present(_ visible: CGRect, placements: ArraySlice<EditorPlacement>, scale: CGFloat, theme: EditorTheme) {
        guard metal, !visible.isEmpty, let queue = Self.queue else { return }
        if rasterScale != scale {
            invalidate(clear: true)
            rasterScale = scale
        }
        if last == visible { return }
        discardNeighbors()
        discardOpening()
        let surface = drawableLayer
        let left = Int((visible.minX * scale).rounded(.down))
        let top = Int((visible.minY * scale).rounded(.down))
        let width = Int(ceil(visible.maxX * scale)) - left
        let height = Int(ceil(visible.maxY * scale)) - top
        guard width > 0, height > 0 else { return }
        let bg = theme.background.usingColorSpace(.sRGB) ?? .white
        surface.contentsScale = scale
        surface.frame = CGRect(x: CGFloat(left) / scale, y: CGFloat(top) / scale,
                               width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        let size = CGSize(width: width, height: height)
        if surface.drawableSize != size { surface.drawableSize = size }
        guard let frame = surface.nextDrawable(), let command = queue.makeCommandBuffer(),
              frame.texture.width == width, frame.texture.height == height else { return fallback() }
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = frame.texture
        color.loadAction = .clear
        color.storeAction = .store
        color.clearColor = MTLClearColorMake(bg.redComponent, bg.greenComponent, bg.blueComponent, 1)
        guard let clear = command.makeRenderCommandEncoder(descriptor: pass) else { return fallback() }
        clear.endEncoding()
        guard let blit = command.makeBlitCommandEncoder() else { return fallback() }
        for item in placements {
            let dx = Int((item.rect.minX * scale).rounded()) - left
            let dy = Int((item.rect.minY * scale).rounded()) - top
            var rasterWidth = item.block.rasterWidth
            #if REVISIT_PROBE
            if fullWidthReference { rasterWidth = item.rect.width }
            #endif
            let w = Int(ceil(rasterWidth * scale)), h = Int(ceil(item.rect.height * scale))
            guard w > 0 else { continue }
            let rows = sharedPixels(for: item.block) == nil ? 1024 : h
            for y in stride(from: max(0, -dy / rows) * rows, to: min(h, height - dy), by: rows) {
                for x in stride(from: max(0, -dx / 2048) * 2048, to: min(w, width - dx), by: 2048) {
                    let tw = min(2048, w - x), th = min(rows, h - y)
                    let sx = max(0, -dx - x), sy = max(0, -dy - y)
                    let tx = max(0, dx + x), ty = max(0, dy + y)
                    let cw = min(tw - sx, width - tx), ch = min(th - sy, height - ty)
                    guard cw > 0, ch > 0 else { continue }
                    guard let texture = tile(item.block, x: x, y: y, w: tw, h: th,
                                             top: top + dy + y, viewport: top..<(top + height),
                                             background: bg.cgColor, device: queue.device)
                    else { blit.endEncoding(); return fallback() }
                    blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: sx, y: sy, z: 0),
                              sourceSize: MTLSize(width: cw, height: ch, depth: 1), to: frame.texture,
                              destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: tx, y: ty, z: 0))
                }
            }
        }
        #if REVISIT_PROBE
        let rowBytes = (width * 4 + 255) / 256 * 256
        let readback = capturePixels ? queue.device.makeBuffer(length: rowBytes * height, options: .storageModeShared) : nil
        if let readback {
            blit.copy(from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                      sourceSize: MTLSize(width: width, height: height, depth: 1), to: readback,
                      destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * height)
        }
        #endif
        blit.endEncoding()
        command.commit()
        #if REVISIT_PROBE
        if let readback {
            command.waitUntilCompleted()
            var data = Data(capacity: width * height * 4)
            for y in 0..<height {
                data.append(readback.contents().advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self), count: width * 4)
            }
            snapshot = command.status == .completed ? data : nil
        }
        #endif
        command.waitUntilScheduled()
        frame.present()
        submissions += 1
        canPrepare = true
        last = visible
    }

    private func fallback() {
        metal = false
        surface.isHidden = true
        invalidate(clear: true)
    }
}
