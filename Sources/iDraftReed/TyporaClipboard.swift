import AppKit

enum TyporaClipboard {
    // AppKit's canonical type for the legacy pasteboard name text/markhtml.
    static let type = NSPasteboard.PasteboardType("dyn.ah62d4rv4gu81k3p2su1042pwrryhk5pq")
    private static let maximumBytes = 512 * 1024

    static func write(_ markdown: String, formatted: String, to board: NSPasteboard, includeHTML: Bool = false) {
        let item = NSPasteboardItem()
        item.setString(markdown, forType: .string)
        if formatted.utf8.count <= maximumBytes {
            let html = MarkdownClipboard.html(for: formatted)
            if let nodes = fragment(html) {
                var ordinal = 0
                let native = nodes.filter { node in
                    node.kind != .text || !(node.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }.map { nativeHTML($0, ordinal: &ordinal) }.joined()
                item.setString(native, forType: type)
            } else if formatted.isEmpty {
                item.setString("", forType: type)
            }
            if includeHTML { item.setString("<!DOCTYPE html>" + html, forType: .html) }
        }
        board.clearContents()
        board.writeObjects([item])
    }

    static func writeHTMLSource(_ html: String, to board: NSPasteboard) {
        let item = NSPasteboardItem()
        item.setString(html, forType: .string)
        if html.utf8.count <= maximumBytes {
            item.setString("<pre mdtype=\"fences\" lang=\"HTML\">\(escape(html))</pre>", forType: type)
        }
        board.clearContents()
        board.writeObjects([item])
    }

    static func read(from board: NSPasteboard) -> String? {
        guard let data = board.data(forType: type), data.count <= maximumBytes,
              let html = String(data: data, encoding: .utf8),
              let nodes = fragment(html) else { return nil }
        let result = nodes.reduce(into: "") { result, node in
            if node.kind == .text, (node.stringValue ?? "").contains("\n"),
               (node.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
            let next = markdown(node)
            if result.hasSuffix("\n\n") && next.hasPrefix("\n\n") {
                result += next.dropFirst(2)
            } else {
                result += next
            }
        }.trimmingCharacters(in: .newlines)
        return result.isEmpty ? nil : result
    }

    private static func fragment(_ html: String) -> [XMLNode]? {
        guard html.utf8.count <= maximumBytes, !html.localizedCaseInsensitiveContains("<!ENTITY"),
              !html.localizedCaseInsensitiveContains("<!DOCTYPE"),
              let doc = try? XMLDocument(xmlString: "<html><body>\(html)</body></html>",
                                         options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]),
              let body = doc.rootElement()?.elements(forName: "body").first else { return nil }
        return body.children ?? []
    }

    private static let escape = MarkdownClipboard.escape

    private static func nativeHTML(_ node: XMLNode, ordinal: inout Int) -> String {
        guard let element = node as? XMLElement else {
            guard node.kind == .text, let text = node.stringValue, !text.isEmpty else { return "" }
            return "<span md-inline=\"plain\" class=\"md-plain\">\(escape(text))</span>"
        }
        let name = element.name?.lowercased() ?? ""
        let id = "n\(ordinal)"
        ordinal += 1
        if name == "table" { return nativeTable(element, id: id, ordinal: &ordinal) }
        if name == "pre" {
            let code = element.elements(forName: "code").first ?? element
            let language = escape(code.attribute(forName: "lang")?.stringValue ?? "")
            let body = code.stringValue ?? ""
            let contents = body.hasSuffix("\n") ? String(body.dropLast()) : body
            return "<pre cid=\"\(id)\" mdtype=\"fences\" class=\"md-fences md-end-block\" lang=\"\(language)\" pattern=\"\u{60}\u{60}\u{60}{0}\" tail=\"1\">\(escape(contents))</pre>"
        }
        let contents = (element.children ?? []).map { nativeHTML($0, ordinal: &ordinal) }.joined()
        switch name {
        case "p":
            return "<p cid=\"\(id)\" mdtype=\"paragraph\" class=\"md-end-block md-p\" tail=\"1\">\(contents)</p>"
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let hashes = String(repeating: "#", count: Int(name.dropFirst()) ?? 1)
            return "<\(name) cid=\"\(id)\" mdtype=\"heading\" class=\"md-end-block md-heading\" pattern=\"\(hashes) {0}\" tail=\"1\">\(contents)</\(name)>"
        case "strong", "em", "del", "code":
            let kind = name == "code" ? "code" : name
            let marker = ["strong": "**", "em": "*", "del": "~~", "code": "`"][name] ?? ""
            let inner = name == "code" ? escape(element.stringValue ?? "") : contents
            return "<span md-inline=\"\(kind)\" class=\"md-pair-s\"><span class=\"md-meta md-before\">\(marker)</span><\(name)>\(inner)</\(name)><span class=\"md-meta md-after\">\(marker)</span></span>"
        case "a":
            guard let href = address(element) else { return contents }
            let title = element.attribute(forName: "title")?.stringValue
            let titleAttr = title.map { " title=\"\(escape($0))\"" } ?? ""
            let titleMarkup = title.map { "<span class=\"md-meta\"> </span><span class=\"md-content md-link-title\">&quot;\(escape($0))&quot;</span>" } ?? ""
            return "<span md-inline=\"link\" class=\"md-meta-i-c md-link\"><span class=\"md-meta md-before md-meta-i\">[</span><a href=\"\(escape(href))\"\(titleAttr)>\(contents)</a><span class=\"md-meta md-before\">](</span><span class=\"md-content md-url\">\(escape(href))</span>\(titleMarkup)<span class=\"md-meta md-after\">)</span></span>"
        case "ol", "ul", "li", "blockquote":
            return "<\(name) cid=\"\(id)\">\(contents)</\(name)>"
        case "br", "hr": return "<\(name)>"
        default: return contents
        }
    }

    private static func tableRows(_ table: XMLElement) -> [XMLElement] {
        (table.children ?? []).compactMap { $0 as? XMLElement }.flatMap { child -> [XMLElement] in
            child.name == "tr" ? [child] : child.elements(forName: "tr")
        }
    }

    private static func cells(_ row: XMLElement) -> [XMLElement] {
        (row.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.name == "th" || $0.name == "td" }
    }

    private static func alignment(_ cell: XMLElement) -> String? {
        let style = cell.attribute(forName: "style")?.stringValue?.lowercased().replacingOccurrences(of: " ", with: "") ?? ""
        return ["center", "right", "left"].first { style.contains("text-align:" + $0) }
    }

    private static func nativeTable(_ table: XMLElement, id: String, ordinal: inout Int) -> String {
        let rows = tableRows(table).enumerated().map { index, row -> String in
            let rowID = "n\(ordinal)"
            ordinal += 1
            let tag = index == 0 ? "th" : "td"
            let data = cells(row).map { cell in
                let cellID = "n\(ordinal)"
                ordinal += 1
                let align = alignment(cell).map { " style=\"text-align:\($0);\"" } ?? ""
                let contents = (cell.children ?? []).map { nativeHTML($0, ordinal: &ordinal) }.joined()
                return "<\(tag)\(align)><span class=\"td-span\" cid=\"\(cellID)\" mdtype=\"table_cell\" contenteditable=\"true\">\(contents)</span></\(tag)>"
            }.joined()
            return "<tr class=\"md-end-block\" cid=\"\(rowID)\" mdtype=\"table_row\">\(data)</tr>"
        }
        guard let header = rows.first else { return "" }
        return "<figure class=\"md-table-fig table-figure\" cid=\"\(id)\" mdtype=\"table\" contenteditable=\"false\" tail=\"1\"><table class=\"md-table\"><thead>\(header)</thead><tbody>\(rows.dropFirst().joined())</tbody></table></figure>"
    }

    private static func markdown(_ node: XMLNode) -> String {
        guard let element = node as? XMLElement else {
            guard node.kind == .text else { return "" }
            let text = node.stringValue ?? ""
            return text.reduce(into: "") { result, character in
                if "\\`*_[]~<>".contains(character) { result += "\\" }
                result.append(character)
            }
        }
        let name = element.name?.lowercased() ?? ""
        let classes = (element.attribute(forName: "class")?.stringValue ?? "").split(whereSeparator: \.isWhitespace)
        guard !classes.contains("md-meta"), !classes.contains("md-content"),
              !["script", "style", "iframe", "object"].contains(name) else { return "" }
        if name == "table" { return markdownTable(element) }
        if name == "pre" {
            let code = element.elements(forName: "code").first ?? element
            let contents = code.stringValue ?? ""
            let longest = contents.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
            let fence = String(repeating: "`", count: max(3, longest + 1))
            let language = (code.attribute(forName: "lang")?.stringValue ?? "")
                .prefix { $0.isLetter || $0.isNumber || "_+-".contains($0) }
            return "\n\n\(fence)\(language)\n\(contents)\(contents.hasSuffix("\n") ? "" : "\n")\(fence)\n\n"
        }
        let inner = (element.children ?? []).map(markdown).joined()
        switch name {
        case "p": return "\n\n" + inner + "\n\n"
        case "h1", "h2", "h3", "h4", "h5", "h6":
            return "\n\n" + String(repeating: "#", count: Int(name.dropFirst()) ?? 1) + " " + inner + "\n\n"
        case "strong", "b": return "**" + inner + "**"
        case "em", "i": return "*" + inner + "*"
        case "del", "s": return "~~" + inner + "~~"
        case "code":
            let contents = element.stringValue ?? ""
            let length = contents.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
            let marker = String(repeating: "`", count: length + 1)
            return marker + " " + contents + " " + marker
        case "a":
            guard let href = address(element) else { return inner }
            let title = element.attribute(forName: "title")?.stringValue?.replacingOccurrences(of: "\"", with: "\\\"")
            let destination = href.contains(where: { $0.isWhitespace || "()".contains($0) }) ? "<\(href)>" : href
            return "[\(inner)](\(destination)\(title.map { " \"\($0)\"" } ?? ""))"
        case "br": return "  \n"
        case "hr": return "\n\n---\n\n"
        case "li": return "- " + inner.trimmingCharacters(in: .newlines) + "\n"
        case "ul", "ol", "blockquote": return "\n\n" + inner.trimmingCharacters(in: .newlines) + "\n\n"
        default: return inner
        }
    }

    private static func address(_ element: XMLElement) -> String? {
        guard let value = element.attribute(forName: "href")?.stringValue,
              !value.isEmpty, !value.contains(where: { $0.isNewline || "<>".contains($0) }),
              let url = URL(string: value) else { return nil }
        if let scheme = url.scheme, !["https", "http", "mailto"].contains(scheme.lowercased()) { return nil }
        return value
    }

    private static func markdownTable(_ table: XMLElement) -> String {
        let rows = tableRows(table)
        guard let first = rows.first else { return "" }
        let header = cells(first)
        guard !header.isEmpty else { return "" }
        let delimiter = header.map { cell in
            switch alignment(cell) {
            case "center": ":---:"
            case "right": "---:"
            default: "---"
            }
        }
        let values = rows.map { row in cells(row).map {
            markdown($0).trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "|", with: "\\|")
                .replacingOccurrences(of: "\n", with: " ")
        } }
        let lines = ([values[0], delimiter] + values.dropFirst()).map { "| " + $0.joined(separator: " | ") + " |" }
        return "\n\n" + lines.joined(separator: "\n") + "\n\n"
    }
}
