import AppKit

@MainActor
final class RecentDocumentController: NSDocumentController {
    private let historyKey = "recentOpenedLocations"

    override var currentDocument: NSDocument? {
        MarkdownDocument.shown(in: NSApp.keyWindow) ?? MarkdownDocument.shown(in: NSApp.mainWindow) ?? super.currentDocument
    }

    override var recentDocumentURLs: [URL] {
        guard let history = UserDefaults.standard.stringArray(forKey: historyKey) else {
            return super.recentDocumentURLs
        }
        return history.compactMap(URL.init(string:))
    }

    // AppKit can note documents automatically when opening them. Only explicit
    // location requests know whether a file belongs to an open folder.
    override func noteNewRecentDocument(_ document: NSDocument) {}
    override func noteNewRecentDocumentURL(_ url: URL) {}

    func recordLocations(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var seen: Set<String> = []
        var history: [String] = []
        for url in urls.reversed() {
            let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
            if seen.insert(canonical.path).inserted { history.append(canonical.absoluteString) }
            if history.count == 10 { break }
        }
        if history.count < 10 {
            for url in recentDocumentURLs {
                let path = url.standardizedFileURL.resolvingSymlinksInPath().path
                if seen.insert(path).inserted { history.append(url.absoluteString) }
                if history.count == 10 { break }
            }
        }
        UserDefaults.standard.set(history, forKey: historyKey)
    }

    override func clearRecentDocuments(_ sender: Any?) {
        super.clearRecentDocuments(sender)
        UserDefaults.standard.set([String](), forKey: historyKey)
    }
}
