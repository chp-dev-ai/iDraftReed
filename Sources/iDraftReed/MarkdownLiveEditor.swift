import AppKit

// NSTextView owns the layout manager and uses its default main-thread layout.
@MainActor
final class MarkdownLiveEditor: NSObject, @preconcurrency NSTextContentStorageDelegate, @preconcurrency NSTextLayoutManagerDelegate {
    private weak var editor: MarkdownTextView?
    private static let parser = DispatchQueue(label: "local.idraftreed.markdown-layout", qos: .userInitiated,
                                              autoreleaseFrequency: .workItem)
    private var active = true
    private var pending: BlockOperation?
    private var revision = 0
    private var appliedRevision = 0
    private var layout = MarkdownLiveLayout("")
    var documentLanguage: String?
    private var commandLayout: MarkdownLiveLayout?
    private struct TableProjectionEdit {
        let range: NSRange
        let changeInLength: Int
    }

    // Coordinates are relative to the text after each edit. The next completed parse replaces them.
    private var tableProjectionEdits: [TableProjectionEdit]? = []
    private struct ResourceUsage {
        let revision: Int
        var ranges: Set<NSRange>
    }

    private struct PendingFormula {
        let id: UUID
        let task: DispatchWorkItem
        var usage: ResourceUsage
    }

    private var resourceRefreshScheduled = false
    private var resourceRanges: [NSRange]? = []
    private var pendingImages: [URL: ResourceUsage] = [:]
    private var imageRetry: ResourceUsage?
    private var mathRetry: ResourceUsage?
    private var deferredResourceRefresh = false
    private var equationDocument: MarkdownMath.EquationDocument?
    private var equationResults: [Int: RenderedMath]?
    private var equationAnchors: [String: Int] = [:]
    private var equationRequest: DispatchWorkItem?
    private var equationRender: DispatchWorkItem?
    private var pendingMath: [MathFormula: PendingFormula] = [:]
    private(set) var editingMath: NSRange?
    private var mathEditingIsBlock = false
    private var projections: [Int: (projection: MarkdownLiveParagraph.Projection, use: Int)] = [:]
    private var projectionUse = 0
    private var tableLayouts: [[MarkdownLiveLayout.TableColumn]: MarkdownTableGeometry.RowLayout] = [:]
    private var tableLayoutSize: CGFloat = 0
    private var tableLayoutWidth: CGFloat?

    private var linkHitCandidates: (start: Int, revision: Int, automatic: Bool, links: [MarkdownInlineSyntax.Link])?
    private(set) var isSourceMode = false
    private(set) var editingMermaidOpening: Int?
    private var editingMermaidPreview: NSImage?
    private var pendingMermaidRender: DispatchWorkItem?
    private var requestedMermaidSource: String?

    init(editor: MarkdownTextView) {
        self.editor = editor
        super.init()
        editor.textLayoutManager?.delegate = self
        if let storage = editor.textLayoutManager?.textContentManager as? NSTextContentStorage {
            storage.delegate = self
            if let text = storage.textStorage {
                NotificationCenter.default.addObserver(self, selector: #selector(recordTableProjectionEdit(_:)),
                    name: NSTextStorage.willProcessEditingNotification, object: text)
            }
        }
    }

    @objc private func recordTableProjectionEdit(_ notification: Notification) {
        guard !isSourceMode, layout.hasTables, let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters), let editCount = tableProjectionEdits?.count else { return }
        let range = storage.editedRange
        let delta = storage.changeInLength
        guard range.location != NSNotFound, range.length >= delta else { return }
        if let editor { editor.setNeedsDisplay(editor.visibleRect) }
        let before = NSRange(location: range.location, length: range.length - delta)
        if let last = tableProjectionEdits?.last,
           before.location <= NSMaxRange(last.range), last.range.location <= NSMaxRange(before) {
            // Typing adjacent characters, replacing marked text and repeated backspacing extend one edit.
            let combined = NSUnionRange(last.range, before)
            tableProjectionEdits?[editCount - 1] = TableProjectionEdit(
                range: NSRange(location: combined.location, length: combined.length + delta),
                changeInLength: last.changeInLength + delta)
        } else if editCount < 64 {
            tableProjectionEdits?.append(TableProjectionEdit(range: range, changeInLength: delta))
        } else {
            tableProjectionEdits = nil
        }
    }

    private func previousTableLine(for range: NSRange) -> MarkdownLiveLayout.Line? {
        guard let edits = tableProjectionEdits, !edits.isEmpty else { return nil }
        func positionBeforeEdits(_ position: Int, downstream: Bool) -> Int? {
            var offset = position
            for edit in edits.reversed() {
                if offset < edit.range.location || (offset == edit.range.location && !downstream) { continue }
                guard offset >= NSMaxRange(edit.range) else { return nil }
                offset -= edit.changeInLength
            }
            return offset
        }
        guard let start = positionBeforeEdits(range.location, downstream: false),
              let end = positionBeforeEdits(NSMaxRange(range), downstream: true),
              let line = layout.lines[start], line.table != nil, NSMaxRange(line.range) == end else { return nil }
        return line
    }

    var currentHeadings: [DocumentHeadings.Heading]? {
        !isSourceMode && appliedRevision == revision ? layout.headings : nil
    }

    var reusableLayout: MarkdownLiveLayout? {
        !isSourceMode && appliedRevision == revision ? layout : nil
    }

    static func prepareInitialLayout(_ source: String, documentLanguage: String? = nil,
                                     completion: @escaping (MarkdownLiveLayout?) -> Void) -> BlockOperation {
        let cancellation = BlockOperation()
        parser.async {
            let layout = try? MarkdownLiveLayout(source, documentLanguage: documentLanguage,
                                                   cancelled: { cancellation.isCancelled })
            DispatchQueue.main.async { completion(cancellation.isCancelled ? nil : layout) }
        }
        return cancellation
    }

    func loadInitialSource(_ source: String, layout: MarkdownLiveLayout) {
        guard let editor else { return }
        self.layout = layout
        updateEquationDocument(source: source)
        _ = editor.updateLayoutWidth(refreshProjection: false)
        if !source.isEmpty {
            let undo = editor.undoManager
            undo?.disableUndoRegistration()
            tableProjectionEdits = nil
            editor.string = source
            tableProjectionEdits = []
            undo?.enableUndoRegistration()
        }
        // The first insertion already invalidates storage. Do not send another attributes edit.
        editor.onOutlineChanged?()
        editor.updateMarkdownHoverTracking()
        editor.scheduleMermaidSelectionUpdate()
        editor.updateTableCaretAppearance()
    }

    var usesSourceMode: Bool { isSourceMode }

    var hasDiagrams: Bool { !isSourceMode && layout.hasDiagrams && (editor?.rendersMermaid ?? AppPreferences.rendersMermaid) }
    var hasTables: Bool { !isSourceMode && layout.hasTables }
    var hasClickableLinks: Bool {
        !isSourceMode && (layout.hasLinkMarkup ||
            (layout.hasBareLinkCandidates && editor?.markdownExtensions.automaticLinks == true))
    }
    var hasNumberedMath: Bool { !isSourceMode && equationDocument != nil }

    var maximumTableWidth: CGFloat {
        guard !isSourceMode, layout.hasTables else { return 0 }
        let fontSize = editor?.editorFontSize ?? CGFloat(AppPreferences.editorFontSize)
        return CGFloat(layout.maximumTableUnits) * MarkdownTableGeometry.unitWidth(at: fontSize)
    }

    func toggleSourceMode() {
        isSourceMode.toggle()
        if isSourceMode {
            tableProjectionEdits = []
            finishMermaidEditing()
            editingMath = nil
            equationRequest?.cancel()
            pending?.cancel()
            revision += 1
            refreshProjectedParagraphs()
            editor?.updateMarkdownHoverTracking()
            editor?.updateLayoutWidth()
        } else {
            layout = MarkdownLiveLayout("")
            refresh()
        }
    }

    func beginMermaidEditing(at opening: Int) {
        guard !isSourceMode, editingMermaidOpening != opening else { return }
        pendingMermaidRender?.cancel()
        requestedMermaidSource = nil
        editingMermaidPreview = layout.lines[opening]?.diagram?.source.flatMap(MermaidPreview.shared.cachedImage(for:))
        editingMermaidOpening = opening
        refreshProjectedParagraphs(in: layout.lines[opening]?.diagram?.range)
    }

    func finishMermaidEditing() {
        guard let opening = editingMermaidOpening else { return }
        pendingMermaidRender?.cancel()
        pendingMermaidRender = nil
        requestedMermaidSource = nil
        editingMermaidOpening = nil
        editingMermaidPreview = nil
        refreshProjectedParagraphs(in: layout.lines[opening]?.diagram?.range)
    }

    func updateMermaidEditing(for selection: NSRange) {
        guard let opening = editingMermaidOpening, let editor, !editor.hasMarkedText(),
              appliedRevision == revision else { return }
        guard let diagram = layout.lines[opening]?.diagram,
              NSLocationInRange(selection.location, diagram.range),
              NSMaxRange(selection) <= NSMaxRange(diagram.range) else {
            finishMermaidEditing()
            return
        }
    }

    private func isEditing(_ line: MarkdownLiveLayout.Line) -> Bool {
        guard let opening = editingMermaidOpening else { return false }
        return line.diagram?.opening == opening
    }

    struct MathTarget {
        fileprivate let revision: Int
        fileprivate let range: NSRange
        fileprivate let content: Int
        fileprivate let isBlock: Bool
    }

    func mathTarget(at point: NSPoint) -> MathTarget? {
        guard !isSourceMode, appliedRevision == revision, let editor, !editor.hasMarkedText() else { return nil }
        let hit = editor.characterIndexForInsertion(at: point)
        let text = editor.string as NSString
        guard hit != NSNotFound, (0...text.length).contains(hit) else { return nil }
        let lineRange = text.lineRange(for: NSRange(location: hit, length: 0))
        guard let line = layout.lines[lineRange.location] else { return nil }
        let extensions = editor.markdownExtensions
        if let block = line.mathBlock, block.isEnabled(extensions) {
            return MathTarget(revision: revision, range: block.range, content: block.contentRange.location, isBlock: true)
        }
        let exclusions = MarkdownMath.inlineExclusions(in: line, extensions: extensions)
        for span in MarkdownMath.inline(in: line, extensions: extensions, excluding: exclusions) {
            let start = line.range.location + span.range.location
            let range = NSRange(location: start, length: span.range.length)
            guard (start...NSMaxRange(range)).contains(hit) else { continue }
            if editingMath?.location != start, mathGeometry(span.formula, offset: start) != nil, let window = editor.window {
                let frame = editor.firstRect(forCharacterRange: NSRange(location: start, length: 1), actualRange: nil)
                guard frame.contains(window.convertPoint(toScreen: editor.convert(point, to: nil))) else { continue }
            } else if !NSLocationInRange(hit, range) {
                continue
            }
            return MathTarget(revision: revision, range: range, content: line.range.location + span.contentStart, isBlock: false)
        }
        return nil
    }

    func beginMathEditing(_ target: MathTarget) -> Int? {
        guard !isSourceMode, revision == target.revision, appliedRevision == revision,
              let editor, editor.isEditable, !editor.hasMarkedText() else { return nil }
        let previous = editingMath
        editingMath = target.range
        mathEditingIsBlock = target.isBlock
        refreshMathProjections(in: [previous, target.range].compactMap { $0 })
        return target.content
    }

    func beginInsertedMathEditing(at caret: Int) {
        guard !isSourceMode else { return }
        editingMath = NSRange(location: caret - MarkdownMath.emptyBlockBodyOffset,
                              length: MarkdownMath.emptyBlock.utf16.count)
        mathEditingIsBlock = true
    }

    func isEditingMath(in selection: NSRange) -> Bool {
        guard let editingMath, selection.location != NSNotFound else { return false }
        return selection.location >= editingMath.location && selection.location < NSMaxRange(editingMath) &&
            NSMaxRange(selection) <= NSMaxRange(editingMath)
    }

    func adjustMathEditingRange(by change: Int) {
        guard let range = editingMath else { return }
        editingMath = NSRange(location: range.location, length: max(0, range.length + change))
    }

    func mathReference(at point: NSPoint) -> Int? {
        guard !isSourceMode, appliedRevision == revision, !equationAnchors.isEmpty,
              let editor, let window = editor.window, !editor.hasMarkedText() else { return nil }
        let hit = editor.characterIndexForInsertion(at: point)
        let source = editor.string as NSString
        guard hit != NSNotFound, (0...source.length).contains(hit) else { return nil }
        let screen = window.convertPoint(toScreen: editor.convert(point, to: nil))
        let lineRange = source.lineRange(for: NSRange(location: hit, length: 0))
        guard let line = layout.lines[lineRange.location] else { return nil }
        let extensions = editor.markdownExtensions
        let exclusions = MarkdownMath.inlineExclusions(in: line, extensions: extensions)
        for span in MarkdownMath.inline(in: line, extensions: extensions, excluding: exclusions) {
            let offset = lineRange.location + span.range.location
            guard editingMath?.location != offset,
                  offset...offset + span.range.length ~= hit,
                  let geometry = equationResults?[offset], geometry.references.count == 1,
                  let target = equationAnchors[geometry.references[0]] else { continue }
            let rect = editor.firstRect(forCharacterRange: NSRange(location: offset, length: 1), actualRange: nil)
            if rect.contains(screen) { return target }
        }
        return nil
    }

    func updateMathEditing(for selection: NSRange) {
        guard appliedRevision == revision, let editingMath, let editor, !editor.hasMarkedText() else { return }
        if mathEditingIsBlock, let block = layout.lines[editingMath.location]?.mathBlock {
            self.editingMath = block.range
        }
        guard let range = self.editingMath, selection.location != NSNotFound else { return }
        if mathEditingIsBlock, selection.location >= range.location,
           selection.location < NSMaxRange(range) ||
           selection.location == editor.string.utf16.count && selection.location == NSMaxRange(range) { return }
        if !mathEditingIsBlock, range.location < editor.string.utf16.count {
            let line = (editor.string as NSString).lineRange(for: NSRange(location: range.location, length: 0))
            if NSLocationInRange(selection.location, line) || selection.location == editor.string.utf16.count && selection.location == NSMaxRange(line) {
                return
            }
        }
        finishMathEditing()
    }

    func finishMathEditing() {
        guard let range = editingMath else { return }
        editingMath = nil
        refreshMathProjections(in: [range])
    }

    private func refreshMathProjections(in ranges: [NSRange]) {
        guard let text = editor?.textStorage?.mutableString else { return }
        refreshProjectedParagraphs(in: ranges.compactMap { range in
            NSMaxRange(range) <= text.length ? text.lineRange(for: range) : nil
        })
    }

    func setActive(_ active: Bool) {
        guard self.active != active else { return }
        self.active = active
        if active {
            if appliedRevision != revision {
                refresh(afterEdit: true)
            } else if deferredResourceRefresh {
                deferredResourceRefresh = false
                scheduleResourceRefresh()
                updateEquationDocument()
            }
        } else {
            if pending != nil { revision += 1 }
            pending?.cancel()
            pending = nil
            deferredResourceRefresh = deferredResourceRefresh || resourceRefreshScheduled ||
                equationRender != nil || equationRequest != nil || !pendingMath.isEmpty
            equationRequest?.cancel()
            equationRequest = nil
            pendingMermaidRender?.cancel()
            pendingMermaidRender = nil
            requestedMermaidSource = nil
            let waitingForDiagram = MermaidPreview.shared.cancelRequests(for: self)
            let waitingForImage = MarkdownImagePreview.shared.cancelRequests(for: self)
            deferredResourceRefresh = deferredResourceRefresh || waitingForDiagram || waitingForImage
            equationRender?.cancel()
            equationRender = nil
            pendingMath.values.forEach { $0.task.cancel() }
            pendingMath.removeAll()
            pendingImages.removeAll()
            imageRetry = nil
            mathRetry = nil
        }
    }

    func discardPresentation() {
        projections.removeAll()
        editingMermaidPreview = nil
        commandLayout = nil
    }

    func refresh(afterEdit: Bool = false, source snapshot: String? = nil, immediateEditRange: NSRange? = nil) {
        guard let editor, !editor.hasMarkedText() else { return }
        revision += 1
        commandLayout = nil
        guard !isSourceMode, active else { return }
        pending?.cancel()
        pending = nil
        let currentRevision = revision
        let length = editor.textStorage?.length ?? editor.string.utf16.count
        if length > MarkdownLiveLayout.maximumLength {
            if !layout.lines.isEmpty { apply(MarkdownLiveLayout(""), invalidating: []) }
            appliedRevision = revision
            editor.onOutlineChanged?()
            return
        }
        // Take ownership of AppKit text on the main thread, before the backing storage can change.
        let source = snapshot ?? editor.committedSourceSnapshot()
        let previous = layout
        if immediateEditRange != nil || (!afterEdit && length <= 24 * 1024) {
            let next = MarkdownLiveLayout(source, documentLanguage: documentLanguage)
            var changed = next.changedParagraphs(from: previous)
            if let range = immediateEditRange, NSMaxRange(range) <= length {
                // Identical empty rows may match the old suffix even though TextKit just inserted them.
                changed.append((source as NSString).lineRange(for: range))
            }
            apply(next, invalidating: changed)
        } else {
            let docLanguage = documentLanguage
            let task = BlockOperation()
            task.addExecutionBlock { [weak self, weak task] in
                guard let task,
                      let next = try? MarkdownLiveLayout(source, documentLanguage: docLanguage,
                                                         cancelled: { task.isCancelled }),
                      !task.isCancelled else { return }
                let invalidation = next.changedParagraphs(from: previous)
                guard !task.isCancelled else { return }
                DispatchQueue.main.async { [weak self, weak task] in
                    guard let self, let task, !task.isCancelled, self.active, self.revision == currentRevision,
                          !self.isSourceMode, self.editor?.hasMarkedText() == false else { return }
                    self.pending = nil
                    self.apply(next, invalidating: invalidation)
                }
            }
            pending = task
            Self.parser.asyncAfter(deadline: .now() + .milliseconds(45)) { task.start() }
        }
    }

    func allowsBlockInsertion(at offset: Int) -> Bool {
        guard let editor, let text = editor.textStorage?.mutableString, (0...text.length).contains(offset) else { return false }
        if isEditingMath(in: NSRange(location: offset, length: 0)) { return false }
        let paragraph = text.lineRange(for: NSRange(location: offset, length: 0))
        if text.length > MarkdownLiveLayout.maximumLength {
            // Retain the lightweight path for large documents without table or math syntax.
            return text.length <= 1_048_576 && text.range(of: "|").location == NSNotFound &&
                text.range(of: "$$").location == NSNotFound && text.range(of: #"\["#).location == NSNotFound
        }
        let line = layoutForCommand(source: editor.string).lines[paragraph.location]
        return line?.table == nil && line?.mathBlock == nil
    }

    private func layoutForCommand(source: String) -> MarkdownLiveLayout {
        if !isSourceMode && appliedRevision == revision { return layout }
        if let commandLayout { return commandLayout }
        let next = MarkdownLiveLayout(source, documentLanguage: documentLanguage)
        commandLayout = next
        return next
    }

    func updateEquationDocument(source: String? = nil) {
        guard active, !isSourceMode, let editor else { return }
        let next = MarkdownMath.equationDocument(in: layout.lines, source: source ?? editor.string, extensions: editor.markdownExtensions)
        if next == equationDocument, equationResults != nil || next == nil { return }
        if let next, let previous = equationDocument, let finished = equationResults,
           next.numbering == previous.numbering && next.occurrences.map(\.formula) == previous.occurrences.map(\.formula) {
            equationDocument = next
            let moved = zip(previous.occurrences, next.occurrences).compactMap { old, new in
                finished[old.offset].map { (new.offset, $0) }
            }
            acceptEquationResults(Dictionary(uniqueKeysWithValues: moved))
            return
        }
        equationRequest?.cancel()
        equationRender?.cancel()
        equationRender = nil
        equationDocument = next
        equationResults = nil
        equationAnchors.removeAll()
        guard let next else { return }
        let request = DispatchWorkItem { [weak self] in
            guard let self, self.active else { return }
            self.equationRequest = nil
            self.equationRender = MathRenderEngine.shared.request(next) { [weak self] results in
                guard let self, self.active, !self.isSourceMode, self.equationDocument == next else { return }
                self.equationRender = nil
                self.acceptEquationResults(results)
                self.scheduleResourceRefresh(in: self.appliedRevision == self.revision ?
                    next.occurrences.compactMap { self.resourceRange(at: $0.offset) } : nil)
            }
        }
        equationRequest = request
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(110), execute: request)
    }

    private func acceptEquationResults(_ results: [Int: RenderedMath]) {
        equationResults = results
        equationAnchors.removeAll(keepingCapacity: true)
        for occurrence in equationDocument?.occurrences ?? [] {
            for anchor in results[occurrence.offset]?.anchors ?? [] where equationAnchors[anchor] == nil {
                equationAnchors[anchor] = occurrence.offset
            }
        }
    }

    func appearanceChanged() {
        projections.removeAll(keepingCapacity: true)
        guard let manager = editor?.textLayoutManager, let storage = manager.textContentManager else { return }
        manager.invalidateLayout(for: storage.documentRange)
        editor?.needsDisplay = true
    }

    func refreshProjectedParagraphs(in affectedRange: NSRange? = nil) {
        if let affectedRange {
            refreshProjectedParagraphs(in: [affectedRange])
        } else {
            appearanceChanged()
            guard let length = editor?.textStorage?.length else { return }
            invalidateParagraphs([NSRange(location: 0, length: length)])
        }
    }

    func refreshTableProjections() {
        guard !isSourceMode else { return }
        refreshProjectedParagraphs(in: layout.lines.values.compactMap { $0.table == nil ? nil : $0.range })
    }

    private func refreshProjectedParagraphs(in ranges: [NSRange]) {
        guard !ranges.isEmpty else { return }
        projections = projections.filter { offset, _ in
            !ranges.contains(where: { NSLocationInRange(offset, $0) })
        }
        invalidateParagraphs(ranges)
    }

    private func invalidateParagraphs(_ ranges: [NSRange]) {
        guard let storage = editor?.textStorage, storage.length > 0,
              storage.length <= MarkdownLiveLayout.maximumLength else { return }
        let valid = MarkdownLiveLayout.mergedParagraphRanges(ranges.filter {
            $0.length > 0 && $0.location >= 0 && NSMaxRange($0) <= storage.length
        })
        guard let first = valid.first, let last = valid.last else { return }
        // Avoid delivering an unbounded number of TextKit updates for a global reference change.
        let changes = valid.count <= 32 ? valid : [NSUnionRange(first, last)]
        storage.beginEditing()
        for range in changes {
            storage.edited(.editedAttributes, range: range, changeInLength: 0)
        }
        storage.endEditing()
        editor?.needsDisplay = true
    }

    func link(at hit: Int, selection: NSRange) -> URL? {
        guard let editor, !editor.hasMarkedText(), hit >= 0 else { return nil }
        let source = editor.string
        let text = source as NSString
        guard hit < text.length, text.length <= MarkdownLiveLayout.maximumLength else { return nil }
        let paragraph = text.lineRange(for: NSRange(location: hit, length: 0))
        let snapshot = layoutForCommand(source: source)
        guard let line = snapshot.lines[paragraph.location] else { return nil }
        let localHit = hit - paragraph.location
        return MarkdownInlineSyntax.links(line, automatic: editor.markdownExtensions.automaticLinks).first { link in
            guard editor.canFollowMarkdownLink(link.url), NSLocationInRange(localHit, link.range) else { return false }
            if selection.length == 0 { return true }
            let start = paragraph.location + link.range.location
            return selection.location >= start && NSMaxRange(selection) <= start + link.range.length
        }?.url
    }

    func editableLink(at hit: Int, within cell: NSRange? = nil, matching url: URL? = nil) -> MarkdownInlineSyntax.EditableLink? {
        guard let editor, !editor.hasMarkedText(), let text = editor.textStorage?.mutableString,
              (0..<text.length).contains(hit), text.length <= MarkdownLiveLayout.maximumLength else { return nil }
        let paragraph = text.lineRange(for: NSRange(location: hit, length: 0))
        guard let line = layoutForCommand(source: editor.string).lines[paragraph.location] else { return nil }
        let targets = MarkdownInlineSyntax.editableLinks(in: line)
        if let cell {
            guard let url else { return nil }
            let matches = targets.filter {
                NSIntersectionRange($0.range, cell).length > 0 && URL(string: $0.address) == url
            }
            return matches.count == 1 ? matches.first : nil
        }
        return targets.first { NSLocationInRange(hit, $0.range) }
    }

    struct ImageHit {
        let range: NSRange
        let frame: NSRect
        let image: NSImage
    }

    func renderedImage(at point: NSPoint) -> ImageHit? {
        guard !isSourceMode, appliedRevision == revision, let editor, !editor.hasMarkedText(),
              let manager = editor.textLayoutManager, let storage = manager.textContentManager,
              let text = editor.textStorage else { return nil }
        let origin = editor.textContainerOrigin
        let position = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard let fragment = manager.textLayoutFragment(for: position) else { return nil }
        let start = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
        guard let line = layout.lines[start], line.inline.contains(where: { $0.image != nil }),
              let projected = projection(in: text, range: line.range)?.text else { return nil }
        for candidate in MarkdownInlineSyntax.images(in: line) {
            let index = candidate.range.location
            guard index < projected.length,
                  let attachment = projected.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment,
                  let image = (attachment.attachmentCell as? NSTextAttachmentCell)?.image,
                  let location = storage.location(fragment.rangeInElement.location, offsetBy: index) else { continue }
            let frame = fragment.frameForTextAttachment(at: location).offsetBy(
                dx: origin.x + fragment.layoutFragmentFrame.minX, dy: origin.y + fragment.layoutFragmentFrame.minY)
            if frame.contains(point) {
                return ImageHit(range: NSRange(location: start + index, length: candidate.range.length),
                                frame: frame, image: image)
            }
        }
        return nil
    }

    func imageTransfer(for selection: NSRange) -> MarkdownImageTransfer? {
        guard !isSourceMode, selection.length > 0, let editor, !editor.hasMarkedText(),
              let text = editor.textStorage?.mutableString, NSMaxRange(selection) <= text.length,
              text.length <= MarkdownLiveLayout.maximumLength else { return nil }
        let start = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        guard let line = layoutForCommand(source: editor.string).lines[start] else { return nil }
        let local = NSRange(location: selection.location - start, length: selection.length)
        guard let image = MarkdownInlineSyntax.images(in: line).first(where: { $0.range == local }) else { return nil }
        let raw = line.raw as NSString
        let markup = raw.substring(with: image.range)
        let resolved = MarkdownImagePreview.localFile(for: image.url, document: editor.documentURL) ?? image.url
        let portable = resolved.scheme == nil ? markup :
            MarkdownInlineSyntax.portableMarkup(for: image, in: raw, destination: resolved)
        return MarkdownImageTransfer(markup: markup, portableMarkup: portable, origin: editor.documentURL)
    }

    func lineBreakDeletionRange(from selection: NSRange, backward: Bool) -> NSRange? {
        guard !isSourceMode, let editor, !editor.hasMarkedText(), let text = editor.textStorage?.mutableString,
              selection.location != NSNotFound, NSMaxRange(selection) <= text.length, text.length > 0,
              text.length <= MarkdownLiveLayout.maximumLength else { return nil }
        if backward && selection.length == 0 && selection.location == 0 { return nil }
        let first = selection.length == 0 && backward ? max(0, selection.location - 1) : selection.location
        let last = selection.length == 0 ? first : NSMaxRange(selection) - 1
        var expanded: NSRange?
        let currentLayout = layoutForCommand(source: editor.string)
        for offset in first == last ? [first] : [first, last] {
            guard offset < text.length else { continue }
            let paragraph = text.lineRange(for: NSRange(location: offset, length: 0))
            guard text.range(of: "<br", options: [.literal, .caseInsensitive], range: paragraph).location != NSNotFound,
                  let line = currentLayout.lines[paragraph.location] else { continue }
            switch line.role {
            case .code, .fence, .setext, .linkDefinition, .htmlComment, .htmlAnchor, .tableDivider:
                continue
            default:
                break
            }
            for br in MarkdownInlineSyntax.lineBreaks(in: line) {
                let range = NSRange(location: paragraph.location + br.location, length: br.length)
                if selection.length == 0 {
                    if NSLocationInRange(first, range) { return range }
                } else if NSIntersectionRange(selection, range).length > 0 {
                    expanded = NSUnionRange(expanded ?? selection, range)
                }
            }
        }
        return expanded
    }

    func imageDeletionRange(from selection: NSRange, backward: Bool) -> NSRange? {
        guard !isSourceMode, let editor, !editor.hasMarkedText(), let text = editor.textStorage?.mutableString,
              selection.location != NSNotFound, NSMaxRange(selection) <= text.length, text.length > 0,
              text.length <= MarkdownLiveLayout.maximumLength else { return nil }
        if backward && selection.length == 0 && selection.location == 0 { return nil }
        let first = selection.length == 0 && backward ? max(0, selection.location - 1) : selection.location
        let last = selection.length == 0 ? first : NSMaxRange(selection) - 1
        var expanded: NSRange?
        for offset in first == last ? [first] : [first, last] {
            guard offset < text.length else { continue }
            let paragraph = text.lineRange(for: NSRange(location: offset, length: 0))
            guard text.range(of: "![", options: .literal, range: paragraph).location != NSNotFound,
                  let line = layoutForCommand(source: editor.string).lines[paragraph.location] else { continue }
            for image in MarkdownInlineSyntax.images(in: line) {
                let range = NSRange(location: paragraph.location + image.range.location, length: image.range.length)
                if selection.length == 0 {
                    if NSLocationInRange(first, range) { return range }
                } else if NSIntersectionRange(selection, range).length > 0 {
                    expanded = NSUnionRange(expanded ?? selection, range)
                }
            }
        }
        return expanded
    }

    func link(at point: NSPoint) -> URL? {
        guard !isSourceMode, appliedRevision == revision, let editor, !editor.hasMarkedText(),
              let manager = editor.textLayoutManager, let storage = manager.textContentManager else { return nil }
        let origin = editor.textContainerOrigin
        let position = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard let fragment = manager.textLayoutFragment(for: position), let window = editor.window else { return nil }
        let start = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
        let automatic = editor.markdownExtensions.automaticLinks
        guard let line = layout.lines[start], line.role != .code, line.role != .fence,
              line.inline.contains(where: { $0.link != nil }) ||
                  (automatic && MarkdownInlineSyntax.mayContainBareLink(line.raw)) else { return nil }
        if case .table = line.role, let textStorage = editor.textStorage,
           let text = projection(in: textStorage, range: line.range)?.text, text.length > 0,
           let attachment = text.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment,
           let cell = MarkdownWrappedTableRow.cell(for: attachment),
           let bounds = fragment.textLineFragments.first?.typographicBounds {
            let frame = bounds.offsetBy(dx: fragment.layoutFragmentFrame.minX, dy: fragment.layoutFragmentFrame.minY)
            guard let url = cell.link(at: position, in: frame), editor.canFollowMarkdownLink(url) else { return nil }
            return url
        }
        let links: [MarkdownInlineSyntax.Link]
        if let cached = linkHitCandidates, cached.start == start, cached.revision == revision, cached.automatic == automatic {
            links = cached.links
        } else {
            links = MarkdownInlineSyntax.links(line, automatic: automatic)
            linkHitCandidates = (start, revision, automatic, links)
        }
        guard !links.isEmpty else { return nil }
        let screenPoint = window.convertPoint(toScreen: editor.convert(point, to: nil))
        let hit = editor.characterIndexForInsertion(at: point)
        guard hit != NSNotFound else { return nil }
        let text = editor.string as NSString
        // The insertion point can fall on either side of the glyph the user clicked.
        for index in [hit, hit - 1] where index >= start && index < text.length {
            let local = index - start
            guard let link = links.first(where: { NSLocationInRange(local, $0.label) }) else { continue }
            let glyph = text.rangeOfComposedCharacterSequence(at: index)
            let frame = editor.firstRect(forCharacterRange: glyph, actualRange: nil)
            if frame.contains(screenPoint), editor.canFollowMarkdownLink(link.url) { return link.url }
        }
        return nil
    }

    func formattedClipboardSelection(_ selection: NSRange) -> String? {
        guard !isSourceMode, appliedRevision == revision, let editor, !editor.hasMarkedText() else { return nil }
        let text = editor.string as NSString
        guard NSMaxRange(selection) <= text.length else { return nil }
        let start = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        guard let line = layout.lines[start], line.role != .code, line.role != .fence,
              NSMaxRange(selection) <= start + line.contentLength else { return nil }
        let local = NSRange(location: selection.location - start, length: selection.length)
        guard let run = line.inline.first(where: { NSIntersectionRange($0.range, local) == local }) else { return nil }
        let source = text.substring(with: selection)
        if run.intent.contains(.code) {
            let longest = source.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
            let delimiter = String(repeating: "`", count: longest + 1)
            let pad = source.first == "`" || source.last == "`" ? " " : ""
            return delimiter + pad + source + pad + delimiter
        }
        var marker = ""
        if run.intent.contains(.strikethrough) { marker += "~~" }
        if run.intent.contains(.stronglyEmphasized) { marker += "**" }
        if run.intent.contains(.emphasized) { marker += "*" }
        var formatted = marker + source + String(marker.reversed())
        if let link = run.link {
            formatted = "[\(formatted)](<\(link.absoluteString)>)"
        }
        return formatted
    }

    func canCompleteEmoji(at offset: Int) -> Bool {
        guard canContinueLine(at: offset), let editor else { return false }
        let text = editor.string as NSString
        let range = text.lineRange(for: NSRange(location: offset, length: 0))
        let line = text.substring(with: NSRange(location: range.location, length: offset - range.location))
        let backticks = line.filter { $0 == "`" }.count
        return backticks.isMultiple(of: 2)
    }

    func canContinueLine(at offset: Int) -> Bool {
        if isEditingMath(in: NSRange(location: offset, length: 0)) { return false }
        guard !isSourceMode, let editor, !editor.hasMarkedText(),
              offset >= 0, offset <= editor.string.utf16.count,
              editor.string.utf16.count <= MarkdownLiveLayout.maximumLength else { return false }
        if appliedRevision == revision {
            let text = editor.string as NSString
            let range = text.lineRange(for: NSRange(location: offset, length: 0))
            if let line = layout.lines[range.location] { return line.role != .code && line.role != .fence }
        }
        return !MarkdownEditingContext.isInFence(prefix: (editor.string as NSString).substring(to: offset))
    }

    func mermaidDiagram(at point: NSPoint) -> (offset: Int, frame: NSRect)? {
        guard hasDiagrams, appliedRevision == revision, let editor, !editor.hasMarkedText(),
              let manager = editor.textLayoutManager, let storage = manager.textContentManager else { return nil }
        let origin = editor.textContainerOrigin
        let position = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard let fragment = manager.textLayoutFragment(for: position) else { return nil }
        let start = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
        guard let diagram = layout.lines[start]?.diagram, diagram.opening == start,
              mermaidPreview(for: diagram) != nil, let bounds = fragment.textLineFragments.first?.typographicBounds,
              fragment.layoutFragmentFrame.contains(position) else { return nil }
        let frame = bounds.offsetBy(dx: origin.x + fragment.layoutFragmentFrame.minX,
                                    dy: origin.y + fragment.layoutFragmentFrame.minY)
        return point.x >= frame.minX && point.x <= frame.maxX ? (start, frame) : nil
    }

    func tableNavigation(from selection: NSRange, forward: Bool) -> MarkdownLiveLayout.TableNavigation? {
        guard let (current, start) = tableLayout(at: selection) else { return nil }
        return current.tableNavigation(from: selection.location, lineStart: start, forward: forward)
    }

    func insertTableLineBreak(from selection: NSRange) -> MarkdownEdit? {
        guard let (current, start) = tableLayout(at: selection),
              let line = current.lines[start], let table = line.table,
              line.role != .tableDivider, !table.cells.isEmpty,
              NSMaxRange(selection) <= start + line.contentLength else { return nil }
        let localStart = selection.location - start
        let localEnd = NSMaxRange(selection) - start
        let target: NSRange
        if table.cells.contains(where: { $0.range.location <= localStart && localEnd <= NSMaxRange($0.range) }) {
            target = selection
        } else {
            let cell = table.cells.first(where: { localStart <= NSMaxRange($0.range) }) ?? table.cells[table.cells.count - 1]
            let clamped = min(max(localStart, cell.range.location), NSMaxRange(cell.range))
            target = NSRange(location: start + clamped, length: 0)
        }
        return MarkdownEdit(range: target, replacement: "<br>",
                            selection: NSRange(location: target.location + 4, length: 0))
    }

    func insertTableRow(from selection: NSRange) -> MarkdownEdit? {
        guard let (current, start) = tableLayout(at: selection),
              let line = current.lines[start], NSMaxRange(selection) <= start + line.contentLength else { return nil }
        return current.insertingTableRow(below: start)
    }

    func deleteEmptyTableRow(from selection: NSRange) -> MarkdownEdit? {
        guard selection.length == 0, let (current, start) = tableLayout(at: selection) else { return nil }
        return current.deletingEmptyTableRow(at: selection.location, lineStart: start)
    }

    private func tableLayout(at selection: NSRange) -> (MarkdownLiveLayout, Int)? {
        guard !isSourceMode, let editor, !editor.hasMarkedText(), let storage = editor.textStorage,
              !isEditingMath(in: selection),
              selection.location != NSNotFound, selection.location <= storage.length,
              NSMaxRange(selection) <= storage.length, storage.length <= MarkdownLiveLayout.maximumLength else { return nil }
        let insertion = NSRange(location: selection.location, length: 0)
        let source = storage.mutableString
        let line = source.lineRange(for: insertion)
        if appliedRevision == revision { return (layout, line.location) }
        // Enter and Tab pressed immediately after typing need the current Markdown offsets.
        guard layout.lines[line.location]?.table != nil || previousTableLine(for: line) != nil ||
                source.substring(with: line).contains("|") else { return nil }
        return (layoutForCommand(source: editor.committedSourceSnapshot()), line.location)
    }

    struct TableEdgeControl {
        enum Edge { case bottom, right }

        let edge: Edge
        let rowStart: Int
        let frame: NSRect
    }

    private func tableAttachmentFit(in storage: NSTextStorage, rowRange: NSRange,
                                    table: MarkdownLiveLayout.TableLine) -> (cell: MarkdownWrappedTableRow.Cell, width: CGFloat, edges: [CGFloat])? {
        guard let projected = projection(in: storage, range: rowRange)?.text, projected.length > 0,
              let attachment = projected.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment,
              let cell = MarkdownWrappedTableRow.cell(for: attachment) else { return nil }
        let layout = tableLayout(for: table.columns)
        let edges = layout.fit?.columnEdges ?? layout.geometry.columnEdges
        let width = layout.fit?.width ?? attachment.bounds.width
        guard width > 0 else { return nil }
        return (cell, width, edges)
    }

    func tableEdgeControl(at point: NSPoint) -> TableEdgeControl? {
        guard hasTables, appliedRevision == revision, let editor, !editor.hasMarkedText(),
              let textStorage = editor.textStorage,
              let manager = editor.textLayoutManager, let storage = manager.textContentManager,
              let viewport = manager.textViewportLayoutController.viewportRange else { return nil }
        let origin = editor.textContainerOrigin
        let padding = editor.textContainer?.lineFragmentPadding ?? 0
        let tolerance = 11 / (editor.enclosingScrollView?.magnification ?? 1)
        var result: TableEdgeControl?
        manager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            guard fragment.rangeInElement.location.compare(viewport.endLocation) == .orderedAscending else { return false }
            let vertical = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            if vertical.minY > point.y + tolerance { return false }
            guard vertical.maxY >= point.y - tolerance else { return true }
            let start = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
            guard let line = layout.lines[start], let table = line.table else { return true }
            let tableLayout = tableLayout(for: table.columns)
            let frame: NSRect
            if tableAttachmentFit(in: textStorage, rowRange: line.range, table: table) != nil,
               case .table = line.role,
               let bounds = fragment.textLineFragments.first?.typographicBounds, bounds.width > 0 {
                frame = bounds.offsetBy(dx: vertical.minX, dy: vertical.minY)
            } else if let width = tableLayout.geometry.columnEdges.last {
                frame = NSRect(x: origin.x + padding, y: vertical.minY, width: width, height: vertical.height)
            } else {
                return true
            }
            let next = layout.lines[NSMaxRange(line.range)]
            let endsTable = next?.role != .tableDivider && next?.role != .table(false)
            if endsTable, abs(point.y - frame.maxY) <= tolerance,
               frame.minX...frame.maxX ~= point.x {
                result = TableEdgeControl(edge: .bottom, rowStart: start, frame: frame)
                return false
            }
            if table.columns.count < 16, frame.minY...frame.maxY ~= point.y,
               abs(point.x - frame.maxX) <= tolerance {
                result = TableEdgeControl(edge: .right, rowStart: start, frame: frame)
                return false
            }
            return true
        }
        return result
    }

    func tableEdgeEdit(_ control: TableEdgeControl) -> MarkdownEdit? {
        guard !isSourceMode, appliedRevision == revision, let editor, editor.isEditable, !editor.hasMarkedText(),
              let line = layout.lines[control.rowStart], let table = line.table else { return nil }
        switch control.edge {
        case .bottom:
            return .insertingTableRow(at: NSMaxRange(line.range), afterLineBreak: line.raw.utf16.last == 10,
                                      columns: table.columns.count)
        case .right:
            let columns = table.columns.count
            let selection = NSRange(location: control.rowStart, length: 0)
            let blocks = MarkdownBlocks(text: editor.string as NSString, selection: selection, hit: control.rowStart)
            guard columns < 16, let block = layout.tableBlock(at: control.rowStart, offset: control.rowStart,
                                                              in: blocks.text, column: columns - 1) else { return nil }
            return blocks.edit(.columnRight, table: block, selectionColumn: columns)
        }
    }

    struct TableCellHit {
        fileprivate let revision: Int
        let rowStart: Int
        let column: Int
        let range: NSRange?
        let isWrapped: Bool
        let insertion: (offset: Int, affinity: NSSelectionAffinity)?
    }

    func tableBlock(for blocks: MarkdownBlocks, cell: TableCellHit? = nil) -> MarkdownBlocks.Table? {
        if isSourceMode || appliedRevision != revision || blocks.text.length > MarkdownLiveLayout.maximumLength {
            return cell == nil ? blocks.table : nil
        }
        guard cell == nil || cell?.revision == revision else { return nil }
        let start = cell?.rowStart ?? blocks.text.lineRange(for: NSRange(location: blocks.hit, length: 0)).location
        guard let table = layout.tableBlock(at: start, offset: blocks.hit, in: blocks.text, column: cell?.column)
        else { return nil }
        guard blocks.selection.length == 0 ||
                (blocks.selection.location >= table.range.location && NSMaxRange(blocks.selection) <= NSMaxRange(table.range))
        else { return nil }
        return table
    }

    func tableCell(at point: NSPoint, locatingInsertion: Bool = false) -> TableCellHit? {
        let currentRevision = appliedRevision == revision
        guard !isSourceMode, (currentRevision || locatingInsertion), let editor, !editor.hasMarkedText(),
              let textStorage = editor.textStorage, let manager = editor.textLayoutManager,
              let storage = manager.textContentManager else { return nil }
        let origin = editor.textContainerOrigin
        let position = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard let fragment = manager.textLayoutFragment(for: position) else { return nil }
        let start = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
        let text = textStorage.mutableString
        guard (0..<text.length).contains(start),
              fragment.layoutFragmentFrame.minY...fragment.layoutFragmentFrame.maxY ~= position.y else { return nil }
        let rowRange = text.lineRange(for: NSRange(location: start, length: 0))
        guard rowRange.location == start, let table = currentTableRow(in: text, range: rowRange),
              !table.cells.isEmpty else { return nil }
        let tableLayout = tableLayout(for: table.columns)
        let attached = tableAttachmentFit(in: textStorage, rowRange: rowRange, table: table)
        let x: CGFloat
        var attachmentFrame: NSRect?
        if let attached {
            guard let glyph = fragment.textLineFragments.first?.typographicBounds, glyph.width > 0 else { return nil }
            let frame = glyph.offsetBy(dx: fragment.layoutFragmentFrame.minX, dy: fragment.layoutFragmentFrame.minY)
            attachmentFrame = frame
            // AppKit can scale the attachment slightly to fit its own line padding.
            x = (position.x - frame.minX) * attached.width / frame.width
        } else {
            x = position.x - (editor.textContainer?.lineFragmentPadding ?? 0)
        }
        let edges = attached?.edges ?? tableLayout.geometry.columnEdges
        guard x >= 0, let edge = edges.dropFirst().firstIndex(where: { x < $0 }) else { return nil }
        let column = edge - 1
        let range = table.cells.indices.contains(column) ? table.cells[column].range : nil
        var insertion: (offset: Int, affinity: NSSelectionAffinity)?
        if locatingInsertion, let range, let attachmentFrame, let attached,
           let hit = attached.cell.insertion(column: column, at: position, in: attachmentFrame) {
            insertion = (start + range.location + min(hit.offset, range.length), hit.affinity)
        }
        return TableCellHit(revision: revision, rowStart: start, column: column,
                            range: range.map { NSRange(location: start + $0.location, length: $0.length) },
                            isWrapped: attached != nil, insertion: insertion)
    }

    func tableCellFrame(at offset: Int) -> NSRect? {
        guard hasTables, let editor, let textStorage = editor.textStorage,
              let text = editor.textStorage?.mutableString,
              (0...text.length).contains(offset), let manager = editor.textLayoutManager,
              let storage = manager.textContentManager else { return nil }
        let range = text.lineRange(for: NSRange(location: offset, length: 0))
        guard let table = currentTableRow(in: text, range: range),
              let column = table.cells.firstIndex(where: { $0.range.location...NSMaxRange($0.range) ~= offset - range.location }),
              let location = storage.location(storage.documentRange.location, offsetBy: range.location),
              let fragment = manager.textLayoutFragment(for: location) else { return nil }
        let origin = editor.textContainerOrigin
        let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
        let tableLayout = tableLayout(for: table.columns)
        let x: CGFloat
        var y: CGFloat
        let height: CGFloat
        let scale: CGFloat
        let edges: [CGFloat]
        if let attached = tableAttachmentFit(in: textStorage, rowRange: range, table: table),
           let glyph = fragment.textLineFragments.first?.typographicBounds, glyph.width > 0 {
            x = frame.minX + glyph.minX
            y = frame.minY + glyph.minY
            var rowHeight = glyph.height
            // Align body row's top edge directly to the preceding table row's bottom border (skipping tableDivider).
            if currentTableLine(in: text, range: range)?.role == .table(false), range.location > 0 {
                var prevRange = text.lineRange(for: NSRange(location: range.location - 1, length: 0))
                if currentTableLine(in: text, range: prevRange)?.role == .tableDivider, prevRange.location > 0 {
                    prevRange = text.lineRange(for: NSRange(location: prevRange.location - 1, length: 0))
                }
                if let prevRole = currentTableLine(in: text, range: prevRange)?.role,
                   case .table = prevRole,
                   let prevLoc = storage.location(storage.documentRange.location, offsetBy: prevRange.location),
                   let prevFrag = manager.textLayoutFragment(for: prevLoc),
                   let prevGlyph = prevFrag.textLineFragments.first?.typographicBounds {
                    let prevBottom = prevFrag.layoutFragmentFrame.minY + origin.y + prevGlyph.maxY
                    let gap = y - prevBottom
                    if gap > 0 && gap <= 8 {
                        rowHeight += gap
                        y = prevBottom
                    }
                }
            }
            height = rowHeight
            scale = glyph.width / attached.width
            edges = attached.edges
        } else {
            x = origin.x + (editor.textContainer?.lineFragmentPadding ?? 0)
            y = frame.minY
            var combinedHeight = frame.height
            if currentTableLine(in: text, range: range)?.role == .table(true), NSMaxRange(range) < text.length {
                let nextRange = text.lineRange(for: NSRange(location: NSMaxRange(range), length: 0))
                if currentTableLine(in: text, range: nextRange)?.role == .tableDivider,
                   let nextLocation = storage.location(storage.documentRange.location, offsetBy: nextRange.location),
                   let nextFragment = manager.textLayoutFragment(for: nextLocation) {
                    let nextFrame = nextFragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
                    combinedHeight = max(combinedHeight, nextFrame.maxY - frame.minY)
                }
            }
            height = combinedHeight
            scale = 1
            edges = tableLayout.geometry.columnEdges
        }
        return NSRect(x: x + edges[column] * scale, y: y,
                      width: (edges[column + 1] - edges[column]) * scale, height: height)
    }

    func tableCaret(at offset: Int, affinity: NSSelectionAffinity) -> NSRect? {
        guard hasTables, let editor, let textStorage = editor.textStorage,
              (0...textStorage.length).contains(offset), let manager = editor.textLayoutManager,
              let storage = manager.textContentManager else { return nil }
        let text = textStorage.mutableString
        let range = text.lineRange(for: NSRange(location: offset, length: 0))
        let local = offset - range.location
        guard let table = currentTableRow(in: text, range: range),
              let column = table.cells.firstIndex(where: { $0.range.location...NSMaxRange($0.range) ~= local }),
              let location = storage.location(storage.documentRange.location, offsetBy: range.location),
              let projected = projection(in: textStorage, range: range)?.text, projected.length > 0 else { return nil }
        let attachment = projected.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment
        let wrappedCell = MarkdownWrappedTableRow.cell(for: attachment)
        var rowFragment = manager.textLayoutFragment(for: location)
        if wrappedCell != nil, rowFragment?.state != .layoutAvailable,
           let end = storage.location(location, offsetBy: range.length),
           let rowRange = NSTextRange(location: location, end: end) {
            // Typing invalidates the row. Resolve it before asking for the attachment's exact caret geometry.
            manager.ensureLayout(for: rowRange)
            rowFragment = manager.textLayoutFragment(for: location)
        }
        guard let fragment = rowFragment, let glyph = fragment.textLineFragments.first?.typographicBounds else { return nil }
        let origin = editor.textContainerOrigin
        let frame = glyph.offsetBy(dx: origin.x + fragment.layoutFragmentFrame.minX,
                                   dy: origin.y + fragment.layoutFragmentFrame.minY)
        let contents = table.cells[column].range
        let cellOffset = local - contents.location
        if let wrappedCell { return wrappedCell.caret(column: column, offset: cellOffset, affinity: affinity, in: frame) }
        // TextKit can give an empty cell's spacer or the following tab as the insertion rectangle.
        // Measure the visible cell contents from the same tab stop that positions its text.
        let size = editor.editorFontSize
        let geometry = tableLayout(for: table.columns).geometry
        let slack = max(0, geometry.widths[column] - projected.attributedSubstring(from: contents).size().width)
        let indent: CGFloat
        switch table.columns[column].alignment {
        case .left: indent = 0
        case .center: indent = slack / 2
        case .right: indent = slack
        }
        let prefix = NSRange(location: contents.location, length: cellOffset)
        let advance = projected.attributedSubstring(from: prefix).size().width
        let x = origin.x + (editor.textContainer?.lineFragmentPadding ?? 0) + geometry.starts[column] + indent + advance
        return NSRect(x: x, y: frame.minY, width: 1, height: min(frame.height, ceil(size * 1.25)))
    }

    func tableSelectionRects(for selection: NSRange) -> [NSRect] {
        guard hasTables, selection.length > 0, let editor, !editor.hasMarkedText(),
              let textStorage = editor.textStorage, NSMaxRange(selection) <= textStorage.length,
              let manager = editor.textLayoutManager, let storage = manager.textContentManager else { return [] }
        let text = textStorage.mutableString
        let selGlobalStart = selection.location
        let selGlobalEnd = NSMaxRange(selection)
        let origin = editor.textContainerOrigin
        var rects: [NSRect] = []
        var cursor = selGlobalStart
        while cursor < selGlobalEnd {
            let rowRange = text.lineRange(for: NSRange(location: cursor, length: 0))
            defer { cursor = NSMaxRange(rowRange) }
            guard let table = currentTableRow(in: text, range: rowRange),
                  let location = storage.location(storage.documentRange.location, offsetBy: rowRange.location),
                  let projected = projection(in: textStorage, range: rowRange)?.text, projected.length > 0,
                  let attachment = projected.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment,
                  let wrappedCell = MarkdownWrappedTableRow.cell(for: attachment),
                  let fragment = manager.textLayoutFragment(for: location),
                  let glyph = fragment.textLineFragments.first?.typographicBounds else { continue }
            let frame = glyph.offsetBy(dx: origin.x + fragment.layoutFragmentFrame.minX,
                                       dy: origin.y + fragment.layoutFragmentFrame.minY)
            let selStart = max(0, selGlobalStart - rowRange.location)
            let selEnd = min(rowRange.length, selGlobalEnd - rowRange.location)
            for (column, cell) in table.cells.enumerated() {
                let cellStart = cell.range.location
                let cellEnd = NSMaxRange(cell.range)
                let overlapStart = max(selStart, cellStart)
                let overlapEnd = min(selEnd, cellEnd)
                guard overlapEnd > overlapStart else { continue }
                let localRange = NSRange(location: overlapStart - cellStart, length: overlapEnd - overlapStart)
                rects.append(contentsOf: wrappedCell.selectionRects(column: column, range: localRange, in: frame))
            }
            if NSMaxRange(rowRange) <= cursor { break }
        }
        return rects
    }

    func wrappedTableVisibleText(for selection: NSRange) -> String? {
        guard hasTables, !isSourceMode, selection.length > 0, let editor, !editor.hasMarkedText(),
              let textStorage = editor.textStorage, NSMaxRange(selection) <= textStorage.length else { return nil }
        let text = textStorage.mutableString
        let selGlobalStart = selection.location
        let selGlobalEnd = NSMaxRange(selection)
        var rowLines: [String] = []
        var cursor = selGlobalStart
        var sawTableRow = false
        while cursor < selGlobalEnd {
            let rowRange = text.lineRange(for: NSRange(location: cursor, length: 0))
            defer { cursor = NSMaxRange(rowRange) }
            guard let line = currentTableLine(in: text, range: rowRange) else {
                // Only intercept when selection lies strictly inside table rows.
                return nil
            }
            if line.role == .tableDivider {
                if NSMaxRange(rowRange) <= cursor { break }
                continue
            }
            guard let table = line.table,
                  let proj = projection(in: textStorage, range: rowRange) else { return nil }
            sawTableRow = true
            let selStart = max(0, selGlobalStart - rowRange.location)
            let selEnd = min(rowRange.length, selGlobalEnd - rowRange.location)
            let wrappedRow: MarkdownWrappedTableRow.Cell?
            if proj.text.length > 0,
               let attachment = proj.text.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment {
                wrappedRow = MarkdownWrappedTableRow.cell(for: attachment)
            } else {
                wrappedRow = nil
            }
            var parts: [String] = []
            for (column, cell) in table.cells.enumerated() {
                let cellStart = cell.range.location
                let cellEnd = NSMaxRange(cell.range)
                let overlapStart = max(selStart, cellStart)
                let overlapEnd = min(selEnd, cellEnd)
                guard overlapEnd > overlapStart else { continue }
                if let wrappedRow {
                    let localRange = NSRange(location: overlapStart - cellStart, length: overlapEnd - overlapStart)
                    if let piece = wrappedRow.visibleText(column: column, range: localRange) {
                        parts.append(piece)
                    }
                } else {
                    // Non-wrapped table: strip hidden Markdown syntax ranges inside the cell overlap.
                    let hidden = proj.hiddenRanges
                    var piece = ""
                    var idx = overlapStart
                    while idx < overlapEnd {
                        if hidden.contains(where: { NSLocationInRange(idx, $0) }) {
                            idx += 1
                            continue
                        }
                        piece.append(Character(UnicodeScalar(text.character(at: rowRange.location + idx)) ?? " "))
                        idx += 1
                    }
                    parts.append(piece)
                }
            }
            if !parts.isEmpty { rowLines.append(parts.joined(separator: "\t")) }
            if NSMaxRange(rowRange) <= cursor { break }
        }
        guard sawTableRow, !rowLines.isEmpty else { return nil }
        return rowLines.joined(separator: "\n")
    }

    private var cachedLineNumberAttributes: (fontSize: CGFloat, color: NSColor, attributes: [NSAttributedString.Key: Any])?

    private func resolvedLineNumberAttributes(fontSize: CGFloat, color: NSColor) -> [NSAttributedString.Key: Any] {
        if let cached = cachedLineNumberAttributes, cached.fontSize == fontSize, cached.color == color {
            return cached.attributes
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: max(9, fontSize * 0.8), weight: .regular),
            .foregroundColor: color
        ]
        cachedLineNumberAttributes = (fontSize, color, attributes)
        return attributes
    }

    func drawBlockBackgrounds(in dirtyRect: NSRect) {
        guard !isSourceMode, !layout.blockDecorationOffsets.isEmpty, let editor,
              let manager = editor.textLayoutManager, let storage = manager.textContentManager,
              let viewport = manager.textViewportLayoutController.viewportRange else { return }
        let documentStart = storage.documentRange.location
        let first = storage.offset(from: documentStart, to: viewport.location)
        let end = storage.offset(from: documentStart, to: viewport.endLocation)
        guard let decorated = layout.blockDecorationRange(in: first..<max(first, end)) else { return }
        // A rendered, collapsed fence has no code background or line numbers to draw.
        if hasDiagrams, let diagram = layout.lines[decorated.lowerBound]?.diagram,
           decorated.upperBound < NSMaxRange(diagram.range), editingMermaidOpening != diagram.opening,
           mermaidPreview(for: diagram) != nil { return }
        guard let start = storage.location(documentStart, offsetBy: decorated.lowerBound) else { return }
        let origin = editor.textContainerOrigin
        let width = editor.bounds.width - 2 * origin.x
        guard width > 0 else { return }

        var block: NSRect?
        var quoteBlock: NSRect?
        let scale = editor.window?.backingScaleFactor ?? 1
        let thickness = 1 / scale
        let columnStart = origin.x + (editor.textContainer?.lineFragmentPadding ?? 0)
        let ruleEnd = editor.bounds.width - columnStart
        let marked = editor.markedRange()
        let fontSize = editor.editorFontSize
        let rendersDiagrams = hasDiagrams
        let lineNumberAttributes: [NSAttributedString.Key: Any]? = AppPreferences.codeLineNumbers
            ? resolvedLineNumberAttributes(fontSize: fontSize, color: editor.editorTheme.secondary)
            : nil

        func fillBlock() {
            if let block, block.intersects(dirtyRect) {
                editor.editorTheme.codeBackground.setFill()
                NSBezierPath(roundedRect: block, xRadius: 6, yRadius: 6).fill()
            }
            block = nil
        }

        func fillQuoteBlock() {
            if let quoteBlock, quoteBlock.intersects(dirtyRect) {
                editor.editorTheme.quoteBackground.setFill()
                NSBezierPath(roundedRect: quoteBlock, xRadius: 6, yRadius: 6).fill()
            }
            quoteBlock = nil
        }

        manager.enumerateTextLayoutFragments(from: start, options: []) { fragment in
            let offset = storage.offset(from: documentStart, to: fragment.rangeInElement.location)
            guard offset <= decorated.upperBound else { return false }
            let frame = fragment.layoutFragmentFrame
            let line = layout.lines[offset]
            if rendersDiagrams, let diagram = line?.diagram, mermaidPreview(for: diagram) != nil,
               editingMermaidOpening != diagram.opening || line?.codeLineNumber == nil {
                fillBlock()
                return true
            }
            guard let part = line?.codePart else {
                fillBlock()
                if let line, line.isQuoted || line.role == .quote {
                    let rect = NSRect(x: origin.x, y: origin.y + frame.minY, width: width, height: frame.height)
                    quoteBlock = quoteBlock.map { $0.union(rect) } ?? rect
                } else {
                    fillQuoteBlock()
                }
                if let line, line.role == .rule, ruleEnd > columnStart,
                   marked.location == NSNotFound || NSIntersectionRange(marked, line.range).length == 0 {
                    let y = floor((origin.y + frame.midY) * scale) / scale
                    let left = floor(columnStart * scale) / scale
                    let right = floor(ruleEnd * scale) / scale
                    let rect = NSRect(x: left, y: y, width: right - left, height: thickness)
                    if rect.intersects(dirtyRect) {
                        editor.editorTheme.secondary.setFill()
                        rect.fill()
                    }
                }
                return true
            }
            fillQuoteBlock()
            if let attributes = lineNumberAttributes, let number = line?.codeLineNumber {
                let label = String(number) as NSString
                let size = label.size(withAttributes: attributes)
                let point = NSPoint(x: max(0, origin.x - size.width - 6), y: origin.y + frame.minY + 2)
                if NSRect(origin: point, size: size).intersects(dirtyRect) { label.draw(at: point, withAttributes: attributes) }
            }
            var rect = NSRect(x: origin.x, y: origin.y + frame.minY, width: width, height: frame.height)
            if case .opening = part {
                fillBlock()
                let topMargin: CGFloat = 4
                rect.origin.y += topMargin
                rect.size.height = max(0, rect.height - topMargin)
            }
            if case .closing = part { rect.size.height = max(0, rect.height - 4) }
            block = block.map { $0.union(rect) } ?? rect
            if case .closing = part { fillBlock() }
            return true
        }
        fillBlock()
        fillQuoteBlock()
    }

    func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: NSTextLocation,
                           in textElement: NSTextElement) -> NSTextLayoutFragment {
        if let paragraph = textElement as? NSTextParagraph, paragraph.attributedString.length > 0,
           paragraph.attributedString.attribute(Self.collapsedDiagramLine, at: 0, effectiveRange: nil) != nil {
            return CollapsedDiagramFragment(textElement: textElement, range: nil)
        }
        if let editor, let paragraph = textElement as? NSTextParagraph, paragraph.attributedString.length > 0,
           let table = paragraph.attributedString.attribute(MarkdownLiveParagraph.tableDecorationKey,
                                                             at: 0, effectiveRange: nil)
                as? MarkdownLiveParagraph.TableDecoration {
            return MarkdownTableLayoutFragment(paragraph: paragraph, table: table, editor: editor)
        }
        #if REVISIT_PROBE
        if RevisitedParagraphPrototype.enabled, let editor, let paragraph = textElement as? NSTextParagraph {
            let text = paragraph.attributedString
            if RevisitedParagraphPrototype.ownsRenderingSurfaces, text.length > 0,
               let row = MarkdownWrappedTableRow.cell(for: text.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment) {
                return RevisitProbeFragment(paragraph: paragraph, editor: editor, row: row)
            }
            if !text.containsAttachments(in: NSRange(location: 0, length: text.length)) {
                return RevisitProbeFragment(paragraph: paragraph, editor: editor)
            }
        }
        #endif
        return NSTextLayoutFragment(textElement: textElement, range: nil)
    }

    func textContentStorage(_ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        guard !isSourceMode, let editor, let storage = textContentStorage.textStorage,
              storage.length <= MarkdownLiveLayout.maximumLength, NSMaxRange(range) <= storage.length else { return nil }
        let marked = editor.markedRange()
        let intersection = marked.location == NSNotFound ? NSRange(location: 0, length: 0) : NSIntersectionRange(marked, range)
        if intersection.length == 0, let projection = projection(in: storage, range: range) {
            return NSTextParagraph(attributedString: projection.text)
        }
        let original = storage.attributedSubstring(from: range)
        guard let line = projectionLine(original.string, range: range) else { return nil }
        let local = intersection.length == 0 ? nil : NSRange(location: intersection.location - range.location, length: intersection.length)
        let projected = MarkdownLiveParagraph.project(line, size: editor.editorFontSize,
            theme: editor.editorTheme, original: original, marked: local,
            tableLayout: line.table.map { tableLayout(for: $0.columns) }, showFence: isEditing(line),
            extensions: editor.markdownExtensions, image: { self.imageAttachment(for: $0, in: range) },
            math: { span, size in self.inlineMathAttachment(span, fontSize: size, lineStart: range.location) })
        return NSTextParagraph(attributedString: projected.text)
    }

    func verticalTableStep(from selection: NSRange, affinity: NSSelectionAffinity, down: Bool) -> (offset: Int, affinity: NSSelectionAffinity)? {
        guard !isSourceMode, selection.length == 0, let editor, !editor.hasMarkedText(),
              let storage = editor.textStorage, storage.length > 0, storage.length <= MarkdownLiveLayout.maximumLength,
              (0...storage.length).contains(selection.location) else { return nil }
        let source = storage.string as NSString
        let lineRange = source.lineRange(for: NSRange(location: selection.location, length: 0))
        guard let line = currentTableLine(in: source, range: lineRange),
              case .table = line.role, let table = line.table, !table.cells.isEmpty else { return nil }
        let local = selection.location - lineRange.location
        let column = table.cells.firstIndex(where: { local <= NSMaxRange($0.range) }) ?? (table.cells.count - 1)
        let cell = table.cells[column]
        let cellOffset = min(max(0, local - cell.range.location), cell.range.length)
        if let attached = tableAttachmentFit(in: storage, rowRange: lineRange, table: table),
           let step = attached.cell.verticalStep(column: column, offset: cellOffset, affinity: affinity, down: down) {
            return (lineRange.location + cell.range.location + min(step.offset, cell.range.length), step.affinity)
        }
        var targetLocation = down ? NSMaxRange(lineRange) : lineRange.location
        while true {
            let candidateRange: NSRange
            if down {
                guard targetLocation < source.length else { return nil }
                candidateRange = source.lineRange(for: NSRange(location: targetLocation, length: 0))
                targetLocation = NSMaxRange(candidateRange)
            } else {
                guard targetLocation > 0 else { return nil }
                candidateRange = source.lineRange(for: NSRange(location: targetLocation - 1, length: 0))
                targetLocation = candidateRange.location
            }
            guard let targetLine = currentTableLine(in: source, range: candidateRange) else { return nil }
            if targetLine.role == .tableDivider { continue }
            guard case .table = targetLine.role, let targetTable = targetLine.table, !targetTable.cells.isEmpty else { return nil }
            let targetCell = targetTable.cells[min(column, targetTable.cells.count - 1)]
            let targetOffset = candidateRange.location + targetCell.range.location + min(cellOffset, targetCell.range.length)
            return (targetOffset, .downstream)
        }
    }

    func tableLineBoundary(from selection: NSRange, affinity: NSSelectionAffinity, toEnd: Bool) -> (offset: Int, affinity: NSSelectionAffinity)? {
        guard !isSourceMode, selection.length == 0, let editor, !editor.hasMarkedText(),
              let storage = editor.textStorage, storage.length > 0, storage.length <= MarkdownLiveLayout.maximumLength,
              (0...storage.length).contains(selection.location) else { return nil }
        let source = storage.string as NSString
        let lineRange = source.lineRange(for: NSRange(location: selection.location, length: 0))
        guard let line = currentTableLine(in: source, range: lineRange),
              case .table = line.role, let table = line.table, !table.cells.isEmpty else { return nil }
        let local = selection.location - lineRange.location
        let column = table.cells.firstIndex(where: { local <= NSMaxRange($0.range) }) ?? (table.cells.count - 1)
        let cell = table.cells[column]
        let cellOffset = min(max(0, local - cell.range.location), cell.range.length)
        if let attached = tableAttachmentFit(in: storage, rowRange: lineRange, table: table),
           let boundary = attached.cell.lineBoundary(column: column, offset: cellOffset, affinity: affinity, toEnd: toEnd) {
            return (lineRange.location + cell.range.location + min(boundary.offset, cell.range.length), boundary.affinity)
        }
        return (lineRange.location + (toEnd ? NSMaxRange(cell.range) : cell.range.location), toEnd ? .upstream : .downstream)
    }

    func tableWordStep(from selection: NSRange, forward: Bool) -> Int? {
        guard !isSourceMode, selection.length == 0, let editor, !editor.hasMarkedText(),
              let storage = editor.textStorage, storage.length > 0, storage.length <= MarkdownLiveLayout.maximumLength,
              (0...storage.length).contains(selection.location) else { return nil }
        let source = storage.string as NSString
        let lineRange = source.lineRange(for: NSRange(location: selection.location, length: 0))
        guard let line = currentTableLine(in: source, range: lineRange),
              case .table = line.role, let table = line.table, !table.cells.isEmpty else { return nil }
        let local = selection.location - lineRange.location
        let column = table.cells.firstIndex(where: { local <= NSMaxRange($0.range) }) ?? (table.cells.count - 1)
        let cell = table.cells[column]
        let cellRange = NSRange(location: lineRange.location + cell.range.location, length: cell.range.length)
        let clamped = min(max(selection.location, cellRange.location), NSMaxRange(cellRange))
        if forward {
            if clamped >= NSMaxRange(cellRange) { return NSMaxRange(cellRange) }
            var target = NSMaxRange(cellRange)
            source.enumerateSubstrings(in: NSRange(location: clamped, length: NSMaxRange(cellRange) - clamped),
                                       options: [.byWords, .substringNotRequired]) { _, wordRange, _, stop in
                target = NSMaxRange(wordRange) > clamped ? NSMaxRange(wordRange) : target
                stop.pointee = true
            }
            return editingOffset(target, forward: true)
        } else {
            if clamped <= cellRange.location { return cellRange.location }
            var target = cellRange.location
            source.enumerateSubstrings(in: NSRange(location: cellRange.location, length: clamped - cellRange.location),
                                       options: [.byWords, .reverse, .substringNotRequired]) { _, wordRange, _, stop in
                target = wordRange.location < clamped ? wordRange.location : target
                stop.pointee = true
            }
            return editingOffset(target, forward: false)
        }
    }

    func isInsideTableCell(_ selection: NSRange) -> Bool {
        guard !isSourceMode, let editor, !editor.hasMarkedText(),
              let storage = editor.textStorage, selection.location != NSNotFound,
              NSMaxRange(selection) <= storage.length, storage.length <= MarkdownLiveLayout.maximumLength else { return false }
        let source = storage.string as NSString
        let lineRange = source.lineRange(for: NSRange(location: selection.location, length: 0))
        guard NSMaxRange(selection) <= NSMaxRange(lineRange),
              let line = currentTableLine(in: source, range: lineRange),
              case .table = line.role, let table = line.table else { return false }
        let localStart = selection.location - lineRange.location
        let localEnd = NSMaxRange(selection) - lineRange.location
        return table.cells.contains { $0.range.location <= localStart && localEnd <= NSMaxRange($0.range) }
    }

    func escapeTablePipeIfNeeded(at selection: NSRange) -> Bool {
        guard selection.length == 0, isInsideTableCell(selection),
              let source = editor?.textStorage?.mutableString else { return false }
        let lineRange = source.lineRange(for: NSRange(location: selection.location, length: 0))
        let local = selection.location - lineRange.location
        if local > 0, source.character(at: selection.location - 1) == 92 {
            var slashes = 0
            var idx = selection.location - 1
            while idx >= lineRange.location && source.character(at: idx) == 92 {
                slashes += 1
                idx -= 1
            }
            if slashes % 2 == 1 { return false }
        }
        return true
    }

    enum TableCompoundDeletion {
        case wordBackward, toBeginningOfLine, toEndOfLine
    }

    func isInsideCodeOrMath(at offset: Int) -> Bool {
        guard !isSourceMode, let storage = editor?.textStorage,
              (0...storage.length).contains(offset), storage.length <= MarkdownLiveLayout.maximumLength else { return false }
        let source = storage.string as NSString
        let lineRange = source.lineRange(for: NSRange(location: min(offset, max(0, source.length - 1)), length: 0))
        guard let line = layout.lines[lineRange.location] else { return false }
        if line.role == .code || line.role == .fence || line.mathBlock != nil { return true }
        let local = offset - lineRange.location
        if line.inline.contains(where: { $0.intent.contains(.code) && NSLocationInRange(local, $0.range) }) { return true }
        if let extensions = editor?.markdownExtensions {
            let exclusions = MarkdownMath.inlineExclusions(in: line, extensions: extensions)
            if MarkdownMath.inline(in: line, extensions: extensions, excluding: exclusions)
                .contains(where: { NSLocationInRange(local, $0.range) }) {
                return true
            }
        }
        return false
    }

    func proseCompoundDeletion(from selection: NSRange, kind: TableCompoundDeletion) -> MarkdownEdit? {
        guard !isSourceMode, selection.length == 0, let editor, !editor.hasMarkedText(),
              let storage = editor.textStorage, storage.length > 0, storage.length <= MarkdownLiveLayout.maximumLength,
              (0...storage.length).contains(selection.location) else { return nil }
        let source = storage.string as NSString
        let lineRange = source.lineRange(for: NSRange(location: selection.location, length: 0))
        var contentEnd = lineRange.location
        source.getLineStart(nil, end: nil, contentsEnd: &contentEnd, for: NSRange(location: selection.location, length: 0))
        let target: Int
        switch kind {
        case .wordBackward:
            guard selection.location > lineRange.location else { return nil }
            var wordStart = lineRange.location
            source.enumerateSubstrings(in: NSRange(location: lineRange.location, length: selection.location - lineRange.location),
                                       options: [.byWords, .reverse, .substringNotRequired]) { _, wordRange, _, stop in
                wordStart = wordRange.location
                stop.pointee = true
            }
            target = editingOffset(wordStart, forward: false)
        case .toBeginningOfLine:
            target = editingOffset(lineRange.location, forward: true, insertion: true)
        case .toEndOfLine:
            target = editingOffset(contentEnd, forward: true)
        }
        let low = min(selection.location, target)
        let high = max(selection.location, target)
        guard high > low else { return nil }
        let snappedLow = editingOffset(low, forward: false)
        let snappedHigh = editingOffset(high, forward: true)
        let removed = NSRange(location: snappedLow, length: snappedHigh - snappedLow)
        return MarkdownEdit(range: removed, replacement: "", selection: NSRange(location: snappedLow, length: 0))
    }

    func tableCompoundDeletion(from selection: NSRange, affinity: NSSelectionAffinity, kind: TableCompoundDeletion) -> MarkdownEdit? {
        guard selection.length == 0, isInsideTableCell(selection),
              let editor, let storage = editor.textStorage else { return nil }
        let source = storage.mutableString
        let lineRange = source.lineRange(for: NSRange(location: selection.location, length: 0))
        guard let table = currentTableRow(in: source, range: lineRange),
              let cell = table.cells.first(where: {
                  let local = selection.location - lineRange.location
                  return $0.range.location <= local && local <= NSMaxRange($0.range)
              }) else { return nil }
        let cellStart = lineRange.location + cell.range.location
        let cellEnd = cellStart + cell.range.length
        let target: Int
        switch kind {
        case .wordBackward:
            target = tableWordStep(from: selection, forward: false) ?? cellStart
        case .toBeginningOfLine:
            target = tableLineBoundary(from: selection, affinity: affinity, toEnd: false)?.offset ?? cellStart
        case .toEndOfLine:
            target = tableLineBoundary(from: selection, affinity: affinity, toEnd: true)?.offset ?? cellEnd
        }
        let low = max(cellStart, min(selection.location, target))
        let high = min(cellEnd, max(selection.location, target))
        let removed = NSRange(location: low, length: high - low)
        return MarkdownEdit(range: removed, replacement: "", selection: NSRange(location: low, length: 0))
    }

    func horizontalTableStep(from selection: NSRange, forward: Bool) -> Int? {
        guard !isSourceMode, selection.length == 0, let editor, !editor.hasMarkedText(),
              let storage = editor.textStorage, storage.length > 0, storage.length <= MarkdownLiveLayout.maximumLength,
              (0...storage.length).contains(selection.location) else { return nil }
        let source = storage.string as NSString
        let offset = selection.location
        let lineRange = source.lineRange(for: NSRange(location: offset, length: 0))
        guard let line = currentTableLine(in: source, range: lineRange),
              case .table = line.role, let table = line.table, !table.cells.isEmpty else { return nil }

        let local = offset - lineRange.location
        let hiddenRanges: [NSRange]
        if let projected = projection(in: storage, range: lineRange)?.text, projected.length > 0,
           let attachment = projected.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment,
           let wrappedRow = MarkdownWrappedTableRow.cell(for: attachment) {
            hiddenRanges = table.cells.enumerated().flatMap { column, cell in
                wrappedRow.hiddenRanges(column: column).map {
                    NSRange(location: cell.range.location + $0.location, length: $0.length)
                }
            }
        } else {
            let isWrapped = tableLayout(for: table.columns).fit != nil
            hiddenRanges = isWrapped ? [] : (projection(in: storage, range: lineRange)?.hiddenRanges ?? [])
        }

        func inlineHiddenRanges(in cell: MarkdownTableRow.Cell) -> [NSRange] {
            hiddenRanges.filter { $0.location >= cell.range.location && NSMaxRange($0) <= NSMaxRange(cell.range) }
        }

        func enterLine(_ targetRange: NSRange, fromStart: Bool) -> Int {
            var range = targetRange
            if let targetLine = currentTableLine(in: source, range: range), targetLine.role == .tableDivider {
                if fromStart, NSMaxRange(range) < source.length {
                    range = source.lineRange(for: NSRange(location: NSMaxRange(range), length: 0))
                } else if !fromStart, range.location > 0 {
                    range = source.lineRange(for: NSRange(location: range.location - 1, length: 0))
                }
            }
            if let targetLine = currentTableLine(in: source, range: range),
               case .table = targetLine.role, let targetTable = targetLine.table, !targetTable.cells.isEmpty {
                let cell = fromStart ? targetTable.cells[0] : targetTable.cells[targetTable.cells.count - 1]
                return range.location + (fromStart ? cell.range.location : NSMaxRange(cell.range))
            }
            return fromStart ? range.location : NSMaxRange(range) - (range.length > 0 && source.character(at: NSMaxRange(range) - 1) == 10 ? 1 : 0)
        }

        guard let column = table.cells.firstIndex(where: { $0.range.location <= local && local <= NSMaxRange($0.range) }) else {
            if local < table.cells[0].range.location {
                if forward { return lineRange.location + table.cells[0].range.location }
                guard lineRange.location > 0 else { return offset }
                return enterLine(source.lineRange(for: NSRange(location: lineRange.location - 1, length: 0)), fromStart: false)
            } else {
                if !forward { return lineRange.location + NSMaxRange(table.cells[table.cells.count - 1].range) }
                guard NSMaxRange(lineRange) < source.length else { return offset }
                return enterLine(source.lineRange(for: NSRange(location: NSMaxRange(lineRange), length: 0)), fromStart: true)
            }
        }

        let cell = table.cells[column]
        if forward {
            if local < NSMaxRange(cell.range) {
                let character = source.rangeOfComposedCharacterSequence(at: lineRange.location + local)
                var nextLocal = min(NSMaxRange(cell.range), NSMaxRange(character) - lineRange.location)
                for hidden in inlineHiddenRanges(in: cell) where NSLocationInRange(nextLocal, hidden) {
                    nextLocal = min(NSMaxRange(cell.range), NSMaxRange(hidden))
                }
                return lineRange.location + nextLocal
            }
            if column + 1 < table.cells.count {
                return lineRange.location + table.cells[column + 1].range.location
            }
            guard NSMaxRange(lineRange) < source.length else { return offset }
            return enterLine(source.lineRange(for: NSRange(location: NSMaxRange(lineRange), length: 0)), fromStart: true)
        } else {
            if local > cell.range.location {
                let character = source.rangeOfComposedCharacterSequence(at: lineRange.location + local - 1)
                var prevLocal = max(cell.range.location, character.location - lineRange.location)
                for hidden in inlineHiddenRanges(in: cell).reversed() where prevLocal > hidden.location && prevLocal <= NSMaxRange(hidden) {
                    prevLocal = max(cell.range.location, hidden.location)
                }
                return lineRange.location + prevLocal
            }
            if column > 0 {
                return lineRange.location + NSMaxRange(table.cells[column - 1].range)
            }
            guard lineRange.location > 0 else { return offset }
            return enterLine(source.lineRange(for: NSRange(location: lineRange.location - 1, length: 0)), fromStart: false)
        }
    }

    func editingOffset(_ offset: Int, forward: Bool, insertion: Bool = false) -> Int {
        guard !isSourceMode, let storage = editor?.textStorage,
              storage.length > 0, storage.length <= MarkdownLiveLayout.maximumLength,
              (0...storage.length).contains(offset) else { return offset }
        let source = storage.string as NSString
        let neighbor = forward ? offset : max(0, offset - 1)
        let range = source.lineRange(for: NSRange(location: min(neighbor, source.length), length: 0))
        let local = offset - range.location
        if let line = currentTableLine(in: source, range: range), case .table = line.role,
           let table = line.table, !table.cells.isEmpty {
            if insertion, table.cells.contains(where: { $0.range.location...NSMaxRange($0.range) ~= local }) { return offset }
            if !insertion {
                if forward, local <= table.cells[0].range.location {
                    return range.location + table.cells[0].range.location
                }
                if !forward, local >= NSMaxRange(table.cells[table.cells.count - 1].range) {
                    return range.location + NSMaxRange(table.cells[table.cells.count - 1].range)
                }
            }
        }
        guard let projected = projection(in: storage, range: range) else { return offset }
        var position = local
        if insertion, local == 0 {
            for hidden in projected.hiddenRanges where hidden.location == position {
                position = NSMaxRange(hidden)
            }
        } else if insertion {
            let projectedText = projected.text.string as NSString
            if let hidden = projected.hiddenRanges.first(where: {
                (position > $0.location && position < NSMaxRange($0)) ||
                    (position == $0.location && $0.location > 0 && projectedText.character(at: $0.location - 1) == 0x2028)
            }) {
                position = NSMaxRange(hidden)
            }
        } else if forward {
            for hidden in projected.hiddenRanges where NSLocationInRange(position, hidden) {
                position = NSMaxRange(hidden)
            }
        } else {
            for hidden in projected.hiddenRanges.reversed() where position > hidden.location && position <= NSMaxRange(hidden) {
                position = hidden.location
            }
        }
        return range.location + position
    }

    func tableDeletion(from selection: NSRange, backward: Bool) -> MarkdownEdit? {
        guard !isSourceMode, let editor, !editor.hasMarkedText(),
              let source = editor.textStorage?.mutableString,
              selection.location != NSNotFound, NSMaxRange(selection) <= source.length else { return nil }
        let line = source.lineRange(for: NSRange(location: selection.location, length: 0))
        guard let table = currentTableRow(in: source, range: line) else { return nil }
        let stay = MarkdownEdit(range: NSRange(location: selection.location, length: 0), replacement: "", selection: selection)
        let local = selection.location - line.location
        guard let cell = table.cells.first(where: {
            $0.range.location <= local && local + selection.length <= NSMaxRange($0.range)
        }) else {
            if selection.length == 0 { return stay }
            // Preserve table delimiters when deleting a selection spanning multiple cells or multiple table rows.
            if NSMaxRange(selection) <= NSMaxRange(line) {
                let selEnd = NSMaxRange(selection) - line.location
                let overlapped = table.cells.filter { $0.range.location < selEnd && NSMaxRange($0.range) > local }
                if !overlapped.isEmpty {
                    let rowText = NSMutableString(string: source.substring(with: line))
                    for c in overlapped.reversed() {
                        let start = max(local, c.range.location)
                        let end = min(selEnd, NSMaxRange(c.range))
                        if end > start {
                            rowText.replaceCharacters(in: NSRange(location: start, length: end - start), with: "")
                        }
                    }
                    let firstCaret = line.location + max(local, overlapped[0].range.location)
                    return MarkdownEdit(range: line, replacement: rowText as String,
                                        selection: NSRange(location: firstCaret, length: 0))
                }
            } else {
                let span = source.lineRange(for: selection)
                var cursor = span.location
                let result = NSMutableString()
                var firstCaret: Int?
                while cursor < NSMaxRange(span) {
                    let rowRange = source.lineRange(for: NSRange(location: cursor, length: 0))
                    defer { cursor = NSMaxRange(rowRange) }
                    let rawRow = source.substring(with: rowRange)
                    guard let rowLine = currentTableLine(in: source, range: rowRange) else {
                        result.append(rawRow)
                        continue
                    }
                    if rowLine.role == .tableDivider {
                        result.append(rawRow)
                        continue
                    }
                    guard let rowTable = rowLine.table else {
                        result.append(rawRow)
                        continue
                    }
                    let rowSelStart = max(0, selection.location - rowRange.location)
                    let rowSelEnd = min(rowRange.length, NSMaxRange(selection) - rowRange.location)
                    let mutableRow = NSMutableString(string: rawRow)
                    for c in rowTable.cells.reversed() {
                        let start = max(rowSelStart, c.range.location)
                        let end = min(rowSelEnd, NSMaxRange(c.range))
                        if end > start {
                            if firstCaret == nil { firstCaret = rowRange.location + start }
                            else { firstCaret = min(firstCaret!, rowRange.location + start) }
                            mutableRow.replaceCharacters(in: NSRange(location: start, length: end - start), with: "")
                        }
                    }
                    result.append(mutableRow as String)
                    if NSMaxRange(rowRange) <= cursor { break }
                }
                if let firstCaret {
                    return MarkdownEdit(range: span, replacement: result as String,
                                        selection: NSRange(location: firstCaret, length: 0))
                }
                return stay
            }
            return nil
        }
        let contents = NSRange(location: line.location + cell.range.location, length: cell.range.length)
        let removed: NSRange
        if selection.length > 0 {
            removed = selection
        } else {
            let position = backward ? local - 1 : local
            guard position >= cell.range.location, position < NSMaxRange(cell.range) else { return stay }
            let character = source.rangeOfComposedCharacterSequence(at: line.location + position)
            removed = NSIntersectionRange(character, contents)
        }
        var caret = removed.location
        if removed == contents {
            // An empty cell's insertion point is after its remaining padding.
            var end = NSMaxRange(removed)
            while end < NSMaxRange(line), [9, 32].contains(source.character(at: end)) {
                end += 1
            }
            caret = end - removed.length
        }
        return MarkdownEdit(range: removed, replacement: "", selection: NSRange(location: caret, length: 0))
    }

    private func currentTableRow(in source: NSString, range: NSRange) -> MarkdownLiveLayout.TableLine? {
        currentTableLine(in: source, range: range)?.table
    }

    private func currentTableLine(in source: NSString, range: NSRange) -> MarkdownLiveLayout.Line? {
        if let previous = previousTableLine(for: range) {
            return pendingTableLine(source.substring(with: range), range: range, previous: previous)
        }
        let line = layout.lines[range.location]
        return line?.range == range ? line : nil
    }

    private func projection(in storage: NSTextStorage, range: NSRange) -> MarkdownLiveParagraph.Projection? {
        guard NSMaxRange(range) <= storage.length else { return nil }
        if appliedRevision == revision, tableProjectionEdits?.isEmpty != false,
           let line = layout.lines[range.location], line.range == range {
            projectionUse += 1
            if let cached = projections[range.location] {
                projections[range.location] = (cached.projection, projectionUse)
                return cached.projection
            }
            let rendered = renderProjection(line, at: range)
            guard active else { return rendered }
            let result = MarkdownLiveParagraph.Projection(text: NSAttributedString(attributedString: rendered.text),
                                                           hiddenRanges: rendered.hiddenRanges)
            if projections.count >= 512,
               let oldest = projections.min(by: { $0.value.use < $1.value.use })?.key {
                projections.removeValue(forKey: oldest)
            }
            projections[range.location] = (result, projectionUse)
            return result
        }
        let raw = storage.mutableString.substring(with: range)
        if let table = pendingTableLine(raw, range: range) {
            if let cached = projections[table.range.location], layout.lines[table.range.location] == table {
                projectionUse += 1
                projections[table.range.location] = (cached.projection, projectionUse)
                return cached.projection
            }
            return renderProjection(table, at: range)
        }
        guard let line = layout.lines[range.location], line.range == range, raw.utf16.elementsEqual(line.raw.utf16)
        else { return nil }
        projectionUse += 1
        if let cached = projections[range.location] {
            projections[range.location] = (cached.projection, projectionUse)
            return cached.projection
        }
        let rendered = renderProjection(line, at: range)
        guard active else { return rendered }
        // NSTextParagraph copies its input. Cache immutable text so that copy can share storage.
        let result = MarkdownLiveParagraph.Projection(text: NSAttributedString(attributedString: rendered.text),
                                                       hiddenRanges: rendered.hiddenRanges)
        if projections.count >= 512,
           let oldest = projections.min(by: { $0.value.use < $1.value.use })?.key {
            projections.removeValue(forKey: oldest)
        }
        projections[range.location] = (result, projectionUse)
        return result
    }

    private func tableLayout(for columns: [MarkdownLiveLayout.TableColumn]) -> MarkdownTableGeometry.RowLayout {
        let size = editor?.editorFontSize ?? CGFloat(AppPreferences.editorFontSize)
        let width = editor?.tableFitWidth
        if size != tableLayoutSize || width != tableLayoutWidth {
            tableLayouts.removeAll(keepingCapacity: true)
            tableLayoutSize = size
            tableLayoutWidth = width
        }
        if let layout = tableLayouts[columns] { return layout }
        let layout = MarkdownTableGeometry.RowLayout(columns: columns, size: size, availableWidth: width, fillsWidth: true)
        if tableLayouts.count >= 16 { tableLayouts.removeAll(keepingCapacity: true) }
        tableLayouts[columns] = layout
        return layout
    }

    private func renderProjection(_ line: MarkdownLiveLayout.Line, at range: NSRange) -> MarkdownLiveParagraph.Projection {
        mathProjection(for: line) ?? diagramProjection(for: line) ??
            MarkdownLiveParagraph.project(line, size: editor?.editorFontSize ?? CGFloat(AppPreferences.editorFontSize),
                theme: editor?.editorTheme ?? .native,
                tableLayout: line.table.map { tableLayout(for: $0.columns) }, showFence: isEditing(line),
                extensions: editor?.markdownExtensions ?? MarkdownExtensions(), image: { self.imageAttachment(for: $0, in: range) },
                math: { span, size in self.inlineMathAttachment(span, fontSize: size, lineStart: range.location) })
    }

    private func mathProjection(for line: MarkdownLiveLayout.Line) -> MarkdownLiveParagraph.Projection? {
        guard let editor, let block = line.mathBlock, block.isEnabled(editor.markdownExtensions) else { return nil }
        let editing = editingMath?.location == block.range.location && mathEditingIsBlock
        let size = editor.editorFontSize
        let opening = line.range.location == block.range.location
        if block.isEmpty || (editing && block.isMultiline) {
            if NSLocationInRange(line.range.location, block.contentRange) {
                return MarkdownMath.sourceProjection(line, size: size, color: editor.editorTheme.text)
            }
            let placeholder = opening && block.isEmpty ? MarkdownMath.emptyAttachment(size: size, theme: editor.editorTheme) : nil
            return MarkdownMath.blockProjection(line, block: block, attachment: placeholder)
        }
        if !editing, let geometry = mathGeometry(block.formula, offset: block.range.location) {
            let attachment = opening ? makeMathAttachment(geometry, size: size, display: true) : nil
            if !opening || attachment != nil {
                return MarkdownMath.blockProjection(line, block: block, attachment: attachment)
            }
        }
        return MarkdownMath.sourceProjection(line, size: size, color: editor.editorTheme.text)
    }

    private func inlineMathAttachment(_ span: MarkdownMath.Span, fontSize: CGFloat, lineStart: Int) -> NSTextAttachment? {
        guard editingMath?.location != lineStart + span.range.location,
              let formula = mathGeometry(span.formula, offset: lineStart + span.range.location) else { return nil }
        return makeMathAttachment(formula, size: fontSize, display: false)
    }

    private func makeMathAttachment(_ geometry: RenderedMath, size: CGFloat, display: Bool) -> NSTextAttachment? {
        guard let editor else { return nil }
        let color = editor.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ?
            NSColor(white: 0.94, alpha: 1) : NSColor(white: 0.12, alpha: 1)
        return geometry.attachment(size: size, maximumWidth: editor.availableContentWidth, color: color, display: display)
    }

    private func mathGeometry(_ formula: MathFormula, offset: Int) -> RenderedMath? {
        if equationDocument != nil { return appliedRevision == revision ? equationResults?[offset] : nil }
        return renderedFormula(formula, offset: offset)
    }

    private func resourceRange(at offset: Int) -> NSRange? {
        guard let storage = editor?.textStorage, offset >= 0, offset < storage.length else { return nil }
        let lineRange = storage.mutableString.lineRange(for: NSRange(location: offset, length: 0))
        return layout.lines[lineRange.location]?.mathBlock?.range ?? lineRange
    }

    private func resourceUsage(_ existing: ResourceUsage?, adding range: NSRange?) -> ResourceUsage {
        var usage = existing ?? ResourceUsage(revision: revision, ranges: [])
        if let range { usage.ranges.insert(range) }
        return usage
    }

    private func renderedFormula(_ formula: MathFormula, offset: Int) -> RenderedMath? {
        let engine = MathRenderEngine.shared
        if let entry = engine.cachedFormula(formula) {
            if case .rendered(let geometry) = entry { return geometry }
            return nil
        }
        guard active else { return nil }
        let range = resourceRange(at: offset)
        if let usage = pendingMath[formula]?.usage {
            pendingMath[formula]?.usage = resourceUsage(usage, adding: range)
            return nil
        }
        guard pendingMath.count < 24 else {
            mathRetry = resourceUsage(mathRetry, adding: range)
            return nil
        }
        let id = UUID()
        let task = engine.request([formula]) { [weak self] _ in
            guard let self, let current = self.pendingMath[formula], current.id == id else { return }
            self.pendingMath.removeValue(forKey: formula)
            if case .rendered? = engine.cachedFormula(formula) { self.scheduleResourceRefresh(for: current.usage) }
            if let retry = self.mathRetry {
                self.mathRetry = nil
                self.scheduleResourceRefresh(for: retry)
            }
        }
        pendingMath[formula] = PendingFormula(id: id, task: task, usage: resourceUsage(nil, adding: range))
        return nil
    }

    func mermaidPreview(at opening: Int) -> NSImage? {
        guard hasDiagrams, let diagram = layout.lines[opening]?.diagram, diagram.opening == opening else { return nil }
        return mermaidPreview(for: diagram)
    }

    private func mermaidPreview(for diagram: MarkdownLiveLayout.Diagram) -> NSImage? {
        let cached = diagram.source.flatMap(MermaidPreview.shared.cachedImage(for:))
        if editingMermaidOpening == diagram.opening {
            if let cached { editingMermaidPreview = cached }
            return editingMermaidPreview
        }
        return cached
    }

    private func scheduleMermaidPreview(for source: String?, opening: Int) {
        guard editor?.hasMarkedText() == false, requestedMermaidSource != source else { return }
        requestedMermaidSource = source
        pendingMermaidRender?.cancel()
        pendingMermaidRender = nil
        guard let source, MermaidPreview.shared.cachedImage(for: source) == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.editingMermaidOpening == opening,
                  self.layout.lines[opening]?.diagram?.source == source else { return }
            if self.editor?.hasMarkedText() != false {
                self.requestedMermaidSource = nil
                return
            }
            MermaidPreview.shared.requestImage(for: source, owner: self) { [weak self] in
                self?.refreshDiagram(source)
            }
        }
        pendingMermaidRender = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(180), execute: work)
    }

    private func refreshDiagram(_ source: String) {
        guard active, !isSourceMode else { return }
        if editor?.hasMarkedText() == true {
            deferredResourceRefresh = true
            return
        }
        let ranges = layout.lines.values.compactMap { line -> NSRange? in
            guard let diagram = line.diagram, line.range.location == diagram.opening, diagram.source == source else { return nil }
            return diagram.range
        }
        scheduleResourceRefresh(in: appliedRevision == revision ? ranges : nil)
    }

    nonisolated static let collapsedDiagramLine = NSAttributedString.Key("iDraftReed.collapsedDiagramLine")

    private func diagramProjection(for line: MarkdownLiveLayout.Line) -> MarkdownLiveParagraph.Projection? {
        guard hasDiagrams, let diagram = line.diagram, let editor else { return nil }
        let editing = isEditing(line)
        let isOpening = line.range.location == diagram.opening
        if editing, case .body? = line.codePart { return nil }
        let renderer = MermaidPreview.shared
        if active, isOpening, let source = diagram.source, renderer.cachedImage(for: source) == nil {
            if editing { scheduleMermaidPreview(for: source, opening: diagram.opening) }
            else { renderer.requestImage(for: source, owner: self) { [weak self] in self?.refreshDiagram(source) } }
        }
        guard let image = mermaidPreview(for: diagram) else { return nil }
        let lineEnd = (line.raw as NSString).substring(from: line.contentLength)
        let visibleLength = isOpening ? 1 : 0
        let visible = isOpening ? "\u{fffc}" : ""
        let hidden = NSRange(location: visibleLength, length: line.contentLength - visibleLength)
        let text = NSMutableAttributedString(
            string: visible + String(repeating: "\u{2060}", count: hidden.length) + lineEnd,
            attributes: [.font: NSFont.systemFont(ofSize: 1)]
        )
        let style = NSMutableParagraphStyle()
        if isOpening {
            let scale = min(1, editor.availableContentWidth / image.size.width, 660 / image.size.height)
            let sized = NSImage(size: NSSize(width: image.size.width * scale, height: image.size.height * scale))
            for rep in image.representations { sized.addRepresentation(rep) }
            sized.cacheMode = .always
            let attachment = MermaidDiagramAttachment(image: sized)
            text.addAttribute(.attachment, value: attachment, range: NSRange(location: 0, length: 1))
            style.paragraphSpacingBefore = 8
            style.paragraphSpacing = 8
        } else {
            style.maximumLineHeight = 1
            style.minimumLineHeight = 1
            text.addAttribute(Self.collapsedDiagramLine, value: true, range: NSRange(location: 0, length: text.length))
        }
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        return .init(text: text, hiddenRanges: hidden.length == 0 ? [] : [hidden])
    }

    private func imageAttachment(for url: URL, in range: NSRange) -> NSTextAttachment? {
        guard active, AppPreferences.showsLocalImages,
              let file = MarkdownImagePreview.localFile(for: url, document: editor?.documentURL) else { return nil }
        let result = MarkdownImagePreview.shared.attachment(for: file, owner: self) { [weak self] loaded in
            guard let self, let usage = self.pendingImages.removeValue(forKey: file), loaded else { return }
            self.scheduleResourceRefresh(for: usage)
        }
        switch result {
        case .loaded(let attachment):
            return attachment
        case .pending:
            pendingImages[file] = resourceUsage(pendingImages[file], adding: range)
        case .busy:
            imageRetry = resourceUsage(imageRetry, adding: range)
            MarkdownImagePreview.shared.notifyWhenCapacityAvailable(owner: self) { [weak self] in
                guard let self, let retry = self.imageRetry else { return }
                self.imageRetry = nil
                self.scheduleResourceRefresh(for: retry)
            }
        case .missing:
            break
        }
        return nil
    }

    private func scheduleResourceRefresh(for usage: ResourceUsage) {
        let current = usage.revision == revision && appliedRevision == revision
        scheduleResourceRefresh(in: current && !usage.ranges.isEmpty ? Array(usage.ranges) : nil)
    }

    private func scheduleResourceRefresh(in ranges: [NSRange]? = nil) {
        if let ranges { resourceRanges?.append(contentsOf: ranges) } else { resourceRanges = nil }
        guard !resourceRefreshScheduled else { return }
        resourceRefreshScheduled = true
        let scheduledRevision = revision
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resourceRefreshScheduled = false
            let ranges = self.resourceRanges
            self.resourceRanges = []
            guard !self.isSourceMode else { return }
            if !self.active || self.editor?.hasMarkedText() == true {
                self.deferredResourceRefresh = true
            } else if scheduledRevision == self.revision, let ranges {
                self.refreshProjectedParagraphs(in: ranges)
            } else {
                self.refreshProjectedParagraphs()
            }
        }
    }

    private func pendingTableLine(_ raw: String, range: NSRange) -> MarkdownLiveLayout.Line? {
        guard let previous = previousTableLine(for: range) else { return nil }
        return pendingTableLine(raw, range: range, previous: previous)
    }

    private func pendingTableLine(_ raw: String, range: NSRange, previous: MarkdownLiveLayout.Line) -> MarkdownLiveLayout.Line? {
        guard let table = previous.table else { return nil }
        if previous.raw.utf16.elementsEqual(raw.utf16) { return previous }
        guard case .table(let header) = previous.role, range.length <= 16_384,
              var row = MarkdownLiveLayout(raw).lines[0], row.role == .body else { return nil }
        let text = (raw as NSString).substring(to: row.contentLength)
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty,
              let parsed = MarkdownTableRow(text, allowSingleCell: !header),
              !header || parsed.cells.count == table.columns.count else { return nil }
        row.role = previous.role
        row.table = MarkdownLiveLayout.TableLine(columns: table.columns, cells: Array(parsed.cells.prefix(table.columns.count)))
        return row
    }

    private func projectionLine(_ substring: String, range: NSRange) -> MarkdownLiveLayout.Line? {
        if let table = pendingTableLine(substring, range: range) { return table }
        if let line = layout.lines[range.location], line.range == range, line.raw.utf16.elementsEqual(substring.utf16) {
            return line
        }
        // Keep newly edited text styled while the document-wide background parse catches up.
        guard range.length <= 16_384,
              var local = MarkdownLiveLayout(substring, documentLanguage: documentLanguage).lines[0] else { return nil }
        if let previous = layout.lines[range.location] {
            if previous.role == .code {
                local.role = .code
                local.codePart = previous.codePart
                local.diagram = previous.diagram
                local.codeTokens = []
            } else if local.role == .body, case .heading = previous.role,
                      let underline = layout.lines[NSMaxRange(previous.range)], underline.role == .setext,
                      let source = editor?.textStorage?.mutableString,
                      !substring.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let next = NSRange(location: NSMaxRange(range), length: 0)
                if next.location < source.length,
                   source.substring(with: source.lineRange(for: next)) == underline.raw {
                    // The local parse sees only the edited line. Keep its height while the unchanged underline is still present.
                    local.role = previous.role
                }
            }
        }
        return local
    }

    private func apply(_ layout: MarkdownLiveLayout, invalidating changed: [NSRange]) {
        let previous = self.layout
        let previousEquations = equationDocument
        self.layout = layout
        appliedRevision = revision
        commandLayout = nil
        tableProjectionEdits = []
        defer { editor?.updateTableCaretAppearance() }
        if let opening = editingMermaidOpening {
            scheduleMermaidPreview(for: layout.lines[opening]?.diagram?.source, opening: opening)
        }
        updateEquationDocument()
        editor?.onOutlineChanged?()
        editor?.updateMarkdownHoverTracking()
        editor?.scheduleMermaidSelectionUpdate()
        let rewrap = editor?.updateLayoutWidth(refreshProjection: false) == true
        if rewrap || previousEquations != equationDocument || deferredResourceRefresh {
            deferredResourceRefresh = false
            refreshProjectedParagraphs()
            return
        }
        projections = projections.filter { offset, _ in
            guard let old = previous.lines[offset], let new = layout.lines[offset] else { return false }
            return old == new && old.raw.utf16.elementsEqual(new.raw.utf16)
        }
        invalidateParagraphs(changed)
        editor?.needsDisplay = true
    }
}

private final class MarkdownTableLayoutFragment: NSTextLayoutFragment {
    private let table: MarkdownLiveParagraph.TableDecoration
    private weak var editor: MarkdownTextView?

    init(paragraph: NSTextParagraph, table: MarkdownLiveParagraph.TableDecoration, editor: MarkdownTextView) {
        self.table = table
        self.editor = editor
        super.init(textElement: paragraph, range: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Markdown table fragments are created from a paragraph.") }

    private var borderBounds: CGRect {
        let frame = layoutFragmentFrame
        let inset = textLayoutManager?.textContainer?.lineFragmentPadding ?? 0
        return CGRect(x: inset - frame.minX, y: 0, width: table.edges.last ?? 0, height: frame.height)
    }

    override var renderingSurfaceBounds: CGRect {
        super.renderingSurfaceBounds.union(borderBounds.insetBy(dx: -1, dy: -1))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        if let editor, !borderBounds.isEmpty {
            let bounds = borderBounds.offsetBy(dx: point.x, dy: point.y)
            let scale = editor.window?.backingScaleFactor ?? 1
            let thickness = 1 / scale
            func snap(_ coordinate: CGFloat) -> CGFloat { floor(coordinate * scale) / scale + thickness / 2 }
            let top = snap(bounds.minY)
            let bottom = snap(bounds.maxY)
            let left = snap(bounds.minX)
            let right = snap(bounds.maxX)
            context.saveGState()
            if table.headerFill {
                context.setFillColor(editor.editorTheme.tableHeaderCGColor)
                context.fill(CGRect(x: left, y: top, width: right - left, height: bottom - top))
            }
            context.setStrokeColor(editor.editorTheme.tableBorderCGColor)
            context.setLineWidth(thickness)
            let grid = CGMutablePath()
            for edge in table.edges {
                let x = snap(bounds.minX + edge)
                grid.move(to: CGPoint(x: x, y: top))
                grid.addLine(to: CGPoint(x: x, y: bottom))
            }
            let y = table.isHeader ? top : bottom
            grid.move(to: CGPoint(x: left, y: y))
            grid.addLine(to: CGPoint(x: right, y: y))
            context.addPath(grid)
            context.strokePath()
            context.restoreGState()
        }
        super.draw(at: point, in: context)
    }
}

private final class CollapsedDiagramFragment: NSTextLayoutFragment {
    // The projected paragraph consists of word joiners and its original line ending.
    override var renderingSurfaceBounds: CGRect { .zero }
    override func draw(at point: CGPoint, in context: CGContext) {}
}
