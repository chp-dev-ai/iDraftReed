import AppKit
import UniformTypeIdentifiers

@MainActor
final class SettingsWindowController: NSWindowController {
    private weak var settings: SettingsContentController?
    init(onChange: @escaping () -> Void) {
        let settings = SettingsContentController(onChange: onChange)
        let sidebar = SettingsSidebarController { [weak settings] page in settings?.show(page) }
        let split = NSSplitViewController()
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 192
        sidebarItem.maximumThickness = 250
        sidebarItem.canCollapse = false
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(NSSplitViewItem(viewController: settings))

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 505),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.text("Settings")
        window.contentMinSize = NSSize(width: 630, height: 390)
        window.contentViewController = split
        window.setContentSize(NSSize(width: 740, height: 505))
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.center()
        self.settings = settings
        super.init(window: window)
        settings.show(.application)
    }

    func refreshThemeSelection() { settings?.refreshThemeSelection() }

    required init?(coder: NSCoder) {
        fatalError("SettingsWindowController is created programmatically.")
    }
}

private enum SettingsPage: String {
    case application = "Launch and Windows"
    case language = "Language"
    case documents = "New and Recent Documents"
    case navigation = "Navigation and Drag and Drop"
    case keyboard = "Typing and Completion"
    case clipboard = "Clipboard"
    case status = "Editor Status"
    case textLayout = "Input and Layout"
    case insertion = "Insertion Defaults"
    case codeAndDiagrams = "Code and Diagrams"
    case images = "Image Paths and Preview"
    case syntax = "Syntax Extensions"
    case math = "Math"
    case profiles = "Export Presets"
    case exports = "Export Location"
    case appearance = "Theme and Font Size"

    var title: String { L10n.text(rawValue) }

    var symbol: String {
        switch self {
        case .application: "macwindow"
        case .language: "globe"
        case .documents: "doc.badge.plus"
        case .navigation: "folder"
        case .keyboard: "keyboard"
        case .clipboard: "clipboard"
        case .status: "rectangle.bottomthird.inset.filled"
        case .textLayout: "text.alignleft"
        case .insertion: "plus.square.on.square"
        case .codeAndDiagrams: "chevron.left.forwardslash.chevron.right"
        case .images: "photo.on.rectangle"
        case .syntax: "text.badge.checkmark"
        case .math: "function"
        case .profiles: "slider.horizontal.3"
        case .exports: "square.and.arrow.up"
        case .appearance: "textformat.size"
        }
    }
}

private final class SettingsSidebarCell: NSTableCellView {
    init(title: String, symbol: String) {
        super.init(frame: .zero)

        let label = NSTextField(labelWithString: title)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = title
        let icon = NSImageView()
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        icon.imageScaling = .scaleProportionallyDown
        icon.setAccessibilityElement(false)
        imageView = icon
        textField = label

        for view in [icon, label] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 17),
            icon.heightAnchor.constraint(equalToConstant: 17),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateIconTint()
    }

    required init?(coder: NSCoder) {
        fatalError("SettingsSidebarCell is created programmatically.")
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateIconTint() }
    }

    private func updateIconTint() {
        imageView?.contentTintColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
    }
}

private final class SettingsOutlineView: NSOutlineView {
    var activateCategory: ((Int) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        if row >= 0, level(forRow: row) == 0, !frameOfOutlineCell(atRow: row).contains(point),
           event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty {
            window?.makeFirstResponder(self)
            activateCategory?(row)
            return
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let row = selectedRow
        if row >= 0, level(forRow: row) == 0,
           event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
           let key = event.charactersIgnoringModifiers, ["\r", " "].contains(key) {
            activateCategory?(row)
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor
private final class SettingsSidebarController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private final class Entry {
        let title: String
        let symbol: String
        let page: SettingsPage?
        let children: [Entry]

        init(_ title: String, symbol: String, pages: [SettingsPage]) {
            self.title = title
            self.symbol = symbol
            page = nil
            children = pages.map { Entry($0) }
        }

        init(_ page: SettingsPage) {
            title = page.title
            symbol = page.symbol
            self.page = page
            children = []
        }
    }

    private let categories = [
        Entry(L10n.text("General"), symbol: "gearshape", pages: [.application, .language]),
        Entry(L10n.text("File"), symbol: "doc.on.doc", pages: [.documents, .navigation]),
        Entry(L10n.text("Editor"), symbol: "pencil.line", pages: [.textLayout, .keyboard, .clipboard]),
        Entry(L10n.text("Images"), symbol: "photo", pages: [.images]),
        Entry("Markdown", symbol: "doc.text", pages: [.syntax, .math, .insertion, .codeAndDiagrams]),
        Entry(L10n.text("Export"), symbol: "arrow.up.doc", pages: [.profiles, .exports]),
        Entry(L10n.text("Appearance"), symbol: "paintbrush", pages: [.appearance, .status])
    ]
    private let onSelect: (SettingsPage) -> Void
    private let outline = SettingsOutlineView()

    init(onSelect: @escaping (SettingsPage) -> Void) {
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("SettingsSidebarController is created programmatically.")
    }

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("settings"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.indentationPerLevel = 13
        outline.rowHeight = 26
        outline.setAccessibilityLabel(L10n.text("Settings Navigation"))
        outline.dataSource = self
        outline.delegate = self
        outline.activateCategory = { [weak self] row in self?.activateCategory(at: row) }

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = outline
        view = scroll

        outline.reloadData()
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Entry)?.children.count ?? categories.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? Entry)?.children ?? categories)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Entry)?.page == nil
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let entry = item as? Entry else { return nil }
        return SettingsSidebarCell(title: entry.title, symbol: entry.symbol)
    }

    private func activateCategory(at row: Int) {
        guard let entry = outline.item(atRow: row) as? Entry, let firstPage = entry.children.first else { return }
        outline.expandItem(entry)
        let childRow = outline.row(forItem: firstPage)
        if childRow >= 0 {
            outline.selectRowIndexes(IndexSet(integer: childRow), byExtendingSelection: false)
            outline.scrollRowToVisible(childRow)
        }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        let row = outline.selectedRow
        if row >= 0, let entry = outline.item(atRow: row) as? Entry, let page = entry.page {
            onSelect(page)
        }
    }
}

@MainActor
private final class SettingsContentController: NSViewController {
    private let onChange: () -> Void
    private let form = NSStackView()
    private var actions: [ObjectIdentifier: (NSControl) -> Void] = [:]
    private var currentPage: SettingsPage?
    private var selectedProfileID: UUID?

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("SettingsContentController is created programmatically.")
    }

    override func loadView() {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let container = SettingsFormView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 12
        form.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(form)
        scroll.documentView = container
        container.translatesAutoresizingMaskIntoConstraints = false
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: clip.topAnchor),
            container.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            container.widthAnchor.constraint(equalTo: clip.widthAnchor),
            form.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -26),
            form.topAnchor.constraint(equalTo: container.topAnchor, constant: 26),
            form.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 30),
            form.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -30)
        ])
        view = scroll
    }

    func refreshThemeSelection() {
        if currentPage == .appearance { show(.appearance) }
    }

    func show(_ page: SettingsPage) {
        let changedPage = currentPage != page
        currentPage = page
        if changedPage, let scroll = view as? NSScrollView {
            scroll.contentView.scroll(to: .zero)
        }
        actions.removeAll()
        for row in form.arrangedSubviews {
            form.removeArrangedSubview(row)
            row.removeFromSuperview()
        }

        let heading = NSTextField(labelWithString: page.title)
        heading.font = .systemFont(ofSize: 23, weight: .semibold)
        form.addArrangedSubview(heading)
        form.setCustomSpacing(22, after: heading)

        switch page {
        case .application:
            popup(L10n.text("Previous session:"), values: AppPreferences.SessionRestore.allCases,
                  selected: AppPreferences.sessionRestore, title: \.title) {
                AppPreferences.sessionRestore = $0
            }
            note(L10n.text("If there is no session to restore, use the launch options below."))
            checkbox(L10n.text("Open a blank document at launch"), checked: AppPreferences.openNewDocumentOnLaunch) {
                AppPreferences.openNewDocumentOnLaunch = $0
            }
            checkbox(L10n.text("Quit after closing the last window"), checked: AppPreferences.quitWhenWindowsClose) {
                AppPreferences.quitWhenWindowsClose = $0
            }
            sectionSpacing()
            if let location = AppPreferences.launchLocation {
                note(location.path)
                button(L10n.text("Clear Launch Location")) { [weak self] in
                    AppPreferences.launchLocation = nil
                    self?.show(.application)
                }
            }
            button(L10n.text("Choose File or Folder to Open at Launch…")) { [weak self] in
                self?.chooseLaunchLocation()
            }
        case .language:
            popup(L10n.text("Interface language:"), values: InterfaceLanguage.allCases, selected: AppPreferences.interfaceLanguage, title: \.title) {
                AppPreferences.interfaceLanguage = $0
            }
            note(L10n.text("Applies after reopening iDraftReed."))
        case .documents:
            popup(L10n.text("New document extension:"), values: ["md", "markdown"],
                  selected: AppPreferences.newFileExtension, title: { "." + $0 }) {
                AppPreferences.newFileExtension = $0
            }
            let values = MarkdownFile.LineEnding.allCases
            popup(L10n.text("Line endings:"), values: values, selected: AppPreferences.newDocumentLineEnding, title: \.name) {
                AppPreferences.newDocumentLineEnding = $0
            }
            note(L10n.text("Applies to newly created documents."))
            sectionSpacing()
            let controller = NSDocumentController.shared
            let button = NSButton(title: L10n.text("Clear Recent Documents"), target: self, action: #selector(change(_:)))
            button.bezelStyle = .rounded
            button.isEnabled = !controller.recentDocumentURLs.isEmpty
            actions[ObjectIdentifier(button)] = { control in
                controller.clearRecentDocuments(control)
                control.isEnabled = false
            }
            form.addArrangedSubview(button)
        case .navigation:
            popup(L10n.text("Sidebar when opening documents:"), values: AppPreferences.Sidebar.allCases,
                  selected: AppPreferences.defaultSidebar, title: \.title) {
                AppPreferences.defaultSidebar = $0
            }
            popup(L10n.text("Dropping onto an open document:"), values: AppPreferences.DropBehavior.allCases,
                  selected: AppPreferences.dropBehavior, title: \.title) {
                AppPreferences.dropBehavior = $0
            }
            checkbox(L10n.text("Show hidden files in the sidebar"), checked: AppPreferences.showsHiddenFiles) {
                AppPreferences.showsHiddenFiles = $0
            }
            checkbox(L10n.text("Save the current document before switching files in the sidebar"), checked: AppPreferences.savesBeforeSwitching) {
                AppPreferences.savesBeforeSwitching = $0
            }
        case .textLayout:
            checkbox(L10n.text("Wrap long lines in the editor"), checked: AppPreferences.wrapsLines) {
                AppPreferences.wrapsLines = $0
            }
            checkbox(L10n.text("Check spelling while typing"), checked: AppPreferences.checksSpelling) {
                AppPreferences.checksSpelling = $0
            }
            checkbox(L10n.text("Center the caret in typewriter mode"), checked: AppPreferences.typewriterMode) {
                AppPreferences.typewriterMode = $0
            }
        case .keyboard:
            checkbox(L10n.text("Suggest Emoji shortcodes while typing"), checked: AppPreferences.emojiCompletion) {
                AppPreferences.emojiCompletion = $0
            }
            checkbox(L10n.text("Pair brackets and quotes"), checked: AppPreferences.pairsBrackets) {
                AppPreferences.pairsBrackets = $0
            }
            checkbox(L10n.text("Pair inline Markdown markers"), checked: AppPreferences.pairsMarkdown) {
                AppPreferences.pairsMarkdown = $0
            }
            checkbox(L10n.text("Use smart quotes and dashes"), checked: AppPreferences.smartPunctuation) {
                AppPreferences.smartPunctuation = $0
            }
        case .clipboard:
            popup(L10n.text("Default copy format:"), values: AppPreferences.CopyFormat.allCases,
                  selected: AppPreferences.copyFormat, title: \.title) {
                AppPreferences.copyFormat = $0
            }
            checkbox(L10n.text("Cut or copy the current line when nothing is selected"), checked: AppPreferences.wholeLineClipboard) {
                AppPreferences.wholeLineClipboard = $0
            }
        case .images:
            popup(L10n.text("When inserting a local image:"), values: AppPreferences.ImageInsertion.allCases,
                  selected: AppPreferences.imageInsertion, title: \.title) {
                AppPreferences.imageInsertion = $0
            }
            note(L10n.text("Save the document first to copy images into its folder."))
            checkbox(L10n.text("Show local image previews"), checked: AppPreferences.showsLocalImages) {
                AppPreferences.showsLocalImages = $0
            }
            checkbox(L10n.text("Use relative paths when inserting local images"), checked: AppPreferences.relativeImagePaths) {
                AppPreferences.relativeImagePaths = $0
            }
        case .codeAndDiagrams:
            popup(L10n.text("Code indentation:"), values: [2, 4], selected: AppPreferences.codeIndentWidth,
                  title: { L10n.format("%ld spaces", $0) }) {
                AppPreferences.codeIndentWidth = $0
            }
            checkbox(L10n.text("Show code block line numbers"), checked: AppPreferences.codeLineNumbers) {
                AppPreferences.codeLineNumbers = $0
            }
            checkbox(L10n.text("Render Mermaid diagrams"), checked: AppPreferences.rendersMermaid) {
                AppPreferences.rendersMermaid = $0
            }
        case .syntax:
            extensionCheckbox("Detect bare URLs and email addresses", setting: \.automaticLinks)
            extensionCheckbox("Render GitHub-style alerts", setting: \.alerts)
            extensionCheckbox("Render highlight", setting: \.highlight)
            extensionCheckbox("Render subscript", setting: \.subscriptText)
            extensionCheckbox("Render superscript", setting: \.superscriptText)
        case .math:
            extensionCheckbox("Render inline math ($…$)", setting: \.inlineMath)
            extensionCheckbox("Render display math ($$…$$)", setting: \.blockMath)
            extensionCheckbox("Render math in fenced code blocks", setting: \.fencedMath)
            extensionCheckbox("Recognize LaTeX math delimiters", setting: \.latexMathDelimiters)
            extensionCheckbox("Use legacy inline math rules", setting: \.legacyInlineMath)
            popup(L10n.text("Equation numbering:"), values: EquationNumbering.allCases,
                  selected: AppPreferences.markdownExtensions.equationNumbering, title: \.title) {
                AppPreferences.markdownExtensions.equationNumbering = $0
            }
            note(L10n.text("Double-click a rendered formula to edit its TeX. Press Esc to display it again."))
        case .profiles:
            showExportProfiles()
        case .exports:
            note(AppPreferences.exportFolder?.path ?? L10n.text("Export next to the document"))
            button(L10n.text("Choose Export Folder…")) { [weak self] in self?.chooseExportFolder() }
            if AppPreferences.exportFolder != nil {
                button(L10n.text("Use Document Folder")) { [weak self] in
                    AppPreferences.exportFolder = nil
                    self?.show(.exports)
                }
            }
            checkbox(L10n.text("Show exported files in Finder"), checked: AppPreferences.revealsExports) {
                AppPreferences.revealsExports = $0
            }
        case .insertion:
            popup(L10n.text("Code block language:"), values: AppPreferences.codeBlockLanguages, selected: AppPreferences.codeBlockLanguage, title: {
                $0.isEmpty ? L10n.text("None") : $0
            }) {
                AppPreferences.codeBlockLanguage = $0
            }
            popup(L10n.text("Table columns:"), values: Array(2...6), selected: AppPreferences.tableColumnCount, title: String.init) {
                AppPreferences.tableColumnCount = $0
            }
            note(L10n.text("Applies when inserting code blocks and tables from the menu."))
        case .appearance:
            popup(L10n.text("Theme:"), values: AppPreferences.Theme.allCases, selected: AppPreferences.theme, title: \.title) {
                AppPreferences.theme = $0
            }
            popup(L10n.text("Editor font size:"), values: AppPreferences.fontSizes, selected: AppPreferences.editorFontSize, title: { L10n.format("%ld pt", $0) }) {
                AppPreferences.editorFontSize = $0
            }
            popup(L10n.text("Initial editor zoom:"), values: AppPreferences.zoomLevels, selected: AppPreferences.defaultZoom,
                  title: { L10n.format("%d%%", $0) }) {
                AppPreferences.defaultZoom = $0
            }
            note(L10n.text("Applies to newly opened windows."))
        case .status:
            checkbox(L10n.text("Show word count in the editor"), checked: AppPreferences.showsWordCount) {
                AppPreferences.showsWordCount = $0
            }
        }
    }

    private func extensionCheckbox(_ title: String, setting: WritableKeyPath<MarkdownExtensions, Bool>) {
        checkbox(L10n.text(title), checked: AppPreferences.markdownExtensions[keyPath: setting]) { value in
            AppPreferences.markdownExtensions[keyPath: setting] = value
        }
    }

    private func showExportProfiles() {
        let profiles = AppPreferences.exportProfiles
        if let selected = profiles.first(where: { $0.id == selectedProfileID }) ?? profiles.first,
           let index = profiles.firstIndex(of: selected) {
            selectedProfileID = selected.id
            popup(L10n.text("Preset:"), values: profiles, selected: selected, title: \.name) { [weak self] profile in
                self?.selectedProfileID = profile.id
                self?.show(.profiles)
            }
            let detail = selected.format == .pdf ?
                [selected.format.title, selected.paper.title, L10n.text(selected.landscape ? "Landscape" : "Portrait")].joined(separator: " · ") :
                selected.format.title
            note(detail)
            button(L10n.text("Edit Preset…")) { [weak self] in self?.editExportProfile(selected) }
            button(L10n.text("Delete Preset")) { [weak self] in
                AppPreferences.exportProfiles.removeAll { $0.id == selected.id }
                self?.selectedProfileID = nil
                self?.show(.profiles)
            }
            button(L10n.text("Move Preset Up"), enabled: index > 0) { [weak self] in
                self?.moveExportProfile(selected.id, by: -1)
            }
            button(L10n.text("Move Preset Down"), enabled: index + 1 < profiles.count) { [weak self] in
                self?.moveExportProfile(selected.id, by: 1)
            }
        } else {
            note(L10n.text("No custom presets. PDF, HTML, and Markdown are always available from File → Export."))
        }
        button(L10n.text("Add Preset…")) { [weak self] in self?.editExportProfile(nil) }
    }

    private func moveExportProfile(_ id: UUID, by delta: Int) {
        var profiles = AppPreferences.exportProfiles
        guard let index = profiles.firstIndex(where: { $0.id == id }), profiles.indices.contains(index + delta) else { return }
        profiles.swapAt(index, index + delta)
        AppPreferences.exportProfiles = profiles
        show(.profiles)
    }

    private func editExportProfile(_ existing: ExportProfile?) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = L10n.text(existing == nil ? "Add Export Preset" : "Edit Export Preset")
        alert.addButton(withTitle: L10n.text("Apply"))
        alert.addButton(withTitle: L10n.text("Cancel")).keyEquivalent = "\u{1b}"
        let name = NSTextField(string: existing?.name ?? "")
        name.placeholderString = L10n.text("Preset Name")
        name.setAccessibilityLabel(L10n.text("Preset Name"))
        let format = NSPopUpButton()
        let paper = NSPopUpButton()
        let orientation = NSPopUpButton()
        format.setAccessibilityLabel(L10n.text("Export Format"))
        paper.setAccessibilityLabel(L10n.text("PDF Paper"))
        orientation.setAccessibilityLabel(L10n.text("PDF Orientation"))
        format.addItems(withTitles: DocumentExport.allCases.map(\.title))
        format.selectItem(withTitle: (existing?.format ?? .pdf).title)
        paper.addItems(withTitles: PDFPaper.allCases.map(\.title))
        paper.selectItem(withTitle: (existing?.paper ?? .a4).title)
        orientation.addItems(withTitles: [L10n.text("Portrait"), L10n.text("Landscape")])
        orientation.selectItem(at: existing?.landscape == true ? 1 : 0)
        let options = NSGridView(views: [
            [NSTextField(labelWithString: L10n.text("Preset Name")), name],
            [NSTextField(labelWithString: L10n.text("Export Format")), format],
            [NSTextField(labelWithString: L10n.text("PDF Paper")), paper],
            [NSTextField(labelWithString: L10n.text("PDF Orientation")), orientation]
        ])
        options.rowSpacing = 8
        name.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
        options.frame.size = options.fittingSize
        alert.accessoryView = options
        alert.window.initialFirstResponder = name
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let label = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard self.storeExportProfile(existing, name: label, format: DocumentExport.allCases[format.indexOfSelectedItem],
                paper: PDFPaper.allCases[paper.indexOfSelectedItem], landscape: orientation.indexOfSelectedItem == 1) else {
                let error = NSAlert()
                error.messageText = L10n.text("Enter a unique name for the export preset.")
                error.beginSheetModal(for: window)
                return
            }
            self.show(.profiles)
        }
    }

    @discardableResult
    private func storeExportProfile(_ existing: ExportProfile?, name: String, format: DocumentExport,
                                    paper: PDFPaper, landscape: Bool) -> Bool {
        var profiles = AppPreferences.exportProfiles
        guard !name.isEmpty, name.count <= 80,
              !DocumentExport.allCases.contains(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame }),
              !profiles.contains(where: { $0.id != existing?.id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return false }
        var profile = existing ?? ExportProfile(name: name, format: format)
        profile.name = name
        profile.format = format
        profile.paper = paper
        profile.landscape = landscape
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile }
        else { profiles.append(profile) }
        AppPreferences.exportProfiles = profiles
        selectedProfileID = profile.id
        return true
    }

    private func button(_ title: String, enabled: Bool = true, perform: @escaping () -> Void) {
        let button = NSButton(title: title, target: self, action: #selector(change(_:)))
        button.isEnabled = enabled
        button.bezelStyle = .rounded
        actions[ObjectIdentifier(button)] = { _ in perform() }
        form.addArrangedSubview(button)
    }

    private func chooseLaunchLocation() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)]
        panel.beginSheetModal(for: window) { [weak self, weak panel] response in
            guard response == .OK, let location = panel?.url else { return }
            AppPreferences.launchLocation = location
            self?.show(.application)
        }
    }

    private func chooseExportFolder() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = AppPreferences.exportFolder
        panel.beginSheetModal(for: window) { [weak self, weak panel] response in
            guard response == .OK, let folder = panel?.url else { return }
            AppPreferences.exportFolder = folder
            self?.show(.exports)
        }
    }

    private func sectionSpacing() {
        if let last = form.arrangedSubviews.last { form.setCustomSpacing(24, after: last) }
    }

    private func checkbox(_ title: String, checked: Bool, update: @escaping (Bool) -> Void) {
        let button = NSButton(checkboxWithTitle: title, target: self, action: #selector(change(_:)))
        button.state = checked ? .on : .off
        actions[ObjectIdentifier(button)] = { control in
            guard let button = control as? NSButton else { return }
            update(button.state == .on)
        }
        form.addArrangedSubview(button)
    }

    private func popup<Value: Equatable>(
        _ caption: String, values: [Value], selected: Value, title: (Value) -> String, update: @escaping (Value) -> Void
    ) {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.addItems(withTitles: values.map(title))
        button.selectItem(at: values.firstIndex(of: selected) ?? 0)
        button.target = self
        button.action = #selector(change(_:))
        button.setAccessibilityLabel(String(caption.dropLast()))
        actions[ObjectIdentifier(button)] = { control in
            guard let popup = control as? NSPopUpButton, values.indices.contains(popup.indexOfSelectedItem) else { return }
            update(values[popup.indexOfSelectedItem])
        }
        let row = NSStackView(views: [NSTextField(labelWithString: caption), button])
        row.alignment = .firstBaseline
        row.spacing = 8
        form.addArrangedSubview(row)
    }

    private func note(_ text: String) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        form.addArrangedSubview(label)
    }

    @objc private func change(_ control: NSControl) {
        actions[ObjectIdentifier(control)]?(control)
        onChange()
    }
}

private final class SettingsFormView: NSView {
    override var isFlipped: Bool { true }
}
