import AppKit
import CoreText
import QuartzCore
import IOSurface

#if DRAG_PEAK_PROBE
private final class ReaderWindow: NSWindow {
    override func displayIfNeeded() {
        DragPeakProbe.enter(.display)
        defer { DragPeakProbe.leave() }
        super.displayIfNeeded()
    }
}
#else
private typealias ReaderWindow = NSWindow
#endif

/// Fixed-width, immutable document for the Release reader experiment. The editor is not mounted.
@MainActor
final class CoreTextReader: NSView {
    private struct PositionedLine {
        let line: CTLine
        let origin: CGPoint
    }

    private enum Content {
        case body(CTFrame, NSColor?, CGFloat, [PositionedLine]?)
        case row(MarkdownWrappedTableRow.Cell)
        case diagram(NSImage)
    }

    private struct Block {
        let source: NSRange
        let frame: CGRect
        let content: Content
    }

    private let optimized = !WorkspaceVerification.readerBaseline
    private let scale: CGFloat
    private let theme: EditorTheme
    let source: String
    private var blocks: [Block] = []
    // The layer owns its bitmap. Keep recent layers in place to avoid resubmission on revisits.
    private struct Surface {
        let layer: CALayer
        let bytes: Int
        var stamp: Int
    }
    private var cache: [Int: Surface] = [:]
    private let budget = 64 * 1024 * 1024
    private var bytes = 0
    private var stamp = 0
    private var visibleOnly = false
    private var lastRange: Range<Int> = 0..<0
    private var maxLayers = 0
    private var renders = 0
    private var hits = 0
    private var rows = 0
    private var diagrams = 0
    private var headings = 0
    private var failed = false
    private var diagramDraws = 0
    private var rowDraws = 0
    private var visibleUpdates = 0
    private var staged = 0
    private var trackedBounds: ClosedRange<CGFloat>?
    private var evictions = 0
    private let colors = CGColorSpace(name: CGColorSpace.sRGB)!

    override var isFlipped: Bool { true }

    init(source: String, width: CGFloat, window: NSWindow) {
        self.source = source
        scale = window.backingScaleFactor
        theme = EditorTheme.palette(for: AppPreferences.theme).resolved(for: window.effectiveAppearance)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 674))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.backgroundColor = theme.background.cgColor
    }

    required init?(coder: NSCoder) { nil }

    static func open(_ source: String, interactive: Bool) -> (NSWindow, CoreTextReader) {
        let width: CGFloat = 819
        let window = ReaderWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 674),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "iDraftReed · Core Text 阅读预览"
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        scroll.verticalScroller = EditorScroller()
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .legacy
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = false
        window.contentView = scroll
        scroll.tile()
        window.setContentSize(NSSize(width: width + scroll.bounds.width - scroll.contentSize.width, height: 674))
        scroll.tile()
        let reader = CoreTextReader(source: source, width: width, window: window)
        scroll.backgroundColor = reader.theme.background
        scroll.documentView = reader
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(reader, selector: #selector(updateViewport),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        WorkspaceVerification.positionTestWindow(window)
        if interactive { window.makeKeyAndOrderFront(nil) }
        return (window, reader)
    }

    // Measure the immutable document once. Allocate layers on first approach to the viewport.
    func prepare() async throws -> MarkdownLiveLayout {
        let layout = MarkdownLiveLayout(source)
        try WorkspaceVerification.require(layout.length <= MarkdownLiveLayout.maximumLength, "Reader input exceeds layout limit")
        let sources = Set(layout.lines.values.compactMap { $0.diagram?.source })
        for item in sources {
            MermaidPreview.shared.requestImage(for: item, owner: self) {}
        }
        defer { MermaidPreview.shared.cancelRequests(for: self) }
        if !sources.isEmpty {
            try await WorkspaceVerification.wait("Missing Mermaid output in reader") {
                sources.allSatisfy { MermaidPreview.shared.cachedImage(for: $0) != nil }
            }
        }
        let size = CGFloat(AppPreferences.editorFontSize)
        let width = bounds.width * 0.9
        let x = (bounds.width - width) / 2
        var top: CGFloat = 20
        var end = 0
        var tables: [[MarkdownLiveLayout.TableColumn]: MarkdownTableGeometry.RowLayout] = [:]
        func align(_ value: CGFloat) -> CGFloat { ceil(value * scale) / scale }
        func append(_ content: Content, _ range: NSRange, _ w: CGFloat, _ h: CGFloat) {
            let frame = CGRect(x: align(x), y: top, width: align(w), height: align(h))
            blocks.append(Block(source: range, frame: frame, content: content))
            top = frame.maxY
        }
        for line in layout.lines.values.sorted(by: { $0.range.location < $1.range.location }) {
            try WorkspaceVerification.require(line.range.location == end, "Noncontiguous Markdown lines")
            end = NSMaxRange(line.range)
            if let diagram = line.diagram, let key = diagram.source, let image = MermaidPreview.shared.cachedImage(for: key) {
                if line.range.location == diagram.opening {
                    let ratio = min(1, width / image.size.width, 660 / image.size.height)
                    top += 8
                    append(.diagram(image), diagram.range, image.size.width * ratio, image.size.height * ratio)
                    top += 8
                    diagrams += 1
                }
                continue
            }
            if line.role == .tableDivider || line.role == .setext { continue }
            if line.contentLength == 0 {
                top += ceil(size * 1.3)
                continue
            }
            var table: MarkdownTableGeometry.RowLayout?
            if let columns = line.table?.columns {
                if tables[columns] == nil {
                    tables[columns] = MarkdownTableGeometry.RowLayout(columns: columns, size: size, availableWidth: width, fillsWidth: true)
                }
                table = tables[columns]
            }
            let text = MarkdownLiveParagraph.project(line, size: size, theme: theme, tableLayout: table).text
            if let cell = MarkdownWrappedTableRow.cell(for: text.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment) {
                let extent = cell.cellSize()
                append(.row(cell), line.range, extent.width, extent.height)
                rows += 1
                continue
            }
            if case .heading = line.role { headings += 1 }
            let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            let content = text.attributedSubstring(from: NSRange(location: 0, length: line.contentLength))
            let setter = CTFramesetterCreateWithAttributedString(content)
            let area = CGSize(width: width, height: .greatestFiniteMagnitude)
            let range = CFRange(location: 0, length: content.length)
            let fit = CTFramesetterSuggestFrameSizeWithConstraints(setter, range, nil, area, nil)
            let height = align(fit.height + 2)
            let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: height), transform: nil)
            let frame = CTFramesetterCreateFrame(setter, range, path, nil)
            try WorkspaceVerification.require(CTFrameGetVisibleStringRange(frame).length == content.length,
                                              "Clipped reader text at UTF-16 offset \(line.range.location)")
            top += align(style?.paragraphSpacingBefore ?? 0)
            let fill = line.codePart == nil ? nil : theme.codeBackground
            // Keep the original CTFrame and its line breaks. Clip tall paragraphs at
            // device-aligned boundaries so the next tracking tick can draw just one band.
            let lines = CTFrameGetLines(frame) as! [CTLine]
            var start = line.range.location
            var offset: CGFloat = 0
            var firstLine = 0
            var origins: [CGPoint] = []
            let split = optimized && lines.count > 5
            let keepLines = WorkspaceVerification.readerLines || (WorkspaceVerification.batchReader && lines.count >= 4)
            if !lines.isEmpty && (split || keepLines) {
                origins = Array(repeating: .zero, count: lines.count)
                CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
            }
            func appendBand(until endLine: Int, sourceEnd: Int, bottom: CGFloat) {
                // Retain the shaped lines and baselines from this exact frame. Keep the
                // frame itself for the reference renderer used by the pixel check.
                // A glyph (especially emoji or a combining mark) may extend beyond
                // its typographic descent. Include the neighbor only if ink can cross.
                var range = firstLine..<endLine
                if keepLines && split {
                    func ink(_ index: Int) -> CGRect {
                        CTLineGetBoundsWithOptions(lines[index], .useGlyphPathBounds)
                            .offsetBy(dx: 0, dy: origins[index].y).insetBy(dx: 0, dy: -1 / scale)
                    }
                    if firstLine > 0, ink(firstLine - 1).minY < height - offset {
                        range = (firstLine - 1)..<endLine
                    }
                    if endLine < lines.count, ink(endLine).maxY > height - bottom {
                        range = range.lowerBound..<(endLine + 1)
                    }
                }
                let positioned = keepLines ? range.map {
                    PositionedLine(line: lines[$0], origin: origins[$0])
                } : nil
                #if DRAG_PEAK_PROBE
                if checkReuse {
                    projectedLines[blocks.count] = (firstLine..<endLine).map { i in
                        let r = CTLineGetStringRange(lines[i])
                        return (content.string as NSString).substring(with: NSRange(location: r.location, length: r.length))
                    }
                }
                #endif
                append(.body(frame, fill, bottom - height, positioned),
                       NSRange(location: start, length: sourceEnd - start), width, bottom - offset)
                firstLine = endLine
                offset = bottom
                start = sourceEnd
            }
            if split {
                for i in stride(from: 4, to: lines.count - 1, by: 4) {
                    let next = line.range.location + CTLineGetStringRange(lines[i]).location
                    var descent: CGFloat = 0
                    CTLineGetTypographicBounds(lines[i - 1], nil, &descent, nil)
                    let cut = align(height - origins[i - 1].y + descent)
                    guard cut > offset, cut < height, next > start else { continue }
                    appendBand(until: i, sourceEnd: next, bottom: cut)
                }
            }
            appendBand(until: lines.count, sourceEnd: NSMaxRange(line.range), bottom: height)
            top += align(style?.paragraphSpacing ?? 0)
        }
        try WorkspaceVerification.require(end == layout.length && headings == layout.headings.count,
                                          "Reader did not cover all source lines or headings")
        try WorkspaceVerification.require(zip(blocks, blocks.dropFirst()).allSatisfy {
            NSMaxRange($0.source) <= $1.source.location && $0.frame.maxY <= $1.frame.minY
        }, "Overlapping reader blocks")
        try WorkspaceVerification.require(diagrams >= sources.count, "Missing reader diagrams")
        setFrameSize(CGSize(width: bounds.width, height: max(674, top + 20)))
        updateViewport()
        return layout
    }

    private func bitmap(_ size: CGSize) -> CGContext? {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard w > 0, h > 0, w <= 8192, h <= 8192,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: colors,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        return context
    }

    // Writable only until the last draw. A cancelled two-part draw releases
    // the lock without publishing the unfinished surface to Core Animation.
    private final class SharedBitmap {
        private static let profile = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList()
        let pixels: IOSurface
        let context: CGContext
        private var locked = true

        init?(size: CGSize, scale: CGFloat, space: CGColorSpace, available: Int) {
            let w = Int(size.width * scale), h = Int(size.height * scale)
            guard let profile = Self.profile, w > 0, h > 0, w <= 8192, h <= 8192,
                  w * h * 4 <= available,
                  let pixels = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4,
                                                      .pixelFormat: UInt32(0x42475241)]),
                  IOSurfaceGetAllocSize(pixels) <= available, pixels.lock(options: [], seed: nil) == 0
            else { return nil }
            guard let context = CGContext(data: pixels.baseAddress, width: w, height: h, bitsPerComponent: 8,
                    bytesPerRow: pixels.bytesPerRow, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else {
                pixels.unlock(options: [], seed: nil)
                return nil
            }
            IOSurfaceSetValue(pixels, kIOSurfaceColorSpace, profile)
            context.scaleBy(x: scale, y: scale)
            self.context = context
            self.pixels = pixels
        }

        func finish() -> IOSurface {
            context.flush()
            pixels.unlock(options: [], seed: nil)
            locked = false
            return pixels
        }

        deinit {
            if locked { pixels.unlock(options: [], seed: nil) }
        }
    }

    #if READER_GLYPH_PROBE
    private var rasterOrder: [Int] = []
    private var beforeDrag: [Int] = []
    private var dragOrder: [Int] = []
    private var splitDraws = Set<Int>()
    private var drawCPU: [Int: UInt64] = [:]
    #endif

    private var sharedRows = 0
    private var sharedBodies = 0

    // One private bitmap for the entire block. Preserve the CTFrame's exact line
    // positions, draw in order and publish only after all lines are complete.
    private final class BodyBatch {
        let index: Int
        let context: CGContext
        let lines: [PositionedLine]
        let shared: SharedBitmap?
        var next = 0
        let started = ProcessInfo.processInfo.systemUptime

        init(index: Int, context: CGContext, lines: [PositionedLine], shared: SharedBitmap?) {
            self.shared = shared
            self.index = index
            self.context = context
            self.lines = lines
        }

        func draw(_ count: Int) {
            #if DRAG_PEAK_PROBE
            DragPeakProbe.enter(.frameDraw)
            defer { DragPeakProbe.leave() }
            #endif
            let limit = min(next + count, lines.count)
            while next < limit {
                context.textPosition = lines[next].origin
                CTLineDraw(lines[next].line, context)
                next += 1
            }
        }
    }

    private var pendingBody: BodyBatch?
    private var outstanding: [Int] = []
    private let leadLimit = 4
    private var peakLead = 0
    private var batchedBodies = 0
    private var partialDraws = 0
    private var forcedFinishes = 0
    private var cancelledBodies = 0

    private func beginBatch(_ index: Int, useSurface: Bool = false) -> BodyBatch? {
        let block = blocks[index]
        // The band carries its original translation and any neighboring lines
        // whose ink crosses the clip. Keep code backgrounds on the normal path.
        guard case .body(_, nil, let translation, let lines?) = block.content,
              lines.count >= 4 else { return nil }
        let shared = useSurface ? SharedBitmap(size: block.frame.size, scale: scale, space: colors, available: budget - bytes) : nil
        guard let context = shared?.context ?? bitmap(block.frame.size) else { return nil }
        context.translateBy(x: 0, y: translation)
        return BodyBatch(index: index, context: context, lines: lines, shared: shared)
    }

    private func cancelBatch() {
        if pendingBody != nil { cancelledBodies += 1 }
        pendingBody = nil
    }

    private func raster(_ block: Block, reference: Bool = false) -> CGImage? {
        let size = block.frame.size
        if case .row(let cell) = block.content {
            rowDraws += 1
            return cell.rasterImage(for: size, scale: scale)
        }
        #if DRAG_PEAK_PROBE
        if case .body = block.content { DragPeakProbe.enter(.body) }
        defer { if case .body = block.content { DragPeakProbe.leave() } }
        #endif
        guard let context = bitmap(size) else { return nil }
        draw(block, in: context, reference: reference)
        #if DRAG_PEAK_PROBE
        if case .body = block.content { DragPeakProbe.enter(.bodyImage) }
        defer { if case .body = block.content { DragPeakProbe.leave() } }
        #endif
        return context.makeImage()
    }

    private func draw(_ block: Block, in context: CGContext, reference: Bool) {
        let size = block.frame.size
        let rect = CGRect(origin: .zero, size: size)
        switch block.content {
        case .body(let frame, let fill, let translation, let lines):
            // Opt-in only: retain CTFrame geometry and antialiasing, but reduce the
            // number of horizontal glyph phases rasterized on Retina displays.
            if (WorkspaceVerification.gridReader || WorkspaceVerification.glyphReader) && scale >= 2 && !reference {
                context.setAllowsFontSubpixelPositioning(false)
                context.setShouldSubpixelPositionFonts(false)
                if WorkspaceVerification.glyphReader {
                    // Keep antialiasing. Smoothing changes ink weight, so the
                    // experimental mode must use the same policy on every visit.
                    context.setAllowsFontSmoothing(false)
                    context.setShouldSmoothFonts(false)
                }
            }
            if let fill { context.setFillColor(fill.cgColor); context.fill(rect) }
            context.translateBy(x: 0, y: translation)
            #if DRAG_PEAK_PROBE
            DragPeakProbe.enter(.frameDraw)
            defer { DragPeakProbe.leave() }
            #endif
            if let lines, WorkspaceVerification.readerLines, !reference {
                for item in lines {
                    context.textPosition = item.origin
                    CTLineDraw(item.line, context)
                }
            } else {
                CTFrameDraw(frame, context)
            }
        case .diagram(let image):
            diagramDraws += 1
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
        case .row: return
        }
    }

    private func firstBlock(endingAfter y: CGFloat) -> Int {
        var low = 0, high = blocks.count
        while low < high {
            let mid = (low + high) / 2
            if blocks[mid].frame.maxY <= y { low = mid + 1 } else { high = mid }
        }
        return low
    }

    // A light first-pass trace. Store numbers during tracking, classify and print only
    // after the last CPU sample. Clip visits and prefetches share the same time base.
    private struct Paint {
        let index: Int
        let staged: Bool
        let visit: Int
        let start, end, cpuMS: Double
    }
    private var slices: [(Int, Double, Double, Double)] = []
    private var tracing = false
    private var visits: [(time: Double, rect: CGRect)] = []
    private var paints: [Paint] = []

    #if DRAG_PEAK_PROBE
    private let checkReuse = WorkspaceVerification.surfaceReader &&
        ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_READER_TRACE"] == "1"
    private var projectedLines: [Int: [String]] = [:]
    private var initialBlocks: [Int] = []

    // Deliberately ignore style, device phase and width for an optimistic
    // upper bound. Never use these strings as keys to serve cached pixels.
    private func reportLineReuse() {
        var seen = Set<String>()
        func count(_ index: Int, _ phase: String) {
            var texts: [String] = []
            let kind: String
            switch blocks[index].content {
            case .body:
                kind = "body"
                texts = projectedLines[index] ?? []
            case .row(let row):
                kind = "row"
                for (label, rect) in row.atlasLabels where label.length > 0 {
                    let storage = NSTextStorage(attributedString: label)
                    let manager = NSLayoutManager()
                    let container = NSTextContainer(size: CGSize(width: rect.width, height: .greatestFiniteMagnitude))
                    container.lineFragmentPadding = 0
                    manager.addTextContainer(container)
                    storage.addLayoutManager(manager)
                    let range = manager.glyphRange(for: container)
                    manager.enumerateLineFragments(forGlyphRange: range) { _, _, _, glyphs, _ in
                        let chars = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                        texts.append((label.string as NSString).substring(with: chars))
                    }
                }
            case .diagram: return
            }
            var total = 0, repeated = 0, units = 0, reusedUnits = 0
            for raw in texts {
                let line = raw.replacingOccurrences(of: "\u{2060}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty { continue }
                total += 1
                units += line.utf16.count
                if seen.contains(line) {
                    repeated += 1
                    reusedUnits += line.utf16.count
                }
                seen.insert(line)
            }
            WorkspaceVerification.log("lineReuse phase=\(phase) index=\(index) kind=\(kind) lines=\(total) repeats=\(repeated) units=\(units) repeatedUnits=\(reusedUnits)")
        }
        for i in initialBlocks { count(i, "cached") }
        for paint in paints { count(paint.index, "pass1") }
    }
    #endif

    func startPaintTrace() {
        #if DRAG_PEAK_PROBE
        if checkReuse { initialBlocks = cache.keys.sorted() }
        #endif
        guard let clip = enclosingScrollView?.contentView.bounds else { return }
        visits.reserveCapacity(128)
        paints.reserveCapacity(128)
        visits.append((WorkspaceVerification.time(), clip))
        tracing = true
    }

    func finishPaintTrace(origin: Double) {
        guard tracing else { return }
        tracing = false
        for (index, start, end, cpu) in slices {
            WorkspaceVerification.log(String(format: "partialBody index=%d start=%.4f end=%.4f cpu=%.4f",
                index, (start-origin)*1000, (end-origin)*1000, cpu))
        }
        slices.removeAll()
        for paint in paints {
            #if DRAG_PEAK_PROBE
            DragPeakProbe.reportPaint(index: paint.index, start: paint.start, end: paint.end)
            #endif
            let block = blocks[paint.index]
            let clip = visits[paint.visit].rect
            let kind: String
            switch block.content {
            case .body: kind = "body"
            case .row: kind = "row"
            case .diagram: kind = "diagram"
            }
            let visible = clip.intersects(block.frame)
            let cause = paint.staged ? "prefetch" : (visible ? "visible" : "margin")
            let first = visits[paint.visit...].first { $0.rect.intersects(block.frame) }
            let entry = first.map { max(0, ($0.time - origin) * 1000) } ?? -1
            WorkspaceVerification.log(String(format:
                "paint index=%d type=%@ cause=%@ offset=%d length=%d y=%.1f height=%.1f clipY=%.1f start=%.4f end=%.4f cpu=%.4f entry=%.4f",
                paint.index, kind, cause, block.source.location, block.source.length, block.frame.minY,
                block.frame.height, clip.minY, (paint.start-origin)*1000, (paint.end-origin)*1000, paint.cpuMS, entry))
        }
        #if DRAG_PEAK_PROBE
        if checkReuse { reportLineReuse() }
        #endif
        visits.removeAll()
        paints.removeAll()
    }

    private func mount(_ index: Int, on root: CALayer, prefetch: Bool = false, allowBatch: Bool = false) {
        let start = tracing ? WorkspaceVerification.time() : 0
        let cpu = tracing ? clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) : 0
        let block = blocks[index]
        #if READER_GLYPH_PROBE
        let drawStart = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        #endif
        let direct = WorkspaceVerification.surfaceReader
        if allowBatch && pendingBody == nil { pendingBody = beginBatch(index, useSurface: direct) }
        let contents: AnyObject
        let cost: Int
        if let batch = pendingBody, batch.index == index {
            if !prefetch { forcedFinishes += 1 }
            // One split only. Finishing a partly drawn bitmap never replays a line.
            batch.draw(prefetch && batch.next == 0 ? batch.lines.count / 2 : batch.lines.count)
            if batch.next < batch.lines.count {
                #if READER_GLYPH_PROBE
                drawCPU[index, default: 0] += clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - drawStart
                splitDraws.insert(index)
                #endif
                partialDraws += 1
                if tracing {
                    let elapsed = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e6
                    slices.append((index, start, WorkspaceVerification.time(), elapsed))
                }
                return
            }
            pendingBody = nil
            if let shared = batch.shared {
                contents = shared.finish()
                cost = IOSurfaceGetAllocSize(shared.pixels)
                sharedBodies += 1
            } else {
                guard let image = batch.context.makeImage() else { failed = true; return }
                contents = image
                cost = image.bytesPerRow * image.height
            }
            batchedBodies += 1
        } else if direct, case .body = block.content,
                  let shared = SharedBitmap(size: block.frame.size, scale: scale, space: colors, available: budget - bytes) {
            draw(block, in: shared.context, reference: false)
            contents = shared.finish()
            cost = IOSurfaceGetAllocSize(shared.pixels)
            sharedBodies += 1
        } else {
            guard let image = raster(block) else { failed = true; return }
            if direct, case .row(let cell) = block.content, let pixels = cell.rowSurface {
                contents = pixels
                cost = IOSurfaceGetAllocSize(pixels)
                sharedRows += 1
            } else {
                contents = image
                cost = image.bytesPerRow * image.height
            }
        }
        #if READER_GLYPH_PROBE
        drawCPU[index, default: 0] += clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - drawStart
        rasterOrder.append(index)
        #endif
        #if DRAG_PEAK_PROBE
        if case .row = block.content { DragPeakProbe.enter(.mountRow) }
        else { DragPeakProbe.enter(.mountBody) }
        #endif
        let surface = CALayer()
        surface.frame = block.frame
        surface.contentsScale = scale
        surface.contents = contents
        root.addSublayer(surface)
        cache[index] = Surface(layer: surface, bytes: cost, stamp: stamp)
        bytes += cost
        renders += 1
        #if DRAG_PEAK_PROBE
        DragPeakProbe.leave()
        #endif
        if tracing {
            let spent = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e6
            paints.append(Paint(index: index, staged: prefetch, visit: visits.count - 1,
                                start: start, end: WorkspaceVerification.time(), cpuMS: spent))
        }
    }

    // A host which already owns a refresh timer can drive the same tracking callback.
    var hasRefreshDriver = false
    private(set) var refreshThumb: (() -> Void)?
    private(set) var fineMoves = 0
    private(set) var cachedMoves = 0
    private(set) var fellBack = false
    private var translationOrigin: CGFloat?
    var translatedY: CGFloat? {
        guard let origin = translationOrigin, let layer else { return nil }
        return origin - layer.sublayerTransform.m42
    }

    // The document is immutable. A covered span remains valid until we resume native
    // scrolling, since neither mounting nor eviction runs while translating the layers.
    private func covers(_ range: ClosedRange<CGFloat>, height: CGFloat) -> Bool {
        var i = firstBlock(endingAfter: range.lowerBound - 48)
        while i < blocks.count, blocks[i].frame.minY < range.upperBound + height + 48 {
            guard let item = cache[i], item.layer.superlayer === layer, item.layer.contents != nil else { return false }
            i += 1
        }
        return true
    }

    private func translate(from origin: CGFloat, to y: CGFloat, thumb: EditorScroller,
                           knob: CGRect, slope: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        translationOrigin = origin
        layer?.sublayerTransform = CATransform3DMakeTranslation(0, origin - y, 0)
        let delta = (y - origin) / abs(slope) * (thumb.isFlipped ? 1 : -1)
        thumb.moveCachedThumb(to: ((knob.minY + delta) * scale).rounded() / scale + knob.height / 2)
        CATransaction.commit()
    }

    // Mount missing blocks and move their parent in one transaction. While
    // translating, the clip view still reports the original scroll position.
    private func panViewport(from origin: CGFloat, to y: CGFloat, in clip: NSClipView,
                             thumb: EditorScroller, knob: CGRect, slope: CGFloat) {
        var target = clip.bounds
        target.origin.y = y
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mountViewport(in: target)
        translate(from: origin, to: y, thumb: thumb, knob: knob, slope: slope)
        CATransaction.commit()
    }

    private func synchronize(to y: CGFloat, scroll: NSScrollView, bar: NSScroller) {
        let clip = scroll.contentView
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if translationOrigin != nil {
            layer?.sublayerTransform = CATransform3DIdentity
            translationOrigin = nil
            bar.needsDisplay = true
        }
        if y != clip.bounds.minY {
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
            scroll.reflectScrolledClipView(clip)
        }
        CATransaction.commit()
    }

    // Retain the native clip and scroll bar for accessibility, wheel events
    // and track clicks. Only a direct legacy knob drag enters this path.
    func dragReaderKnob(_ event: NSEvent, thumb: EditorScroller) -> Bool {
        guard let window, let scroll = enclosingScrollView, layer != nil,
              scroll.verticalScroller === thumb, refreshThumb == nil else { return false }
        let clip = scroll.contentView
        let knob = thumb.rect(for: .knob)
        let distance = thumb.rect(for: .knobSlot).height - knob.height
        let extent = bounds.height - clip.bounds.height
        guard extent > 0, distance > 0 else { return false }
        let origin = clip.bounds.minY
        let engine = ReaderScrollEngine(start: origin, anchor: event.locationInWindow.y, extent: extent,
            slope: (thumb.isFlipped ? -extent : extent) / distance, scale: scale, height: clip.bounds.height)
        let prior = trackedBounds ?? origin...origin
        var covered = trackedBounds != nil && prior.contains(origin) && covers(prior, height: clip.bounds.height)
        var reached = origin...origin
        var displayed = origin
        cachedMoves = 0
        fineMoves = 0
        fellBack = false
        func refresh() {
            guard let step = engine.nextStep() else { return }
            let before = self.renders
            if step.reversed || !step.fast { self.cancelBatch() }
            if step.move {
                displayed = step.position
                reached = min(reached.lowerBound, displayed)...max(reached.upperBound, displayed)
                if covered && !prior.contains(displayed) {
                    covered = false
                    self.fellBack = true
                }
                if covered {
                    self.translate(from: origin, to: displayed, thumb: thumb, knob: knob, slope: engine.slope)
                } else {
                    self.visibleOnly = step.fast
                    self.panViewport(from: origin, to: displayed, in: clip, thumb: thumb, knob: knob, slope: engine.slope)
                    self.visibleOnly = false
                }
                self.cachedMoves += 1
                if !step.fast { self.fineMoves += 1 }
            }
            guard !covered else { return }
            var rect = clip.bounds
            rect.origin.y = displayed
            self.outstanding.removeAll { self.blocks[$0].frame.intersects(rect) }
            guard step.fast && self.renders == before else { return }
            self.stageNeighbor(forward: step.delta > 0, clip: rect, ahead: rect.height,
                               through: nil, stride: abs(step.delta) * (step.move ? 1 : 2))
        }
        var timer: Timer?
        if hasRefreshDriver {
            refreshThumb = refresh
        } else {
            let t = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
                MainActor.assumeIsolated { refresh() }
            }
            RunLoop.main.add(t, forMode: .eventTracking)
            timer = t
        }
        let end = engine.track(window: window)
        timer?.invalidate()
        refreshThumb = nil
        cancelBatch()
        outstanding.removeAll(keepingCapacity: true)
        synchronize(to: end, scroll: scroll, bar: thumb)
        updateViewport()
        trackedBounds = min(prior.lowerBound, reached.lowerBound, end)...max(prior.upperBound, reached.upperBound, end)
        return true
    }

    // Track the native thumb, but avoid asking AppKit to move it for every raw event.
    // Reflect the actual clip position and synchronously apply the release point.
    func trackThumb(with event: NSEvent, in bar: NSScroller) -> Bool {
        guard optimized, let window, let scroll = enclosingScrollView, bar.scrollerStyle == .legacy else { return false }
        let clip = scroll.contentView
        let distance = bar.rect(for: .knobSlot).height - bar.rect(for: .knob).height
        let extent = bounds.height - clip.bounds.height
        guard distance > 0, extent > 0 else { return false }
        let anchor = event.locationInWindow.y
        let slope = (bar.isFlipped ? -extent : extent) / distance
        let initial = clip.bounds.minY
        cachedMoves = 0
        fellBack = false
        let knob = bar.rect(for: .knob)
        var cached: EditorScroller?
        if WorkspaceVerification.cachedReader, let trackedBounds, trackedBounds.contains(initial),
           layer != nil, covers(trackedBounds, height: clip.bounds.height) {
            cached = bar as? EditorScroller
        }
        fineMoves = 0
        var decideOnFirstMotion = cached != nil && WorkspaceVerification.trackingReader
        var coalesce = false
        let fastThreshold = clip.bounds.height / 24
        var lastPresented = initial
        var pending: CGFloat?
        func position(_ mouseY: CGFloat) -> CGFloat {
            let target = initial + (mouseY - anchor) * slope
            return min(extent, max(0, (target * scale).rounded() / scale))
        }
        var skipped = false
        let priorStamp = stamp
        let initialRenders = renders
        let paceCold = cached == nil && WorkspaceVerification.coldReader
        let demand = cached == nil && WorkspaceVerification.demandReader
        let batching = demand && WorkspaceVerification.batchReader
        let panThumb = WorkspaceVerification.panReader && demand && layer != nil ? bar as? EditorScroller : nil
        var nextStage = 0.0
        var lastDirection: Bool?
        var sustainedTravel: CGFloat = 0
        var travelled = initial...initial
        let previous = trackedBounds ?? travelled
        defer {
            trackedBounds = min(previous.lowerBound, travelled.lowerBound)...max(previous.upperBound, travelled.upperBound)
        }
        func present(_ y: CGFloat, releasing: Bool = false) {
            let current = coalesce && cached != nil ? lastPresented : (translatedY ?? clip.bounds.minY)
            guard y != current || (releasing && translationOrigin != nil) else { return }
            #if DRAG_PEAK_PROBE
            DragPeakProbe.enter(.action)
            defer { DragPeakProbe.leave() }
            #endif
            travelled = min(travelled.lowerBound, y)...max(travelled.upperBound, y)
            if let thumb = panThumb {
                if releasing {
                    synchronize(to: y, scroll: scroll, bar: bar)
                } else {
                    panViewport(from: initial, to: y, in: clip, thumb: thumb, knob: knob, slope: slope)
                    cachedMoves += 1
                }
                return
            }
            if let thumb = cached {
                if !releasing && previous.contains(y) {
                    translate(from: initial, to: y, thumb: thumb, knob: knob, slope: slope)
                    if coalesce {
                        fineMoves += 1
                        lastPresented = y
                    }
                    cachedMoves += 1
                    return
                }
                fellBack = !previous.contains(y)
                cached = nil
                synchronize(to: y, scroll: scroll, bar: bar)
                return
            }
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
            scroll.reflectScrolledClipView(clip)
        }
        func refresh() {
            #if DRAG_PEAK_PROBE
            DragPeakProbe.enter(.refresh)
            defer { DragPeakProbe.leave() }
            #endif
            guard let value = pending else { return }
            let y = coalesce ? position(value) : value
            // The previous cached position is exact until we hand control back to AppKit.
            if coalesce && (cached == nil || !previous.contains(y) || abs(y - lastPresented) > fastThreshold) {
                // The pending value changes units when we return to native tracking.
                pending = y
                coalesce = false
            }
            let covered = coalesce
            let delta = y - (covered ? lastPresented : (self.translatedY ?? clip.bounds.minY))
            let fast = abs(delta) > (covered ? fastThreshold : clip.bounds.height / 24)
            let before = self.renders
            let tickStart = covered ? 0 : ProcessInfo.processInfo.systemUptime
            // Include Quartz worker CPU, which wall time alone can undercount substantially.
            let meter = paceCold && fast
            let startCPU = meter ? clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) : 0
            if fast && !skipped {
                skipped = true
            } else {
                skipped = false
                pending = nil
                if demand && fast {
                    // The clip notification is synchronous. Never combine a visible
                    // miss with a second draw for the offscreen margin.
                    self.visibleOnly = true
                    present(y)
                    self.visibleOnly = false
                } else {
                    present(y)
                }
            }
            if covered { return }
            // A warm revisit must not extend the cache past a previously visited endpoint.
            let exploring = !previous.contains(y) || before > initialRenders
            if batching {
                var bounds = clip.bounds
                if panThumb != nil, let current = self.translatedY { bounds.origin.y = current }
                // Credits are returned only when the clip actually reaches a block.
                // Reversing or waiting cannot accumulate unlimited speculative work.
                self.outstanding.removeAll { self.blocks[$0].frame.intersects(bounds) }
                let forward = delta > 0
                if !fast || lastDirection != forward { self.cancelBatch() }
                lastDirection = forward
                if fast && exploring && before == self.renders {
                    let step = abs(delta) * (skipped ? 2 : 1)
                    self.stageNeighbor(forward: forward, clip: bounds, ahead: bounds.height,
                                       through: nil, stride: step)
                }
                return
            }
            if paceCold, !skipped {
                let forward = delta > 0
                if !fast || lastDirection != forward { sustainedTravel = 0 }
                if fast { sustainedTravel += abs(delta) }
                lastDirection = forward
            }
            if fast && exploring && before == self.renders {
                let due = tickStart >= nextStage
                if due || meter {
                    let bounds = clip.bounds
                    // Extend only through an existing cached stretch, never through
                    // the new speculative layers created by this drag.
                    let sustained = meter && sustainedTravel >= bounds.height / 3
                    let forward = delta > 0
                    let ahead = meter ? (due ? bounds.height / 2 : bounds.height / 4) : bounds.height
                    self.stageNeighbor(forward: forward, clip: bounds, ahead: ahead,
                                       through: sustained && due ? priorStamp : nil)
                }
            }
            if self.renders > before {
                // Limit speculative work following an expensive tick; visible work always wins.
                if meter {
                    let cpu = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - startCPU) / 1e9
                    // Carry fractional display periods across ticks, never bank a long idle period.
                    let start = min(tickStart, max(nextStage, tickStart - 1.0 / 60))
                    nextStage = start + min(0.06, max(1.0 / 48, cpu * 9))
                } else {
                    let spent = ProcessInfo.processInfo.systemUptime - tickStart
                    nextStage = tickStart + min(0.06, spent * 6)
                }
            }
        }
        var timer: Timer?
        if (cached != nil || panThumb != nil) && hasRefreshDriver {
            refreshThumb = refresh
        } else {
            let clock = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
                MainActor.assumeIsolated { refresh() }
            }
            RunLoop.main.add(clock, forMode: .eventTracking)
            timer = clock
        }
        defer {
            timer?.invalidate()
            refreshThumb = nil
            if batching {
                cancelBatch()
                outstanding.removeAll(keepingCapacity: true)
            }
            // Restore the normal 48 pt guard even if mouse-up did not move the clip.
            if demand { updateViewport() }
        }
        bar.needsDisplay = true
        while true {
            #if DRAG_PEAK_PROBE
            // Measures CPU inside nextEvent, excluding scoped nested callbacks and time asleep.
            DragPeakProbe.enter(.nextEvent)
            #endif
            let event = coalesce
                ? window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp])
                : window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                   until: .distantFuture, inMode: .eventTracking, dequeue: true)
            #if DRAG_PEAK_PROBE
            DragPeakProbe.leave()
            #endif
            guard let input = event else { break }
            #if DRAG_PEAK_PROBE
            DragPeakProbe.received(input)
            DragPeakProbe.enter(.coordinates)
            defer { DragPeakProbe.leave() }
            #endif
            let mouseY = input.locationInWindow.y
            if input.type == .leftMouseUp {
                present(position(mouseY), releasing: true)
                bar.needsDisplay = true
                return true
            }
            // Decide from motion, never from the replay phase. Fast gestures keep the
            // original loop. An accelerating fine drag exits it on the next refresh.
            if decideOnFirstMotion {
                coalesce = abs((mouseY - anchor) * slope) < fastThreshold
                decideOnFirstMotion = false
            }
            // Overwrite any queued motion before converting and rounding to document pixels.
            pending = coalesce ? mouseY : position(mouseY)
        }
        let final = pending.map { coalesce ? position($0) : $0 }
        present(final ?? translatedY ?? clip.bounds.minY, releasing: true)
        return true
    }

    // Only on a fast tracking tick with no visible work. Never evict visible content,
    // and leave no asynchronous job behind on release.
    private func stageNeighbor(forward: Bool, clip: CGRect, ahead: CGFloat, through priorStamp: Int?, stride: CGFloat = 0) {
        guard let root = layer, bytes < budget else { return }
        var limit = ahead
        var i = forward ? lastRange.upperBound : lastRange.lowerBound - 1
        while blocks.indices.contains(i) {
            let frame = blocks[i].frame
            let gap = forward ? frame.minY - clip.maxY : clip.minY - frame.maxY
            guard gap <= limit else { return }
            if let entry = cache[i] {
                if let priorStamp, entry.stamp <= priorStamp {
                    limit = min(clip.height * 2, gap + frame.height + ahead)
                }
            } else {
                let cost = Int(frame.width * scale) * Int(frame.height * scale) * 4
                guard bytes + cost <= budget else { return }
                var allowBatch = false
                if stride > 0 {
                    if let pendingBody, pendingBody.index != i { cancelBatch() }
                    if !outstanding.contains(i) {
                        guard outstanding.count < leadLimit else { return }
                        outstanding.append(i)
                        peakLead = max(peakLead, outstanding.count)
                    }
                    // If there is enough runway, separate the two expensive draws.
                    // The distance check takes precedence when the user accelerates.
                    if let batch = pendingBody, gap >= 2 * stride,
                       ProcessInfo.processInfo.systemUptime - batch.started < 0.05 { return }
                    allowBatch = gap > stride
                }
                #if DRAG_PEAK_PROBE
                DragPeakProbe.enter(.viewport)
                defer { DragPeakProbe.leave() }
                #endif
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                defer { CATransaction.commit() }
                stamp += 1
                mount(i, on: root, prefetch: true, allowBatch: allowBatch)
                if cache[i] != nil {
                    maxLayers = max(maxLayers, cache.count)
                    staged += 1
                }
                return
            }
            i += forward ? 1 : -1
        }
    }

    @objc private func updateViewport() {
        guard let clip = enclosingScrollView?.contentView.bounds else { return }
        var target = clip
        if WorkspaceVerification.panReader, let y = translatedY { target.origin.y = y }
        mountViewport(in: target)
    }

    private func mountViewport(in clip: CGRect) {
        guard let root = layer, !blocks.isEmpty else { return }
        #if DRAG_PEAK_PROBE
        DragPeakProbe.enter(.viewport)
        defer { DragPeakProbe.leave() }
        #endif
        if tracing { visits.append((WorkspaceVerification.time(), clip)) }
        visibleUpdates += 1
        let padding: CGFloat = visibleOnly ? 0 : 48
        let first = firstBlock(endingAfter: clip.minY - padding)
        var last = first
        while last < blocks.count && blocks[last].frame.minY < clip.maxY + padding { last += 1 }
        let range = first..<last
        guard range != lastRange else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for i in range where !lastRange.contains(i) {
            stamp += 1
            if cache[i] != nil {
                cache[i]?.stamp = stamp
                hits += 1
            } else {
                mount(i, on: root)
            }
        }
        // A viewport must remain complete even when its own bitmaps exceed the cache budget.
        while bytes > budget {
            guard let victim = cache.lazy.filter({ !range.contains($0.key) }).min(by: { $0.value.stamp < $1.value.stamp }),
                  let entry = cache.removeValue(forKey: victim.key) else { break }
            entry.layer.removeFromSuperlayer()
            bytes -= entry.bytes
            evictions += 1
        }
        maxLayers = max(maxLayers, cache.count)
        lastRange = range
    }

    func report(_ name: String) throws {
        #if READER_GLYPH_PROBE
        if name == "scroll" { beforeDrag = rasterOrder }
        if name == "pass1" { dragOrder = rasterOrder }
        #endif
        guard let clip = enclosingScrollView?.contentView.bounds else { throw CocoaError(.fileReadUnknown) }
        let visible = blocks.indices.filter { blocks[$0].frame.intersects(clip) }
        try WorkspaceVerification.require(!failed && visible.allSatisfy { i in
            guard let surface = cache[i]?.layer, surface.contents != nil, surface.superlayer === layer else { return false }
            return surface.frame == blocks[i].frame
        }, "Reader missing pixels or stale layer")
        if WorkspaceVerification.surfaceReader {
            WorkspaceVerification.log("directReader phase=\(name) rows=\(sharedRows) bodies=\(sharedBodies)")
        }
        if WorkspaceVerification.batchReader {
            try WorkspaceVerification.require(pendingBody == nil && outstanding.isEmpty && peakLead <= leadLimit,
                                              "Unfinished or unbounded reader prefetch")
            WorkspaceVerification.log("batches phase=\(name) peakLead=\(peakLead) bodies=\(batchedBodies) partial=\(partialDraws) forced=\(forcedFinishes) cancelled=\(cancelledBodies)")
        }
        WorkspaceVerification.log("reader phase=\(name) height=\(bounds.height) blocks=\(blocks.count) headings=\(headings) rows=\(rows) diagrams=\(diagrams) rasterized=\(renders) rowDraws=\(rowDraws) diagramDraws=\(diagramDraws) hits=\(hits) evictions=\(evictions) maxLayers=\(maxLayers) bytes=\(bytes) updates=\(visibleUpdates) staged=\(staged)")
    }
}

extension CoreTextReader {
    // Separate process per renderer. Skip initial viewport bitmaps and measure only
    // first rasterization, before drawing either variant for the pixel comparison.
    func measureBody(reference: Bool) throws {
        var samples: [(offset: Int, partial: Bool, cpu: Double, wall: Double)] = []
        let renderer = reference ? "frame" : "line"
        for (index, block) in blocks.enumerated() where cache[index] == nil {
            guard case .body(let frame, _, _, let lines?) = block.content else { continue }
            let partial = lines.count < CFArrayGetCount(CTFrameGetLines(frame))
            try autoreleasepool {
                let start = WorkspaceVerification.time(), initial = WorkspaceVerification.cpu()
                guard let image = raster(block, reference: reference) else { throw CocoaError(.fileReadUnknown) }
                withExtendedLifetime(image) {
                    let cpu = WorkspaceVerification.cpu() - initial
                    let wall = WorkspaceVerification.time() - start
                    samples.append((block.source.location, partial, cpu * 1000, wall * 1000))
                }
            }
        }
        for sample in samples {
            WorkspaceVerification.log(String(format: "bodyRaster renderer=%@ offset=%d band=%d cpuMs=%.4f wallMs=%.4f",
                renderer, sample.offset, sample.partial ? 1 : 0, sample.cpu, sample.wall))
        }
    }

    // Outside all CPU windows, check every body bitmap, including bands not visited
    // by the replay. Identical BGRA bytes cover decorations and boundary pixels too.
    func checkLinePixels() throws {
        var checked = 0, partial = 0, drawn = 0, different = 0
        for block in blocks {
            guard case .body(let frame, _, _, let lines?) = block.content else { continue }
            try autoreleasepool {
                guard let actual = raster(block), let expected = raster(block, reference: true),
                      let a = actual.dataProvider?.data, let b = expected.dataProvider?.data else {
                    throw CocoaError(.fileReadUnknown)
                }
                checked += 1
                drawn += lines.count
                if lines.count < CFArrayGetCount(CTFrameGetLines(frame)) { partial += 1 }
                if !CFEqual(a, b) {
                    different += 1
                    WorkspaceVerification.log("linePixelMismatch source=\(block.source) rows=\(lines.count)")
                }
            }
        }
        WorkspaceVerification.log("linePixels blocks=\(checked) bands=\(partial) lines=\(drawn) different=\(different)")
        try WorkspaceVerification.require(different == 0, "CTLine and CTFrame bitmaps differ")
    }

    // Run only in the separate screenshot process. Check both replayed content
    // and every eligible paragraph, including unvisited ones.
    private func checkBatchPixels() throws {
        var eligible = 0, cached = 0
        for i in blocks.indices {
            guard let batch = beginBatch(i) else { continue }
            try autoreleasepool {
                batch.draw(batch.lines.count / 2)
                batch.draw(batch.lines.count)
                guard let expected = raster(blocks[i], reference: true)?.dataProvider?.data,
                      let actual = batch.context.makeImage()?.dataProvider?.data else { throw CocoaError(.fileReadUnknown) }
                try WorkspaceVerification.require(CFEqual(expected, actual), "Batch differs at block \(i)")
                eligible += 1
                if let surface = cache[i] {
                    if let shared = surface.layer.contents as? IOSurface {
                        guard shared.lock(options: .readOnly, seed: nil) == 0 else { throw CocoaError(.fileReadUnknown) }
                        defer { shared.unlock(options: .readOnly, seed: nil) }
                        let stride = batch.context.bytesPerRow
                        let equal = (0..<batch.context.height).allSatisfy { row in
                            memcmp(shared.baseAddress + row * shared.bytesPerRow, CFDataGetBytePtr(expected)! + row * stride, stride) == 0
                        }
                        try WorkspaceVerification.require(equal, "Cached shared batch differs at block \(i)")
                    } else {
                        let image = surface.layer.contents as! CGImage
                        guard let pixels = image.dataProvider?.data else { throw CocoaError(.fileReadUnknown) }
                        try WorkspaceVerification.require(CFEqual(expected, pixels), "Cached batch differs at block \(i)")
                    }
                    cached += 1
                }
            }
        }
        WorkspaceVerification.log("batchPixels eligible=\(eligible) cached=\(cached) different=0")
    }

    static func capture(_ scroll: NSScrollView, reader: CoreTextReader?, directory: URL) async throws {
        guard let window = scroll.window, let root = scroll.layer, let view = scroll.documentView else {
            throw CocoaError(.fileReadUnknown)
        }
        let scale = window.backingScaleFactor
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func snapshot(_ label: String, width: CGFloat) throws -> CFData {
            let width = Int(width * scale), height = Int(root.bounds.height * scale)
            guard let cg = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw CocoaError(.fileReadUnknown) }
            cg.translateBy(x: 0, y: CGFloat(height))
            cg.scaleBy(x: scale, y: -scale)
            root.render(in: cg)
            guard let image = cg.makeImage(), let pixels = image.dataProvider?.data,
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileReadUnknown) }
            try png.write(to: directory.appendingPathComponent(label + ".png"))
            return pixels
        }
        for (index, fraction) in [0, 0.15, 0.48, 0.8, 1.0, 0.48].enumerated() {
            let y = fraction * (view.bounds.height - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            await WorkspaceVerification.pause(0.1)
            window.displayIfNeeded()
            CATransaction.flush()
            try reader?.report("capture")
            _ = try snapshot("\(index)", width: root.bounds.width)
        }
        if WorkspaceVerification.cachedReader, let reader, let bar = scroll.verticalScroller as? EditorScroller {
            // Compare the actual translated content to the synchronized clip, including
            // a reversal and both fine-drag stops. Test outside the CPU samples.
            let clip = scroll.contentView
            let extent = view.bounds.height - clip.bounds.height
            for (index, fraction) in [0.0, 0.035, 0.015, 0.15, 0.48, 0.8, 0.48].enumerated() {
                let origin = clip.bounds.minY
                let target = (fraction * extent * scale).rounded() / scale
                let knob = bar.rect(for: .knob)
                let travel = bar.rect(for: .knobSlot).height - knob.height
                try WorkspaceVerification.require(reader.covers(target...target, height: clip.bounds.height),
                                                  "Missing cached content at comparison point")
                reader.translate(from: origin, to: target, thumb: bar, knob: knob, slope: extent / travel)
                CATransaction.flush()
                let translated = try snapshot("translated-\(index)", width: clip.frame.width)
                let thumbY = bar.cachedThumbY
                reader.synchronize(to: target, scroll: scroll, bar: bar)
                window.displayIfNeeded()
                CATransaction.flush()
                let native = try snapshot("native-\(index)", width: clip.frame.width)
                let difference = abs(thumbY - bar.rect(for: .knob).midY)
                WorkspaceVerification.log("cachedPixels step=\(index) equal=\(CFEqual(native, translated)) thumbDelta=\(difference)")
                try WorkspaceVerification.require(CFEqual(native, translated) && difference <= 1,
                                                  "Cached content or thumb position differs from native")
            }
        }
        if WorkspaceVerification.readerLines { try reader?.checkLinePixels() }
        if WorkspaceVerification.batchReader { try reader?.checkBatchPixels() }
        if WorkspaceVerification.panReader, let reader, let bar = scroll.verticalScroller as? EditorScroller {
            // Exercise actual misses, including a reversal, after all timed phases.
            let clip = scroll.contentView
            for (step, fraction) in [0.0, 0.48, 0.8, 0.15, 1.0].enumerated() {
                for item in reader.cache.values { item.layer.removeFromSuperlayer() }
                reader.cache.removeAll()
                reader.lastRange = 0..<0
                reader.bytes = 0
                let extent = view.bounds.height - clip.bounds.height
                let y = (fraction * extent * scale).rounded() / scale
                let knob = bar.rect(for: .knob)
                let travel = bar.rect(for: .knobSlot).height - knob.height
                reader.visibleOnly = true
                reader.panViewport(from: clip.bounds.minY, to: y, in: clip, thumb: bar, knob: knob, slope: extent / travel)
                reader.visibleOnly = false
                CATransaction.flush()
                let moved = try snapshot("pan-\(step)", width: clip.frame.width)
                let thumb = bar.cachedThumbY
                reader.synchronize(to: y, scroll: scroll, bar: bar)
                window.displayIfNeeded()
                CATransaction.flush()
                let native = try snapshot("land-\(step)", width: clip.frame.width)
                let delta = abs(thumb - bar.rect(for: .knob).midY)
                try WorkspaceVerification.require(CFEqual(moved, native) && delta <= 1 && reader.translatedY == nil,
                                                  "Missing pixels or wrong position during first drag")
                WorkspaceVerification.log("panPixels step=\(step) equal=true thumbDelta=\(delta)")
            }
        }
    }
}

#if READER_GLYPH_PROBE
// Diagnostic only. Record the actual rendering order, then inspect shaped runs
// after all five timed phases. No glyphs or source strings are written to logs.
extension CoreTextReader {
    private final class LabelLayout: NSLayoutManager {
        var capture: ((NSFont, CGGlyph, CGPoint, CGAffineTransform) -> Void)?

        override func showCGGlyphs(_ glyphs: UnsafePointer<CGGlyph>, positions: UnsafePointer<CGPoint>,
                                   count: Int, font: NSFont, textMatrix: CGAffineTransform,
                                   attributes: [NSAttributedString.Key: Any], in context: CGContext) {
            let transform = textMatrix.concatenating(context.ctm)
            for i in 0..<count { capture?(font, glyphs[i], positions[i], transform) }
            super.showCGGlyphs(glyphs, positions: positions, count: count, font: font,
                               textMatrix: textMatrix, attributes: attributes, in: context)
        }
    }

    private struct Shape: Hashable {
        let font: NSFont
        let glyph: CGGlyph
        let a, b, c, d: CGFloat
        let snapped: Bool
    }

    private struct Mask: Hashable {
        let shape: Shape
        let x, y: CGFloat
    }

    private func samePixels(_ a: IOSurface, _ b: IOSurface) throws -> Bool {
        guard a.width == b.width, a.height == b.height,
              a.lock(options: .readOnly, seed: nil) == 0 else { throw CocoaError(.fileReadUnknown) }
        defer { a.unlock(options: .readOnly, seed: nil) }
        guard b.lock(options: .readOnly, seed: nil) == 0 else { throw CocoaError(.fileReadUnknown) }
        defer { b.unlock(options: .readOnly, seed: nil) }
        return (0..<a.height).allSatisfy {
            memcmp(a.baseAddress + $0 * a.bytesPerRow, b.baseAddress + $0 * b.bytesPerRow, a.width * 4) == 0
        }
    }

    private func redraw(_ index: Int) throws -> IOSurface {
        let block = blocks[index]
        if case .row(let cell) = block.content, let pixels = cell.probeRaster(block.frame.size, scale: scale) {
            return pixels
        }
        guard case .body = block.content else { throw CocoaError(.fileReadUnknown) }
        if splitDraws.contains(index), let batch = beginBatch(index, useSurface: true), let bitmap = batch.shared {
            batch.draw(batch.lines.count / 2)
            batch.draw(batch.lines.count)
            return bitmap.finish()
        }
        guard let bitmap = SharedBitmap(size: block.frame.size, scale: scale, space: colors, available: budget)
        else { throw CocoaError(.fileReadUnknown) }
        draw(block, in: bitmap.context, reference: false)
        return bitmap.finish()
    }

    // Compare actual black-on-transparent glyphs at the measured device phases.
    // Only count complete, upright monochrome glyphs. This is an offline test,
    // not a lookup scheme: recognizing an equivalent phase here needs a draw.
    private struct InkKey: Hashable {
        let shape: Shape
        let pixels: Data
        let width: Int
    }

    private func sampleInk(_ key: Mask, snapped: Bool) -> InkKey? {
        let shape = key.shape
        guard shape.b == 0, shape.c == 0, shape.a > 0, shape.d > 0,
              !CTFontGetSymbolicTraits(shape.font).contains(.traitColorGlyphs) else { return nil }
        var glyph = shape.glyph
        let bounds = CTFontGetBoundingRectsForGlyphs(shape.font, .default, &glyph, nil, 1)
        let sx = shape.a, sy = shape.d
        let w = Int(ceil(bounds.width * sx)) + 12, h = Int(ceil(bounds.height * sy)) + 12
        guard w > 0, h > 0, w <= 256, h <= 256,
              let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                 space: colors, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue |
                                 CGBitmapInfo.byteOrder32Little.rawValue), let data = cg.data else { return nil }
        if snapped {
            cg.setAllowsFontSubpixelPositioning(false)
            cg.setShouldSubpixelPositionFonts(false)
        }
        cg.scaleBy(x: sx, y: sy)
        var pos = CGPoint(x: (5 - floor(bounds.minX * sx) + key.x) / sx,
                          y: (5 - floor(bounds.minY * sy) + key.y) / sy)
        CTFontDrawGlyphs(shape.font, &glyph, &pos, 1, cg)
        cg.flush()
        let pixels = data.assumingMemoryBound(to: UInt32.self)
        var nonempty = false
        for y in 0..<h {
            for x in 0..<w where pixels[y * w + x] != 0 {
                guard x != 0 && y != 0 && x != w - 1 && y != h - 1 else { return nil }
                nonempty = true
            }
        }
        return nonempty ? InkKey(shape: shape, pixels: Data(bytes: data, count: w * h * 4), width: w) : nil
    }

    private struct Observation {
        let key: Mask
        let ink: InkKey
        let cold: Bool
    }

    private func measurePhaseRules(_ samples: [Observation]) throws {
        // Keep the first bitmap for each key. A collision is an incorrect draw,
        // even when the conflicting glyph comes from the pre-drag population.
        for table in [false, true] {
            let group = samples.filter { $0.key.shape.snapped == table }
            let kind = table ? "row" : "body"
            let levels = table ? [0] : [0, 1, 2, 4, 8, 16, 32, 64]
            for n in levels {
                var seen: [Mask: InkKey] = [:]
                var hits = 0, wrong = 0, priorWrong = 0
                var copies: [InkKey] = []
                func phase(_ x: CGFloat) -> CGFloat {
                    if n == 0 { return x }
                    return n == 1 ? 0 : (x * CGFloat(n)).rounded()
                }
                for sample in group {
                    let k = sample.key
                    let key = Mask(shape: k.shape, x: phase(k.x), y: phase(k.y))
                    if let first = seen[key] {
                        if first != sample.ink {
                            if sample.cold { wrong += 1 } else { priorWrong += 1 }
                        } else if sample.cold {
                            hits += 1
                            copies.append(first)
                        }
                    } else {
                        seen[key] = sample.ink
                    }
                }
                WorkspaceVerification.log("phaseRule kind=\(kind) levels=\(n) hits=\(hits) wrong=\(wrong) priorWrong=\(priorWrong) entries=\(seen.count)")
                if n == 0 { try WorkspaceVerification.require(wrong + priorWrong == 0, "Exact phase mismatch") }
                if wrong + priorWrong == 0 && !copies.isEmpty {
                    try measureCopies(copies, kind: kind, levels: n)
                }
            }
        }
    }

    // Optimistic hit-only composition cost. Do not charge for decoding, key
    // extraction, tinting or cache insertion. Never apply these pixels on screen.
    private func measureCopies(_ copies: [InkKey], kind: String, levels: Int) throws {
        var images: [InkKey: CGImage] = [:]
        let hits: [CGImage] = try copies.map { ink in
            if let image = images[ink] { return image }
            guard let provider = CGDataProvider(data: ink.pixels as CFData),
                  let image = CGImage(width: ink.width, height: ink.pixels.count / (4 * ink.width),
                                      bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: ink.width * 4,
                                      space: colors, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue |
                                          CGBitmapInfo.byteOrder32Little.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            else { throw CocoaError(.fileReadUnknown) }
            images[ink] = image
            return image
        }
        guard let cg = CGContext(data: nil, width: 1536, height: 1536, bitsPerComponent: 8,
                                 bytesPerRow: 1536 * 4, space: colors,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw CocoaError(.fileReadUnknown) }
        for sweep in 1...2 {
            cg.clear(CGRect(x: 0, y: 0, width: 1536, height: 1536))
            cg.flush()
            let start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            for (i, image) in hits.enumerated() {
                cg.draw(image, in: CGRect(x: (i % 20) * 64, y: ((i / 20) % 20) * 64, width: image.width, height: image.height))
            }
            cg.flush()
            let elapsed = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start) / 1e6
            WorkspaceVerification.log(String(format: "glyphCopy kind=%@ levels=%d sweep=%d count=%d cpu=%.5f",
                                              kind, levels, sweep, hits.count, elapsed))
        }
    }

    func checkGlyphReuse() throws {
        guard WorkspaceVerification.surfaceReader else { return }
        let initial = Set(beforeDrag)
        let first = dragOrder.filter { !initial.contains($0) }
        try WorkspaceVerification.require(!first.isEmpty && Set(first).count == first.count && evictions == 0,
                                          "Glyph probe requires a cold drag without eviction")
        var redraws: [Int: [Double]] = [:]
        // Redraw in two complete sweeps. Exclude comparison, logging and glyph indexing.
        for _ in 0..<2 {
            for i in first {
                try autoreleasepool {
                    guard let original = cache[i]?.layer.contents as? IOSurface else { throw CocoaError(.fileReadUnknown) }
                    let start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
                    let pixels = try redraw(i)
                    let elapsed = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start
                    redraws[i, default: []].append(Double(elapsed) / 1e6)
                    let equal = try samePixels(original, pixels)
                    try WorkspaceVerification.require(equal, "Glyph probe redraw mismatch at block \(i)")
                }
            }
        }

        var samples: [Observation] = []
        var pixels = Set<InkKey>()
        var prior = Set<InkKey>()
        var shapes = Set<Shape>()
        var masks = Set<Mask>()
        var warm = Set<Mask>()
        var ink: [NSFont: [CGGlyph: Bool]] = [:]
        for i in beforeDrag + first {
            let block = blocks[i]
            var glyphs: [Mask] = []
            var empty = 0, valid = true
            func record(_ font: NSFont, _ glyph: CGGlyph, _ point: CGPoint, _ matrix: CGAffineTransform, snap: Bool) {
                // Ignore spaces and other zero-ink glyphs. Font identity includes size and traits.
                if ink[font]?[glyph] == nil {
                    var g = glyph
                    let bounds = CTFontGetBoundingRectsForGlyphs(font, .default, &g, nil, 1)
                    ink[font, default: [:]][glyph] = !bounds.isEmpty
                }
                guard ink[font]?[glyph] == true else { empty += 1; return }
                let shape = Shape(font: font, glyph: glyph, a: matrix.a, b: matrix.b, c: matrix.c, d: matrix.d, snapped: snap)
                glyphs.append(Mask(shape: shape, x: snap ? 0 : point.x - floor(point.x),
                                   y: snap ? 0 : point.y - floor(point.y)))
            }
            let kind: String
            switch block.content {
            case .diagram: continue
            case .body(let frame, _, let translation, _):
                kind = "body"
                let lines = CTFrameGetLines(frame) as! [CTLine]
                var origins = Array(repeating: CGPoint.zero, count: lines.count)
                if !lines.isEmpty { CTFrameGetLineOrigins(frame, CFRange(), &origins) }
                let transform = CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: 0, y: translation)
                for (j, line) in lines.enumerated() {
                    // A split CTFrame can span multiple blocks. Count each baseline once.
                    let baseline = origins[j].y + translation
                    guard baseline >= 0 && baseline < block.frame.height else { continue }
                    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                        let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! NSFont
                        let n = CTRunGetGlyphCount(run)
                        guard n > 0 else { continue }
                        var ids = Array(repeating: CGGlyph(), count: n)
                        var positions = Array(repeating: CGPoint.zero, count: n)
                        CTRunGetGlyphs(run, CFRange(), &ids)
                        CTRunGetPositions(run, CFRange(), &positions)
                        let matrix = CTRunGetTextMatrix(run).concatenating(transform)
                        for k in 0..<n {
                            let pt = CGPoint(x: origins[j].x + positions[k].x, y: origins[j].y + positions[k].y)
                            record(font, ids[k], pt.applying(transform), matrix, snap: false)
                        }
                    }
                }
            case .row(let cell):
                kind = "row"
                // NSString drawing does not expose its runs. Replay at the same width
                // and clip with AppKit, and check the resulting pixels before trusting it.
                MarkdownWrappedTableRow.probeLabel = { text, rect in
                    let storage = NSTextStorage(attributedString: text)
                    let layout = LabelLayout()
                    layout.capture = { font, id, point, matrix in
                        record(font, id, point, matrix, snap: true)
                    }
                    let container = NSTextContainer(size: CGSize(width: rect.width, height: .greatestFiniteMagnitude))
                    container.lineFragmentPadding = 0
                    layout.addTextContainer(container)
                    storage.addLayoutManager(layout)
                    let range = layout.glyphRange(for: container)
                    layout.drawBackground(forGlyphRange: range, at: rect.origin)
                    layout.drawGlyphs(forGlyphRange: range, at: rect.origin)
                }
                defer { MarkdownWrappedTableRow.probeLabel = nil }
                guard scale >= 2, let original = cache[i]?.layer.contents as? IOSurface,
                      let copy = cell.probeRaster(block.frame.size, scale: scale) else { throw CocoaError(.fileReadUnknown) }
                valid = try samePixels(original, copy)
            }
            let observed = glyphs.count
            if !valid { glyphs.removeAll() }
            var hits = 0, fromWarm = 0, sameShape = 0
            var tested = 0, matches = 0, ready = 0, byteCount = 0
            for key in glyphs {
                guard let bitmap = sampleInk(key, snapped: key.shape.snapped) else { continue }
                tested += 1
                let entry = pixels.insert(bitmap)
                samples.append(Observation(key: key, ink: entry.memberAfterInsert, cold: !initial.contains(i)))
                if !entry.inserted { matches += 1 }
                else { byteCount += bitmap.pixels.count }
                if initial.contains(i) { prior.insert(bitmap) }
                else if prior.contains(bitmap) { ready += 1 }
            }
            let start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            for key in glyphs {
                if !masks.insert(key).inserted { hits += 1 }
            }
            let indexCPU = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start) / 1e6
            for key in glyphs {
                if !shapes.insert(key.shape).inserted { sameShape += 1 }
                if initial.contains(i) { warm.insert(key) }
                else if warm.contains(key) { fromWarm += 1 }
            }
            let phase = initial.contains(i) ? "cached" : "pass1"
            let ms = [Double(drawCPU[i, default: 0]) / 1e6] + (redraws[i] ?? [0, 0]) + [indexCPU]
            let timings = String(format: "first=%.5f replay=%.5f again=%.5f indexCPU=%.5f", ms[0], ms[1], ms[2], ms[3])
            WorkspaceVerification.log("glyphKeys phase=\(phase) index=\(i) kind=\(kind) verified=\(valid) observed=\(observed) count=\(glyphs.count) empty=\(empty) shapeHits=\(sameShape) hits=\(hits) warm=\(fromWarm) tested=\(tested) matches=\(matches) prior=\(ready) bytes=\(byteCount) \(timings)")
        }
        try measurePhaseRules(samples)
    }
}
#endif
