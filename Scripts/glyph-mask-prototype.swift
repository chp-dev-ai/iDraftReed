import AppKit

/// One immutable TextKit projection at one backing scale. Only isolated, full-width
/// Han cells can donate a mask. No CTLine, replacement font or extra raster pass.
@MainActor
final class GlyphMaskPrototype {
    private struct Key: Hashable {
        let font: NSFont
        let character: UInt16
        let width: Int
        let height: Int
        let phaseX: Int
        let phaseY: Int
    }
    private struct Cell {
        let key: Key
        let x: Int
        let y: Int
        let color: NSColor
        let mask: [UInt8]?
    }
    private let limit = 2 * 1024 * 1024
    private var frequent: [UInt8] = []
    private var masks: [Key: [UInt8]] = [:]
    private var palettes: [NSColor: [UInt32]] = [:]
    private var pending: [Cell] = []
    private(set) var hits = 0
    private(set) var lookups = 0
    private(set) var bytes = 0
    private(set) var reusedParagraphs = 0
    var count: Int { masks.count }

    private func palette(_ color: NSColor) -> [UInt32]? {
        if let existing = palettes[color] { return existing }
        guard palettes.count < 32, let c = color.usingColorSpace(.sRGB), c.alphaComponent == 1 else { return nil }
        let r = c.redComponent, g = c.greenComponent, b = c.blueComponent
        guard (0...1).contains(r), (0...1).contains(g), (0...1).contains(b) else { return nil }
        var table = [UInt32]()
        for i in 0...255 {
            let a = CGFloat(i)
            let rgb = UInt32((a * r).rounded()) << 16 |
                      UInt32((a * g).rounded()) << 8 |
                      UInt32((a * b).rounded())
            table.append(UInt32(i) << 24 | rgb)
        }
        palettes[color] = table
        return table
    }

    // Count inside the measured first drag. Limit both the scan and the index size.
    func indexIfNeeded(_ editor: MarkdownTextView) {
        guard frequent.isEmpty else { return }
        var counts = [UInt8](repeating: 0, count: 0xA000 - 0x4E00)
        for u in editor.string.utf16.prefix(65536) where u >= 0x4E00 && u < 0xA000 {
            let i = Int(u) - 0x4E00
            if counts[i] < 3 { counts[i] += 1 }
        }
        frequent = counts
    }

    func draw(_ fragment: RevisitProbeFragment, in context: CGContext, local: CGRect, scale: CGFloat) {
        pending.removeAll(keepingCapacity: true)
        guard !frequent.isEmpty, scale == 2, context.data != nil, context.bitsPerPixel == 32 else {
            fragment.drawOriginal(at: .zero, in: context)
            return
        }
        var holes = [CGRect]()
        for line in fragment.textLineFragments {
            let text = line.attributedString
            let range = line.characterRange
            guard range.length >= 3, NSMaxRange(range) <= text.length else { continue }
            let string = text.string as NSString
            let box = line.typographicBounds
            let top = (box.minY - local.minY) * scale
            let y = Int(ceil(top)), h = Int(floor(top + box.height * scale)) - y
            guard y >= 0, h > 4, h <= 128, y + h <= context.height else { continue }
            text.enumerateAttributes(in: range) { attrs, run, _ in
                guard let font = attrs[.font] as? NSFont, let color = attrs[.foregroundColor] as? NSColor,
                      attrs[.backgroundColor] == nil, attrs[.underlineStyle] == nil, attrs[.attachment] == nil,
                      attrs[.strikethroughStyle] == nil, attrs[.obliqueness] == nil, attrs[.shadow] == nil,
                      attrs[.strokeWidth] == nil, attrs[.baselineOffset] == nil,
                      self.palette(color) != nil, run.length >= 3 else { return }
                func han(_ i: Int) -> Bool { (0x4E00...0x9FFF).contains(string.character(at: i)) }
                // Interior characters only. Keep variations, ligatures and run boundaries native.
                var nextIndex = -1
                var nextX: CGFloat = 0
                for i in (run.location + 1)..<(NSMaxRange(run) - 1) where han(i) {
                    let character = string.character(at: i)
                    guard self.frequent[Int(character) - 0x4E00] >= 3, han(i-1), han(i+1) else { continue }
                    let start = i == nextIndex ? nextX : line.locationForCharacter(at: i).x
                    nextIndex = i + 1
                    nextX = line.locationForCharacter(at: nextIndex).x
                    let advance = nextX - start
                    guard advance > 0, abs(advance - font.pointSize) <= 0.1 * font.pointSize else { continue }
                    let left = (box.minX + start - local.minX) * scale
                    let x = Int(left.rounded()), w = Int((left + advance * scale).rounded()) - x
                    guard x >= 0, w > 4, w <= 128, x + w <= context.width else { continue }
                    // Keep both axes in eighths of a device pixel. Include the baseline
                    // within this row as well as the origin's fractional x position.
                    let key = Key(font: font, character: character, width: w, height: h,
                                  phaseX: Int(floor((left - CGFloat(x)) * 8)),
                                  phaseY: Int(floor((top + line.glyphOrigin.y * scale - CGFloat(y)) * 8)))
                    let mask = self.masks[key]
                    if mask != nil {
                        holes.append(CGRect(x: local.minX + CGFloat(x) / scale, y: local.minY + CGFloat(y) / scale,
                                            width: CGFloat(w) / scale, height: CGFloat(h) / scale))
                    }
                    self.pending.append(Cell(key: key, x: x, y: y, color: color, mask: mask))
                }
            }
        }
        lookups += pending.count
        if !holes.isEmpty {
            reusedParagraphs += 1
            context.saveGState()
            context.beginPath()
            context.addRect(context.boundingBoxOfClipPath)
            context.addRects(holes)
            context.clip(using: .evenOdd)
        }
        fragment.drawOriginal(at: .zero, in: context)
        if !holes.isEmpty { context.restoreGState() }
    }

    // Access BGRA pixels only after Quartz flushes and before unlocking the surface.
    func finish(in context: CGContext) {
        guard let base = context.data else { return }
        for cell in pending {
            let w = cell.key.width, h = cell.key.height
            let origin = base.advanced(by: cell.y * context.bytesPerRow + cell.x * 4)
            if let mask = cell.mask, let table = palettes[cell.color] {
                for y in 0..<h {
                    let row = origin.advanced(by: y * context.bytesPerRow).assumingMemoryBound(to: UInt32.self)
                    for x in 0..<w { row[x] = table[Int(mask[y*w+x])] }
                }
                hits += 1
            } else if masks[cell.key] == nil && bytes + w*h <= limit {
                // Reject touching/overlapping ink before allocating the A8 tile.
                var border: UInt32 = 0
                let stride = context.bytesPerRow
                for y in 0..<h {
                    let row = origin.advanced(by: y * stride).assumingMemoryBound(to: UInt32.self)
                    border |= row[0] | row[w-1]
                }
                if border != 0 { continue }
                for x in 0..<w {
                    border |= origin.load(fromByteOffset: x * 4, as: UInt32.self)
                    border |= origin.load(fromByteOffset: (h-1) * stride + x * 4, as: UInt32.self)
                }
                guard border == 0 else { continue }
                var coverage = [UInt8](repeating: 0, count: w*h)
                var ink: UInt8 = 0
                for y in 1..<(h-1) {
                    let row = origin.advanced(by: y * stride).assumingMemoryBound(to: UInt32.self)
                    for x in 1..<(w-1) {
                        let alpha = UInt8(row[x] >> 24)
                        coverage[y*w+x] = alpha
                        ink |= alpha
                    }
                }
                guard ink != 0 else { continue }
                masks[cell.key] = coverage
                bytes += w*h
            }
        }
        pending.removeAll(keepingCapacity: true)
    }
}
