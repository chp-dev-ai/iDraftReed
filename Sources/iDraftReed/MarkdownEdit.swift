import Foundation

enum MarkdownCommand {
    case heading(Int), paragraph
    case quote, orderedList, unorderedList, taskList
    case bold, italic, underline, inlineCode, strikethrough, highlight, link, clearStyle
    case codeBlock, table, thematicBreak, image(URL, reference: String? = nil), mathBlock, paragraphAbove, paragraphBelow

    var shortcut: String {
        switch self {
        case .bold: "b"
        case .italic: "i"
        case .link: "k"
        default: ""
        }
    }

    var title: String {
        switch self {
        case .heading(let level): L10n.format("Heading %ld", level)
        case .paragraph: L10n.text("Paragraph")
        case .quote: L10n.text("Block Quote")
        case .orderedList: L10n.text("Ordered List")
        case .unorderedList: L10n.text("Unordered List")
        case .taskList: L10n.text("Task List")
        case .bold: L10n.text("Bold")
        case .italic: L10n.text("Italic")
        case .underline: L10n.text("Underline")
        case .inlineCode: L10n.text("Inline Code")
        case .strikethrough: L10n.text("Strikethrough")
        case .highlight: L10n.text("Highlight")
        case .link: L10n.text("Insert Link")
        case .clearStyle: L10n.text("Clear Formatting")
        case .codeBlock: L10n.text("Code Block")
        case .table: L10n.text("Table")
        case .thematicBreak: L10n.text("Horizontal Rule")
        case .image: L10n.text("Image…")
        case .mathBlock: L10n.text("Math Block")
        case .paragraphAbove: L10n.text("Insert Paragraph Above")
        case .paragraphBelow: L10n.text("Insert Paragraph Below")
        }
    }
}

struct MarkdownEdit {
    let range: NSRange
    let replacement: String
    let selection: NSRange

    static func insertingTableRow(at offset: Int, afterLineBreak: Bool, columns: Int) -> MarkdownEdit {
        let prefix = afterLineBreak ? "" : "\n"
        let suffix = afterLineBreak ? "\n" : ""
        return MarkdownEdit(
            range: NSRange(location: offset, length: 0),
            replacement: prefix + MarkdownTableRow.emptyMarkdown(columns: columns) + suffix,
            selection: NSRange(location: offset + prefix.utf16.count + "|  ".utf16.count, length: 0)
        )
    }
}

struct MarkdownEditingContext {
    private let source: NSString
    private let selection: NSRange
    private let line: NSRange
    private let lineText: String
    private let isOutsideCode: Bool
    private let codeBlockLanguage: String
    private let tableColumnCount: Int
    private let allowsBlockInsertion: () -> Bool

    init?(source: String, selection: NSRange, codeBlockLanguage: String = "", tableColumnCount: Int = 2,
          allowsBlockInsertion: @escaping () -> Bool = { true }) {
        let text = source as NSString
        guard selection.location != NSNotFound, NSMaxRange(selection) <= text.length else { return nil }
        self.source = text
        self.selection = selection
        self.codeBlockLanguage = codeBlockLanguage
        self.tableColumnCount = tableColumnCount
        self.allowsBlockInsertion = allowsBlockInsertion

        var start = 0
        var end = 0
        text.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: selection.location, length: 0))
        line = NSRange(location: start, length: end - start)
        guard line.length <= 16_384 else {
            lineText = ""
            isOutsideCode = false
            return
        }
        lineText = text.substring(with: line)
        // Bound the work a menu can do synchronously, including for very large documents.
        isOutsideCode = start <= 1_048_576
            && !Self.isInFence(prefix: text.substring(to: start))
            && Self.fence(in: lineText) == nil
            && !lineText.hasPrefix("    ")
            && !lineText.hasPrefix("\t")
    }

    func edit(for command: MarkdownCommand) -> MarkdownEdit? {
        guard isOutsideCode else { return nil }
        if NSMaxRange(selection) > NSMaxRange(line) {
            return multiLineEdit(for: command)
        }

        switch command {
        case .heading(let level):
            return heading(level)
        case .paragraph:
            if let edit = heading(0) { return edit }
            return setParagraphPrefix("")
        case .quote:
            return setParagraphPrefix("> ")
        case .orderedList:
            return setParagraphPrefix("1. ")
        case .unorderedList:
            return setParagraphPrefix("- ")
        case .taskList:
            return setParagraphPrefix("- [ ] ")
        case .bold:
            return wrapSelection(in: "**")
        case .italic:
            return wrapSelection(in: "*")
        case .underline:
            return wrapSelection(in: "<u>", closing: "</u>")
        case .strikethrough:
            return wrapSelection(in: "~~")
        case .highlight:
            return wrapSelection(in: "==")
        case .clearStyle:
            return clearInlineStyle()
        case .inlineCode:
            let value = source.substring(with: selection)
            let longestRun = value.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
            let delimiter = String(repeating: "`", count: longestRun + 1)
            let padding = value.first == "`" || value.last == "`"
                || (value.first == " " && value.last == " " && !value.allSatisfy { $0 == " " })
            let marker = padding ? delimiter + " " : delimiter
            return wrapSelection(in: marker, closing: padding ? " " + delimiter : delimiter, trimWhitespace: false)
        case .link:
            let value = source.substring(with: selection)
            let label = (value.isEmpty ? L10n.text("link text") : value)
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "]", with: "\\]")
            let prefix = "[\(label)]("
            let url = "https://example.com"
            return MarkdownEdit(
                range: selection,
                replacement: prefix + url + ")",
                selection: NSRange(location: selection.location + (prefix as NSString).length, length: url.count)
            )
        case .codeBlock:
            let opening = "```\(codeBlockLanguage)\n"
            return insertBlock(opening + "\n```", caret: (opening as NSString).length)
        case .table:
            let header = (1...tableColumnCount).map { " \(L10n.format("Column %ld", $0)) |" }.joined()
            let divider = String(repeating: " --- |", count: tableColumnCount)
            let row = MarkdownTableRow.emptyMarkdown(columns: tableColumnCount)
            let prefix = "|\(header)\n|\(divider)\n"
            return insertBlock(prefix + row, caret: prefix.utf16.count + "| ".utf16.count)
        case .thematicBreak:
            return insertBlock("---", caret: 3)
        case .image(let url, let relative):
            let image = url.pathExtension.lowercased() != "pdf"
            let description = L10n.text(image ? "Image description" : "Scanned document")
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/-._~"))
            let destination = relative?.addingPercentEncoding(withAllowedCharacters: allowed) ?? url.absoluteString
            let prefix = image ? "![" : "["
            let replacement = "\(prefix)\(description)](<\(destination)>)"
            return MarkdownEdit(range: selection, replacement: replacement, selection: NSRange(
                location: selection.location + prefix.utf16.count, length: (description as NSString).length
            ))
        case .mathBlock:
            return insertBlock(MarkdownMath.emptyBlock, caret: MarkdownMath.emptyBlockBodyOffset)
        case .paragraphAbove, .paragraphBelow:
            guard allowsBlockInsertion() else { return nil }
            let above = if case .paragraphAbove = command { true } else { false }
            let index = above ? line.location : NSMaxRange(line)
            return MarkdownEdit(range: NSRange(location: index, length: 0), replacement: "\n\n",
                selection: NSRange(location: index + 1, length: 0))
        }
    }

    private func multiLineEdit(for command: MarkdownCommand) -> MarkdownEdit? {
        let span = source.lineRange(for: selection)
        let selectedLines = span
        switch command {
        case .paragraph, .quote, .orderedList, .unorderedList, .taskList, .clearStyle:
            break
        default:
            return nil
        }
        var lines: [NSRange] = []
        var cursor = selectedLines.location
        while cursor < NSMaxRange(selectedLines) {
            let lineRange = source.lineRange(for: NSRange(location: cursor, length: 0))
            var contentEnd = lineRange.location
            source.getLineStart(nil, end: nil, contentsEnd: &contentEnd, for: NSRange(location: cursor, length: 0))
            lines.append(NSRange(location: lineRange.location, length: contentEnd - lineRange.location))
            cursor = NSMaxRange(lineRange)
            if cursor <= lineRange.location { break }
        }
        guard !lines.isEmpty else { return nil }
        let output = NSMutableString(string: source.substring(with: selectedLines))
        var changed = false
        var number = 1
        for (idx, contentRange) in lines.enumerated().reversed() {
            let lineStr = source.substring(with: contentRange)
            let localOffset = contentRange.location - selectedLines.location
            if case .clearStyle = command {
                if let context = MarkdownEditingContext(source: source as String, selection: contentRange),
                   let edit = context.clearInlineStyle() {
                    output.replaceCharacters(in: NSRange(location: edit.range.location - selectedLines.location,
                                                         length: edit.range.length), with: edit.replacement)
                    changed = true
                }
                continue
            }
            if lineStr.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            let prefix: String
            switch command {
            case .paragraph: prefix = ""
            case .quote: prefix = "> "
            case .orderedList:
                prefix = "\(idx + 1). "
                number = idx + 1
            case .unorderedList: prefix = "- "
            case .taskList: prefix = "- [ ] "
            default: prefix = ""
            }
            _ = number
            if let context = MarkdownEditingContext(source: source as String,
                                                    selection: NSRange(location: contentRange.location, length: 0)) {
                let edit: MarkdownEdit?
                if case .paragraph = command {
                    edit = context.heading(0) ?? context.setParagraphPrefix("")
                } else {
                    edit = context.setParagraphPrefix(prefix)
                }
                if let edit {
                    output.replaceCharacters(in: NSRange(location: localOffset, length: edit.range.length), with: edit.replacement)
                    changed = true
                }
            }
        }
        guard changed else { return nil }
        return MarkdownEdit(range: selectedLines, replacement: output as String,
                            selection: NSRange(location: selectedLines.location, length: output.length))
    }

    private func setParagraphPrefix(_ prefix: String) -> MarkdownEdit? {
        guard MarkdownBlocks(text: source, selection: selection, hit: selection.location).table == nil,
              let regex = try? NSRegularExpression(pattern: #"^ {0,3}(?:#{1,6}[ \t]+|>[ \t]?|[0-9]{1,9}[.)][ \t]+|[-+*][ \t]+(?:\[[ xX]\][ \t]+)?)"#)
        else { return nil }
        let match = regex.firstMatch(in: lineText, range: NSRange(location: 0, length: line.length))?.range.length ?? 0
        let previous = source.substring(with: NSRange(location: line.location, length: match))
        guard previous != prefix else { return nil }
        let start = max(line.location + match, selection.location)
        let end = max(start, NSMaxRange(selection))
        return MarkdownEdit(range: NSRange(location: line.location, length: match), replacement: prefix,
            selection: NSRange(location: start + prefix.utf16.count - match, length: end - start))
    }

    private static let inlineStylePatterns = [
        #"(?<![\\*_])(?<mark>\*{1,3}|_{1,3})(?=\S)(.+?)(?<=\S)\k<mark>(?![*_])"#,
        #"(?<![\\`])(?<mark>`+)(?!`).+?(?<!`)\k<mark>(?!`)"#,
        #"(?<![\\~])~~(?=\S).+?(?<=\S)~~(?!~)"#,
        #"(?<![\\~])~([^~\s]+)~(?!~)"#,
        #"(?<![\\\^])\^([^\^\s]+)\^(?!\^)"#,
        #"(?<![\\=])==(?=\S).+?(?<=\S)==(?!=)"#,
        #"(?i)<u>.+?</u>"#,
        #"(?<![!\\])\[(?:\\.|[^\[\]])+\]\((?:\\.|[^()]|\([^()]*\))*\)"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private func clearInlineStyle() -> MarkdownEdit? {
        let matches = Self.inlineStylePatterns.flatMap { expression in
            expression.matches(in: lineText, range: NSRange(location: 0, length: line.length)).map {
                NSRange(location: line.location + $0.range.location, length: $0.range.length)
            }
        }.filter {
            selection.length == 0 ? NSLocationInRange(selection.location, $0) : NSIntersectionRange(selection, $0).length > 0
        }.sorted { $0.location < $1.location }
        var ranges: [NSRange] = []
        for match in matches {
            if let previous = ranges.last, NSIntersectionRange(previous, match).length > 0 {
                ranges[ranges.count - 1] = NSUnionRange(previous, match)
            } else {
                ranges.append(match)
            }
        }
        guard let first = ranges.first, let last = ranges.last else { return nil }
        let affected = NSUnionRange(first, last)
        let original = source.substring(with: affected)
        let output = NSMutableString(string: original)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        for range in ranges.reversed() {
            let markup = source.substring(with: range)
            let unwrapped = markup.first == "`" ? markup : markup.replacingOccurrences(
                of: #"(?i)<u>(.+?)</u>|(?<!\\)==(\S(?:.*?\S)?)==|(?<![\\~])~([^~\s]+)~(?!~)|(?<![\\\^])\^([^\^\s]+)\^(?!\^)"#,
                with: "$1$2$3$4", options: .regularExpression)
            let plain = (try? AttributedString(markdown: unwrapped, options: options))
                .map { String($0.characters) } ?? unwrapped
            output.replaceCharacters(in: NSRange(location: range.location - affected.location, length: range.length), with: plain)
        }
        guard output as String != original else { return nil }
        return MarkdownEdit(range: affected, replacement: output as String,
            selection: NSRange(location: affected.location, length: output.length))
    }

    private func wrapSelection(in opening: String, closing: String? = nil, trimWhitespace: Bool = true) -> MarkdownEdit? {
        var range = selection
        if trimWhitespace && selection.length > 0 {
            let whitespace = CharacterSet(charactersIn: " \t")
            let value = source.substring(with: range)
            let trimmed = value.trimmingCharacters(in: whitespace)
            guard !trimmed.isEmpty else { return nil }
            let trimmedRange = (value as NSString).range(of: trimmed, options: .literal)
            range = NSRange(location: range.location + trimmedRange.location, length: trimmedRange.length)
        }
        let value = source.substring(with: range)
        let finish = closing ?? opening
        let leftLength = opening.utf16.count
        let rightLength = finish.utf16.count
        let end = NSMaxRange(range)
        if range.length > 0, range.location >= leftLength, end + rightLength <= source.length {
            let left = NSRange(location: range.location - leftLength, length: leftLength)
            let right = NSRange(location: end, length: rightLength)
            let nestedEmphasis = opening == "*" && (
                (left.location > 0 && source.character(at: left.location - 1) == 42)
                || (NSMaxRange(right) < source.length && source.character(at: NSMaxRange(right)) == 42)
            )
            if !nestedEmphasis, source.substring(with: left) == opening, source.substring(with: right) == finish {
                return MarkdownEdit(
                    range: NSRange(location: left.location, length: leftLength + range.length + rightLength),
                    replacement: value, selection: NSRange(location: left.location, length: range.length)
                )
            }
        }
        return MarkdownEdit(
            range: range,
            replacement: opening + value + finish,
            selection: NSRange(location: range.location + (opening as NSString).length, length: range.length)
        )
    }

    private func heading(_ level: Int) -> MarkdownEdit? {
        let existing = lineText.range(of: #"^ {0,3}#{1,6}(?:[ \t]+|$)"#, options: .regularExpression)
        if existing == nil {
            guard level > 0, lineText.range(
                of: #"^ {0,3}(?:>|[-+*][ \t]+|[0-9]{1,9}[.)][ \t]+|\||<|\[|[-=*_]{3,}[ \t]*$)"#,
                options: .regularExpression
            ) == nil else { return nil }
            // Setext underlines and table delimiters belong to the preceding line.
            let next = NSMaxRange(line) + 1
            if next < source.length {
                let nextLine = source.lineRange(for: NSRange(location: next, length: 0))
                if source.substring(with: nextLine).range(
                    of: #"^ {0,3}(?:[=-]+[ \t]*(?:\r?\n)?$|\||:?-{3,})"#,
                    options: .regularExpression
                ) != nil { return nil }
            }
        }

        let oldPrefix = existing.map { NSRange($0, in: lineText).length } ?? 0
        let newPrefix = level == 0 ? "" : String(repeating: "#", count: level) + " "
        let previous = source.substring(with: NSRange(location: line.location, length: oldPrefix))
        guard previous != newPrefix else { return nil }
        let start = max(line.location + oldPrefix, selection.location)
        let end = max(start, NSMaxRange(selection))
        return MarkdownEdit(
            range: NSRange(location: line.location, length: oldPrefix),
            replacement: newPrefix,
            selection: NSRange(location: start + newPrefix.count - oldPrefix, length: end - start)
        )
    }

    private func insertBlock(_ block: String, caret: Int) -> MarkdownEdit? {
        guard allowsBlockInsertion() else { return nil }
        if !lineText.allSatisfy({ $0 == " " || $0 == "\t" }) {
            let following = NSMaxRange(source.lineRange(for: line))
            let position = following < source.length ? following : NSMaxRange(line)
            let prefix = position == NSMaxRange(line) ? "\n\n" : "\n"
            return MarkdownEdit(range: NSRange(location: position, length: 0), replacement: prefix + block + "\n\n",
                selection: NSRange(location: position + prefix.utf16.count + caret, length: 0))
        }
        let prefix = line.location == 0 ? "" : "\n"
        let suffix = "\n"
        return MarkdownEdit(
            range: line,
            replacement: prefix + block + suffix,
            selection: NSRange(location: line.location + prefix.count + caret, length: 0)
        )
    }

    private static let listContinuation = try! NSRegularExpression(
        pattern: #"^([ \t]*(?:>\s*)*)([-+*]|[0-9]{1,9}[.)])([ \t]+|$)(?:\[([ xX])\]([ \t]+|$))?"#
    )
    private static let quoteContinuation = try! NSRegularExpression(pattern: #"^([ \t]*(?:>[ \t]*)+)"#)

    static func continueLine(in source: String, at caret: Int) -> MarkdownEdit? {
        let text = source as NSString
        guard (0...text.length).contains(caret) else { return nil }
        var start = 0
        var end = 0
        text.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: caret, length: 0))
        guard caret >= start, caret <= end, start < end, end - start <= 16_384 else { return nil }
        let lineRange = NSRange(location: start, length: end - start)
        let line = text.substring(with: lineRange)
        guard line.range(of: #"^ {0,3}(?:(?:\*[ \t]*){3,}|(?:-[ \t]*){3,}|(?:_[ \t]*){3,})$"#,
                         options: .regularExpression) == nil,
              !line.hasPrefix("    "), !line.hasPrefix("\t") else { return nil }
        let localRange = NSRange(location: 0, length: lineRange.length)
        let raw = line as NSString
        if let match = listContinuation.firstMatch(in: line, range: localRange) {
            let prefix = raw.substring(with: match.range(at: 1))
            if match.range.length == localRange.length {
                return MarkdownEdit(range: lineRange, replacement: prefix,
                                    selection: NSRange(location: start + prefix.utf16.count, length: 0))
            }
            guard caret >= start + match.range.length else { return nil }
            let marker = raw.substring(with: match.range(at: 2))
            let continuedMarker: String
            if let number = Int(marker.dropLast()), let delimiter = marker.last {
                guard number < 999_999_999 else { return nil }
                continuedMarker = "\(number + 1)\(delimiter)"
            } else {
                continuedMarker = marker
            }
            let task = match.range(at: 4).location == NSNotFound ? "" : "[ ] "
            let insertion = "\n" + prefix + continuedMarker + " " + task
            return MarkdownEdit(range: NSRange(location: caret, length: 0), replacement: insertion,
                                selection: NSRange(location: caret + insertion.utf16.count, length: 0))
        }
        guard let quote = quoteContinuation.firstMatch(in: line, range: localRange) else { return nil }
        if quote.range.length == localRange.length {
            return MarkdownEdit(range: lineRange, replacement: "", selection: NSRange(location: start, length: 0))
        }
        guard caret >= start + quote.range.length else { return nil }
        let insertion = "\n" + raw.substring(with: quote.range)
        return MarkdownEdit(range: NSRange(location: caret, length: 0), replacement: insertion,
                            selection: NSRange(location: caret + insertion.utf16.count, length: 0))
    }

    static func indentList(in source: String, at selection: NSRange, indent: Bool) -> MarkdownEdit? {
        let text = source as NSString
        guard selection.location != NSNotFound, NSMaxRange(selection) <= text.length else { return nil }
        var start = 0
        var end = 0
        text.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: selection.location, length: 0))
        guard NSMaxRange(selection) <= end, end - start <= 16_384 else { return nil }
        let lineRange = NSRange(location: start, length: end - start)
        let line = text.substring(with: lineRange)
        guard listContinuation.firstMatch(in: line, range: NSRange(location: 0, length: lineRange.length)) != nil else {
            return nil
        }
        if indent {
            return MarkdownEdit(range: NSRange(location: start, length: 0), replacement: "  ",
                                selection: NSRange(location: selection.location + 2, length: selection.length))
        }
        let spaces = line.prefix(2).prefix { $0 == " " }.count
        guard spaces > 0 else { return nil }
        let removed = NSRange(location: start, length: spaces)
        let newLoc = max(start, selection.location - spaces)
        return MarkdownEdit(range: removed, replacement: "", selection: NSRange(location: newLoc, length: selection.length))
    }

    static func isInFence(prefix: String) -> Bool {
        var open: (marker: Character, length: Int)?
        for line in prefix.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let candidate = fence(in: line) else { continue }
            if let current = open {
                if candidate.marker == current.marker && candidate.length >= current.length && candidate.canClose {
                    open = nil
                }
            } else {
                open = (candidate.marker, candidate.length)
            }
        }
        return open != nil
    }

    static func fence(in line: some StringProtocol) -> (marker: Character, length: Int, canClose: Bool)? {
        let spaces = line.prefix(while: { $0 == " " }).count
        guard spaces <= 3 else { return nil }
        let content = line.dropFirst(spaces)
        guard let marker = content.first, marker == "`" || marker == "~" else { return nil }
        let length = content.prefix(while: { $0 == marker }).count
        guard length >= 3 else { return nil }
        let rest = content.dropFirst(length)
        guard marker != "`" || !rest.contains("`") else { return nil }
        return (marker, length, rest.allSatisfy { $0 == " " || $0 == "\t" })
    }
}
