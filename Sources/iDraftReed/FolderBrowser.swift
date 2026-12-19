import AppKit

@MainActor
final class FolderWorkspacePage: NSViewController {
    weak var workspace: DocumentWorkspace?
    let root: URL
    private let navigation: DocumentSidebar
    private let onClose: () -> Void

    init(root: URL, drop: @escaping ([URL], NSWindow?) -> Void,
         openFile: @escaping (URL, DocumentSidebar.Mode, NSWindow?) -> Void,
         search: @escaping (DirectorySearch.Hit, String, NSWindow?) -> Void,
         snapshots: @escaping () -> [URL: String], onClose: @escaping () -> Void) throws {
        self.root = root
        self.onClose = onClose
        let navigation = DocumentSidebar(
            drop: drop, openFile: openFile, openHit: search, snapshots: snapshots)
        self.navigation = navigation
        super.init(nibName: nil, bundle: nil)
        let browser = try FolderBrowser(root: root, drop: drop, openFile: { [weak self] in
            openFile($0, .files, self?.view.window)
        })
        navigation.setRoot(root, browser: browser)
        view = navigation
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("FolderWorkspacePage is created programmatically.") }

    var displayName: String { root.lastPathComponent.isEmpty ? root.path : root.lastPathComponent }
    var fileTreeState: FolderBrowser.NavigationState? { navigation.fileTreeState }

    func setForeground(_ active: Bool) { navigation.setForeground(active) }
    func reveal(_ file: URL) { navigation.reveal(file) }
    func applyNavigationPreferences() { navigation.applyNavigationPreferences() }

    func close() {
        navigation.stop()
        onClose()
        workspace?.remove(.folder(self))
    }
}

@MainActor
final class FolderBrowser: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    struct NavigationState {
        let expanded: Set<URL>
        let scrollOrigin: NSPoint
    }

    private final class Entry: NSObject {
        let url: URL
        let directory: Bool
        var children: [Entry]? {
            didSet { directories = children?.filter(\.directory) ?? [] }
        }
        private(set) var directories: [Entry] = []

        init(_ url: URL, directory: Bool) {
            self.url = url
            self.directory = directory
        }
    }

    private let root: Entry
    private var openFile: (URL) -> Void
    private var revealing = false
    private var checkedAt = ProcessInfo.processInfo.systemUptime
    private var checkedRevision = DirectoryIndex.shared.treeRevision
    private let outline = FolderOutlineView()
    private let status = NSTextField(labelWithString: "")

    init(root: URL, drop: @escaping ([URL], NSWindow?) -> Void, openFile: @escaping (URL) -> Void) throws {
        self.root = Entry(root, directory: true)
        self.openFile = openFile

        super.init(frame: .zero)
        self.root.children = try entries(in: root)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("folder"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.backgroundColor = .clear
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.rowHeight = 26
        outline.setAccessibilityLabel(L10n.text("Folder Browser"))
        outline.delegate = self
        outline.dataSource = self
        outline.target = self
        outline.doubleAction = #selector(toggleClickedFolder(_:))
        outline.canDoubleClick = { [weak self] row in
            (self?.outline.item(atRow: row) as? Entry)?.directory == true
        }
        outline.dropURLs = drop
        outline.openSelected = { [weak self] in self?.openSelected() }
        outline.contextMenuProvider = { [weak self] item in self?.contextMenu(for: item) }

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false

        status.textColor = .secondaryLabelColor
        let refreshLabel = L10n.text("Refresh")
        let refresh = IconButton(title: "", target: self, action: #selector(refresh(_:)))
        refresh.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: refreshLabel)
            ?? NSImage(named: NSImage.refreshTemplateName)
        refresh.imagePosition = .imageOnly
        refresh.toolTip = refreshLabel
        refresh.setAccessibilityLabel(refreshLabel)
        let footer = NSStackView(views: [status, refresh])
        footer.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        refresh.setContentHuggingPriority(.required, for: .horizontal)
        footer.setContentHuggingPriority(.required, for: .vertical)
        addSubview(scroll)
        addSubview(footer)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        footer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        updateStatus()
    }

    required init?(coder: NSCoder) {
        fatalError("FolderBrowser is created programmatically.")
    }

    func rebind(drop: @escaping ([URL], NSWindow?) -> Void, openFile: @escaping (URL) -> Void) {
        outline.dropURLs = drop
        self.openFile = openFile
    }

    func refreshIfNeeded() {
        let now = ProcessInfo.processInfo.systemUptime
        let revision = DirectoryIndex.shared.treeRevision
        guard revision != checkedRevision || now - checkedAt >= DirectoryIndex.freshness else { return }
        checkedAt = now
        checkedRevision = revision
        guard refreshLoadedEntries(root) else { return }
        let state = navigationState
        let selected = (outline.item(atRow: outline.selectedRow) as? Entry)?.url
        revealing = true
        outline.reloadData()
        revealing = false
        restore(state, selecting: selected)
        updateStatus()
    }

    private func refreshLoadedEntries(_ parent: Entry) -> Bool {
        guard let old = parent.children, let current = try? indexedChildren(in: parent.url) else { return false }
        var changed = !old.elementsEqual(current) { entry, child in
            entry.url == child.url && entry.directory == child.directory
        }
        if changed {
            let existing = Dictionary(uniqueKeysWithValues: old.map { ($0.url, $0) })
            parent.children = current.map { child in
                if let previous = existing[child.url], previous.directory == child.directory { return previous }
                return Entry(child.url, directory: child.directory)
            }
        }
        for child in parent.directories where child.children != nil {
            if refreshLoadedEntries(child) { changed = true }
        }
        return changed
    }

    func reveal(_ file: URL) {
        let components = file.pathComponents
        let rootComponents = root.url.pathComponents
        guard components.starts(with: rootComponents) else { return }
        var current = root
        for component in components.dropFirst(rootComponents.count) {
            guard let child = children(of: current).first(where: { $0.url.lastPathComponent == component }) else { return }
            if child.directory, !outline.isItemExpanded(child) { outline.expandItem(child) }
            current = child
        }
        let row = outline.row(forItem: current)
        if row >= 0 {
            let wasRevealing = revealing
            revealing = true
            defer { revealing = wasRevealing }
            if outline.selectedRow != row { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
            if !outline.visibleRect.contains(outline.rect(ofRow: row)) { outline.scrollRowToVisible(row) }
        }
    }

    var navigationState: NavigationState {
        var expanded: Set<URL> = []
        func collect(in parent: Entry) {
            for entry in parent.directories where outline.isItemExpanded(entry) {
                expanded.insert(entry.url)
                collect(in: entry)
            }
        }
        collect(in: root)
        return NavigationState(expanded: expanded,
                               scrollOrigin: outline.enclosingScrollView?.contentView.bounds.origin ?? .zero)
    }

    func restore(_ state: NavigationState, selecting file: URL?) {
        revealing = true
        defer { revealing = false }
        let current = navigationState
        if current.expanded != state.expanded {
            outline.beginUpdates()
            restoreExpansions(of: root, from: state.expanded)
            outline.endUpdates()
        }
        if let scroll = outline.enclosingScrollView,
           current.scrollOrigin != state.scrollOrigin || current.expanded != state.expanded {
            let clip = scroll.contentView
            var bounds = clip.bounds
            bounds.origin = state.scrollOrigin
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
        }
        if let file { reveal(file) }
    }

    private func restoreExpansions(of parent: Entry, from expanded: Set<URL>) {
        _ = children(of: parent)
        for entry in parent.directories {
            let isExpanded = outline.isItemExpanded(entry)
            if expanded.contains(entry.url) {
                if !isExpanded { outline.expandItem(entry) }
                restoreExpansions(of: entry, from: expanded)
            } else if isExpanded {
                outline.collapseItem(entry)
            }
        }
    }

    private func indexedChildren(in url: URL) throws -> [DirectoryIndex.Child] {
        let hidden = AppPreferences.showsHiddenFiles
        return try DirectoryIndex.shared.tree(.init(url, showsHiddenFiles: hidden)) {
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
            return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys),
                                                               options: hidden ? [] : [.skipsHiddenFiles])
                .compactMap { item -> DirectoryIndex.Child? in
                    guard let info = try? item.resourceValues(forKeys: keys) else { return nil }
                    let directory = info.isDirectory == true && info.isPackage != true && info.isSymbolicLink != true
                    guard directory || (info.isDirectory != true && OpenLocations.isSupportedDocument(item)) else { return nil }
                    return DirectoryIndex.Child(url: item, directory: directory)
                }
                .sorted { lhs, rhs in
                    if lhs.directory != rhs.directory { return lhs.directory }
                    return lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent) == .orderedAscending
                }
        }
    }

    private func entries(in url: URL) throws -> [Entry] {
        try indexedChildren(in: url).map { Entry($0.url, directory: $0.directory) }
    }

    private func children(of entry: Entry) -> [Entry] {
        if let cached = entry.children { return cached }
        do {
            entry.children = try entries(in: entry.url)
        } catch {
            entry.children = []
            status.stringValue = error.localizedDescription
        }
        return entry.children ?? []
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Entry)?.directory == true
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        children(of: (item as? Entry) ?? root).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        children(of: (item as? Entry) ?? root)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let entry = item as? Entry else { return nil }
        let cell = (outlineView.makeView(withIdentifier: FolderBrowserCell.reuseIdentifier, owner: self)
                    as? FolderBrowserCell) ?? FolderBrowserCell()
        cell.update(name: entry.url.lastPathComponent, isDirectory: entry.directory)
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !revealing, let entry = outline.item(atRow: outline.selectedRow) as? Entry,
              !entry.directory else { return }
        openFile(entry.url)
    }

    @objc private func toggleClickedFolder(_ sender: NSOutlineView) {
        guard let entry = sender.item(atRow: sender.clickedRow) as? Entry, entry.directory else { return }
        toggle(entry)
    }

    private func openSelected() {
        guard let entry = outline.item(atRow: outline.selectedRow) as? Entry else { return }
        if entry.directory { toggle(entry) } else { openFile(entry.url) }
    }

    private func toggle(_ directory: Entry) {
        if outline.isItemExpanded(directory) { outline.collapseItem(directory) } else { outline.expandItem(directory) }
    }

    @objc private func refresh(_ sender: Any?) {
        DirectoryIndex.shared.invalidate(root.url)
        revealing = true
        defer { revealing = false }
        do {
            root.children = try entries(in: root.url)
            outline.reloadData()
            updateStatus()
        } catch {
            status.stringValue = error.localizedDescription
        }
    }

    private func updateStatus() {
        status.stringValue = root.children?.isEmpty == true ? L10n.text("No Markdown files or folders") : ""
    }

    private func entry(for url: URL, in parent: Entry) -> Entry? {
        if parent.url == url { return parent }
        for child in parent.children ?? [] {
            if child.url == url { return child }
            if child.directory, let found = entry(for: url, in: child) { return found }
        }
        return nil
    }

    private func contextMenu(for item: Any?) -> NSMenu? {
        let target = (item as? Entry) ?? root
        return SidebarFileActions.buildMenu(
            for: target.url,
            isDirectory: target.directory,
            isRoot: target === root,
            target: self,
            openInFinder: #selector(openEntryInFinder(_:)),
            copyPath: #selector(copyEntryPath(_:)),
            newFile: #selector(createNewFileInFolder(_:)),
            rename: #selector(renameEntry(_:)),
            delete: #selector(deleteEntry(_:))
        )
    }

    @objc private func openEntryInFinder(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        let isDirectory = entry(for: url, in: root)?.directory ?? false
        SidebarFileActions.openInFinder(url, isDirectory: isDirectory)
    }

    @objc private func copyEntryPath(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        SidebarFileActions.copyPath(url)
    }

    @objc private func createNewFileInFolder(_ sender: NSMenuItem) {
        guard let directory = sender.representedObject as? URL else { return }
        SidebarFileActions.promptNewFile(in: directory, window: window) { [weak self] createdURL in
            guard let self else { return }
            self.refresh(nil)
            self.reveal(createdURL)
            self.openFile(createdURL)
        }
    }

    @objc private func renameEntry(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        let isDirectory = entry(for: url, in: root)?.directory ?? false
        SidebarFileActions.promptRename(url, isDirectory: isDirectory, window: window) { [weak self] newURL in
            guard let self else { return }
            self.refresh(nil)
            self.reveal(newURL)
        }
    }

    @objc private func deleteEntry(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        let isDirectory = entry(for: url, in: root)?.directory ?? false
        SidebarFileActions.promptDelete(url, isDirectory: isDirectory, window: window) { [weak self] in
            self?.refresh(nil)
        }
    }
}

private final class FolderBrowserCell: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("folder-entry")
    private let nameField = NSTextField(labelWithString: "")
    private let icon = NSImageView()

    init() {
        super.init(frame: .zero)
        identifier = Self.reuseIdentifier
        textField = nameField
        imageView = icon
        nameField.lineBreakMode = .byTruncatingMiddle
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        addSubview(icon)
        addSubview(nameField)
    }

    override func layout() {
        super.layout()
        // Source-list rows have one fixed-size icon and a single line of text.
        let iconSize: CGFloat = 14
        let textInset: CGFloat = 20
        let textHeight = nameField.intrinsicContentSize.height
        icon.frame = NSRect(x: bounds.minX, y: floor(bounds.midY - iconSize / 2),
                            width: iconSize, height: iconSize)
        nameField.frame = NSRect(x: bounds.minX + textInset, y: floor(bounds.midY - textHeight / 2),
                                 width: max(0, bounds.width - textInset), height: textHeight)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("FolderBrowserCell is created programmatically.") }

    func update(name: String, isDirectory: Bool) {
        if nameField.stringValue != name {
            nameField.stringValue = name
            toolTip = name
        }
        let image = FileTreeIcon.image(isDirectory: isDirectory)
        if icon.image !== image { icon.image = image }
    }
}

private final class FolderOutlineView: NSOutlineView {
    var dropURLs: (([URL], NSWindow?) -> Void)? {
        didSet {
            if oldValue == nil { registerForDraggedTypes([.fileURL]) }
        }
    }
    var openSelected: (() -> Void)?
    var canDoubleClick: ((Int) -> Bool)?
    var contextMenuProvider: ((Any?) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        let item = row >= 0 ? self.item(atRow: row) : nil
        return contextMenuProvider?(item) ?? super.menu(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount > 1 {
            // After a file switch, the second click may land in a different tab.
            let row = row(at: convert(event.locationInWindow, from: nil))
            guard row == selectedRow, canDoubleClick?(row) == true else { return }
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { openSelected?() } else { super.keyDown(with: event) }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        OpenLocations.draggedURLs(sender).isEmpty ? [] : .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = OpenLocations.draggedURLs(sender)
        guard !urls.isEmpty, let dropURLs else { return false }
        dropURLs(urls, window)
        return true
    }
}
