import AppKit
import WebKit

@MainActor
final class MermaidUniversalEditorPanel: NSObject, NSWindowDelegate, WKNavigationDelegate, WKScriptMessageHandler,
                                         NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSTextViewDelegate,
                                         NSMenuItemValidation {
    private let panel = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1020, height: 680),
        styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered,
        defer: false
    )
    private let editorURL = Bundle.main.url(forResource: "universal_editor", withExtension: "html", subdirectory: "Mermaid")
    private var webView: WKWebView?
    private var isReady = false
    private var zoom: Double = 1.0

    private var document: MermaidDiagramDocument
    private var undoStack: [MermaidDiagramDocument] = []
    private var redoStack: [MermaidDiagramDocument] = []
    private var selectedIndex: Int?
    private var editSessionBaseline: MermaidDiagramDocument?
    private var renderWorkItem: DispatchWorkItem?
    private var isUpdatingControls = false

    // Toolbar
    private let deleteButton = IconButton()
    private let moveUpButton = IconButton()
    private let moveDownButton = IconButton()
    private let undoButton = IconButton()
    private let redoButton = IconButton()
    private let zoomLabel = NSTextField(labelWithString: "100%")
    private let sourceToggle = NSButton()

    // Canvas & List
    private let webContainer = NSView()
    private let tableView = NSTableView()
    private let inspectorBox = NSStackView()
    private let field1Label = NSTextField(labelWithString: "")
    private let field1 = NSTextField()
    private let field2Label = NSTextField(labelWithString: "")
    private let field2 = NSTextField()
    private let field3Label = NSTextField(labelWithString: "")
    private let field3 = NSTextField()
    private let field4Label = NSTextField(labelWithString: "")
    private let field4 = NSTextField()
    private let emptyInspectorLabel = NSTextField(labelWithString: "")

    // Editable Source drawer
    private let sourceWrapper = NSStackView()
    private let sourceScroll = NSScrollView()
    private let sourceTextView = NSTextView()
    private var showsSource = false

    var onApply: ((String) -> Void)?
    var onClose: (() -> Void)?

    init(document: MermaidDiagramDocument) {
        self.document = document
        super.init()

        panel.title = "\(L10n.text("Edit Mermaid")) — \(document.kind.displayName)"
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.tabbingMode = .disallowed
        panel.collectionBehavior.insert(.fullScreenPrimary)
        panel.contentMinSize = NSSize(width: 760, height: 480)

        setupUI()
        setupWebView()
        if !document.entries.isEmpty { selectedIndex = 0 }
        updateUIState()
    }

    func show(in window: NSWindow) {
        let available = (window.screen?.visibleFrame ?? window.frame).insetBy(dx: 32, dy: 32)
        let width = min(max(960, window.frame.width * 0.86), available.width)
        let height = min(max(620, window.frame.height * 0.84), available.height)
        panel.setContentSize(NSSize(width: width, height: height))
        let size = panel.frame.size
        let x = max(available.minX, min(available.maxX - size.width, window.frame.midX - size.width / 2))
        let y = max(available.minY, min(available.maxY - size.height, window.frame.midY - size.height / 2))
        panel.setFrameOrigin(NSPoint(x: x, y: y))

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(closeWithDocument(_:)),
            name: NSWindow.willCloseNotification,
            object: window
        )
        panel.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        panel.close()
    }

    @objc private func closeWithDocument(_ notification: Notification) {
        dismiss()
    }

    func windowWillClose(_ notification: Notification) {
        renderWorkItem?.cancel()
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        teardownWebView()
        onClose?()
    }

    // MARK: - UI Setup

    private func setupUI() {
        let addBtn = IconButton(title: L10n.text("Add Item"), target: self, action: #selector(addItemClicked(_:)))
        addBtn.image = NSImage(systemSymbolName: "plus.rectangle", accessibilityDescription: nil)
        addBtn.imagePosition = .imageLeading
        addBtn.bezelStyle = .rounded
        addBtn.controlSize = .small

        var toolbarViews: [NSView] = [addBtn]
        if document.kind == .sequenceDiagram {
            let addParticipantBtn = IconButton(title: L10n.text("Add Participant"), target: self, action: #selector(addParticipantClicked(_:)))
            addParticipantBtn.image = NSImage(systemSymbolName: "person.badge.plus", accessibilityDescription: nil)
            addParticipantBtn.imagePosition = .imageLeading
            addParticipantBtn.bezelStyle = .rounded
            addParticipantBtn.controlSize = .small
            toolbarViews.append(addParticipantBtn)
        }

        configureIconButton(moveUpButton, symbol: "arrow.up", title: "Move Up", action: #selector(moveUpClicked(_:)))
        configureIconButton(moveDownButton, symbol: "arrow.down", title: "Move Down", action: #selector(moveDownClicked(_:)))
        configureIconButton(deleteButton, symbol: "trash", title: "Delete", action: #selector(deleteClicked(_:)))
        configureIconButton(undoButton, symbol: "arrow.uturn.backward", title: "Undo", action: #selector(undoClicked(_:)))
        configureIconButton(redoButton, symbol: "arrow.uturn.forward", title: "Redo", action: #selector(redoClicked(_:)))

        let zoomOut = IconButton()
        configureIconButton(zoomOut, symbol: "minus", title: "Zoom Out", action: #selector(zoomOutClicked(_:)))
        let zoomIn = IconButton()
        configureIconButton(zoomIn, symbol: "plus", title: "Zoom In", action: #selector(zoomInClicked(_:)))
        let resetZoom = NSButton(title: "100%", target: self, action: #selector(resetZoomClicked(_:)))
        resetZoom.bezelStyle = .rounded
        resetZoom.controlSize = .small

        zoomLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        zoomLabel.alignment = .center
        zoomLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true

        sourceToggle.title = L10n.text("Source")
        sourceToggle.setButtonType(.toggle)
        sourceToggle.bezelStyle = .rounded
        sourceToggle.controlSize = .small
        sourceToggle.target = self
        sourceToggle.action = #selector(toggleSourceClicked(_:))

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        toolbarViews.append(contentsOf: [
            moveUpButton, moveDownButton, deleteButton,
            undoButton, redoButton,
            spacer,
            zoomOut, zoomLabel, zoomIn, resetZoom,
            sourceToggle
        ])
        let toolbar = NSStackView(views: toolbarViews)
        toolbar.spacing = 6
        toolbar.alignment = .centerY
        toolbar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)

        webContainer.wantsLayer = true
        webContainer.layer?.cornerRadius = 6
        webContainer.layer?.masksToBounds = true
        webContainer.layer?.borderWidth = 1
        webContainer.layer?.borderColor = NSColor.separatorColor.cgColor
        webContainer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        webContainer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        webContainer.setContentHuggingPriority(.defaultLow, for: .vertical)
        webContainer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        // Right panel: structured elements list + inspector
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
        column.title = L10n.text("Elements")
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.headerView = nil
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 26
        tableView.usesAlternatingRowBackgroundColors = true

        let listScroll = NSScrollView()
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .bezelBorder
        listScroll.documentView = tableView
        listScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        listScroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        emptyInspectorLabel.stringValue = L10n.text("Select an element or double-click text in the diagram to edit.")
        emptyInspectorLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        emptyInspectorLabel.textColor = .secondaryLabelColor
        emptyInspectorLabel.lineBreakMode = .byWordWrapping

        for (lbl, fld) in [(field1Label, field1), (field2Label, field2), (field3Label, field3), (field4Label, field4)] {
            lbl.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
            fld.controlSize = .small
            fld.usesSingleLineMode = true
            fld.lineBreakMode = .byTruncatingTail
            fld.setContentHuggingPriority(.defaultLow, for: .horizontal)
            fld.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            fld.delegate = self
        }

        inspectorBox.orientation = .vertical
        inspectorBox.alignment = .width
        inspectorBox.spacing = 4
        inspectorBox.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        inspectorBox.wantsLayer = true
        inspectorBox.layer?.cornerRadius = 6
        inspectorBox.layer?.borderWidth = 1
        inspectorBox.layer?.borderColor = NSColor.separatorColor.cgColor
        inspectorBox.addArrangedSubview(emptyInspectorLabel)
        for (lbl, fld) in [(field1Label, field1), (field2Label, field2), (field3Label, field3), (field4Label, field4)] {
            inspectorBox.addArrangedSubview(lbl)
            inspectorBox.addArrangedSubview(fld)
        }

        let rightPane = NSStackView(views: [listScroll, inspectorBox])
        rightPane.orientation = .vertical
        rightPane.alignment = .width
        rightPane.spacing = 8
        rightPane.widthAnchor.constraint(equalToConstant: 300).isActive = true

        let bodyRow = NSStackView(views: [webContainer, rightPane])
        bodyRow.orientation = .horizontal
        bodyRow.spacing = 10
        bodyRow.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        bodyRow.setContentHuggingPriority(.defaultLow, for: .vertical)
        bodyRow.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        webContainer.heightAnchor.constraint(equalTo: bodyRow.heightAnchor).isActive = true
        rightPane.heightAnchor.constraint(equalTo: bodyRow.heightAnchor).isActive = true

        // Editable Source Drawer
        sourceTextView.isEditable = true
        sourceTextView.isRichText = false
        sourceTextView.isAutomaticQuoteSubstitutionEnabled = false
        sourceTextView.isAutomaticDashSubstitutionEnabled = false
        sourceTextView.delegate = self
        sourceTextView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        sourceTextView.textContainerInset = NSSize(width: 8, height: 6)
        sourceTextView.autoresizingMask = [.width]

        sourceScroll.hasVerticalScroller = true
        sourceScroll.borderType = .bezelBorder
        sourceScroll.documentView = sourceTextView
        sourceScroll.heightAnchor.constraint(equalToConstant: 150).isActive = true

        sourceWrapper.orientation = .vertical
        sourceWrapper.alignment = .width
        sourceWrapper.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 0, right: 12)
        sourceWrapper.addArrangedSubview(sourceScroll)
        sourceWrapper.isHidden = true

        // Footer
        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let cancelButton = NSButton(title: L10n.text("Cancel"), target: self, action: #selector(cancelClicked(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        let applyButton = NSButton(title: L10n.text("Apply"), target: self, action: #selector(applyClicked(_:)))
        applyButton.keyEquivalent = "\r"
        applyButton.bezelStyle = .rounded

        let footer = NSStackView(views: [footerSpacer, cancelButton, applyButton])
        footer.spacing = 8
        footer.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 12, right: 12)

        let root = NSStackView(views: [toolbar, bodyRow, sourceWrapper, footer])
        root.orientation = .vertical
        root.alignment = .width
        root.spacing = 4
        panel.contentView = root
    }

    private func configureIconButton(_ button: NSButton, symbol: String, title: String, action: Selector) {
        let label = L10n.text(title)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.imagePosition = .imageOnly
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.target = self
        button.action = action
    }

    // MARK: - WebView

    private func setupWebView() {
        guard let editorURL else { return }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(UniversalScriptMessageHandler(target: self), name: "mermaidUniversalEditor")

        let wv = WKWebView(frame: webContainer.bounds, configuration: config)
        wv.navigationDelegate = self
        wv.translatesAutoresizingMaskIntoConstraints = false
        webContainer.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.leadingAnchor.constraint(equalTo: webContainer.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor),
            wv.topAnchor.constraint(equalTo: webContainer.topAnchor),
            wv.bottomAnchor.constraint(equalTo: webContainer.bottomAnchor)
        ])
        webView = wv
        wv.loadFileURL(editorURL, allowingReadAccessTo: editorURL.deletingLastPathComponent())
    }

    private func teardownWebView() {
        guard let webView else { return }
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "mermaidUniversalEditor")
        webView.navigationDelegate = nil
        webView.removeFromSuperview()
        self.webView = nil
        isReady = false
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let allowed = action.targetFrame?.isMainFrame == true && action.request.url == editorURL
        decisionHandler(allowed ? .allow : .cancel)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "mermaidUniversalEditor", let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        switch type {
        case "ready":
            isReady = true
            pushStateToWebView()
        case "zoomChanged":
            if let z = body["zoom"] as? Double {
                zoom = z
                zoomLabel.stringValue = "\(Int((zoom * 100).rounded()))%"
            }
        case "selectText":
            if let text = body["text"] as? String {
                selectEntryMatching(text: text)
            }
        case "editText":
            if let oldText = body["oldText"] as? String, let newText = body["newText"] as? String {
                applyInlineTextEdit(from: oldText, to: newText)
            }
        default:
            break
        }
    }

    private func pushStateToWebView() {
        guard isReady, let webView else { return }
        let source = document.toMermaid()
        guard let data = try? JSONSerialization.data(withJSONObject: [source]),
              let json = String(data: data, encoding: .utf8) else { return }
        let arg = String(json.dropFirst().dropLast())
        webView.evaluateJavaScript("globalThis.updateUniversalDiagram(\(arg));") { _, _ in }
    }

    // MARK: - Selection & Matching

    private func selectEntryMatching(text: String) {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return }
        if let idx = document.entries.firstIndex(where: { entryMatches($0, text: needle) }) {
            selectedIndex = idx
            tableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
            tableView.scrollRowToVisible(idx)
            updateInspector()
        }
    }

    private func entryMatches(_ entry: MermaidDiagramDocument.Entry, text: String) -> Bool {
        switch entry {
        case .participant(let id, let alias, _, _):
            return id == text || alias == text
        case .message(let from, _, let to, let msg, _):
            return msg == text || from == text || to == text
        case .relation(let from, _, let to, let label, _):
            return label == text || from == text || to == text
        case .item(_, let key, let value, let extra, _):
            return key == text || value == text || extra == text
        case .raw(let raw):
            return raw.contains(text)
        }
    }

    private func applyInlineTextEdit(from oldText: String, to newText: String) {
        let oldTrimmed = oldText.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTrimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !oldTrimmed.isEmpty, oldTrimmed != newTrimmed else { return }

        commitPendingEdits(pushToWebView: false)
        let previous = document
        var mutated = false

        for idx in document.entries.indices {
            switch document.entries[idx] {
            case .participant(let id, let alias, let isActor, let indent):
                if alias == oldTrimmed {
                    document.entries[idx] = .participant(id: id, alias: newTrimmed, isActor: isActor, indent: indent)
                    mutated = true
                } else if id == oldTrimmed {
                    document.entries[idx] = .participant(id: newTrimmed, alias: alias, isActor: isActor, indent: indent)
                    mutated = true
                }
            case .message(let from, let arrow, let to, let msg, let indent):
                if msg == oldTrimmed {
                    document.entries[idx] = .message(from: from, arrow: arrow, to: to, text: newTrimmed, indent: indent)
                    mutated = true
                } else {
                    let nf = from == oldTrimmed ? newTrimmed : from
                    let nt = to == oldTrimmed ? newTrimmed : to
                    if nf != from || nt != to {
                        document.entries[idx] = .message(from: nf, arrow: arrow, to: nt, text: msg, indent: indent)
                        mutated = true
                    }
                }
            case .relation(let from, let conn, let to, let label, let indent):
                if label == oldTrimmed {
                    document.entries[idx] = .relation(from: from, connector: conn, to: to, label: newTrimmed, indent: indent)
                    mutated = true
                } else {
                    let nf = from == oldTrimmed ? newTrimmed : from
                    let nt = to == oldTrimmed ? newTrimmed : to
                    if nf != from || nt != to {
                        document.entries[idx] = .relation(from: nf, connector: conn, to: nt, label: label, indent: indent)
                        mutated = true
                    }
                }
            case .item(let kind, let key, let value, let extra, let indent):
                if key == oldTrimmed {
                    document.entries[idx] = .item(kind: kind, key: newTrimmed, value: value, extra: extra, indent: indent)
                    mutated = true
                } else if value == oldTrimmed {
                    document.entries[idx] = .item(kind: kind, key: key, value: newTrimmed, extra: extra, indent: indent)
                    mutated = true
                } else if extra == oldTrimmed {
                    document.entries[idx] = .item(kind: kind, key: key, value: value, extra: newTrimmed, indent: indent)
                    mutated = true
                }
            case .raw(let raw):
                if raw.contains(oldTrimmed) {
                    document.entries[idx] = .raw(raw.replacingOccurrences(of: oldTrimmed, with: newTrimmed))
                    mutated = true
                }
            }
        }

        if mutated {
            undoStack.append(previous)
            redoStack.removeAll()
            updateUIState()
            pushStateToWebView()
        }
    }

    // MARK: - Actions

    private func mutate(_ block: (inout MermaidDiagramDocument) -> Void) {
        commitPendingEdits(pushToWebView: false)
        let previous = document
        block(&document)
        guard document != previous else { return }
        undoStack.append(previous)
        redoStack.removeAll()
        updateUIState()
        pushStateToWebView()
    }

    @objc private func addItemClicked(_ sender: Any?) {
        mutate { doc in
            selectedIndex = doc.addDefaultEntry()
        }
    }

    @objc private func addParticipantClicked(_ sender: Any?) {
        mutate { doc in
            let existing = Set(doc.sequenceParticipants())
            var n = 1
            while existing.contains("P\(n)") { n += 1 }
            let id = "P\(n)"
            let insertAt = doc.entries.lastIndex(where: {
                if case .participant = $0 { return true }
                return false
            }).map { $0 + 1 } ?? 0
            doc.entries.insert(.participant(id: id, alias: "Participant \(n)", isActor: false, indent: "    "), at: insertAt)
            selectedIndex = insertAt
        }
    }

    @objc private func moveUpClicked(_ sender: Any?) {
        guard let idx = selectedIndex, idx > 0 else { return }
        mutate { doc in
            doc.entries.swapAt(idx, idx - 1)
            selectedIndex = idx - 1
        }
    }

    @objc private func moveDownClicked(_ sender: Any?) {
        guard let idx = selectedIndex, idx + 1 < document.entries.count else { return }
        mutate { doc in
            doc.entries.swapAt(idx, idx + 1)
            selectedIndex = idx + 1
        }
    }

    @objc private func deleteClicked(_ sender: Any?) {
        guard let idx = selectedIndex, document.entries.indices.contains(idx) else { return }
        mutate { doc in
            doc.entries.remove(at: idx)
            if doc.entries.isEmpty {
                selectedIndex = nil
            } else {
                selectedIndex = min(idx, doc.entries.count - 1)
            }
        }
    }

    @objc private func undoClicked(_ sender: Any?) {
        commitPendingEdits(pushToWebView: false)
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(document)
        document = previous
        if let idx = selectedIndex, !document.entries.indices.contains(idx) {
            selectedIndex = document.entries.isEmpty ? nil : document.entries.count - 1
        }
        updateUIState()
        pushStateToWebView()
    }

    @objc private func redoClicked(_ sender: Any?) {
        commitPendingEdits(pushToWebView: false)
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document)
        document = next
        if let idx = selectedIndex, !document.entries.indices.contains(idx) {
            selectedIndex = document.entries.isEmpty ? nil : document.entries.count - 1
        }
        updateUIState()
        pushStateToWebView()
    }

    @objc func undo(_ sender: Any?) { undoClicked(sender) }
    @objc func redo(_ sender: Any?) { redoClicked(sender) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(undo(_:)) {
            return !undoStack.isEmpty || (editSessionBaseline != nil && editSessionBaseline != document)
        }
        if menuItem.action == #selector(redo(_:)) {
            return !redoStack.isEmpty
        }
        return true
    }

    @objc private func zoomOutClicked(_ sender: Any?) { setZoom(zoom / 1.2) }
    @objc private func zoomInClicked(_ sender: Any?) { setZoom(zoom * 1.2) }
    @objc private func resetZoomClicked(_ sender: Any?) { setZoom(1.0) }

    private func setZoom(_ next: Double) {
        zoom = max(0.25, min(3.0, next))
        zoomLabel.stringValue = "\(Int((zoom * 100).rounded()))%"
        webView?.evaluateJavaScript("globalThis.setEditorZoom(\(zoom));") { _, _ in }
    }

    @objc private func toggleSourceClicked(_ sender: Any?) {
        showsSource = sourceToggle.state == .on
        sourceWrapper.isHidden = !showsSource
    }

    @objc private func cancelClicked(_ sender: Any?) {
        dismiss()
    }

    @objc private func applyClicked(_ sender: Any?) {
        commitPendingEdits(pushToWebView: false)
        let onApply = self.onApply
        let output = document.toMermaid()
        if let webView, isReady {
            webView.evaluateJavaScript("globalThis.flushUniversalInlineEditor();") { [weak self] _, _ in
                guard let self else { return }
                let finalOutput = self.document.toMermaid()
                self.dismiss()
                onApply?(finalOutput)
            }
        } else {
            dismiss()
            onApply?(output)
        }
    }

    // MARK: - UI & Inspector Sync

    private func updateUIState() {
        isUpdatingControls = true
        defer { isUpdatingControls = false }

        undoButton.isEnabled = !undoStack.isEmpty
        redoButton.isEnabled = !redoStack.isEmpty
        let hasSelection = selectedIndex != nil && document.entries.indices.contains(selectedIndex!)
        deleteButton.isEnabled = hasSelection
        moveUpButton.isEnabled = hasSelection && (selectedIndex ?? 0) > 0
        moveDownButton.isEnabled = hasSelection && (selectedIndex ?? 0) + 1 < document.entries.count
        zoomLabel.stringValue = "\(Int((zoom * 100).rounded()))%"

        tableView.reloadData()
        if let idx = selectedIndex, document.entries.indices.contains(idx) {
            tableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        }
        if sourceTextView.string != document.toMermaid() {
            sourceTextView.string = document.toMermaid()
        }
        updateInspector()
    }

    private func updateInspector() {
        isUpdatingControls = true
        defer { isUpdatingControls = false }

        let pairs: [(NSTextField, NSTextField)] = [
            (field1Label, field1), (field2Label, field2), (field3Label, field3), (field4Label, field4)
        ]
        for (lbl, fld) in pairs {
            lbl.isHidden = true
            fld.isHidden = true
        }

        guard let idx = selectedIndex, document.entries.indices.contains(idx) else {
            emptyInspectorLabel.isHidden = false
            return
        }
        emptyInspectorLabel.isHidden = true

        func showField(_ index: Int, title: String, value: String) {
            let (lbl, fld) = pairs[index]
            lbl.stringValue = L10n.text(title)
            fld.stringValue = value
            lbl.isHidden = false
            fld.isHidden = false
        }

        switch document.entries[idx] {
        case .participant(let id, let alias, _, _):
            showField(0, title: "ID", value: id)
            showField(1, title: "Alias", value: alias ?? "")
        case .message(let from, let arrow, let to, let text, _):
            showField(0, title: "From", value: from)
            showField(1, title: "Arrow", value: arrow)
            showField(2, title: "To", value: to)
            showField(3, title: "Message", value: text)
        case .relation(let from, let connector, let to, let label, _):
            showField(0, title: "From", value: from)
            showField(1, title: "Connector", value: connector)
            showField(2, title: "To", value: to)
            showField(3, title: "Label", value: label)
        case .item(_, let key, let value, let extra, _):
            showField(0, title: "Label / Key", value: key)
            if !value.isEmpty || document.kind == .pie || document.kind == .gantt || document.kind == .journey || document.kind == .timeline || document.kind == .quadrantChart || document.kind == .sankey || document.kind == .packet || document.kind == .treemap {
                showField(1, title: "Value", value: value)
            }
            if !extra.isEmpty || document.kind == .journey || document.kind == .sankey {
                showField(2, title: "Extra", value: extra)
            }
        case .raw(let line):
            showField(0, title: "Line", value: line)
        }
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        document.entries.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("EntryCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
            let v = NSTableCellView()
            v.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.lineBreakMode = .byTruncatingTail
            tf.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            tf.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(tf)
            v.textField = tf
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 6),
                tf.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -6),
                tf.centerYAnchor.constraint(equalTo: v.centerYAnchor)
            ])
            return v
        }()
        cell.textField?.stringValue = document.entries[row].summaryTitle
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdatingControls else { return }
        commitPendingEdits(pushToWebView: true)
        let row = tableView.selectedRow
        selectedIndex = row >= 0 && row < document.entries.count ? row : nil
        deleteButton.isEnabled = selectedIndex != nil
        moveUpButton.isEnabled = (selectedIndex ?? 0) > 0
        moveDownButton.isEnabled = selectedIndex != nil && (selectedIndex ?? 0) + 1 < document.entries.count
        updateInspector()
    }

    // MARK: - Debounced Editing & Undo Coalescing

    private func scheduleDebouncedRender() {
        renderWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.renderWorkItem = nil
            self.pushStateToWebView()
        }
        renderWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    private func commitPendingEdits(pushToWebView shouldPush: Bool) {
        let hadPending = renderWorkItem != nil
        renderWorkItem?.cancel()
        renderWorkItem = nil
        if let baseline = editSessionBaseline {
            editSessionBaseline = nil
            if baseline != document {
                undoStack.append(baseline)
                redoStack.removeAll()
                undoButton.isEnabled = !undoStack.isEmpty
                redoButton.isEnabled = !redoStack.isEmpty
            }
        }
        if shouldPush && hadPending {
            pushStateToWebView()
        }
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        guard !isUpdatingControls, editSessionBaseline == nil else { return }
        editSessionBaseline = document
    }

    func controlTextDidChange(_ obj: Notification) {
        guard !isUpdatingControls, let idx = selectedIndex, document.entries.indices.contains(idx) else { return }
        if editSessionBaseline == nil { editSessionBaseline = document }

        switch document.entries[idx] {
        case .participant(_, _, let isActor, let indent):
            let newID = field1.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let newAlias = field2.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            document.entries[idx] = .participant(id: newID.isEmpty ? "P" : newID,
                                                 alias: newAlias.isEmpty ? nil : newAlias,
                                                 isActor: isActor, indent: indent)
        case .message(_, _, _, _, let indent):
            document.entries[idx] = .message(
                from: field1.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                arrow: field2.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                to: field3.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                text: field4.stringValue,
                indent: indent
            )
        case .relation(_, _, _, _, let indent):
            document.entries[idx] = .relation(
                from: field1.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                connector: field2.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                to: field3.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                label: field4.stringValue,
                indent: indent
            )
        case .item(let kind, _, _, _, let indent):
            document.entries[idx] = .item(
                kind: kind,
                key: field1.stringValue,
                value: field2.isHidden ? "" : field2.stringValue,
                extra: field3.isHidden ? "" : field3.stringValue,
                indent: indent
            )
        case .raw:
            document.entries[idx] = .raw(field1.stringValue)
        }

        undoButton.isEnabled = true
        sourceTextView.string = document.toMermaid()
        tableView.reloadData(forRowIndexes: IndexSet(integer: idx), columnIndexes: IndexSet(integer: 0))
        scheduleDebouncedRender()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard !isUpdatingControls else { return }
        commitPendingEdits(pushToWebView: true)
    }

    // MARK: - Editable Source Drawer

    func textDidBeginEditing(_ notification: Notification) {
        guard !isUpdatingControls, editSessionBaseline == nil else { return }
        editSessionBaseline = document
    }

    func textDidChange(_ notification: Notification) {
        guard !isUpdatingControls else { return }
        if editSessionBaseline == nil { editSessionBaseline = document }
        if let parsed = MermaidDiagramDocument.parse(sourceTextView.string) {
            document = parsed
            undoButton.isEnabled = true
            tableView.reloadData()
            scheduleDebouncedRender()
        }
    }

    func textDidEndEditing(_ notification: Notification) {
        guard !isUpdatingControls else { return }
        commitPendingEdits(pushToWebView: true)
    }
}

private final class UniversalScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: (any WKScriptMessageHandler)?
    init(target: any WKScriptMessageHandler) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
