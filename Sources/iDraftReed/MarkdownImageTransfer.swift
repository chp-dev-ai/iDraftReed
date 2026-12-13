import AppKit

struct MarkdownImageTransfer: Codable {
    static let type = NSPasteboard.PasteboardType("local.idraftreed.markdown-image")
    private static let maximumBytes = 128 * 1024

    let markup: String
    let portableMarkup: String
    let origin: URL?

    func markup(in document: URL?) -> String {
        origin == document ? markup : portableMarkup
    }

    func pasteboardItem() -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(portableMarkup, forType: .string)
        if let data = try? JSONEncoder().encode(self), data.count <= Self.maximumBytes {
            item.setData(data, forType: Self.type)
        }
        return item
    }

    func write(to board: NSPasteboard) {
        board.clearContents()
        board.writeObjects([pasteboardItem()])
    }

    static func read(from board: NSPasteboard) -> MarkdownImageTransfer? {
        guard let data = board.data(forType: type), data.count <= maximumBytes else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
