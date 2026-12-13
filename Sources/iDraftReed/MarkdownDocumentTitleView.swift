import AppKit

final class MarkdownDocumentTitleView: NSStackView {
    private let filename = NSButton()
    private let editedIcon = MarkdownEditingStatusIcon()
    private lazy var maximumWidth = widthAnchor.constraint(lessThanOrEqualToConstant: 180)

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 6
        edgeInsets.left = 9
        maximumWidth.isActive = true
        filename.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        filename.isBordered = false
        filename.cell?.lineBreakMode = .byTruncatingMiddle
        filename.target = self
        filename.action = #selector(showFileLocation(_:))
        filename.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addArrangedSubview(filename)

        editedIcon.isHidden = true
        addArrangedSubview(editedIcon)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func fit(in window: NSWindow) {
        // Reserve room for the traffic lights and the sidebar and source-mode buttons.
        maximumWidth.constant = max(48, window.frame.width - 180)
    }

    func setTitle(_ title: String, file: URL?) {
        filename.title = title
        filename.toolTip = title

        let menu = NSMenu()
        menu.autoenablesItems = false
        let path = file?.path ?? L10n.text("This document has not been saved.")
        let location = menu.addItem(withTitle: path, action: nil, keyEquivalent: "")
        location.isEnabled = false
        location.toolTip = path
        if let file {
            menu.addItem(.separator())
            for (label, action) in [("Copy File Path", #selector(copyFilePath(_:))),
                                    ("Show in Finder", #selector(showFileInFinder(_:)))] {
                let command = menu.addItem(withTitle: L10n.text(label), action: action, keyEquivalent: "")
                command.target = self
                command.representedObject = file
            }
        }
        filename.menu = menu
    }

    @objc private func showFileLocation(_ sender: NSButton) {
        sender.menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.maxY : sender.bounds.minY),
                           in: sender)
    }

    @objc private func copyFilePath(_ sender: NSMenuItem) {
        guard let file = sender.representedObject as? URL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(file.path, forType: .string)
    }

    @objc private func showFileInFinder(_ sender: NSMenuItem) {
        guard let file = sender.representedObject as? URL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    func setEdited(_ isEdited: Bool) {
        guard editedIcon.isHidden == isEdited else { return }
        editedIcon.isHidden = !isEdited
        if !isEdited { editedIcon.dismissHint() }
    }
}

private final class MarkdownEditingStatusIcon: NSImageView {
    private let status = L10n.text("Editing")
    private var hoverArea: NSTrackingArea?
    private var pendingHint: DispatchWorkItem?
    private var hint: NSPanel?

    init() {
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: "pencil", accessibilityDescription: status)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        contentTintColor = .secondaryLabelColor
        setAccessibilityLabel(status)
        setAccessibilityElement(true)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        dismissHint()
        let work = DispatchWorkItem { [weak self] in self?.showHint() }
        pendingHint = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(450), execute: work)
    }

    override func mouseExited(with event: NSEvent) { dismissHint() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        dismissHint()
        super.viewWillMove(toWindow: newWindow)
    }

    func dismissHint() {
        pendingHint?.cancel()
        pendingHint = nil
        if let hint {
            hint.parent?.removeChildWindow(hint)
            hint.orderOut(nil)
            self.hint = nil
        }
    }

    private func showHint() {
        pendingHint = nil
        guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor else { return }

        let label = NSTextField(labelWithString: status)
        label.font = .toolTipsFont(ofSize: 0)
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 14, height: label.frame.height + 8)
        let anchor = window.convertToScreen(convert(bounds, to: nil))
        let position = NSPoint(x: anchor.midX - size.width / 2, y: anchor.minY - size.height - 5)
        let panel = NSPanel(contentRect: NSRect(origin: position, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.appearance = effectiveAppearance
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .toolTip
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 5
        background.layer?.masksToBounds = true
        label.setFrameOrigin(NSPoint(x: 7, y: 4))
        background.addSubview(label)
        panel.contentView = background
        window.addChildWindow(panel, ordered: .above)
        hint = panel
    }
}
