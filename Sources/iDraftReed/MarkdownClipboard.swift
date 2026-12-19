import Foundation

enum MarkdownClipboard: String, CaseIterable {
    case markdown = "Copy as Markdown"
    case html = "Copy as HTML Source"
    case simplified = "Copy with Simplified Formatting"
    case plain = "Copy as Plain Text"
    case pastePlain = "Paste as Plain Text"

    var isAvailableInContextMenu: Bool {
        self != .html && self != .simplified
    }

    static func rendered(_ source: String) -> AttributedString {
        (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(source)
    }

    static func plainText(for source: String) -> String {
        let rendered = Self.rendered(source)
        var result = ""
        for run in rendered.runs {
            var text = String(rendered[run.range].characters)
            if run.inlinePresentationIntent?.contains(.code) != true, text.contains("<") {
                text = text.replacingOccurrences(of: #"(?i)<br[ \t]*/?>"#, with: "\n", options: .regularExpression)
            }
            result += text
        }
        return result
    }

    static func html(for source: String, mermaidSVGs: [String: String] = [:]) -> String {
        let block = (try? AttributedString(markdown: source)) ?? AttributedString(source)
        let inline = !source.contains("\n") && block.runs.allSatisfy { run in
            (run.presentationIntent?.components ?? []).allSatisfy { component in
                if case .paragraph = component.kind { return true }
                return false
            }
        }
        let rendered = inline ? Self.rendered(source) : block
        var result = ""
        var active: [PresentationIntent.IntentType] = []
        var bufferingMermaid = false
        var mermaidBuffer = ""
        let titles = linkTitles(in: source)
        func close(_ component: PresentationIntent.IntentType, parent: PresentationIntent.Kind?) -> String {
            switch component.kind {
            case .tableHeaderRow: return "</tr></thead>\n"
            case .codeBlock:
                if bufferingMermaid {
                    bufferingMermaid = false
                    let trimmed = mermaidBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    let svg = mermaidSVGs[mermaidBuffer] ?? mermaidSVGs[trimmed]
                    let raw = mermaidBuffer
                    mermaidBuffer = ""
                    if let svg {
                        return "<div class=\"mermaid-diagram\">\(svg)</div>\n"
                    }
                    return "<pre><code lang=\"mermaid\">\(escape(raw))</code></pre>\n"
                }
                return "</code></pre>\n"
            default: return tag(for: component.kind, parent: parent).map { "</\($0)>\n" } ?? ""
            }
        }
        for run in rendered.runs {
            let path = Array((run.presentationIntent?.components ?? []).reversed())
            let shared = zip(active, path).prefix { $0.identity == $1.identity }.count
            for index in active.indices.dropFirst(shared).reversed() {
                result += close(active[index], parent: index > 0 ? active[index - 1].kind : nil)
            }
            for index in path.indices.dropFirst(shared) {
                let kind = path[index].kind
                if case .thematicBreak = kind {
                    result += "<hr>\n"
                } else if case .tableHeaderRow = kind {
                    result += "<thead><tr>"
                } else if case .codeBlock(let language) = kind {
                    if !mermaidSVGs.isEmpty, language?.lowercased() == "mermaid" {
                        bufferingMermaid = true
                        mermaidBuffer = ""
                    } else {
                        result += "<pre><code"
                        if let language, !language.isEmpty { result += " lang=\"\(escape(language))\"" }
                        result += ">"
                    }
                } else if let tag = tag(for: kind, parent: index > 0 ? path[index - 1].kind : nil) {
                    let style = tableAlignment(for: kind, in: path).map { " style=\"text-align:\($0);\"" } ?? ""
                    result += "<\(tag)\(style)>"
                }
            }
            if bufferingMermaid {
                mermaidBuffer += String(rendered[run.range].characters)
                active = path
                continue
            }
            let inCode = path.contains {
                if case .codeBlock = $0.kind { return true }
                return false
            } || run.inlinePresentationIntent?.contains(.code) == true
            var text = escape(String(rendered[run.range].characters))
            if !inCode, text.contains("&lt;") {
                text = text.replacingOccurrences(of: #"(?i)&lt;br[ \t]*/?&gt;"#, with: "<br>", options: .regularExpression)
            }
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) { text = "<code>\(text)</code>" }
                if intent.contains(.emphasized) { text = "<em>\(text)</em>" }
                if intent.contains(.stronglyEmphasized) { text = "<strong>\(text)</strong>" }
                if intent.contains(.strikethrough) { text = "<del>\(text)</del>" }
            }
            if let link = run.link, let scheme = link.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
                let address = link.absoluteString
                let title = titles[address].map { " title=\"\(escape($0))\"" } ?? ""
                text = "<a href=\"\(escape(address))\"\(title)>\(text)</a>"
            }
            result += text
            active = path
        }
        for index in active.indices.reversed() {
            result += close(active[index], parent: index > 0 ? active[index - 1].kind : nil)
        }
        return result
    }

    private static func tableAlignment(for kind: PresentationIntent.Kind, in path: [PresentationIntent.IntentType]) -> String? {
        guard case .tableCell(let index) = kind else { return nil }
        for item in path {
            guard case .table(let columns) = item.kind, columns.indices.contains(index) else { continue }
            switch columns[index].alignment {
            case .center: return "center"
            case .right: return "right"
            default: return nil
            }
        }
        return nil
    }

    private static let titledLink = try! NSRegularExpression(pattern: #"\]\(<?([^\s>]+)>?[ \t]+\"([^\r\n\"]*)\"\)"#)

    private static func linkTitles(in source: String) -> [String: String] {
        let text = source as NSString
        var result: [String: String] = [:]
        for match in titledLink.matches(in: source, range: NSRange(location: 0, length: text.length)) {
            result[text.substring(with: match.range(at: 1))] = text.substring(with: match.range(at: 2))
        }
        return result
    }

    private static func tag(for kind: PresentationIntent.Kind, parent: PresentationIntent.Kind?) -> String? {
        switch kind {
        case .header(let level): "h\(min(6, max(1, level)))"
        case .paragraph: "p"
        case .orderedList: "ol"
        case .unorderedList: "ul"
        case .listItem: "li"
        case .blockQuote: "blockquote"
        case .codeBlock: "pre"
        case .table: "table"
        case .tableHeaderRow, .tableRow: "tr"
        case .tableCell:
            if case .tableHeaderRow? = parent { "th" } else { "td" }
        case .thematicBreak: nil
        @unknown default: nil
        }
    }

    static func escape(_ string: String) -> String {
        string.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
