import Foundation

@MainActor
enum AppPreferences {
    enum Theme: String, CaseIterable {
        case system, light, dark, github, gothic, newsprint, night, pixyll, whitey

        var title: String {
            switch self {
            case .system: L10n.text("Follow System")
            case .light: L10n.text("Light")
            case .dark: L10n.text("Dark")
            case .github: "GitHub"
            case .gothic: "Gothic"
            case .newsprint: "Newsprint"
            case .night: "Night"
            case .pixyll: "Pixyll"
            case .whitey: "Whitey"
            }
        }
    }

    enum Sidebar: String, CaseIterable {
        case outline = "Outline", documents = "Documents", files = "File Tree", hidden = "Hide Sidebar"
        var title: String { L10n.text(rawValue) }
    }

    enum DropBehavior: String, CaseIterable {
        case ask = "Ask Where to Open", current = "Open in Current Window", separate = "Open in New Window"
        var title: String { L10n.text(rawValue) }
    }

    enum CopyFormat: String, CaseIterable {
        case formatted = "Formatted Text", markdown = "Markdown Source", plain = "Plain Text"
        var title: String { L10n.text(rawValue) }
    }

    enum ImageInsertion: String, CaseIterable {
        case reference = "Link to Original", beside = "Copy Beside Document"
        case sharedAssets = "Copy to Shared Assets", assets = "Copy to Document Assets"
        var title: String { L10n.text(rawValue) }
    }

    enum SessionRestore: String, CaseIterable {
        case off = "Restore Off", folders = "Restore Folders", documents = "Restore Files and Folders"
        var title: String { L10n.text(rawValue) }
    }

    private enum Key: String {
        case sessionRestore, previousSession, emojiCompletion, markdownExtensions, exportProfiles
        case launchLocation, newFileExtension, savesBeforeSwitching
        case pairsBrackets, pairsMarkdown, copyFormat, typewriterMode
        case imageInsertion, codeIndentWidth, showsWordCount
        case openNewDocumentOnLaunch, quitWhenWindowsClose, newDocumentLineEnding
        case wrapsLines, checksSpelling, codeBlockLanguage, tableColumnCount
        case theme, editorFontSize
        case defaultSidebar, dropBehavior, showsHiddenFiles
        case smartPunctuation, wholeLineClipboard
        case showsLocalImages, relativeImagePaths, rendersMermaid, codeLineNumbers
        case defaultZoom, exportFolder, revealsExports
    }

    private static let defaults = UserDefaults.standard

    static func registerDefaults() {
        defaults.register(defaults: [
            InterfaceLanguage.defaultsKey: InterfaceLanguage.system.rawValue,
            Key.openNewDocumentOnLaunch.rawValue: true,
            Key.quitWhenWindowsClose.rawValue: false,
            Key.newDocumentLineEnding.rawValue: MarkdownFile.LineEnding.lf.rawValue,
            Key.wrapsLines.rawValue: true,
            Key.checksSpelling.rawValue: false,
            Key.codeBlockLanguage.rawValue: "",
            Key.tableColumnCount.rawValue: 2,
            Key.theme.rawValue: Theme.system.rawValue,
            Key.editorFontSize.rawValue: 14,
            Key.defaultSidebar.rawValue: Sidebar.outline.rawValue,
            Key.dropBehavior.rawValue: DropBehavior.ask.rawValue,
            Key.showsHiddenFiles.rawValue: false,
            Key.smartPunctuation.rawValue: false,
            Key.wholeLineClipboard.rawValue: false,
            Key.showsLocalImages.rawValue: true,
            Key.relativeImagePaths.rawValue: true,
            Key.rendersMermaid.rawValue: true,
            Key.codeLineNumbers.rawValue: false,
            Key.defaultZoom.rawValue: 100,
            Key.revealsExports.rawValue: false
        ])
    }

    static var interfaceLanguage: InterfaceLanguage {
        get { defaults.string(forKey: InterfaceLanguage.defaultsKey).flatMap(InterfaceLanguage.init(rawValue:)) ?? .system }
        set { defaults.set(newValue.rawValue, forKey: InterfaceLanguage.defaultsKey) }
    }

    static var openNewDocumentOnLaunch: Bool {
        get { defaults.bool(forKey: Key.openNewDocumentOnLaunch.rawValue) }
        set { defaults.set(newValue, forKey: Key.openNewDocumentOnLaunch.rawValue) }
    }

    static var quitWhenWindowsClose: Bool {
        get { defaults.bool(forKey: Key.quitWhenWindowsClose.rawValue) }
        set { defaults.set(newValue, forKey: Key.quitWhenWindowsClose.rawValue) }
    }

    static var newDocumentLineEnding: MarkdownFile.LineEnding {
        get { defaults.string(forKey: Key.newDocumentLineEnding.rawValue).flatMap(MarkdownFile.LineEnding.init(rawValue:)) ?? .lf }
        set { defaults.set(newValue.rawValue, forKey: Key.newDocumentLineEnding.rawValue) }
    }

    static var wrapsLines: Bool {
        get { defaults.bool(forKey: Key.wrapsLines.rawValue) }
        set { defaults.set(newValue, forKey: Key.wrapsLines.rawValue) }
    }

    static var checksSpelling: Bool {
        get { defaults.bool(forKey: Key.checksSpelling.rawValue) }
        set { defaults.set(newValue, forKey: Key.checksSpelling.rawValue) }
    }

    static let codeBlockLanguages = [""] + (CodeHighlight.templateLanguages + ["mermaid"]).sorted()

    static var codeBlockLanguage: String {
        get {
            let value = defaults.string(forKey: Key.codeBlockLanguage.rawValue) ?? ""
            return codeBlockLanguages.contains(value) ? value : ""
        }
        set { defaults.set(newValue, forKey: Key.codeBlockLanguage.rawValue) }
    }

    static var tableColumnCount: Int {
        get { max(2, min(6, defaults.integer(forKey: Key.tableColumnCount.rawValue))) }
        set { defaults.set(newValue, forKey: Key.tableColumnCount.rawValue) }
    }

    static var theme: Theme {
        get { defaults.string(forKey: Key.theme.rawValue).flatMap(Theme.init(rawValue:)) ?? .system }
        set { defaults.set(newValue.rawValue, forKey: Key.theme.rawValue) }
    }

    static var defaultSidebar: Sidebar {
        get { defaults.string(forKey: Key.defaultSidebar.rawValue).flatMap(Sidebar.init(rawValue:)) ?? .outline }
        set { defaults.set(newValue.rawValue, forKey: Key.defaultSidebar.rawValue) }
    }

    static var dropBehavior: DropBehavior {
        get { defaults.string(forKey: Key.dropBehavior.rawValue).flatMap(DropBehavior.init(rawValue:)) ?? .ask }
        set { defaults.set(newValue.rawValue, forKey: Key.dropBehavior.rawValue) }
    }

    static var showsHiddenFiles: Bool {
        get { defaults.bool(forKey: Key.showsHiddenFiles.rawValue) }
        set { defaults.set(newValue, forKey: Key.showsHiddenFiles.rawValue) }
    }

    static var smartPunctuation: Bool {
        get { defaults.bool(forKey: Key.smartPunctuation.rawValue) }
        set { defaults.set(newValue, forKey: Key.smartPunctuation.rawValue) }
    }

    static var wholeLineClipboard: Bool {
        get { defaults.bool(forKey: Key.wholeLineClipboard.rawValue) }
        set { defaults.set(newValue, forKey: Key.wholeLineClipboard.rawValue) }
    }

    static var showsLocalImages: Bool {
        get { defaults.bool(forKey: Key.showsLocalImages.rawValue) }
        set { defaults.set(newValue, forKey: Key.showsLocalImages.rawValue) }
    }

    static var relativeImagePaths: Bool {
        get { defaults.bool(forKey: Key.relativeImagePaths.rawValue) }
        set { defaults.set(newValue, forKey: Key.relativeImagePaths.rawValue) }
    }

    static var rendersMermaid: Bool {
        get { defaults.bool(forKey: Key.rendersMermaid.rawValue) }
        set { defaults.set(newValue, forKey: Key.rendersMermaid.rawValue) }
    }

    static var codeLineNumbers: Bool {
        get { defaults.bool(forKey: Key.codeLineNumbers.rawValue) }
        set { defaults.set(newValue, forKey: Key.codeLineNumbers.rawValue) }
    }

    static let zoomLevels = [50, 75, 100, 125, 150, 200, 300]

    static var defaultZoom: Int {
        get {
            let value = defaults.integer(forKey: Key.defaultZoom.rawValue)
            return zoomLevels.contains(value) ? value : 100
        }
        set { defaults.set(newValue, forKey: Key.defaultZoom.rawValue) }
    }

    static var exportFolder: URL? {
        get { defaults.url(forKey: Key.exportFolder.rawValue) }
        set { defaults.set(newValue, forKey: Key.exportFolder.rawValue) }
    }

    static var revealsExports: Bool {
        get { defaults.bool(forKey: Key.revealsExports.rawValue) }
        set { defaults.set(newValue, forKey: Key.revealsExports.rawValue) }
    }

    static var launchLocation: URL? {
        get { defaults.url(forKey: Key.launchLocation.rawValue) }
        set { defaults.set(newValue, forKey: Key.launchLocation.rawValue) }
    }

    nonisolated static var newFileExtension: String {
        get { UserDefaults.standard.string(forKey: Key.newFileExtension.rawValue) == "markdown" ? "markdown" : "md" }
        set { UserDefaults.standard.set(newValue, forKey: Key.newFileExtension.rawValue) }
    }

    static var savesBeforeSwitching: Bool {
        get { defaults.bool(forKey: Key.savesBeforeSwitching.rawValue) }
        set { defaults.set(newValue, forKey: Key.savesBeforeSwitching.rawValue) }
    }

    static var pairsBrackets: Bool {
        get { defaults.bool(forKey: Key.pairsBrackets.rawValue) }
        set { defaults.set(newValue, forKey: Key.pairsBrackets.rawValue) }
    }

    static var pairsMarkdown: Bool {
        get { defaults.bool(forKey: Key.pairsMarkdown.rawValue) }
        set { defaults.set(newValue, forKey: Key.pairsMarkdown.rawValue) }
    }

    static var typewriterMode: Bool {
        get { defaults.bool(forKey: Key.typewriterMode.rawValue) }
        set { defaults.set(newValue, forKey: Key.typewriterMode.rawValue) }
    }

    static var copyFormat: CopyFormat {
        get { defaults.string(forKey: Key.copyFormat.rawValue).flatMap(CopyFormat.init(rawValue:)) ?? .formatted }
        set { defaults.set(newValue.rawValue, forKey: Key.copyFormat.rawValue) }
    }

    static var imageInsertion: ImageInsertion {
        get { defaults.string(forKey: Key.imageInsertion.rawValue).flatMap(ImageInsertion.init(rawValue:)) ?? .sharedAssets }
        set { defaults.set(newValue.rawValue, forKey: Key.imageInsertion.rawValue) }
    }

    static var codeIndentWidth: Int {
        get { defaults.integer(forKey: Key.codeIndentWidth.rawValue) == 2 ? 2 : 4 }
        set { defaults.set(newValue, forKey: Key.codeIndentWidth.rawValue) }
    }

    static var showsWordCount: Bool {
        get { defaults.bool(forKey: Key.showsWordCount.rawValue) }
        set { defaults.set(newValue, forKey: Key.showsWordCount.rawValue) }
    }

    static var sessionRestore: SessionRestore {
        get { defaults.string(forKey: Key.sessionRestore.rawValue).flatMap(SessionRestore.init(rawValue:)) ?? .off }
        set { defaults.set(newValue.rawValue, forKey: Key.sessionRestore.rawValue) }
    }

    static var previousSession: [SessionLocation] {
        get { decode(Key.previousSession) ?? [] }
        set { encode(newValue, key: .previousSession) }
    }

    static var emojiCompletion: Bool {
        get { defaults.object(forKey: Key.emojiCompletion.rawValue) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.emojiCompletion.rawValue) }
    }

    static var markdownExtensions: MarkdownExtensions {
        get { decode(Key.markdownExtensions) ?? MarkdownExtensions() }
        set { encode(newValue, key: .markdownExtensions) }
    }

    static var exportProfiles: [ExportProfile] {
        get { decode(Key.exportProfiles) ?? [] }
        set { encode(newValue, key: .exportProfiles) }
    }

    private static func decode<Value: Decodable>(_ key: Key) -> Value? {
        guard let data = defaults.data(forKey: key.rawValue) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private static func encode<Value: Encodable>(_ value: Value, key: Key) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key.rawValue) }
    }

    static let fontSizes = Array(11...24)

    static var editorFontSize: Int {
        get {
            let value = defaults.integer(forKey: Key.editorFontSize.rawValue)
            return fontSizes.contains(value) ? value : 14
        }
        set { defaults.set(newValue, forKey: Key.editorFontSize.rawValue) }
    }
}
