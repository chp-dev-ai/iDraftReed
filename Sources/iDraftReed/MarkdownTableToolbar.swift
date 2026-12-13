import AppKit

final class MarkdownTableToolbar: NSVisualEffectView {
    private weak var editor: MarkdownTextView?
    private let sizePopover = NSPopover()
    private let insertMenu = NSMenu()
    private let deleteMenu = NSMenu()
    private let actions: [MarkdownBlocks.TableAction] = [.alignLeft, .alignCenter, .alignRight]
    private var actionButtons: [NSButton] = []
    private let rowsField = NSTextField(string: "")
    private let columnsField = NSTextField(string: "")
    private var tableLocation: Int?

    init(editor: MarkdownTextView) {
        self.editor = editor
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 7
        let insert = button("Add Row or Column", symbol: "plus", selector: #selector(showTableMenu(_:)))
        let remove = button("Delete Row, Column, or Table", symbol: "trash", selector: #selector(showTableMenu(_:)))
        configure(insertMenu, actions: [.rowBelow, .columnRight])
        configure(deleteMenu, actions: [.deleteRow, .deleteColumn, .delete])
        insert.menu = insertMenu
        remove.menu = deleteMenu
        let resize = button("Adjust Table", symbol: "tablecells", selector: #selector(showSize(_:)))
        for field in [rowsField, columnsField] {
            field.alignment = .right
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 65).isActive = true
        }
        let symbols = ["text.alignleft", "text.aligncenter", "text.alignright"]
        actionButtons = zip(actions, symbols).enumerated().map { index, action in
            let control = button(action.0.rawValue, symbol: action.1, selector: #selector(performTableAction(_:)))
            control.tag = index
            return control
        }
        let stack = NSStackView(views: [insert, resize] + actionButtons + [remove])
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 5, bottom: 4, right: 5)
        frame.size = stack.fittingSize
        stack.frame = bounds
        addSubview(stack)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(blocks: MarkdownBlocks, table: MarkdownBlocks.Table) {
        guard let editor, let window = editor.window else { return }
        if tableLocation != table.range.location { sizePopover.close() }
        tableLocation = table.range.location
        let screenRect = editor.firstRect(forCharacterRange: NSRange(location: table.range.location, length: 1),
                                         actualRange: nil)
        let viewport = editor.visibleRect
        let left = editor.textContainerOrigin.x + (editor.textContainer?.lineFragmentPadding ?? 0)
        let header = editor.convert(window.convertFromScreen(screenRect), from: nil)
        let top = screenRect.height > 0 ? header.minY - frame.height - 4 : viewport.minY + 4
        let originX = min(max(left, viewport.minX), max(viewport.minX, viewport.maxX - frame.width - 4))
        var originY = max(viewport.minY + 4, top)
        // Avoid covering the currently focused cell when the header row has scrolled above the viewport.
        let proposed = NSRect(x: originX, y: originY, width: frame.width, height: frame.height)
        if let activeCell = editor.activeTableCellFrame(),
           proposed.intersects(activeCell) {
            let below = activeCell.maxY + 4
            if below + frame.height <= viewport.maxY - 4 {
                originY = below
            } else {
                originY = max(viewport.minY + 4, activeCell.minY - frame.height - 4)
            }
        }
        frame.origin = NSPoint(x: originX, y: originY)
        for (action, button) in zip(actions, actionButtons) {
            button.isEnabled = blocks.edit(action, table: table) != nil
        }
        for menu in [insertMenu, deleteMenu] {
            for item in menu.items {
                if let action = item.representedObject as? MarkdownBlocks.TableAction {
                    item.isEnabled = blocks.edit(action, table: table) != nil
                }
            }
        }
        isHidden = false
    }

    private func configure(_ menu: NSMenu, actions: [MarkdownBlocks.TableAction]) {
        menu.autoenablesItems = false
        for action in actions {
            let item = menu.addItem(withTitle: L10n.text(action.rawValue), action: #selector(performMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
        }
    }

    func dismiss() {
        tableLocation = nil
        isHidden = true
        sizePopover.close()
    }

    private func button(_ label: String, symbol: String, selector: Selector) -> NSButton {
        let title = L10n.text(label)
        let control = IconButton(title: title, target: self, action: selector)
        control.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        control.imagePosition = control.image == nil ? .noImage : .imageOnly
        control.bezelStyle = .rounded
        control.controlSize = .small
        control.toolTip = title
        control.setAccessibilityLabel(title)
        return control
    }

    @objc private func performTableAction(_ sender: NSButton) {
        guard let editor, let (blocks, table) = editor.activeTable,
              table.range.location == tableLocation,
              let edit = blocks.edit(actions[sender.tag], table: table) else { return }
        editor.window?.makeFirstResponder(editor)
        editor.applyTableStructureEdit(edit)
    }

    @objc private func showTableMenu(_ sender: NSButton) {
        guard let (_, table) = editor?.activeTable, table.range.location == tableLocation,
              let menu = sender.menu else { return }
        sizePopover.close()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.maxY : sender.bounds.minY),
                   in: sender)
    }

    @objc private func performMenuAction(_ sender: NSMenuItem) {
        guard let editor, let (blocks, table) = editor.activeTable, table.range.location == tableLocation,
              let action = sender.representedObject as? MarkdownBlocks.TableAction else { return }
        let edit: MarkdownEdit?
        switch action {
        case .rowBelow:
            edit = blocks.insertingTableRow(below: table)
        case .columnRight:
            guard table.rows[0].count < 16 else { return }
            edit = blocks.edit(action, table: table, selectionColumn: table.column + 1)
        case .deleteRow, .deleteColumn, .delete:
            edit = blocks.edit(action, table: table)
        default:
            return
        }
        guard let edit else { return }
        editor.window?.makeFirstResponder(editor)
        editor.applyTableStructureEdit(edit)
    }

    @objc private func showSize(_ sender: NSButton) {
        guard let (_, table) = editor?.activeTable, table.range.location == tableLocation else { return }
        if sizePopover.isShown { sizePopover.close(); return }
        rowsField.integerValue = table.rows.count - 1
        columnsField.integerValue = table.rows[0].count
        rowsField.setAccessibilityLabel(L10n.text("Table Rows"))
        columnsField.setAccessibilityLabel(L10n.text("Table Columns"))
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: L10n.text("Table Rows")), rowsField],
            [NSTextField(labelWithString: L10n.text("Table Columns")), columnsField]
        ])
        let apply = NSButton(title: L10n.text("Apply Table Size"), target: self, action: #selector(applySize))
        let stack = NSStackView(views: [grid, apply])
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        stack.frame.size = stack.fittingSize
        let controller = NSViewController()
        controller.view = stack
        sizePopover.contentViewController = controller
        sizePopover.contentSize = stack.fittingSize
        sizePopover.behavior = .transient
        sizePopover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    @objc private func applySize() {
        guard let editor, let (blocks, table) = editor.activeTable, table.range.location == tableLocation,
              let rows = Int(rowsField.stringValue), (1...1000).contains(rows),
              let columns = Int(columnsField.stringValue), (1...16).contains(columns) else {
            NSSound.beep()
            return
        }
        let edit = blocks.resize(table, rows: rows, columns: columns)
        sizePopover.close()
        editor.window?.makeFirstResponder(editor)
        if let edit { editor.applyTableStructureEdit(edit) }
    }
}
