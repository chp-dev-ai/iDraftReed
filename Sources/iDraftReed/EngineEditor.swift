import AppKit

@MainActor
protocol WorkspaceEditor: NSView {
    var string: String { get set }
    var documentURL: URL? { get set }
    var synchronizeCommittedText: ((String) -> Void)? { get set }
    var onOutlineChanged: (() -> Void)? { get set }
    var onZoomChanged: ((Int) -> Void)? { get set }
    var currentHeadings: [DocumentHeadings.Heading]? { get }
    var reusableLayout: MarkdownLiveLayout? { get }
    var isEditable: Bool { get }
    var canReleasePresentation: Bool { get }
    var usesSourceMode: Bool { get }
    var editorTheme: EditorTheme { get }
    var selectedRanges: [NSValue] { get }
    var selectionAffinity: NSSelectionAffinity { get }
    func committedSourceSnapshot() -> String
    func loadInitialMarkdown(_ source: String, layout: MarkdownLiveLayout, selection: [NSValue]?, affinity: NSSelectionAffinity)
    func refreshLiveMarkdown(source: String?)
    func setRenderingActive(_ active: Bool)
    func discardRenderingCache()
    func toggleSourceMode(_ sender: Any?)
    func hasMarkedText() -> Bool
    func setSelectedRange(_ range: NSRange)
    func scrollRangeToVisible(_ range: NSRange)
    func scrollHeadingToTop(_ position: NSRange)
    func applyPreferences()
}

extension MarkdownTextView: WorkspaceEditor {}

@MainActor
final class EngineEditor: NSView, WorkspaceEditor, NSTextInputClient, @preconcurrency NSTextFinderClient {
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "iDraftEditorEngine") }
        set { UserDefaults.standard.set(newValue, forKey: "iDraftEditorEngine") }
    }

    var documentURL: URL?
    var synchronizeCommittedText: ((String) -> Void)?
    var onOutlineChanged: (() -> Void)?
    var onZoomChanged: ((Int) -> Void)?
    weak var documentUndo: UndoManager?
    override var undoManager: UndoManager? { documentUndo ?? super.undoManager }
    var editorTheme = EditorTheme.native
    var usesSourceMode = false
    let renderer = EditorRenderer()
    let finder = NSTextFinder()
    private(set) var fallback = CALayer()
    private let highlight = CAShapeLayer()
    private let caret = CALayer()
    private var active = true
    private var laidWidth: CGFloat = 0
    private var inLayout = false
    private var pendingDiagram: EditorPlacement?
    private var preparingOpen = false
    private var previewsReady = false
    private var memoryPressure: DispatchSourceMemoryPressure?
    private var constrained = false
    private var viewScale: CGFloat = 0
    #if REVISIT_PROBE
    private(set) var layoutPasses = 0
    #endif
    private var lastViewportY: CGFloat = 0
    private var loaded = false
    private weak var trackedClip: NSClipView?
    var buffer = EditorBuffer()
    var syntax: MarkdownLiveLayout?
    var placements: [EditorPlacement] = []
    var selection = NSRange(location: 0, length: 0)
    var anchor = 0
    var composition: (original: NSRange, previous: NSRange, marked: NSRange, display: String)?
    var expandedDiagram: Int?
    var openingDiagrams: [Data: EngineDiagramCache.Preview] = [:]
    var viewer: MermaidPanel?
    var selectionAffinity: NSSelectionAffinity { .downstream }
    var currentHeadings: [DocumentHeadings.Heading]? { syntax?.headings }
    var reusableLayout: MarkdownLiveLayout? { syntax }
    var canReleasePresentation: Bool { !hasMarkedText() && expandedDiagram == nil }
    var isEditable: Bool { true }
    var isSelectable: Bool { true }
    var allowsMultipleSelection: Bool { false }
    var firstSelectedRange: NSRange { selection }
    var selectedRanges: [NSValue] {
        get { [NSValue(range: selection)] }
        set { if let range = newValue.first?.rangeValue { setSelectedRange(range) } }
    }
    var string: String {
        get { composition?.display ?? buffer.string }
        set {
            finder.noteClientStringWillChange()
            composition = nil
            inputContext?.discardMarkedText()
            buffer = EditorBuffer(newValue)
            selection = NSRange(location: 0, length: 0)
            anchor = 0
            expandedDiagram = nil
        }
    }
    func committedSourceSnapshot() -> String { buffer.string }
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        for child in [renderer.surface, renderer.extensionLayer, fallback, highlight, caret] { layer?.addSublayer(child) }
        finder.client = self
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            guard let self, let event = self.memoryPressure?.data else { return }
            self.setMemoryConstrained(!event.contains(.normal))
        }
        memoryPressure = pressure
        pressure.resume()
    }
    required init?(coder: NSCoder) { nil }

    deinit { memoryPressure?.cancel() }

    func setMemoryConstrained(_ value: Bool) {
        constrained = value
        guard value else { return }
        pendingDiagram = nil
        preparingOpen = false
        renderer.invalidate(clear: true)
        if active { needsDisplay = true }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let trackedClip { NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: trackedClip) }
        trackedClip = enclosingScrollView?.contentView
        if let clip = trackedClip {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
                name: NSView.boundsDidChangeNotification, object: clip)
        }
        finder.findBarContainer = enclosingScrollView
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if loaded { applyPreferences() }
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        viewportChanged()
    }
    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .iBeam) }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool {
        if hasMarkedText() { unmarkText() }
        needsDisplay = true
        return true
    }

    func loadInitialMarkdown(_ source: String, layout: MarkdownLiveLayout, selection: [NSValue]?, affinity: NSSelectionAffinity) {
        defer { openingDiagrams.removeAll() }
        string = source
        syntax = layout
        preparingOpen = layout.hasDiagrams && AppPreferences.rendersMermaid
        loaded = true
        if let range = selection?.first?.rangeValue, EditorBuffer.valid(range, in: source as NSString) {
            self.selection = range
            anchor = range.location
        }
        // A legacy scroller occupies width as soon as a tall document is
        // mounted. Let AppKit resolve that width before shaping all the lines.
        if let clip = trackedClip, let scroll = enclosingScrollView,
           scroll.scrollerStyle == .legacy, scroll.autohidesScrollers,
           scroll.hasVerticalScroller, clip.frame.height > 0, frame.height <= clip.bounds.height,
           CGFloat(layout.lines.count) * CGFloat(AppPreferences.editorFontSize) > 2 * clip.bounds.height {
            inLayout = true
            setFrameSize(CGSize(width: clip.bounds.width, height: clip.bounds.height + 1))
            scroll.tile()
            inLayout = false
        }
        applyPreferences()
        onOutlineChanged?()
    }

    func refreshLiveMarkdown(source: String?) {
        preparingOpen = false
        syntax = MarkdownLiveLayout(buffer.string)
        rebuild(reset: true)
        onOutlineChanged?()
    }

    func setRenderingActive(_ value: Bool) {
        if value && active && loaded && !placements.isEmpty {
            viewportChanged()
            return
        }
        active = value
        if value {
            rebuild()
        } else {
            preparingOpen = false
            pendingDiagram = nil
            MermaidPreview.shared.cancelRequests(for: self)
            renderer.invalidate(clear: true)
            caret.removeAllAnimations()
        }
    }
    func discardRenderingCache() {
        setRenderingActive(false)
        placements.removeAll()
    }
    func applyPreferences() {
        editorTheme = EditorTheme.palette(for: AppPreferences.theme).resolved(for: effectiveAppearance)
        enclosingScrollView?.backgroundColor = editorTheme.background
        layer?.backgroundColor = editorTheme.background.cgColor
        rebuild(reset: true)
    }
    @objc func toggleSourceMode(_ sender: Any?) {
        guard !hasMarkedText() else { return }
        usesSourceMode.toggle()
        expandedDiagram = nil
        rebuild(reset: true)
        onOutlineChanged?()
        scrollRangeToVisible(selection)
    }
    @objc func zoomEditor(_ sender: Any) {
        guard let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSButton)?.tag,
              let zoom = MarkdownTextView.Zoom(rawValue: tag), let scroll = enclosingScrollView else { return }
        let center = scroll.contentView.bounds
        scroll.setMagnification(zoom.scale(in: scroll), centeredAt: CGPoint(x: center.midX, y: center.midY))
        viewportChanged()
    }

    private var scale: CGFloat { (window?.backingScaleFactor ?? 2) * (enclosingScrollView?.magnification ?? 1) }
    @objc private func viewportChanged() {
        guard active, loaded, !inLayout, let clip = trackedClip else { return }
        if clip.frame.width != laidWidth || scale != viewScale || bounds.height < clip.bounds.height {
            rebuild()
            onZoomChanged?(Int(((enclosingScrollView?.magnification ?? 1) * 100).rounded()))
        }
        let rect = clip.bounds
        defer { lastViewportY = rect.minY }
        if !renderer.covers(rect, scale: viewScale) || selection.length != 0 || hasMarkedText() {
            needsDisplay = true
        } else if !constrained, dragOrigin == nil, rect.minY != lastViewportY, rect.width == bounds.width,
                  !usesSourceMode, window?.backingScaleFactor == viewScale, window?.isVisible == true {
            renderer.extendCoverage(placements, document: bounds, theme: editorTheme)
        }
    }

    func rebuild(reset: Bool = false, edit: NSRange? = nil, delta: Int = 0) {
        guard loaded, active, !inLayout, let clip = trackedClip, clip.frame.width > 0 else { return }
        inLayout = true
        defer { inLayout = false }
        #if REVISIT_PROBE
        layoutPasses += 1
        #endif
        if edit != nil || hasMarkedText() || usesSourceMode { preparingOpen = false }
        let scale = self.scale
        let invalidate = reset || laidWidth != clip.frame.width || scale != viewScale
        laidWidth = clip.frame.width
        viewScale = scale
        let size = CGFloat(AppPreferences.editorFontSize)
        let width = max(32, laidWidth * 0.9)
        let margin = ceil(laidWidth * 0.05 * scale) / scale
        let wrap = AppPreferences.wrapsLines
        let source = string as NSString
        let plain = usesSourceMode || source.length > MarkdownLiveLayout.maximumLength
        let parsed = composition == nil ? syntax : MarkdownLiveLayout(string)
        var rows: [MarkdownLiveLayout.Line]
        if plain {
            rows = []
            var i = 0
            while i < source.length {
                var end = 0, content = 0
                source.getLineStart(nil, end: &end, contentsEnd: &content, for: NSRange(location: i, length: 0))
                let range = NSRange(location: i, length: end - i)
                rows.append(.init(range: range, raw: source.substring(with: range), contentLength: content - i))
                i = end
            }
        } else {
            rows = parsed?.lines.values.sorted { $0.range.location < $1.range.location } ?? []
        }
        if source.length == 0 || source.hasSuffix("\n") || source.hasSuffix("\r") {
            rows.append(.init(range: NSRange(location: source.length, length: 0), raw: "", contentLength: 0))
        }
        var old: [Int: EditorPlacement] = [:]
        if !invalidate {
            for item in placements { old[item.range.location] = item }
        }
        pendingDiagram = nil
        placements.removeAll(keepingCapacity: true)
        var top: CGFloat = 20, right = max(laidWidth, clip.bounds.width)
        // Plain blocks contain only relative offsets. Intern a bounded number
        // of repeated lines within this layout, never across fonts or widths.
        var repeated: [String: EditorBlock] = [:]
        let renderDiagrams = !plain && parsed?.hasDiagrams == true && AppPreferences.rendersMermaid
        previewsReady = renderDiagrams
        for line in rows {
            let start = line.range.location
            let composing = composition.map { NSIntersectionRange($0.marked, line.range).length > 0 } ?? false
            let expanded = line.diagram != nil && expandedDiagram == line.diagram?.opening
            let raw = plain || composing || expanded
            var image: NSImage?
            var range = line.range
            if !raw {
                if line.role == .tableDivider || line.role == .setext { continue }
                if renderDiagrams, let diagram = line.diagram, let key = diagram.source,
                   composition.map({ NSIntersectionRange($0.marked, diagram.range).length == 0 }) ?? true {
                    let prepared = start == diagram.opening && !openingDiagrams.isEmpty
                        ? openingDiagrams[Data(key.utf8)] : nil
                    image = MermaidPreview.shared.cachedImage(for: key)
                    if image == nil, let pdf = prepared?.pdf {
                        image = MermaidPreview.shared.restore(pdf, for: key)
                    }
                    if image != nil {
                        guard start == diagram.opening else { continue }
                        range = diagram.range
                    } else if start == diagram.opening {
                        previewsReady = false
                        MermaidPreview.shared.requestImage(for: key, owner: self, entry: prepared?.entry) { [weak self] in self?.rebuild() }
                    }
                }
            }
            let previous = old[start - ((edit.map { start >= NSMaxRange($0) + delta } ?? false) ? delta : 0)]
            let block: EditorBlock
            // Swift string keys use canonical equivalence. Only intern ASCII so
            // glyph indices cannot alias decomposed text with different UTF-16 offsets.
            let empty = !raw && line.contentLength == 0 && line.table == nil && image == nil
            let canShare = empty || (plain && line.contentLength <= 1024 && line.raw.utf8.count == line.raw.utf16.count)
            if canShare, let shared = repeated[line.raw] {
                block = shared
            } else if let previous, previous.block.rawMode == raw, previous.block.diagram === image,
               line.raw.utf8.elementsEqual(previous.line.raw.utf8), line.hasSameProjection(as: previous.line) {
                block = previous.block
            } else {
                block = EditorBlock(line, width: width, size: size, scale: scale, theme: editorTheme,
                                    rawMode: raw, image: image, wrap: wrap)
            }
            if canShare && repeated.count < 128 { repeated[line.raw] = block }
            top += block.before
            let rect = CGRect(x: margin, y: top, width: block.width, height: block.height)
            placements.append(EditorPlacement(line: line, block: block, rect: rect, range: range))
            if image != nil, rect.height * scale > 1024, previous?.block !== block,
               !constrained, !usesSourceMode, edit == nil, !hasMarkedText() {
                pendingDiagram = placements.last
            }
            top = rect.maxY + block.after
            if !wrap { right = max(right, rect.maxX + margin) }
        }
        old.removeAll()
        renderer.invalidate(clear: invalidate)
        let extent = CGSize(width: right, height: max(clip.bounds.height, ceil(top + 20)))
        if frame.size != extent { setFrameSize(extent) }
        needsDisplay = true
        inputContext?.invalidateCharacterCoordinates()
    }

    /// Find the first placement satisfying a monotonic predicate.
    func lowerBound(_ matches: (EditorPlacement) -> Bool) -> Int {
        var lo = 0, hi = placements.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if matches(placements[mid]) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }
    var visibleBlocks: ArraySlice<EditorPlacement> {
        blocks(in: visibleRect)
    }
    func blocks(in view: CGRect) -> ArraySlice<EditorPlacement> {
        placements[lowerBound { $0.rect.maxY > view.minY }..<lowerBound { $0.rect.minY >= view.maxY }]
    }

    // Only an unmodified drag of the visible vertical knob can translate
    // content. Keep AppKit in charge of gestures, selection, IME and zoom.
    private var dragOrigin: CGRect?
    var draggedViewport: CGRect? {
        guard var rect = dragOrigin, let layer else { return nil }
        rect.origin.y -= layer.sublayerTransform.m42
        return rect
    }

    func dragKnob(_ event: NSEvent, thumb: EditorScroller) -> Bool {
        guard active, loaded, renderer.metal, selection.length == 0, !hasMarkedText(),
              dragOrigin == nil, let layer, CATransform3DIsIdentity(layer.sublayerTransform),
              let scroll = enclosingScrollView, scroll.verticalScroller === thumb,
              let window, scroll.magnification == 1 else { return false }
        let clip = scroll.contentView
        let initial = clip.bounds
        let extent = bounds.height - initial.height
        let knob = thumb.rect(for: .knob)
        let travel = thumb.rect(for: .knobSlot).height - knob.height
        guard viewScale > 0, extent > 0, travel > 0, initial.minY >= 0, initial.minY <= extent,
              initial == visibleRect else { return false }
        let factor = viewScale
        let slope = (thumb.isFlipped ? -extent : extent) / travel
        let anchor = event.locationInWindow.y
        let sign: CGFloat = thumb.isFlipped ? 1 : -1
        var target = initial.minY
        var displayed = target
        var next = 0.0
        dragOrigin = initial
        // A pending position still gets presented if the pointer stops.
        let mask: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseUp]
        let tolerance = 0.003
        while self.window === window && scroll.documentView === self {
            let timeout = displayed == target ? Date.distantFuture :
                Date(timeIntervalSinceNow: max(0, next + tolerance - ProcessInfo.processInfo.systemUptime))
            if let input = window.nextEvent(matching: mask, until: timeout, inMode: .eventTracking, dequeue: true) {
                let y = initial.minY + (input.locationInWindow.y - anchor) * slope
                target = min(extent, max(0, (y * factor).rounded() / factor))
                if input.type == .leftMouseUp { break }
            } else if displayed == target { break }
            let now = ProcessInfo.processInfo.systemUptime
            guard now >= next, target != displayed else { continue }
            // Use the latest position per thumb movement, without waking a
            // second time just before the next input event.
            let fast = abs(target - displayed) > initial.height / 24
            next = now + (fast ? 1.0 / 30 : 1.0 / 60) - tolerance
            guard renderer.metal, clip.bounds == initial, bounds.height == extent + initial.height,
                  viewScale == factor, !hasMarkedText() else { break }
            var rect = initial
            rect.origin.y = target
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            presentViewport(rect)
            if renderer.metal {
                layer.sublayerTransform = CATransform3DMakeTranslation(0, initial.minY - target, 0)
                let thumbY = knob.midY + sign * (target - initial.minY) * travel / extent
                thumb.moveCachedThumb(to: (thumbY * factor).rounded() / factor)
            }
            CATransaction.commit()
            displayed = target
        }
        // Remove the displacement and commit the exact mouse-up location
        // together. The native clip owns hit testing, accessibility and edits.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayerTransform = CATransform3DIdentity
        dragOrigin = nil
        if scroll.documentView === self {
            var end = clip.bounds
            end.origin.y = target
            clip.scroll(to: clip.constrainBoundsRect(end).origin)
            scroll.reflectScrolledClipView(clip)
            if !renderer.covers(clip.bounds, scale: viewScale) { needsDisplay = true }
        }
        thumb.needsDisplay = true
        CATransaction.commit()
        return true
    }

    private func presentViewport(_ rect: CGRect) {
        if !renderer.covers(rect, scale: viewScale) {
            let extra = min(256, rect.height * 0.35)
            var strip = rect.insetBy(dx: 0, dy: -extra).intersection(bounds)
            let visible = blocks(in: strip)
            // The bottom tile of the initial view is already rasterized in
            // full. Copy its remaining rows in the same Metal blit so the
            // adjacent-band pass does not have to draw that block again.
            if !usesSourceMode, rect.minY == 0, strip.width == bounds.width,
               bounds.height <= strip.height * EditorRenderer.heightLimit, viewScale == window?.backingScaleFactor,
               let last = visible.last, last.rect.height * viewScale <= 1024 {
                let remaining = last.rect.maxY - strip.maxY
                if remaining > 0, remaining <= 160 { strip.size.height += remaining }
            }
            if preparingOpen, !constrained, dragOrigin == nil, rect.minY == 0, placements.count <= 384,
               strip.width == bounds.width, viewScale == window?.backingScaleFactor,
               bounds.height <= strip.height * EditorRenderer.heightLimit,
               renderer.presentOpening(strip, placements: visible, scale: viewScale, theme: editorTheme) {
                return
            }
            renderer.present(strip, placements: visible, scale: viewScale, theme: editorTheme)
        }
    }

    override func updateLayer() {
        guard active, loaded, !visibleRect.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let rect = draggedViewport ?? visibleRect
        presentViewport(rect)
        if let item = pendingDiagram {
            pendingDiagram = nil
            if renderer.metal, renderer.surface.frame.height * EditorRenderer.heightLimit >= bounds.height,
               !renderer.surface.frame.intersects(item.rect), viewScale == window?.backingScaleFactor {
                renderer.prepareDiagram(item, theme: editorTheme)
            }
        }
        if preparingOpen, previewsReady {
            preparingOpen = false
            MermaidPreview.shared.releaseIdleRenderer()
            if !constrained, renderer.metal, rect.width == bounds.width, viewScale == window?.backingScaleFactor {
                renderer.prepareOpening(placements, document: bounds, theme: editorTheme) { [weak self] in
                    guard let self else { return false }
                    return self.active && self.window?.occlusionState.contains(.visible) == true &&
                        self.dragOrigin == nil && !self.hasMarkedText()
                }
            }
        }
        if !renderer.metal {
            let w = Int(ceil(rect.width * scale)), h = Int(ceil(rect.height * scale))
            if let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) {
                cg.translateBy(x: 0, y: CGFloat(h))
                cg.scaleBy(x: scale, y: -scale)
                cg.translateBy(x: -rect.minX, y: -rect.minY)
                cg.setFillColor(editorTheme.background.cgColor)
                cg.fill(rect)
                for item in visibleBlocks {
                    cg.saveGState()
                    cg.translateBy(x: item.rect.minX, y: item.rect.minY)
                    item.block.draw(in: cg, clip: cg.boundingBoxOfClipPath, scale: scale)
                    cg.restoreGState()
                }
                fallback.frame = rect
                fallback.contents = cg.makeImage()
            }
        }
        let path = CGMutablePath()
        for box in boxes(for: selection) { path.addRect(box) }
        if let mark = composition?.marked {
            for box in boxes(for: mark) {
                path.addRect(CGRect(x: box.minX, y: box.maxY - 2, width: box.width, height: 2))
            }
        }
        highlight.fillColor = editorTheme.accent.withAlphaComponent(0.32).cgColor
        highlight.path = path
        caret.isHidden = window?.firstResponder !== self || selection.length != 0
        if !caret.isHidden {
            caret.frame = caretRect(at: selection.location)
            caret.backgroundColor = editorTheme.accent.cgColor
            if caret.animation(forKey: "blink") == nil {
                let blink = CAKeyframeAnimation(keyPath: "opacity")
                blink.values = [1, 0, 1]
                blink.calculationMode = .discrete
                blink.duration = 1.05
                blink.repeatCount = .infinity
                caret.add(blink, forKey: "blink")
            }
        }
    }
}
