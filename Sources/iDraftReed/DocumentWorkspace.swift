import AppKit

@MainActor
final class UnreadDocumentTab {
    var url: URL
    let root: URL?
    let mode: DocumentSidebar.Mode?
    weak var workspace: DocumentWorkspace?
    var isReading = false

    init(url: URL, root: URL?, mode: DocumentSidebar.Mode?) {
        self.url = url
        self.root = root
        self.mode = mode
    }
}

@MainActor
enum WorkspaceTab {
    case document(MarkdownDocument)
    case folder(FolderWorkspacePage)
    case unread(UnreadDocumentTab)

    var document: MarkdownDocument? {
        if case .document(let document) = self { return document }
        return nil
    }

    var folder: FolderWorkspacePage? {
        if case .folder(let folder) = self { return folder }
        return nil
    }

    var unread: UnreadDocumentTab? {
        if case .unread(let file) = self { return file }
        return nil
    }

    var identity: ObjectIdentifier {
        switch self {
        case .document(let document): ObjectIdentifier(document)
        case .folder(let folder): ObjectIdentifier(folder)
        case .unread(let file): ObjectIdentifier(file)
        }
    }

    var workspace: DocumentWorkspace? { document?.workspace ?? folder?.workspace ?? unread?.workspace }
    var displayName: String { document?.displayName ?? folder?.displayName ?? unread?.url.lastPathComponent ?? "" }
    var url: URL? { document?.fileURL ?? folder?.root ?? unread?.url }
    var sessionFolder: URL? { document?.sessionFolder ?? folder?.root ?? unread?.root }
    var isEdited: Bool { document?.isDocumentEdited == true }

    func setWorkspace(_ workspace: DocumentWorkspace?) {
        switch self {
        case .document(let document): document.workspace = workspace
        case .folder(let folder): folder.workspace = workspace
        case .unread(let file): file.workspace = workspace
        }
    }

    func suspendPresentation() {
        document?.suspendWorkspacePresentation()
        folder?.setForeground(false)
    }

    func close() {
        document?.close()
        folder?.close()
        unread?.workspace?.remove(self)
    }
}

@MainActor
final class DocumentWorkspace: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    static private(set) var open: [DocumentWorkspace] = []
    let id: UUID
    let host: MarkdownDocumentWindow
    private(set) var tabs: [WorkspaceTab] = []
    private(set) var selectedTab: WorkspaceTab?
    private(set) var selectionRevision: UInt64 = 0
    var documents: [MarkdownDocument] { tabs.compactMap(\.document) }
    var selected: MarkdownDocument? { selectedTab?.document }
    private let tabBar = WorkspaceTabs()
    private let pane = NSView()
    private let titleView = MarkdownDocumentTitleView()
    private var titleCommands: NSStackView?
    private weak var sidebarButton: NSButton?
    private weak var sourceButton: NSButton?
    private var titleURL: URL?
    private var titleText: String?
    private var closeQueue: ArraySlice<WorkspaceTab> = []
    private var closeApproved: [WorkspaceTab] = []
    private var closeAnchor: WorkspaceTab?
    private weak var reviewing: MarkdownDocument?
    private var pendingWindowClose = false
    private var retention: DispatchWorkItem?
    private var lastSidebarOpen: TimeInterval?
    private var pendingSelection: (tab: WorkspaceTab, timer: Timer)?
    private struct ReadingSelection {
        let id = UUID()
        let file: UnreadDocumentTab
        weak var blank: MarkdownDocument?
        var keyEvents: [NSEvent] = []
    }

    private var readingSelection: ReadingSelection?
    private var readInFlight: UnreadDocumentTab?
    private var initialPresentationTask: BlockOperation?
    private lazy var editorSplit = WorkspaceEditorSplit()
    private var recentPresentations: [WorkspaceTab] = []
    private var openingReview: ((Bool) -> Void)?
    private var closingTabs = false
    private var fileTree: (root: URL, hiddenFiles: Bool, browser: FolderBrowser)?

    func folderBrowser(for root: URL, drop: @escaping ([URL], NSWindow?) -> Void,
                       openFile: @escaping (URL) -> Void) throws -> FolderBrowser {
        let hiddenFiles = AppPreferences.showsHiddenFiles
        if let fileTree, fileTree.root == root, fileTree.hiddenFiles == hiddenFiles {
            fileTree.browser.rebind(drop: drop, openFile: openFile)
            fileTree.browser.refreshIfNeeded()
            return fileTree.browser
        }
        let browser = try FolderBrowser(root: root, drop: drop, openFile: openFile)
        fileTree = (root, hiddenFiles, browser)
        return browser
    }

    init(id: UUID = UUID(), frame: NSRect? = nil) {
        self.id = id
        let size = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1136, height: 764)
        let initialSize = NSSize(width: min(1060, max(360, size.width - 48)),
                                 height: min(700, max(260, size.height - 48)))
        host = MarkdownDocumentWindow(contentRect: NSRect(origin: .zero, size: initialSize),
                                      styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                      backing: .buffered, defer: false)
        super.init(window: host)
        host.workspace = self
        host.delegate = self
        host.isReleasedWhenClosed = false
        host.tabbingMode = .disallowed
        host.contentMinSize = NSSize(width: 360, height: 260)
        host.collectionBehavior.insert(.fullScreenPrimary)
        host.titleVisibility = .hidden
        host.titlebarSeparatorStyle = .line

        if EngineEditor.enabled {
            installTitleCommands()
        } else {
            let toolbar = NSToolbar(identifier: "DocumentToolbar")
            toolbar.delegate = self
            toolbar.displayMode = .iconOnly
            host.toolbar = toolbar
            host.toolbarStyle = .unifiedCompact
        }
        let root = NSViewController()
        root.view = NSView()
        tabBar.workspace = self
        root.view.addSubview(tabBar)
        root.view.addSubview(pane)
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        pane.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            tabBar.leadingAnchor.constraint(equalTo: root.view.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: root.view.trailingAnchor),
            tabBar.topAnchor.constraint(equalTo: root.view.topAnchor),
            pane.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            pane.leadingAnchor.constraint(equalTo: root.view.leadingAnchor),
            pane.trailingAnchor.constraint(equalTo: root.view.trailingAnchor),
            pane.bottomAnchor.constraint(equalTo: root.view.bottomAnchor)
        ])
        host.contentViewController = root
        if let frame {
            host.setFrame(frame, display: false)
        } else {
            host.setContentSize(initialSize)
            #if REVISIT_PROBE
            WorkspaceVerification.positionTestWindow(host)
            #else
            host.center()
            #endif
        }
        fitTitleCommands()
        Self.open.append(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("DocumentWorkspace is created programmatically.") }

    var canChangeTab: Bool { host.attachedSheet == nil && reviewing == nil && openingReview == nil && !closingTabs }

    @discardableResult
    func add(_ document: MarkdownDocument, activate: Bool = true) -> Bool {
        add(.document(document), after: selectedTab, activate: activate)
    }

    @discardableResult
    func add(_ tab: WorkspaceTab, after anchor: WorkspaceTab? = nil, activate: Bool = true) -> Bool {
        if let workspace = tab.workspace {
            if activate { workspace.show(tab) }
            return workspace === self
        }
        insert([tab], after: anchor)
        if !activate || !select(tab) { reloadTabs() }
        return true
    }

    func addUnselectedTabs(_ additions: [WorkspaceTab]) {
        guard !additions.isEmpty else { return }
        insert(additions, after: selectedTab)
        reloadTabs(revealSelected: false)
    }

    func sidebarOpenQuietPeriod(minimum: TimeInterval) -> TimeInterval {
        let now = ProcessInfo.processInfo.systemUptime
        defer { lastSidebarOpen = now }
        guard let lastSidebarOpen else { return minimum }
        let elapsed = now - lastSidebarOpen
        guard (0.190...0.360).contains(elapsed) else { return minimum }
        return min(0.340, max(minimum, elapsed + 0.050))
    }

    static func unreadTabsByURL() -> [URL: UnreadDocumentTab] {
        var result: [URL: UnreadDocumentTab] = [:]
        for workspace in open {
            for path in workspace.tabs.lazy.compactMap(\.unread) where result[path.url] == nil {
                result[path.url] = path
            }
        }
        return result
    }

    static func unreadTab(for url: URL) -> UnreadDocumentTab? {
        let file = url.standardizedFileURL.resolvingSymlinksInPath()
        for workspace in open {
            if let match = workspace.tabs.lazy.compactMap(\.unread).first(where: { $0.url == file }) { return match }
        }
        return nil
    }

    func replaceUnread(_ unread: UnreadDocumentTab, with document: MarkdownDocument, refresh: Bool = true) {
        let tab = WorkspaceTab.unread(unread)
        guard let position = index(of: tab) else { return }
        if document.workspace != nil {
            remove(tab)
            return
        }
        if let root = unread.root { document.useFolder(root) }
        if let mode = unread.mode {
            let tree = mode == .files ? selected?.fileTreeState ?? selectedTab?.folder?.fileTreeState : nil
            document.prepareSidebarSwitch(to: mode, width: selected?.sidebarWidth, tree: tree)
        } else if let width = selected?.sidebarWidth {
            document.setSidebarWidth(width)
        }
        unread.workspace = nil
        let replacement = WorkspaceTab.document(document)
        replacement.setWorkspace(self)
        tabs[position] = replacement
        tabBar.replace(tab, with: replacement)
        if refresh { reloadTabs() }
    }

    private func insert(_ additions: [WorkspaceTab], after anchor: WorkspaceTab?) {
        let index = anchor.flatMap { index(of: $0) }.map { $0 + 1 } ?? tabs.count
        tabs.insert(contentsOf: additions, at: index)
        for tab in additions { tab.setWorkspace(self) }
    }

    func index(of tab: WorkspaceTab) -> Int? {
        tabs.firstIndex { $0.identity == tab.identity }
    }

    func show(_ document: MarkdownDocument) { show(.document(document)) }

    func show(_ tab: WorkspaceTab, replacingBlank blank: MarkdownDocument? = nil,
              prepare: ((MarkdownDocument) -> Void)? = nil) {
        guard tab.workspace === self else { return }
        if host.isMiniaturized { host.deminiaturize(nil) }
        select(tab, prepare: prepare)
        if readingSelection != nil {
            readingSelection?.blank = blank
        } else if (selectedTab?.identity == tab.identity || (tab.unread != nil && selectedTab?.url == tab.url)),
                  let blank, selected !== blank, blank.isBlankDropTarget {
            blank.close()
        }
        if !host.isKeyWindow || !host.isVisible { host.makeKeyAndOrderFront(nil) }
    }

    func requestTabSelection(_ tab: WorkspaceTab) {
        guard tab.workspace === self, canChangeTab, selected?.hasWorkspaceComposition != true else { return }
        cancelPendingSelection()
        // Keep the mounted document active until the latest cold request is ready to present.
        guard selectedTab != nil, selectedTab?.identity != tab.identity,
              tab.unread != nil || tab.document?.hasRetainedWorkspaceEditor == false else {
            select(tab)
            return
        }
        let timer = Timer.scheduledTimer(withTimeInterval: 0.085, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.commitPendingSelection() }
        }
        pendingSelection = (tab, timer)
    }

    func commitPendingSelection() {
        guard let tab = pendingSelection?.tab else { return }
        select(tab)
    }

    func cancelPendingSelection() {
        selectionRevision &+= 1
        pendingSelection?.timer.invalidate()
        pendingSelection = nil
        readingSelection = nil
        initialPresentationTask?.cancel()
    }

    func prepareForKeyEvent(_ event: NSEvent) -> Bool {
        commitPendingSelection()
        guard readingSelection != nil else { return true }
        readingSelection?.keyEvents.append(event)
        return false
    }

    private func read(_ file: UnreadDocumentTab) {
        readingSelection = ReadingSelection(file: file)
        startNextRead()
    }

    private func startNextRead() {
        // A window has one read in flight and only the newest waiting selection.
        guard readInFlight == nil, let file = readingSelection?.file,
              file.workspace === self, !file.isReading else { return }
        readInFlight = file
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard let request = self.readingSelection, request.file === file,
                  file.workspace === self, !file.isReading else {
                self.readInFlight = nil
                self.startNextRead()
                return
            }
            file.isReading = true
            NSDocumentController.shared.openDocument(withContentsOf: file.url, display: false) {
                [weak self, requestID = request.id] raw, alreadyOpen, error in
                let document = raw as? MarkdownDocument
                @MainActor func advanceQueue() {
                    file.isReading = false
                    self?.readInFlight = nil
                    self?.initialPresentationTask = nil
                    self?.startNextRead()
                    if let workspace = file.workspace, workspace !== self {
                        workspace.startNextRead()
                    }
                }
                @MainActor func completeRead() {
                    if let workspace = file.workspace, workspace.readingSelection?.id == requestID {
                        workspace.finishReading(file, document: document, error: error)
                        advanceQueue()
                    } else if !alreadyOpen, let document {
                        // Let any other open handler claim the document before discarding it.
                        DispatchQueue.main.async {
                            if document.workspace == nil && !document.isDocumentEdited { document.close() }
                            advanceQueue()
                        }
                    } else {
                        advanceQueue()
                    }
                }
                if let self, let document, self.readingSelection?.id == requestID {
                    self.initialPresentationTask = document.prepareInitialPresentation(completion: completeRead)
                } else {
                    completeRead()
                }
            }
        }
    }

    private func finishReading(_ file: UnreadDocumentTab, document: MarkdownDocument?, error: Error?) {
        let request = readingSelection?.file === file ? readingSelection : nil
        guard let document else {
            if request != nil {
                readingSelection = nil
                host.presentError(error ?? CocoaError(.fileReadUnknown))
            }
            return
        }
        let origin = selected
        let alreadyMounted = document.workspace != nil
        replaceUnread(file, with: document, refresh: alreadyMounted)
        guard let request, let destination = document.workspace else {
            if !alreadyMounted { reloadTabs() }
            return
        }
        readingSelection = nil
        guard destination.select(document) else {
            if !alreadyMounted { reloadTabs() }
            return
        }
        if let origin, origin !== document { document.copySidebarDocumentList(from: origin) }
        if destination !== self { destination.host.makeKeyAndOrderFront(nil) }
        if let blank = request.blank, blank !== document, blank.isBlankDropTarget { blank.close() }
        if destination === self, host.isKeyWindow {
            for event in request.keyEvents.reversed() { NSApp.postEvent(event, atStart: true) }
        }
    }

    @discardableResult
    func select(_ document: MarkdownDocument) -> Bool { select(.document(document)) }

    @discardableResult
    func select(_ tab: WorkspaceTab, prepare: ((MarkdownDocument) -> Void)? = nil) -> Bool {
        cancelPendingSelection()
        guard tab.workspace === self else { return false }
        if selectedTab?.identity == tab.identity {
            if let document = tab.document { prepare?(document) }
            return true
        }
        guard canChangeTab, selected?.hasWorkspaceComposition != true else { return false }
        if let file = tab.unread {
            read(file)
            return true
        }
        let departing = selectedTab?.document
        if let previous = selectedTab {
            guard leaveEditor(previous.document) else { return false }
            previous.suspendPresentation()
        }
        if let document = tab.document { prepare?(document) }
        selectedTab = tab
        recentPresentations.removeAll { $0.identity == tab.identity }
        recentPresentations.append(tab)
        reloadTabs()
        installSelectedPresentation(departing: departing)
        if recentPresentations.count > 3 {
            _ = recentPresentations.removeFirst().document?.releaseWorkspacePresentation()
        }
        return true
    }

    private func leaveEditor(_ document: MarkdownDocument?) -> Bool {
        guard document?.hasWorkspaceComposition != true else { return false }
        return host.makeFirstResponder(nil)
    }

    private func installSelectedPresentation(departing: MarkdownDocument? = nil) {
        guard let tab = selectedTab, let page = tab.document?.workspacePresentation(in: editorSplit, departing: departing) ?? tab.folder,
              let root = host.contentViewController else { return }
        let replacedPage = page.parent !== root
        if replacedPage {
            let old = root.children
            root.addChild(page)
            // A real initial frame keeps TextKit and the split view from laying out at zero width.
            if page.view.frame != pane.bounds { page.view.frame = pane.bounds }
            pane.addSubview(page.view)
            page.view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                page.view.topAnchor.constraint(equalTo: pane.topAnchor),
                page.view.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
                page.view.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
                page.view.trailingAnchor.constraint(equalTo: pane.trailingAnchor)
            ])
            for child in old {
                (child as? WorkspaceEditorSplit)?.clear()
                child.view.removeFromSuperview()
                child.removeFromParent()
            }
        }
        if replacedPage || tab.folder != nil {
            root.view.layoutSubtreeIfNeeded()
        } else {
            editorSplit.sidebarHost.layoutSubtreeIfNeeded()
        }
        if let document = tab.document {
            document.resumeWorkspacePresentation(in: host)
            editorSplit.sidebarHost.removeUnclaimedTree()
        } else {
            host.initialFirstResponder = nil
            host.backgroundColor = .windowBackgroundColor
            tab.folder?.setForeground(true)
        }
        updateSelectedTitle()
        tab.document?.restoreWorkspaceViewport(in: host)
    }

    func updateTitle(for document: MarkdownDocument) {
        tabBar.refresh(.document(document))
        if document === selected { updateSelectedTitle() }
    }

    static func handleRenamedURL(_ oldURL: URL, to newURL: URL, isDirectory: Bool) {
        let oldStd = oldURL.standardizedFileURL.resolvingSymlinksInPath()
        let oldComponents = oldStd.pathComponents

        func mappedURL(for candidate: URL?) -> URL? {
            guard let candidate else { return nil }
            let std = candidate.standardizedFileURL.resolvingSymlinksInPath()
            if !isDirectory {
                return std == oldStd ? newURL : nil
            }
            let components = std.pathComponents
            guard components.starts(with: oldComponents) else { return nil }
            return components.dropFirst(oldComponents.count).reduce(newURL) { $0.appendingPathComponent($1) }
        }

        for case let document as MarkdownDocument in NSDocumentController.shared.documents {
            if let updated = mappedURL(for: document.fileURL) {
                document.fileURL = updated
            }
        }
        for workspace in open {
            var changed = false
            for tab in workspace.tabs {
                if let unread = tab.unread, let updated = mappedURL(for: unread.url) {
                    unread.url = updated
                    workspace.tabBar.refresh(tab)
                    changed = true
                }
            }
            if changed { workspace.updateSelectedTitle() }
        }
    }

    static func handleTrashedURL(_ url: URL, isDirectory: Bool) {
        let targetStd = url.standardizedFileURL.resolvingSymlinksInPath()
        let targetComponents = targetStd.pathComponents

        func matches(_ candidate: URL?) -> Bool {
            guard let candidate else { return false }
            let std = candidate.standardizedFileURL.resolvingSymlinksInPath()
            if !isDirectory { return std == targetStd }
            return std.pathComponents.starts(with: targetComponents)
        }

        for workspace in open {
            let tabsToClose = workspace.tabs.filter { tab in
                if let doc = tab.document {
                    return matches(doc.fileURL) && !doc.isDocumentEdited && !doc.hasUnautosavedChanges && !doc.hasWorkspaceComposition
                }
                if let unread = tab.unread {
                    return matches(unread.url)
                }
                return false
            }
            if !tabsToClose.isEmpty {
                workspace.closingTabs = true
                for tab in tabsToClose where tab.workspace === workspace { tab.close() }
                workspace.closingTabs = false
            }
        }
    }

    private func updateSelectedTitle() {
        guard let tab = selectedTab else { return }
        let title = tab.displayName
        let url = tab.url
        let titleChanged = titleText != title || titleURL != url
        if titleChanged {
            titleText = title
            titleURL = url
            host.title = title
            host.representedURL = url
            titleView.setTitle(title, file: url)
        }
        let edited = tab.isEdited
        let editChanged = host.isDocumentEdited != edited
        if editChanged { host.isDocumentEdited = edited }
        let folderTab = tab.document?.sessionFolder != nil || tab.folder != nil
        if host.isExcludedFromWindowsMenu != folderTab { host.isExcludedFromWindowsMenu = folderTab }
        titleView.setEdited(edited)
        if titleCommands != nil, titleChanged || editChanged { fitTitleCommands() }
        sidebarButton?.isEnabled = tab.document != nil
        sourceButton?.isEnabled = tab.document != nil
    }

    private func reloadTabs(revealSelected: Bool = true) {
        tabBar.reload(tabs: tabs, selected: selectedTab?.identity, revealSelected: revealSelected)
    }

    private func scheduleTrimming() {
        retention?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.trimPresentations() }
        retention = task
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(2), execute: task)
    }

    private func trimPresentations() {
        guard host.isMiniaturized, host.attachedSheet == nil else { return }
        fileTree = nil
        for document in documents {
            let active = document === selected
            if active, !leaveEditor(document) { continue }
            if document.releaseWorkspacePresentation(), active {
                host.initialFirstResponder = nil
                detachPresentedPage()
            }
        }
    }

    private func detachPresentedPage() {
        guard let root = host.contentViewController else { return }
        for child in root.children {
            (child as? WorkspaceEditorSplit)?.clear()
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        cancelPendingSelection()
        selectedTab?.suspendPresentation()
        (host.contentViewController?.children.first as? WorkspaceEditorSplit)?.sidebarHost.removeUnclaimedTree()
        scheduleTrimming()
    }

    func windowDidDeminiaturize(_ notification: Notification) { installSelectedPresentation() }
    func windowDidBecomeMain(_ notification: Notification) { selected?.checkForExternalModificationIfNeeded() }
    func windowDidResize(_ notification: Notification) { fitTitleCommands() }

    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions)
        -> NSApplication.PresentationOptions {
        proposedOptions.subtracting(.autoHideToolbar)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if pendingWindowClose { return true }
        requestClose(tabs)
        return false
    }

    func windowWillClose(_ notification: Notification) {
        cancelPendingSelection()
        retention?.cancel()
        Self.open.removeAll { $0 === self }
    }

    func reviewEditsBeforeOpening(_ urls: [URL], automaticallySave: Bool = false, completion: @escaping (Bool) -> Void) {
        guard let document = selected, document.isDocumentEdited || document.hasUnautosavedChanges || document.hasWorkspaceComposition else {
            completion(true)
            return
        }
        if let current = document.fileURL?.standardizedFileURL.resolvingSymlinksInPath(),
           urls.allSatisfy({ $0.standardizedFileURL.resolvingSymlinksInPath() == current }) {
            completion(true)
            return
        }
        guard canChangeTab, leaveEditor(document) else { completion(false); return }
        document.finishEditingBeforeOpen()
        openingReview = completion
        if automaticallySave, document.fileURL != nil, document.isDocumentEdited {
            document.saveBeforeSidebarSwitch { [weak self, weak document] error in
                guard let self, let document else { return }
                self.finishOpeningReview(document, approved: error == nil)
                if let error { self.host.presentError(error) }
            }
            return
        }

        let alert = saveChangesAlert(for: document, message: "Save changes before opening another item?")
        alert.beginSheetModal(for: host) { [weak self, weak document] response in
            DispatchQueue.main.async {
                guard let self, let document, self.selected === document else { return }
                switch response {
                case .alertFirstButtonReturn:
                    document.save(withDelegate: self, didSave: #selector(self.didSaveBeforeOpening(_:didSave:contextInfo:)), contextInfo: nil)
                case .alertThirdButtonReturn:
                    do {
                        try document.discardUnsavedChanges()
                        self.finishOpeningReview(document, approved: true)
                    } catch {
                        self.finishOpeningReview(document, approved: false)
                        self.host.presentError(error)
                    }
                default:
                    self.finishOpeningReview(document, approved: false)
                }
            }
        }
    }

    @objc private func didSaveBeforeOpening(_ document: NSDocument, didSave: Bool, contextInfo: UnsafeMutableRawPointer?) {
        guard let document = document as? MarkdownDocument else { return }
        finishOpeningReview(document, approved: didSave)
    }

    private func finishOpeningReview(_ document: MarkdownDocument, approved: Bool) {
        let completion = openingReview
        openingReview = nil
        let isCurrent = selected === document
        if isCurrent { document.restoreWorkspaceEditorFocus(in: host) }
        completion?(approved && isCurrent)
    }

    func requestClose(_ targets: [MarkdownDocument]) { requestClose(targets.map(WorkspaceTab.document)) }

    func requestClose(_ targets: [WorkspaceTab]) {
        guard canChangeTab, !targets.isEmpty else { return }
        cancelPendingSelection()
        closeAnchor = selectedTab
        closeQueue = targets[...]
        reviewNext()
    }

    private func reviewNext() {
        while let tab = closeQueue.popFirst() {
            guard tab.workspace === self else { continue }
            if let document = tab.document,
               document.isDocumentEdited || document.hasUnautosavedChanges || document.hasWorkspaceComposition {
                guard select(document), leaveEditor(document) else { finishClose(approved: false); return }
                reviewing = document
                confirmCloseChanges(document)
                return
            }
            closeApproved.append(tab)
        }
        finishClose(approved: true)
    }

    private func saveChangesAlert(for document: MarkdownDocument, message: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = L10n.format("Save changes to “%@”?", document.displayName)
        alert.informativeText = L10n.text(message)
        alert.addButton(withTitle: L10n.text("Save"))
        alert.addButton(withTitle: L10n.text("Cancel")).keyEquivalent = "\u{1b}"
        let discard = alert.addButton(withTitle: L10n.text("Don’t Save"))
        discard.hasDestructiveAction = true
        return alert
    }

    private func confirmCloseChanges(_ document: MarkdownDocument) {
        let alert = NSAlert()
        alert.messageText = L10n.format("Save changes to “%@”?", document.displayName)
        alert.informativeText = L10n.text("Unsaved changes will be lost if you close the document.")
        alert.addButton(withTitle: L10n.text("Save"))
        alert.addButton(withTitle: L10n.text("Save As…"))
        let discard = alert.addButton(withTitle: L10n.text("Discard"))
        discard.hasDestructiveAction = true
        alert.addButton(withTitle: L10n.text("Cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: host) { [weak self, weak document] response in
            guard let self, let document, self.reviewing === document else { return }
            switch response {
            case .alertFirstButtonReturn:
                document.save(withDelegate: self, didSave: #selector(self.reviewed(_:shouldClose:contextInfo:)), contextInfo: nil)
            case .alertSecondButtonReturn:
                document.runModalSavePanel(for: .saveAsOperation, delegate: self,
                                           didSave: #selector(self.reviewed(_:shouldClose:contextInfo:)), contextInfo: nil)
            case .alertThirdButtonReturn:
                document.discardChangesBeforeClosing()
                self.reviewed(document, shouldClose: true, contextInfo: nil)
            default:
                self.reviewed(document, shouldClose: false, contextInfo: nil)
            }
        }
    }

    @objc private func reviewed(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        guard let document = document as? MarkdownDocument, reviewing === document else { return }
        DispatchQueue.main.async { [weak self, weak document] in
            guard let self, let document, self.reviewing === document else { return }
            self.reviewing = nil
            if shouldClose {
                self.closeApproved.append(.document(document))
                self.reviewNext()
            } else {
                self.finishClose(approved: false)
            }
        }
    }

    private func finishClose(approved: Bool) {
        let anchor = closeAnchor
        let oldIndex = anchor.flatMap { index(of: $0) } ?? 0
        closeAnchor = nil
        closeQueue = []
        let targets = closeApproved
        closeApproved = []
        if approved {
            host.makeFirstResponder(nil)
            closingTabs = true
            for tab in targets where tab.workspace === self { tab.close() }
            closingTabs = false
        }
        if let anchor, anchor.workspace === self {
            select(anchor)
        } else if selectedTab == nil {
            selectLoadedTab(near: oldIndex)
        }
        selected?.restoreWorkspaceEditorFocus(in: host)
    }

    func remove(_ document: MarkdownDocument) { remove(.document(document)) }

    func remove(_ tab: WorkspaceTab) {
        guard let index = index(of: tab) else { return }
        if pendingSelection?.tab.identity == tab.identity ||
            (tab.unread != nil && readingSelection?.file === tab.unread) {
            cancelPendingSelection()
        }
        tab.setWorkspace(nil)
        tabs.remove(at: index)
        recentPresentations.removeAll { $0.identity == tab.identity }
        if selectedTab?.identity == tab.identity {
            selectedTab = nil
            host.initialFirstResponder = nil
            if closingTabs { detachPresentedPage() }
            else { selectLoadedTab(near: index) }
        }
        if tabs.isEmpty {
            pendingWindowClose = true
            host.close()
        } else {
            reloadTabs()
        }
    }

    private func selectLoadedTab(near index: Int) {
        let split = min(index, tabs.count)
        if let next = tabs.dropFirst(split).first(where: { $0.unread == nil }) ??
                      tabs.prefix(split).last(where: { $0.unread == nil }) {
            select(next)
        } else {
            detachPresentedPage()
            host.representedURL = nil
            host.title = ""
            host.isDocumentEdited = false
            titleText = nil
            titleURL = nil
            titleView.setTitle("", file: nil)
            titleView.setEdited(false)
            sidebarButton?.isEnabled = false
            sourceButton?.isEnabled = false
        }
    }

    func move(_ document: MarkdownDocument, to target: DocumentWorkspace?, index: Int? = nil) {
        move(.document(document), to: target, index: index)
    }

    func move(_ tab: WorkspaceTab, to target: DocumentWorkspace?, index: Int? = nil, at point: NSPoint? = nil) {
        guard tab.workspace === self, canChangeTab, let oldIndex = self.index(of: tab) else { return }
        if target === self {
            guard let index else { return }
            let boundary = min(max(0, index), tabs.count)
            let newIndex = boundary > oldIndex ? boundary - 1 : boundary
            guard newIndex != oldIndex else { return }
            tabs.remove(at: oldIndex)
            tabs.insert(tab, at: newIndex)
            reloadTabs(revealSelected: false)
            return
        }
        if let target, !target.canChangeTab { return }
        if target == nil && tabs.count == 1 { return }
        if selectedTab?.identity == tab.identity && !leaveEditor(tab.document) { return }
        var frame = host.frame
        if let point {
            frame.origin = NSPoint(x: point.x - min(240, frame.width / 2), y: point.y - frame.height + 45)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
                frame = host.constrainFrameRect(frame, to: screen)
            }
        }
        tab.suspendPresentation()
        remove(tab)
        let destination = target ?? DocumentWorkspace(frame: frame)
        tab.setWorkspace(destination)
        let insertion = min(index ?? destination.tabs.count, destination.tabs.count)
        destination.tabs.insert(tab, at: insertion)
        if tab.unread == nil { destination.show(tab) }
        else { destination.host.makeKeyAndOrderFront(nil) }
        if destination.selectedTab?.identity != tab.identity { destination.reloadTabs() }
    }

    func tabDrop(at point: NSPoint) -> (DocumentWorkspace, Int)? {
        guard host.isVisible, !host.isMiniaturized else { return nil }
        let inWindow = host.convertPoint(fromScreen: point)
        let local = tabBar.convert(inWindow, from: nil)
        guard tabBar.bounds.contains(local), !tabBar.isHidden else { return nil }
        return (self, tabBar.insertionIndex(at: local))
    }

    func selectRelative(_ offset: Int) {
        guard !tabs.isEmpty else { return }
        let current = pendingSelection?.tab ?? readingSelection.map { .unread($0.file) } ?? selectedTab
        guard let current, let index = index(of: current) else {
            if let next = offset > 0 ? tabs.first : tabs.last { requestTabSelection(next) }
            return
        }
        requestTabSelection(tabs[(index + offset + tabs.count) % tabs.count])
    }

    @objc func newTab(_ sender: Any?) {
        guard canChangeTab else { return }
        do {
            let document = try NSDocumentController.shared.openUntitledDocumentAndDisplay(false)
            if let markdown = document as? MarkdownDocument { add(markdown) }
        } catch {
            NSApp.presentError(error)
        }
    }

    @objc func showAllTabs(_ sender: Any?) { tabBar.showAll(sender) }

    private static let sidebar = NSToolbarItem.Identifier("DocumentSidebar")
    private static let title = NSToolbarItem.Identifier("DocumentTitle")
    private static let source = NSToolbarItem.Identifier("DocumentSourceMode")

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.sidebar, Self.title, .flexibleSpace, Self.source]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        if identifier == Self.title {
            item.view = titleView
            item.visibilityPriority = .user
            return item
        }
        let isSidebar = identifier == Self.sidebar
        let button = titleButton(isSidebar)
        let label = button.title
        item.label = label
        item.toolTip = label
        item.isNavigational = isSidebar
        item.isBordered = false
        item.view = button
        return item
    }

    private func titleButton(_ isSidebar: Bool) -> NSButton {
        let label = L10n.text(isSidebar ? "Toggle Sidebar" : "Source Code Mode")
        let symbol = isSidebar ? "sidebar.leading" : "chevron.left.forwardslash.chevron.right"
        let action = isSidebar ? #selector(toggleSidebar(_:)) : #selector(toggleSource(_:))
        let button = IconButton(title: label, target: self, action: action)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        button.imagePosition = button.image == nil ? .noImage : .imageOnly
        button.isBordered = false
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 26).isActive = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
        if isSidebar { sidebarButton = button } else { sourceButton = button }
        return button
    }

    // Keep native titlebar controls without asking AppKit to install and
    // reflow an additional toolbar for this fixed set of commands.
    private func installTitleCommands() {
        func add(_ views: [NSView], at edge: NSLayoutConstraint.Attribute) -> NSStackView {
            let stack = NSStackView(views: views)
            stack.alignment = .centerY
            stack.spacing = 0
            stack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
            stack.frame.size = NSSize(width: stack.fittingSize.width, height: 28)
            let controller = NSTitlebarAccessoryViewController()
            controller.layoutAttribute = edge
            controller.view = stack
            host.addTitlebarAccessoryViewController(controller)
            return stack
        }
        titleCommands = add([titleButton(true), titleView], at: .leading)
        _ = add([titleButton(false)], at: .trailing)
    }

    private func fitTitleCommands() {
        titleView.fit(in: host)
        guard let stack = titleCommands else { return }
        let width = ceil(stack.fittingSize.width)
        if stack.frame.width != width { stack.setFrameSize(NSSize(width: width, height: stack.frame.height)) }
    }

    @objc private func toggleSidebar(_ sender: Any?) { selected?.toggleSidebar(sender) }
    @objc private func toggleSource(_ sender: Any?) { selected?.toggleEditorSource(sender) }
}
