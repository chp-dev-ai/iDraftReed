import AppKit

@MainActor
final class DocumentSidebar: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    enum Mode: String {
        case outline = "Outline"
        case documents = "Documents"
        case files = "File Tree"
        case search = "Search"

        @MainActor private static var icons: [String: NSImage] = [:]

        @MainActor var icon: NSImage {
            let label = L10n.text(rawValue)
            if let cached = Self.icons[label] { return cached }
            let symbol: String
            switch self {
            case .outline: symbol = "list.bullet.indent"
            case .documents: symbol = "doc.on.doc"
            case .files: symbol = "folder"
            case .search: symbol = "magnifyingglass"
            }
            let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            let configured = image?.withSymbolConfiguration(configuration) ?? image ?? NSImage()
            Self.icons[label] = configured
            return configured
        }
    }

    private static let workQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    private let modes: [Mode]
    private let tabs = NSStackView()
    private let searchField = NSSearchField()
    private let title = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let panel = NSView()
    private lazy var scroll = NSScrollView()
    private lazy var table = SidebarTableView()
    private var tableConfigured = false
    private let drop: ([URL], NSWindow?) -> Void
    private let snapshots: () -> [URL: String]
    enum OutlineInput {
        case pending
        case headings([DocumentHeadings.Heading])
        case source(String)
    }

    private struct DocumentActions {
        let openFile: (URL, Mode, NSWindow?) -> Void
        let openHit: (DirectorySearch.Hit, String, NSWindow?) -> Void
        let workspace: (() -> DocumentWorkspace?)?
        let documentFile: (() -> URL?)?
        let outlineInput: (() -> OutlineInput)?
        let jump: ((Int) -> Void)?
    }

    private var actions: DocumentActions
    private var root: URL?
    private var browser: FolderBrowser?
    private var savedFileTree: FolderBrowser.NavigationState?
    private var headings: [DocumentHeadings.Heading] = []
    private var hits: [DirectorySearch.Hit] = []
    private struct ListPosition {
        let origin: NSPoint
        let selection: [URL]
    }
    private var pendingListPosition: ListPosition?
    private var listPosition: ListPosition {
        pendingListPosition ?? ListPosition(origin: scroll.contentView.bounds.origin,
            selection: table.selectedRowIndexes.compactMap { files.indices.contains($0) ? files[$0] : nil })
    }
    private var files: [URL] = []
    private var previews: [URL: String] = [:]
    private var previewed: Set<URL> = []
    private var previewWork: BlockOperation?
    private var previewSchedule: DispatchWorkItem?
    private var work: BlockOperation?
    private var scheduled: DispatchWorkItem?
    private var revision = 0
    private var active = true
    private var foreground = true
    private var headingsAreCurrent = false
    private var showsHiddenFiles = AppPreferences.showsHiddenFiles
    private var themeBackground = EditorTheme.palette(for: AppPreferences.theme).background
    private(set) var mode: Mode

    init(drop: @escaping ([URL], NSWindow?) -> Void, openFile: @escaping (URL, Mode, NSWindow?) -> Void,
         openHit: @escaping (DirectorySearch.Hit, String, NSWindow?) -> Void,
         snapshots: @escaping () -> [URL: String], initialMode: Mode? = nil,
         workspace: (() -> DocumentWorkspace?)? = nil, documentFile: (() -> URL?)? = nil,
         outlineInput: (() -> OutlineInput)? = nil, jump: ((Int) -> Void)? = nil) {
        actions = DocumentActions(openFile: openFile, openHit: openHit, workspace: workspace,
                                  documentFile: documentFile, outlineInput: outlineInput, jump: jump)
        self.drop = drop
        self.snapshots = snapshots
        foreground = workspace == nil
        modes = outlineInput == nil ? [.documents, .files, .search] : [.outline, .documents, .files, .search]
        mode = initialMode ?? (outlineInput == nil ? .files : .outline)
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])

        tabs.alignment = .centerY
        tabs.distribution = .fillEqually
        tabs.spacing = 6
        for (index, mode) in modes.enumerated() {
            let label = L10n.text(mode.rawValue)
            let button = SidebarModeButton()
            button.image = mode.icon
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.setButtonType(.pushOnPushOff)
            button.target = self
            button.action = #selector(changeMode(_:))
            button.tag = index
            button.toolTip = label
            button.setAccessibilityLabel(label)
            tabs.addArrangedSubview(button)
            button.heightAnchor.constraint(equalToConstant: 32).isActive = true
        }
        updateTabs()

        searchField.delegate = self
        searchField.placeholderString = L10n.text("Search Markdown Files")
        searchField.setAccessibilityLabel(L10n.text("Search Markdown Files"))
        searchField.target = self
        searchField.action = #selector(activateSearchResult(_:))

        status.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.setContentHuggingPriority(.required, for: .vertical)

        title.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        title.textColor = .secondaryLabelColor
        let controls = NSStackView(views: [tabs, title, searchField, status])
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.spacing = 10

        addSubview(controls)
        addSubview(panel)
        controls.translatesAutoresizingMaskIntoConstraints = false
        panel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            controls.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            tabs.trailingAnchor.constraint(equalTo: controls.trailingAnchor),
            searchField.trailingAnchor.constraint(lessThanOrEqualTo: controls.trailingAnchor),
            status.widthAnchor.constraint(lessThanOrEqualTo: controls.widthAnchor),
            panel.leadingAnchor.constraint(equalTo: leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: trailingAnchor),
            panel.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 8),
            panel.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        updatePane()
    }

    private func prepareTableIfNeeded() {
        guard !tableConfigured else { return }
        tableConfigured = true
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("navigation")))
        table.headerView = nil
        table.style = .sourceList
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(activateRow(_:))
        table.activate = { [weak self] in self?.activate(row: self?.table.selectedRow ?? -1) }
        table.contextMenuProvider = { [weak self] row in self?.documentContextMenu(for: row) }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(documentListScrolled(_:)),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    required init?(coder: NSCoder) { fatalError("DocumentSidebar is created programmatically.") }

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        themeBackground.setFill()
        dirtyRect.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSelectionStyle()
        needsDisplay = true
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        OpenLocations.draggedURLs(sender).isEmpty ? [] : .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = OpenLocations.draggedURLs(sender)
        guard !urls.isEmpty else { return false }
        drop(urls, window)
        return true
    }

    func setRoot(_ url: URL?, browser: FolderBrowser? = nil) {
        guard root != url else { return }
        detachSharedFileTree()
        self.root = url
        pendingListPosition = nil
        savedFileTree = nil
        self.browser = browser
        if active && mode != .outline { updatePane() }
    }

    func show(_ mode: Mode) {
        guard modes.contains(mode) else { return }
        if self.mode != mode || !active {
            pendingListPosition = nil
            self.mode = mode
            updateTabs()
            active = true
            updatePane()
        }
        if mode == .search { window?.makeFirstResponder(searchField) }
    }

    func applyNavigationPreferences() {
        let background = EditorTheme.palette(for: AppPreferences.theme).background
        if themeBackground != background {
            themeBackground = background
            needsDisplay = true
        }
        guard showsHiddenFiles != AppPreferences.showsHiddenFiles else { return }
        showsHiddenFiles = AppPreferences.showsHiddenFiles
        detachSharedFileTree()
        browser = nil
        if active && mode != .outline { updatePane() }
    }

    var fileTreeState: FolderBrowser.NavigationState? {
        mode == .files ? browser?.navigationState ?? savedFileTree : nil
    }

    func restoreFileTree(_ state: FolderBrowser.NavigationState, for file: URL) {
        guard mode == .files else { return }
        if let browser {
            browser.restore(state, selecting: file)
        } else {
            savedFileTree = state
        }
    }

    // Both controllers have stopped their document-specific work before exchanging views.
    func reuseMountedView(for incoming: DocumentSidebar) -> Bool {
        guard !foreground, !incoming.foreground, active, incoming.active,
              root != nil, root == incoming.root, mode == incoming.mode,
              mode == .files || mode == .documents else { return false }
        swap(&actions, &incoming.actions)
        swap(&savedFileTree, &incoming.savedFileTree)
        let oldQuery = searchField.stringValue
        searchField.stringValue = incoming.searchField.stringValue
        incoming.searchField.stringValue = oldQuery
        if mode == .documents {
            incoming.copyDocumentList(from: self)
            let outgoingPosition = listPosition
            pendingListPosition = incoming.listPosition
            incoming.pendingListPosition = outgoingPosition
        }
        return true
    }

    private func restoreListPositionIfNeeded() {
        guard mode == .documents, foreground, !files.isEmpty,
              scroll.contentView.bounds.height > 0, let position = pendingListPosition else { return }
        pendingListPosition = nil
        let selected = IndexSet(position.selection.compactMap { files.firstIndex(of: $0) })
        if table.selectedRowIndexes != selected { table.selectRowIndexes(selected, byExtendingSelection: false) }
        if scroll.contentView.bounds.origin != position.origin {
            scroll.contentView.scroll(to: position.origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    func copyDocumentList(from origin: DocumentSidebar, inheritPosition: Bool = false) {
        guard mode == .documents, origin.mode == .documents, root == origin.root,
              !origin.files.isEmpty else { return }
        defer {
            if inheritPosition {
                pendingListPosition = origin.listPosition
                restoreListPositionIfNeeded()
            }
        }
        guard files.isEmpty else { return }
        files = origin.files
        previews = origin.previews
        previewed = origin.previewed
        table.reloadData()
        schedulePreviews()
        status.stringValue = origin.status.stringValue
        status.isHidden = origin.status.isHidden
    }

    func resume() {
        if !active { show(mode) }
    }

    func stop() {
        active = false
        pendingListPosition = nil
        detachSharedFileTree()
        cancelWork()
        cancelPreviews()
        headings = []
        hits = []
        files = []
        previews = [:]
        previewed = []
        if tableConfigured { table.reloadData() }
    }

    func reveal(_ file: URL) {
        show(.files)
        browser?.reveal(file)
    }

    func sourceChanged(waitingForLayout: Bool = false) {
        headingsAreCurrent = false
        if active && foreground && mode == .outline {
            if waitingForLayout { cancelWork() } else { updateHeadings() }
        }
        if active && foreground && mode == .documents { schedulePreviews(refresh: true) }
    }

    func outlineChanged() {
        if active && foreground && mode == .outline { updateHeadings() }
    }

    func setForeground(_ foreground: Bool) {
        guard self.foreground != foreground else { return }
        self.foreground = foreground
        if !foreground {
            detachSharedFileTree(keepMounted: true)
            cancelWork()
            cancelPreviews()
        } else if active {
            switch mode {
            case .outline: updateHeadings()
            case .documents:
                restoreListPositionIfNeeded()
                updateDocuments()
            case .search: updateSearch()
            case .files: presentFileTree()
            }
        }
    }

    private func displayHeadings(_ next: [DocumentHeadings.Heading]) {
        headingsAreCurrent = true
        if headings != next {
            headings = next
            table.reloadData()
        }
        report(headings.isEmpty ? "No headings" : nil)
    }

    @objc private func changeMode(_ sender: NSButton) {
        guard modes.indices.contains(sender.tag) else { return }
        show(modes[sender.tag])
        updateTabs()
    }

    private func updateTabs() {
        for case let button as NSButton in tabs.arrangedSubviews {
            let isCurrent = modes[button.tag] == mode
            button.state = isCurrent ? .on : .off
            button.contentTintColor = isCurrent ? EditorTheme.navigationAccent : .secondaryLabelColor
        }
    }

    private func updateSelectionStyle() {
        guard tableConfigured else { return }
        let style: NSTableView.SelectionHighlightStyle =
            mode == .outline && !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? .none : .regular
        if table.selectionHighlightStyle != style { table.selectionHighlightStyle = style }
    }

    private func updatePane() {
        cancelWork()
        cancelPreviews()
        headings = []
        hits = []
        files = []
        previews = [:]
        previewed = []
        if tableConfigured { table.reloadData() }
        if mode != .files { detachSharedFileTree() }
        panel.subviews.forEach { $0.removeFromSuperview() }
        title.stringValue = L10n.text(mode.rawValue)
        searchField.isHidden = mode != .search
        report(nil)
        switch mode {
        case .files:
            presentFileTree()
        case .outline, .documents, .search:
            prepareTableIfNeeded()
            updateSelectionStyle()
            table.setAccessibilityLabel(L10n.text(mode == .search ? "Search Results" : mode.rawValue))
            table.rowHeight = mode == .outline ? 27 : (mode == .documents ? 58 : 44)
            fill(with: scroll, in: panel)
            switch mode {
            case .outline: updateHeadings()
            case .documents: updateDocuments()
            case .search: updateSearch()
            case .files: break
            }
        }
    }

    private func presentFileTree() {
        guard let root else { report("Save the document to browse its folder."); return }
        guard foreground || actions.workspace == nil else { return }
        do {
            if browser == nil {
                let open: (URL) -> Void = { [weak self] in self?.actions.openFile($0, .files, self?.window) }
                if let workspace = actions.workspace?() {
                    browser = try workspace.folderBrowser(for: root, drop: drop, openFile: open)
                } else {
                    browser = try FolderBrowser(root: root, drop: drop, openFile: open)
                }
            }
            guard let browser else { return }
            if let host = superview as? WorkspaceSidebarHost {
                host.display(browser, in: panel)
            } else if browser.superview !== panel {
                fill(with: browser, in: panel)
            }
            if let file = actions.documentFile?() {
                if let savedFileTree { browser.restore(savedFileTree, selecting: file) }
                else { browser.reveal(file) }
            }
            savedFileTree = nil
        } catch {
            report("The folder could not be opened.")
        }
    }

    override func layout() {
        super.layout()
        restoreListPositionIfNeeded()
        (superview as? WorkspaceSidebarHost)?.alignFileTree()
    }

    private func detachSharedFileTree(keepMounted: Bool = false) {
        guard actions.workspace != nil, let browser else { return }
        savedFileTree = browser.navigationState
        if let host = browser.superview as? WorkspaceSidebarHost {
            host.release(browser, keepMounted: keepMounted)
        } else {
            browser.removeFromSuperview()
        }
        self.browser = nil
    }

    private func fill(with view: NSView, in parent: NSView) {
        parent.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            view.topAnchor.constraint(equalTo: parent.topAnchor),
            view.bottomAnchor.constraint(equalTo: parent.bottomAnchor)
        ])
    }

    private func report(_ key: String?) {
        status.stringValue = key.map(L10n.text) ?? ""
        status.isHidden = key == nil
    }

    private func updateDocuments() {
        guard foreground else { return }
        guard let root else { report("Save the document to browse its folder."); return }
        if files.isEmpty { report("Loading documents…") }
        let showsHiddenFiles = self.showsHiddenFiles
        enqueue { operation in
            let result = DirectorySearch.documents(in: root, showsHiddenFiles: showsHiddenFiles) { operation.isCancelled }
            return { sidebar in
                if sidebar.files != result.files {
                    sidebar.files = result.files
                    sidebar.table.reloadData()
                }
                sidebar.restoreListPositionIfNeeded()
                sidebar.schedulePreviews(refresh: true)
                sidebar.report(result.limited ? "Some documents could not be listed." :
                               (result.files.isEmpty ? "No Markdown documents" : nil))
            }
        }
    }

    @objc private func documentListScrolled(_ notification: Notification) { schedulePreviews() }

    private func cancelPreviews() {
        previewSchedule?.cancel()
        previewSchedule = nil
        previewWork?.cancel()
        previewWork = nil
    }

    private func schedulePreviews(refresh: Bool = false) {
        guard active, foreground, mode == .documents else { return }
        if refresh { previewed.removeAll() }
        cancelPreviews()
        let work = DispatchWorkItem { [weak self] in self?.loadVisiblePreviews() }
        previewSchedule = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80), execute: work)
    }

    private func loadVisiblePreviews() {
        let visible = table.rows(in: table.visibleRect)
        guard visible.location != NSNotFound, visible.length > 0, visible.location < files.count else { return }
        let end = min(files.count, NSMaxRange(visible) + 2)
        let rows = (visible.location..<end).filter {
            let file = files[$0]
            return !previewed.contains(file) && DocumentWorkspace.unreadTab(for: file) == nil
        }
        guard !rows.isEmpty else { return }
        let urls = rows.map { files[$0] }
        let snapshots = self.snapshots()
        let revision = self.revision
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation else { return }
            var loaded: [(URL, String?)] = []
            for url in urls {
                guard !operation.isCancelled else { return }
                loaded.append((url, DirectorySearch.preview(of: url, snapshot: snapshots[url.standardizedFileURL])))
            }
            DispatchQueue.main.async { [weak self, weak operation, loaded] in
                guard let self, let operation, !operation.isCancelled, self.revision == revision,
                      self.previewWork === operation, self.foreground, self.mode == .documents else { return }
                var changes = IndexSet()
                for (row, entry) in zip(rows, loaded) where self.files.indices.contains(row) && self.files[row] == entry.0 {
                    self.previewed.insert(entry.0)
                    if self.previews[entry.0] != entry.1 {
                        self.previews[entry.0] = entry.1
                        changes.insert(row)
                    }
                }
                if self.previews.count > 80 {
                    let visibleFiles = Set(urls)
                    self.previews = self.previews.filter { visibleFiles.contains($0.key) }
                    self.previewed.formIntersection(visibleFiles)
                }
                if !changes.isEmpty { self.table.reloadData(forRowIndexes: changes, columnIndexes: IndexSet(integer: 0)) }
                self.previewWork = nil
            }
        }
        previewWork = operation
        Self.workQueue.addOperation(operation)
    }

    private func updateHeadings() {
        cancelWork()
        guard foreground, let outlineInput = actions.outlineInput else { return }
        switch outlineInput() {
        case .pending:
            headingsAreCurrent = false
        case .headings(let headings):
            displayHeadings(headings)
        case .source(let source):
            if source.isEmpty {
                displayHeadings([])
                return
            }
            guard source.utf16.count <= MarkdownLiveLayout.maximumLength else {
                displayHeadings([])
                report("This document is too large to show its outline.")
                return
            }
            enqueue { operation in
                guard !operation.isCancelled else { return nil }
                let headings = DocumentHeadings.read(source)
                return { sidebar in sidebar.displayHeadings(headings) }
            }
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        updateSearch()
    }

    private var query: String { searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func updateSearch() {
        cancelWork()
        hits = []
        table.reloadData()
        guard let root else { report("Save the document to search its folder."); return }
        let query = self.query
        guard !query.isEmpty else { report(nil); return }
        report("Searching…")
        let snapshots = self.snapshots()
        let showsHiddenFiles = self.showsHiddenFiles
        enqueue { operation in
            let result = DirectorySearch.run(root: root, query: query, snapshots: snapshots, showsHiddenFiles: showsHiddenFiles) { operation.isCancelled }
            return { sidebar in
                sidebar.hits = result.hits
                sidebar.table.reloadData()
                if result.limited || result.unavailable {
                    sidebar.report("Some files could not be searched or exceeded the search limits.")
                } else {
                    sidebar.report(result.hits.isEmpty ? "No results" : nil)
                }
            }
        }
    }

    private func cancelWork() {
        revision += 1
        scheduled?.cancel()
        scheduled = nil
        work?.cancel()
        work = nil
    }

    private func enqueue(_ load: @escaping (BlockOperation) -> ((DocumentSidebar) -> Void)?) {
        guard foreground else { return }
        let revision = self.revision
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak operation, weak self] in
            guard let operation, !operation.isCancelled, let apply = load(operation) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active, self.revision == revision else { return }
                apply(self)
            }
        }
        work = operation
        let start = DispatchWorkItem { [weak operation] in
            if let operation, !operation.isCancelled { Self.workQueue.addOperation(operation) }
        }
        scheduled = start
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(180), execute: start)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        switch mode {
        case .outline: headings.count
        case .documents: files.count
        case .search: hits.count
        case .files: 0
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        mode == .outline ? OutlineRowView() : nil
    }

    private static let outlineCellID = NSUserInterfaceItemIdentifier("OutlineCell")
    private static let entryCellID = NSUserInterfaceItemIdentifier("SidebarEntryCell")

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if mode == .outline {
            let heading = headings[row]
            let cell: NSStackView
            let label: NSTextField
            if let reused = tableView.makeView(withIdentifier: Self.outlineCellID, owner: self) as? NSStackView,
               let field = reused.arrangedSubviews.first as? NSTextField {
                cell = reused
                label = field
            } else {
                label = NSTextField(labelWithString: "")
                label.lineBreakMode = .byTruncatingTail
                cell = NSStackView(views: [label])
                cell.identifier = Self.outlineCellID
            }
            label.stringValue = heading.title
            label.setAccessibilityLabel(L10n.format("Heading level %d: %@", heading.level, heading.title))
            cell.edgeInsets.left = CGFloat(heading.level - 1) * 12
            return cell
        }
        let titleText: String
        let subtitle: String?
        if mode == .documents {
            let file = files[row]
            if let root {
                let rootParts = root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
                let fileParts = file.standardizedFileURL.resolvingSymlinksInPath().pathComponents
                if fileParts.starts(with: rootParts), fileParts.count > rootParts.count {
                    titleText = fileParts.dropFirst(rootParts.count).joined(separator: "/")
                } else {
                    titleText = file.lastPathComponent
                }
            } else {
                titleText = file.lastPathComponent
            }
            subtitle = previews[file]
        } else {
            let hit = hits[row]
            titleText = hit.line.map { "\(hit.path):\($0)" } ?? hit.path
            subtitle = hit.snippet
        }
        let cell: NSStackView
        let title: NSTextField
        let detail: NSTextField
        if let reused = tableView.makeView(withIdentifier: Self.entryCellID, owner: self) as? NSStackView,
           reused.arrangedSubviews.count == 2,
           let t = reused.arrangedSubviews[0] as? NSTextField,
           let d = reused.arrangedSubviews[1] as? NSTextField {
            cell = reused
            title = t
            detail = d
        } else {
            title = NSTextField(labelWithString: "")
            title.lineBreakMode = .byTruncatingMiddle
            detail = NSTextField(labelWithString: "")
            detail.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            detail.textColor = .secondaryLabelColor
            detail.lineBreakMode = .byTruncatingTail
            cell = NSStackView(views: [title, detail])
            cell.identifier = Self.entryCellID
            cell.orientation = .vertical
            cell.alignment = .width
            cell.spacing = 1
        }
        title.stringValue = titleText
        if let subtitle {
            detail.stringValue = subtitle
            detail.maximumNumberOfLines = mode == .documents ? 2 : 1
            detail.isHidden = false
        } else {
            detail.stringValue = ""
            detail.isHidden = true
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if mode == .outline { activateOutline(row: table.selectedRow) }
    }

    @objc private func activateSearchResult(_ sender: NSSearchField) {
        guard !hits.isEmpty else { return }
        activate(row: max(0, table.selectedRow))
    }

    @objc private func activateRow(_ sender: NSTableView) {
        if mode == .documents, let event = NSApp.currentEvent,
           event.type == .leftMouseDown || event.type == .leftMouseUp, event.clickCount > 1 { return }
        activate(row: sender.clickedRow)
    }

    private func activate(row: Int) {
        if mode == .outline {
            activateOutline(row: row)
        } else if mode == .documents, files.indices.contains(row) {
            actions.openFile(files[row], .documents, window)
        } else if mode == .search, hits.indices.contains(row) {
            actions.openHit(hits[row], query, window)
        }
    }

    private func activateOutline(row: Int) {
        guard headingsAreCurrent, headings.indices.contains(row),
              table.shouldActivateOutlineRow(row) else { return }
        actions.jump?(headings[row].offset)
    }

    private func documentContextMenu(for row: Int) -> NSMenu? {
        guard mode == .documents, files.indices.contains(row) else { return nil }
        return SidebarFileActions.buildMenu(
            for: files[row],
            isDirectory: false,
            isRoot: false,
            target: self,
            openInFinder: #selector(openDocumentInFinder(_:)),
            copyPath: #selector(copyDocumentPath(_:)),
            newFile: nil,
            rename: #selector(renameDocumentFile(_:)),
            delete: #selector(deleteDocumentFile(_:))
        )
    }

    @objc private func openDocumentInFinder(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        SidebarFileActions.openInFinder(url, isDirectory: false)
    }

    @objc private func copyDocumentPath(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        SidebarFileActions.copyPath(url)
    }

    @objc private func renameDocumentFile(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        SidebarFileActions.promptRename(url, isDirectory: false, window: window) { [weak self] _ in
            self?.updateDocuments()
        }
    }

    @objc private func deleteDocumentFile(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        SidebarFileActions.promptDelete(url, isDirectory: false, window: window) { [weak self] in
            self?.updateDocuments()
        }
    }
}

private final class SidebarModeButton: IconButton {
    override func draw(_ dirtyRect: NSRect) {
        if state == .on {
            let inset = max(2, (bounds.width - 36) / 2)
            let area = bounds.insetBy(dx: inset, dy: 2)
            EditorTheme.navigationAccent.withAlphaComponent(0.15).setFill()
            NSBezierPath(roundedRect: area, xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }
}

private final class OutlineRowView: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? super.interiorBackgroundStyle : .normal
    }

    override var isSelected: Bool {
        didSet { needsDisplay = true }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard isSelected, selectionHighlightStyle == .none else { return }
        let area = bounds.insetBy(dx: 7, dy: 1)
        let accent = EditorTheme.navigationAccent
        accent.withAlphaComponent(0.15).setFill()
        NSBezierPath(roundedRect: area, xRadius: 5, yRadius: 5).fill()
        accent.setFill()
        let marker = NSRect(x: area.minX, y: area.minY + 4, width: 2, height: max(0, area.height - 8))
        NSBezierPath(roundedRect: marker, xRadius: 1, yRadius: 1).fill()
    }
}

private final class SidebarTableView: NSTableView {
    var activate: (() -> Void)?
    var contextMenuProvider: ((Int) -> NSMenu?)?
    private var isTrackingMouseClick = false
    private var activatedOutlineRow: Int?

    override func mouseDown(with event: NSEvent) {
        isTrackingMouseClick = true
        defer {
            isTrackingMouseClick = false
            activatedOutlineRow = nil
        }
        super.mouseDown(with: event)
    }

    func shouldActivateOutlineRow(_ row: Int) -> Bool {
        guard isTrackingMouseClick else { return true }
        // A click can deliver both a selection notification and a table action.
        guard activatedOutlineRow != row else { return false }
        activatedOutlineRow = row
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return contextMenuProvider?(row) ?? super.menu(for: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { activate?() } else { super.keyDown(with: event) }
    }
}
