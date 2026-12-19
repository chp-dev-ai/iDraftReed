import AppKit
import UniformTypeIdentifiers

struct SessionLocation: Codable, Equatable {
    var file: URL?
    var folder: URL?
    var workspace: UUID?
    var selected: Bool?
    var unread: Bool?

    var isReachable: Bool {
        guard let url = file ?? folder, url.isFileURL else { return false }
        guard let directory = try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory else { return false }
        return file == nil ? directory : (!directory && OpenLocations.isSupportedDocument(url))
    }
}

@MainActor
final class OpenLocations {
    private enum Placement {
        case system
        case separateWindow
        case currentWindow(WindowTarget)
    }

    private final class WindowTarget {
        weak var window: NSWindow?
        let replacesBlank: Bool

        init(_ window: NSWindow, replacesBlank: Bool = false) {
            self.window = window
            self.replacesBlank = replacesBlank
        }
    }

    private var folders: [URL: FolderWorkspacePage] = [:]
    private var panel: NSOpenPanel?
    private struct FileRequest {
        let url: URL
        let root: URL?
        let mode: DocumentSidebar.Mode?
        let recordsRecent: Bool
    }

    @MainActor
    private final class FileBatch {
        let target: WindowTarget?
        var requests: [FileRequest] = []
        var timer: Timer?
        var reviewingChanges = false
        var selectionRevision: UInt64?
        var quietPeriod = OpenLocations.fileOpenQuietPeriod

        init(target: WindowTarget?) { self.target = target }
    }

    // Collapse successive file activations while keeping the last path unopened until the burst ends.
    private static let fileOpenQuietPeriod: TimeInterval = 0.210
    private var fileBatches: [ObjectIdentifier?: FileBatch] = [:]
    private struct FolderRequest {
        var placement: Placement
        var recordsRecent: Bool
    }

    private var openingFolders: [URL: FolderRequest] = [:]
    private var openingFolderDocuments: Set<URL> = []
    private let folderLookup = DispatchQueue(label: "local.idraftreed.folder-open", qos: .userInitiated)

    private var menuOrigin: NSWindow? {
        let app = NSApplication.shared
        return ([app.keyWindow, app.mainWindow].compactMap { $0 } + app.orderedWindows).first { window in
            window.isVisible && window is MarkdownDocumentWindow
        }
    }

    private var systemTabTarget: WindowTarget? {
        guard let origin = menuOrigin, origin.attachedSheet == nil else { return nil }
        let preference = NSWindow.userTabbingPreference
        guard preference == .always || (preference == .inFullScreen && origin.styleMask.contains(.fullScreen)) else { return nil }
        return WindowTarget(origin)
    }

    private func directoryRoot(in window: NSWindow?) -> URL? {
        let tab = (window as? MarkdownDocumentWindow)?.workspace?.selectedTab
        return tab?.sessionFolder
    }

    func choose() {
        if let panel {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [
            UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText),
            .json,
            UTType(importedAs: "public.yaml", conformingTo: .plainText),
            .plainText
        ]
        self.panel = panel
        let origin = menuOrigin
        let directory = directoryRoot(in: origin)
        panel.begin { [weak self, weak panel, weak origin] response in
            self?.panel = nil
            if response == .OK, let urls = panel?.urls {
                self?.openFromMenu(urls, origin: origin, directory: directory)
            }
        }
    }

    func reopenRecent(_ url: URL) {
        let origin = menuOrigin
        openFromMenu([url], origin: origin, directory: directoryRoot(in: origin))
    }

    func openFromMenu(_ urls: [URL], origin: NSWindow?, directory: URL?) {
        afterConfirmingOpen(urls, in: origin) { [weak self, weak origin] in
            self?.openFromMenuAfterConfirmation(urls, origin: origin, directory: directory)
        }
    }

    private func openFromMenuAfterConfirmation(_ urls: [URL], origin: NSWindow?, directory: URL?) {
        let placement: Placement
        if let origin, origin.isVisible, origin.attachedSheet == nil,
           MarkdownDocument.shown(in: origin)?.isBlankDropTarget == true {
            placement = .currentWindow(WindowTarget(origin, replacesBlank: true))
        } else {
            placement = .system
        }
        open(urls, from: directory, placement: placement, recordsRecentFiles: directory == nil)
    }

    func openDropped(_ urls: [URL], in window: NSWindow?) {
        guard !urls.isEmpty else { return }
        guard let window else { open(urls); return }
        let document = MarkdownDocument.shown(in: window)
        let directory = directoryRoot(in: window)
        let recordsRecent = directory == nil
        if document?.isBlankDropTarget == true {
            open(urls, placement: .currentWindow(WindowTarget(window, replacesBlank: true)))
            return
        }

        switch AppPreferences.dropBehavior {
        case .current:
            openDroppedInCurrentWindow(urls, in: window, directory: directory)
            return
        case .separate:
            open(urls, from: directory, placement: .separateWindow, recordsRecentFiles: recordsRecent)
            return
        case .ask:
            break
        }

        let alert = NSAlert()
        alert.messageText = L10n.text("Open Dropped Items")
        alert.informativeText = L10n.text("Open in a tab in this window or in a new window?")
        alert.addButton(withTitle: L10n.text("Open in Current Window"))
        alert.addButton(withTitle: L10n.text("Open in New Window"))
        alert.addButton(withTitle: L10n.text("Cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self, weak window] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                DispatchQueue.main.async { [weak self, weak window] in
                    if let window {
                        self?.openDroppedInCurrentWindow(urls, in: window, directory: directory)
                    } else {
                        self?.open(urls, from: directory, placement: .separateWindow, recordsRecentFiles: recordsRecent)
                    }
                }
            case .alertSecondButtonReturn:
                self.open(urls, from: directory, placement: .separateWindow, recordsRecentFiles: recordsRecent)
            default:
                break
            }
        }
    }

    private func openDroppedInCurrentWindow(_ urls: [URL], in window: NSWindow, directory: URL?) {
        afterConfirmingOpen(urls, in: window) { [weak self, weak window] in
            guard let window else { return }
            self?.open(urls, from: directory, placement: .currentWindow(WindowTarget(window)), recordsRecentFiles: directory == nil)
        }
    }

    private func afterConfirmingOpen(_ urls: [URL], in window: NSWindow?, perform: @escaping () -> Void) {
        guard !urls.isEmpty else { return }
        guard let workspace = (window as? MarkdownDocumentWindow)?.workspace else { perform(); return }
        workspace.reviewEditsBeforeOpening(urls) { approved in
            if approved { perform() }
        }
    }

    func open(_ urls: [URL], from root: URL? = nil) {
        NSApplication.shared.activate(ignoringOtherApps: true)
        afterConfirmingOpen(urls, in: menuOrigin) { [weak self] in
            self?.open(urls, from: root, placement: .system)
        }
    }

    private func open(_ urls: [URL], from root: URL? = nil, placement: Placement, recordsRecentFiles: Bool = true) {
        NSApplication.shared.activate(ignoringOtherApps: true)
        for url in urls where url.isFileURL {
            do {
                let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                if info.isDirectory == true && info.isPackage != true {
                    openFolder(url, placement: placement)
                } else if Self.isSupportedDocument(url) {
                    if case .separateWindow = placement {
                        openDocument(url, from: root, placement: placement, recordsRecent: recordsRecentFiles)
                    } else {
                        queueFile(FileRequest(url: url, root: root, mode: nil, recordsRecent: recordsRecentFiles),
                                  placement: placement)
                    }
                } else {
                    throw CocoaError(.fileReadUnknown, userInfo: [
                        NSLocalizedDescriptionKey: L10n.text("Choose a Markdown file or a folder."),
                        NSURLErrorKey: url
                    ])
                }
            } catch {
                NSApplication.shared.presentError(error)
            }
        }
    }

    private func openFolder(_ url: URL, placement: Placement, recordsRecent: Bool = true) {
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        if let existing = folders[root] {
            existing.workspace?.show(.folder(existing))
            if recordsRecent { recordRecent(root) }
            return
        }
        if var request = openingFolders[root] {
            if case .system = placement {} else { request.placement = placement }
            request.recordsRecent = request.recordsRecent || recordsRecent
            openingFolders[root] = request
            return
        }
        openingFolders[root] = FolderRequest(placement: placement, recordsRecent: recordsRecent)
        folderLookup.async { [weak self] in
            let result = DirectorySearch.documents(in: root, limit: 1) { false }
            DispatchQueue.main.async { [weak self] in
                guard let self, let request = self.openingFolders.removeValue(forKey: root) else { return }
                if let first = result.files.first {
                    self.openingFolderDocuments.insert(root)
                    let mode: DocumentSidebar.Mode?
                    if case .system = request.placement { mode = nil } else { mode = .files }
                    self.openDocument(first, from: root, placement: request.placement, sidebarMode: mode,
                                      recordsRecent: false, onFailure: { [weak self] in
                        self?.openingFolderDocuments.remove(root)
                        self?.showFolderBrowser(root, request: request)
                    }, completion: { [weak self] _ in
                        self?.openingFolderDocuments.remove(root)
                        if request.recordsRecent { self?.recordRecent(root) }
                    })
                } else {
                    self.showFolderBrowser(root, request: request)
                }
            }
        }
    }

    private func showFolderBrowser(_ root: URL, request: FolderRequest) {
        do {
            _ = try showFolder(root, placement: request.placement)
            if request.recordsRecent { recordRecent(root) }
        } catch {
            NSApplication.shared.presentError(error)
        }
    }

    private func recordRecent(_ url: URL) {
        (NSDocumentController.shared as? RecentDocumentController)?.recordLocations([url])
    }

    private func openFolderPrefixes() -> Set<String> {
        var roots = Set(folders.keys)
        roots.formUnion(openingFolders.keys)
        roots.formUnion(openingFolderDocuments)
        for workspace in DocumentWorkspace.open {
            roots.formUnion(workspace.tabs.compactMap(\.sessionFolder))
        }
        return Set(roots.map { $0.path == "/" ? "/" : $0.path + "/" })
    }

    private func isInOpenFolder(_ file: URL) -> Bool {
        let path = file.standardizedFileURL.resolvingSymlinksInPath().path
        return openFolderPrefixes().contains { path.hasPrefix($0) }
    }

    func openFromSidebar(_ url: URL, root: URL?, mode: DocumentSidebar.Mode, origin: NSWindow? = nil) {
        let file = url.standardizedFileURL.resolvingSymlinksInPath()
        let key = origin.map(ObjectIdentifier.init)
        if fileBatches[key] == nil,
           MarkdownDocument.shown(in: origin)?.fileURL?.standardizedFileURL.resolvingSymlinksInPath() == file {
            return
        }
        let directoryOrigin = directoryRoot(in: origin) != nil || root.map { folders[$0] != nil } == true
        let target = origin.map { Placement.currentWindow(WindowTarget($0)) } ?? .system
        queueFile(FileRequest(url: url, root: root, mode: mode, recordsRecent: !directoryOrigin), placement: target, canonicalURL: file)
    }

    private func queueFile(_ request: FileRequest, placement: Placement, canonicalURL: URL? = nil) {
        let key: ObjectIdentifier?
        let target: WindowTarget?
        switch placement {
        case .currentWindow(let windowTarget):
            key = windowTarget.window.map(ObjectIdentifier.init)
            target = windowTarget
        case .system:
            target = systemTabTarget
            key = target?.window.map(ObjectIdentifier.init)
        case .separateWindow:
            return
        }
        let workspace = (target?.window as? MarkdownDocumentWindow)?.workspace
        workspace?.cancelPendingSelection()
        let batch = fileBatches[key] ?? FileBatch(target: target)
        batch.selectionRevision = workspace?.selectionRevision
        fileBatches[key] = batch
        let url = canonicalURL ?? request.url.standardizedFileURL.resolvingSymlinksInPath()
        batch.requests.append(FileRequest(url: url, root: request.root, mode: request.mode, recordsRecent: request.recordsRecent))
        let interval = request.mode == nil ? Self.fileOpenQuietPeriod :
            workspace?.sidebarOpenQuietPeriod(minimum: Self.fileOpenQuietPeriod) ?? Self.fileOpenQuietPeriod
        batch.quietPeriod = max(batch.quietPeriod, interval)
        batch.timer?.invalidate()
        batch.timer = Timer.scheduledTimer(withTimeInterval: batch.quietPeriod, repeats: false) { [weak self, weak batch] _ in
            MainActor.assumeIsolated {
                guard let self, let batch else { return }
                batch.timer = nil
                self.finishFileBatch(batch, key: key)
            }
        }
    }

    private func shouldActivate(_ batch: FileBatch) -> Bool {
        guard let revision = batch.selectionRevision else { return true }
        guard let window = batch.target?.window as? MarkdownDocumentWindow, window.isVisible,
              !window.isMiniaturized else { return false }
        return window.workspace?.selectionRevision == revision
    }

    private func finishFileBatch(_ batch: FileBatch, key: ObjectIdentifier?) {
        guard !batch.reviewingChanges else { return }
        guard shouldActivate(batch), let latest = batch.requests.last,
              let workspace = (batch.target?.window as? MarkdownDocumentWindow)?.workspace else {
            fileBatches.removeValue(forKey: key)
            presentFileBatch(batch)
            return
        }
        batch.reviewingChanges = true
        workspace.reviewEditsBeforeOpening([latest.url],
                                           automaticallySave: latest.mode != nil && AppPreferences.savesBeforeSwitching) { [weak self] approved in
            guard let self else { return }
            batch.reviewingChanges = false
            if !approved { batch.timer?.invalidate(); batch.timer = nil }
            guard batch.timer == nil else { return }
            self.fileBatches.removeValue(forKey: key)
            if approved { self.presentFileBatch(batch) }
        }
    }

    private func presentFileBatch(_ batch: FileBatch) {
        guard let latest = batch.requests.last else { return }
        let origin = batch.target?.window as? MarkdownDocumentWindow
        let originDocument = MarkdownDocument.shown(in: origin)
        let originWorkspace: DocumentWorkspace? = origin?.workspace.flatMap { workspace in
            DocumentWorkspace.open.contains { $0 === workspace } ? workspace : nil
        }
        if batch.selectionRevision != nil && originWorkspace == nil { return }
        let controller = NSDocumentController.shared
        let recentRequests = batch.requests.filter(\.recordsRecent)
        if !recentRequests.isEmpty {
            let prefixes = openFolderPrefixes()
            let recentFiles = recentRequests.map(\.url).filter { url in
                let path = url.path
                return !prefixes.contains { path.hasPrefix($0) }
            }
            (controller as? RecentDocumentController)?.recordLocations(recentFiles)
        }
        let unread = DocumentWorkspace.unreadTabsByURL()
        var additions: [WorkspaceTab] = []
        var requested: [URL: WorkspaceTab] = [:]
        var finalTab: WorkspaceTab?
        for request in batch.requests {
            let url = request.url
            // Reuse an open tab without touching the contents of an unread file.
            let tab: WorkspaceTab
            if let existing = requested[url] {
                tab = existing
            } else if let document = controller.document(for: url) as? MarkdownDocument,
                      let workspace = document.workspace {
                if let path = unread[url] { path.workspace?.remove(.unread(path)) }
                tab = workspace.tabs.first(where: { $0.document === document }) ?? .document(document)
            } else if let path = unread[url] {
                tab = .unread(path)
            } else {
                tab = .unread(UnreadDocumentTab(url: url, root: request.root, mode: request.mode))
                additions.append(tab)
            }
            requested[url] = tab
            finalTab = tab
        }
        guard let finalTab else { return }
        let workspace = originWorkspace ?? finalTab.workspace ?? DocumentWorkspace(frame: origin?.frame)
        workspace.addUnselectedTabs(additions)
        guard shouldActivate(batch) else { return }
        let width = originDocument?.sidebarWidth
        let tree = latest.mode == .files ? originDocument?.fileTreeState ?? latest.root.flatMap { folders[$0]?.fileTreeState } : nil
        let blank = batch.target?.replacesBlank == true ? originDocument : nil
        (finalTab.workspace ?? workspace).show(finalTab, replacingBlank: blank) { document in
            if let root = latest.root { document.useFolder(root) }
            if let mode = latest.mode {
                document.prepareSidebarSwitch(to: mode, width: width, tree: tree)
                if mode == .documents, let originDocument, originDocument !== document {
                    document.copySidebarDocumentList(from: originDocument)
                }
            }
        }
        if latest.mode == nil, let document = finalTab.document, let width { document.setSidebarWidth(width) }
    }

    func openLinkedDocument(_ url: URL, anchor: String?, from origin: MarkdownDocument) {
        let file = url.standardizedFileURL.resolvingSymlinksInPath()
        let revealAnchor: (MarkdownDocument) -> Void = { document in
            if let anchor, !anchor.isEmpty, !document.revealMarkdownAnchor(anchor) { NSSound.beep() }
        }
        guard let root = origin.sessionFolder else {
            afterConfirmingOpen([file], in: origin.workspace?.host) { [weak self] in
                self?.openDocument(file, from: nil, completion: revealAnchor)
            }
            return
        }
        guard MarkdownDocument.contains(file, in: root) else {
            openDocument(file, from: nil, placement: .separateWindow, recordsRecent: false, completion: revealAnchor)
            return
        }
        let placement = origin.workspace.map { Placement.currentWindow(WindowTarget($0.host)) } ?? .system
        let fileTreeState = origin.fileTreeState
        let mode = origin.visibleSidebarMode
        afterConfirmingOpen([file], in: origin.workspace?.host) { [weak self, weak origin] in
            self?.openDocument(file, from: root, placement: placement, sidebarMode: mode,
                               recordsRecent: false, completion: { [weak origin] document in
                if let origin { document.copySidebarDocumentList(from: origin) }
                if let fileTreeState { document.restoreFileTree(fileTreeState, for: file) }
                revealAnchor(document)
            })
        }
    }

    func openHit(_ hit: DirectorySearch.Hit, query: String, from root: URL?, sidebarWidth: CGFloat? = nil,
                 recordsRecent: Bool, origin: NSWindow? = nil) {
        let placement = origin.map { Placement.currentWindow(WindowTarget($0)) } ?? .system
        afterConfirmingOpen([hit.url], in: origin) { [weak self] in
            self?.openDocument(hit.url, from: root, placement: placement, recordsRecent: recordsRecent, completion: { document in
                if let sidebarWidth { document.setSidebarWidth(sidebarWidth) }
                if let range = hit.range { document.revealSearchMatch(query, near: range) }
            })
        }
    }

    func applySidebarPreferences() {
        for folder in folders.values { folder.applyNavigationPreferences() }
    }

    var openFolderPages: [URL: FolderWorkspacePage] { folders }

    func sessionLocations() -> [SessionLocation] {
        DocumentWorkspace.open.flatMap { workspace in
            workspace.tabs.compactMap { tab -> SessionLocation? in
                guard let url = tab.url else { return nil }
                let active = tab.identity == workspace.selectedTab?.identity
                if let folder = tab.folder {
                    return SessionLocation(folder: folder.root, workspace: workspace.id, selected: active)
                }
                return SessionLocation(file: url, folder: tab.sessionFolder, workspace: workspace.id,
                                       selected: active, unread: tab.unread != nil ? true : nil)
            }
        }
    }

    func restoreSession(_ entries: [SessionLocation], completion: (() -> Void)? = nil) {
        let reachable = entries.filter(\.isReachable)
        restoreSession(reachable[...], workspaces: [:], completion: completion)
    }

    private func restoreSession(_ entries: ArraySlice<SessionLocation>, workspaces: [UUID: DocumentWorkspace],
                                completion: (() -> Void)?) {
        var entries = entries
        var workspaces = workspaces
        while let entry = entries.popFirst() {
            guard let file = entry.file else {
                if let folder = entry.folder {
                    if let id = entry.workspace, let page = try? folderPage(folder), page.workspace == nil {
                        let workspace = workspaces[id] ?? DocumentWorkspace(id: id)
                        workspaces[id] = workspace
                        workspace.add(.folder(page), activate: workspace.selectedTab == nil || entry.selected == true)
                        if !workspace.host.isVisible { workspace.host.orderFront(nil) }
                    } else if entry.workspace == nil {
                        openFolder(folder, placement: .system, recordsRecent: false)
                    }
                }
                continue
            }
            if entry.unread == true {
                let url = file.standardizedFileURL.resolvingSymlinksInPath()
                if DocumentWorkspace.unreadTab(for: url) == nil, NSDocumentController.shared.document(for: url) == nil {
                    let workspace = entry.workspace.flatMap { workspaces[$0] } ?? DocumentWorkspace(id: entry.workspace ?? UUID())
                    if let id = entry.workspace { workspaces[id] = workspace }
                    let tab = UnreadDocumentTab(url: url, root: entry.folder, mode: nil)
                    workspace.add(.unread(tab), activate: false)
                    if !workspace.host.isVisible { workspace.host.orderFront(nil) }
                }
                continue
            }
            let remainder = entries
            let previouslyRestored = workspaces
            let controller = NSDocumentController.shared
            controller.openDocument(withContentsOf: file, display: false) { [weak self] doc, _, _ in
                guard let self else { return }
                var workspaces = previouslyRestored
                if let document = doc as? MarkdownDocument, document.workspace == nil {
                    let workspace = entry.workspace.flatMap { workspaces[$0] } ?? DocumentWorkspace(id: entry.workspace ?? UUID())
                    if let id = entry.workspace { workspaces[id] = workspace }
                    if let folder = entry.folder, SessionLocation(folder: folder).isReachable { document.useFolder(folder) }
                    workspace.add(.document(document), activate: workspace.selectedTab == nil || entry.selected == true)
                    if !workspace.host.isVisible { workspace.host.orderFront(nil) }
                }
                DispatchQueue.main.async {
                    self.restoreSession(remainder, workspaces: workspaces, completion: completion)
                }
            }
            return
        }
        DocumentWorkspace.open.last?.host.makeKeyAndOrderFront(nil)
        completion?()
    }

    func snapshots() -> [URL: String] {
        var snapshots: [URL: String] = [:]
        for case let document as MarkdownDocument in NSDocumentController.shared.documents {
            if let url = document.fileURL { snapshots[url.standardizedFileURL] = document.committedText }
        }
        return snapshots
    }

    private func openDocument(_ url: URL, from root: URL?, placement: Placement = .system,
                              sidebarMode: DocumentSidebar.Mode? = nil, recordsRecent: Bool = true,
                              onFailure: (() -> Void)? = nil, completion: ((MarkdownDocument) -> Void)? = nil) {
        let documents = NSDocumentController.shared
        documents.openDocument(withContentsOf: url, display: false) { [weak self] doc, _, error in
            guard let self else { return }
            guard let document = doc as? MarkdownDocument else {
                if let onFailure { onFailure() } else if let error { NSApplication.shared.presentError(error) }
                return
            }
            _ = document.prepareInitialPresentation {
                if recordsRecent, !self.isInOpenFolder(url) { self.recordRecent(url) }
                self.present(document, from: root, mode: sidebarMode, placement: placement)
                completion?(document)
            }
        }
    }

    private func present(_ document: MarkdownDocument, from root: URL?, mode: DocumentSidebar.Mode?, placement: Placement) {
        var target: WindowTarget?
        switch placement {
        case .currentWindow(let windowTarget): target = windowTarget
        case .system: target = systemTabTarget
        case .separateWindow: break
        }
        let origin = target?.window
        let originDocument = MarkdownDocument.shown(in: origin)
        let width = originDocument?.sidebarWidth
        if let root { document.useFolder(root) }
        if let url = document.fileURL, let unread = DocumentWorkspace.unreadTab(for: url) {
            unread.workspace?.replaceUnread(unread, with: document)
        }
        if let workspace = document.workspace {
            workspace.show(document)
        } else if let workspace = (origin as? MarkdownDocumentWindow)?.workspace, origin?.isVisible == true {
            workspace.add(.document(document), after: workspace.selectedTab)
            workspace.host.makeKeyAndOrderFront(nil)
        } else {
            DocumentWorkspace(frame: origin?.frame).add(document)
            document.showWindows()
        }
        if let root { document.useFolder(root, mode: mode) }
        else if let mode { document.showSidebar(mode) }
        if let width { document.setSidebarWidth(width) }
        if let target, let window = document.workspace?.host {
            target.window = window
            if target.replacesBlank, let originDocument, originDocument !== document,
               originDocument.isBlankDropTarget { originDocument.close() }
        }
    }

    func reveal(_ file: URL) {
        let file = file.standardizedFileURL.resolvingSymlinksInPath()
        if let document = NSDocumentController.shared.document(for: file) as? MarkdownDocument {
            document.showWindows()
            document.showSidebar(.files)
            document.revealInSidebar(file)
            return
        }
        let existing = folders.keys
            .filter { file.path.hasPrefix($0.path == "/" ? "/" : $0.path + "/") }
            .max { $0.path.count < $1.path.count }
        do {
            let folder = try showFolder(existing ?? file.deletingLastPathComponent())
            folder.reveal(file)
        } catch {
            NSApplication.shared.presentError(error)
        }
    }

    private func showFolder(_ url: URL, placement: Placement = .system) throws -> FolderWorkspacePage {
        let folder = try folderPage(url.standardizedFileURL.resolvingSymlinksInPath())
        let tab = WorkspaceTab.folder(folder)
        var target: WindowTarget?
        switch placement {
        case .currentWindow(let value): target = value
        case .system: target = systemTabTarget
        case .separateWindow: break
        }
        let existing = (target?.window as? MarkdownDocumentWindow)?.workspace
        let blank = target?.replacesBlank == true && existing?.selected?.isBlankDropTarget == true ? existing?.selected : nil
        let workspace = folder.workspace ?? existing ?? DocumentWorkspace()
        workspace.add(tab, after: workspace.selectedTab)
        workspace.show(tab)
        target?.window = workspace.host
        if let blank, blank.isBlankDropTarget { blank.close() }
        return folder
    }

    private func folderPage(_ root: URL) throws -> FolderWorkspacePage {
        if let page = folders[root] { return page }
        let page = try FolderWorkspacePage(
            root: root, drop: { [weak self] in self?.openDropped($0, in: $1) },
            openFile: { [weak self] in self?.openFromSidebar($0, root: root, mode: $1, origin: $2) },
            search: { [weak self] hit, query, window in
                self?.openHit(hit, query: query, from: root, recordsRecent: false, origin: window)
            },
            snapshots: { [weak self] in self?.snapshots() ?? [:] }
        ) { [weak self] in
            self?.folders.removeValue(forKey: root)
        }
        folders[root] = page
        return page
    }

    nonisolated static let supportedExtensions: Set<String> = ["md", "markdown", "txt", "json", "yaml", "yml"]

    nonisolated static func isMarkdown(_ url: URL) -> Bool {
        ["md", "markdown"].contains(url.pathExtension.lowercased())
    }

    nonisolated static func isSupportedDocument(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    static func draggedURLs(_ sender: any NSDraggingInfo) -> [URL] {
        draggedURLs(from: sender.draggingPasteboard)
    }

    static func draggedURLs(from board: NSPasteboard) -> [URL] {
        openableFileURLs(draggedFileURLs(from: board))
    }

    static func draggedFileURLs(from board: NSPasteboard) -> [URL] {
        board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    static func openableFileURLs(_ urls: [URL]) -> [URL] {
        urls.filter { url in
            if isSupportedDocument(url) { return true }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            return values?.isDirectory == true && values?.isPackage != true
        }
    }
}
