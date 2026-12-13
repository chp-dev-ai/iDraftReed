import AppKit

extension EngineEditor {
    private func plain(_ value: Any) -> String? {
        let text = (value as? NSAttributedString)?.string ?? value as? String
        return text?.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
    }

    /// All writes, including redo, go through one splice and one inverse.
    func replace(_ range: NSRange, with text: String, select: NSRange? = nil) {
        guard !hasMarkedText(), !text.utf8.contains(0), EditorBuffer.valid(range, in: buffer.string as NSString) else { return }
        let previous = selection
        let removed = (buffer.string as NSString).substring(with: range)
        let inserted = NSRange(location: range.location, length: text.utf16.count)
        let next = select ?? NSRange(location: NSMaxRange(inserted), length: 0)
        if !removed.utf8.elementsEqual(text.utf8) {
            finder.noteClientStringWillChange()
            guard buffer.replace(range, with: text) else { return }
            undoManager?.registerUndo(withTarget: self) { view in
                view.cancelComposition()
                view.replace(inserted, with: removed, select: previous)
            }
            let old = syntax
            syntax = old.flatMap { MarkdownLiveLayout(editing: $0, source: buffer.string as NSString, range: range, replacement: text) }
                ?? MarkdownLiveLayout(buffer.string)
            synchronizeCommittedText?(buffer.string)
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
        rebuild(edit: range, delta: inserted.length - range.length)
        setSelectedRange(next)
        scrollRangeToVisible(selection)
        onOutlineChanged?()
    }

    func selectedRange() -> NSRange { selection }
    func markedRange() -> NSRange { composition?.marked ?? NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { composition != nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [.underlineStyle, .markedClauseSegment] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        let text = string as NSString
        guard range.location <= text.length, range.location >= 0 else { return nil }
        let actual = NSRange(location: range.location, length: min(range.length, text.length - range.location))
        guard EditorBuffer.valid(actual, in: text) else { return nil }
        actualRange?.pointee = actual
        return NSAttributedString(string: text.substring(with: actual))
    }

    /// Input services name offsets in the displayed (possibly marked) string.
    /// Map the union of the edit and the old mark back to committed offsets.
    private func inputEdit(_ range: NSRange, _ value: String) -> (NSRange, String, NSRange)? {
        let target = range.location == NSNotFound ? composition?.marked ?? selection : range
        let displayed = string as NSString
        guard EditorBuffer.valid(target, in: displayed) else { return nil }
        let mark = NSRange(location: target.location, length: value.utf16.count)
        guard let state = composition else { return (target, value, mark) }
        let union = NSUnionRange(state.marked, target)
        let original = NSRange(location: union.location, length: union.length - state.marked.length + state.original.length)
        let local = NSRange(location: target.location - union.location, length: target.length)
        let result = (displayed.substring(with: union) as NSString).replacingCharacters(in: local, with: value)
        return (original, result, mark)
    }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard let text = plain(string), !text.utf8.contains(0),
              let (original, value, mark) = inputEdit(replacementRange, text) else { return }
        if text.isEmpty { cancelComposition(); return }
        let display = (buffer.string as NSString).replacingCharacters(in: original, with: value)
        let previous = composition?.previous ?? selection
        composition = (original, previous, NSRange(location: original.location, length: value.utf16.count), display)
        let start = max(0, min(mark.length, selectedRange.location))
        selection = NSRange(location: mark.location + start, length: min(mark.length - start, selectedRange.length))
        rebuild()
        scrollRangeToVisible(selection)
    }
    func unmarkText() {
        guard let state = composition else { return }
        let value = (state.display as NSString).substring(with: state.marked)
        let final = selection
        composition = nil
        selection = state.previous
        replace(state.original, with: value, select: final)
    }
    func cancelComposition() {
        guard let state = composition else { return }
        composition = nil
        selection = state.previous
        inputContext?.discardMarkedText()
        rebuild()
    }
    func insertText(_ string: Any, replacementRange: NSRange) {
        guard let text = plain(string), !text.utf8.contains(0),
              let (range, value, _) = inputEdit(replacementRange, text) else { return }
        if let state = composition {
            composition = nil
            selection = state.previous
        }
        replace(range, with: value)
    }
    override func insertText(_ insertString: Any) {
        insertText(insertString, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() { cancelComposition() }
        else if expandedDiagram != nil { expandedDiagram = nil; rebuild(); scrollRangeToVisible(selection) }
        else { super.cancelOperation(sender) }
    }

    private func adjacent(_ index: Int, forward: Bool) -> Int {
        let text = string as NSString
        guard forward ? index < text.length : index > 0 else { return index }
        let range = text.rangeOfComposedCharacterSequence(at: forward ? index : index - 1)
        return forward ? NSMaxRange(range) : range.location
    }
    private func delete(forward: Bool) {
        guard !hasMarkedText() else { return }
        if selection.length > 0 { replace(selection, with: ""); return }
        let other = adjacent(selection.location, forward: forward)
        guard other != selection.location else { return }
        replace(NSRange(location: min(other, selection.location), length: abs(other - selection.location)), with: "")
    }
    override func deleteBackward(_ sender: Any?) { delete(forward: false) }
    override func deleteForward(_ sender: Any?) { delete(forward: true) }
    private var movingEnd: Int { anchor == selection.location ? NSMaxRange(selection) : selection.location }
    private func horizontal(_ forward: Bool, extend: Bool) {
        var target = adjacent(movingEnd, forward: forward)
        if !extend && selection.length != 0 {
            target = forward ? NSMaxRange(selection) : selection.location
        }
        if let item = placement(at: target) {
            if let hidden = item.block.hidden.first(where: {
                target > item.range.location + $0.location && target < item.range.location + NSMaxRange($0)
            }) {
                target = item.range.location + (forward ? NSMaxRange(hidden) : hidden.location)
            }
        }
        move(to: target, extend: extend)
    }
    private func vertical(_ down: Bool, extend: Bool) {
        let box = caretRect(at: movingEnd)
        let edge = down ? box.maxY : box.minY
        var y = edge + (down ? 2 : -2)
        while y >= 0 && y <= bounds.height {
            let target = offset(at: CGPoint(x: box.minX, y: y))
            let next = caretRect(at: target)
            if down ? next.midY > box.midY + 1 : next.midY < box.midY - 1 {
                move(to: target, extend: extend)
                return
            }
            y += down ? 5 : -5
        }
        move(to: down ? buffer.length : 0, extend: extend)
    }
    override func moveLeft(_ sender: Any?) { horizontal(false, extend: false) }
    override func moveRight(_ sender: Any?) { horizontal(true, extend: false) }
    override func moveUp(_ sender: Any?) { vertical(false, extend: false) }
    override func moveDown(_ sender: Any?) { vertical(true, extend: false) }
    override func moveLeftAndModifySelection(_ sender: Any?) { horizontal(false, extend: true) }
    override func moveRightAndModifySelection(_ sender: Any?) { horizontal(true, extend: true) }
    override func moveUpAndModifySelection(_ sender: Any?) { vertical(false, extend: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { vertical(true, extend: true) }
    override func moveToBeginningOfDocument(_ sender: Any?) { move(to: 0) }
    override func moveToEndOfDocument(_ sender: Any?) { move(to: buffer.length) }
    override func moveToBeginningOfLine(_ sender: Any?) {
        if let item = placement(at: movingEnd), let run = run(at: movingEnd, in: item) {
            move(to: item.range.location + run.range.location)
        }
    }
    override func moveToEndOfLine(_ sender: Any?) {
        if let item = placement(at: movingEnd), let run = run(at: movingEnd, in: item) {
            move(to: item.range.location + run.end)
        }
    }
    override func insertNewline(_ sender: Any?) {
        if hasMarkedText() { unmarkText(); return }
        if !usesSourceMode, let item = placement(at: selection.location), item.line.table != nil,
           let edit = syntax?.insertingTableRow(below: item.range.location) { apply(edit); return }
        if !usesSourceMode, selection.length == 0,
           let edit = MarkdownEditingContext.continueLine(in: string, at: selection.location) { apply(edit); return }
        insertText("\n")
    }
    private func tab(forward: Bool) {
        guard !usesSourceMode, let item = placement(at: selection.location),
              let action = syntax?.tableNavigation(from: selection.location, lineStart: item.range.location, forward: forward)
        else { if forward { insertText("\t") }; return }
        switch action {
        case .stay: break
        case .move(let offset): move(to: offset)
        case .edit(let edit): apply(edit)
        }
    }
    override func insertTab(_ sender: Any?) { tab(forward: true) }
    override func insertBacktab(_ sender: Any?) { tab(forward: false) }
    private func apply(_ edit: MarkdownEdit) { replace(edit.range, with: edit.replacement, select: edit.selection) }
    @objc func applyMarkdownCommand(_ sender: NSMenuItem) {
        guard !hasMarkedText(), let command = sender.representedObject as? MarkdownCommand,
              let context = MarkdownEditingContext(source: string, selection: selection,
                  codeBlockLanguage: AppPreferences.codeBlockLanguage, tableColumnCount: AppPreferences.tableColumnCount),
              let edit = context.edit(for: command) else { return }
        apply(edit)
    }

    // Verification exercises the real edit actions without replacing the user's clipboard.
    #if REVISIT_PROBE
    var editingPasteboard: NSPasteboard { WorkspaceVerification.enginePasteboard }
    #else
    private var editingPasteboard: NSPasteboard { .general }
    #endif

    @objc func copy(_ sender: Any?) {
        guard selection.length > 0 else { return }
        editingPasteboard.clearContents()
        editingPasteboard.setString((string as NSString).substring(with: selection), forType: .string)
    }
    @objc func cut(_ sender: Any?) {
        guard selection.length > 0, !hasMarkedText() else { return }
        copy(sender)
        replace(selection, with: "")
    }
    @objc func paste(_ sender: Any?) {
        if let text = editingPasteboard.string(forType: .string) { insertText(text) }
    }
    @objc func pasteAsPlainText(_ sender: Any?) { paste(sender) }
    override func menu(for event: NSEvent) -> NSMenu? {
        let hit = offset(at: convert(event.locationInWindow, from: nil))
        if !NSLocationInRange(hit, selection), !hasMarkedText() { move(to: hit, reveal: false) }
        let menu = NSMenu()
        if placement(at: hit)?.line.diagram != nil {
            menu.addItem(withTitle: L10n.text("View Mermaid Diagram…"), action: #selector(viewMermaidDiagram(_:)), keyEquivalent: "")
            menu.addItem(withTitle: L10n.text("Edit Mermaid Source"), action: #selector(editMermaidSource(_:)), keyEquivalent: "")
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: L10n.text("Cut"), action: #selector(cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: L10n.text("Copy"), action: #selector(copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: L10n.text("Paste"), action: #selector(paste(_:)), keyEquivalent: "v")
        for group in MarkdownTextView.CommandGroup.allCases {
            menu.addItem(withSubmenu: MarkdownTextView.commandMenu(group))
        }
        return menu
    }
}
