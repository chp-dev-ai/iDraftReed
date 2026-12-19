import AppKit

final class MarkdownTextView: NSTextView {
    enum Zoom: Int, CaseIterable {
        case larger, smaller, actualSize

        var title: String {
            switch self {
            case .larger: L10n.text("Zoom In")
            case .smaller: L10n.text("Zoom Out")
            case .actualSize: L10n.text("Actual Size (100%)")
            }
        }

        var shortcut: String {
            switch self {
            case .larger: "="
            case .smaller: "-"
            case .actualSize: "0"
            }
        }

        func scale(in scroll: NSScrollView) -> CGFloat {
            switch self {
            case .larger: min(scroll.maxMagnification, scroll.magnification + 0.25)
            case .smaller: max(scroll.minMagnification, scroll.magnification - 0.25)
            case .actualSize: 1
            }
        }
    }

    enum CommandGroup: String, CaseIterable {
        case paragraph = "Paragraph"
        case format = "Format"
        case insert = "Insert"

        var title: String { L10n.text(rawValue) }

        var commands: [MarkdownCommand] {
            switch self {
            case .paragraph: (1...6).map(MarkdownCommand.heading) + [.quote, .orderedList, .unorderedList, .taskList, .paragraph]
            case .format: [.bold, .italic, .underline, .inlineCode, .strikethrough, .highlight, .link, .clearStyle]
            case .insert: [.codeBlock, .mathBlock, .table, .thematicBreak, .paragraphAbove, .paragraphBelow]
            }
        }
    }

    var synchronizeCommittedText: ((String) -> Void)?
    var openDroppedURLs: (([URL], NSWindow?) -> Void)?
    var revealDocument: (() -> Void)?
    var openDocumentLink: ((URL, String?) -> Void)?
    var revealAnchor: ((String) -> Bool)?
    var openExternalLink: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var documentURL: URL? {
        didSet {
            if documentURL != oldValue {
                liveMarkdown.documentLanguage = CodeHighlight.language(for: documentURL)
                liveMarkdown.appearanceChanged()
            }
        }
    }
    private var wrapsLines = true
    private var updatingLayoutWidth = false
    private var lastObservedScrollOrigin = NSPoint.zero
    private var prewarmLayoutWork: DispatchWorkItem?
    private var pausedPrewarm: (offset: Int, remainingRasters: Int)?
    private var isActivelyScrolling = false
    private var isInLiveScroll = false
    private var deferredTableFocusRedraw = false
    private var lastScrollEventTime: TimeInterval = 0
    private var scrollSettleWork: DispatchWorkItem?
    private(set) var isLoadingInitialMarkdown = false
    private var lastLayoutViewportWidth: CGFloat = 0
    private var zoomPercent = 100
    private weak var observedClipView: NSClipView?
    private weak var observedScrollView: NSScrollView?
    var scrollTileOverlay: ScrollTileOverlay?
    private(set) var tableFitWidth: CGFloat?
    private(set) var availableContentWidth: CGFloat = 640
    var contextHit = 0
    var contextPoint = NSPoint.zero
    private var contextTableCell: MarkdownLiveEditor.TableCellHit?
    var sharingPicker: NSSharingServicePicker?
    var translationHost: NSView?
    lazy var emojiCompletion = EmojiCompletion(editor: self)
    private lazy var liveMarkdown = MarkdownLiveEditor(editor: self)
    private var lastFocusedTableCell: NSRect?
    private var lastTableSelectionRects: [NSRect] = []
    private var drawsTableCaret = false
    private var tableToolbar: MarkdownTableToolbar?
    private var markdownHoverTracking: NSTrackingArea?
    private var showsMarkdownLinkCursor = false
    private var tableEdgeButton: NSButton?
    private var imageDrag: (range: NSRange, transfer: MarkdownImageTransfer)?
    private var hoveredTableEdge: MarkdownLiveEditor.TableEdgeControl?
    private var mermaidActions: NSStackView?
    private var mermaidViewer: MermaidPanel?
    private var mermaidEditor: MermaidEditorPanel?
    private var mermaidUniversalEditor: MermaidUniversalEditorPanel?
    private var hoveredMermaidOffset: Int?
    private var mermaidSelectionUpdateScheduled = false
    private var typewriterCenteringScheduled = false

    private struct MarkedTextOriginal {
        let text: NSAttributedString
        let selection: [NSValue]
        let affinity: NSSelectionAffinity
    }

    private var markedTextOriginal: MarkedTextOriginal?
    private var updatingMarkedText = false

    private var appliedTheme: AppPreferences.Theme?
    private var appliedAppearanceName: NSAppearance.Name?
    private var showsLocalImages = true
    private(set) var rendersMermaid = true
    private(set) var editorFontSize: CGFloat = 14
    private(set) var markdownExtensions = MarkdownExtensions()
    private(set) var editorTheme = EditorTheme.native

    #if REVISIT_PROBE
    weak var revisitProbe: RevisitedParagraphPrototype?

    #if compiler(>=6.4)
    @available(macOS 27.0, *)
    override func textViewportLayoutControllerWillLayout(_ controller: NSTextViewportLayoutController) {
        super.textViewportLayoutControllerWillLayout(controller)
        revisitProbe?.beginLayout()
    }

    @available(macOS 27.0, *)
    override func textViewportLayoutController(_ controller: NSTextViewportLayoutController, configureRenderingSurfaceFor fragment: NSTextLayoutFragment) {
        let paragraph = fragment as? RevisitProbeFragment
        if RevisitedParagraphPrototype.ownsRenderingSurfaces, let paragraph {
            // AppKit reads the fragment's drawing bounds in super. Keep them native if placement fails.
            paragraph.composited = revisitProbe?.configure(paragraph) == true
        }
        if let pan = revisitProbe?.pan, pan.collecting, paragraph?.composited != true {
            pan.observeNative(fragment, in: self)
        }
        super.textViewportLayoutController(controller, configureRenderingSurfaceFor: fragment)
        if !RevisitedParagraphPrototype.ownsRenderingSurfaces, let revisitProbe, let paragraph {
            _ = revisitProbe.place(paragraph, allowNew: false)
        }
    }

    @available(macOS 27.0, *)
    override func textViewportLayoutControllerDidLayout(_ controller: NSTextViewportLayoutController) {
        super.textViewportLayoutControllerDidLayout(controller)
        revisitProbe?.endLayout()
    }
    #endif
    #endif

    func configure() {
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        usesFindBar = true
        usesFontPanel = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        isAutomaticDataDetectionEnabled = false
        enabledTextCheckingTypes = 0
        font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        textColor = .textColor
        backgroundColor = .textBackgroundColor
        textContainerInset = NSSize(width: 28, height: 20)
        isVerticallyResizable = true
        isHorizontallyResizable = false
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textContainer?.widthTracksTextView = true
        textContainer?.heightTracksTextView = false
        setAccessibilityLabel(L10n.text("Markdown Editor"))
        registerForDraggedTypes(registeredDraggedTypes + [.fileURL, MarkdownImageTransfer.type])
        _ = liveMarkdown
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        liveMarkdown.drawBlockBackgrounds(in: rect)
    }

    override func showFindIndicator(for charRange: NSRange) {
        if let cell = liveMarkdown.tableCellFrame(at: charRange.location) {
            setNeedsDisplay(cell.insetBy(dx: -4, dy: -4))
        }
        super.showFindIndicator(for: charRange)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard liveMarkdown.hasTables, window?.firstResponder === self, isEditable else {
            lastFocusedTableCell = nil
            lastTableSelectionRects = []
            return
        }
        let selection = selectedRange()
        guard selection.length == 0 else {
            lastFocusedTableCell = nil
            let highlightRects = liveMarkdown.tableSelectionRects(for: selection)
            lastTableSelectionRects = highlightRects
            if !highlightRects.isEmpty {
                NSColor.selectedTextBackgroundColor.withAlphaComponent(0.45).setFill()
                for rect in highlightRects where rect.intersects(dirtyRect) {
                    rect.fill()
                }
            }
            return
        }
        lastTableSelectionRects = []
        if isActivelyScrolling {
            deferredTableFocusRedraw = true
            return
        }
        guard let frame = liveMarkdown.tableCellFrame(at: selection.location) else {
            lastFocusedTableCell = nil
            return
        }
        lastFocusedTableCell = frame
        guard frame.intersects(dirtyRect) else { return }
        let backingScale = window?.backingScaleFactor ?? 1
        let strokeWidth = 1 / backingScale
        func snap(_ value: CGFloat) -> CGFloat { floor(value * backingScale) / backingScale + strokeWidth / 2 }
        let aligned = NSRect(
            x: snap(frame.minX),
            y: snap(frame.minY),
            width: max(0, snap(frame.maxX) - snap(frame.minX)),
            height: max(0, snap(frame.maxY) - snap(frame.minY))
        )
        NSColor.controlAccentColor.withAlphaComponent(0.75).setStroke()
        let outline = NSBezierPath(rect: aligned)
        outline.lineWidth = strokeWidth
        outline.stroke()
        if drawsTableCaret {
            let rect = firstRect(forCharacterRange: selection, actualRange: nil)
            if let window, !rect.isEmpty {
                editorTheme.text.setFill()
                convert(window.convertFromScreen(rect), from: nil).fill()
            }
        }
    }

    override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let affinity = range == selectedRange() ? selectionAffinity : .downstream
        if range.length == 0, let window, let caret = liveMarkdown.tableCaret(at: range.location, affinity: affinity) {
            actualRange?.pointee = range
            return window.convertToScreen(convert(caret, to: nil))
        }
        let rect = super.firstRect(forCharacterRange: range, actualRange: actualRange)
        guard range.length == 0, let window, let cell = liveMarkdown.tableCellFrame(at: range.location) else { return rect }
        let local = convert(window.convertFromScreen(rect), from: nil)
        let adjusted = tableCaretRect(local, in: cell)
        return window.convertToScreen(convert(adjusted, to: nil))
    }

    private func tableCaretRect(_ caret: NSRect, in cell: NSRect) -> NSRect {
        let height = min(cell.height, ceil(CGFloat(AppPreferences.editorFontSize) * 1.25))
        if cell.insetBy(dx: 1, dy: -1).contains(NSPoint(x: caret.midX, y: caret.midY)) {
            return NSRect(x: caret.minX, y: min(max(cell.minY, caret.minY), cell.maxY - height), width: 1, height: height)
        }
        return NSRect(x: cell.minX + min(5, cell.width / 4), y: cell.minY + min(3, cell.height - height),
                      width: 1, height: height)
    }

    func refreshLiveMarkdown(source: String? = nil) {
        liveMarkdown.refresh(source: source)
        updateTableToolbar()
    }

    func loadInitialMarkdown(_ source: String, layout: MarkdownLiveLayout,
                             selection: [NSValue]? = nil, affinity: NSSelectionAffinity = .downstream) {
        cancelActiveScrollState()
        scrollTileOverlay?.invalidateAll()
        lastObservedScrollOrigin = enclosingScrollView?.contentView.bounds.origin ?? .zero
        isLoadingInitialMarkdown = true
        liveMarkdown.loadInitialSource(source, layout: layout)
        if let selection, let length = textStorage?.length {
            let valid = selection.filter { NSMaxRange($0.rangeValue) <= length }
            if !valid.isEmpty {
                setSelectedRanges(valid, affinity: affinity, stillSelecting: false)
            }
        }
        isLoadingInitialMarkdown = false
        if !wrapsLines { updateLayoutWidth() }
        refreshSmartPunctuation()
        updateTableToolbar()
        schedulePrewarmLayoutIfNeeded()
    }

    private func cancelPrewarmLayout() {
        prewarmLayoutWork?.cancel()
        prewarmLayoutWork = nil
        pausedPrewarm = nil
    }

    private func schedulePrewarmLayoutIfNeeded(from offset: Int = 0, remainingRasters: Int = 16) {
        cancelPrewarmLayout()
        guard !usesSourceMode, let storage = textStorage, offset < storage.length,
              storage.length <= 64 * 1024, liveMarkdown.hasTables || liveMarkdown.hasDiagrams else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, let window = self.window, !self.usesSourceMode,
                  let storage = self.textStorage, offset < storage.length,
                  let manager = self.textLayoutManager, let content = manager.textContentManager else { return }
            self.prewarmLayoutWork = nil
            if self.isActivelyScrolling {
                self.pausedPrewarm = (offset, remainingRasters)
                return
            }
            // Yield between groups of paragraphs so the next selection or edit can cancel the rest.
            let batch = storage.mutableString.paragraphRange(for: NSRange(location: offset, length: min(2048, storage.length - offset)))
            let endOffset = NSMaxRange(batch)
            guard let start = content.location(content.documentRange.location, offsetBy: offset),
                  let end = content.location(content.documentRange.location, offsetBy: endOffset),
                  let range = NSTextRange(location: start, end: end) else { return }
            manager.ensureLayout(for: range)
            let painted = self.liveMarkdown.hasTables ? MarkdownWrappedTableRow.prewarmRasters(
                in: manager, range: range, scale: window.backingScaleFactor, limit: min(2, remainingRasters)
            ) : 0
            if endOffset < storage.length {
                self.schedulePrewarmLayoutIfNeeded(from: endOffset, remainingRasters: remainingRasters - painted)
            }
        }
        prewarmLayoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(offset == 0 ? 500 : 24), execute: work)
    }

    func committedSourceSnapshot() -> String {
        var snapshot = string
        if (textStorage?.length ?? snapshot.utf16.count) <= MarkdownLiveLayout.maximumLength {
            snapshot.makeContiguousUTF8()
        }
        return snapshot
    }

    private func publishCommittedEdit(afterEdit: Bool = true, immediateEditRange: NSRange? = nil) {
        guard !updatingMarkedText, !hasMarkedText() else { return }
        let snapshot = committedSourceSnapshot()
        synchronizeCommittedText?(snapshot)
        liveMarkdown.refresh(afterEdit: afterEdit, source: snapshot, immediateEditRange: immediateEditRange)
    }

    func formattedClipboardSelection() -> String? {
        guard selectedRanges.count == 1, selectedRange().length > 0 else { return nil }
        return liveMarkdown.formattedClipboardSelection(selectedRange())
    }

    func observeUndoManager(_ undoManager: UndoManager?) {
        for name: Notification.Name in [.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
        guard let undoManager else { return }
        for name: Notification.Name in [.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(undoHistoryDidChange(_:)), name: name, object: undoManager)
        }
    }

    @objc private func undoHistoryDidChange(_ notification: Notification) {
        publishCommittedEdit(afterEdit: false)
        updateTableToolbar()
    }

    @objc func toggleSourceMode(_ sender: Any?) {
        scrollTileOverlay?.invalidateAll()
        liveMarkdown.toggleSourceMode()
        onOutlineChanged?()
        refreshSmartPunctuation()
        updateTableToolbar()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyPreferences()
        window?.backgroundColor = editorTheme.background
    }

    func applyPreferences() {
        let desiredFont = NSFont.monospacedSystemFont(ofSize: CGFloat(AppPreferences.editorFontSize), weight: .regular)
        editorFontSize = desiredFont.pointSize
        let theme = AppPreferences.theme
        let appearanceName = effectiveAppearance.name
        if font != desiredFont || appliedTheme != theme || appliedAppearanceName != appearanceName {
            appliedTheme = theme
            appliedAppearanceName = appearanceName
            editorTheme = EditorTheme.palette(for: theme).resolved(for: effectiveAppearance)
            font = desiredFont
            textColor = editorTheme.text
            updateTableCaretAppearance()
            backgroundColor = editorTheme.background
            enclosingScrollView?.backgroundColor = editorTheme.background
            liveMarkdown.appearanceChanged()
            scrollTileOverlay?.invalidateAll()
        }
        let checksSpelling = AppPreferences.checksSpelling
        if isContinuousSpellCheckingEnabled != checksSpelling {
            isContinuousSpellCheckingEnabled = checksSpelling
            enabledTextCheckingTypes = checksSpelling ? NSTextCheckingResult.CheckingType.spelling.rawValue : 0
        }

        refreshSmartPunctuation()
        if !AppPreferences.emojiCompletion { emojiCompletion.dismiss() }
        let extensions = AppPreferences.markdownExtensions
        if rendersMermaid != AppPreferences.rendersMermaid || showsLocalImages != AppPreferences.showsLocalImages ||
            markdownExtensions != extensions {
            markdownExtensions = extensions
            rendersMermaid = AppPreferences.rendersMermaid
            showsLocalImages = AppPreferences.showsLocalImages
            updateMarkdownHoverTracking()
            liveMarkdown.updateEquationDocument()
            liveMarkdown.refreshProjectedParagraphs()
            scrollTileOverlay?.invalidateAll()
        }
        needsDisplay = true
        wrapsLines = AppPreferences.wrapsLines
        if let scrollView = enclosingScrollView, scrollView !== observedScrollView {
            if let observedScrollView {
                NotificationCenter.default.removeObserver(self, name: NSScrollView.willStartLiveScrollNotification, object: observedScrollView)
                NotificationCenter.default.removeObserver(self, name: NSScrollView.didEndLiveScrollNotification, object: observedScrollView)
            }
            observedScrollView = scrollView
            NotificationCenter.default.addObserver(
                self, selector: #selector(scrollWillStart(_:)), name: NSScrollView.willStartLiveScrollNotification, object: scrollView
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(scrollDidEnd(_:)), name: NSScrollView.didEndLiveScrollNotification, object: scrollView
            )
        }
        if let clipView = enclosingScrollView?.contentView, clipView !== observedClipView {
            if let observedClipView {
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: observedClipView)
                NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: observedClipView)
            }
            observedClipView = clipView
            clipView.postsBoundsChangedNotifications = true
            clipView.postsFrameChangedNotifications = true
            for notification in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(viewportDidChange(_:)), name: notification, object: clipView
                )
            }
        }
        updateLayoutWidth()
    }

    func refreshSmartPunctuation() {
        let enabled = AppPreferences.smartPunctuation && liveMarkdown.canContinueLine(at: selectedRange().location)
        if isAutomaticQuoteSubstitutionEnabled != enabled { isAutomaticQuoteSubstitutionEnabled = enabled }
        if isAutomaticDashSubstitutionEnabled != enabled { isAutomaticDashSubstitutionEnabled = enabled }
    }

    var currentHeadings: [DocumentHeadings.Heading]? { liveMarkdown.currentHeadings }

    var reusableLayout: MarkdownLiveLayout? { liveMarkdown.reusableLayout }

    var canReleasePresentation: Bool {
        liveMarkdown.editingMermaidOpening == nil && liveMarkdown.editingMath == nil &&
            mermaidViewer == nil && mermaidEditor == nil && imageDrag == nil && sharingPicker == nil && translationHost == nil
    }

    var usesSourceMode: Bool { liveMarkdown.usesSourceMode }

    var onOutlineChanged: (() -> Void)?
    var onZoomChanged: ((Int) -> Void)?

    func setRenderingActive(_ active: Bool) {
        if !active {
            cancelPrewarmLayout()
            cancelActiveScrollState()
            scrollTileOverlay?.invalidateAll()
        }
        liveMarkdown.setActive(active)
    }

    func discardRenderingCache() {
        cancelPrewarmLayout()
        cancelActiveScrollState()
        scrollTileOverlay?.invalidateAll()
        liveMarkdown.discardPresentation()
    }

    override func didChangeText() {
        notifyTextChange()
    }

    private func notifyTextChange(immediateEditRange: NSRange? = nil) {
        cancelPrewarmLayout()
        scrollTileOverlay?.invalidateAll()
        hideMermaidActions()
        hideTableEdgeButton()
        super.didChangeText()
        publishCommittedEdit(immediateEditRange: immediateEditRange)
        resolveTypingFragment()
        refreshSmartPunctuation()
        updateTableToolbar()
    }

    var activeTable: (blocks: MarkdownBlocks, table: MarkdownBlocks.Table)? {
        let selection = selectedRange()
        guard isEditable, !liveMarkdown.isSourceMode, !hasMarkedText(), selectedRanges.count == 1,
              selection.location != NSNotFound, NSMaxRange(selection) <= (string as NSString).length else { return nil }
        let blocks = MarkdownBlocks(text: string as NSString, selection: selection, hit: selection.location)
        guard let table = liveMarkdown.tableBlock(for: blocks) else { return nil }
        return (blocks, table)
    }

    func contextTable(for blocks: MarkdownBlocks) -> MarkdownBlocks.Table? {
        liveMarkdown.tableBlock(for: blocks, cell: contextTableCell)
    }

    func activeTableCellFrame() -> NSRect? {
        liveMarkdown.tableCellFrame(at: selectedRange().location)
    }

    func updateTableToolbar() {
        if let previous = lastFocusedTableCell { setNeedsDisplay(previous.insetBy(dx: -2, dy: -2)) }
        if !lastTableSelectionRects.isEmpty {
            for rect in lastTableSelectionRects { setNeedsDisplay(rect.insetBy(dx: -2, dy: -2)) }
            lastTableSelectionRects = []
        }
        let current = updateTableCaretAppearance()
        guard window != nil, let (blocks, table) = activeTable else {
            tableToolbar?.dismiss()
            return
        }
        if let current {
            setNeedsDisplay(current.insetBy(dx: -2, dy: -2))
        }
        if tableToolbar == nil {
            let toolbar = MarkdownTableToolbar(editor: self)
            addSubview(toolbar)
            tableToolbar = toolbar
        }
        tableToolbar?.show(blocks: blocks, table: table)
    }

    @discardableResult
    func updateTableCaretAppearance() -> NSRect? {
        let selection = selectedRange()
        let cell = isEditable && selectedRanges.count == 1 && selection.length == 0 ?
            liveMarkdown.tableCellFrame(at: selection.location) : nil
        // TextKit can render its insertion indicator without calling drawInsertionPoint.
        drawsTableCaret = cell != nil
        let color = drawsTableCaret ? NSColor.clear : editorTheme.text
        if insertionPointColor != color { insertionPointColor = color }
        return cell
    }

    @objc private func scrollWillStart(_ notification: Notification) {
        beginActiveScroll(fromLiveScroll: true)
    }

    @objc private func scrollDidEnd(_ notification: Notification) {
        finishActiveScroll()
    }

    private func beginActiveScroll(fromLiveScroll: Bool) {
        if fromLiveScroll { isInLiveScroll = true }
        lastScrollEventTime = ProcessInfo.processInfo.systemUptime
        if !isActivelyScrolling {
            isActivelyScrolling = true
            if showsMarkdownLinkCursor { invalidateMarkdownLinkCursor() }
            if hoveredMermaidOffset != nil || mermaidActions?.isHidden == false { hideMermaidActions() }
            if hoveredTableEdge != nil || tableEdgeButton?.isHidden == false { hideTableEdgeButton() }
        }
        if !isInLiveScroll {
            scheduleScrollSettle()
        } else {
            scrollSettleWork?.cancel()
            scrollSettleWork = nil
        }
    }

    private func scheduleScrollSettle(after delay: TimeInterval = 0.1) {
        guard scrollSettleWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scrollSettleWork = nil
            if self.isInLiveScroll { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - self.lastScrollEventTime
            if RunLoop.current.currentMode == .eventTracking || elapsed < 0.09 {
                self.scheduleScrollSettle(after: max(0.03, 0.1 - elapsed))
                return
            }
            self.finishActiveScroll()
        }
        scrollSettleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func finishActiveScroll() {
        scrollSettleWork?.cancel()
        scrollSettleWork = nil
        isInLiveScroll = false
        guard isActivelyScrolling else { return }
        isActivelyScrolling = false
        if let pausedPrewarm {
            schedulePrewarmLayoutIfNeeded(from: pausedPrewarm.offset, remainingRasters: pausedPrewarm.remainingRasters)
        }
        if deferredTableFocusRedraw {
            deferredTableFocusRedraw = false
            let visible = visibleRect
            if let previous = lastFocusedTableCell, previous.intersects(visible) {
                setNeedsDisplay(previous.insetBy(dx: -2, dy: -2))
            }
            if let current = updateTableCaretAppearance(), current.intersects(visible) {
                setNeedsDisplay(current.insetBy(dx: -2, dy: -2))
            }
        }
    }

    private func cancelActiveScrollState() {
        scrollSettleWork?.cancel()
        scrollSettleWork = nil
        isInLiveScroll = false
        isActivelyScrolling = false
        deferredTableFocusRedraw = false
    }

    @objc private func viewportDidChange(_ notification: Notification) {
        if let viewport = observedClipView?.bounds {
            if viewport.origin != lastObservedScrollOrigin {
                lastObservedScrollOrigin = viewport.origin
                beginActiveScroll(fromLiveScroll: false)
            } else if !isActivelyScrolling {
                if showsMarkdownLinkCursor { invalidateMarkdownLinkCursor() }
                if hoveredMermaidOffset != nil || mermaidActions?.isHidden == false { hideMermaidActions() }
                if hoveredTableEdge != nil || tableEdgeButton?.isHidden == false { hideTableEdgeButton() }
            }
            if wrapsLines, viewport.width == lastLayoutViewportWidth { return }
        }
        updateLayoutWidth()
    }

    @discardableResult
    func updateLayoutWidth(refreshProjection: Bool = true) -> Bool {
        guard !updatingLayoutWidth, let scrollView = enclosingScrollView, let textContainer,
              let manager = textLayoutManager else { return false }
        let viewport = scrollView.contentView.bounds
        guard viewport.width > 0, viewport.height > 0 else { return false }
        lastLayoutViewportWidth = viewport.width
        updatingLayoutWidth = true
        defer { updatingLayoutWidth = false }

        let magnified = scrollView.magnification > 1
        let layoutWidth = magnified ? max(viewport.width, scrollView.contentView.frame.width) : viewport.width
        let zoom = Int((scrollView.magnification * 100).rounded())
        if zoomPercent != zoom {
            zoomPercent = zoom
            scrollTileOverlay?.invalidateAll()
            onZoomChanged?(zoom)
        }
        let margin = max(0, layoutWidth * 0.05 - textContainer.lineFragmentPadding)
        if textContainerInset.width != margin {
            textContainerInset = NSSize(width: margin, height: textContainerInset.height)
        }
        let inset = 2 * margin
        let padding = 2 * textContainer.lineFragmentPadding
        let tableWidth = liveMarkdown.maximumTableWidth
        let tableExtent = tableWidth > 0 ? ceil(tableWidth + inset + padding + 2) : 0
        let width: CGFloat
        if wrapsLines {
            width = layoutWidth
        } else {
            if textContainer.widthTracksTextView { textContainer.widthTracksTextView = false }
            if textContainer.containerSize.width != .greatestFiniteMagnitude {
                textContainer.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            }
            manager.ensureLayout(for: CGRect(
                x: viewport.minX, y: max(0, viewport.minY - textContainerInset.height),
                width: viewport.width, height: viewport.height
            ))
            width = max(layoutWidth, tableExtent, ceil(manager.usageBoundsForTextContainer.maxX + inset))
        }

        let horizontal = !wrapsLines || magnified
        let availableWidth = max(1, layoutWidth - inset - padding)
        let nextTableWidth = wrapsLines && tableWidth > 0 ? availableWidth : nil
        let tableWidthChanged = tableFitWidth != nextTableWidth
        let attachmentWidthChanged = (liveMarkdown.hasDiagrams || liveMarkdown.hasNumberedMath) &&
            availableContentWidth != availableWidth
        availableContentWidth = availableWidth
        tableFitWidth = nextTableWidth
        if scrollView.hasHorizontalScroller != horizontal { scrollView.hasHorizontalScroller = horizontal }
        if textContainer.widthTracksTextView != wrapsLines { textContainer.widthTracksTextView = wrapsLines }
        if isHorizontallyResizable == wrapsLines { isHorizontallyResizable = !wrapsLines }
        autoresizingMask = []
        if frame.width != width { setFrameSize(NSSize(width: width, height: frame.height)) }
        if wrapsLines {
            let containerWidth = max(1, width - inset)
            if textContainer.containerSize.width != containerWidth {
                textContainer.containerSize = NSSize(width: containerWidth, height: .greatestFiniteMagnitude)
            }
        }
        if !horizontal, viewport.minX != 0 {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: viewport.minY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        if refreshProjection {
            if attachmentWidthChanged {
                liveMarkdown.refreshProjectedParagraphs()
            } else if tableWidthChanged {
                liveMarkdown.refreshTableProjections()
            }
        }
        return tableWidthChanged || attachmentWidthChanged
    }

    @objc func zoomEditor(_ sender: Any) {
        let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSButton)?.tag
        guard let tag, let zoom = Zoom(rawValue: tag), let scroll = enclosingScrollView else { return }
        let center = scroll.contentView.bounds
        scroll.setMagnification(zoom.scale(in: scroll), centeredAt: NSPoint(x: center.midX, y: center.midY))
        updateLayoutWidth()
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        if hasMarkedText(), !updatingMarkedText {
            commitMarkedText(insertString, replacementRange: replacementRange)
            return
        }
        if replacementRange.location == NSNotFound {
            moveInsertionPoint(forward: true, inserting: true)
            if let input = insertString as? String {
                if input == "|", liveMarkdown.escapeTablePipeIfNeeded(at: selectedRange()) {
                    let range = selectedRange()
                    _ = apply(MarkdownEdit(range: range, replacement: "\\|",
                                           selection: NSRange(location: range.location + 2, length: 0)))
                    return
                }
                if handlePairedInput(input) { return }
            }
        }
        let range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        let mathInput = mathInputPosition(for: range)
        super.insertText(insertString, replacementRange: replacementRange)
        restoreMathCaret(after: mathInput)
        invalidateTypingParagraph(at: range)
        if AppPreferences.emojiCompletion { scheduleEmojiCompletion() }
    }

    var canCompleteEmoji: Bool {
        guard AppPreferences.emojiCompletion, editingContext != nil, selectedRange().length == 0 else { return false }
        return liveMarkdown.canCompleteEmoji(at: selectedRange().location)
    }

    private var emojiCompletionScheduled = false

    private func scheduleEmojiCompletion() {
        guard !emojiCompletionScheduled else { return }
        emojiCompletionScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.emojiCompletionScheduled = false
            self.emojiCompletion.refresh()
        }
    }

    override func doCommand(by selector: Selector) {
        if AppPreferences.emojiCompletion && emojiCompletion.handle(selector) { return }
        super.doCommand(by: selector)
    }

    override func insertTab(_ sender: Any?) {
        if moveToAdjacentTableCell(forward: true) { return }
        if isEditable, !hasMarkedText(), selectedRanges.count == 1, !usesSourceMode,
           let edit = MarkdownEditingContext.indentList(in: string, at: selectedRange(), indent: true),
           apply(edit) { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        if moveToAdjacentTableCell(forward: false) { return }
        if isEditable, !hasMarkedText(), selectedRanges.count == 1, !usesSourceMode,
           let edit = MarkdownEditingContext.indentList(in: string, at: selectedRange(), indent: false),
           apply(edit) { return }
        super.insertBacktab(sender)
    }

    private func moveToAdjacentTableCell(forward: Bool) -> Bool {
        let selection = selectedRange()
        guard isEditable, selectedRanges.count == 1,
              let navigation = liveMarkdown.tableNavigation(from: selection, forward: forward) else { return false }
        switch navigation {
        case .move(let offset):
            let caret = NSRange(location: offset, length: 0)
            setSelectedRange(caret, affinity: .downstream, stillSelecting: false)
            scrollRangeToVisible(caret)
        case .edit(let edit):
            applyTableStructureEdit(edit)
        case .stay:
            break
        }
        return true
    }

    private func handlePairedInput(_ input: String) -> Bool {
        guard editingContext != nil, input.utf16.count == 1 else { return false }
        let range = selectedRange()
        guard !liveMarkdown.isInsideCodeOrMath(at: range.location) else { return false }
        let source = string as NSString
        let character = (input as NSString).character(at: 0)
        let pairs: [String: String] = ["(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'"]
        let markdownMarkers: Set<String> = ["*", "_", "~"]
        let inProse = liveMarkdown.canContinueLine(at: range.location)
        let markdownPair = AppPreferences.pairsMarkdown && inProse && markdownMarkers.contains(input)
        let bracketPair = AppPreferences.pairsBrackets && (pairs[input] != nil || pairs.values.contains(input))
        guard markdownPair || bracketPair else { return false }

        let previous = range.location > 0 ? source.character(at: range.location - 1) : nil
        if previous == 92 { return false }
        if range.length == 0 {
            if (markdownPair || pairs.values.contains(input)), range.location < source.length,
               source.character(at: range.location) == character {
                setSelectedRange(NSRange(location: range.location + 1, length: 0))
                return true
            }
            if markdownPair {
                let start = source.lineRange(for: range).location
                let prefix = source.substring(with: NSRange(location: start, length: range.location - start))
                if prefix.trimmingCharacters(in: .whitespaces).isEmpty { return false }
            }
            if input == "'", let previous, let scalar = UnicodeScalar(previous),
               CharacterSet.alphanumerics.contains(scalar) { return false }
        }

        guard let closer = markdownPair ? input : pairs[input] else { return false }
        return apply(MarkdownEdit(range: range, replacement: input + source.substring(with: range) + closer,
                                  selection: NSRange(location: range.location + 1, length: range.length)))
    }

    func scrollHeadingToTop(_ position: NSRange) {
        guard let window, let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        // Bring distant TextKit fragments into the viewport before measuring the heading.
        scrollRangeToVisible(position)
        let caret = firstRect(forCharacterRange: position, actualRange: nil)
        guard caret.height > 0 else { return }
        let heading = clip.convert(window.convertFromScreen(caret), from: nil)
        var proposed = clip.bounds
        proposed.origin.y = heading.minY - textContainerInset.height
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(clip)
    }

    func scheduleTypewriterCentering() {
        guard AppPreferences.typewriterMode, !typewriterCenteringScheduled else { return }
        typewriterCenteringScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.typewriterCenteringScheduled = false
            self.centerTypewriterCaret()
        }
    }

    func centerTypewriterCaret() {
        guard AppPreferences.typewriterMode, !hasMarkedText(), selectedRange().length == 0,
              let window, window.firstResponder === self, let scroll = enclosingScrollView else { return }
        let caret = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
        guard caret.height > 0 else { return }
        let clip = scroll.contentView
        let local = clip.convert(window.convertFromScreen(caret), from: nil)
        var proposed = clip.bounds
        proposed.origin.y = local.midY - proposed.height / 2
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(clip)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if AppPreferences.emojiCompletion { emojiCompletion.dismiss() }
        if !hasMarkedText() && !updatingMarkedText {
            if replacementRange.location == NSNotFound { moveInsertionPoint(forward: true, inserting: true) }
            let originalRange = replacementRange.location == NSNotFound ? self.selectedRange() : replacementRange
            if let storage = textStorage, originalRange.location != NSNotFound, NSMaxRange(originalRange) <= storage.length {
                markedTextOriginal = MarkedTextOriginal(text: storage.attributedSubstring(from: originalRange),
                                                        selection: selectedRanges, affinity: selectionAffinity)
            }
        }
        let previousMark = hasMarkedText() ? markedRange() : nil
        let wasUpdating = updatingMarkedText
        updatingMarkedText = true
        let undo = undoManager
        undo?.disableUndoRegistration()
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        undo?.enableUndoRegistration()
        if hasMarkedText() { invalidateTypingParagraph(at: markedRange()) }
        if !hasMarkedText() && !wasUpdating {
            if let previousMark, let original = markedTextOriginal, let storage = textStorage,
               previousMark.location <= storage.length {
                storage.insert(original.text, at: previousMark.location)
                setSelectedRanges(original.selection, affinity: original.affinity, stillSelecting: false)
            }
            markedTextOriginal = nil
        }
        updatingMarkedText = wasUpdating
        if !hasMarkedText() && !wasUpdating { publishCommittedEdit(afterEdit: false) }
        updateTableToolbar()
    }

    override func unmarkText() {
        let range = markedRange()
        if !updatingMarkedText, hasMarkedText(), let storage = textStorage,
           range.location != NSNotFound, NSMaxRange(range) <= storage.length {
            let selection = selectedRanges
            let affinity = selectionAffinity
            commitMarkedText((storage.string as NSString).substring(with: range), replacementRange: range)
            setSelectedRanges(selection, affinity: affinity, stillSelecting: false)
        } else {
            super.unmarkText()
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, cancelMarkedText() { return }
        resolveTypingFragment()
        super.keyDown(with: event)
    }

    private func resolveTypingFragment() {
        let caret = selectedRange()
        guard !usesSourceMode, caret.length == 0, isEditable,
              let storage = textStorage, storage.length > 0, storage.length <= MarkdownLiveLayout.maximumLength,
              caret.location <= storage.length,
              let manager = textLayoutManager, let content = manager.textContentManager,
              let location = content.location(content.documentRange.location,
                                              offsetBy: min(caret.location, storage.length - 1)) else { return }
        // Ask for the current fragment before AppKit handles the next key. Limit the query to the caret.
        _ = manager.textLayoutFragment(for: location)
    }

    private func restoreMarkedText(_ marked: NSRange, original: MarkedTextOriginal?, in storage: NSTextStorage) {
        let undo = undoManager
        undo?.disableUndoRegistration()
        super.unmarkText()
        storage.replaceCharacters(in: marked, with: original?.text ?? NSAttributedString(string: ""))
        if let original { setSelectedRanges(original.selection, affinity: original.affinity, stillSelecting: false) }
        undo?.enableUndoRegistration()
    }

    private func commitMarkedText(_ string: Any, replacementRange: NSRange) {
        let marked = markedRange()
        guard let storage = textStorage, marked.location != NSNotFound, NSMaxRange(marked) <= storage.length else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        let original = markedTextOriginal
        let originalLength = original?.text.length ?? 0
        let replacement = replacementBeforeComposition(replacementRange, marked: marked, originalLength: originalLength)
        markedTextOriginal = nil
        updatingMarkedText = true
        restoreMarkedText(marked, original: original, in: storage)

        // Register the confirmed candidate as one edit against the original text.
        let mathInput = mathInputPosition(for: replacement)
        super.insertText(string, replacementRange: replacement)
        restoreMathCaret(after: mathInput)
        updatingMarkedText = false
        publishCommittedEdit(afterEdit: false)
        invalidateTypingParagraph(at: replacement)
        updateTableToolbar()
    }

    private func invalidateTypingParagraph(at replacement: NSRange) {
        let caret = selectedRange()
        guard !usesSourceMode, let storage = textStorage, storage.length <= MarkdownLiveLayout.maximumLength,
              caret.length == 0, replacement.location >= 0, replacement.location < storage.length,
              let manager = textLayoutManager, let content = manager.textContentManager else { return }
        let paragraph = storage.mutableString.lineRange(for: NSRange(location: replacement.location, length: 0))
        let endOffset = NSMaxRange(paragraph)
        guard caret.location < endOffset || (caret.location == endOffset && endOffset == storage.length),
              let start = content.location(content.documentRange.location, offsetBy: paragraph.location),
              let end = content.location(start, offsetBy: paragraph.length),
              let range = NSTextRange(location: start, end: end) else { return }
        // Consecutive edits can leave a TextKit fragment positioned at its neighbor's origin.
        manager.invalidateLayout(for: range)
    }

    private func replacementBeforeComposition(_ range: NSRange, marked: NSRange, originalLength: Int) -> NSRange {
        let original = NSRange(location: marked.location, length: originalLength)
        if range.location == NSNotFound || range == marked { return original }
        func map(_ offset: Int, upperBound: Bool) -> Int {
            if offset <= marked.location { return offset }
            if offset >= NSMaxRange(marked) { return offset + originalLength - marked.length }
            return upperBound ? NSMaxRange(original) : original.location
        }
        let start = map(range.location, upperBound: false)
        let end = map(NSMaxRange(range), upperBound: range.length > 0)
        return NSRange(location: start, length: end - start)
    }

    @discardableResult
    private func cancelMarkedText() -> Bool {
        guard hasMarkedText(), let storage = textStorage else { return false }
        let marked = markedRange()
        guard marked.location != NSNotFound, NSMaxRange(marked) <= storage.length else { return false }
        let original = markedTextOriginal
        markedTextOriginal = nil
        updatingMarkedText = true
        restoreMarkedText(marked, original: original, in: storage)
        inputContext?.discardMarkedText()
        if original == nil { setSelectedRange(NSRange(location: marked.location, length: 0)) }
        breakUndoCoalescing()
        updatingMarkedText = false
        publishCommittedEdit(afterEdit: false)
        updateTableToolbar()
        return true
    }

    private var unselectedClipboardLine: NSRange? {
        let selection = selectedRange()
        let source = string as NSString
        guard AppPreferences.wholeLineClipboard, !hasMarkedText(), selectedRanges.count == 1,
              selection.length == 0, selection.location < source.length else { return nil }
        return source.lineRange(for: selection)
    }

    override func cut(_ sender: Any?) {
        if !cutUsingPreference(to: .general) { super.cut(sender) }
    }

    @discardableResult
    func cutUsingPreference(to board: NSPasteboard) -> Bool {
        guard isEditable, !hasMarkedText(), selectedRanges.count == 1,
              let selected = unselectedClipboardLine ?? (selectedRange().length > 0 ? selectedRange() : nil) else { return false }
        let range = liveMarkdown.imageDeletionRange(from: selected, backward: false) ?? selected
        let raw = (string as NSString).substring(with: range)
        let image = liveMarkdown.imageTransfer(for: range)
        let formatted = range == selected ? formattedClipboardSelection() ?? raw : raw
        let edit = liveMarkdown.tableDeletion(from: range, backward: false) ??
            MarkdownEdit(range: range, replacement: "", selection: NSRange(location: range.location, length: 0))
        if apply(edit) {
            if let image { image.write(to: board) }
            else { writeDefaultCopy(raw, formatted: formatted, to: board) }
        }
        return true
    }

    override func copy(_ sender: Any?) {
        if !copyUsingPreference(to: .general) { super.copy(sender) }
    }

    @discardableResult
    func copyUsingPreference(to board: NSPasteboard) -> Bool {
        if selectedRanges.count == 1, let image = liveMarkdown.imageTransfer(for: selectedRange()) {
            image.write(to: board)
            return true
        }
        if let line = unselectedClipboardLine {
            let raw = (string as NSString).substring(with: line)
            writeDefaultCopy(raw, formatted: raw, to: board)
            return true
        }
        guard let source = selectedSource else { return false }
        if AppPreferences.copyFormat != .markdown,
           selectedRanges.count == 1,
           let visible = liveMarkdown.wrappedTableVisibleText(for: selectedRange()) {
            writeDefaultCopy(visible, formatted: visible, to: board)
            return true
        }
        writeDefaultCopy(source, formatted: formattedClipboardSelection() ?? source, to: board)
        return true
    }

    private func writeDefaultCopy(_ raw: String, formatted: String, to board: NSPasteboard) {
        switch AppPreferences.copyFormat {
        case .formatted:
            TyporaClipboard.write(raw, formatted: formatted, to: board, includeHTML: true)
        case .markdown:
            TyporaClipboard.write(raw, formatted: formatted, to: board)
        case .plain:
            board.clearContents()
            board.setString(MarkdownClipboard.plainText(for: formatted), forType: .string)
        }
    }

    override func paste(_ sender: Any?) {
        if !pasteMarkdown(from: .general) { pasteAsPlainText(sender) }
    }

    @discardableResult
    func pasteMarkdown(from board: NSPasteboard) -> Bool {
        guard !hasMarkedText(), isEditable, selectedRanges.count == 1 else { return false }
        if var markdown = MarkdownImageTransfer.read(from: board)?.markup(in: documentURL) ??
            TyporaClipboard.read(from: board) ??
            TyporaClipboard.readSpreadsheetTable(from: board) ??
            TyporaClipboard.readRichHTML(from: board) {
            moveInsertionPoint(forward: true, inserting: true)
            let range = selectedRange()
            if liveMarkdown.isInsideTableCell(range) {
                let sanitized = sanitizeForTableCell(markdown)
                apply(MarkdownEdit(range: range, replacement: sanitized,
                                   selection: NSRange(location: range.location + sanitized.utf16.count, length: 0)))
                return true
            }
            let nsString = string as NSString
            let isTableBlock = MarkdownBlocks(text: markdown as NSString, selection: NSRange(location: 0, length: 0), hit: 0).table != nil
            if isTableBlock {
                let startsAtLine = range.location == 0 ||
                    nsString.character(at: range.location - 1) == 10 ||
                    nsString.character(at: range.location - 1) == 13
                if !startsAtLine && !markdown.hasPrefix("\n") {
                    markdown = "\n\n" + markdown
                }
                let after = NSMaxRange(range)
                let hasTrailingBlankLine: Bool
                if after >= nsString.length {
                    hasTrailingBlankLine = false
                } else {
                    let next = nsString.character(at: after)
                    hasTrailingBlankLine = (next == 10 || next == 13)
                }
                if !hasTrailingBlankLine && !markdown.hasSuffix("\n") {
                    markdown += "\n\n"
                }
            }
            apply(MarkdownEdit(range: range, replacement: markdown,
                               selection: NSRange(location: range.location + markdown.utf16.count, length: 0)))
            return true
        }
        return canPasteImage(from: board) && readSelection(from: board)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        moveInsertionPoint(forward: true, inserting: true)
        let range = selectedRange()
        if isEditable, !hasMarkedText(), selectedRanges.count == 1, liveMarkdown.isInsideTableCell(range),
           let plain = NSPasteboard.general.string(forType: .string) {
            let sanitized = sanitizeForTableCell(plain)
            apply(MarkdownEdit(range: range, replacement: sanitized,
                               selection: NSRange(location: range.location + sanitized.utf16.count, length: 0)))
            return
        }
        super.pasteAsPlainText(sender)
    }

    private func sanitizeForTableCell(_ text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var result = ""
        var escaped = false
        for character in normalized {
            if character == "|" && !escaped { result.append("\\") }
            if character == "\n" {
                result.append("<br>")
            } else {
                result.append(character)
            }
            escaped = character == "\\" && !escaped
        }
        return result
    }

    override func insertNewline(_ sender: Any?) {
        resolveTypingFragment()
        if let mathInput = mathInputPosition(for: selectedRange()) {
            super.insertNewline(sender)
            restoreMathCaret(after: mathInput)
            return
        }
        if isEditable, selectedRanges.count == 1, let edit = liveMarkdown.insertTableLineBreak(from: selectedRange()) {
            if apply(edit, refreshLayoutImmediately: true) { scrollRangeToVisible(selectedRange()) }
            return
        }
        if isEditable, !hasMarkedText(), selectedRanges.count == 1, selectedRange().length == 0,
           let edit = MarkdownEditingContext.continueLine(in: string, at: selectedRange().location),
           liveMarkdown.canContinueLine(at: selectedRange().location), apply(edit) {
            return
        }
        super.insertNewline(sender)
    }

    private func mathInputPosition(for range: NSRange) -> (range: NSRange, previousLength: Int)? {
        guard isEditable, liveMarkdown.isEditingMath(in: range), let storage = textStorage else { return nil }
        return (range, storage.length)
    }

    private func restoreMathCaret(after input: (range: NSRange, previousLength: Int)?) {
        guard let input, !hasMarkedText(), let storage = textStorage else { return }
        let change = storage.length - input.previousLength
        let offset = NSMaxRange(input.range) + change
        guard offset >= input.range.location, offset <= storage.length else { return }
        liveMarkdown.adjustMathEditingRange(by: change)
        let caret = NSRange(location: offset, length: 0)
        // TextKit can advance across the projected delimiters after inserting at the end of a formula line.
        if selectedRange() != caret { setSelectedRange(caret, affinity: .upstream, stillSelecting: false) }
    }

    override func moveLeft(_ sender: Any?) {
        if let offset = liveMarkdown.horizontalTableStep(from: selectedRange(), forward: false) {
            setSelectedRange(NSRange(location: offset, length: 0))
            needsDisplay = true
            return
        }
        super.moveLeft(sender)
        moveInsertionPoint(forward: false)
    }

    override func moveRight(_ sender: Any?) {
        if let offset = liveMarkdown.horizontalTableStep(from: selectedRange(), forward: true) {
            setSelectedRange(NSRange(location: offset, length: 0))
            needsDisplay = true
            return
        }
        super.moveRight(sender)
        moveInsertionPoint(forward: true)
    }

    override func moveLeftAndModifySelection(_ sender: Any?) {
        let sel = selectedRange()
        let activeEdge = selectionAffinity == .upstream ? sel.location : NSMaxRange(sel)
        if let next = liveMarkdown.horizontalTableStep(from: NSRange(location: activeEdge, length: 0), forward: false) {
            let anchor = selectionAffinity == .upstream ? NSMaxRange(sel) : sel.location
            let low = min(anchor, next)
            let high = max(anchor, next)
            setSelectedRange(NSRange(location: low, length: high - low), affinity: next < anchor ? .upstream : .downstream, stillSelecting: false)
            needsDisplay = true
            return
        }
        super.moveLeftAndModifySelection(sender)
    }

    override func moveRightAndModifySelection(_ sender: Any?) {
        let sel = selectedRange()
        let activeEdge = selectionAffinity == .upstream ? sel.location : NSMaxRange(sel)
        if let next = liveMarkdown.horizontalTableStep(from: NSRange(location: activeEdge, length: 0), forward: true) {
            let anchor = selectionAffinity == .upstream ? NSMaxRange(sel) : sel.location
            let low = min(anchor, next)
            let high = max(anchor, next)
            setSelectedRange(NSRange(location: low, length: high - low), affinity: next >= anchor ? .downstream : .upstream, stillSelecting: false)
            needsDisplay = true
            return
        }
        super.moveRightAndModifySelection(sender)
    }

    override func deleteBackward(_ sender: Any?) {
        if !deleteImage(backward: true) && !deleteLineBreak(backward: true) &&
            !deleteEmptyPair() && !deleteInTable(backward: true) {
            moveInsertionPoint(forward: false)
            super.deleteBackward(sender)
        }
        if AppPreferences.emojiCompletion { scheduleEmojiCompletion() }
    }

    private func deleteEmptyPair() -> Bool {
        guard isEditable, !hasMarkedText(), selectedRanges.count == 1 else { return false }
        let selection = selectedRange()
        let source = string as NSString
        guard selection.length == 0, selection.location > 0, selection.location < source.length else { return false }
        let left = source.character(at: selection.location - 1)
        let right = source.character(at: selection.location)
        let isPair = (left == 40 && right == 41) || (left == 91 && right == 93) || (left == 123 && right == 125) ||
            (left == 34 && right == 34) || (left == 39 && right == 39) ||
            (left == 42 && right == 42) || (left == 95 && right == 95) || (left == 126 && right == 126)
        guard isPair else { return false }
        return apply(MarkdownEdit(range: NSRange(location: selection.location - 1, length: 2),
                                  replacement: "", selection: NSRange(location: selection.location - 1, length: 0)))
    }

    override func deleteForward(_ sender: Any?) {
        if deleteImage(backward: false) || deleteLineBreak(backward: false) || deleteInTable(backward: false) { return }
        moveInsertionPoint(forward: true)
        super.deleteForward(sender)
    }

    override func moveUp(_ sender: Any?) {
        if let step = liveMarkdown.verticalTableStep(from: selectedRange(), affinity: selectionAffinity, down: false) {
            setSelectedRange(NSRange(location: step.offset, length: 0), affinity: step.affinity, stillSelecting: false)
            scrollRangeToVisible(selectedRange())
            needsDisplay = true
            return
        }
        super.moveUp(sender)
    }

    override func moveDown(_ sender: Any?) {
        if let step = liveMarkdown.verticalTableStep(from: selectedRange(), affinity: selectionAffinity, down: true) {
            setSelectedRange(NSRange(location: step.offset, length: 0), affinity: step.affinity, stillSelecting: false)
            scrollRangeToVisible(selectedRange())
            needsDisplay = true
            return
        }
        super.moveDown(sender)
    }

    override func moveToBeginningOfLine(_ sender: Any?) {
        if let boundary = liveMarkdown.tableLineBoundary(from: selectedRange(), affinity: selectionAffinity, toEnd: false) {
            setSelectedRange(NSRange(location: boundary.offset, length: 0), affinity: boundary.affinity, stillSelecting: false)
            needsDisplay = true
            return
        }
        super.moveToBeginningOfLine(sender)
    }

    override func moveToEndOfLine(_ sender: Any?) {
        if let boundary = liveMarkdown.tableLineBoundary(from: selectedRange(), affinity: selectionAffinity, toEnd: true) {
            setSelectedRange(NSRange(location: boundary.offset, length: 0), affinity: boundary.affinity, stillSelecting: false)
            needsDisplay = true
            return
        }
        super.moveToEndOfLine(sender)
    }

    override func moveWordLeft(_ sender: Any?) {
        if let offset = liveMarkdown.tableWordStep(from: selectedRange(), forward: false) {
            setSelectedRange(NSRange(location: offset, length: 0))
            needsDisplay = true
            return
        }
        super.moveWordLeft(sender)
    }

    override func moveWordRight(_ sender: Any?) {
        if let offset = liveMarkdown.tableWordStep(from: selectedRange(), forward: true) {
            setSelectedRange(NSRange(location: offset, length: 0))
            needsDisplay = true
            return
        }
        super.moveWordRight(sender)
    }

    override func delete(_ sender: Any?) {
        if !deleteImage(backward: false) && !deleteLineBreak(backward: false) && !deleteInTable(backward: false) {
            super.delete(sender)
        }
    }

    override func deleteWordBackward(_ sender: Any?) {
        if isEditable, selectedRanges.count == 1,
           let edit = liveMarkdown.tableCompoundDeletion(from: selectedRange(), affinity: selectionAffinity, kind: .wordBackward)
            ?? liveMarkdown.proseCompoundDeletion(from: selectedRange(), kind: .wordBackward) {
            _ = apply(edit)
            return
        }
        super.deleteWordBackward(sender)
    }

    override func deleteToBeginningOfLine(_ sender: Any?) {
        if isEditable, selectedRanges.count == 1,
           let edit = liveMarkdown.tableCompoundDeletion(from: selectedRange(), affinity: selectionAffinity, kind: .toBeginningOfLine)
            ?? liveMarkdown.proseCompoundDeletion(from: selectedRange(), kind: .toBeginningOfLine) {
            _ = apply(edit)
            return
        }
        super.deleteToBeginningOfLine(sender)
    }

    override func deleteToEndOfLine(_ sender: Any?) {
        if isEditable, selectedRanges.count == 1,
           let edit = liveMarkdown.tableCompoundDeletion(from: selectedRange(), affinity: selectionAffinity, kind: .toEndOfLine)
            ?? liveMarkdown.proseCompoundDeletion(from: selectedRange(), kind: .toEndOfLine) {
            _ = apply(edit)
            return
        }
        super.deleteToEndOfLine(sender)
    }

    override func deleteToEndOfParagraph(_ sender: Any?) {
        if isEditable, selectedRanges.count == 1,
           let edit = liveMarkdown.tableCompoundDeletion(from: selectedRange(), affinity: selectionAffinity, kind: .toEndOfLine)
            ?? liveMarkdown.proseCompoundDeletion(from: selectedRange(), kind: .toEndOfLine) {
            _ = apply(edit)
            return
        }
        super.deleteToEndOfParagraph(sender)
    }

    private func deleteImage(backward: Bool) -> Bool {
        guard isEditable, selectedRanges.count == 1,
              let range = liveMarkdown.imageDeletionRange(from: selectedRange(), backward: backward) else { return false }
        return apply(MarkdownEdit(range: range, replacement: "", selection: NSRange(location: range.location, length: 0)))
    }

    private func deleteLineBreak(backward: Bool) -> Bool {
        guard isEditable, selectedRanges.count == 1,
              let range = liveMarkdown.lineBreakDeletionRange(from: selectedRange(), backward: backward) else { return false }
        return apply(MarkdownEdit(range: range, replacement: "", selection: NSRange(location: range.location, length: 0)))
    }

    private func deleteInTable(backward: Bool) -> Bool {
        guard isEditable, selectedRanges.count == 1,
              let edit = liveMarkdown.tableDeletion(from: selectedRange(), backward: backward)
        else { return false }
        if edit.range.length > 0 {
            apply(edit)
        } else if backward, let row = liveMarkdown.deleteEmptyTableRow(from: selectedRange()) {
            applyTableStructureEdit(row)
        }
        return true
    }

    private func moveInsertionPoint(forward: Bool, inserting: Bool = false) {
        let selection = selectedRange()
        guard selectedRanges.count == 1, selection.length == 0, !hasMarkedText() else { return }
        let offset = liveMarkdown.editingOffset(selection.location, forward: forward, insertion: inserting)
        if offset != selection.location { setSelectedRange(NSRange(location: offset, length: 0)) }
    }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
        returnType: NSPasteboard.PasteboardType?) -> Any? {
        if sendType == nil, let returnType, NSImage.imageTypes.contains(returnType.rawValue),
           window?.representedURL != nil, canInsertImage {
            return self
        }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    override func readSelection(from pasteboard: NSPasteboard) -> Bool {
        if let document = window?.representedURL, document.isFileURL, canInsertImage {
            if let pdf = pasteboard.data(forType: .pdf) {
                return insertImportedAttachment(pdf, extension: "pdf", beside: document)
            }
            if pasteboard.canReadItem(withDataConformingToTypes: NSImage.imageTypes),
               let image = NSImage(pasteboard: pasteboard) {
                return insertImportedImage(image, beside: document)
            }
        }
        return super.readSelection(from: pasteboard)
    }

    override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        guard imageDrag != nil else { return super.draggingSession(session, sourceOperationMaskFor: context) }
        return context == .withinApplication ? [.copy, .move] : .copy
    }

    override func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if imageDrag != nil { imageDrag = nil }
        else { super.draggingSession(session, endedAt: screenPoint, operation: operation) }
    }

    private func imageDropOperation(_ sender: any NSDraggingInfo) -> NSDragOperation? {
        guard sender.draggingPasteboard.availableType(from: [MarkdownImageTransfer.type]) != nil else { return nil }
        guard isEditable, !hasMarkedText() else { return [] }
        return sender.draggingSource as? MarkdownTextView === self ? .move : .copy
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let operation = imageDropOperation(sender) { return operation }
        return acceptsFileDrop(from: sender) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let operation = imageDropOperation(sender) { return operation }
        return acceptsFileDrop(from: sender) ? .copy : super.draggingUpdated(sender)
    }

    private func imageDropOffset(_ sender: any NSDraggingInfo) -> Int? {
        let index = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        guard index != NSNotFound, index <= string.utf16.count else { return nil }
        return liveMarkdown.editingOffset(index, forward: true, insertion: true)
    }

    func moveImage(range: NSRange, markup: String, to offset: Int) -> Bool {
        let source = string as NSString
        guard isEditable, !hasMarkedText(), NSMaxRange(range) <= source.length, (0...source.length).contains(offset),
              source.substring(with: range) == markup else { return false }
        if (range.location...NSMaxRange(range)).contains(offset) { return true }
        let before = offset < range.location
        let untouched = before ? NSRange(location: offset, length: range.location - offset) :
            NSRange(location: NSMaxRange(range), length: offset - NSMaxRange(range))
        let adjacent = source.substring(with: untouched)
        let destination = before ? offset : offset - range.length
        return apply(MarkdownEdit(range: NSUnionRange(range, untouched),
                                  replacement: before ? markup + adjacent : adjacent + markup,
                                  selection: NSRange(location: destination, length: range.length)))
    }

    private func performImageDrop(_ sender: any NSDraggingInfo, operation: NSDragOperation) -> Bool {
        guard !operation.isEmpty, let offset = imageDropOffset(sender) else { return false }
        let applied: Bool
        if operation == .move, let imageDrag {
            applied = moveImage(range: imageDrag.range, markup: imageDrag.transfer.markup, to: offset)
        } else if let transfer = MarkdownImageTransfer.read(from: sender.draggingPasteboard) {
            let markup = transfer.markup(in: documentURL)
            applied = apply(MarkdownEdit(range: NSRange(location: offset, length: 0), replacement: markup,
                                        selection: NSRange(location: offset, length: markup.utf16.count)))
        } else {
            return false
        }
        if applied {
            window?.makeFirstResponder(self)
            scrollRangeToVisible(selectedRange())
        }
        return applied
    }

    private func acceptsFileDrop(from sender: any NSDraggingInfo) -> Bool {
        let files = OpenLocations.draggedFileURLs(from: sender.draggingPasteboard)
        return (isEditable && !hasMarkedText() && !files.isEmpty) ||
            !OpenLocations.openableFileURLs(files).isEmpty
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let operation = imageDropOperation(sender) { return !operation.isEmpty }
        return acceptsFileDrop(from: sender) || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let operation = imageDropOperation(sender) { return performImageDrop(sender, operation: operation) }
        let files = OpenLocations.draggedFileURLs(from: sender.draggingPasteboard)
        let images = files.filter(Self.isImageFile)
        var insertedImages = false
        if !images.isEmpty, canInsertImage {
            let previous = selectedRange()
            let point = convert(sender.draggingLocation, from: nil)
            let index = characterIndexForInsertion(at: point)
            if index != NSNotFound {
                let offset = liveMarkdown.editingOffset(index, forward: true, insertion: true)
                setSelectedRange(NSRange(location: offset, length: 0))
            }
            do {
                insertedImages = try insertSelectedImages(at: images)
            } catch {
                setSelectedRange(previous)
                window?.presentError(error)
                return false
            }
            if insertedImages {
                window?.makeFirstResponder(self)
                scrollRangeToVisible(selectedRange())
            } else {
                setSelectedRange(previous)
            }
        }
        let urls = OpenLocations.openableFileURLs(files)
        if !urls.isEmpty, let openDroppedURLs {
            openDroppedURLs(urls, window)
            return true
        }
        let openableSet = Set(urls.map { $0.standardizedFileURL })
        let otherFiles = files.filter { !Self.isImageFile($0) && !openableSet.contains($0.standardizedFileURL) }
        if !otherFiles.isEmpty, isEditable, !hasMarkedText() {
            let links = otherFiles.map(Self.fileMarkdownLink(for:)).joined(separator: "\n")
            let point = convert(sender.draggingLocation, from: nil)
            let index = characterIndexForInsertion(at: point)
            let offset: Int
            if index != NSNotFound {
                offset = liveMarkdown.editingOffset(index, forward: true, insertion: true)
            } else {
                offset = selectedRange().location
            }
            let applied = apply(MarkdownEdit(range: NSRange(location: offset, length: 0), replacement: links,
                                             selection: NSRange(location: offset, length: links.utf16.count)))
            if applied {
                window?.makeFirstResponder(self)
                scrollRangeToVisible(selectedRange())
            }
            return applied
        }
        if !images.isEmpty { return insertedImages }
        return super.performDragOperation(sender)
    }

    private static func fileMarkdownLink(for url: URL) -> String {
        let name = url.lastPathComponent
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        let display = name.isEmpty ? url.path : name
        let target = url.standardizedFileURL.absoluteString
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
        return "[\(display)](\(target))"
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
        let plainClick = !hasMarkedText() && modifiers.isEmpty
        if plainClick, event.clickCount == 1, let image = liveMarkdown.renderedImage(at: point) {
            window?.makeFirstResponder(self)
            setSelectedRange(image.range)
            if isEditable, let transfer = liveMarkdown.imageTransfer(for: image.range),
               let drag = NSApplication.shared.nextEvent(matching: [.leftMouseUp, .leftMouseDragged],
                   until: .distantFuture, inMode: .eventTracking, dequeue: true), drag.type == .leftMouseDragged {
                let item = NSDraggingItem(pasteboardWriter: transfer.pasteboardItem())
                item.setDraggingFrame(image.frame, contents: image.image)
                imageDrag = (image.range, transfer)
                beginDraggingSession(with: [item], event: drag, source: self)
            }
            return
        }
        if event.clickCount == 1, plainClick || modifiers == .command,
           let target = liveMarkdown.mathReference(at: point),
           let next = NSApplication.shared.nextEvent(matching: [.leftMouseUp, .leftMouseDragged],
               until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            if next.type == .leftMouseUp, liveMarkdown.mathReference(at: convert(next.locationInWindow, from: nil)) == target {
                window?.makeFirstResponder(self)
                let position = NSRange(location: target, length: 0)
                setSelectedRange(position)
                scrollRangeToVisible(position)
                return
            }
            NSApplication.shared.postEvent(next, atStart: true)
        }
        if event.clickCount == 1, plainClick || modifiers == .command,
           let link = liveMarkdown.link(at: point),
           let next = NSApplication.shared.nextEvent(matching: [.leftMouseUp, .leftMouseDragged],
               until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            if next.type == .leftMouseUp, liveMarkdown.link(at: convert(next.locationInWindow, from: nil)) == link {
                followMarkdownLink(link)
                return
            }
            NSApplication.shared.postEvent(next, atStart: true)
        }
        if plainClick, event.clickCount == 2, let target = liveMarkdown.mathTarget(at: point),
           enterMathEditing(target) { return }
        if plainClick, event.clickCount == 2, let hit = liveMarkdown.mermaidDiagram(at: point),
           let code = mermaidCode(at: hit.offset) {
            showMermaid(code)
            return
        }
        let allowTablePlacement = plainClick || modifiers == .option
        guard allowTablePlacement, let cell = liveMarkdown.tableCell(at: point, locatingInsertion: event.clickCount == 1),
              let range = cell.range else {
            super.mouseDown(with: event)
            return
        }
        if cell.isWrapped, event.clickCount == 1 {
            window?.makeFirstResponder(self)
            guard let hit = cell.insertion else { return }
            let anchor = hit.offset
            setSelectedRange(NSRange(location: anchor, length: 0), affinity: hit.affinity, stillSelecting: false)
            guard let window else { return }
            var currentAffinity = hit.affinity
            window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .greatestFiniteMagnitude, mode: .eventTracking) { [weak self] event, stop in
                guard let self, let event else {
                    stop.pointee = true
                    return
                }
                if event.type == .leftMouseUp {
                    let finalRange = self.selectedRange()
                    self.setSelectedRange(finalRange, affinity: currentAffinity, stillSelecting: false)
                    self.needsDisplay = true
                    stop.pointee = true
                    return
                }
                let dragPoint = self.convert(event.locationInWindow, from: nil)
                guard let dragCell = self.liveMarkdown.tableCell(at: dragPoint, locatingInsertion: true),
                      dragCell.isWrapped,
                      let dragHit = dragCell.insertion else { return }
                let low = min(anchor, dragHit.offset)
                let high = max(anchor, dragHit.offset)
                currentAffinity = dragHit.affinity
                self.setSelectedRange(NSRange(location: low, length: high - low), affinity: currentAffinity, stillSelecting: true)
                self.needsDisplay = true
            }
            return
        }
        let nativeHit = cell.isWrapped ? NSNotFound : characterIndexForInsertion(at: point)
        if !cell.isWrapped, range.length > 0, range.location...NSMaxRange(range) ~= nativeHit {
            super.mouseDown(with: event)
            return
        }
        window?.makeFirstResponder(self)
        let offset = nativeHit == NSNotFound || cell.isWrapped ? range.location :
            min(max(nativeHit, range.location), NSMaxRange(range))
        setSelectedRange(event.clickCount > 1 ? range : NSRange(location: offset, length: 0))
        if event.clickCount > 1 && cell.isWrapped { editWrappedTableCell(range) }
    }

    private func enterMathEditing(_ target: MarkdownLiveEditor.MathTarget) -> Bool {
        guard let insertion = liveMarkdown.beginMathEditing(target) else { return false }
        window?.makeFirstResponder(self)
        let position = NSRange(location: insertion, length: 0)
        setSelectedRange(position)
        scrollRangeToVisible(position)
        return true
    }

    @objc private func editMathFromMenu(_ sender: NSMenuItem) {
        if let target = sender.representedObject as? MarkdownLiveEditor.MathTarget {
            _ = enterMathEditing(target)
        }
    }

    @objc private func editWrappedTableCellFromMenu(_ sender: NSMenuItem) {
        guard let range = sender.representedObject as? NSRange else { return }
        editWrappedTableCell(range)
    }

    private func editWrappedTableCell(_ range: NSRange) {
        let source = string as NSString
        guard isEditable, let window, NSMaxRange(range) <= source.length else { return }
        let original = source.substring(with: range)
        let editable = original
            .replacingOccurrences(of: #"(?i)<br[ \t]*/?>"#, with: "\n", options: .regularExpression)

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 110))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let input = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 110))
        input.isRichText = false
        input.font = .systemFont(ofSize: NSFont.systemFontSize)
        input.textContainerInset = NSSize(width: 6, height: 6)
        input.autoresizingMask = [.width]
        input.string = editable
        input.setAccessibilityLabel(L10n.text("Table Cell"))
        scroll.documentView = input

        let alert = NSAlert()
        alert.messageText = L10n.text("Edit Table Cell")
        alert.accessoryView = scroll
        alert.addButton(withTitle: L10n.text("Apply"))
        alert.addButton(withTitle: L10n.text("Cancel"))
        alert.window.initialFirstResponder = input
        alert.beginSheetModal(for: window) { [weak self] reply in
            guard reply == .alertFirstButtonReturn, let self else { return }
            let current = self.string as NSString
            guard current.isEqual(to: source as String) else { return }
            let normalized = input.string
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            var replacement = ""
            var escaped = false
            for character in normalized {
                if character == "|" && !escaped { replacement.append("\\") }
                if character == "\n" {
                    replacement.append("<br>")
                } else {
                    replacement.append(character)
                }
                escaped = character == "\\" && !escaped
            }
            guard replacement != original else { return }
            self.apply(MarkdownEdit(range: range, replacement: replacement,
                                    selection: NSRange(location: range.location, length: 0)))
        }
    }

    func updateMarkdownHoverTracking() {
        hideMermaidActions()
        hideTableEdgeButton()
        if !liveMarkdown.hasClickableLinks { invalidateMarkdownLinkCursor() }
        let needsTracking = liveMarkdown.hasDiagrams || liveMarkdown.hasTables || liveMarkdown.hasClickableLinks
        if needsTracking, markdownHoverTracking == nil {
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            markdownHoverTracking = area
        } else if !needsTracking, let markdownHoverTracking {
            removeTrackingArea(markdownHoverTracking)
            self.markdownHoverTracking = nil
        }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard !isActivelyScrolling, markdownHoverTracking != nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        updateMarkdownHoverActions(at: point)
        updateMarkdownLinkCursor(at: point)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard !isActivelyScrolling else { return }
        if let markdownHoverTracking, event.trackingArea === markdownHoverTracking {
            let point = convert(event.locationInWindow, from: nil)
            updateMarkdownHoverActions(at: point)
            updateMarkdownLinkCursor(at: point)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        if isActivelyScrolling || !updateMarkdownLinkCursor(at: convert(event.locationInWindow, from: nil)) {
            super.cursorUpdate(with: event)
        }
    }

    @discardableResult
    private func updateMarkdownLinkCursor(at point: NSPoint) -> Bool {
        guard liveMarkdown.hasClickableLinks || showsMarkdownLinkCursor else { return false }
        guard let superview, visibleRect.contains(point), hitTest(convert(point, to: superview)) === self else {
            showsMarkdownLinkCursor = false
            return false
        }
        if window?.attachedSheet == nil, liveMarkdown.link(at: point) != nil {
            showsMarkdownLinkCursor = true
            NSCursor.pointingHand.set()
            return true
        }
        if showsMarkdownLinkCursor {
            showsMarkdownLinkCursor = false
            NSCursor.iBeam.set()
            return true
        }
        return false
    }

    private func invalidateMarkdownLinkCursor() {
        guard showsMarkdownLinkCursor else { return }
        showsMarkdownLinkCursor = false
        window?.invalidateCursorRects(for: self)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if let markdownHoverTracking, event.trackingArea === markdownHoverTracking {
            showsMarkdownLinkCursor = false
            hideMermaidActions()
            hideTableEdgeButton()
        }
    }

    private func updateMarkdownHoverActions(at point: NSPoint) {
        if liveMarkdown.hasDiagrams { updateMermaidActions(at: point) }
        guard liveMarkdown.hasTables, isEditable, !hasMarkedText(), window?.attachedSheet == nil,
              visibleRect.contains(point) else {
            hideTableEdgeButton()
            return
        }
        if let button = tableEdgeButton, !button.isHidden, button.frame.contains(point) { return }
        guard let control = liveMarkdown.tableEdgeControl(at: point) else { hideTableEdgeButton(); return }
        let button: NSButton
        if let tableEdgeButton {
            button = tableEdgeButton
        } else {
            button = IconButton(title: "+", target: self, action: #selector(applyHoveredTableEdit(_:)))
            button.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
            button.imagePosition = button.image == nil ? .noImage : .imageOnly
            button.bezelStyle = .rounded
            button.controlSize = .small
            addSubview(button)
            tableEdgeButton = button
        }
        let label = L10n.text(control.edge == .bottom ? "Append Table Row" : "Append Table Column")
        button.toolTip = label
        button.setAccessibilityLabel(label)
        let scale = enclosingScrollView?.magnification ?? 1
        let width = 24 / scale
        let gap = 3 / scale
        let visible = visibleRect
        let x = control.edge == .right ? control.frame.maxX + gap : point.x - width / 2
        let y = control.edge == .bottom ? control.frame.maxY + gap : point.y - width / 2
        button.frame = NSRect(x: max(visible.minX, min(x, visible.maxX - width)),
                              y: max(visible.minY, min(y, visible.maxY - width)), width: width, height: width)
        button.bounds = NSRect(x: 0, y: 0, width: 24, height: 24)
        hoveredTableEdge = control
        button.isHidden = false
    }

    private func hideTableEdgeButton() {
        tableEdgeButton?.isHidden = true
        hoveredTableEdge = nil
    }

    @objc private func applyHoveredTableEdit(_ sender: NSButton) {
        guard let control = hoveredTableEdge, let edit = liveMarkdown.tableEdgeEdit(control) else { return }
        window?.makeFirstResponder(self)
        applyTableStructureEdit(edit)
    }

    private func updateMermaidActions(at point: NSPoint) {
        guard window?.attachedSheet == nil, !hasMarkedText(), visibleRect.contains(point) else {
            hideMermaidActions()
            return
        }
        if let mermaidActions, !mermaidActions.isHidden, mermaidActions.frame.contains(point) { return }
        guard let diagram = liveMarkdown.mermaidDiagram(at: point) ?? activeMermaidDiagramInViewport() else {
            hideMermaidActions()
            return
        }
        showMermaidActions(for: diagram)
    }

    private func activeMermaidDiagramInViewport() -> (offset: Int, frame: NSRect)? {
        guard let opening = liveMarkdown.editingMermaidOpening, let window,
              window.attachedSheet == nil, !hasMarkedText(), opening < string.utf16.count else { return nil }
        let screen = firstRect(forCharacterRange: NSRange(location: opening, length: 1), actualRange: nil)
        let rect = convert(window.convertFromScreen(screen), from: nil)
        let visible = rect.intersection(visibleRect)
        guard !visible.isEmpty else { return nil }
        return liveMarkdown.mermaidDiagram(at: NSPoint(x: visible.midX, y: visible.midY))
    }

    private func showMermaidActions(for diagram: (offset: Int, frame: NSRect)) {
        let toolbar: NSStackView
        if let mermaidActions {
            toolbar = mermaidActions
        } else {
            let view = mermaidButton(title: "View Diagram", symbol: "arrow.up.left.and.arrow.down.right",
                                     action: #selector(viewHoveredMermaid(_:)))
            let visual = mermaidButton(title: "Visual Edit", symbol: "flowchart",
                                       action: #selector(visualEditHoveredMermaid(_:)))
            let edit = mermaidButton(title: "Edit Source", symbol: "pencil", action: #selector(editHoveredMermaid(_:)))
            toolbar = NSStackView(views: [view, visual, edit])
            toolbar.spacing = 4
            addSubview(toolbar)
            mermaidActions = toolbar
        }
        if toolbar.arrangedSubviews.count >= 2, let visual = toolbar.arrangedSubviews[1] as? NSButton {
            let canVisual = isEditable && mermaidCode(at: diagram.offset).map { code in
                let source = string as NSString
                guard NSMaxRange(code.body) <= source.length else { return false }
                return canVisuallyEditMermaid(source.substring(with: code.body))
            } ?? false
            visual.isHidden = !canVisual
        }
        if let edit = toolbar.arrangedSubviews.last as? NSButton {
            let editing = liveMarkdown.editingMermaidOpening == diagram.offset
            edit.title = L10n.text(editing ? "Done" : "Edit Source")
            edit.image = NSImage(systemSymbolName: editing ? "checkmark" : "pencil", accessibilityDescription: nil)
            edit.isEnabled = isEditable
        }
        let controlSize = toolbar.fittingSize
        let scale = enclosingScrollView?.magnification ?? 1
        let size = NSSize(width: controlSize.width / scale, height: controlSize.height / scale)
        let visible = visibleRect.insetBy(dx: 4, dy: 4)
        let x = max(visible.minX, min(visible.maxX, diagram.frame.maxX) - size.width - 4)
        let y = max(visible.minY, min(visible.maxY - size.height, diagram.frame.minY + 4))
        toolbar.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        toolbar.bounds = NSRect(origin: .zero, size: controlSize)
        toolbar.isHidden = false
        hoveredMermaidOffset = diagram.offset
    }

    private func mermaidButton(title: String, symbol: String, action: Selector) -> NSButton {
        let label = L10n.text(title)
        let button = IconButton(title: label, target: self, action: action)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.bezelStyle = .rounded
        button.controlSize = .small
        return button
    }

    private func hideMermaidActions() {
        mermaidActions?.isHidden = true
        hoveredMermaidOffset = nil
    }

    @objc private func viewHoveredMermaid(_ sender: NSButton) {
        guard let code = hoveredMermaidOffset.flatMap(mermaidCode(at:)) else { return }
        showMermaid(code)
    }

    @objc private func visualEditHoveredMermaid(_ sender: NSButton) {
        guard let code = hoveredMermaidOffset.flatMap(mermaidCode(at:)) else { return }
        showMermaidVisualEditor(code)
    }

    @objc private func editHoveredMermaid(_ sender: NSButton) {
        guard let code = hoveredMermaidOffset.flatMap(mermaidCode(at:)) else { return }
        if liveMarkdown.editingMermaidOpening == code.range.location {
            cancelOperation(sender)
        } else {
            showMermaidSource(code)
        }
    }

    private func mermaidCode(at offset: Int) -> MarkdownBlocks.Code? {
        let code = MarkdownBlocks(text: string as NSString, selection: NSRange(location: offset, length: 0), hit: offset).code
        return code?.language == "mermaid" ? code : nil
    }

    private func mermaidImage(for code: MarkdownBlocks.Code) -> NSImage? {
        let source = string as NSString
        guard AppPreferences.rendersMermaid, NSMaxRange(code.body) <= source.length else { return nil }
        return liveMarkdown.mermaidPreview(at: code.range.location) ??
            MermaidPreview.shared.cachedImage(for: source.substring(with: code.body))
    }

    private func showMermaid(_ code: MarkdownBlocks.Code) {
        guard let window, window.attachedSheet == nil, let image = mermaidImage(for: code) else { return }
        hideMermaidActions()
        mermaidViewer?.dismiss()
        let viewer = MermaidPanel(image: image)
        viewer.onClose = { [weak self, weak viewer] in
            if self?.mermaidViewer === viewer { self?.mermaidViewer = nil }
        }
        mermaidViewer = viewer
        viewer.show(in: window)
    }

    @objc func viewMermaidDiagram(_ sender: NSMenuItem) {
        let code = (sender.representedObject as? MarkdownBlocks.Code) ?? mermaidCode(at: selectedRange().location)
        if let code { showMermaid(code) }
    }

    @objc func editMermaidSource(_ sender: NSMenuItem) {
        let code = (sender.representedObject as? MarkdownBlocks.Code) ?? mermaidCode(at: selectedRange().location)
        if let code { showMermaidSource(code) }
    }

    @objc func editMermaidVisually(_ sender: NSMenuItem) {
        let code = (sender.representedObject as? MarkdownBlocks.Code) ?? mermaidCode(at: selectedRange().location)
        if let code { showMermaidVisualEditor(code) }
    }

    private func canVisuallyEditMermaid(_ source: String) -> Bool {
        MermaidFlowchart.canVisuallyEdit(source) || MermaidDiagramDocument.canVisuallyEdit(source)
    }

    private func showMermaidVisualEditor(_ code: MarkdownBlocks.Code) {
        guard let window, window.attachedSheet == nil, isEditable, !hasMarkedText() else { return }
        let source = string as NSString
        guard NSMaxRange(code.body) <= source.length else { return }
        let originalBody = source.substring(with: code.body)
        let bodyRange = code.body

        let applyUpdated: (String) -> Void = { [weak self] updated in
            guard let self, self.isEditable, !self.hasMarkedText() else { return }
            let current = self.string as NSString
            guard NSMaxRange(bodyRange) <= current.length,
                  current.substring(with: bodyRange) == originalBody else {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L10n.text("Could not apply Mermaid changes")
                alert.informativeText = L10n.text("The diagram source changed while the visual editor was open. Copy the updated Mermaid code to avoid losing your edits.")
                alert.addButton(withTitle: L10n.text("Copy Updated Source"))
                alert.addButton(withTitle: L10n.text("Cancel"))
                let runAlert: (NSApplication.ModalResponse) -> Void = { response in
                    if response == .alertFirstButtonReturn {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(updated, forType: .string)
                    }
                }
                if let hostWindow = self.window {
                    alert.beginSheetModal(for: hostWindow, completionHandler: runAlert)
                } else {
                    runAlert(alert.runModal())
                }
                return
            }
            if self.shouldChangeText(in: bodyRange, replacementString: updated) {
                self.textStorage?.replaceCharacters(in: bodyRange, with: updated)
                self.didChangeText()
            }
        }

        if let flowchart = MermaidFlowchart.parse(originalBody) {
            hideMermaidActions()
            mermaidEditor?.dismiss()
            mermaidUniversalEditor?.dismiss()
            let editorPanel = MermaidEditorPanel(flowchart: flowchart)
            editorPanel.onApply = applyUpdated
            editorPanel.onClose = { [weak self, weak editorPanel] in
                if self?.mermaidEditor === editorPanel { self?.mermaidEditor = nil }
            }
            mermaidEditor = editorPanel
            editorPanel.show(in: window)
        } else if let doc = MermaidDiagramDocument.parse(originalBody) {
            hideMermaidActions()
            mermaidEditor?.dismiss()
            mermaidUniversalEditor?.dismiss()
            let editorPanel = MermaidUniversalEditorPanel(document: doc)
            editorPanel.onApply = applyUpdated
            editorPanel.onClose = { [weak self, weak editorPanel] in
                if self?.mermaidUniversalEditor === editorPanel { self?.mermaidUniversalEditor = nil }
            }
            mermaidUniversalEditor = editorPanel
            editorPanel.show(in: window)
        }
    }

    private func showMermaidSource(_ code: MarkdownBlocks.Code) {
        guard let window, window.attachedSheet == nil, isEditable, !hasMarkedText() else { return }
        hideMermaidActions()
        liveMarkdown.beginMermaidEditing(at: code.range.location)
        window.makeFirstResponder(self)
        let insertion = NSRange(location: code.body.location, length: 0)
        setSelectedRange(insertion)
        scrollRangeToVisible(insertion)
        scheduleMermaidSelectionUpdate()
    }

    func scheduleMermaidSelectionUpdate() {
        guard liveMarkdown.editingMermaidOpening != nil || liveMarkdown.editingMath != nil,
              !mermaidSelectionUpdateScheduled else { return }
        mermaidSelectionUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.mermaidSelectionUpdateScheduled = false
            let wasEditingMermaid = self.liveMarkdown.editingMermaidOpening != nil
            self.liveMarkdown.updateMermaidEditing(for: self.selectedRange())
            self.liveMarkdown.updateMathEditing(for: self.selectedRange())
            if wasEditingMermaid {
                if let diagram = self.activeMermaidDiagramInViewport() { self.showMermaidActions(for: diagram) }
                else { self.hideMermaidActions() }
            }
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if cancelMarkedText() { return }
        if !hasMarkedText(), let range = liveMarkdown.editingMath {
            liveMarkdown.finishMathEditing()
            setSelectedRange(NSRange(location: min(range.location, string.utf16.count), length: 0))
            return
        }
        guard !hasMarkedText(), let opening = liveMarkdown.editingMermaidOpening else {
            super.cancelOperation(sender)
            return
        }
        liveMarkdown.finishMermaidEditing()
        hideMermaidActions()
        let position = NSRange(location: min(opening, string.utf16.count), length: 0)
        setSelectedRange(position)
        scrollRangeToVisible(position)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        // AppKit's insertion location preserves the selection when the pointer is inside it.
        let point = convert(event.locationInWindow, from: nil)
        let cell = liveMarkdown.tableCell(at: point, locatingInsertion: true)
        let wrappedCell = cell?.isWrapped == true ? cell?.range : nil
        let nativeHit = cell?.isWrapped == true ? NSNotFound : characterIndexForInsertion(at: point)
        let tableHit = cell.map { cell in
            guard let range = cell.range else { return cell.rowStart }
            if cell.isWrapped {
                return cell.insertion?.offset ?? range.location
            }
            return nativeHit == NSNotFound ? range.location :
                min(max(nativeHit, range.location), NSMaxRange(range))
        }
        let hit = liveMarkdown.mermaidDiagram(at: point)?.offset ?? tableHit ?? nativeHit
        let currentSelection = selectedRange()
        let preservesWrappedSelection = wrappedCell.map { range in
            currentSelection.length > 0 &&
                currentSelection.location >= range.location &&
                NSMaxRange(currentSelection) <= NSMaxRange(range)
        } ?? false
        if let image = liveMarkdown.renderedImage(at: point) {
            setSelectedRange(image.range)
        } else if !hasMarkedText(), !preservesWrappedSelection, hit != NSNotFound, hit <= (string as NSString).length,
           !(currentSelection.location...NSMaxRange(currentSelection)).contains(hit) {
            setSelectedRange(NSRange(location: hit, length: 0))
        }
        window?.makeFirstResponder(self)
        contextHit = hit == NSNotFound ? selectedRange().location : hit
        contextPoint = point
        contextTableCell = cell

        let menu = NSMenu()
        menu.autoenablesItems = false
        let canCopy = selectedRanges.contains { $0.rangeValue.length > 0 } && !hasMarkedText()
        let blocks = contextBlocks
        let link: URL?
        if cell?.isWrapped == true {
            link = liveMarkdown.link(at: point)
        } else if cell == nil || cell?.range != nil {
            link = liveMarkdown.link(at: contextHit, selection: selectedRange())
        } else {
            link = nil
        }
        if canCopy {
            addContextItem(to: menu, title: L10n.text("Look Up"), action: #selector(lookUpSelection(_:)), enabled: true)
            if #available(macOS 15.0, *) {
                addContextItem(to: menu, title: L10n.text("Translate"), action: #selector(translateSelection(_:)), enabled: true)
            }
            addContextItem(to: menu, title: L10n.text("Search with Baidu"), action: #selector(searchSelection(_:)), enabled: true)
        }
        if let link {
            addContextItem(to: menu, title: L10n.text("Open Link"), action: #selector(openLink(_:)), enabled: true, value: link)
        }
        let editableLink = liveMarkdown.editableLink(at: contextHit, within: wrappedCell, matching: link)
        if let editableLink {
            addContextItem(to: menu, title: L10n.text("Edit Link…"), action: #selector(editLink(_:)),
                           enabled: isEditable, value: editableLink)
        }
        if canCopy || link != nil || editableLink != nil { menu.addItem(.separator()) }
        addClipboardItem(to: menu, title: L10n.text("Cut"), action: #selector(cut(_:)), enabled: isEditable && (canCopy || unselectedClipboardLine != nil))
        addClipboardItem(to: menu, title: L10n.text("Copy"), action: #selector(copy(_:)), enabled: canCopy || unselectedClipboardLine != nil)
        if let link {
            addContextItem(to: menu, title: L10n.text("Copy Link Address"), action: #selector(copyLink(_:)), enabled: true, value: link)
        }
        addClipboardItem(to: menu, title: L10n.text("Paste"), action: #selector(paste(_:)), enabled: isEditable && canPaste)
        menu.addItem(withSubmenu: Self.clipboardMenu(target: self))

        let context = editingContext
        menu.addItem(.separator())
        for group in CommandGroup.allCases {
            let submenu = Self.commandMenu(group, target: self, context: context)
            menu.addItem(withSubmenu: submenu)
        }
        if let blocks, let table = contextTable(for: blocks) {
            if let wrappedCell {
                addContextItem(to: menu, title: L10n.text("Edit Table Cell…"), action: #selector(editWrappedTableCellFromMenu(_:)),
                               enabled: isEditable, value: wrappedCell)
            }
            menu.addItem(withSubmenu: makeTableMenu(blocks: blocks, table: table))
        }
        if let formula = liveMarkdown.mathTarget(at: point) {
            addContextItem(to: menu, title: L10n.text("Edit Formula"), action: #selector(editMathFromMenu(_:)),
                           enabled: isEditable, value: formula)
        }
        if let mermaid = mermaidCode(at: contextHit) {
            let source = string as NSString
            let canVisualEdit = isEditable && !hasMarkedText() &&
                NSMaxRange(mermaid.body) <= source.length &&
                canVisuallyEditMermaid(source.substring(with: mermaid.body))
            addContextItem(to: menu, title: L10n.text("View Mermaid Diagram…"), action: #selector(viewMermaidDiagram(_:)),
                           enabled: mermaidImage(for: mermaid) != nil, value: mermaid)
            addContextItem(to: menu, title: L10n.text("Edit Mermaid Visually…"), action: #selector(editMermaidVisually(_:)),
                           enabled: canVisualEdit, value: mermaid)
            addContextItem(to: menu, title: L10n.text("Edit Mermaid Source"), action: #selector(editMermaidSource(_:)),
                           enabled: isEditable && !hasMarkedText(), value: mermaid)
        }
        if let blocks, let code = blocks.code {
            menu.addItem(withSubmenu: makeCodeMenu(blocks: blocks, code: code))
            addContextItem(to: menu, title: L10n.text(MarkdownBlocks.CodeAction.delete.rawValue),
                action: #selector(performCodeAction(_:)), enabled: isEditable, value: MarkdownBlocks.CodeAction.delete)
        }
        menu.addItem(.separator())
        let canReveal = window?.representedURL != nil && revealDocument != nil
        addContextItem(to: menu, title: L10n.text("Reveal in Sidebar"), action: #selector(revealCurrentDocument(_:)), enabled: canReveal)
        if canCopy {
            addContextItem(to: menu, title: L10n.text("Share…"), action: #selector(shareSelection(_:)), enabled: true)
        }
        return menu
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(viewMermaidDiagram(_:)) {
            return mermaidCode(at: selectedRange().location).flatMap(mermaidImage(for:)) != nil
        }
        if item.action == #selector(editMermaidSource(_:)) {
            return isEditable && !hasMarkedText() && mermaidCode(at: selectedRange().location) != nil
        }
        if item.action == #selector(editMermaidVisually(_:)) {
            guard isEditable, !hasMarkedText(), let code = mermaidCode(at: selectedRange().location) else { return false }
            let source = string as NSString
            guard NSMaxRange(code.body) <= source.length else { return false }
            return canVisuallyEditMermaid(source.substring(with: code.body))
        }
        if item.action == #selector(zoomEditor(_:)), let item = item as? NSMenuItem,
           let zoom = Zoom(rawValue: item.tag), let scroll = enclosingScrollView {
            return zoom.scale(in: scroll) != scroll.magnification
        }
        if item.action == #selector(toggleSourceMode(_:)) {
            (item as? NSMenuItem)?.state = liveMarkdown.isSourceMode ? .on : .off
            return true
        }
        if item.action == #selector(applyMarkdownCommand(_:)), let item = item as? NSMenuItem,
           let command = item.representedObject as? MarkdownCommand {
            return editingContext?.edit(for: command) != nil
        }
        if unselectedClipboardLine != nil {
            if item.action == #selector(copy(_:)) { return true }
            if item.action == #selector(cut(_:)) { return isEditable }
        }
        if item.action == #selector(paste(_:)) {
            return isEditable && canPaste
        }
        if item.action == #selector(clipboardAction(_:)), let item = item as? NSMenuItem,
           let command = item.representedObject as? MarkdownClipboard {
            return canUseClipboard(command)
        }
        if item.action == #selector(insertImage(_:)) {
            return canInsertImage
        }
        return super.validateUserInterfaceItem(item)
    }

    static func commandMenu(_ group: CommandGroup, target: MarkdownTextView? = nil, context: MarkdownEditingContext? = nil) -> NSMenu {
        let menu = NSMenu(title: group.title)
        menu.autoenablesItems = target == nil
        if group == .insert {
            let item = menu.addItem(withTitle: L10n.text("Image…"), action: #selector(insertImage(_:)), keyEquivalent: "")
            item.target = target
            if let target { item.isEnabled = target.canInsertImage }
            if target == nil {
                let continuity = NSMenuItem(title: L10n.text("Import from Device"), action: nil, keyEquivalent: "")
                continuity.identifier = NSMenuItem.importFromDeviceIdentifier
                menu.addItem(continuity)
            }
        }
        for command in group.commands {
            let item = menu.addItem(withTitle: command.title, action: #selector(applyMarkdownCommand(_:)), keyEquivalent: target == nil ? command.shortcut : "")
            item.representedObject = command
            item.target = target
            if target != nil { item.isEnabled = context?.edit(for: command) != nil }
        }
        return menu
    }

    @objc private func applyMarkdownCommand(_ item: NSMenuItem) {
        guard let command = item.representedObject as? MarkdownCommand,
              let edit = editingContext?.edit(for: command) else { return }

        if case .link = command {
            if let target = liveMarkdown.editableLink(at: selectedRange().location) {
                presentLinkEditor(target, replacing: target.range)
            } else if let line = MarkdownLiveLayout(edit.replacement).lines[0],
                      let target = MarkdownInlineSyntax.editableLinks(in: line).first {
                presentLinkEditor(target, replacing: edit.range)
            }
            return
        }
        if apply(edit), case .mathBlock = command, markdownExtensions.blockMath {
            liveMarkdown.beginInsertedMathEditing(at: edit.selection.location)
        }
    }

    @discardableResult
    func apply(_ edit: MarkdownEdit, refreshLayoutImmediately: Bool = false) -> Bool {
        breakUndoCoalescing()
        guard shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return false }
        replaceCharacters(in: edit.range, with: edit.replacement)
        setSelectedRange(edit.selection)
        let changed = refreshLayoutImmediately ?
            NSRange(location: edit.range.location, length: edit.replacement.utf16.count) : nil
        notifyTextChange(immediateEditRange: changed)
        breakUndoCoalescing()
        return true
    }

    func applyTableStructureEdit(_ edit: MarkdownEdit) {
        var adjusted = edit
        let current = string as NSString
        let isEOF = NSMaxRange(edit.range) == current.length
        if isEOF && !edit.replacement.isEmpty && !edit.replacement.hasSuffix("\n") &&
            (edit.replacement.hasSuffix("|") || edit.replacement.hasSuffix(" |")) {
            adjusted = MarkdownEdit(range: edit.range, replacement: edit.replacement + "\n\n", selection: edit.selection)
        }
        if apply(adjusted, refreshLayoutImmediately: true) { scrollRangeToVisible(selectedRange()) }
    }

    var editingContext: MarkdownEditingContext? {
        guard isEditable, !hasMarkedText(), selectedRanges.count == 1 else { return nil }
        let selection = selectedRange()
        return MarkdownEditingContext(
            source: string, selection: selection,
            codeBlockLanguage: AppPreferences.codeBlockLanguage,
            tableColumnCount: AppPreferences.tableColumnCount,
            allowsBlockInsertion: { [weak self] in
                self?.liveMarkdown.allowsBlockInsertion(at: selection.location) == true
            }
        )
    }

    var canPasteText: Bool {
        NSPasteboard.general.canReadObject(forClasses: [NSString.self], options: nil)
    }

    private func canPasteImage(from board: NSPasteboard) -> Bool {
        documentURL != nil && (board.availableType(from: [.pdf]) != nil ||
            board.canReadItem(withDataConformingToTypes: NSImage.imageTypes))
    }

    private var canPaste: Bool {
        let board = NSPasteboard.general
        return canPasteText || board.availableType(from: [TyporaClipboard.type, MarkdownImageTransfer.type]) != nil ||
            canPasteImage(from: board)
    }

    private func addClipboardItem(to menu: NSMenu, title: String, action: Selector, enabled: Bool) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
    }
}
