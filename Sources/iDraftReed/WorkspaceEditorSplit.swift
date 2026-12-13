import AppKit

/// One native divider per window. Each document owns its editor, scroll position and navigation view.
final class WorkspaceEditorSplit: NSSplitViewController {
    let sidebarHost = WorkspaceSidebarHost()
    private let scrollHost = NSView()
    let notice = NSTextField(wrappingLabelWithString: "")
    let wordCount = NSTextField(labelWithString: "")
    private let smaller = IconButton(title: "−", target: nil, action: #selector(MarkdownTextView.zoomEditor(_:)))
    private let larger = IconButton(title: "+", target: nil, action: #selector(MarkdownTextView.zoomEditor(_:)))
    private let zoom = IconButton(title: 1.0.formatted(.percent), target: nil, action: #selector(MarkdownTextView.zoomEditor(_:)))
    private let navigation = NSViewController()
    private(set) lazy var navigationItem = NSSplitViewItem(sidebarWithViewController: navigation)

    init() {
        super.init(nibName: nil, bundle: nil)
        notice.textColor = .secondaryLabelColor
        notice.setContentHuggingPriority(.required, for: .vertical)

        wordCount.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        wordCount.textColor = .secondaryLabelColor
        wordCount.alignment = .right
        wordCount.setContentCompressionResistancePriority(.required, for: .vertical)

        smaller.image = NSImage(systemSymbolName: "minus", accessibilityDescription: nil)
        larger.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        zoom.font = wordCount.font
        zoom.setContentHuggingPriority(.required, for: .horizontal)
        for (button, command) in [(smaller, MarkdownTextView.Zoom.smaller), (zoom, .actualSize), (larger, .larger)] {
            button.tag = command.rawValue
            button.imagePosition = button.image == nil ? .noImage : .imageOnly
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.toolTip = command.title
            button.setAccessibilityLabel(command.title)
        }
        smaller.isEnabled = true
        zoom.isEnabled = false
        let zoomControls = NSStackView(views: [smaller, zoom, larger])
        zoomControls.spacing = 4
        let status: NSView
        if EngineEditor.enabled {
            // The native zoom controls can report a different vertical
            // alignment rect after mounting. Keep the row independent of
            // that change, with both controls centered in the same space.
            let row = NSView()
            for child in [wordCount, zoomControls] {
                child.translatesAutoresizingMaskIntoConstraints = false
                row.addSubview(child)
            }
            let width = wordCount.leadingAnchor.constraint(greaterThanOrEqualTo: row.leadingAnchor, constant: 12)
            width.priority = .defaultHigh
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(equalToConstant: 26),
                zoomControls.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                zoomControls.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
                wordCount.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                wordCount.trailingAnchor.constraint(equalTo: zoomControls.leadingAnchor, constant: -12),
                width
            ])
            status = row
        } else {
            let row = NSStackView(views: [NSView(), wordCount, zoomControls])
            row.alignment = .centerY
            row.spacing = 12
            row.edgeInsets = NSEdgeInsets(top: 3, left: 12, bottom: 7, right: 14)
            row.setContentHuggingPriority(.required, for: .vertical)
            row.setContentCompressionResistancePriority(.required, for: .vertical)
            status = row
        }

        let content = NSStackView(views: [notice, scrollHost, status])
        content.orientation = .vertical
        content.alignment = .width
        content.spacing = 0
        splitView.isVertical = true
        navigation.view = sidebarHost
        let sidebarItem = navigationItem
        sidebarItem.minimumThickness = 190
        sidebarItem.maximumThickness = 420
        sidebarItem.canCollapse = true
        addSplitViewItem(sidebarItem)
        let documentPane = NSViewController()
        let pane = NSView()
        let dragHandle = SidebarDragHandle(splitView: splitView) { [weak sidebarItem, weak self] width in
            guard let sidebarItem, let self else { return }
            let minimum = sidebarItem.minimumThickness
            let collapsed = width < minimum / 2
            if sidebarItem.isCollapsed != collapsed {
                sidebarItem.isCollapsed = collapsed
                self.view.layoutSubtreeIfNeeded()
            }
            if !collapsed {
                let position = min(sidebarItem.maximumThickness, max(minimum, width))
                self.splitView.setPosition(position, ofDividerAt: 0)
            }
        }
        for subview in [content, dragHandle] {
            pane.addSubview(subview)
            subview.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            content.topAnchor.constraint(equalTo: pane.topAnchor),
            content.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            dragHandle.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            dragHandle.topAnchor.constraint(equalTo: pane.topAnchor),
            dragHandle.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            dragHandle.widthAnchor.constraint(equalToConstant: 10)
        ])
        documentPane.view = pane
        addSplitViewItem(NSSplitViewItem(viewController: documentPane))
    }

    required init?(coder: NSCoder) { fatalError("Workspace editor split is created programmatically.") }

    func display(sidebar: NSView, scrollView: NSScrollView, editor: any WorkspaceEditor,
                 restoring geometry: (collapsed: Bool, width: CGFloat)?) {
        if let geometry, isViewLoaded, view.window != nil,
           navigationItem.isCollapsed != geometry.collapsed ||
            (!geometry.collapsed && geometry.width > 0 && abs(sidebarHost.bounds.width - geometry.width) >= 1) {
            // Resolve the divider before attaching the next TextKit viewport at its reading width.
            scrollHost.subviews.first?.removeFromSuperview()
            navigationItem.isCollapsed = geometry.collapsed
            view.layoutSubtreeIfNeeded()
            if !geometry.collapsed && geometry.width > 0 {
                splitView.setPosition(geometry.width, ofDividerAt: 0)
                view.layoutSubtreeIfNeeded()
            }
        }
        sidebarHost.display(sidebar)
        replaceView(in: scrollHost, with: scrollView)
        for button in [smaller, zoom, larger] { button.target = editor }
        editor.onZoomChanged = { [weak self, weak scrollView] percent in
            guard let self else { return }
            zoom.title = (Double(percent) / 100).formatted(.percent)
            zoom.isEnabled = percent != 100
            if let scrollView {
                smaller.isEnabled = scrollView.magnification > scrollView.minMagnification
                larger.isEnabled = scrollView.magnification < scrollView.maxMagnification
            }
        }
        editor.onZoomChanged?(Int((scrollView.magnification * 100).rounded()))
    }

    func clear() {
        sidebarHost.clear()
        scrollHost.subviews.first?.removeFromSuperview()
        for button in [smaller, zoom, larger] { button.target = nil }
    }

    private func replaceView(in host: NSView, with view: NSView) {
        guard view.superview !== host else { return }
        host.subviews.first?.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = [.width, .height]
        view.frame = host.bounds
        host.addSubview(view)
    }
}

private final class SidebarDragHandle: NSView {
    private weak var splitView: NSSplitView?
    private let moveDivider: (CGFloat) -> Void
    private var pointerOffset: CGFloat?

    init(splitView: NSSplitView, moveDivider: @escaping (CGFloat) -> Void) {
        self.splitView = splitView
        self.moveDivider = moveDivider
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("Sidebar drag handle is created programmatically.") }

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        guard let splitView else { return }
        pointerOffset = splitView.convert(event.locationInWindow, from: nil).x - convert(bounds, to: splitView).minX
    }

    override func mouseDragged(with event: NSEvent) {
        guard let splitView, let pointerOffset else { return }
        moveDivider(splitView.convert(event.locationInWindow, from: nil).x - pointerOffset)
    }

    override func mouseUp(with event: NSEvent) {
        pointerOffset = nil
    }
}

/// The file tree stays in the window while two file-tree tabs exchange their controls.
final class WorkspaceSidebarHost: NSView {
    private weak var navigation: NSView?
    private weak var panel: NSView?
    private weak var tree: FolderBrowser?

    func display(_ sidebar: NSView) {
        guard navigation !== sidebar else { return }
        navigation?.removeFromSuperview()
        navigation = sidebar
        sidebar.autoresizingMask = [.width, .height]
        sidebar.frame = bounds
        addSubview(sidebar, positioned: .below, relativeTo: tree)
    }

    func display(_ browser: FolderBrowser, in panel: NSView) {
        self.panel = panel
        if tree !== browser {
            tree?.removeFromSuperview()
            tree = browser
            browser.translatesAutoresizingMaskIntoConstraints = true
            browser.autoresizingMask = []
            addSubview(browser)
        }
        alignFileTree()
    }

    func alignFileTree() {
        guard let tree, let panel, panel.isDescendant(of: self) else { return }
        let frame = panel.convert(panel.bounds, to: self)
        if tree.frame != frame { tree.frame = frame }
    }

    func release(_ browser: FolderBrowser, keepMounted: Bool) {
        guard browser === tree else { return }
        panel = nil
        if !keepMounted { removeUnclaimedTree() }
    }

    func removeUnclaimedTree() {
        if panel == nil {
            tree?.removeFromSuperview()
            tree = nil
        }
    }

    func clear() {
        panel = nil
        removeUnclaimedTree()
        navigation?.removeFromSuperview()
        navigation = nil
    }
}
