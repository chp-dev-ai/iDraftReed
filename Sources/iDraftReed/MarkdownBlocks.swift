import Foundation

struct MarkdownBlocks {
    enum TableAction: String, CaseIterable {
        case rowAbove = "Insert Row Above"
        case rowBelow = "Insert Row Below"
        case columnLeft = "Insert Column Left"
        case columnRight = "Insert Column Right"
        case moveRowUp = "Move Row Up"
        case moveRowDown = "Move Row Down"
        case moveColumnLeft = "Move Column Left"
        case moveColumnRight = "Move Column Right"
        case alignLeft = "Align Left"
        case alignCenter = "Align Center"
        case alignRight = "Align Right"
        case deleteRow = "Delete Row"
        case deleteColumn = "Delete Column"
        case copy = "Copy Table"
        case format = "Format Table Source"
        case delete = "Delete Table"
    }

    enum CodeAction: String, CaseIterable {
        case copy = "Copy Code Block Contents"
        case indentBlock = "Adjust Indentation for Code Block"
        case indentSelection = "Adjust Indentation for Selection"
        case delete = "Delete Code Block"
    }

    struct Code {
        let range: NSRange
        let body: NSRange
        let language: String

        func includes(_ selection: NSRange) -> Bool {
            NSLocationInRange(selection.location, body) && NSMaxRange(selection) <= NSMaxRange(body)
        }
    }

    struct Table {
        let range: NSRange
        let rows: [[String]]
        let row: Int
        let column: Int
    }

    let text: NSString
    let selection: NSRange
    let hit: Int

    private var activeRange: NSRange {
        selection.length > 0 ? selection : NSRange(location: hit, length: 0)
    }

    var code: Code? {
        guard text.length <= 1_048_576, hit <= text.length else { return nil }
        var position = 0
        var opening: (start: Int, body: Int, marker: Character, length: Int, language: String)?
        while position < text.length {
            let line = lineAt(position)
            let end = NSMaxRange(line.full)
            if let fence = MarkdownEditingContext.fence(in: text.substring(with: line.contents)) {
                if let current = opening {
                    if fence.canClose && fence.marker == current.marker && fence.length >= current.length {
                        let range = NSRange(location: current.start, length: end - current.start)
                        if contains(range, location: hit, selection: activeRange) {
                            return Code(range: range, body: NSRange(location: current.body, length: position - current.body),
                                        language: current.language)
                        }
                        if current.start > hit { return nil }
                        opening = nil
                    }
                } else if position <= hit {
                    let contents = text.substring(with: line.contents)
                    let language = contents.drop(while: { $0 == " " }).dropFirst(fence.length)
                        .split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                    opening = (position, end, fence.marker, fence.length, language.lowercased())
                } else {
                    return nil
                }
            } else if opening == nil && position > hit {
                return nil
            }
            position = end
        }
        return nil
    }

    var table: Table? {
        guard (0...text.length).contains(hit), text.length <= 1_048_576 else { return nil }
        let hitLine = lineAt(hit)
        guard let hitCells = cells(in: hitLine.contents), isOutsideFence else { return nil }

        var header = hitLine
        while header.full.location > 0 {
            let previous = lineAt(header.full.location - 1)
            guard cells(in: previous.contents) != nil else { break }
            header = previous
        }
        let separatorStart = NSMaxRange(header.full)
        guard separatorStart < text.length else { return nil }
        let separator = lineAt(separatorStart)
        guard let headings = cells(in: header.contents),
              let dividers = cells(in: separator.contents),
              headings.count == dividers.count, dividers.allSatisfy({
                  $0.value.range(of: #"^:?-+:?$"#, options: .regularExpression) != nil
              }) else { return nil }

        var rows = [headings.map(\.value), dividers.map(\.value)]
        var end = NSMaxRange(separator.full)
        var row = hitLine.full.location == header.full.location ? 0 : 1
        while end < text.length {
            let current = lineAt(end)
            guard let parsed = cells(in: current.contents) else { break }
            if current.full.location == hitLine.full.location { row = rows.count }
            let values = parsed.map(\.value)
            rows.append(values + Array(repeating: "", count: max(0, headings.count - values.count)))
            end = NSMaxRange(current.full)
        }
        let range = NSRange(location: header.full.location, length: end - header.full.location)
        let caretAtDocumentEnd = hit == text.length && hit == end && activeRange.length == 0
        guard caretAtDocumentEnd || contains(range, location: hit, selection: activeRange) else { return nil }
        let column = min(headings.count - 1, hitCells.firstIndex(where: { hit <= NSMaxRange($0.range) }) ?? (hitCells.count - 1))
        return Table(range: range, rows: rows, row: row, column: column)
    }

    func insertingTableRow(below table: Table) -> MarkdownEdit {
        let current = lineAt(hit).full
        let row = table.row == 0 ? lineAt(NSMaxRange(current)).full : current
        let offset = NSMaxRange(row)
        return .insertingTableRow(at: offset, afterLineBreak: text.character(at: offset - 1) == 10,
                                 columns: table.rows[0].count)
    }

    func edit(_ action: TableAction, table: Table, selectionColumn: Int? = nil) -> MarkdownEdit? {
        var rows = table.rows
        let width = rows[0].count
        if action == .delete { return replacement(in: table.range, with: "") }
        guard rows.allSatisfy({ $0.count >= width }) else { return nil }
        switch action {
        case .copy: return nil
        case .rowAbove, .rowBelow:
            let index = max(2, table.row + (action == .rowBelow ? 1 : 0))
            rows.insert(Array(repeating: "", count: width), at: index)
        case .columnLeft, .columnRight:
            let index = table.column + (action == .columnRight ? 1 : 0)
            for row in rows.indices {
                rows[row].insert(row == 1 ? "---" : "", at: index)
            }
        case .moveRowUp, .moveRowDown:
            let target = table.row + (action == .moveRowUp ? -1 : 1)
            guard table.row >= 2, target >= 2, target < rows.count else { return nil }
            rows.swapAt(table.row, target)
        case .moveColumnLeft, .moveColumnRight:
            let target = table.column + (action == .moveColumnLeft ? -1 : 1)
            guard (0..<width).contains(target) else { return nil }
            for row in rows.indices { rows[row].swapAt(table.column, target) }
        case .alignLeft, .alignCenter, .alignRight:
            let delimiter = switch action {
            case .alignLeft: ":---"
            case .alignCenter: ":---:"
            default: "---:"
            }
            guard rows[1][table.column] != delimiter else { return nil }
            rows[1][table.column] = delimiter
        case .deleteRow:
            guard table.row >= 2 else { return nil }
            rows.remove(at: table.row)
        case .deleteColumn:
            guard width > 1 else { return nil }
            for row in rows.indices { rows[row].remove(at: table.column) }
        case .delete: return nil
        case .format: break
        }
        return tableReplacement(rows, table: table, selectionColumn: selectionColumn)
    }

    func resize(_ table: Table, rows: Int, columns: Int) -> MarkdownEdit? {
        guard (1...1000).contains(rows), (1...16).contains(columns),
              table.rows.count != rows + 1 || table.rows[0].count != columns else { return nil }
        var resized = table.rows.prefix(rows + 1).enumerated().map { index, row in
            let cells = Array(row.prefix(columns))
            return cells + Array(repeating: index == 1 ? "---" : "", count: columns - cells.count)
        }
        resized += Array(repeating: Array(repeating: "", count: columns), count: rows + 1 - resized.count)
        return tableReplacement(resized, table: table)
    }

    private static func displayWidth(_ text: String) -> Int {
        text.reduce(0) { $0 + ($1.unicodeScalars.contains { $0.value >= 0x2E80 } ? 2 : 1) }
    }

    private func tableReplacement(_ rows: [[String]], table: Table, selectionColumn: Int? = nil) -> MarkdownEdit? {
        let original = text.substring(with: table.range)
        let lineEnding = original.hasSuffix("\n") ? "\n" : ""
        let columns = rows[0].indices.map { column in max(3, rows.map { Self.displayWidth($0[column]) }.max() ?? 3) }
        let outputRows = rows.map { row in
            "| " + row.enumerated().map { index, value in
                let width = Self.displayWidth(value)
                return value + String(repeating: " ", count: columns.indices.contains(index) ? max(0, columns[index] - width) : 0)
            }.joined(separator: " | ") + " |"
        }
        let result = outputRows.joined(separator: "\n") + lineEnding
        guard result != original else { return nil }
        let row = min(table.row, outputRows.count - 1)
        let offset = outputRows.prefix(row).reduce(0) { $0 + $1.utf16.count + 1 }
        let outputCells = MarkdownTableRow(outputRows[row], allowSingleCell: true)?.cells ?? []
        let column = min(selectionColumn ?? table.column, outputCells.count - 1)
        let cellOffset = column >= 0 ? outputCells[column].range.location : 0
        return MarkdownEdit(range: table.range, replacement: result,
                            selection: NSRange(location: table.range.location + offset + cellOffset, length: 0))
    }

    func edit(_ action: CodeAction, code: Code, indentWidth: Int = 4) -> MarkdownEdit? {
        switch action {
        case .copy: return nil
        case .delete: return replacement(in: code.range, with: "")
        case .indentBlock, .indentSelection:
            let target: NSRange
            if action == .indentSelection {
                guard code.includes(selection) else { return nil }
                target = NSIntersectionRange(text.lineRange(for: selection), code.body)
            } else {
                target = code.body
            }
            guard target.length > 0 else { return nil }
            let original = text.substring(with: target)
            let result = CodeIndentation.adjust(in: text, block: code.body, target: target, language: code.language, width: indentWidth)
            guard original != result else { return nil }
            return replacement(in: target, with: result)
        }
    }

    private func replacement(in range: NSRange, with newText: String) -> MarkdownEdit {
        let offset = min(max(0, selection.location - range.location), newText.utf16.count)
        let newPosition = range.location + offset
        let text = newText as NSString
        let safePosition = offset < text.length ? text.rangeOfComposedCharacterSequence(at: offset).location : offset
        return MarkdownEdit(range: range, replacement: newText,
            selection: NSRange(location: min(newPosition, range.location + safePosition), length: 0))
    }

    private func contains(_ range: NSRange, location: Int, selection: NSRange) -> Bool {
        NSLocationInRange(location, range)
            && selection.location >= range.location
            && NSMaxRange(selection) <= NSMaxRange(range)
    }

    private var isOutsideFence: Bool {
        let line = lineAt(hit).contents
        return MarkdownEditingContext.fence(in: text.substring(with: line)) == nil
            && !MarkdownEditingContext.isInFence(prefix: text.substring(to: line.location))
    }

    private func lineAt(_ location: Int) -> (full: NSRange, contents: NSRange) {
        var start = 0, end = 0, contentEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentEnd, for: NSRange(location: location, length: 0))
        return (NSRange(location: start, length: end - start), NSRange(location: start, length: contentEnd - start))
    }

    private func cells(in range: NSRange) -> [(value: String, range: NSRange)]? {
        MarkdownTableRow(text.substring(with: range))?.cells.map {
            (value: $0.value, range: NSRange(location: range.location + $0.range.location, length: $0.range.length))
        }
    }
}
