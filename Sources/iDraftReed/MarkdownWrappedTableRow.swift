import AppKit
#if REVISIT_PROBE
import IOSurface
#endif

enum MarkdownWrappedTableRow {
    static let linkAttribute = NSAttributedString.Key("iDraftReed.tableLink")
    private static let rasterColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    #if REVISIT_PROBE
    static var dragColorSpace: CGColorSpace?
    #endif
    private static let metricsLock = NSLock()
    private static var cachedSingleLineHeights: [CGFloat: (ascii: CGFloat, cjk: CGFloat)] = [:]

    private static func singleLineHeights(for font: NSFont, lineHeight: CGFloat,
                                          options: NSString.DrawingOptions) -> (ascii: CGFloat, cjk: CGFloat) {
        let key = font.pointSize * (font.fontDescriptor.symbolicTraits.contains(.bold) ? -1 : 1)
        metricsLock.lock()
        if let cached = cachedSingleLineHeights[key] {
            metricsLock.unlock()
            return cached
        }
        metricsLock.unlock()
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let box = NSSize(width: 10_000, height: CGFloat.greatestFiniteMagnitude)
        let asciiH = max(lineHeight, ceil(("Ag" as NSString).boundingRect(with: box, options: options, attributes: attrs).height))
        let cjkH = max(asciiH, ceil(("国Ag" as NSString).boundingRect(with: box, options: options, attributes: attrs).height))
        let pair = (asciiH, cjkH)
        metricsLock.lock()
        cachedSingleLineHeights[key] = pair
        metricsLock.unlock()
        return pair
    }

    static func prewarmRasters(in layoutManager: NSTextLayoutManager, range: NSTextRange, scale: CGFloat, limit: Int) -> Int {
        guard limit > 0 else { return 0 }
        var remaining = limit
        layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { fragment in
            guard fragment.rangeInElement.location.compare(range.endLocation) == .orderedAscending else { return false }
            guard fragment.state == .layoutAvailable,
                  let paragraph = fragment.textElement as? NSTextParagraph,
                  paragraph.attributedString.length > 0,
                  let attachment = paragraph.attributedString.attribute(.attachment, at: 0, effectiveRange: nil) as? TableAttachment
            else { return true }
            if !attachment.rowCell.hasCachedRaster {
                let attachmentFrame = fragment.frameForTextAttachment(at: fragment.rangeInElement.location)
                let size = !attachmentFrame.isEmpty ? attachmentFrame.size : attachment.rowSize
                _ = attachment.rowCell.rasterImage(for: size, scale: scale)
                remaining -= 1
            }
            return remaining > 0
        }
        return limit - remaining
    }

    private final class RasterCacheBudget: @unchecked Sendable {
        static let shared = RasterCacheBudget()
        private let lock = NSLock()
        private let maxBytes = 24 * 1024 * 1024
        private var totalBytes = 0
        private var entries: [(cell: WeakCell, bytes: Int)] = []

        struct WeakCell {
            weak var value: Cell?
        }

        func record(_ cell: Cell, bytes: Int) {
            var toEvict: [Cell] = []
            var keepAlive: [Cell] = []
            lock.lock()
            entries.removeAll { item in
                guard let existing = item.cell.value else {
                    totalBytes = max(0, totalBytes - item.bytes)
                    return true
                }
                keepAlive.append(existing)
                if existing === cell {
                    totalBytes = max(0, totalBytes - item.bytes)
                    return true
                }
                return false
            }
            entries.append((WeakCell(value: cell), bytes))
            totalBytes += bytes
            while totalBytes > maxBytes, !entries.isEmpty {
                let evicted = entries.removeFirst()
                totalBytes = max(0, totalBytes - evicted.bytes)
                if let target = evicted.cell.value {
                    keepAlive.append(target)
                    if target !== cell { toEvict.append(target) }
                }
            }
            lock.unlock()
            for target in toEvict {
                target.evictCachedRaster()
            }
            _ = keepAlive
        }
    }

    final class Cell: NSTextAttachmentCell {
        private let fixedSize: NSSize
        fileprivate var paint: ((NSRect, CGContext) -> Void)?
        private var cachedRaster: (image: CGImage, pixelWidth: Int, pixelHeight: Int)?

        init(size: NSSize) {
            self.fixedSize = size
            super.init(imageCell: nil)
        }

        @available(*, unavailable)
        required init(coder: NSCoder) { fatalError("Cell is created programmatically.") }

        override func cellSize() -> NSSize { fixedSize }

        #if REVISIT_PROBE
        private(set) var rowSurface: IOSurface?
        private static let profile = MarkdownWrappedTableRow.rasterColorSpace.copyPropertyList()
        var atlasCached: Bool { hasCachedRaster }
        var atlasLabels: [(NSAttributedString, CGRect)] { labels.map { ($0.text, $0.frame) } }
        fileprivate(set) var atlasStyle: (edges: [CGFloat], border: NSColor, header: NSColor?)?
        #endif
        fileprivate var hasCachedRaster: Bool { cachedRaster != nil }

        fileprivate func evictCachedRaster() {
            cachedRaster = nil
            #if REVISIT_PROBE
            rowSurface = nil
            #endif
        }

        func rasterImage(for targetSize: NSSize, scale: CGFloat, in controlView: NSView? = nil) -> CGImage? {
            let baseSize = cellSize()
            guard let paint, baseSize.width > 0, baseSize.height > 0,
                  targetSize.width > 0, targetSize.height > 0 else { return nil }
            let pixelWidth = max(1, Int((targetSize.width * scale).rounded()))
            let pixelHeight = max(1, Int((targetSize.height * scale).rounded()))
            guard pixelWidth <= 8_192, pixelHeight <= 8_192 else { return nil }
            let matchesCache: Bool
            if let cached = cachedRaster {
                matchesCache = abs(cached.pixelWidth - pixelWidth) <= 1 && abs(cached.pixelHeight - pixelHeight) <= 1
            } else {
                matchesCache = false
            }
            if !matchesCache,
               let raster = renderRaster(size: baseSize, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                                         backingScale: scale, paint: paint) {
                let bytes = pixelWidth * pixelHeight * 4
                cachedRaster = (raster, pixelWidth, pixelHeight)
                RasterCacheBudget.shared.record(self, bytes: bytes)
                (controlView?.enclosingScrollView?.verticalScroller as? EditorScroller)?.didRasterizeTableRow()
            }
            return cachedRaster?.image
        }

        override func draw(withFrame frame: NSRect, in controlView: NSView?) {
            let size = cellSize()
            guard let paint, let current = NSGraphicsContext.current,
                  size.width > 0, size.height > 0, !frame.isEmpty else {
                super.draw(withFrame: frame, in: controlView)
                return
            }
            let context = current.cgContext
            let flipped = controlView?.isFlipped ?? current.isFlipped
            if current.isDrawingToScreen {
                let scale = controlView?.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
                if let raster = rasterImage(for: frame.size, scale: scale, in: controlView) {
                    context.saveGState()
                    var destination = frame
                    let pixels = context.convertToDeviceSpace(frame)
                    // At native Retina size, keep the row's glyphs and one-pixel rules on the pixel grid.
                    if scale >= 2, context.ctm.b == 0, context.ctm.c == 0,
                       abs(pixels.width - CGFloat(raster.width)) < 0.001,
                       abs(pixels.height - CGFloat(raster.height)) < 0.001 {
                        destination = context.convertToUserSpace(CGRect(x: pixels.minX.rounded(), y: pixels.minY.rounded(),
                                                                       width: pixels.width, height: pixels.height))
                        context.interpolationQuality = .none
                    }
                    if flipped {
                        context.translateBy(x: destination.minX, y: destination.maxY)
                        context.scaleBy(x: 1, y: -1)
                        context.draw(raster, in: CGRect(origin: .zero, size: destination.size))
                    } else {
                        context.draw(raster, in: destination)
                    }
                    context.restoreGState()
                    return
                }
            }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            context.translateBy(x: frame.minX, y: flipped ? frame.minY : frame.maxY)
            context.scaleBy(x: frame.width / size.width, y: (flipped ? 1 : -1) * frame.height / size.height)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            paint(NSRect(origin: .zero, size: size), context)
        }

        private func renderRaster(size: NSSize, pixelWidth: Int, pixelHeight: Int,
                                  backingScale: CGFloat, paint: (NSRect, CGContext) -> Void) -> CGImage? {
            autoreleasepool {
                #if DRAG_PEAK_PROBE
                DragPeakProbe.enter(.table)
                defer { DragPeakProbe.leave() }
                #endif
                #if REVISIT_PROBE
                let rasterColorSpace = MarkdownWrappedTableRow.dragColorSpace ?? MarkdownWrappedTableRow.rasterColorSpace
                #endif
                let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                #if REVISIT_PROBE
                // The native image and the drag layer can read the same immutable BGRA pixels.
                let shared = RevisitedParagraphPrototype.sharedRows ? IOSurface(properties: [
                    .width: pixelWidth, .height: pixelHeight, .bytesPerElement: 4, .pixelFormat: UInt32(0x42475241)
                ]) : nil
                let pixels = shared?.lock(options: [], seed: nil) == 0 ? shared : nil
                let data = pixels?.baseAddress
                let stride = pixels?.bytesPerRow ?? 0
                defer { pixels?.unlock(options: [], seed: nil) }
                #else
                let data: UnsafeMutableRawPointer? = nil
                let stride = 0
                #endif
                guard let context = CGContext(
                    data: data,
                    width: pixelWidth,
                    height: pixelHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: stride,
                    space: rasterColorSpace,
                    bitmapInfo: bitmapInfo
                ) else { return nil }
                if backingScale >= 2 {
                    // Reuse glyph masks at device-pixel positions in the Retina row bitmap.
                    context.setAllowsFontSubpixelPositioning(false)
                    context.setShouldSubpixelPositionFonts(false)
                    #if ROW_RASTER_PROBE
                    context.setAllowsFontSubpixelQuantization(true)
                    context.setShouldSubpixelQuantizeFonts(true)
                    #endif
                }
                context.translateBy(x: 0, y: CGFloat(pixelHeight))
                context.scaleBy(x: CGFloat(pixelWidth) / size.width, y: -CGFloat(pixelHeight) / size.height)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                paint(NSRect(origin: .zero, size: size), context)
                NSGraphicsContext.restoreGraphicsState()
                #if REVISIT_PROBE
                if let pixels, let profile = Self.profile {
                    context.flush()
                    IOSurfaceSetValue(pixels, kIOSurfaceColorSpace, profile)
                    let owner = Unmanaged.passRetained(pixels)
                    if let source = CGDataProvider(dataInfo: owner.toOpaque(), data: pixels.baseAddress,
                                                   size: stride * pixelHeight, releaseData: { info, _, _ in
                        if let info { Unmanaged<IOSurface>.fromOpaque(info).release() }
                    }) {
                        if let image = CGImage(width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
                                               bitsPerPixel: 32, bytesPerRow: stride, space: rasterColorSpace,
                                               bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo), provider: source,
                                               decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
                            rowSurface = pixels
                            return image
                        }
                    } else { owner.release() }
                }
                rowSurface = nil
                #endif
                return context.makeImage()
            }
        }

        var resolveLinks: (() -> [(rect: NSRect, url: URL)])?
        fileprivate var labels: [Label] = []
        private var lastCaret: (column: Int, offset: Int, affinity: NSSelectionAffinity, rect: NSRect)?
        lazy var links: [(rect: NSRect, url: URL)] = {
            let regions = resolveLinks?() ?? []
            resolveLinks = nil
            return regions
        }()

        func link(at point: NSPoint, in frame: NSRect) -> URL? {
            let size = cellSize()
            guard frame.width > 0, frame.height > 0, size.width > 0, size.height > 0 else { return nil }
            let x = (point.x - frame.minX) * size.width / frame.width
            let y = (point.y - frame.minY) * size.height / frame.height
            return links.first { $0.rect.contains(NSPoint(x: x, y: y)) }?.url
        }

        func verticalStep(column: Int, offset: Int, affinity: NSSelectionAffinity, down: Bool) -> (offset: Int, affinity: NSSelectionAffinity)? {
            let size = cellSize()
            guard labels.indices.contains(column), size.width > 0, size.height > 0 else { return nil }
            return labels[column].verticalStep(at: offset, affinity: affinity, down: down)
        }

        func lineBoundary(column: Int, offset: Int, affinity: NSSelectionAffinity, toEnd: Bool) -> (offset: Int, affinity: NSSelectionAffinity)? {
            let size = cellSize()
            guard labels.indices.contains(column), size.width > 0, size.height > 0 else { return nil }
            return labels[column].lineBoundary(at: offset, affinity: affinity, toEnd: toEnd)
        }

        func insertion(column: Int, at point: NSPoint, in frame: NSRect) -> (offset: Int, affinity: NSSelectionAffinity)? {
            let size = cellSize()
            guard labels.indices.contains(column), size.width > 0, size.height > 0, !frame.isEmpty else { return nil }
            let local = NSPoint(x: (point.x - frame.minX) * size.width / frame.width,
                                y: (point.y - frame.minY) * size.height / frame.height)
            return labels[column].insertion(at: local)
        }

        func caret(column: Int, offset: Int, affinity: NSSelectionAffinity, in frame: NSRect) -> NSRect? {
            let size = cellSize()
            guard labels.indices.contains(column), size.width > 0, size.height > 0, !frame.isEmpty else { return nil }
            let rect: NSRect
            if let lastCaret, lastCaret.column == column, lastCaret.offset == offset, lastCaret.affinity == affinity {
                rect = lastCaret.rect
            } else {
                rect = labels[column].caret(at: offset, affinity: affinity)
                lastCaret = (column, offset, affinity, rect)
            }
            let scaleX = frame.width / size.width
            let scaleY = frame.height / size.height
            return NSRect(x: frame.minX + rect.minX * scaleX, y: frame.minY + rect.minY * scaleY,
                          width: 1, height: rect.height * scaleY)
        }

        func selectionRects(column: Int, range: NSRange, in frame: NSRect) -> [NSRect] {
            let size = cellSize()
            guard labels.indices.contains(column), size.width > 0, size.height > 0, !frame.isEmpty, range.length > 0 else { return [] }
            let scaleX = frame.width / size.width
            let scaleY = frame.height / size.height
            return labels[column].selectionRects(for: range).map { rect in
                NSRect(x: frame.minX + rect.minX * scaleX, y: frame.minY + rect.minY * scaleY,
                       width: rect.width * scaleX, height: rect.height * scaleY)
            }
        }

        func hiddenRanges(column: Int) -> [NSRange] {
            guard labels.indices.contains(column) else { return [] }
            let offsets = labels[column].hiddenOffsets
            guard !offsets.isEmpty else { return [] }
            var ranges: [NSRange] = []
            var start = offsets[0]
            var length = 1
            for offset in offsets.dropFirst() {
                if offset == start + length {
                    length += 1
                } else {
                    ranges.append(NSRange(location: start, length: length))
                    start = offset
                    length = 1
                }
            }
            ranges.append(NSRange(location: start, length: length))
            return ranges
        }

        func visibleText(column: Int, range: NSRange) -> String? {
            guard labels.indices.contains(column), range.length > 0 else { return nil }
            return labels[column].visibleText(for: range)
        }
    }

    fileprivate struct Label {
        let text: NSAttributedString
        let frame: NSRect
        let hiddenOffsets: [Int]
        let lineHeight: CGFloat

        func insertion(at point: NSPoint) -> (offset: Int, affinity: NSSelectionAffinity) {
            guard text.length > 0 else { return (0, .downstream) }
            return withLayout { layout, container in
                let local = NSPoint(x: min(max(0, point.x - frame.minX), frame.width),
                                    y: min(max(0, point.y - frame.minY), max(0, frame.height - 1)))
                let extra = layout.extraLineFragmentRect
                if !extra.isEmpty, local.y >= extra.minY,
                   (text.string as NSString).character(at: text.length - 1) == 0x2028 {
                    return (text.length + hiddenOffsets.count, .downstream)
                }
                let glyph = layout.glyphIndex(for: local, in: container)
                guard glyph < layout.numberOfGlyphs else { return (0, .downstream) }
                let character = layout.characterIndexForGlyph(at: glyph)
                var lineGlyphs = NSRange()
                let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &lineGlyphs)
                let lineCharacters = layout.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
                let lineEnd = NSMaxRange(lineCharacters)
                let points = insertionPoints(in: layout, at: character)
                let nearest = points.positions.indices.min {
                    abs(line.minX + points.positions[$0] - local.x) < abs(line.minX + points.positions[$1] - local.x)
                }
                let offset = min(text.length, nearest.map { points.indexes[$0] } ?? character)
                let affinity: NSSelectionAffinity = offset == lineEnd && offset < text.length ? .upstream : .downstream
                var sourceOffset = offset
                for hidden in hiddenOffsets {
                    // Stay before trailing markup at the end of the cell or at a trailing line boundary.
                    if hidden < sourceOffset || (hidden == sourceOffset && offset < text.length && affinity == .downstream) {
                        sourceOffset += 1
                    }
                }
                return (sourceOffset, affinity)
            }
        }

        func verticalStep(at sourceOffset: Int, affinity: NSSelectionAffinity, down: Bool) -> (offset: Int, affinity: NSSelectionAffinity)? {
            guard text.length > 0 else { return nil }
            let caretRect = caret(at: sourceOffset, affinity: affinity)
            let localY = caretRect.midY - frame.minY
            let targetY = down ? localY + lineHeight : localY - lineHeight
            guard targetY >= 0, targetY < frame.height else { return nil }
            let result = insertion(at: NSPoint(x: caretRect.minX, y: frame.minY + targetY))
            if result.offset == sourceOffset && result.affinity == affinity { return nil }
            return result
        }

        func lineBoundary(at sourceOffset: Int, affinity: NSSelectionAffinity, toEnd: Bool) -> (offset: Int, affinity: NSSelectionAffinity)? {
            guard text.length > 0 else { return (0, .downstream) }
            let offset = min(text.length, sourceOffset - hiddenOffsets.filter { $0 < sourceOffset }.count)
            let raw = text.string as NSString
            return withLayout { layout, _ in
                if offset == text.length, raw.character(at: text.length - 1) == 0x2028 {
                    return (text.length + hiddenOffsets.count, .downstream)
                }
                let afterBreak = offset > 0 && raw.character(at: offset - 1) == 0x2028
                let character = min(max(0, offset - (affinity == .upstream && !afterBreak ? 1 : 0)), text.length - 1)
                let glyph = layout.glyphIndexForCharacter(at: character)
                guard glyph < layout.numberOfGlyphs else { return nil }
                var lineGlyphs = NSRange()
                _ = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &lineGlyphs)
                let lineChars = layout.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
                var target = toEnd ? NSMaxRange(lineChars) : lineChars.location
                if toEnd, target > lineChars.location, raw.character(at: target - 1) == 0x2028 {
                    target -= 1
                }
                let targetAffinity: NSSelectionAffinity = (toEnd && target == NSMaxRange(lineChars) && target < text.length) ? .upstream : .downstream
                var mapped = target
                for hidden in hiddenOffsets {
                    if hidden < mapped || (hidden == mapped && target < text.length && targetAffinity == .downstream) {
                        mapped += 1
                    }
                }
                return (mapped, targetAffinity)
            }
        }

        func caret(at sourceOffset: Int, affinity: NSSelectionAffinity) -> NSRect {
            let fallback = NSRect(x: frame.minX, y: frame.minY, width: 1, height: lineHeight)
            guard text.length > 0 else { return fallback }
            let offset = min(text.length, sourceOffset - hiddenOffsets.filter { $0 < sourceOffset }.count)
            let raw = text.string as NSString
            return withLayout { layout, _ in
                if offset == text.length, raw.character(at: text.length - 1) == 0x2028 {
                    let extra = layout.extraLineFragmentRect
                    if !extra.isEmpty {
                        let used = layout.extraLineFragmentUsedRect
                        return NSRect(x: frame.minX + min(max(0, used.minX), frame.width),
                                      y: frame.minY + extra.minY, width: 1, height: min(lineHeight, extra.height))
                    }
                }
                let afterBreak = offset > 0 && raw.character(at: offset - 1) == 0x2028
                let character = min(max(0, offset - (affinity == .upstream && !afterBreak ? 1 : 0)), text.length - 1)
                let glyph = layout.glyphIndexForCharacter(at: character)
                guard glyph < layout.numberOfGlyphs else { return fallback }
                let points = insertionPoints(in: layout, at: character)
                let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                let x = points.indexes.firstIndex(of: offset).map { line.minX + points.positions[$0] } ?? used.maxX
                return NSRect(x: frame.minX + min(max(0, x), frame.width),
                              y: frame.minY + line.minY, width: 1, height: min(lineHeight, line.height))
            }
        }

        func selectionRects(for sourceRange: NSRange) -> [NSRect] {
            guard text.length > 0, sourceRange.length > 0 else { return [] }
            let start = min(text.length, max(0, sourceRange.location - hiddenOffsets.filter { $0 < sourceRange.location }.count))
            let endSource = NSMaxRange(sourceRange)
            let end = min(text.length, max(start, endSource - hiddenOffsets.filter { $0 < endSource }.count))
            guard end > start else { return [] }
            let charRange = NSRange(location: start, length: end - start)
            return withLayout { layout, container in
                let glyphRange = layout.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
                guard glyphRange.length > 0 else { return [] }
                var rects: [NSRect] = []
                layout.enumerateEnclosingRects(forGlyphRange: glyphRange, withinSelectedGlyphRange: glyphRange, in: container) { rect, _ in
                    if !rect.isEmpty {
                        rects.append(NSRect(x: frame.minX + rect.minX, y: frame.minY + rect.minY,
                                            width: rect.width, height: rect.height))
                    }
                }
                return rects
            }
        }

        func visibleText(for sourceRange: NSRange) -> String? {
            guard text.length > 0, sourceRange.length > 0 else { return nil }
            let start = min(text.length, max(0, sourceRange.location - hiddenOffsets.filter { $0 < sourceRange.location }.count))
            let endSource = NSMaxRange(sourceRange)
            let end = min(text.length, max(start, endSource - hiddenOffsets.filter { $0 < endSource }.count))
            guard end > start else { return nil }
            return (text.string as NSString).substring(with: NSRange(location: start, length: end - start))
        }

        private func withLayout<Result>(_ body: (NSLayoutManager, NSTextContainer) -> Result) -> Result {
            let storage = NSTextStorage(attributedString: text)
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: frame.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            container.lineBreakMode = .byWordWrapping
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            layout.ensureLayout(for: container)
            return withExtendedLifetime(storage) { body(layout, container) }
        }

        private func insertionPoints(in layout: NSLayoutManager, at character: Int) -> (positions: [CGFloat], indexes: [Int]) {
            let count = layout.getLineFragmentInsertionPoints(forCharacterAt: character, alternatePositions: false,
                                                               inDisplayOrder: false, positions: nil, characterIndexes: nil)
            var positions = Array(repeating: CGFloat.zero, count: count)
            var indexes = Array(repeating: 0, count: count)
            layout.getLineFragmentInsertionPoints(forCharacterAt: character, alternatePositions: false,
                                                  inDisplayOrder: false, positions: &positions, characterIndexes: &indexes)
            return (positions, indexes)
        }
    }

    static func cell(for attachment: NSTextAttachment?) -> Cell? {
        guard let attachment else { return nil }
        return (attachment as? TableAttachment)?.rowCell ?? (attachment.attachmentCell as? Cell)
    }

    static func attachment(from text: NSAttributedString, table: MarkdownLiveLayout.TableLine,
                           fit: MarkdownTableGeometry.Fit, header: Bool, theme: EditorTheme, font: NSFont) -> NSTextAttachment {
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let inset: CGFloat = 5
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        var height = lineHeight + 2 * inset
        let singleLine = singleLineHeights(for: font, lineHeight: lineHeight, options: options)
        let cells = table.cells.enumerated().map { column, cell -> Label in
            let label = NSMutableAttributedString(attributedString: text.attributedSubstring(from: cell.range))
            let rawString = label.string
            var hidden: [Int] = []
            var deleteRanges: [NSRange] = []
            var runStart = -1
            var utf16Index = 0
            var hasNonASCII = false
            var canFastMeasure = true
            for unit in rawString.utf16 {
                if unit == 0x2060 {
                    hidden.append(utf16Index)
                    if runStart < 0 { runStart = utf16Index }
                } else {
                    if runStart >= 0 {
                        deleteRanges.append(NSRange(location: runStart, length: utf16Index - runStart))
                        runStart = -1
                    }
                    if unit == 10 || unit == 13 || unit == 0x2028 || unit == 0xFFFC || (0xD800...0xDFFF).contains(unit) {
                        canFastMeasure = false
                    } else if unit >= 0x80 {
                        hasNonASCII = true
                    }
                }
                utf16Index += 1
            }
            if runStart >= 0 {
                deleteRanges.append(NSRange(location: runStart, length: utf16Index - runStart))
            }
            for range in deleteRanges.reversed() {
                label.deleteCharacters(in: range)
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            switch table.columns[column].alignment {
            case .left: paragraph.alignment = .left
            case .center: paragraph.alignment = .center
            case .right: paragraph.alignment = .right
            }
            label.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: label.length))
            let left = fit.columnEdges[column] + fit.padding
            let width = max(1, fit.columnEdges[column + 1] - fit.padding - left)
            let maxCharAdvance = hasNonASCII ? font.pointSize * 1.12 : font.pointSize * 0.72
            let labelHeight: CGFloat
            if label.length == 0 {
                labelHeight = lineHeight
            } else if canFastMeasure && CGFloat(label.length) * maxCharAdvance <= width - 2 {
                labelHeight = hasNonASCII ? singleLine.cjk : singleLine.ascii
            } else {
                labelHeight = max(lineHeight, ceil(label.boundingRect(
                    with: NSSize(width: width, height: .greatestFiniteMagnitude), options: options).height))
            }
            height = max(height, labelHeight + 2 * inset)
            return Label(text: label, frame: CGRect(x: left, y: inset, width: width, height: labelHeight),
                         hiddenOffsets: hidden, lineHeight: lineHeight)
        }
        let paint: (NSRect, CGContext) -> Void = { bounds, context in
            if header {
                theme.tableHeaderBackground.setFill()
                bounds.fill()
            }
            for label in cells {
                #if ROW_RASTER_PROBE
                context.saveGState()
                context.clip(to: label.frame)
                label.text.draw(with: label.frame, options: options)
                context.restoreGState()
                #else
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: label.frame).addClip()
                label.text.draw(with: label.frame, options: options)
                NSGraphicsContext.restoreGraphicsState()
                #endif
            }
            theme.tableBorder.setStroke()
            let path = NSBezierPath()
            path.lineWidth = 1
            for edge in fit.columnEdges {
                let x = min(bounds.maxX - 0.5, max(bounds.minX + 0.5, edge))
                path.move(to: CGPoint(x: x, y: 0))
                path.line(to: CGPoint(x: x, y: bounds.height))
            }
            if header {
                path.move(to: CGPoint(x: 0, y: 0.5))
                path.line(to: CGPoint(x: bounds.width, y: 0.5))
            }
            path.move(to: CGPoint(x: 0, y: bounds.height - 0.5))
            path.line(to: CGPoint(x: bounds.width, y: bounds.height - 0.5))
            path.stroke()
        }
        let rowSize = NSSize(width: fit.width, height: height)
        let cell = Cell(size: rowSize)
        #if REVISIT_PROBE
        cell.atlasStyle = (fit.columnEdges, theme.tableBorder, header ? theme.tableHeaderBackground : nil)
        #endif
        cell.paint = paint
        cell.labels = cells
        cell.resolveLinks = {
            cells.flatMap { label in
                linkRegions(in: label.text, width: label.frame.width).map { rect, url in
                    (rect.offsetBy(dx: label.frame.minX, dy: label.frame.minY), url)
                }
            }
        }
        return TableAttachment(rowCell: cell, rowSize: rowSize)
    }

    private final class TableAttachment: NSTextAttachment {
        let rowCell: Cell
        let rowSize: NSSize

        init(rowCell: Cell, rowSize: NSSize) {
            self.rowCell = rowCell
            self.rowSize = rowSize
            super.init(data: nil, ofType: nil)
            self.bounds = CGRect(origin: .zero, size: rowSize)
            self.attachmentCell = rowCell
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("TableAttachment is created programmatically.") }

        override func image(
            for bounds: CGRect,
            attributes: [NSAttributedString.Key: Any],
            location: any NSTextLocation,
            textContainer: NSTextContainer?
        ) -> NSImage? {
            let size = !bounds.isEmpty ? bounds.size : rowSize
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            guard let raster = rowCell.rasterImage(for: size, scale: scale) else { return nil }
            return NSImage(cgImage: raster, size: size)
        }

        override func attachmentBounds(
            for attributes: [NSAttributedString.Key: Any],
            location: any NSTextLocation,
            textContainer: NSTextContainer?,
            proposedLineFragment lineFrag: CGRect,
            position: CGPoint
        ) -> CGRect {
            let maxWidth = lineFrag.width > 0 ? lineFrag.width : rowSize.width
            let rawWidth = min(rowSize.width, maxWidth)
            // Rounding up can overflow the proposed line by a fraction of a
            // point. TextKit then repeats the attachment across wrapped lines.
            let width = (rawWidth * 2).rounded(.down) / 2
            let rawHeight = width > 0 && abs(width - rowSize.width) > 0.5 ? (rowSize.height * width / rowSize.width) : rowSize.height
            let height = (rawHeight * 2).rounded() / 2
            return CGRect(x: 0, y: 0, width: width, height: height)
        }
    }

    private static func linkRegions(in text: NSAttributedString, width: CGFloat) -> [(NSRect, URL)] {
        var links: [(NSRange, URL)] = []
        text.enumerateAttribute(linkAttribute, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let url = value as? URL { links.append((range, url)) }
        }
        guard !links.isEmpty else { return [] }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var regions: [(NSRect, URL)] = []
        for (characters, url) in links {
            let glyphs = layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
            layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, line, _ in
                let range = NSIntersectionRange(glyphs, line)
                guard range.length > 0 else { return }
                let bounds = layout.boundingRect(forGlyphRange: range, in: container).intersection(used)
                if !bounds.isEmpty { regions.append((bounds, url)) }
            }
        }
        return regions
    }
}
