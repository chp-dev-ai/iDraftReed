import AppKit
import UniformTypeIdentifiers

struct ExportProfile: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var format: DocumentExport
    var paper: PDFPaper = .a4
    var landscape = false
}

@MainActor
enum DocumentExport: String, CaseIterable, Codable {
    case pdf = "PDF"
    case html = "HTML"
    case markdown = "Markdown Copy"

    var title: String { L10n.text(rawValue) }

    var fileExtension: String {
        switch self {
        case .pdf: "pdf"
        case .html: "html"
        case .markdown: "md"
        }
    }

    private var type: UTType {
        switch self {
        case .pdf: .pdf
        case .html: .html
        case .markdown: UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
        }
    }

    func data(for source: String, title: String, documentURL: URL? = nil, profile: ExportProfile? = nil) throws -> Data {
        switch self {
        case .pdf:
            return try PDFExport.data(source: source, title: title, documentURL: documentURL,
                                      paper: profile?.paper ?? .a4, landscape: profile?.landscape ?? false)
        case .html:
            let safeTitle = MarkdownClipboard.escape(title)
            var svgs: [String: String] = [:]
            if AppPreferences.rendersMermaid {
                let layout = MarkdownLiveLayout(source)
                let lines = layout.lines.values.sorted(by: { $0.range.location < $1.range.location })
                let diagramSources = lines.compactMap { line -> String? in
                    guard let diagram = line.diagram, line.range.location == diagram.opening else { return nil }
                    return diagram.source
                }
                if !diagramSources.isEmpty {
                    let rendered = MermaidPreview.shared.renderSync(sources: diagramSources).svgs
                    for (src, svg) in rendered {
                        svgs[src] = svg
                        svgs[src.trimmingCharacters(in: .whitespacesAndNewlines)] = svg
                    }
                }
            }
            let body = MarkdownClipboard.html(for: source, mermaidSVGs: svgs)
            return Data("""
                <!doctype html>
                <html><head><meta charset="utf-8"><title>\(safeTitle)</title></head>
                <body>\(body)</body></html>
                """.utf8)
        case .markdown:
            return Data(source.utf8)
        }
    }

    func write(_ document: MarkdownDocument, to url: URL, profile: ExportProfile? = nil) throws {
        if url.standardizedFileURL.resolvingSymlinksInPath() == document.fileURL?.standardizedFileURL.resolvingSymlinksInPath() {
            throw CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: L10n.text("Choose a different location for the exported copy.")
            ])
        }
        let title = (document.displayName as NSString).deletingPathExtension
        let markdown = try document.data(ofType: "Markdown")
        let output = self == .markdown ? markdown : try data(for: document.committedText, title: title,
                                                            documentURL: document.fileURL, profile: profile)
        try output.write(to: url, options: .atomic)
    }

    func begin(document: MarkdownDocument, in window: NSWindow, profile: ExportProfile? = nil) {
        let panel = NSSavePanel()
        let originalURL = document.fileURL
        let title = (document.displayName as NSString).deletingPathExtension
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.directoryURL = AppPreferences.exportFolder ?? originalURL?.deletingLastPathComponent()
        panel.nameFieldStringValue = self == .markdown ? "\(title)-copy.md" : "\(title).\(fileExtension)"
        panel.beginSheetModal(for: window) { [weak panel, weak document, weak window] result in
            guard result == .OK, let url = panel?.url, let document, let window else { return }
            do {
                try write(document, to: url, profile: profile)
                if AppPreferences.revealsExports {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } catch {
                window.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
            }
        }
    }
}
