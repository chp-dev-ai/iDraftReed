import AppKit
import WebKit

@MainActor
final class MermaidEditorPanel: NSObject, NSWindowDelegate, WKNavigationDelegate, WKScriptMessageHandler, NSTextFieldDelegate, NSMenuItemValidation {
    private enum Selection: Equatable {
        case none
        case subgraph(String)
        case node(String)
        case edge(String)
    }

    private let panel = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
        styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered,
        defer: false
    )
    private let editorURL = Bundle.main.url(forResource: "editor", withExtension: "html", subdirectory: "Mermaid")
    private var webView: WKWebView?
    private var isReady = false
    private var zoom: Double = 1.0

    private let originalChart: MermaidFlowchart
    private var chart: MermaidFlowchart
    private var undoStack: [MermaidFlowchart] = []
    private var redoStack: [MermaidFlowchart] = []
    private var labelEditBaseline: MermaidFlowchart?
    private var labelRenderWorkItem: DispatchWorkItem?
    private var selection: Selection = .none

    // Toolbar controls
    private let directionPopup = NSPopUpButton()
    private let deleteButton = IconButton()
    private let undoButton = IconButton()
    private let redoButton = IconButton()
    private let zoomLabel = NSTextField(labelWithString: "100%")
    private let sourceToggle = NSButton()

    // Inspector bar
    private let inspectorContainer = NSStackView()
    private let emptyHintLabel = NSTextField(labelWithString: "")
    private let complexNotice = NSTextField(labelWithString: "")

    // Subgraph inspector
    private let subgraphRow = NSStackView()
    private let subgraphIDField = NSTextField()
    private let subgraphLabelField = NSTextField()

    // Node inspector
    private let nodeRow = NSStackView()
    private let nodeIDField = NSTextField()
    private let nodeLabelField = NSTextField()
    private let nodeShapePopup = NSPopUpButton()
    private let nodeSubgraphPopup = NSPopUpButton()

    // Edge inspector
    private let edgeRow = NSStackView()
    private let edgeEndpointsLabel = NSTextField(labelWithString: "")
    private let edgeLabelField = NSTextField()
    private let edgeStylePopup = NSPopUpButton()

    // Source preview
    private let sourceResizeHandle = SourceResizeHandle()
    private let sourceWrapper = NSStackView()
    private let sourceScroll = NSScrollView()
    private let sourceTextView = NSTextView()
    private var sourceHeightConstraint: NSLayoutConstraint?
    private var showsSource = false
    private var lastSourceHeight: CGFloat = 180
    private var dragStartSourceHeight: CGFloat = 180

    private let webContainer = NSView()
    private var isUpdatingControls = false

    var onApply: ((String) -> Void)?
    var onClose: (() -> Void)?

    init(flowchart: MermaidFlowchart) {
        self.originalChart = flowchart
        self.chart = flowchart
        super.init()

        panel.title = L10n.text("Edit Mermaid Flowchart")
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.tabbingMode = .disallowed
        panel.collectionBehavior.insert(.fullScreenPrimary)
        panel.contentMinSize = NSSize(width: 640, height: 420)

        setupUI()
        setupWebView()
        updateUIState()
    }

    func show(in window: NSWindow) {
        let available = (window.screen?.visibleFrame ?? window.frame).insetBy(dx: 32, dy: 32)
        let width = min(max(860, window.frame.width * 0.82), available.width)
        let height = min(max(580, window.frame.height * 0.82), available.height)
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
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        teardownWebView()
        let close = onClose
        onApply = nil
        onClose = nil
        close?()
    }

    func windowDidResize(_ notification: Notification) {
        clampSourceHeight()
    }

    private func clampSourceHeight() {
        guard showsSource, let constraint = sourceHeightConstraint,
              let contentHeight = panel.contentView?.bounds.height else { return }
        let maxHeight = max(80, contentHeight - 260)
        if constraint.constant > maxHeight {
            constraint.constant = maxHeight
            lastSourceHeight = maxHeight
        }
    }

    private func setupUI() {
        // --- Toolbar ---
        let directionLabel = NSTextField(labelWithString: L10n.text("Direction"))
        directionLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        directionLabel.textColor = .secondaryLabelColor
        for dir in MermaidFlowchart.Direction.menuCases {
            directionPopup.addItem(withTitle: "\(dir.displayName) (\(dir.rawValue))")
            directionPopup.lastItem?.representedObject = dir.rawValue
        }
        directionPopup.target = self
        directionPopup.action = #selector(directionChanged(_:))
        directionPopup.controlSize = .small

        let addNodeButton = IconButton(title: L10n.text("Add Node"), target: self, action: #selector(addNodeClicked(_:)))
        addNodeButton.image = NSImage(systemSymbolName: "plus.rectangle", accessibilityDescription: nil)
        addNodeButton.imagePosition = .imageLeading
        addNodeButton.bezelStyle = .rounded
        addNodeButton.controlSize = .small

        let addSubgraphButton = IconButton(title: L10n.text("Add Subgraph"), target: self, action: #selector(addSubgraphClicked(_:)))
        addSubgraphButton.image = NSImage(systemSymbolName: "rectangle.dashed.badge.record", accessibilityDescription: nil)
        addSubgraphButton.imagePosition = .imageLeading
        addSubgraphButton.bezelStyle = .rounded
        addSubgraphButton.controlSize = .small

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

        let toolbar = NSStackView(views: [
            directionLabel, directionPopup,
            addNodeButton, addSubgraphButton, deleteButton,
            undoButton, redoButton,
            spacer,
            zoomOut, zoomLabel, zoomIn, resetZoom,
            sourceToggle
        ])
        toolbar.spacing = 6
        toolbar.alignment = .centerY
        toolbar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)

        // --- Canvas container ---
        webContainer.wantsLayer = true
        webContainer.layer?.cornerRadius = 6
        webContainer.layer?.masksToBounds = true
        webContainer.layer?.borderWidth = 1
        webContainer.layer?.borderColor = NSColor.separatorColor.cgColor
        webContainer.setContentHuggingPriority(.defaultLow, for: .vertical)
        webContainer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        // --- Inspector bar ---
        emptyHintLabel.stringValue = L10n.text("Double-click a node to edit its text • Drag a node's dot to connect • Double-click canvas to add a node")
        emptyHintLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        emptyHintLabel.textColor = .secondaryLabelColor
        emptyHintLabel.lineBreakMode = .byTruncatingTail

        complexNotice.stringValue = L10n.text("Advanced lines (such as subgraphs or styles) are preserved verbatim.")
        complexNotice.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        complexNotice.textColor = .systemOrange
        complexNotice.isHidden = !chart.hasComplexSyntax

        // Subgraph row
        let sgTitle = NSTextField(labelWithString: L10n.text("Subgraph"))
        sgTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        let sgIDTitle = NSTextField(labelWithString: L10n.text("ID"))
        sgIDTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        subgraphIDField.delegate = self
        subgraphIDField.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        subgraphIDField.controlSize = .small
        subgraphIDField.placeholderString = L10n.text("Subgraph ID")
        subgraphIDField.widthAnchor.constraint(equalToConstant: 96).isActive = true

        let sgLabelTitle = NSTextField(labelWithString: L10n.text("Label"))
        sgLabelTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        subgraphLabelField.delegate = self
        subgraphLabelField.controlSize = .small
        subgraphLabelField.placeholderString = L10n.text("Subgraph label")
        subgraphLabelField.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true

        let sgSpacer = NSView()
        sgSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let deleteSGBtn = NSButton(title: L10n.text("Delete"), target: self, action: #selector(deleteClicked(_:)))
        deleteSGBtn.bezelStyle = .rounded
        deleteSGBtn.controlSize = .small
        subgraphRow.setViews([sgTitle, sgIDTitle, subgraphIDField, sgLabelTitle, subgraphLabelField, sgSpacer, deleteSGBtn], in: .leading)
        subgraphRow.spacing = 8
        subgraphRow.alignment = .centerY

        // Node row
        let nodeTitle = NSTextField(labelWithString: L10n.text("Node"))
        nodeTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        let nodeIDTitle = NSTextField(labelWithString: L10n.text("ID"))
        nodeIDTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        nodeIDField.delegate = self
        nodeIDField.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        nodeIDField.controlSize = .small
        nodeIDField.placeholderString = L10n.text("Node ID")
        nodeIDField.widthAnchor.constraint(equalToConstant: 96).isActive = true

        let nodeLabelTitle = NSTextField(labelWithString: L10n.text("Label"))
        nodeLabelTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        nodeLabelField.delegate = self
        nodeLabelField.controlSize = .small
        nodeLabelField.placeholderString = L10n.text("Node label")
        nodeLabelField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true

        let shapeTitle = NSTextField(labelWithString: L10n.text("Shape"))
        shapeTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for shape in MermaidFlowchart.NodeShape.allCases {
            nodeShapePopup.addItem(withTitle: shape.displayName)
            nodeShapePopup.lastItem?.representedObject = shape.rawValue
        }
        nodeShapePopup.target = self
        nodeShapePopup.action = #selector(nodeShapeChanged(_:))
        nodeShapePopup.controlSize = .small

        let nodeSGTitle = NSTextField(labelWithString: L10n.text("Subgraph"))
        nodeSGTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        nodeSubgraphPopup.target = self
        nodeSubgraphPopup.action = #selector(nodeSubgraphChanged(_:))
        nodeSubgraphPopup.controlSize = .small

        let nodeSpacer = NSView()
        nodeSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let deleteNodeBtn = NSButton(title: L10n.text("Delete"), target: self, action: #selector(deleteClicked(_:)))
        deleteNodeBtn.bezelStyle = .rounded
        deleteNodeBtn.controlSize = .small

        nodeRow.setViews([nodeTitle, nodeIDTitle, nodeIDField, nodeLabelTitle, nodeLabelField, shapeTitle, nodeShapePopup, nodeSGTitle, nodeSubgraphPopup, nodeSpacer, deleteNodeBtn], in: .leading)
        nodeRow.spacing = 8
        nodeRow.alignment = .centerY

        // Edge row
        let edgeTitle = NSTextField(labelWithString: L10n.text("Edge"))
        edgeTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        edgeEndpointsLabel.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        edgeEndpointsLabel.textColor = .secondaryLabelColor

        let edgeLabelTitle = NSTextField(labelWithString: L10n.text("Label"))
        edgeLabelTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        edgeLabelField.delegate = self
        edgeLabelField.controlSize = .small
        edgeLabelField.placeholderString = L10n.text("Optional edge label")
        edgeLabelField.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true

        let styleTitle = NSTextField(labelWithString: L10n.text("Style"))
        styleTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for style in MermaidFlowchart.EdgeStyle.allCases {
            edgeStylePopup.addItem(withTitle: style.displayName)
            edgeStylePopup.lastItem?.representedObject = style.rawValue
        }
        edgeStylePopup.target = self
        edgeStylePopup.action = #selector(edgeStyleChanged(_:))
        edgeStylePopup.controlSize = .small

        let reverseBtn = NSButton(title: L10n.text("Reverse"), target: self, action: #selector(reverseEdgeClicked(_:)))
        reverseBtn.bezelStyle = .rounded
        reverseBtn.controlSize = .small

        let edgeSpacer = NSView()
        edgeSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let deleteEdgeBtn = NSButton(title: L10n.text("Delete"), target: self, action: #selector(deleteClicked(_:)))
        deleteEdgeBtn.bezelStyle = .rounded
        deleteEdgeBtn.controlSize = .small

        edgeRow.setViews([edgeTitle, edgeEndpointsLabel, edgeLabelTitle, edgeLabelField, styleTitle, edgeStylePopup, reverseBtn, edgeSpacer, deleteEdgeBtn], in: .leading)
        edgeRow.spacing = 8
        edgeRow.alignment = .centerY

        inspectorContainer.orientation = .vertical
        inspectorContainer.alignment = .leading
        inspectorContainer.spacing = 4
        inspectorContainer.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        inspectorContainer.addArrangedSubview(emptyHintLabel)
        inspectorContainer.addArrangedSubview(subgraphRow)
        inspectorContainer.addArrangedSubview(nodeRow)
        inspectorContainer.addArrangedSubview(edgeRow)
        inspectorContainer.addArrangedSubview(complexNotice)

        // --- Source preview with explicit draggable resize handle ---
        sourceTextView.isEditable = false
        sourceTextView.isSelectable = true
        sourceTextView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        sourceTextView.textContainerInset = NSSize(width: 8, height: 6)
        sourceTextView.autoresizingMask = [.width]
        sourceScroll.documentView = sourceTextView
        sourceScroll.hasVerticalScroller = true
        sourceScroll.borderType = .bezelBorder

        let heightConstraint = sourceScroll.heightAnchor.constraint(equalToConstant: lastSourceHeight)
        heightConstraint.priority = .required
        heightConstraint.isActive = true
        sourceHeightConstraint = heightConstraint

        sourceResizeHandle.isHidden = true
        sourceResizeHandle.onDragBegan = { [weak self] in
            guard let self else { return }
            self.dragStartSourceHeight = self.sourceHeightConstraint?.constant ?? self.lastSourceHeight
        }
        sourceResizeHandle.onDragDelta = { [weak self] deltaY in
            guard let self, let constraint = self.sourceHeightConstraint, let contentHeight = self.panel.contentView?.bounds.height else { return }
            // Dragging upward (positive deltaY in AppKit screen coordinates) increases source height.
            let maxHeight = max(120, contentHeight - 260)
            let next = min(max(80, self.dragStartSourceHeight + deltaY), maxHeight)
            constraint.constant = next
            self.lastSourceHeight = next
        }

        sourceWrapper.orientation = .vertical
        sourceWrapper.alignment = .width
        sourceWrapper.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 2, right: 12)
        sourceWrapper.setViews([sourceScroll], in: .top)
        sourceWrapper.isHidden = true

        // --- Footer ---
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

        // --- Root stack ---
        let canvasWrapper = NSStackView(views: [webContainer])
        canvasWrapper.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        canvasWrapper.orientation = .vertical
        canvasWrapper.alignment = .width
        canvasWrapper.setContentHuggingPriority(.defaultLow, for: .vertical)

        let root = NSStackView(views: [toolbar, canvasWrapper, inspectorContainer, sourceResizeHandle, sourceWrapper, footer])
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

    private func setupWebView() {
        guard let editorURL else { return }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(WeakScriptMessageHandler(target: self), name: "mermaidEditor")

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
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "mermaidEditor")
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
        guard message.name == "mermaidEditor", let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        switch type {
        case "ready":
            isReady = true
            pushStateToWebView()
        case "select":
            let kind = body["kind"] as? String ?? "none"
            let id = body["id"] as? String
            switch kind {
            case "subgraph":
                selection = id.map(Selection.subgraph) ?? .none
            case "node":
                selection = id.map(Selection.node) ?? .none
            case "edge":
                selection = id.map(Selection.edge) ?? .none
            default:
                selection = .none
            }
            updateUIState()
        case "renameSubgraphLabel":
            if let id = body["id"] as? String, let label = body["label"] as? String {
                mutate { c in
                    if let idx = c.subgraphs.firstIndex(where: { $0.id == id }) {
                        c.subgraphs[idx].label = label
                    }
                }
            }
        case "renameEdgeLabel":
            if let id = body["id"] as? String, let label = body["label"] as? String {
                mutate { c in
                    if let idx = c.edges.firstIndex(where: { $0.id == id }) {
                        c.edges[idx].label = label
                    }
                }
            }
        case "renameNodeLabel":
            if let id = body["id"] as? String, let label = body["label"] as? String {
                mutate { c in
                    if let idx = c.nodes.firstIndex(where: { $0.id == id }) {
                        c.nodes[idx].label = label
                    }
                }
            }
        case "editNode":
            if let id = body["id"] as? String {
                selection = .node(id)
                updateUIState()
                panel.makeFirstResponder(nodeLabelField)
                nodeLabelField.selectText(nil)
            }
        case "editEdge":
            if let id = body["id"] as? String {
                selection = .edge(id)
                updateUIState()
                panel.makeFirstResponder(edgeLabelField)
                edgeLabelField.selectText(nil)
            }
        case "addNode":
            addNodeClicked(nil)
        case "addEdge":
            if let from = body["from"] as? String, let to = body["to"] as? String {
                mutate { c in
                    if let edge = c.addEdge(from: from, to: to) {
                        selection = .edge(edge.id)
                    }
                }
            }
        case "reconnectEdge":
            guard let id = body["id"] as? String else { return }
            if let to = body["to"] as? String {
                mutate { c in _ = c.reconnectEdge(id: id, to: to) }
            } else if let from = body["from"] as? String {
                mutate { c in _ = c.reconnectEdge(id: id, from: from) }
            }
        case "deleteSelected":
            deleteClicked(nil)
        case "zoomChanged":
            if let z = body["zoom"] as? Double {
                zoom = z
                zoomLabel.stringValue = "\(Int((zoom * 100).rounded()))%"
            }
        default:
            break
        }
    }

    private func mutate(_ transform: (inout MermaidFlowchart) -> Void) {
        let previous = chart
        transform(&chart)
        guard chart != previous else { return }
        undoStack.append(previous)
        redoStack.removeAll()
        updateUIState()
        pushStateToWebView()
    }

    private func pushStateToWebView() {
        guard isReady, let webView else { return }
        let selectedKind: String
        let selectedID: String?
        switch selection {
        case .none:
            selectedKind = "none"
            selectedID = nil
        case .subgraph(let id):
            selectedKind = "subgraph"
            selectedID = id
        case .node(let id):
            selectedKind = "node"
            selectedID = id
        case .edge(let id):
            selectedKind = "edge"
            selectedID = id
        }

        let payload: [String: Any] = [
            "source": chart.renderMermaid(),
            "subgraphs": chart.subgraphs.map { ["id": $0.id, "label": $0.label, "parentID": $0.parentID ?? ""] },
            "nodes": chart.nodes.map { ["id": $0.id, "label": $0.label, "shape": $0.shape.rawValue] },
            "edges": chart.edges.map { ["id": $0.id, "from": $0.from, "to": $0.to, "style": $0.style.rawValue, "label": $0.label] },
            "selectedKind": selectedKind,
            "selectedID": selectedID as Any
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("globalThis.updateEditorState(\(json));") { _, _ in }
    }

    private func updateUIState() {
        isUpdatingControls = true
        defer { isUpdatingControls = false }

        // Direction popup
        let targetDir = chart.direction == .tb ? MermaidFlowchart.Direction.td.rawValue : chart.direction.rawValue
        if let idx = directionPopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == targetDir }) {
            directionPopup.selectItem(at: idx)
        }

        undoButton.isEnabled = !undoStack.isEmpty
        redoButton.isEnabled = !redoStack.isEmpty
        deleteButton.isEnabled = selection != .none
        zoomLabel.stringValue = "\(Int((zoom * 100).rounded()))%"
        sourceTextView.string = chart.toMermaid()

        switch selection {
        case .none:
            emptyHintLabel.isHidden = false
            subgraphRow.isHidden = true
            nodeRow.isHidden = true
            edgeRow.isHidden = true
        case .subgraph(let id):
            if let sg = chart.subgraphs.first(where: { $0.id == id }) {
                emptyHintLabel.isHidden = true
                subgraphRow.isHidden = false
                nodeRow.isHidden = true
                edgeRow.isHidden = true
                if subgraphIDField.stringValue != sg.id {
                    subgraphIDField.stringValue = sg.id
                }
                subgraphIDField.textColor = .labelColor
                subgraphIDField.toolTip = nil
                if subgraphLabelField.stringValue != sg.label {
                    subgraphLabelField.stringValue = sg.label
                }
            } else {
                selection = .none
                emptyHintLabel.isHidden = false
                subgraphRow.isHidden = true
                nodeRow.isHidden = true
                edgeRow.isHidden = true
            }
        case .node(let id):
            if let node = chart.nodes.first(where: { $0.id == id }) {
                emptyHintLabel.isHidden = true
                subgraphRow.isHidden = true
                nodeRow.isHidden = false
                edgeRow.isHidden = true
                if nodeIDField.stringValue != node.id {
                    nodeIDField.stringValue = node.id
                }
                nodeIDField.textColor = .labelColor
                nodeIDField.toolTip = nil
                if nodeLabelField.stringValue != node.label {
                    nodeLabelField.stringValue = node.label
                }
                if let idx = nodeShapePopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == node.shape.rawValue }) {
                    nodeShapePopup.selectItem(at: idx)
                }
                nodeSubgraphPopup.removeAllItems()
                nodeSubgraphPopup.addItem(withTitle: L10n.text("None"))
                nodeSubgraphPopup.lastItem?.representedObject = ""
                for sg in chart.subgraphs {
                    nodeSubgraphPopup.addItem(withTitle: sg.label)
                    nodeSubgraphPopup.lastItem?.representedObject = sg.id
                }
                let targetSG = node.subgraphID ?? ""
                if let idx = nodeSubgraphPopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == targetSG }) {
                    nodeSubgraphPopup.selectItem(at: idx)
                }
            } else {
                selection = .none
                emptyHintLabel.isHidden = false
                subgraphRow.isHidden = true
                nodeRow.isHidden = true
                edgeRow.isHidden = true
            }
        case .edge(let id):
            if let edge = chart.edges.first(where: { $0.id == id }) {
                emptyHintLabel.isHidden = true
                subgraphRow.isHidden = true
                nodeRow.isHidden = true
                edgeRow.isHidden = false
                edgeEndpointsLabel.stringValue = "\(edge.from) → \(edge.to)"
                if edgeLabelField.stringValue != edge.label {
                    edgeLabelField.stringValue = edge.label
                }
                if let idx = edgeStylePopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == edge.style.rawValue }) {
                    edgeStylePopup.selectItem(at: idx)
                }
            } else {
                selection = .none
                emptyHintLabel.isHidden = false
                subgraphRow.isHidden = true
                nodeRow.isHidden = true
                edgeRow.isHidden = true
            }
        }
    }

    // MARK: - Actions

    @objc private func directionChanged(_ sender: NSPopUpButton) {
        guard !isUpdatingControls,
              let raw = sender.selectedItem?.representedObject as? String,
              let dir = MermaidFlowchart.Direction(rawValue: raw) else { return }
        mutate { $0.direction = dir }
    }

    @objc private func addNodeClicked(_ sender: Any?) {
        mutate { c in
            let parentSG: String?
            switch selection {
            case .subgraph(let id): parentSG = id
            case .node(let id): parentSG = c.nodes.first(where: { $0.id == id })?.subgraphID
            default: parentSG = nil
            }
            var node = c.addNode(label: L10n.text("New Node"), shape: .rect)
            if let parentSG, let idx = c.nodes.firstIndex(where: { $0.id == node.id }) {
                node.subgraphID = parentSG
                c.nodes[idx].subgraphID = parentSG
            }
            selection = .node(node.id)
        }
    }

    @objc private func addSubgraphClicked(_ sender: Any?) {
        mutate { c in
            let parentSG: String?
            if case .subgraph(let id) = selection { parentSG = id } else { parentSG = nil }
            let sg = c.addSubgraph(label: L10n.text("New Subgraph"), parentID: parentSG)
            selection = .subgraph(sg.id)
        }
    }

    @objc private func deleteClicked(_ sender: Any?) {
        switch selection {
        case .none:
            return
        case .subgraph(let id):
            mutate { c in
                _ = c.removeSubgraph(id: id)
                selection = .none
            }
        case .node(let id):
            mutate { c in
                c.removeNode(id: id)
                selection = .none
            }
        case .edge(let id):
            mutate { c in
                c.removeEdge(id: id)
                selection = .none
            }
        }
    }

    @objc private func undoClicked(_ sender: Any?) {
        commitPendingLabelEdit(pushToWebView: false)
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(chart)
        chart = previous
        updateUIState()
        pushStateToWebView()
    }

    @objc private func redoClicked(_ sender: Any?) {
        commitPendingLabelEdit(pushToWebView: false)
        guard let next = redoStack.popLast() else { return }
        undoStack.append(chart)
        chart = next
        updateUIState()
        pushStateToWebView()
    }

    @objc func undo(_ sender: Any?) {
        undoClicked(sender)
    }

    @objc func redo(_ sender: Any?) {
        redoClicked(sender)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(undo(_:)) {
            return !undoStack.isEmpty || (labelEditBaseline != nil && labelEditBaseline != chart)
        }
        if menuItem.action == #selector(redo(_:)) {
            return !redoStack.isEmpty
        }
        return true
    }

    @objc private func zoomOutClicked(_ sender: Any?) {
        setZoom(zoom / 1.2)
    }

    @objc private func zoomInClicked(_ sender: Any?) {
        setZoom(zoom * 1.2)
    }

    @objc private func resetZoomClicked(_ sender: Any?) {
        setZoom(1.0)
    }

    private func setZoom(_ next: Double) {
        zoom = max(0.25, min(3.0, next))
        zoomLabel.stringValue = "\(Int((zoom * 100).rounded()))%"
        webView?.evaluateJavaScript("globalThis.setEditorZoom(\(zoom));") { _, _ in }
    }

    @objc private func toggleSourceClicked(_ sender: NSButton) {
        let shouldShow = sender.state == .on
        showsSource = shouldShow
        sourceResizeHandle.isHidden = !shouldShow
        sourceWrapper.isHidden = !shouldShow
        if shouldShow, let contentHeight = panel.contentView?.bounds.height {
            let maxHeight = max(120, contentHeight - 260)
            sourceHeightConstraint?.constant = min(max(80, lastSourceHeight), maxHeight)
        }
    }

    @objc private func nodeShapeChanged(_ sender: NSPopUpButton) {
        guard !isUpdatingControls,
              case .node(let id) = selection,
              let raw = sender.selectedItem?.representedObject as? String,
              let shape = MermaidFlowchart.NodeShape(rawValue: raw) else { return }
        mutate { c in
            if let idx = c.nodes.firstIndex(where: { $0.id == id }) {
                c.nodes[idx].shape = shape
            }
        }
    }

    @objc private func nodeSubgraphChanged(_ sender: NSPopUpButton) {
        guard !isUpdatingControls,
              case .node(let id) = selection,
              let raw = sender.selectedItem?.representedObject as? String else { return }
        let target: String? = raw.isEmpty ? nil : raw
        mutate { c in _ = c.moveNode(id: id, toSubgraph: target) }
    }

    @objc private func edgeStyleChanged(_ sender: NSPopUpButton) {
        guard !isUpdatingControls,
              case .edge(let id) = selection,
              let raw = sender.selectedItem?.representedObject as? String,
              let style = MermaidFlowchart.EdgeStyle(rawValue: raw) else { return }
        mutate { c in
            if let idx = c.edges.firstIndex(where: { $0.id == id }) {
                c.edges[idx].style = style
            }
        }
    }

    @objc private func reverseEdgeClicked(_ sender: Any?) {
        guard case .edge(let id) = selection else { return }
        mutate { c in _ = c.reverseEdge(id: id) }
    }

    @objc private func cancelClicked(_ sender: Any?) {
        dismiss()
    }

    @objc private func applyClicked(_ sender: Any?) {
        commitPendingLabelEdit(pushToWebView: false)
        // Validate focused native ID fields first; do not silently revert and close.
        if let responder = panel.firstResponder as? NSTextView,
           let field = responder.delegate as? NSTextField {
            if field === nodeIDField, case .node(let oldID) = selection {
                let candidate = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate != oldID && (!MermaidFlowchart.isValidNodeID(candidate)
                    || chart.nodes.contains(where: { $0.id == candidate })
                    || chart.subgraphs.contains(where: { $0.id == candidate })) {
                    NSSound.beep()
                    return
                }
            } else if field === subgraphIDField, case .subgraph(let oldID) = selection {
                let candidate = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate != oldID && (!MermaidFlowchart.isValidNodeID(candidate)
                    || chart.subgraphs.contains(where: { $0.id == candidate })
                    || chart.nodes.contains(where: { $0.id == candidate })) {
                    NSSound.beep()
                    return
                }
            }
        }
        panel.makeFirstResponder(nil)

        let finish: () -> Void = { [weak self] in
            guard let self else { return }
            if self.chart != self.originalChart {
                self.onApply?(self.chart.toMermaid())
            }
            self.dismiss()
        }

        // Flush any active floating inline editor in WebView before applying so the last keystroke is never lost.
        guard isReady, let webView else {
            finish()
            return
        }
        webView.evaluateJavaScript("globalThis.flushInlineEditor ? globalThis.flushInlineEditor() : null;") { [weak self] result, _ in
            guard let self else { return }
            if let dict = result as? [String: Any],
               let messageType = dict["messageType"] as? String,
               let id = dict["id"] as? String,
               let label = dict["label"] as? String {
                switch messageType {
                case "renameNodeLabel":
                    if let idx = self.chart.nodes.firstIndex(where: { $0.id == id }) {
                        self.chart.nodes[idx].label = label
                    }
                case "renameSubgraphLabel":
                    if let idx = self.chart.subgraphs.firstIndex(where: { $0.id == id }) {
                        self.chart.subgraphs[idx].label = label
                    }
                case "renameEdgeLabel":
                    if let idx = self.chart.edges.firstIndex(where: { $0.id == id }) {
                        self.chart.edges[idx].label = label
                    }
                default:
                    break
                }
            }
            finish()
        }
    }

    // MARK: - NSTextFieldDelegate

    private func scheduleDebouncedLabelRender() {
        labelRenderWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.labelRenderWorkItem = nil
            self.pushStateToWebView()
        }
        labelRenderWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    private func commitPendingLabelEdit(pushToWebView shouldPush: Bool) {
        let hadPendingRender = labelRenderWorkItem != nil
        labelRenderWorkItem?.cancel()
        labelRenderWorkItem = nil
        if let baseline = labelEditBaseline {
            labelEditBaseline = nil
            if baseline != chart {
                undoStack.append(baseline)
                redoStack.removeAll()
                undoButton.isEnabled = !undoStack.isEmpty
                redoButton.isEnabled = !redoStack.isEmpty
            }
        }
        if shouldPush && hadPendingRender {
            pushStateToWebView()
        }
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        guard !isUpdatingControls, let field = obj.object as? NSTextField else { return }
        if field === subgraphLabelField || field === nodeLabelField || field === edgeLabelField {
            if labelEditBaseline == nil {
                labelEditBaseline = chart
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard !isUpdatingControls, let field = obj.object as? NSTextField else { return }
        if field === subgraphIDField, case .subgraph(let id) = selection {
            let candidate = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let valid = candidate == id || (MermaidFlowchart.isValidNodeID(candidate)
                && !chart.subgraphs.contains(where: { $0.id == candidate })
                && !chart.nodes.contains(where: { $0.id == candidate }))
            field.textColor = valid ? .labelColor : .systemRed
            field.toolTip = valid ? nil : L10n.text("Node ID must be unique and contain only letters, digits, underscores, or hyphens.")
        } else if field === subgraphLabelField, case .subgraph(let id) = selection {
            let value = field.stringValue
            if let idx = chart.subgraphs.firstIndex(where: { $0.id == id }), chart.subgraphs[idx].label != value {
                if labelEditBaseline == nil { labelEditBaseline = chart }
                chart.subgraphs[idx].label = value
                undoButton.isEnabled = true
                sourceTextView.string = chart.toMermaid()
                scheduleDebouncedLabelRender()
            }
        } else if field === nodeIDField, case .node(let id) = selection {
            let candidate = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let valid = candidate == id || (MermaidFlowchart.isValidNodeID(candidate)
                && !chart.nodes.contains(where: { $0.id == candidate })
                && !chart.subgraphs.contains(where: { $0.id == candidate }))
            field.textColor = valid ? .labelColor : .systemRed
            field.toolTip = valid ? nil : L10n.text("Node ID must be unique and contain only letters, digits, underscores, or hyphens.")
        } else if field === nodeLabelField, case .node(let id) = selection {
            let value = field.stringValue
            if let idx = chart.nodes.firstIndex(where: { $0.id == id }), chart.nodes[idx].label != value {
                if labelEditBaseline == nil { labelEditBaseline = chart }
                chart.nodes[idx].label = value
                undoButton.isEnabled = true
                sourceTextView.string = chart.toMermaid()
                scheduleDebouncedLabelRender()
            }
        } else if field === edgeLabelField, case .edge(let id) = selection {
            let value = field.stringValue
            if let idx = chart.edges.firstIndex(where: { $0.id == id }), chart.edges[idx].label != value {
                if labelEditBaseline == nil { labelEditBaseline = chart }
                chart.edges[idx].label = value
                undoButton.isEnabled = true
                sourceTextView.string = chart.toMermaid()
                scheduleDebouncedLabelRender()
            }
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard !isUpdatingControls, let field = obj.object as? NSTextField else { return }
        if field === nodeIDField, case .node(let oldID) = selection {
            commitNodeRename(from: oldID, to: field.stringValue)
        } else if field === subgraphIDField, case .subgraph(let oldID) = selection {
            commitSubgraphRename(from: oldID, to: field.stringValue)
        } else if field === subgraphLabelField || field === nodeLabelField || field === edgeLabelField {
            commitPendingLabelEdit(pushToWebView: true)
        }
    }

    private func commitSubgraphRename(from oldID: String, to rawNewID: String) {
        let newID = rawNewID.trimmingCharacters(in: .whitespacesAndNewlines)
        if newID == oldID {
            subgraphIDField.stringValue = oldID
            subgraphIDField.textColor = .labelColor
            subgraphIDField.toolTip = nil
            return
        }
        var updated = chart
        if updated.renameSubgraph(from: oldID, to: newID) {
            undoStack.append(chart)
            redoStack.removeAll()
            chart = updated
            selection = .subgraph(newID)
            updateUIState()
            pushStateToWebView()
        } else {
            subgraphIDField.stringValue = oldID
            subgraphIDField.textColor = .labelColor
            subgraphIDField.toolTip = nil
            NSSound.beep()
        }
    }

    private func commitNodeRename(from oldID: String, to rawNewID: String) {
        let newID = rawNewID.trimmingCharacters(in: .whitespacesAndNewlines)
        if newID == oldID {
            nodeIDField.stringValue = oldID
            nodeIDField.textColor = .labelColor
            nodeIDField.toolTip = nil
            return
        }
        var updated = chart
        if updated.renameNode(from: oldID, to: newID) {
            undoStack.append(chart)
            redoStack.removeAll()
            chart = updated
            selection = .node(newID)
            updateUIState()
            pushStateToWebView()
        } else {
            // Revert invalid or duplicate ID.
            nodeIDField.stringValue = oldID
            nodeIDField.textColor = .labelColor
            nodeIDField.toolTip = nil
            NSSound.beep()
        }
    }
}

private final class SourceResizeHandle: NSView {
    var onDragBegan: (() -> Void)?
    var onDragDelta: ((CGFloat) -> Void)?
    private var dragStartScreenY: CGFloat?

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 10)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // Subtle full-width hairline separator
        NSColor.separatorColor.withAlphaComponent(0.6).setFill()
        NSRect(x: 12, y: bounds.midY - 0.5, width: max(0, bounds.width - 24), height: 1).fill()

        // Centered pill grip indicator so users immediately see it is draggable
        let pillWidth: CGFloat = 36
        let pillHeight: CGFloat = 4
        let pillRect = NSRect(
            x: bounds.midX - pillWidth / 2,
            y: bounds.midY - pillHeight / 2,
            width: pillWidth,
            height: pillHeight
        )
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: pillRect, xRadius: pillHeight / 2, yRadius: pillHeight / 2).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        dragStartScreenY = window.convertPoint(toScreen: event.locationInWindow).y
        onDragBegan?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let startY = dragStartScreenY else { return }
        let currentY = window.convertPoint(toScreen: event.locationInWindow).y
        onDragDelta?(currentY - startY)
    }

    override func mouseUp(with event: NSEvent) {
        dragStartScreenY = nil
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: (any WKScriptMessageHandler)?

    init(target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
