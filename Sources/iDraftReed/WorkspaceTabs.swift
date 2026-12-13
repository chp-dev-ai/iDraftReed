import AppKit

@MainActor
final class WorkspaceTabs: NSView {
    weak var workspace: DocumentWorkspace?
    private let scroll = NSScrollView()
    private let stack = NSStackView()
    private let all = IconButton(title: "", target: nil, action: nil)
    private var dropIndicator: NSView?
    private var buttons: [TabButton] = []
    private let tabAreaHeight: CGFloat = 38
    private lazy var rowHeight = heightAnchor.constraint(equalToConstant: 0)

    init() {
        super.init(frame: .zero)
        let background = NSVisualEffectView()
        background.material = .headerView
        background.blendingMode = .withinWindow
        let divider = NSBox()
        divider.boxType = .separator
        let plus = IconButton(title: "", target: self, action: #selector(addTab(_:)))
        configure(plus, label: "New Tab", symbol: "plus")
        configure(all, label: "Show All Tabs", symbol: "square.on.square")
        all.target = self
        all.action = #selector(showAll(_:))
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.alignment = .centerY
        scroll.documentView = stack
        scroll.drawsBackground = false
        scroll.horizontalScrollElasticity = .automatic
        scroll.hasHorizontalScroller = false
        let controls = NSStackView(views: [plus, all])
        controls.spacing = 1
        controls.edgeInsets = NSEdgeInsets(top: 0, left: 3, bottom: 0, right: 5)
        for view in [background, scroll, controls, divider] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            rowHeight,
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: controls.leadingAnchor),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor),
            controls.centerYAnchor.constraint(equalTo: scroll.contentView.centerYAnchor),
            divider.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor)
        ])
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("WorkspaceTabs is created programmatically.") }

    private func configure(_ button: NSButton, label: String, symbol: String) {
        let title = L10n.text(label)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.widthAnchor.constraint(equalToConstant: 27).isActive = true
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    func reload(tabs: [WorkspaceTab], selected: ObjectIdentifier?, revealSelected: Bool = true) {
        let visibleOrigin = scroll.contentView.bounds.origin
        if buttons.count != tabs.count || !zip(buttons, tabs).allSatisfy({ $0.tab.identity == $1.identity }) {
            let old = Dictionary(uniqueKeysWithValues: buttons.map { ($0.tab.identity, $0) })
            let identities = Set(tabs.map(\.identity))
            let kept = buttons.filter { identities.contains($0.tab.identity) }
            let desiredKept = tabs.compactMap { old[$0.identity] }
            if kept.map({ $0.tab.identity }) == desiredKept.map({ $0.tab.identity }) {
                for button in buttons where !identities.contains(button.tab.identity) {
                    stack.removeArrangedSubview(button)
                    button.removeFromSuperview()
                }
                buttons = tabs.enumerated().map { index, tab in
                    if let existing = old[tab.identity] { return existing }
                    let button = TabButton(tab: tab, tabs: self)
                    stack.insertArrangedSubview(button, at: index)
                    return button
                }
            } else {
                for button in buttons {
                    stack.removeArrangedSubview(button)
                    button.removeFromSuperview()
                }
                buttons = tabs.map { tab in
                    let button = old[tab.identity] ?? TabButton(tab: tab, tabs: self)
                    stack.addArrangedSubview(button)
                    return button
                }
            }
        }
        for button in buttons { button.setSelected(button.tab.identity == selected) }
        let hideTabs = tabs.isEmpty || (tabs.count == 1 && tabs.first?.unread == nil)
        if isHidden != hideTabs { isHidden = hideTabs }
        updateRowHeight()
        if revealSelected, let active = buttons.first(where: { $0.tab.identity == selected }), !isHidden {
            if stack.needsLayout { stack.layoutSubtreeIfNeeded() }
            stack.scrollToVisible(active.frame)
        } else if scroll.contentView.bounds.origin != visibleOrigin {
            scroll.contentView.scroll(to: visibleOrigin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    func replace(_ previous: WorkspaceTab, with tab: WorkspaceTab) {
        buttons.first(where: { $0.tab.identity == previous.identity })?.replaceTab(with: tab)
    }

    private func updateRowHeight() {
        let height: CGFloat = isHidden ? 0 : tabAreaHeight
        if rowHeight.constant != height { rowHeight.constant = height }
    }

    func refresh(_ tab: WorkspaceTab) {
        buttons.first(where: { $0.tab.identity == tab.identity })?.refresh()
    }

    func insertionIndex(at point: NSPoint) -> Int {
        let clip = scroll.contentView
        var local = clip.convert(point, from: self)
        local.x = min(clip.bounds.maxX, max(clip.bounds.minX, local.x))
        let x = stack.convert(local, from: clip).x
        return buttons.firstIndex { x < $0.frame.midX } ?? buttons.count
    }

    func updateDropIndicator(at point: NSPoint) {
        guard bounds.contains(point), !buttons.isEmpty else {
            clearDropIndicator()
            return
        }

        let clip = scroll.contentView
        let viewport = convert(clip.bounds, from: clip)
        let index = insertionIndex(at: point)
        let boundary = index < buttons.count ? buttons[index].frame.minX : buttons[buttons.count - 1].frame.maxX
        let x = convert(NSPoint(x: boundary, y: 0), from: stack).x
        let indicator: NSView
        if let dropIndicator {
            indicator = dropIndicator
        } else {
            indicator = NSView()
            indicator.wantsLayer = true
            indicator.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            indicator.layer?.cornerRadius = 1
            addSubview(indicator)
            dropIndicator = indicator
        }
        indicator.frame = NSRect(x: min(viewport.maxX - 2, max(viewport.minX, x - 1)),
                                 y: 5, width: 2, height: bounds.height - 10)
        indicator.isHidden = false
    }

    func scrollForDrag(at point: NSPoint) -> Bool {
        let clip = scroll.contentView
        let viewport = convert(clip.bounds, from: clip)
        guard viewport.contains(point) else { return false }
        let margin: CGFloat = 22
        let left = max(0, margin - (point.x - viewport.minX))
        let right = max(0, margin - (viewport.maxX - point.x))
        let before = clip.bounds.origin
        let x = min(max(0, stack.frame.width - clip.bounds.width), max(0, before.x + (right - left) / 2))
        guard abs(x - before.x) >= 1 else { return false }
        clip.scroll(to: NSPoint(x: x, y: before.y))
        scroll.reflectScrolledClipView(clip)
        return clip.bounds.origin != before
    }

    func clearDropIndicator() {
        dropIndicator?.isHidden = true
    }

    @objc func addTab(_ sender: Any?) { workspace?.newTab(sender) }

    @objc func showAll(_ sender: Any?) {
        guard let workspace, workspace.tabs.count > 1 else { return }
        let menu = NSMenu()
        for tab in workspace.tabs {
            let item = menu.addItem(withTitle: tab.displayName, action: #selector(selectTab(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tab
            item.state = tab.identity == workspace.selectedTab?.identity ? .on : .off
            item.toolTip = tab.url?.path
        }
        menu.popUp(positioning: nil, at: NSPoint(x: all.bounds.midX, y: all.bounds.minY), in: all)
    }

    @objc private func selectTab(_ sender: NSMenuItem) {
        if let tab = sender.representedObject as? WorkspaceTab { workspace?.requestTabSelection(tab) }
    }

    func contextMenu(for tab: WorkspaceTab) -> NSMenu? {
        guard let workspace, let index = workspace.index(of: tab) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (label, targets) in [
            ("Close Tab", [tab]),
            ("Close Other Tabs", workspace.tabs.filter { $0.identity != tab.identity }),
            ("Close Tabs to the Left", Array(workspace.tabs[..<index])),
            ("Close Tabs to the Right", Array(workspace.tabs.dropFirst(index + 1)))
        ] {
            let item = menu.addItem(withTitle: L10n.text(label), action: #selector(closeTabs(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = targets
            item.isEnabled = !targets.isEmpty && workspace.canChangeTab
        }
        menu.addItem(.separator())
        let move = menu.addItem(withTitle: L10n.text("Move Tab to New Window"), action: #selector(moveTab(_:)), keyEquivalent: "")
        move.target = self
        move.representedObject = tab
        move.isEnabled = workspace.tabs.count > 1 && workspace.canChangeTab
        return menu
    }

    @objc private func closeTabs(_ sender: NSMenuItem) {
        if let tabs = sender.representedObject as? [WorkspaceTab] { workspace?.requestClose(tabs) }
    }

    @objc private func moveTab(_ sender: NSMenuItem) {
        if let tab = sender.representedObject as? WorkspaceTab { workspace?.move(tab, to: nil) }
    }
}

@MainActor
private final class TabButton: IconButton {
    private(set) var tab: WorkspaceTab
    private weak var tabs: WorkspaceTabs?
    private var closeButton: IconButton?
    private static let closeSymbol = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 9, weight: .medium))
    private var hoverArea: NSTrackingArea?
    private var isHovered = false
    private var isTabSelected = false

    init(tab: WorkspaceTab, tabs: WorkspaceTabs) {
        self.tab = tab
        self.tabs = tabs
        super.init(frame: .zero)
        target = self
        action = #selector(activate(_:))
        setButtonType(.momentaryChange)
        isBordered = false
        wantsLayer = true
        font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        cell?.lineBreakMode = .byTruncatingMiddle
        widthAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
        widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("TabButton is created programmatically.") }

    func replaceTab(with tab: WorkspaceTab) {
        let previous = self.tab
        self.tab = tab
        if previous.displayName != tab.displayName || previous.isEdited != tab.isEdited || previous.url != tab.url {
            refresh()
        }
    }

    private func updateCloseButton() {
        let showsClose = isTabSelected || isHovered
        if let closeButton {
            closeButton.isHidden = !showsClose
            return
        }
        guard showsClose else { return }
        let closeLabel = L10n.text("Close Tab")
        let button = IconButton(title: "", target: self, action: #selector(closeTab(_:)))
        button.image = Self.closeSymbol
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.toolTip = closeLabel
        button.setAccessibilityLabel(closeLabel)
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 18),
            button.heightAnchor.constraint(equalToConstant: 19)
        ])
        closeButton = button
    }

    func refresh() {
        let label = tab.isEdited ? "•  " + tab.displayName : tab.displayName
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingMiddle
        paragraph.headIndent = 4
        paragraph.firstLineHeadIndent = 4
        paragraph.tailIndent = -23
        attributedTitle = NSAttributedString(string: label, attributes: [.font: font!, .paragraphStyle: paragraph])
        toolTip = tab.url?.path ?? tab.displayName
        setAccessibilityLabel(tab.displayName)
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        guard let layer else { return }
        layer.cornerRadius = 6
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = isTabSelected ? NSColor.labelColor.withAlphaComponent(0.09).cgColor : nil
        }
    }

    func setSelected(_ selected: Bool) {
        guard isTabSelected != selected else { return }
        isTabSelected = selected
        state = selected ? .on : .off
        needsDisplay = true
        updateCloseButton()
        setAccessibilitySelected(selected)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateCloseButton()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateCloseButton()
    }

    @objc private func closeTab(_ sender: Any?) { tabs?.workspace?.requestClose([tab]) }

    @objc private func activate(_ sender: Any?) {
        tabs?.workspace?.requestTabSelection(tab)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        tabs?.contextMenu(for: tab)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        guard let window, let tabs, let workspace = tabs.workspace, workspace.canChangeTab else { return }
        let start = window.convertPoint(toScreen: event.locationInWindow)
        var dragging = false
        var latest = start
        var autoScrolling = false
        defer {
            if dragging {
                tabs.clearDropIndicator()
                NSCursor.closedHand.pop()
            }
        }
        while true {
            let deadline = autoScrolling ? Date(timeIntervalSinceNow: 1.0 / 30) : .distantFuture
            guard let next = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                                             until: deadline, inMode: .eventTracking, dequeue: true) else {
                guard autoScrolling else { return }
                let local = tabs.convert(window.convertPoint(fromScreen: latest), from: nil)
                autoScrolling = tabs.scrollForDrag(at: local)
                tabs.updateDropIndicator(at: local)
                continue
            }
            if next.type == .keyDown {
                if next.keyCode == 53 { return }
                continue
            }
            let point = (next.window ?? window).convertPoint(toScreen: next.locationInWindow)
            if next.type == .leftMouseDragged {
                if !dragging, hypot(point.x - start.x, point.y - start.y) > 6 {
                    NSCursor.closedHand.push()
                    dragging = true
                }
                if dragging {
                    latest = point
                    let local = tabs.convert(window.convertPoint(fromScreen: point), from: nil)
                    autoScrolling = tabs.scrollForDrag(at: local)
                    tabs.updateDropIndicator(at: local)
                }
            }
            guard next.type == .leftMouseUp else { continue }
            if dragging {
                workspace.finishDrag(tab, at: point)
            } else if bounds.contains(convert(window.convertPoint(fromScreen: point), from: nil)) {
                activate(nil)
            }
            return
        }
    }
}

extension DocumentWorkspace {
    func finishDrag(_ tab: WorkspaceTab, at point: NSPoint) {
        let candidates = NSApp.orderedWindows.compactMap { ($0 as? MarkdownDocumentWindow)?.workspace }
        if let (target, index) = candidates.lazy.compactMap({ $0.tabDrop(at: point) }).first ?? tabDrop(at: point) {
            move(tab, to: target, index: index)
        } else if !host.frame.contains(point) {
            move(tab, to: nil, at: point)
        }
    }
}
