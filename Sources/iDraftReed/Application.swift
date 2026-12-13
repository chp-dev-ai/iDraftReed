import AppKit

@main
@MainActor
enum Application {
    static func main() {
        AppPreferences.registerDefaults()
        let app = NSApplication.shared
        _ = RecentDocumentController()
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            app.applicationIconImage = image
        }
        let delegate = ApplicationDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        delegate.installMenus(on: app)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    let locations = OpenLocations()
    private var receivedOpenLocations = false
    private var closingSession: [SessionLocation]?
    private var windowEventMonitor: Any?
    private var launchSession: [SessionLocation] {
        let entries = AppPreferences.previousSession
        switch AppPreferences.sessionRestore {
        case .off: return []
        case .folders:
            var seen: Set<URL> = []
            return entries.compactMap(\.folder).compactMap { url in
                let folder = url.standardizedFileURL.resolvingSymlinksInPath()
                guard seen.insert(folder).inserted else { return nil }
                return SessionLocation(folder: folder)
            }.filter(\.isReachable)
        case .documents:
            return entries.filter(\.isReachable)
        }
    }
    private weak var exportsMenu: NSMenu?
    private weak var openFoldersMenu: NSMenu?
    private var settingsController: SettingsWindowController?

    func applicationWillFinishLaunching(_ notification: Notification) {
        applyPreferences()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in self?.openConfiguredLaunchLocation() }
    }

    func openConfiguredLaunchLocation() {
        guard !receivedOpenLocations, NSDocumentController.shared.documents.isEmpty else { return }
        let session = launchSession
        if !session.isEmpty { locations.restoreSession(session) }
        else if let url = AppPreferences.launchLocation { locations.open([url]) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let windowEventMonitor { NSEvent.removeMonitor(windowEventMonitor) }
        windowEventMonitor = nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A draft with active composition still belongs to its NSTextInputContext.
        if activeDocument?.hasWorkspaceComposition == true { return .terminateCancel }
        let session = locations.sessionLocations()
        let documents = NSDocumentController.shared
        guard documents.documents.contains(where: { $0.isDocumentEdited || $0.hasUnautosavedChanges }) else {
            AppPreferences.previousSession = session
            return .terminateNow
        }
        closingSession = session
        RunLoop.main.perform(inModes: [.default, .modalPanel]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                documents.reviewUnsavedDocuments(withAlertTitle: nil, cancellable: true,
                    delegate: self, didReviewAllSelector: #selector(self.reviewedSession(_:didReviewAll:contextInfo:)), contextInfo: nil)
            }
        }
        return .terminateLater
    }

    @objc private func reviewedSession(_ controller: NSDocumentController, didReviewAll: Bool, contextInfo: UnsafeMutableRawPointer?) {
        if didReviewAll {
            let reviewed = locations.sessionLocations()
            AppPreferences.previousSession = reviewed.isEmpty ? closingSession ?? [] : reviewed
        }
        closingSession = nil
        NSApplication.shared.reply(toApplicationShouldTerminate: didReviewAll)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows && NSDocumentController.shared.documents.isEmpty {
            NSDocumentController.shared.newDocument(nil)
        }
        return true
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        launchSession.isEmpty && AppPreferences.launchLocation == nil && AppPreferences.openNewDocumentOnLaunch
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        AppPreferences.quitWhenWindowsClose
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        receivedOpenLocations = !urls.isEmpty || receivedOpenLocations
        locations.open(urls)
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        appendOpenFolders(to: menu)
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let recent = NSMenu(title: L10n.text("Open Recent"))
        updateRecentMenu(recent, forDock: true)
        menu.addItem(withSubmenu: recent)
        menu.addItem(.separator())
        let new = menu.addItem(withTitle: L10n.text("New"), action: #selector(NSDocumentController.newDocument(_:)), keyEquivalent: "")
        new.target = NSDocumentController.shared
        addOpenItem(to: menu, shortcut: "")
        return menu
    }

    private func appendOpenFolders(to menu: NSMenu) {
        let folderPages = locations.openFolderPages
        var documentsByFolder: [URL: [(file: URL, document: MarkdownDocument)]] = [:]
        for case let document as MarkdownDocument in NSDocumentController.shared.documents {
            guard let root = document.sessionFolder, let file = document.fileURL,
                  document.workspace != nil else { continue }
            documentsByFolder[root, default: []].append((file, document))
        }

        let roots = Set(documentsByFolder.keys).union(folderPages.keys)
        let names = Dictionary(grouping: roots, by: \.lastPathComponent)
        for root in roots.sorted(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) {
            let name = names[root.lastPathComponent]?.count == 1 && !root.lastPathComponent.isEmpty ?
                root.lastPathComponent : root.path
            let documents = documentsByFolder[root, default: []]
            let folderPage = folderPages[root]
            if documents.isEmpty {
                guard let folderPage else { continue }
                addFolderPage(folderPage, title: name, to: menu)
            } else {
                let group = NSMenu(title: name)
                if let folderPage {
                    addFolderPage(folderPage, title: L10n.text("Show Folder Window"), to: group)
                    group.addItem(.separator())
                }
                for (file, document) in documents.sorted(by: { $0.file.path.localizedStandardCompare($1.file.path) == .orderedAscending }) {
                    let relative = file.standardizedFileURL.resolvingSymlinksInPath().pathComponents
                        .dropFirst(root.pathComponents.count).joined(separator: "/")
                    let item = group.addItem(withTitle: relative, action: #selector(activateOpenDocument(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = document
                    item.toolTip = file.path
                    if document === activeDocument { item.state = .on }
                    applyLocationIcon(to: item, isDirectory: false)
                }
                menu.addItem(withSubmenu: group)
            }
            if let item = menu.items.last {
                item.toolTip = root.path
                applyLocationIcon(to: item, isDirectory: true)
            }
        }
    }

    private func addFolderPage(_ folder: FolderWorkspacePage, title: String, to menu: NSMenu) {
        let item = menu.addItem(withTitle: title, action: #selector(activateFolderPage(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = folder
        item.toolTip = folder.root.path
        if activeWorkspace?.selectedTab?.folder === folder { item.state = .on }
    }

    @objc private func activateFolderPage(_ sender: NSMenuItem) {
        guard let folder = sender.representedObject as? FolderWorkspacePage else { return }
        folder.workspace?.show(.folder(folder))
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func activateOpenDocument(_ sender: NSMenuItem) {
        (sender.representedObject as? MarkdownDocument)?.showWindows()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func applyLocationIcon(to item: NSMenuItem, isDirectory: Bool) {
        item.image = FileTreeIcon.image(isDirectory: isDirectory)
        if #available(macOS 27.0, *) { item.preferredImageVisibility = .visible }
    }

    private func appendRecentDocuments(to menu: NSMenu, forDock: Bool) {
        let urls = NSDocumentController.shared.recentDocumentURLs.prefix(10)
        for url in urls {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? url.hasDirectoryPath
            // Dock menu items preserve title text but omit AppKit images.
            let prefix = forDock ? (isDirectory ? "📁  " : "📄  ") : ""
            let item = menu.addItem(withTitle: prefix + url.lastPathComponent,
                                    action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
            if !forDock { applyLocationIcon(to: item, isDirectory: isDirectory) }
        }
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { locations.reopenRecent(url) }
    }

    @objc private func clearRecentLocations(_ sender: NSMenuItem) {
        NSDocumentController.shared.clearRecentDocuments(sender)
    }

    @objc private func chooseLocation(_ sender: Any?) {
        locations.choose()
    }

    private func addOpenItem(to menu: NSMenu, shortcut: String) {
        let item = menu.addItem(withTitle: L10n.text("Open…"), action: #selector(chooseLocation(_:)), keyEquivalent: shortcut)
        item.target = self
    }

    @objc private func showSettings(_ sender: Any?) {
        if settingsController == nil {
            settingsController = SettingsWindowController { [weak self] in self?.applyPreferences() }
        }
        settingsController?.showWindow(sender)
        settingsController?.window?.makeKeyAndOrderFront(sender)
    }

    private var activeDocument: MarkdownDocument? {
        MarkdownDocument.shown(in: NSApp.keyWindow)
    }

    @objc private func sidebarCommand(_ sender: NSMenuItem) {
        if let key = sender.representedObject as? String, let mode = DocumentSidebar.Mode(rawValue: key) {
            activeDocument?.showSidebar(mode)
        } else {
            activeDocument?.toggleSidebar(sender)
        }
    }

    @objc private func exportDocument(_ sender: NSMenuItem) {
        guard let document = activeDocument, let window = NSApplication.shared.keyWindow,
              let name = sender.representedObject as? String else { return }
        if let format = DocumentExport(rawValue: name) {
            format.begin(document: document, in: window)
        } else if let id = UUID(uuidString: name),
                  let profile = AppPreferences.exportProfiles.first(where: { $0.id == id }) {
            profile.format.begin(document: document, in: window, profile: profile)
        }
    }

    @objc private func toggleEngine(_ sender: NSMenuItem) {
        EngineEditor.enabled.toggle()
        sender.state = EngineEditor.enabled ? .on : .off
    }

    @objc private func selectTheme(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let theme = AppPreferences.Theme(rawValue: key) else { return }
        AppPreferences.theme = theme
        applyPreferences()
        settingsController?.refreshThemeSelection()
    }

    private var activeWorkspace: DocumentWorkspace? {
        ((NSApp.keyWindow ?? NSApp.mainWindow) as? MarkdownDocumentWindow)?.workspace
    }

    @objc private func showAllTabs(_ sender: Any?) { activeWorkspace?.showAllTabs(sender) }
    @objc private func newTab(_ sender: Any?) { activeWorkspace?.newTab(sender) }

    @objc private func selectTab(_ sender: NSMenuItem) { activeWorkspace?.selectRelative(sender.tag) }

    @objc private func closeTab(_ sender: Any?) {
        if let workspace = activeWorkspace, let selected = workspace.selectedTab { workspace.requestClose([selected]) }
        else { NSApp.keyWindow?.performClose(sender) }
    }

    @objc private func saveDocument(_ sender: Any?) { activeDocument?.save(sender) }
    @objc private func saveDocumentCopy(_ sender: Any?) { activeDocument?.saveTo(sender) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(showAllTabs(_:)) || menuItem.action == #selector(selectTab(_:)) {
            return (activeWorkspace?.tabs.count ?? 0) > 1 && activeWorkspace?.canChangeTab == true
        }
        if menuItem.action == #selector(newTab(_:)) { return activeWorkspace?.canChangeTab == true }
        if menuItem.action == #selector(closeTab(_:)) { return NSApp.keyWindow != nil }
        if menuItem.action == #selector(saveDocument(_:)) || menuItem.action == #selector(saveDocumentCopy(_:)) {
            return activeDocument != nil && activeWorkspace?.canChangeTab == true
        }
        if menuItem.action == #selector(clearRecentLocations(_:)) {
            return !NSDocumentController.shared.recentDocumentURLs.isEmpty
        }
        if menuItem.action == #selector(sidebarCommand(_:)) ||
            menuItem.action == #selector(exportDocument(_:)) { return activeDocument != nil }
        if menuItem.action == #selector(selectTheme(_:)) {
            menuItem.state = (menuItem.representedObject as? String) == AppPreferences.theme.rawValue ? .on : .off
        }
        return true
    }

    private func applyPreferences() {
        let appearance: NSAppearance?
        switch AppPreferences.theme {
        case .system: appearance = nil
        case .light, .github, .gothic, .newsprint, .pixyll, .whitey: appearance = NSAppearance(named: .aqua)
        case .dark, .night: appearance = NSAppearance(named: .darkAqua)
        }
        if NSApplication.shared.appearance?.name != appearance?.name {
            NSApplication.shared.appearance = appearance
        }
        for case let document as MarkdownDocument in NSDocumentController.shared.documents {
            document.applyEditorPreferences()
        }
        locations.applySidebarPreferences()
    }

    func installMenus(on app: NSApplication) {
        if windowEventMonitor == nil {
            windowEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown, .keyDown]) {
                event in
                if event.type == .keyDown,
                   let workspace = ((event.window ?? NSApp.keyWindow) as? MarkdownDocumentWindow)?.workspace {
                    let modifiers = event.modifierFlags.intersection([.control, .shift, .option, .command])
                    if event.keyCode == 53 && modifiers.isEmpty {
                        workspace.cancelPendingSelection()
                    } else if event.keyCode != 48 || (modifiers != [.control] && modifiers != [.control, .shift]) {
                        if !workspace.prepareForKeyEvent(event) { return nil }
                    }
                }
                if let document = MarkdownDocumentWindow.fullScreenTitleBar(for: event) {
                    document.toggleFullScreen(nil)
                    return nil
                }
                return event
            }
        }
        let main = NSMenu()
        let application = NSMenu(title: "iDraftReed")
        application.addItem(withTitle: L10n.text("About iDraftReed"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        application.addItem(.separator())
        let settings = application.addItem(withTitle: L10n.text("Settings…"), action: #selector(showSettings(_:)), keyEquivalent: ",")
        settings.target = self
        application.addItem(.separator())
        application.addItem(withTitle: L10n.text("Hide iDraftReed"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        application.addItem(withTitle: L10n.text("Quit iDraftReed"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withSubmenu: application)

        let file = NSMenu(title: L10n.text("File"))
        file.addItem(withTitle: L10n.text("New"), action: #selector(NSDocumentController.newDocument(_:)), keyEquivalent: "n")
        addOpenItem(to: file, shortcut: "o")
        let recent = NSMenu(title: L10n.text("Open Recent"))
        recent.delegate = self
        file.addItem(withSubmenu: recent)
        file.addItem(.separator())
        for (title, action, key) in [
            ("New Tab", #selector(newTab(_:)), "t"),
            ("Close", #selector(closeTab(_:)), "w"),
            ("Save", #selector(saveDocument(_:)), "s"),
            ("Save a Copy…", #selector(saveDocumentCopy(_:)), "")
        ] {
            let item = file.addItem(withTitle: L10n.text(title), action: action, keyEquivalent: key)
            item.target = self
        }
        let exports = NSMenu(title: L10n.text("Export"))
        exportsMenu = exports
        exports.delegate = self
        updateExportMenu(exports)
        file.addItem(withSubmenu: exports)
        main.addItem(withSubmenu: file)

        let edit = NSMenu(title: L10n.text("Edit"))
        edit.addItem(withTitle: L10n.text("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L10n.text("Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: L10n.text("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L10n.text("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L10n.text("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withSubmenu: MarkdownTextView.clipboardMenu())
        edit.addItem(withTitle: L10n.text("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(withSubmenu: findMenu())
        main.addItem(withSubmenu: edit)

        main.addItem(withSubmenu: MarkdownTextView.commandMenu(.paragraph))
        main.addItem(withSubmenu: MarkdownTextView.commandMenu(.format))
        main.addItem(withSubmenu: MarkdownTextView.commandMenu(.insert))

        let view = NSMenu(title: L10n.text("View"))
        let engine = view.addItem(withTitle: L10n.text("Use Experimental Editor for Newly Opened Documents"),
                                  action: #selector(toggleEngine(_:)), keyEquivalent: "")
        engine.target = self
        engine.state = EngineEditor.enabled ? .on : .off
        let sourceMode = view.addItem(withTitle: L10n.text("Source Code Mode"), action: #selector(MarkdownTextView.toggleSourceMode(_:)), keyEquivalent: "s")
        sourceMode.keyEquivalentModifierMask = [.command, .option]
        view.addItem(.separator())
        for zoom in MarkdownTextView.Zoom.allCases {
            let item = view.addItem(withTitle: zoom.title, action: #selector(MarkdownTextView.zoomEditor(_:)),
                                    keyEquivalent: zoom.shortcut)
            item.tag = zoom.rawValue
        }
        view.addItem(.separator())
        view.addItem(withTitle: L10n.text("View Mermaid Diagram…"), action: #selector(MarkdownTextView.viewMermaidDiagram(_:)), keyEquivalent: "")
        view.addItem(withTitle: L10n.text("Edit Mermaid Source"), action: #selector(MarkdownTextView.editMermaidSource(_:)), keyEquivalent: "")
        view.addItem(.separator())
        let sidebarCommands: [(String, DocumentSidebar.Mode?, String)] = [
            ("Toggle Sidebar", nil, "0"), ("Show Outline", .outline, "1"),
            ("Show Document List", .documents, "2"), ("Show File Tree", .files, "3"),
            ("Search in Folder…", .search, "f")
        ]
        for (title, mode, shortcut) in sidebarCommands {
            let item = view.addItem(withTitle: L10n.text(title), action: #selector(sidebarCommand(_:)), keyEquivalent: shortcut)
            item.target = self
            item.keyEquivalentModifierMask = [.command, .shift]
            item.representedObject = mode?.rawValue
        }
        main.addItem(withSubmenu: view)

        let themes = NSMenu(title: L10n.text("Theme"))
        for theme in AppPreferences.Theme.allCases {
            if theme == .github { themes.addItem(.separator()) }
            let item = themes.addItem(withTitle: theme.title, action: #selector(selectTheme(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = theme.rawValue
        }
        main.addItem(withSubmenu: themes)

        let window = NSMenu(title: L10n.text("Window"))
        window.addItem(withTitle: L10n.text("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: L10n.text("Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        let fullScreen = window.addItem(withTitle: L10n.text("Enter Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        for (title, direction) in [("Select Previous Tab", -1), ("Select Next Tab", 1)] {
            let item = window.addItem(withTitle: L10n.text(title), action: #selector(selectTab(_:)), keyEquivalent: "\t")
            item.keyEquivalentModifierMask = direction < 0 ? [.control, .shift] : [.control]
            item.target = self
            item.tag = direction
        }
        let allTabs = window.addItem(withTitle: L10n.text("Show All Tabs"),
                                     action: #selector(showAllTabs(_:)), keyEquivalent: "")
        allTabs.target = self
        let openFolders = NSMenu(title: L10n.text("Open Folders"))
        openFolders.delegate = self
        openFoldersMenu = openFolders
        window.addItem(withSubmenu: openFolders)
        main.addItem(withSubmenu: window)
        app.windowsMenu = window
        app.mainMenu = main
    }

    private func findMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.text("Find"))
        let items: [(String, NSTextFinder.Action, String)] = [
            (L10n.text("Find…"), .showFindInterface, "f"),
            (L10n.text("Find Next"), .nextMatch, "g"),
            (L10n.text("Find Previous"), .previousMatch, "G"),
            (L10n.text("Find and Replace…"), .showReplaceInterface, ""),
            (L10n.text("Use Selection for Find"), .setSearchString, "e")
        ]
        for (title, action, shortcut) in items {
            let item = menu.addItem(withTitle: title, action: NSSelectorFromString("performTextFinderAction:"), keyEquivalent: shortcut)
            item.tag = Int(action.rawValue)
        }
        return menu
    }

    private func updateExportMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let profiles = AppPreferences.exportProfiles
        func add(_ title: String, id: String) {
            let item = menu.addItem(withTitle: title, action: #selector(exportDocument(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
        }
        for format in DocumentExport.allCases { add(format.title, id: format.rawValue) }
        if !profiles.isEmpty { menu.addItem(.separator()) }
        for profile in profiles { add(profile.name, id: profile.id.uuidString) }
    }

    private func updateRecentMenu(_ menu: NSMenu, forDock: Bool = false) {
        menu.removeAllItems()
        appendRecentDocuments(to: menu, forDock: forDock)
        if menu.items.isEmpty {
            menu.addItem(withTitle: L10n.text("No Recent Documents"), action: nil, keyEquivalent: "")
        } else {
            menu.addItem(.separator())
            let clear = menu.addItem(withTitle: L10n.text("Clear Menu"), action: #selector(clearRecentLocations(_:)), keyEquivalent: "")
            clear.target = self
        }
    }
}

extension ApplicationDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === exportsMenu { updateExportMenu(menu) }
        else if menu === openFoldersMenu {
            menu.removeAllItems()
            appendOpenFolders(to: menu)
            if menu.items.isEmpty { menu.addItem(withTitle: L10n.text("No Open Folders"), action: nil, keyEquivalent: "") }
        } else { updateRecentMenu(menu) }
    }
}

@MainActor
extension NSMenu {
    func addItem(withSubmenu submenu: NSMenu) {
        let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        addItem(item)
    }
}
