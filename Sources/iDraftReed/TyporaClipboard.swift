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

    static func readSpreadsheetTable(from board: NSPasteboard) -> String? {
        let html = board.string(forType: .html)
        if let html, isWordDocumentHTML(html) {
            return nil
        }
        let tsvType = NSPasteboard.PasteboardType("public.tab-separated-values-text")
        let hasTabularType = board.string(forType: .tabularText) != nil || board.string(forType: tsvType) != nil
        if let html,
           html.utf8.count <= maximumBytes,
           html.localizedCaseInsensitiveContains("<table"),
           hasTabularType || !hasNonTableBlockMarkup(in: html),
           let table = markdownTable(fromHTML: html) {
            return table
        }
        if let tsv = board.string(forType: .tabularText) ?? board.string(forType: tsvType),
           tsv.utf8.count <= maximumBytes,
           let table = markdownTable(fromTSV: tsv) {
            return table
        }
        if let plain = board.string(forType: .string),
           plain.utf8.count <= maximumBytes,
           plain.contains("\t"),
           let table = markdownTable(fromTSV: plain) {
            return table
        }
        return nil
    }

    private static func isWordDocumentHTML(_ html: String) -> Bool {
        let prefix = String(html.prefix(2048)).lowercased()
        return prefix.contains("urn:schemas-microsoft-com:office:word") ||
            prefix.contains("content=word.document") ||
            prefix.contains("content=\"word.document\"") ||
            prefix.contains("generator content=\"microsoft word")
    }

    private static func hasNonTableBlockMarkup(in html: String) -> Bool {
        let lower = html.lowercased()
        if ["<h1", "<h2", "<h3", "<h4", "<h5", "<h6", "<ul", "<ol", "<blockquote", "<pre"].contains(where: { lower.contains($0) }) {
            return true
        }
        return false
    }

    static func markdownTable(fromHTML html: String) -> String? {
        guard !html.localizedCaseInsensitiveContains("<!ENTITY"),
              let doc = try? XMLDocument(xmlString: html,
                                         options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]),
              let root = doc.rootElement(),
              let tableElement = firstElement(named: "table", in: root) else { return nil }
        let formatted = markdownTable(tableElement).trimmingCharacters(in: .whitespacesAndNewlines)
        return formatted.isEmpty ? nil : formatted
    }

    static func readRichHTML(from board: NSPasteboard) -> String? {
        let maxRawBytes = 2 * 1024 * 1024
        guard let html = board.string(forType: .html),
              html.utf8.count <= maxRawBytes,
              !html.localizedCaseInsensitiveContains("<!ENTITY") else { return nil }
        // Strip Office conditional comments and extract body before applying the parsed-body budget.
        var cleaned = html
        if let commentRegex = try? NSRegularExpression(pattern: #"<!--[\s\S]*?-->"#) {
            cleaned = commentRegex.stringByReplacingMatches(
                in: cleaned, range: NSRange(location: 0, length: cleaned.utf16.count), withTemplate: ""
            )
        }
        let bodyHTML: String
        if let bodyRange = cleaned.range(of: #"<body[^>]*>([\s\S]*)</body>"#, options: [.regularExpression, .caseInsensitive]) {
            bodyHTML = String(cleaned[bodyRange])
        } else {
            bodyHTML = "<body>\(cleaned)</body>"
        }
        guard bodyHTML.utf8.count <= maximumBytes else { return nil }
        let lower = bodyHTML.lowercased()
        let richMarkers = ["<h1", "<h2", "<h3", "<h4", "<h5", "<h6",
                           "<strong", "<b>", "<b ", "<em>", "<em ", "<i>", "<i ",
                           "<del", "<s>", "<s ", "<ul", "<ol", "<blockquote",
                           "<a ", "<table", "<pre", "<code", "<hr"]
        guard richMarkers.contains(where: { lower.contains($0) }) else { return nil }
        guard let doc = try? XMLDocument(xmlString: "<html>\(bodyHTML)</html>",
                                         options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]),
              let body = doc.rootElement()?.elements(forName: "body").first else { return nil }

        var result = ""
        for node in body.children ?? [] {
            if node.kind == .text, (node.stringValue ?? "").contains("\n"),
               (node.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            let next = markdown(node)
            if result.hasSuffix("\n\n") && next.hasPrefix("\n\n") {
                result += next.dropFirst(2)
            } else {
                result += next
            }
        }
        // Collapse 3+ consecutive newlines into a single blank line.
        if let multiNewline = try? NSRegularExpression(pattern: #"\n{3,}"#) {
            result = multiNewline.stringByReplacingMatches(
                in: result, range: NSRange(location: 0, length: result.utf16.count), withTemplate: "\n\n"
            )
        }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func markdownTable(fromTSV tsv: String) -> String? {
        let rows = parseTSV(tsv)
        guard rows.count >= 2 || (rows.count == 1 && rows[0].count >= 2) else { return nil }
        let maxColumns = rows.map(\.count).max() ?? 0
        guard maxColumns >= 2 else { return nil }
        return formatMarkdownTable(rows)
    }

    private static func formatMarkdownTable(_ rawRows: [[String]]) -> String? {
        let columnCount = rawRows.map(\.count).max() ?? 0
        guard !rawRows.isEmpty, columnCount > 0, rawRows.count <= 1000, columnCount <= 100 else { return nil }
        func formatRow(_ cells: [String]) -> String {
            let padded = (0..<columnCount).map { idx -> String in
                let raw = idx < cells.count ? cells[idx] : ""
                return escapeTableCell(raw)
            }
            return "| " + padded.joined(separator: " | ") + " |"
        }
        var lines: [String] = []
        lines.append(formatRow(rawRows[0]))
        lines.append("| " + Array(repeating: "---", count: columnCount).joined(separator: " | ") + " |")
        for row in rawRows.dropFirst() {
            lines.append(formatRow(row))
        }
        return lines.joined(separator: "\n")
    }

    private static func escapeTableCell(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r\n", with: "<br>")
            .replacingOccurrences(of: "\r", with: "<br>")
            .replacingOccurrences(of: "\n", with: "<br>")
            .replacingOccurrences(of: "|", with: "\\|")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func parseTSV(_ input: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 2
                        continue
                    }
                    inQuotes = false
                    i += 1
                    continue
                }
                field.append(ch)
                i += 1
                continue
            }
            if ch == "\"" && field.isEmpty {
                inQuotes = true
                i += 1
                continue
            }
            if ch == "\t" {
                row.append(field)
                field = ""
                i += 1
                continue
            }
            if ch == "\r" || ch == "\n" {
                if ch == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" { i += 1 }
                row.append(field)
                field = ""
                rows.append(row)
                row = []
                i += 1
                continue
            }
            field.append(ch)
            i += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        // Drop trailing empty lines added by Excel clipboards.
        while let last = rows.last, last.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            rows.removeLast()
        }
        return rows
    }

    private static func firstElement(named target: String, in element: XMLElement) -> XMLElement? {
        if element.name?.lowercased() == target { return element }
        for child in element.children ?? [] {
            if let sub = child as? XMLElement, let found = firstElement(named: target, in: sub) {
                return found
            }
        }
        return nil
    }

    private static func collectElements(named target: String, in element: XMLElement, stoppingAt stopName: String) -> [XMLElement] {
        var result: [XMLElement] = []
        for child in element.children ?? [] {
            guard let sub = child as? XMLElement else { continue }
            let name = sub.name?.lowercased() ?? ""
            if name == target {
                result.append(sub)
            } else if name != stopName {
                result.append(contentsOf: collectElements(named: target, in: sub, stoppingAt: stopName))
            }
        }
        return result
    }

    private static func extractCellText(from node: XMLNode) -> String {
        if node.kind == .text {
            return node.stringValue ?? ""
        }
        guard let element = node as? XMLElement else { return "" }
        if element.name?.lowercased() == "br" { return "\n" }
        var pieces: [String] = []
        for child in element.children ?? [] {
            pieces.append(extractCellText(from: child))
        }
        return pieces.joined()
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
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
              !["script", "style", "head", "meta", "link", "title", "iframe", "object", "xml"].contains(name) else { return "" }
        if name == "table" { return markdownTable(element) }
        if name == "ol" {
            var index = 1
            let items = (element.children ?? []).compactMap { child -> String? in
                guard let el = child as? XMLElement, el.name?.lowercased() == "li" else { return nil }
                let text = (el.children ?? []).map(markdown).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                defer { index += 1 }
                return text.isEmpty ? nil : "\(index). \(text)\n"
            }.joined()
            return items.isEmpty ? "" : "\n\n" + items + "\n"
        }
        if name == "pre" {
            let code = element.elements(forName: "code").first ?? element
            let contents = code.stringValue ?? ""
            if contents.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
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
        case "strong", "b":
            return inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? inner : "**" + inner + "**"
        case "em", "i":
            return inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? inner : "*" + inner + "*"
        case "del", "s":
            return inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? inner : "~~" + inner + "~~"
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
        guard !rows.isEmpty else { return "" }
        // Track active rowspans per column index so subsequent rows stay properly aligned.
        var activeRowspans: [Int: Int] = [:]
        var values: [[String]] = []
        var alignments: [Int: String] = [:]

        for (rowIndex, row) in rows.enumerated() {
            var rowCells: [String] = []
            var col = 0
            let elementCells = cells(row)
            var elemIdx = 0

            while elemIdx < elementCells.count || (activeRowspans[col] ?? 0) > 0 {
                if let remaining = activeRowspans[col], remaining > 0 {
                    rowCells.append("")
                    activeRowspans[col] = remaining - 1
                    col += 1
                    continue
                }
                let cell = elementCells[elemIdx]
                elemIdx += 1
                if rowIndex == 0, let align = alignment(cell) {
                    alignments[col] = align
                }
                let text = markdown(cell)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "|", with: "\\|")
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                let colSpan = min(max(1, Int(cell.attribute(forName: "colspan")?.stringValue ?? "1") ?? 1), 64)
                let rowSpan = min(max(1, Int(cell.attribute(forName: "rowspan")?.stringValue ?? "1") ?? 1), 64)
                rowCells.append(text)
                if rowSpan > 1 {
                    activeRowspans[col] = rowSpan - 1
                }
                if colSpan > 1 {
                    for extra in 1..<colSpan {
                        rowCells.append("")
                        if rowSpan > 1 {
                            activeRowspans[col + extra] = rowSpan - 1
                        }
                    }
                }
                col += colSpan
            }
            // Decrement any trailing active rowspans beyond this row's explicit cells.
            for (spanCol, remaining) in activeRowspans where spanCol >= col && remaining > 0 {
                while rowCells.count <= spanCol { rowCells.append("") }
                activeRowspans[spanCol] = remaining - 1
            }
            if !rowCells.isEmpty { values.append(rowCells) }
        }

        let columnCount = values.map(\.count).max() ?? 0
        guard columnCount > 0, !values.isEmpty else { return "" }
        let delimiter = (0..<columnCount).map { col -> String in
            switch alignments[col] {
            case "center": ":---:"
            case "right": "---:"
            default: "---"
            }
        }
        let padded = values.map { row in
            row + Array(repeating: "", count: max(0, columnCount - row.count))
        }
        let lines = ([padded[0], delimiter] + padded.dropFirst()).map { "| " + $0.joined(separator: " | ") + " |" }
        return "\n\n" + lines.joined(separator: "\n") + "\n\n"
    }
}
