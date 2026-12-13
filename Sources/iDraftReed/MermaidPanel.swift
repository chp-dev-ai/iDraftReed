import AppKit

@MainActor
final class MermaidPanel: NSObject, NSWindowDelegate {
    private let panel = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 230),
        styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
    )
    private let scroll = NSScrollView()
    private let canvas = MermaidClipView()
    private let percent = NSTextField(labelWithString: "")
    private let smaller = IconButton()
    private let larger = IconButton()
    private let fullscreen = IconButton()
    var onClose: (() -> Void)?
    private let imageSize: NSSize
    private var chromeSize = NSSize.zero

    init(image: NSImage) {
        let scale = min(1, 4096 / max(image.size.width, image.size.height))
        imageSize = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        super.init()

        panel.title = L10n.text("Mermaid Diagram")
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.tabbingMode = .disallowed
        panel.collectionBehavior.insert(.fullScreenPrimary)
        panel.contentMinSize = NSSize(width: 320, height: 230)
        let diagram = NSImageView(image: image)
        diagram.frame = NSRect(origin: .zero, size: imageSize)
        diagram.imageScaling = .scaleAxesIndependently
        diagram.setAccessibilityLabel(panel.title)
        scroll.contentView = canvas
        scroll.documentView = diagram
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.05
        scroll.maxMagnification = 4
        scroll.borderType = .bezelBorder

        configure(smaller, symbol: "minus", title: "Zoom Out", action: #selector(zoomOut(_:)))
        configure(larger, symbol: "plus", title: "Zoom In", action: #selector(zoomIn(_:)))
        percent.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        percent.alignment = .center
        percent.widthAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        let fit = NSButton(title: L10n.text("Fit to Window"), target: self, action: #selector(fitToWindow(_:)))
        let done = NSButton(title: L10n.text("Done"), target: self, action: #selector(close(_:)))
        done.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        updateFullscreenButton()
        fullscreen.keyEquivalent = "f"
        fullscreen.keyEquivalentModifierMask = [.control, .command]
        let controls = NSStackView(views: [smaller, percent, larger, fit, spacer, fullscreen, done])
        controls.spacing = 8
        let content = NSStackView(views: [scroll, controls])
        content.orientation = .vertical
        content.alignment = .width
        content.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        content.spacing = 10
        panel.contentView = content
        let controlSize = controls.fittingSize
        let horizontalMargins = content.edgeInsets.left + content.edgeInsets.right
        chromeSize = NSSize(
            width: horizontalMargins + 26,
            height: content.edgeInsets.top + content.edgeInsets.bottom + content.spacing + controlSize.height + 26
        )
        panel.contentMinSize.width = max(panel.contentMinSize.width, ceil(controlSize.width + horizontalMargins))

        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateControls),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    func show(in window: NSWindow) {
        let available = (window.screen?.visibleFrame ?? window.frame).insetBy(dx: 24, dy: 24)
        let minimum = panel.contentMinSize
        let titlebarHeight = panel.frame.height - (panel.contentView?.frame.height ?? panel.frame.height)
        panel.setContentSize(NSSize(
            width: max(minimum.width, min(ceil(imageSize.width + chromeSize.width), available.width)),
            height: max(minimum.height, min(ceil(imageSize.height + chromeSize.height), available.height - titlebarHeight))
        ))
        let size = panel.frame.size
        let x = max(available.minX, min(available.maxX - size.width, window.frame.midX - size.width / 2))
        let y = max(available.minY, min(available.maxY - size.height, window.frame.midY - size.height / 2))
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        NotificationCenter.default.addObserver(self, selector: #selector(closeWithDocument(_:)),
                                               name: NSWindow.willCloseNotification, object: window)
        panel.makeKeyAndOrderFront(nil)
        panel.contentView?.layoutSubtreeIfNeeded()
        fitToWindow(nil)
    }

    @objc func zoomIn(_ sender: Any?) { setScale(scroll.magnification * 1.25) }
    @objc func zoomOut(_ sender: Any?) { setScale(scroll.magnification / 1.25) }

    @objc func fitToWindow(_ sender: Any?) {
        let viewport = canvas.frame.insetBy(dx: 12, dy: 12).size
        setScale(min(1, viewport.width / imageSize.width, viewport.height / imageSize.height))
        canvas.centerDiagram()
    }

    @objc private func close(_ sender: Any?) { dismiss() }

    func dismiss() { panel.close() }

    @objc private func closeWithDocument(_ notification: Notification) { dismiss() }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        let close = onClose
        onClose = nil
        close?()
    }

    @objc private func toggleFullScreen(_ sender: Any?) { panel.toggleFullScreen(sender) }

    func windowDidEnterFullScreen(_ notification: Notification) { updateFullscreenButton() }
    func windowDidExitFullScreen(_ notification: Notification) { updateFullscreenButton() }

    private func updateFullscreenButton() {
        let expanded = panel.styleMask.contains(.fullScreen)
        configure(fullscreen, symbol: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                  title: expanded ? "Exit Full Screen" : "Enter Full Screen", action: #selector(toggleFullScreen(_:)))
    }

    private func configure(_ button: NSButton, symbol: String, title: String, action: Selector) {
        let label = L10n.text(title)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.imagePosition = .imageOnly
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.bezelStyle = .rounded
        button.target = self
        button.action = action
    }

    private func setScale(_ scale: CGFloat) {
        let current = scroll.contentView.bounds
        let next = max(scroll.minMagnification, min(scale, scroll.maxMagnification))
        scroll.setMagnification(next, centeredAt: NSPoint(x: current.midX, y: current.midY))
        updateControls()
    }

    @objc private func updateControls() {
        percent.stringValue = L10n.format("%d%%", Int((scroll.magnification * 100).rounded()))
        smaller.isEnabled = scroll.magnification > scroll.minMagnification
        larger.isEnabled = scroll.magnification < scroll.maxMagnification
    }
}

private final class MermaidClipView: NSClipView {
    private var dragPoint: NSPoint?
    private var positionedByDrag = false

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        guard let diagram = documentView?.frame else { return bounds }

        // Keep the whole diagram visible when it fits, allowing it to move within the free space.
        if diagram.width < bounds.width {
            bounds.origin.x = positionedByDrag
                ? min(diagram.minX, max(diagram.maxX - bounds.width, proposedBounds.minX))
                : diagram.midX - bounds.width / 2
        }
        if diagram.height < bounds.height {
            bounds.origin.y = positionedByDrag
                ? min(diagram.minY, max(diagram.maxY - bounds.height, proposedBounds.minY))
                : diagram.midY - bounds.height / 2
        }
        return bounds
    }

    func centerDiagram() {
        guard let diagram = documentView?.frame else { return }
        positionedByDrag = false
        move(to: NSPoint(x: diagram.midX - bounds.width / 2, y: diagram.midY - bounds.height / 2))
    }

    // The image is passive. The canvas handles drags both on the image and on its margins.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        dragPoint = event.locationInWindow
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragPoint else { return }
        let previous = convert(dragPoint, from: nil)
        let current = convert(event.locationInWindow, from: nil)
        self.dragPoint = event.locationInWindow
        positionedByDrag = true
        move(to: NSPoint(x: bounds.minX + previous.x - current.x,
                         y: bounds.minY + previous.y - current.y))
    }

    override func mouseUp(with event: NSEvent) {
        dragPoint = nil
        NSCursor.openHand.set()
    }

    override func scrollWheel(with event: NSEvent) {
        let vertical = event.scrollingDeltaY
        guard !event.hasPreciseScrollingDeltas, vertical != 0, abs(vertical) >= abs(event.scrollingDeltaX),
              let scroll = enclosingScrollView else {
            super.scrollWheel(with: event)
            return
        }
        let step = max(-4, min(4, vertical))
        let point = convert(event.locationInWindow, from: nil)
        scroll.setMagnification(scroll.magnification * pow(1.2, step), centeredAt: point)
    }

    private func move(to origin: NSPoint) {
        scroll(to: constrainBoundsRect(NSRect(origin: origin, size: bounds.size)).origin)
        enclosingScrollView?.reflectScrolledClipView(self)
    }
}
