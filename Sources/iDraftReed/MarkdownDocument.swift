import AppKit
import NaturalLanguage

@objc(MarkdownDocument)
final class MarkdownDocument: NSDocument, NSTextViewDelegate {
    private var source = MarkdownFile(lineEnding: AppPreferences.newDocumentLineEnding)
    private weak var editor: (any WorkspaceEditor)?
    private lazy var useEngine = EngineEditor.enabled
    private var sidebar: DocumentSidebar?
    private var sidebarItem: NSSplitViewItem? { presentation?.navigationItem }
    private var sidebarVisibility: NSKeyValueObservation?
    private var folder: URL? {
        didSet { workspace?.updateTitle(for: self) }
    }
    weak var workspace: DocumentWorkspace?
    private weak var presentation: WorkspaceEditorSplit?
    private var editorScroll: NSScrollView?
    private var suspendedScrollOrigin: NSPoint?
    private var sidebarGeometry: (collapsed: Bool, width: CGFloat)?
    private var needsPresentationConfiguration = false
    private var suspendedTab = false
    private var editorPreferencesPending = false
    private var coldTab: ColdTabState?
    private var preparedInitialLayout: MarkdownLiveLayout?
    private var preparedDiagrams: [Data: EngineDiagramCache.Preview] = [:]
    private var initialSidebarMode: DocumentSidebar.Mode?
    private weak var initialDocumentList: DocumentSidebar?
    private var initialSidebarWidth: CGFloat?
    private var initialFileTree: (FolderBrowser.NavigationState, URL)?
    private var closing = false
    private var diskBaseline: Data?
    private var diskBaselineMeta: (mtime: Date?, size: Int?)?
    private var hasPendingExternalChange = false
    private var promptingExternalChange = false
    private weak var lineEndingNotice: NSTextField?
    private weak var wordCountLabel: NSTextField?
    private var wordCountTask: Task<Void, Never>?
    private var cachedWordCount: Int?

    private struct ColdTabState {
        var layout: MarkdownLiveLayout?
        let selection: [NSValue]
        let affinity: NSSelectionAffinity
        let magnification: CGFloat
        let sidebarMode: DocumentSidebar.Mode
        let fileTree: FolderBrowser.NavigationState?
    }

    private var navigationRoot: URL? {
        folder ?? fileURL?.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
    }

    var sessionFolder: URL? { folder }

    var committedText: String { source.text }

    var isBlankDropTarget: Bool {
        fileURL == nil && navigationRoot == nil && !isDocumentEdited && source.text.isEmpty &&
            editor?.string.isEmpty != false && !hasWorkspaceComposition
    }

    override var fileURL: URL? {
        didSet {
            let previous = oldValue
            DispatchQueue.main.async { [weak self] in
                if let self, previous != self.fileURL, previous != nil {
                    for url in [previous, self.fileURL].compactMap({ $0 }) {
                        DirectoryIndex.shared.invalidate(url.deletingLastPathComponent())
                    }
                }
                self?.editor?.documentURL = self?.fileURL
                self?.updateSidebarRoot()
                if let self { self.workspace?.updateTitle(for: self) }
            }
        }
    }

    override nonisolated class var autosavesInPlace: Bool { true }
    override nonisolated class var preservesVersions: Bool { false }
    override class var autosavesDrafts: Bool { false }

    override nonisolated func fileNameExtension(forType typeName: String, saveOperation: NSDocument.SaveOperationType) -> String? {
        if saveOperation == .saveOperation || saveOperation == .saveAsOperation {
            let savedExtension = fileURL?.pathExtension
            if let savedExtension, !savedExtension.isEmpty { return savedExtension }
            return AppPreferences.newFileExtension
        }
        return super.fileNameExtension(forType: typeName, saveOperation: saveOperation)
    }

    func saveBeforeSidebarSwitch(completion: @escaping (Error?) -> Void) {
        guard AppPreferences.savesBeforeSwitching, fileURL != nil, isDocumentEdited,
              editor?.hasMarkedText() != true else { completion(nil); return }
        syncEditor()
        autosave(withImplicitCancellability: false, completionHandler: completion)
    }

    func finishEditingBeforeOpen() {
        (editor as? MarkdownTextView)?.breakUndoCoalescing()
        syncEditor()
    }

    func discardChangesBeforeClosing() {
        undoManager?.removeAllActions()
        updateChangeCount(.changeCleared)
    }

    func discardUnsavedChanges() throws {
        let type = fileType ?? "Markdown"
        if let fileURL {
            try revert(toContentsOf: fileURL, ofType: type)
        } else {
            try read(from: Data(), ofType: type)
            undoManager?.removeAllActions()
            updateChangeCount(.changeCleared)
        }
    }

    override func read(from data: Data, ofType typeName: String) throws {
        source = try MarkdownFile(data: data)
        recordDiskBaseline(data: data, for: fileURL)
        cachedWordCount = nil
        preparedInitialLayout = nil
        preparedDiagrams.removeAll()
        coldTab?.layout = nil
        if editor != nil {
            let reload: @MainActor () -> Void = { [weak self] in
                guard let self, let editor = self.editor else { return }
                editor.string = self.source.text
                self.undoManager?.removeAllActions()
                editor.refreshLiveMarkdown(source: self.source.text)
                DispatchQueue.main.async { [weak self] in self?.sidebar?.sourceChanged() }
            }
            if Thread.isMainThread { MainActor.assumeIsolated { reload() } }
            else { DispatchQueue.main.async(execute: reload) }
        }
        refreshLineEndingNotice()
        updateWordCount()
    }

    override func writeSafely(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType) throws {
        let isNew = !FileManager.default.fileExists(atPath: url.path)
        try super.writeSafely(to: url, ofType: typeName, for: saveOperation)
        if let written = try? Data(contentsOf: url) {
            if Thread.isMainThread {
                recordDiskBaseline(data: written, for: url)
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.recordDiskBaseline(data: written, for: url)
                }
            }
        }
        if isNew { DirectoryIndex.shared.invalidate(url.deletingLastPathComponent()) }
    }

    override nonisolated func presentedItemDidChange() {
        Task { @MainActor [weak self] in
            self?.checkForExternalModificationIfNeeded()
        }
    }

    private func recordDiskBaseline(data: Data, for url: URL?) {
        diskBaseline = data
        if let url {
            var copy = url
            copy.removeAllCachedResourceValues()
            let values = try? copy.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            diskBaselineMeta = (values?.contentModificationDate, values?.fileSize)
        } else {
            diskBaselineMeta = nil
        }
        hasPendingExternalChange = false
    }

    func checkForExternalModificationIfNeeded() {
        guard !closing, !promptingExternalChange, let url = fileURL,
              FileManager.default.fileExists(atPath: url.path) else { return }
        if !hasPendingExternalChange, let meta = diskBaselineMeta {
            var copy = url
            copy.removeAllCachedResourceValues()
            let values = try? copy.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            if values?.contentModificationDate == meta.mtime && values?.fileSize == meta.size {
                return
            }
        }
        guard let diskData = try? Data(contentsOf: url) else { return }
        if diskData == diskBaseline {
            recordDiskBaseline(data: diskData, for: url)
            return
        }
        hasPendingExternalChange = true
        guard let workspace, workspace.selected === self, !suspendedTab,
              workspace.host.isVisible, workspace.host.attachedSheet == nil else {
            return
        }
        promptExternalModification(diskData: diskData, url: url)
    }

    private func promptExternalModification(diskData: Data, url: URL) {
        guard let host = workspace?.host, !promptingExternalChange else { return }
        promptingExternalChange = true
        let alert = NSAlert()
        alert.messageText = L10n.format("“%@” has been modified on disk.", displayName)
        alert.informativeText = isDocumentEdited
            ? L10n.text("Do you want to reload it from disk? Your unsaved changes will be discarded.")
            : L10n.text("Do you want to reload the latest version from disk?")
        alert.addButton(withTitle: L10n.text("Reload"))
        alert.addButton(withTitle: L10n.text("Keep Current")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: host) { [weak self] response in
            DispatchQueue.main.async {
                guard let self else { return }
                self.promptingExternalChange = false
                self.hasPendingExternalChange = false
                if response == .alertFirstButtonReturn {
                    do {
                        try self.revert(toContentsOf: url, ofType: self.fileType ?? "Markdown")
                    } catch {
                        self.workspace?.host.presentError(error)
                    }
                } else {
                    self.recordDiskBaseline(data: diskData, for: url)
                    if !self.isDocumentEdited {
                        self.updateChangeCount(.changeDone)
                    }
                }
            }
        }
    }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        workspace?.updateTitle(for: self)
    }

    override func updateChangeCount(withToken changeCountToken: Any, for saveOperation: NSDocument.SaveOperationType) {
        super.updateChangeCount(withToken: changeCountToken, for: saveOperation)
        workspace?.updateTitle(for: self)
    }

    override func data(ofType typeName: String) throws -> Data {
        syncEditor()
        return try source.encoded()
    }

    static func shown(in window: NSWindow?) -> MarkdownDocument? {
        (window as? MarkdownDocumentWindow)?.workspace?.selected
    }

    override var windowForSheet: NSWindow? {
        guard let workspace, workspace.selected === self else { return nil }
        return workspace.host
    }

    override func makeWindowControllers() {
        guard workspace == nil else { return }
        DocumentWorkspace().add(self)
    }

    override func showWindows() {
        if workspace == nil { makeWindowControllers() }
        workspace?.show(self)
    }

    var hasRetainedWorkspaceEditor: Bool { editorScroll != nil }

    func prepareInitialPresentation(completion: @escaping () -> Void) -> BlockOperation? {
        let snapshot = source.text
        let length = snapshot.utf16.count
        if editor == nil, preparedInitialLayout == nil, coldTab == nil, length <= MarkdownLiveLayout.maximumLength,
           useEngine, fileURL?.isFileURL == true, !isDocumentEdited, AppPreferences.rendersMermaid,
           snapshot.localizedCaseInsensitiveContains("mermaid") {
            let task = BlockOperation()
            EngineDiagramCache.queue.async { [weak self] in
                let layout = try? MarkdownLiveLayout(snapshot, cancelled: { task.isCancelled })
                let previews = layout.map {
                    EngineDiagramCache.prepare(document: snapshot, layout: $0, cancelled: { task.isCancelled })
                } ?? [:]
                DispatchQueue.main.async { [weak self] in
                    if let self, !task.isCancelled, self.editor == nil, !self.isDocumentEdited,
                       self.source.text.utf8.elementsEqual(snapshot.utf8) {
                        self.preparedInitialLayout = layout
                        self.preparedDiagrams = previews
                    }
                    completion()
                }
            }
            return task
        }
        guard editor == nil, preparedInitialLayout == nil, coldTab?.layout == nil,
              length > 24 * 1024, length <= MarkdownLiveLayout.maximumLength else {
            completion()
            return nil
        }
        return MarkdownLiveEditor.prepareInitialLayout(snapshot) { [weak self] layout in
            if let self, self.editor == nil, self.source.text.utf8.elementsEqual(snapshot.utf8) { self.preparedInitialLayout = layout }
            completion()
        }
    }

    var hasWorkspaceComposition: Bool { editor?.hasMarkedText() == true }

    func workspacePresentation(in split: WorkspaceEditorSplit, departing: MarkdownDocument?) -> NSSplitViewController {
        suspendedTab = false
        if editorScroll == nil {
            editorScroll = makeEditorContent()
            needsPresentationConfiguration = true
        }
        if let initialDocumentList {
            sidebar?.copyDocumentList(from: initialDocumentList, inheritPosition: true)
            self.initialDocumentList = nil
        }
        if let departing, let outgoing = departing.sidebar, let incoming = sidebar,
           outgoing.superview === split.sidebarHost, outgoing.reuseMountedView(for: incoming) {
            departing.sidebar = incoming
            sidebar = outgoing
        }
        presentation = split
        if let editorScroll, let editor, let sidebar {
            split.display(sidebar: sidebar, scrollView: editorScroll, editor: editor, restoring: sidebarGeometry)
            lineEndingNotice = split.notice
            wordCountLabel = split.wordCount
            if cachedWordCount == nil { wordCountLabel?.stringValue = "" }
            refreshLineEndingNotice()
        }
        sidebarVisibility = split.navigationItem.observe(\.isCollapsed, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in self?.refreshSidebarVisibility() }
        }
        return split
    }

    func resumeWorkspacePresentation(in window: NSWindow) {
        guard let editor, let scroll = editor.enclosingScrollView else { return }
        suspendedTab = false
        if needsPresentationConfiguration {
            configureEditorView(editor, scroll: scroll, state: coldTab, setInitialSidebarWidth: coldTab == nil)
            coldTab = nil
            needsPresentationConfiguration = false
        } else {
            restoreSidebarGeometry()
        }
        if window.backgroundColor != editor.editorTheme.background { window.backgroundColor = editor.editorTheme.background }
        editor.setRenderingActive(true)
        sidebar?.setForeground(true)
        window.initialFirstResponder = editor
        restoreWorkspaceEditorFocus(in: window)
        if editorPreferencesPending {
            editorPreferencesPending = false
            applyEditorPreferences()
        } else {
            updateWordCount()
        }
        DispatchQueue.main.async { [weak self] in
            self?.checkForExternalModificationIfNeeded()
        }
    }

    func restoreWorkspaceViewport(in window: NSWindow) {
        guard let scroll = editorScroll else { return }
        if let origin = suspendedScrollOrigin {
            // Resizing a magnified clip view can recenter it during AppKit's layout pass.
            if origin != .zero {
                window.contentView?.layoutSubtreeIfNeeded()
                (editor as? MarkdownTextView)?.textLayoutManager?.textViewportLayoutController.layoutViewport()
            }
            if scroll.contentView.bounds.origin != origin {
                scroll.contentView.scroll(to: origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            suspendedScrollOrigin = nil
        }
    }

    func restoreWorkspaceEditorFocus(in window: NSWindow) {
        if let editor { window.makeFirstResponder(editor) }
    }

    func suspendWorkspacePresentation() {
        if suspendedTab { return }
        suspendedScrollOrigin = editorScroll?.contentView.bounds.origin
        if let sidebarItem, let sidebar {
            sidebarGeometry = (sidebarItem.isCollapsed, sidebar.bounds.width)
        }
        sidebarVisibility = nil
        editor?.onZoomChanged = nil
        lineEndingNotice = nil
        wordCountLabel = nil
        presentation = nil
        suspendedTab = true
        sidebar?.setForeground(false)
        wordCountTask?.cancel()
        editor?.setRenderingActive(false)
    }

    func releaseWorkspacePresentation() -> Bool {
        guard !closing, suspendedTab, !hasWorkspaceComposition, fileURL != nil, !isDocumentEdited, !hasUnautosavedChanges,
              undoManager?.canUndo != true, undoManager?.canRedo != true,
              let editor, editor.isEditable, !editor.usesSourceMode, editor.canReleasePresentation,
              let scroll = editor.enclosingScrollView, !scroll.isFindBarVisible,
              let sidebar, sidebarGeometry != nil, sidebar.mode == .outline || sidebar.mode == .files else { return false }
        coldTab = ColdTabState(layout: editor.reusableLayout, selection: editor.selectedRanges, affinity: editor.selectionAffinity,
                               magnification: scroll.magnification,
                               sidebarMode: sidebar.mode, fileTree: sidebar.fileTreeState)
        sidebar.stop()
        self.sidebar = nil
        sidebarVisibility = nil
        editor.discardRenderingCache()
        self.editor = nil
        editorScroll = nil
        presentation = nil
        return true
    }

    override func close() {
        guard !closing else { return }
        closing = true
        suspendWorkspacePresentation()
        wordCountTask?.cancel()
        sidebar?.stop()
        editor?.setRenderingActive(false)
        workspace?.remove(self)
        super.close()
    }

    private func makeTextKitEditor() -> MarkdownTextView {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.configure()
        editor.delegate = self
        editor.observeUndoManager(undoManager)
        if let delegate = NSApplication.shared.delegate as? ApplicationDelegate {
            editor.openDroppedURLs = { [weak delegate] in delegate?.locations.openDropped($0, in: $1) }
            editor.revealDocument = { [weak self, weak delegate] in
                guard let url = self?.fileURL else { return }
                delegate?.locations.reveal(url)
            }
        }
        editor.revealAnchor = { [weak self] anchor in self?.revealMarkdownAnchor(anchor) == true }
        editor.openDocumentLink = { [weak self] url, fragment in
            guard let self, let delegate = NSApplication.shared.delegate as? ApplicationDelegate else { return }
            delegate.locations.openLinkedDocument(url, anchor: fragment, from: self)
        }
        return editor
    }

    private func makeEditorContent() -> NSScrollView {
        let editor: any WorkspaceEditor
        if useEngine {
            let view = EngineEditor(frame: .zero)
            view.documentUndo = undoManager
            editor = view
        } else {
            editor = makeTextKitEditor()
        }
        editor.documentURL = fileURL
        editor.synchronizeCommittedText = { [weak self] text in self?.commitEditorText(text) }
        self.editor = editor

        let scrollView = NSScrollView()
        let scroller = EditorScroller()
        scrollView.borderType = .noBorder
        scrollView.verticalScroller = scroller
        scrollView.hasVerticalScroller = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.5
        scrollView.maxMagnification = 3
        if let native = editor as? MarkdownTextView {
            scrollView.backgroundColor = native.backgroundColor
            native.drawsBackground = false
            native.autoresizingMask = [.width]
            let tileOverlay = ScrollTileOverlay(frame: .zero)
            native.scrollTileOverlay = tileOverlay
            scroller.tileOverlay = tileOverlay
            scroller.editorView = native
        } else {
            scrollView.hasHorizontalScroller = true
            scrollView.autohidesScrollers = true
        }
        editor.frame = scrollView.contentView.bounds
        scrollView.documentView = editor
        applyEditorPreferences()

        let locations = (NSApplication.shared.delegate as? ApplicationDelegate)?.locations
        let sidebar = DocumentSidebar(
            drop: { [weak locations] in locations?.openDropped($0, in: $1) },
            openFile: { [weak self, weak locations] url, mode, window in
                guard let self, let window else { return }
                locations?.openFromSidebar(url, root: self.navigationRoot, mode: mode, origin: window)
            },
            openHit: { [weak self, weak locations] hit, query, window in
                guard let self else { return }
                locations?.openHit(hit, query: query, from: self.navigationRoot, sidebarWidth: self.sidebarWidth,
                                   recordsRecent: self.sessionFolder == nil, origin: window)
            },
            snapshots: { [weak locations] in locations?.snapshots() ?? [:] },
            initialMode: initialSidebarMode ?? coldTab?.sidebarMode,
            workspace: { [weak self] in self?.workspace },
            documentFile: { [weak self] in self?.fileURL },
            outlineInput: { [weak self, weak editor] in
                guard let self, let editor else { return .pending }
                if editor.usesSourceMode || self.source.text.utf16.count > MarkdownLiveLayout.maximumLength {
                    return .source(self.source.text)
                }
                if let headings = editor.currentHeadings { return .headings(headings) }
                return .pending
            },
            jump: { [weak self] in self?.revealHeading(at: $0, alignToTop: true) }
        )
        sidebar.setRoot(navigationRoot)
        self.sidebar = sidebar
        editor.onOutlineChanged = { [weak self] in self?.sidebar?.outlineChanged() }
        sidebar.outlineChanged()

        return scrollView
    }

    private func configureEditorView(_ editor: any WorkspaceEditor, scroll: NSScrollView, state: ColdTabState?,
                                     setInitialSidebarWidth: Bool = false) {
        if let mode = initialSidebarMode {
            showSidebar(mode)
            if let width = initialSidebarWidth { setSidebarWidth(width) }
            if let (tree, file) = initialFileTree { restoreFileTree(tree, for: file) }
        } else if let state {
            sidebar?.show(state.sidebarMode)
            restoreSidebarGeometry()
            if let fileTree = state.fileTree, let fileURL { sidebar?.restoreFileTree(fileTree, for: fileURL) }
        } else {
            setSidebarCollapsed(AppPreferences.defaultSidebar == .hidden)
            switch AppPreferences.defaultSidebar {
            case .hidden, .outline: break
            case .documents: sidebar?.show(.documents)
            case .files: sidebar?.show(.files)
            }
            if setInitialSidebarWidth { setSidebarWidth(224) }
        }
        if initialSidebarMode == nil, let width = initialSidebarWidth { setSidebarWidth(width) }
        initialSidebarMode = nil
        initialSidebarWidth = nil
        initialFileTree = nil
        // Resolve the viewport while it is empty so TextKit can lay out the document at its final width.
        if let split = presentation, split.isViewLoaded, split.view.window != nil {
            split.view.layoutSubtreeIfNeeded()
        }
        scroll.magnification = state?.magnification ?? CGFloat(AppPreferences.defaultZoom) / 100
        let layout = state?.layout ?? preparedInitialLayout ?? MarkdownLiveLayout(source.text)
        preparedInitialLayout = nil
        (editor as? EngineEditor)?.openingDiagrams = preparedDiagrams
        preparedDiagrams.removeAll()
        editor.loadInitialMarkdown(source.text, layout: layout, selection: state?.selection, affinity: state?.affinity ?? .downstream)
    }

    private func restoreSidebarGeometry() {
        guard let sidebarGeometry else { return }
        setSidebarCollapsed(sidebarGeometry.collapsed)
        if sidebarGeometry.width > 0 { setSidebarWidth(sidebarGeometry.width) }
    }

    private func setSidebarCollapsed(_ collapsed: Bool) {
        if sidebarItem?.isCollapsed != collapsed { sidebarItem?.isCollapsed = collapsed }
    }

    @objc func toggleEditorSource(_ sender: Any?) {
        guard let editor else { return }
        editor.window?.makeFirstResponder(editor)
        editor.toggleSourceMode(sender)
    }

    @objc func toggleSidebar(_ sender: Any?) {
        guard let sidebarItem, let sidebar else { return }
        if sidebarItem.isCollapsed {
            showSidebar(sidebar.mode)
        } else {
            sidebarItem.isCollapsed = true
        }
    }

    private func refreshSidebarVisibility() {
        guard !suspendedTab, let sidebarItem, let sidebar else { return }
        if sidebarItem.isCollapsed {
            sidebar.stop()
            editor?.window?.makeFirstResponder(editor)
        } else {
            sidebar.resume()
        }
    }

    func showSidebar(_ mode: DocumentSidebar.Mode) {
        guard sidebar != nil else { initialSidebarMode = mode; return }
        sidebarItem?.isCollapsed = false
        sidebar?.show(mode)
    }

    var visibleSidebarMode: DocumentSidebar.Mode? {
        sidebarItem?.isCollapsed == false ? sidebar?.mode : nil
    }

    var fileTreeState: FolderBrowser.NavigationState? { sidebar?.fileTreeState }

    func restoreFileTree(_ state: FolderBrowser.NavigationState, for file: URL) {
        guard sidebar != nil else { initialFileTree = (state, file); return }
        sidebar?.restoreFileTree(state, for: file)
    }

    func prepareSidebarSwitch(to mode: DocumentSidebar.Mode, width: CGFloat?, tree: FolderBrowser.NavigationState?) {
        if presentation == nil {
            sidebarGeometry = (false, width ?? sidebarGeometry?.width ?? 0)
        }
        showSidebar(mode)
        if let width { setSidebarWidth(width) }
        if let tree, let fileURL { restoreFileTree(tree, for: fileURL) }
    }

    func copySidebarDocumentList(from origin: MarkdownDocument) {
        guard let sourceSidebar = origin.sidebar else { return }
        if let sidebar { sidebar.copyDocumentList(from: sourceSidebar, inheritPosition: true) }
        else { initialDocumentList = sourceSidebar }
    }

    var sidebarWidth: CGFloat? {
        guard let sidebar, sidebarItem?.isCollapsed == false, sidebar.bounds.width > 0 else { return nil }
        return sidebar.bounds.width
    }

    func setSidebarWidth(_ width: CGFloat) {
        guard editorScroll != nil else { initialSidebarWidth = width; return }
        guard let split = presentation,
              let sidebarItem, !sidebarItem.isCollapsed else { return }
        let position = min(sidebarItem.maximumThickness, max(sidebarItem.minimumThickness, width))
        if let current = sidebarWidth, abs(current - position) < 1 { return }
        split.view.layoutSubtreeIfNeeded()
        split.splitView.setPosition(position, ofDividerAt: 0)
    }

    private func updateSidebarRoot() {
        if let url = fileURL, let folder, !Self.contains(url, in: folder) { self.folder = nil }
        sidebar?.setRoot(navigationRoot)
    }

    func useFolder(_ root: URL, mode: DocumentSidebar.Mode? = nil) {
        guard let url = fileURL, Self.contains(url, in: root) else { return }
        if folder != root { folder = root }
        sidebar?.setRoot(navigationRoot)
        if let mode { showSidebar(mode) }
        else if sidebarItem?.isCollapsed == true { showSidebar(.documents) }
        if sidebar?.mode == .files { revealInSidebar(url.standardizedFileURL.resolvingSymlinksInPath()) }
    }

    func revealInSidebar(_ file: URL) {
        sidebar?.reveal(file)
    }

    static func contains(_ file: URL, in root: URL) -> Bool {
        file.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            .starts(with: root.standardizedFileURL.resolvingSymlinksInPath().pathComponents)
    }

    @discardableResult
    func revealMarkdownAnchor(_ anchor: String) -> Bool {
        syncEditor()
        guard let editor, !editor.hasMarkedText() else { return false }
        let headings = editor.currentHeadings ?? DocumentHeadings.read(source.text)
        guard let offset = DocumentHeadings.offset(for: anchor, in: headings) else { return false }
        editor.window?.makeFirstResponder(editor)
        revealHeading(at: offset)
        return true
    }

    private func revealHeading(at offset: Int, alignToTop: Bool = false) {
        guard let editor, !editor.hasMarkedText(), offset <= editor.string.utf16.count else { return }
        let position = NSRange(location: offset, length: 0)
        editor.setSelectedRange(position)
        if alignToTop {
            editor.scrollHeadingToTop(position)
        } else {
            editor.scrollRangeToVisible(position)
        }
    }

    func revealSearchMatch(_ query: String, near range: NSRange) {
        guard let editor, !editor.hasMarkedText() else { return }
        let text = editor.string as NSString
        let all = NSRange(location: 0, length: text.length)
        let sameRange = NSMaxRange(range) <= text.length && DirectorySearch.match(query, in: text, range: range) == range
        let location = sameRange ? range : DirectorySearch.match(query, in: text, range: all)
        guard location.location != NSNotFound else { NSSound.beep(); return }
        editor.window?.makeFirstResponder(editor)
        editor.setSelectedRange(location)
        editor.scrollRangeToVisible(location)
    }

    func applyEditorPreferences() {
        guard !suspendedTab else {
            editorPreferencesPending = true
            return
        }
        if let editor {
            editor.applyPreferences()
            editor.window?.backgroundColor = editor.editorTheme.background
        }
        sidebar?.applyNavigationPreferences()
        updateWordCount()
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        undoManager
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard let editor = editor as? MarkdownTextView, !editor.isLoadingInitialMarkdown else { return }
        editor.refreshSmartPunctuation()
        editor.scheduleTypewriterCentering()
        editor.scheduleMermaidSelectionUpdate()
        editor.updateTableToolbar()
    }

    private func syncEditor() {
        guard let editor, !editor.hasMarkedText() else { return }
        commitEditorText(editor.committedSourceSnapshot())
    }

    private func commitEditorText(_ text: String) {
        guard !source.text.utf8.elementsEqual(text.utf8) else { return }
        source.text = text
        cachedWordCount = nil
        let waitsForLayout = editor?.usesSourceMode == false && text.utf16.count <= MarkdownLiveLayout.maximumLength
        sidebar?.sourceChanged(waitingForLayout: waitsForLayout)
        updateWordCount()
    }

    private func updateWordCount() {
        wordCountTask?.cancel()
        guard !suspendedTab, let label = wordCountLabel else { return }
        label.isHidden = !AppPreferences.showsWordCount
        guard !label.isHidden else { return }
        if let cachedWordCount {
            label.stringValue = L10n.format("Words: %ld", cachedWordCount)
            return
        }
        let source = source.text
        wordCountTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = source
            var count = 0
            tokenizer.enumerateTokens(in: source.startIndex..<source.endIndex) { _, _ in
                count += 1
                return !Task.isCancelled
            }
            guard !Task.isCancelled else { return }
            let result = count
            await MainActor.run { [weak self] in
                guard !Task.isCancelled else { return }
                self?.wordCountLabel?.stringValue = L10n.format("Words: %ld", result)
                self?.cachedWordCount = result
            }
        }
    }

    private func refreshLineEndingNotice() {
        guard let lineEndingNotice else { return }
        lineEndingNotice.isHidden = !source.hasMixedLineEndings
        guard source.hasMixedLineEndings else { return }
        lineEndingNotice.stringValue = "  " + L10n.format("Mixed line endings. Editing and saving will use %@.", source.lineEnding.name)
    }
}

final class MarkdownDocumentWindow: NSWindow {
    #if DRAG_PEAK_PROBE
    override func displayIfNeeded() {
        DragPeakProbe.enter(.display)
        defer { DragPeakProbe.leave() }
        super.displayIfNeeded()
    }
    #endif

    weak var workspace: DocumentWorkspace?

    override var undoManager: UndoManager? { workspace?.selected?.undoManager ?? super.undoManager }

    override func sendEvent(_ event: NSEvent) {
        if Self.isTitleBarDoubleClick(event), attachedSheet == nil,
           isBlankTitleBar(at: event.locationInWindow) {
            toggleFullScreen(nil)
            return
        }
        super.sendEvent(event)
    }

    static func fullScreenTitleBar(for event: NSEvent) -> MarkdownDocumentWindow? {
        guard isTitleBarDoubleClick(event), let host = event.window,
              !(host is MarkdownDocumentWindow) else { return nil }
        // AppKit can move the existing toolbar into its own window in full screen.
        for case let document as MarkdownDocumentWindow in NSApp.windows
            where document.styleMask.contains(.fullScreen) && document.attachedSheet == nil {
            // Full-screen accessories may also be hosted in the system
            // titlebar window, independently of a document toolbar.
            if document.toolbar == nil, let region = host.contentView,
               document.titlebarAccessoryViewControllers.contains(where: { $0.view.window === host }) {
                return isBlank(in: region, at: event.locationInWindow) ? document : nil
            }
            guard let toolbarItem = document.toolbar?.items.lazy.compactMap(\.view).first(where: { $0.window === host })
            else { continue }
            var ancestor = toolbarItem.superview
            while let view = ancestor {
                if view.accessibilityRole() == .toolbar {
                    return isBlank(in: view, at: event.locationInWindow) ? document : nil
                }
                ancestor = view.superview
            }
        }
        return nil
    }

    private static func isTitleBarDoubleClick(_ event: NSEvent) -> Bool {
        event.type == .leftMouseDown && event.clickCount == 2 &&
            event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty
    }

    private func isBlankTitleBar(at point: NSPoint) -> Bool {
        guard let content = contentView, let frame = content.superview,
              point.y >= contentLayoutRect.maxY else { return false }
        return Self.isBlank(in: frame, at: point, excluding: content)
    }

    private static func isBlank(in region: NSView, at point: NSPoint, excluding content: NSView? = nil) -> Bool {
        guard region.bounds.contains(region.convert(point, from: nil)) else { return false }
        let hitPoint = region.superview?.convert(point, from: nil) ?? point
        var hit = region.hitTest(hitPoint)
        while let view = hit, view !== region {
            if view === content || view is NSControl || view is NSText || view is NSImageView { return false }
            let role = view.accessibilityRole()
            if role == .radioButton || role == .tabGroup || role == .button { return false }
            hit = view.superview
        }
        return true
    }
}

final class EditorScroller: NSScroller {
    // The legacy track and thumb keep their native pixels as the thumb moves.
    private struct ScrollerAppearance: Equatable {
        let bounds: NSRect
        let knobSize: NSSize
        let scale: CGFloat
        let appearance: NSAppearance.Name
        let keyWindow: Bool
        let applicationActive: Bool
        let enabled: Bool
        let pressed: Bool
        let controlSize: NSControl.ControlSize
    }

    private var cachedAppearance: ScrollerAppearance?
    #if REVISIT_PROBE
    private var alternateImages: (state: ScrollerAppearance, track: Any?, thumb: Any?)?
    #endif
    private let thumbLayer = CALayer()

    private func clearScrollerAppearance() {
        cachedAppearance = nil
        #if REVISIT_PROBE
        alternateImages = nil
        #endif
    }

    #if REVISIT_PROBE
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if RevisitedParagraphPrototype.cachesScrollerImages {
            clearScrollerAppearance()
            needsDisplay = true
        }
    }
    #endif

    override var scrollerStyle: NSScroller.Style {
        didSet {
            if oldValue != scrollerStyle {
                clearScrollerAppearance()
                thumbLayer.removeFromSuperlayer()
                layer?.contents = nil
                needsDisplay = true
            }
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        clearScrollerAppearance()
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool {
        scrollerStyle == .legacy || super.wantsUpdateLayer
    }

    override func updateLayer() {
        guard scrollerStyle == .legacy, let layer, let window else {
            thumbLayer.removeFromSuperlayer()
            clearScrollerAppearance()
            super.updateLayer()
            return
        }
        let knob = rect(for: .knob)
        let scale = window.backingScaleFactor
        let state = ScrollerAppearance(bounds: bounds, knobSize: knob.size, scale: scale,
                                       appearance: effectiveAppearance.name, keyWindow: window.isKeyWindow,
                                       applicationActive: NSApp.isActive, enabled: isEnabled,
                                       pressed: hitPart == .knob, controlSize: controlSize)
        #if REVISIT_PROBE
        let reuse = RevisitedParagraphPrototype.cachesScrollerImages
        if reuse, cachedAppearance == state, thumbLayer.superlayer === layer, thumbLayer.frame == knob { return }
        #endif
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if cachedAppearance != state {
            func drawImages() {
                layer.contents = scrollerImage(in: bounds, scale: scale) {
                    super.drawKnobSlot(in: self.rect(for: .knobSlot), highlight: false)
                }
                thumbLayer.contents = scrollerImage(in: knob, scale: scale) { super.drawKnob() }
            }
            #if REVISIT_PROBE
            if reuse {
                let previous = alternateImages
                alternateImages = cachedAppearance.map { ($0, layer.contents, thumbLayer.contents) }
                if let previous, previous.state == state {
                    layer.contents = previous.track
                    thumbLayer.contents = previous.thumb
                } else {
                    drawImages()
                }
            } else { drawImages() }
            #else
            drawImages()
            #endif
            thumbLayer.contentsScale = scale
            cachedAppearance = state
        }
        if thumbLayer.superlayer !== layer { layer.addSublayer(thumbLayer) }
        #if REVISIT_PROBE
        if reuse && thumbLayer.frame == knob { return }
        #endif
        thumbLayer.frame = knob
    }

    private func scrollerImage(in rect: NSRect, scale: CGFloat, draw: () -> Void) -> CGImage? {
        guard rect.width > 0, rect.height > 0,
              let context = CGContext(data: nil, width: Int(ceil(rect.width * scale)),
                                      height: Int(ceil(rect.height * scale)), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        if isFlipped {
            context.translateBy(x: 0, y: rect.height)
            context.scaleBy(x: 1, y: -1)
        }
        context.translateBy(x: -rect.minX, y: -rect.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: isFlipped)
        effectiveAppearance.performAsCurrentDrawingAppearance(draw)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    weak var tileOverlay: ScrollTileOverlay?
    weak var editorView: MarkdownTextView?
    private var trackingKnob = false
    private var lastKnobActionTime: TimeInterval = 0
    private var lastKnobValue: Double = 0
    private static let captureDelay: TimeInterval = 0.18
    private var pendingAction: (action: Selector?, target: AnyObject?)?
    private var flushTimer: Timer?

    private var fastTracking = false
    private var tableRasterCooldownUntil: TimeInterval = 0

    func didRasterizeTableRow() {
        if fastTracking { tableRasterCooldownUntil = ProcessInfo.processInfo.systemUptime + 0.15 }
    }

    // Space out native viewport paints briefly after a wrapped row had to build a new bitmap.
    private func tablePaintDeadline(at now: TimeInterval) -> TimeInterval {
        fastTracking && now < tableRasterCooldownUntil ? lastKnobActionTime + 1.0 / 16 : 0
    }

    private var fineDragInterval: TimeInterval {
        let fps = window?.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? 60
        let clamped = min(max(fps, 30), 60)
        return 1.0 / TimeInterval(clamped)
    }

    private func adaptiveKnobInterval(elapsed: TimeInterval, fine: TimeInterval) -> TimeInterval {
        guard let scroll = superview as? NSScrollView, let document = scroll.documentView else { return fine }
        let page = scroll.contentView.bounds.height
        guard page > 0 else { return fine }
        let distance = abs(doubleValue - lastKnobValue) * max(0, document.bounds.height - page)
        let pagesPerSecond = distance / page / max(elapsed, 0.004)
        if pagesPerSecond >= 8 { return max(fine, 1.0 / 24) }
        if pagesPerSecond >= 3 { return max(fine, 1.0 / 30) }
        return fine
    }

    deinit {
        flushTimer?.invalidate()
    }

    #if REVISIT_PROBE
    private var trackedValue: Double?
    private var trackedSlot = NSRect.zero
    private var trackedKnob = NSRect.zero
    private var trackedScale: CGFloat = 1

    // The verification window supplies the same 60 Hz refresh tick for both trackers.
    private func trackAtRefresh(with event: NSEvent, in window: NSWindow, pan: DragContainerPrototype) {
        trackedScale = window.backingScaleFactor
        trackedSlot = rect(for: .knobSlot)
        trackedKnob = rect(for: .knob)
        let distance = trackedSlot.height - trackedKnob.height
        guard distance > 0 else {
            super.trackKnob(with: event)
            pan.released()
            return
        }
        let initial = doubleValue
        let anchor = event.locationInWindow.y
        let slope = (isFlipped ? -1.0 : 1.0) / distance
        needsDisplay = true
        while let input = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                           until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            let value = min(1, max(0, initial + (input.locationInWindow.y - anchor) * slope))
            if input.type == .leftMouseUp {
                pan.released()
                trackedValue = nil
                cancelPendingAction()
                doubleValue = value
                _ = super.sendAction(action, to: target)
                needsDisplay = true
                return
            }
            trackedValue = value
        }
        trackedValue = nil
    }

    func presentTrackedPosition() {
        guard let value = trackedValue, let editor = editorView, let scroll = editor.enclosingScrollView,
              let pan = editor.revisitProbe?.pan else { return }
        if pan.enqueue(y: value * (editor.bounds.height - scroll.contentView.bounds.height)) { return }
        // A cache gap must reveal the matching native position in this same refresh.
        trackedValue = nil
        doubleValue = value
        _ = super.sendAction(action, to: target)
    }

    // Only used by the read-only verification view. Its clip is synchronized at release.
    var cachedThumbY: CGFloat { thumbLayer.position.y }

    #endif

    override func mouseDown(with event: NSEvent) {
        if event.type == .leftMouseDown, isEnabled, scrollerStyle == .legacy,
           thumbLayer.superlayer != nil, thumbLayer.contents != nil,
           event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
           rect(for: .knob).contains(convert(event.locationInWindow, from: nil)),
           let scroll = superview as? NSScrollView, scroll.verticalScroller === self,
           let editor = scroll.documentView as? EngineEditor {
            if editor.dragKnob(event, thumb: self) { return }
            super.mouseDown(with: event)
            return
        }
        #if REVISIT_PROBE
        guard WorkspaceVerification.retainedReader, event.type == .leftMouseDown, isEnabled,
              scrollerStyle == .legacy, event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
              rect(for: .knob).contains(convert(event.locationInWindow, from: nil)),
              let reader = (superview as? NSScrollView)?.documentView as? CoreTextReader else {
            super.mouseDown(with: event)
            return
        }
        // Use the existing knob image and restore the exact initial appearance.
        let opacity = thumbLayer.opacity
        func setOpacity(_ value: Float) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            thumbLayer.opacity = value
            CATransaction.commit()
        }
        setOpacity(opacity * 0.78)
        let handled = reader.dragReaderKnob(event, thumb: self)
        setOpacity(opacity)
        if handled { return }
        #endif
        super.mouseDown(with: event)
    }

    func moveCachedThumb(to y: CGFloat) {
        if thumbLayer.position.y != y { thumbLayer.position.y = y }
    }

    #if REVISIT_PROBE
    func positionTrackedThumb() {
        guard let value = trackedValue else { return }
        trackedValue = nil
        let travel = trackedSlot.height - trackedKnob.height
        let offset = travel * (isFlipped ? value : 1 - value)
        let y = ((trackedSlot.minY + offset) * trackedScale).rounded() / trackedScale
        thumbLayer.position.y = y + trackedKnob.height / 2
    }
    #endif

    override func trackKnob(with event: NSEvent) {
        tableRasterCooldownUntil = 0
        trackingKnob = true
        lastKnobValue = doubleValue
        lastKnobActionTime = ProcessInfo.processInfo.systemUptime
        #if REVISIT_PROBE
        if let reader = (superview as? NSScrollView)?.documentView as? CoreTextReader,
           reader.trackThumb(with: event, in: self) {
            // The reader updates the clip and knob together on the same tracking tick.
        } else if RevisitedParagraphPrototype.tracksAtRefresh, let window,
           let pan = editorView?.revisitProbe?.pan, !pan.collecting, scrollerStyle == .legacy {
            trackAtRefresh(with: event, in: window, pan: pan)
        } else {
            super.trackKnob(with: event)
            editorView?.revisitProbe?.pan?.released()
        }
        #else
        super.trackKnob(with: event)
        #endif
        fastTracking = false
        flushPendingAction()
        trackingKnob = false
        tileOverlay?.hide()

        guard let scroll = superview as? NSScrollView else { return }
        let restingBounds = scroll.contentView.bounds
        let lastAction = lastKnobActionTime
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.captureDelay) { [weak self, weak scroll] in
            guard let self, let scroll, !self.trackingKnob, self.lastKnobActionTime == lastAction,
                  scroll.contentView.bounds == restingBounds, let editor = self.editorView else { return }
            self.tileOverlay?.captureVisibleTiles(of: editor, in: scroll)
        }
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        #if DRAG_PEAK_PROBE
        DragPeakProbe.enter(.action)
        defer { DragPeakProbe.leave() }
        #endif
        guard trackingKnob, hitPart == .knob else {
            cancelPendingAction()
            tileOverlay?.hide()
            lastKnobValue = doubleValue
            return super.sendAction(action, to: target)
        }
        if let overlay = tileOverlay, let editor = editorView, let scrollView = superview as? NSScrollView,
           scrollView.magnification == 1 {
            let clipHeight = scrollView.contentView.bounds.height
            let docHeight = editor.bounds.height
            let scrollable = max(0, docHeight - clipHeight)
            let targetY = CGFloat(doubleValue) * scrollable
            #if REVISIT_PROBE
            if let pan = editor.revisitProbe?.pan, pan.enqueue(y: targetY) {
                flushTimer?.invalidate()
                flushTimer = nil
                pendingAction = (action, target as AnyObject?)
                lastKnobValue = doubleValue
                return true
            }
            #endif
            if overlay.hasCoverage(for: targetY, viewportHeight: clipHeight,
                                   documentWidth: editor.bounds.width, documentHeight: docHeight) {
                flushTimer?.invalidate()
                flushTimer = nil
                pendingAction = (action, target as AnyObject?)
                lastKnobValue = doubleValue
                overlay.show(at: targetY, in: scrollView)
                return true
            }
        }
        let leavingOverlay = tileOverlay?.isOverlayActive == true
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastKnobActionTime
        let fine = fineDragInterval
        let interval = adaptiveKnobInterval(elapsed: elapsed, fine: fine)
        // Reversing a fast drag briefly yields a small delta while the thumb is still being scrubbed.
        fastTracking = interval > fine
        let deadline = max(lastKnobActionTime + interval, tablePaintDeadline(at: now))
        if leavingOverlay || now >= deadline {
            cancelPendingAction()
            lastKnobActionTime = now
            lastKnobValue = doubleValue
            let handled = super.sendAction(action, to: target)
            if leavingOverlay {
                // Move the native viewport to the thumb before uncovering it.
                tileOverlay?.hide()
            }
            return handled
        }
        pendingAction = (action, target as AnyObject?)
        if flushTimer == nil { scheduleFlush(after: deadline - now) }
        return true
    }

    private func scheduleFlush(after delay: TimeInterval) {
        let timer = Timer(timeInterval: max(0.001, delay), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushPendingAction() }
        }
        flushTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func flushPendingAction() {
        #if DRAG_PEAK_PROBE
        DragPeakProbe.enter(.action)
        defer { DragPeakProbe.leave() }
        #endif
        flushTimer?.invalidate()
        flushTimer = nil
        guard let pending = pendingAction else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let deadline = tablePaintDeadline(at: now)
        if now < deadline {
            scheduleFlush(after: deadline - now)
            return
        }
        pendingAction = nil
        lastKnobActionTime = now
        lastKnobValue = doubleValue
        _ = super.sendAction(pending.action, to: pending.target)
    }

    private func cancelPendingAction() {
        flushTimer?.invalidate()
        flushTimer = nil
        pendingAction = nil
    }
}
