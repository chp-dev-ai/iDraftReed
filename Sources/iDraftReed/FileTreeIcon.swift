import AppKit

@MainActor
enum FileTreeIcon {
    static let folder = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
    static let document = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)

    static func image(isDirectory: Bool) -> NSImage? { isDirectory ? folder : document }
}
