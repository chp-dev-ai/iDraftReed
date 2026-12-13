import AppKit

@MainActor
final class EmojiCompletion: NSObject {
    struct Candidate: Equatable {
        let alias: String
        let emoji: String
    }

    private static let dictionary: [Candidate] = {
        guard let url = Bundle.main.url(forResource: "shortcodes", withExtension: "json", subdirectory: "Emoji"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([String: String].self, from: data) else { return [] }
        return entries.sorted(by: { $0.key < $1.key }).map { Candidate(alias: $0.key, emoji: $0.value) }
    }()
    private static let prefix = try! NSRegularExpression(pattern: #"(?<![a-zA-Z0-9_:\\]):([a-z0-9_+\-]{1,32})$"#, options: .caseInsensitive)

    static func candidates(in source: String, caret: Int) -> (range: NSRange, items: [Candidate])? {
        let text = source as NSString
        guard caret > 0, caret <= text.length else { return nil }
        let start = text.lineRange(for: NSRange(location: caret, length: 0)).location
        let tail = NSRange(location: max(start, caret - 35), length: min(35, caret - start))
        guard let match = prefix.firstMatch(in: source, options: .withTransparentBounds, range: tail) else { return nil }
        let query = text.substring(with: match.range(at: 1)).lowercased()
        let items = dictionary.filter { $0.alias.hasPrefix(query) }
        let exact = items.first { $0.alias == query }
        let ranked = (exact.map { [$0] } ?? []) + items.lazy.filter { $0.alias != query }.prefix(exact == nil ? 6 : 5)
        return ranked.isEmpty ? nil : (match.range, ranked)
    }

    private weak var editor: MarkdownTextView?
    private var range: NSRange?
    private(set) var items: [Candidate] = []
    private var selected = 0
    private var buttons: [NSButton] = []
    private let popover = NSPopover()

    init(editor: MarkdownTextView) {
        self.editor = editor
        super.init()
        popover.behavior = .semitransient
        popover.animates = false
        popover.contentViewController = NSViewController()
        popover.contentViewController?.view = NSView()
    }

    func refresh() {
        guard let editor, let window = editor.window, window.firstResponder === editor,
              editor.canCompleteEmoji, let result = Self.candidates(in: editor.string, caret: editor.selectedRange().location)
        else { dismiss(); return }

        if result.items != items || !popover.isShown {
            items = result.items
            selected = 0
            buttons = items.enumerated().map { index, item in
                let button = NSButton(title: "\(item.emoji)  :\(item.alias):", target: self, action: #selector(accept(_:)))
                button.tag = index
                button.alignment = .left
                button.bezelStyle = .recessed
                return button
            }
            let list = NSStackView(views: buttons)
            list.orientation = .vertical
            list.alignment = .width
            list.spacing = 2
            list.edgeInsets = NSEdgeInsets(top: 6, left: 7, bottom: 6, right: 7)
            popover.contentViewController?.view = list
            popover.contentSize = NSSize(width: 218, height: CGFloat(buttons.count) * 23 + 12)
            updateSelection()
        }
        range = result.range
        if !popover.isShown {
            let screen = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
            guard screen.height > 0 else { dismiss(); return }
            let anchor = editor.convert(window.convertFromScreen(screen), from: nil)
            popover.show(relativeTo: anchor, of: editor, preferredEdge: .maxY)
        }
    }

    func dismiss() {
        popover.close()
        range = nil
        items = []
        buttons = []
    }

    func handle(_ command: Selector) -> Bool {
        guard popover.isShown else { return false }
        switch NSStringFromSelector(command) {
        case "moveDown:":
            selected = (selected + 1) % items.count
        case "moveUp:":
            selected = (selected + items.count - 1) % items.count
        case "insertNewline:", "insertTab:":
            return commit(selected)
        case "cancelOperation:":
            dismiss()
            return true
        default:
            return false
        }
        updateSelection()
        return true
    }

    private func updateSelection() {
        for (index, button) in buttons.enumerated() { button.highlight(index == selected) }
    }

    @objc private func accept(_ button: NSButton) {
        _ = commit(button.tag)
    }

    @discardableResult
    func commit(_ index: Int) -> Bool {
        guard let editor, let range, items.indices.contains(index), editor.canCompleteEmoji,
              let current = Self.candidates(in: editor.string, caret: editor.selectedRange().location),
              current.range == range, current.items == items else { dismiss(); return false }
        let emoji = items[index].emoji
        dismiss()
        editor.window?.makeFirstResponder(editor)
        return editor.apply(MarkdownEdit(range: range, replacement: emoji,
            selection: NSRange(location: range.location + emoji.utf16.count, length: 0)))
    }
}
