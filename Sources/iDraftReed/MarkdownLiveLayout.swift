import AppKit

struct MarkdownLiveLayout {
    enum Role: Equatable {
        case body, heading(Int), quote, list, ordered, code, fence, setext, linkDefinition, htmlComment, htmlAnchor, table(Bool), tableDivider, rule
    }

    struct Inline: Equatable {
        var range: NSRange
        var intent: InlinePresentationIntent
        var link: URL?
        var image: URL?
    }

    enum CodePart: Equatable {
        case opening(language: NSRange?)
        case body
        case closing
    }

    struct TableColumn: Hashable {
        enum Alignment: Hashable { case left, center, right }
        var units: Int
        let alignment: Alignment
    }

    struct TableLine: Equatable {
        let columns: [TableColumn]
        let cells: [MarkdownTableRow.Cell]
        var hasLineBreaks = false
    }

    enum Alert: String {
        case note = "NOTE", tip = "TIP", important = "IMPORTANT", warning = "WARNING", caution = "CAUTION"

        var title: String {
            switch self {
            case .note: L10n.text("Note")
            case .tip: L10n.text("Tip")
            case .important: L10n.text("Important")
            case .warning: L10n.text("Warning")
            case .caution: L10n.text("Caution")
            }
        }
    }

    struct Diagram: Equatable {
        let range: NSRange
        let source: String?
        var opening: Int { range.location }
    }

    struct Line: Equatable {
        let range: NSRange
        let raw: String
        let contentLength: Int
        var role: Role = .body
        var isQuoted = false
        var hasParsedContent = false
        var inline: [Inline] = []
        var recoveredEmphasisMarkers: [NSRange]?
        var codePart: CodePart?
        var codeLineNumber: Int?
        var inferredCodeLanguage: String?
        var diagram: Diagram?
        var mathBlock: MarkdownMath.Block?
        var table: TableLine?
        var alertHeading: Alert?
        var codeTokens: [CodeHighlight.Token] = []

        func hasSameProjection(as other: Line) -> Bool {
            // Math and diagrams carry absolute editing/interaction ranges.
            guard range == other.range || (diagram == nil && other.diagram == nil &&
                  mathBlock == nil && other.mathBlock == nil) else { return false }
            return contentLength == other.contentLength && role == other.role &&
                isQuoted == other.isQuoted && hasParsedContent == other.hasParsedContent && inline == other.inline &&
                recoveredEmphasisMarkers == other.recoveredEmphasisMarkers &&
                codePart == other.codePart && codeLineNumber == other.codeLineNumber &&
                inferredCodeLanguage == other.inferredCodeLanguage &&
                diagram == other.diagram && mathBlock == other.mathBlock &&
                table == other.table && alertHeading == other.alertHeading && codeTokens == other.codeTokens
        }
    }

    static let maximumLength = 512 * 1024
    let length: Int
    let lineStartsByEnd: [Int: Int]
    let headings: [DocumentHeadings.Heading]
    let lines: [Int: Line]
    let hasDiagrams: Bool
    let blockDecorationOffsets: [Int]
    let hasLinkMarkup: Bool
    let hasBareLinkCandidates: Bool
    let maximumTableUnits: Int
    var hasTables: Bool { maximumTableUnits > 0 }

    init(_ input: String, documentLanguage: String? = nil) {
        // The synchronous callers opt out of cancellation.
        self = try! Self(input, documentLanguage: documentLanguage, cancelled: { false })
    }

    init(_ input: String, documentLanguage: String? = nil, cancelled: () -> Bool) throws {
        func checkCancellation() throws {
            if cancelled() { throw CancellationError() }
        }
        try checkCancellation()
        length = input.utf16.count
        guard length <= Self.maximumLength else {
            lineStartsByEnd = [:]
            headings = []
            lines = [:]
            hasDiagrams = false
            blockDecorationOffsets = []
            hasLinkMarkup = false
            hasBareLinkCandidates = false
            maximumTableUnits = 0
            return
        }
        var source = input
        // Foundation source positions use UTF-8 indices. A Cocoa-backed string can make
        // converting each offset traverse the preceding text again.
        source.makeContiguousUTF8()
        let text = source as NSString
        var rows: [Line] = []
        var position = 0
        while position < text.length {
            if rows.count.isMultiple(of: 64) { try checkCancellation() }
            var end = 0, contentEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: position, length: 0))
            guard end > position else { break }
            let range = NSRange(location: position, length: end - position)
            rows.append(Line(range: range, raw: text.substring(with: range), contentLength: contentEnd - position))
            position = end
        }

        if let documentLanguage, CodeHighlight.supports(documentLanguage) {
            for index in rows.indices {
                rows[index].role = .code
                rows[index].codePart = .body
                rows[index].codeLineNumber = index + 1
            }
            let highlightLength = min(text.length, CodeHighlight.documentBudget)
            if highlightLength > 0 {
                let tokens = CodeHighlight.tokens(in: source, range: NSRange(location: 0, length: highlightLength),
                                                  language: documentLanguage, limit: 8_192, enforcesBlockLimit: false)
                var row = 0
                for token in tokens {
                    while row < rows.count, NSMaxRange(rows[row].range) <= token.range.location { row += 1 }
                    var index = row
                    while index < rows.count, rows[index].range.location < NSMaxRange(token.range) {
                        let line = rows[index]
                        let body = NSRange(location: line.range.location, length: line.contentLength)
                        let overlap = NSIntersectionRange(body, token.range)
                        if overlap.length > 0 {
                            let local = NSRange(location: overlap.location - body.location, length: overlap.length)
                            rows[index].codeTokens.append(.init(range: local, kind: token.kind))
                        }
                        index += 1
                    }
                }
            }
            headings = []
            hasDiagrams = false
            blockDecorationOffsets = rows.map(\.range.location)
            hasLinkMarkup = false
            hasBareLinkCandidates = false
            maximumTableUnits = 0
            lines = Dictionary(uniqueKeysWithValues: rows.map { ($0.range.location, $0) })
            lineStartsByEnd = Dictionary(uniqueKeysWithValues: rows.map { (NSMaxRange($0.range), $0.range.location) })
            return
        }

        try checkCancellation()
        let options = AttributedString.MarkdownParsingOptions(appliesSourcePositionAttributes: true)
        if var attributed = try? AttributedString(markdown: source, options: options) {
            try checkCancellation()
            var originalLineNumbers: [Int]?
            if source.contains("|"),
               let repair = try Self.repairTableSourcePositions(attributed, source: source, rows: rows,
                                                                options: options, checkCancellation: checkCancellation) {
                attributed = repair.parsed
                originalLineNumbers = repair.originalLineNumbers
            }
            func sourcePosition(_ position: AttributedString.MarkdownSourcePosition) -> AttributedString.MarkdownSourcePosition {
                guard let originalLineNumbers,
                      originalLineNumbers.indices.contains(position.startLine),
                      originalLineNumbers.indices.contains(position.endLine) else { return position }
                return .init(startLine: originalLineNumbers[position.startLine], startColumn: position.startColumn,
                             endLine: originalLineNumbers[position.endLine], endColumn: position.endColumn)
            }
            headings = DocumentHeadings.read(source, parsed: attributed, sourcePosition: sourcePosition)
            var misplacedEmphasisLines: Set<Int> = []
            var tablePipeOffsets: [Int: [[Int]]] = [:]
            for (index, run) in attributed.runs.enumerated() {
                if index.isMultiple(of: 64) { try checkCancellation() }
                guard let parsedPosition = run.markdownSourcePosition else { continue }
                let origin = sourcePosition(parsedPosition)
                let first = max(0, origin.startLine - 1)
                let last = min(rows.count - 1, origin.endLine - 1)
                guard first <= last else { continue }
                let (role, isQuoted) = Self.role(for: run.presentationIntent)
                let style = run.inlinePresentationIntent ?? []
                let linked = run.link
                let image = run.imageURL
                let range: NSRange?
                if style.isEmpty && linked == nil && image == nil {
                    range = nil
                } else {
                    var inlinePosition = origin
                    if first == last, case .table = role,
                       let cell = run.presentationIntent?.components.first,
                       case .tableCell(let column) = cell.kind {
                        if tablePipeOffsets[first] == nil {
                            tablePipeOffsets[first] = MarkdownTableRow.escapeByteOffsets(in: rows[first].raw)
                        }
                        if let offsets = tablePipeOffsets[first], offsets.indices.contains(column), !offsets[column].isEmpty {
                            inlinePosition = Self.restoreTableEscapeColumns(origin, offsets: offsets[column])
                        }
                    }
                    let mapped = Range(inlinePosition, in: source)
                    if first == last, role == .list || role == .ordered,
                       !style.intersection(Self.emphasis).isEmpty,
                       mapped.map({ source[$0] != String(attributed[run.range].characters) }) ?? true {
                        misplacedEmphasisLines.insert(first)
                    }
                    guard let sourceRange = mapped else { continue }
                    range = NSRange(sourceRange, in: source)
                }
                for index in first...last {
                    rows[index].hasParsedContent = true
                    if role != .body { rows[index].role = role }
                    if isQuoted { rows[index].isQuoted = true }
                    guard let range else { continue }
                    let absolute = NSRange(location: rows[index].range.location, length: rows[index].contentLength)
                    let overlap = NSIntersectionRange(range, absolute)
                    if overlap.length > 0 {
                        rows[index].inline.append(Inline(
                            range: NSRange(location: overlap.location - absolute.location, length: overlap.length),
                            intent: style, link: linked, image: image
                        ))
                    }
                }
            }
            for index in misplacedEmphasisLines {
                Self.recoverEmphasis(in: &rows[index])
            }
        }
        else { headings = [] }
        try checkCancellation()
        Self.markBlockBoundaries(&rows, source: source)
        try checkCancellation()
        if source.contains("$") || source.contains("\\[") || source.localizedCaseInsensitiveContains("math") {
            MarkdownMath.markBlocks(in: &rows, source: text)
        }
        hasDiagrams = rows.contains { $0.diagram != nil }
        blockDecorationOffsets = rows.compactMap {
            $0.codePart != nil || $0.role == .rule || $0.isQuoted || $0.role == .quote ? $0.range.location : nil
        }
        hasLinkMarkup = rows.contains { $0.inline.contains { $0.link != nil } }
        hasBareLinkCandidates = MarkdownInlineSyntax.mayContainBareLink(source)
        try checkCancellation()
        maximumTableUnits = Self.prepareTables(in: &rows)
        try checkCancellation()
        Self.prepareAlerts(in: &rows)
        lines = Dictionary(uniqueKeysWithValues: rows.map { ($0.range.location, $0) })
        lineStartsByEnd = Dictionary(uniqueKeysWithValues: rows.map { (NSMaxRange($0.range), $0.range.location) })
    }

    private static func restoreTableEscapeColumns(_ position: AttributedString.MarkdownSourcePosition,
                                                  offsets: [Int]) -> AttributedString.MarkdownSourcePosition {
        // Foundation's inline columns are counted after stripping the escape before each pipe in the cell.
        var start = position.startColumn - 1
        var end = position.endColumn - 1
        for offset in offsets {
            // Include the escape itself when the range starts on the pipe.
            if offset < start { start += 1 }
            if offset <= end { end += 1 }
        }
        return .init(startLine: position.startLine, startColumn: start + 1,
                     endLine: position.endLine, endColumn: end + 1)
    }

    private static func repairTableSourcePositions(
        _ parsed: AttributedString, source: String, rows: [Line], options: AttributedString.MarkdownParsingOptions,
        checkCancellation: () throws -> Void
    ) rethrows -> (parsed: AttributedString, originalLineNumbers: [Int])? {
        let text = source as NSString
        var tableStarts: Set<Int> = []
        for (index, run) in parsed.runs.enumerated() {
            if index.isMultiple(of: 64) { try checkCancellation() }
            guard let position = run.markdownSourcePosition, position.startLine > 0,
                  rows.indices.contains(position.startLine - 1) else { continue }
            let reportedLine = rows[position.startLine - 1]
            // Foundation can report a table header at the preceding paragraph's line with a cumulative byte column.
            let column = position.startColumn - 1
            guard column >= reportedLine.contentLength, role(for: run.presentationIntent).0 == .table(true),
                  column >= reportedLine.raw.utf8.count,
                  let lineStart = Range(NSRange(location: reportedLine.range.location, length: 0), in: source)?.lowerBound,
                  let byteIndex = source.utf8.index(lineStart, offsetBy: column, limitedBy: source.utf8.endIndex),
                  byteIndex < source.utf8.endIndex, let cell = String.Index(byteIndex, within: source) else { continue }
            let header = text.lineRange(for: NSRange(location: cell.utf16Offset(in: source), length: 0))
            guard header.location > reportedLine.range.location, NSMaxRange(header) < text.length,
                  !tableStarts.contains(header.location) else { continue }
            let delimiter = text.lineRange(for: NSRange(location: NSMaxRange(header), length: 0))
            let headerText = text.substring(with: header).trimmingCharacters(in: .newlines)
            let delimiterText = text.substring(with: delimiter).trimmingCharacters(in: .newlines)
            guard let headerRow = MarkdownTableRow(headerText, allowSingleCell: true),
                  let delimiterRow = MarkdownTableRow(delimiterText, allowSingleCell: true),
                  headerRow.cells.count == delimiterRow.cells.count,
                  delimiterRow.cells.allSatisfy({
                      $0.value.range(of: #"^:?-+:?$"#, options: .regularExpression) != nil
                  }) else { continue }
            tableStarts.insert(header.location)
        }
        guard !tableStarts.isEmpty else { return nil }
        var parseSource = ""
        parseSource.reserveCapacity(source.utf8.count + tableStarts.count)
        var originalLineNumbers = [0]
        originalLineNumbers.reserveCapacity(rows.count + tableStarts.count + 1)
        for (index, line) in rows.enumerated() {
            if index.isMultiple(of: 64) { try checkCancellation() }
            if tableStarts.contains(line.range.location) {
                parseSource.append("\n")
                originalLineNumbers.append(0)
            }
            parseSource.append(line.raw)
            originalLineNumbers.append(index + 1)
        }
        try checkCancellation()
        guard let repaired = try? AttributedString(markdown: parseSource, options: options) else { return nil }
        return (repaired, originalLineNumbers)
    }

    func blockDecorationRange(in viewport: Range<Int>) -> ClosedRange<Int>? {
        func firstIndex(atOrAfter offset: Int) -> Int {
            var start = 0
            var end = blockDecorationOffsets.count
            while start < end {
                let middle = start + (end - start) / 2
                if blockDecorationOffsets[middle] < offset { start = middle + 1 }
                else { end = middle }
            }
            return start
        }
        let first = firstIndex(atOrAfter: viewport.lowerBound)
        let end = firstIndex(atOrAfter: viewport.upperBound)
        guard first < end else { return nil }
        return blockDecorationOffsets[first]...blockDecorationOffsets[end - 1]
    }

    private static let emphasis: InlinePresentationIntent = [.emphasized, .stronglyEmphasized]

    private static func recoverEmphasis(in line: inout Line) {
        // Foundation can offset a lazy list continuation as though its indentation were present.
        let body = (line.raw as NSString).substring(to: line.contentLength)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                               appliesSourcePositionAttributes: true)
        guard let parsed = try? AttributedString(markdown: body, options: options) else { return }
        let source = body as NSString
        var cursor = 0
        var runs: [Inline] = []
        var markers: [NSRange] = []

        func collectMarkers(upTo end: Int) -> Bool {
            guard end >= cursor else { return false }
            guard end > cursor else { return true }
            let gap = NSRange(location: cursor, length: end - cursor)
            guard source.substring(with: gap).utf8.allSatisfy({ $0 == 42 || $0 == 95 }) else { return false }
            markers.append(gap)
            return true
        }

        for run in parsed.runs {
            let style = run.inlinePresentationIntent ?? []
            guard style.isSubset(of: emphasis), run.link == nil, run.imageURL == nil,
                  let position = run.markdownSourcePosition, let range = Range(position, in: body),
                  body[range] == String(parsed[run.range].characters) else { return }
            let local = NSRange(range, in: body)
            guard collectMarkers(upTo: local.location) else { return }
            if !style.isEmpty {
                runs.append(Inline(range: local, intent: style, link: nil, image: nil))
            }
            cursor = NSMaxRange(local)
        }
        guard !runs.isEmpty, collectMarkers(upTo: source.length) else { return }
        line.inline = runs
        line.recoveredEmphasisMarkers = markers
    }

    enum TableNavigation {
        case move(Int)
        case edit(MarkdownEdit)
        case stay
    }

    func tableRows(containing line: Line) -> [Line] {
        var header = line
        while header.role != .table(true) {
            guard let start = lineStartsByEnd[header.range.location], let previous = lines[start],
                  previous.table != nil else { return [] }
            header = previous
        }
        guard let divider = lines[NSMaxRange(header.range)], divider.role == .tableDivider else { return [] }
        var rows = [header, divider]
        var offset = NSMaxRange(divider.range)
        while let row = lines[offset], row.role == .table(false), row.table != nil {
            rows.append(row)
            offset = NSMaxRange(row.range)
        }
        return rows
    }

    func tableBlock(at lineStart: Int, offset: Int, in source: NSString, column: Int? = nil) -> MarkdownBlocks.Table? {
        guard let line = lines[lineStart], let table = line.table else { return nil }
        let rows = tableRows(containing: line)
        guard let first = rows.first, let last = rows.last,
              let index = rows.firstIndex(where: { $0.range.location == lineStart }) else { return nil }
        // AppKit can notify selection observers during undo before publishing the text change.
        guard NSMaxRange(last.range) <= source.length, rows.allSatisfy({
            source.substring(with: $0.range).utf16.elementsEqual($0.raw.utf16)
        }) else { return nil }
        let count = table.columns.count
        let values = rows.compactMap { row in
            Self.tableRow(row)?.cells.map(\.value)
        }.map { $0 + Array(repeating: "", count: max(0, count - $0.count)) }
        guard values.count == rows.count else { return nil }
        let local = offset - lineStart
        let selectedColumn = table.cells.firstIndex { local <= NSMaxRange($0.range) } ?? max(0, table.cells.count - 1)
        let range = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        return MarkdownBlocks.Table(range: range, rows: values, row: index == 1 ? 0 : index,
                                    column: column ?? selectedColumn)
    }

    func tableNavigation(from offset: Int, lineStart: Int, forward: Bool) -> TableNavigation? {
        guard let line = lines[lineStart], let table = line.table else { return nil }
        let step = forward ? 1 : -1
        if !table.cells.isEmpty {
            let local = offset - lineStart
            let column = table.cells.firstIndex { local <= NSMaxRange($0.range) } ?? table.cells.count - 1
            let target = column + step
            if let movement = tableNavigation(to: target, in: line) {
                return movement
            }
        }
        func adjacent(to row: Line) -> Line? {
            if forward { return lines[NSMaxRange(row.range)] }
            return lineStartsByEnd[row.range.location].flatMap { lines[$0] }
        }
        var target = adjacent(to: line)
        if let divider = target, divider.role == .tableDivider {
            target = adjacent(to: divider)
        }
        if let target, let columns = target.table?.columns,
           let movement = tableNavigation(to: forward ? 0 : columns.count - 1, in: target) {
            return movement
        }
        guard forward else { return .stay }
        return insertingTableRow(below: lineStart).map { .edit($0) }
    }

    private func tableNavigation(to column: Int, in line: Line) -> TableNavigation? {
        guard let table = line.table, table.columns.indices.contains(column), !table.cells.isEmpty else { return nil }
        if table.cells.indices.contains(column) {
            return .move(line.range.location + table.cells[column].range.location)
        }
        guard let row = Self.tableRow(line) else { return nil }
        // GFM omits trailing empty cells from the source. Add only enough to edit the target.
        let end = line.range.location + line.contentLength
        let separator = row.hasTrailingPipe ? "" : " |"
        let emptyCells = String(repeating: "  |", count: column - table.cells.count + 1)
        let text = separator + emptyCells
        return .edit(MarkdownEdit(range: NSRange(location: end, length: 0), replacement: text,
                                  selection: NSRange(location: end + text.utf16.count - 1, length: 0)))
    }

    func insertingTableRow(below lineStart: Int) -> MarkdownEdit? {
        guard let line = lines[lineStart], let table = line.table else { return nil }
        let row: Line
        if line.role == .table(true), let divider = lines[NSMaxRange(line.range)], divider.role == .tableDivider {
            row = divider
        } else {
            row = line
        }
        return .insertingTableRow(at: NSMaxRange(row.range), afterLineBreak: row.raw.utf16.last == 10,
                                  columns: table.columns.count)
    }

    func deletingEmptyTableRow(at offset: Int, lineStart: Int) -> MarkdownEdit? {
        guard let line = lines[lineStart], line.role == .table(false),
              let first = line.table?.cells.first, lineStart + first.range.location == offset,
              let row = Self.tableRow(line), row.cells.allSatisfy({ $0.value.isEmpty }) else { return nil }
        let previous = lineStartsByEnd[lineStart].flatMap { lines[$0] }
        let next = lines[NSMaxRange(line.range)]
        let target: Line?
        if previous?.role == .table(false) {
            target = previous
        } else if next?.role == .table(false) {
            target = next
        } else {
            target = tableRows(containing: line).first
        }
        let caret = target.flatMap { target in
            target.table?.cells.first.map { first in
                let shift = target.range.location > lineStart ? line.range.length : 0
                return target.range.location + first.range.location - shift
            }
        } ?? lineStart
        return MarkdownEdit(range: line.range, replacement: "", selection: NSRange(location: caret, length: 0))
    }

    func changedParagraphs(from previous: MarkdownLiveLayout) -> [NSRange] {
        // Match the unchanged suffix by its distance from the end of the document.
        let delta = length - previous.length
        var suffix = length
        while suffix > 0, let start = lineStartsByEnd[suffix], let line = lines[start],
              let old = previous.lines[start - delta], line.hasSameProjection(as: old),
              line.raw.utf16.elementsEqual(old.raw.utf16) {
            suffix = start
        }
        let changed = lines.values.compactMap { line -> NSRange? in
            guard line.range.location < suffix else { return nil }
            if let old = previous.lines[line.range.location], line == old,
               line.raw.utf16.elementsEqual(old.raw.utf16) { return nil }
            return line.range
        }
        return Self.mergedParagraphRanges(changed)
    }

    static func mergedParagraphRanges(_ ranges: [NSRange]) -> [NSRange] {
        var merged: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            if let last = merged.last, range.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private static func role(for intent: PresentationIntent?) -> (Role, Bool) {
        let components = intent?.components ?? []
        let isQuoted = components.contains {
            if case .blockQuote = $0.kind { return true }
            return false
        }
        for component in components {
            switch component.kind {
            case .header(let level): return (.heading(level), isQuoted)
            case .blockQuote: return (.quote, true)
            case .unorderedList: return (.list, isQuoted)
            case .orderedList: return (.ordered, isQuoted)
            case .codeBlock: return (.code, isQuoted)
            case .tableHeaderRow: return (.table(true), isQuoted)
            case .tableRow, .table: return (.table(false), isQuoted)
            default: continue
            }
        }
        return (.body, isQuoted)
    }

    private static func prepareAlerts(in rows: inout [Line]) {
        guard rows.count > 1 else { return }
        for index in 0..<(rows.count - 1) where rows[index].role == .quote && rows[index + 1].role == .quote {
            guard index == 0 || rows[index - 1].role != .quote else { continue }
            let full = rows[index].raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard full.hasPrefix(">"), !full.hasPrefix(">>") else { continue }
            let label = full.dropFirst().trimmingCharacters(in: .whitespaces)
            guard label.hasPrefix("[!"), label.hasSuffix("]"),
                  let alert = Alert(rawValue: String(label.dropFirst(2).dropLast()).uppercased()) else { continue }
            rows[index].alertHeading = alert
        }
    }

    private static func prepareTables(in rows: inout [Line]) -> Int {
        var maximumWidth = 0
        var index = 0
        while index + 1 < rows.count {
            guard rows[index].role == .table(true), rows[index + 1].role == .tableDivider,
                  let header = tableRow(rows[index]), let divider = tableRow(rows[index + 1]),
                  header.cells.count == divider.cells.count, header.cells.count <= 16 else {
                index += 1
                continue
            }
            var columns = divider.cells.map { cell -> TableColumn in
                let left = cell.value.hasPrefix(":")
                let right = cell.value.hasSuffix(":")
                return TableColumn(units: 4, alignment: right ? (left ? .center : .right) : .left)
            }
            var group = [(index: index, cells: header.cells)]
            var next = index + 2
            while next < rows.count {
                if rows[next].role == .table(false) {
                    if let row = tableRow(rows[next]) { group.append((next, row.cells)) }
                } else {
                    // A row with only empty cells has no Foundation text run to supply its table role.
                    let source = (rows[next].raw as NSString).substring(to: rows[next].contentLength)
                    guard rows[next].role == .body, let row = MarkdownTableRow(source),
                          row.cells.allSatisfy({ $0.range.length == 0 }) else { break }
                    rows[next].role = .table(false)
                    group.append((next, row.cells))
                }
                next += 1
            }
            var hasLineBreaks = false
            for row in group {
                for (column, cell) in row.cells.prefix(columns.count).enumerated() {
                    let parts = cell.value.range(of: "<br", options: .caseInsensitive) != nil
                        ? cell.value.replacingOccurrences(of: #"(?i)<br[ \t]*/?>"#, with: "\n", options: .regularExpression)
                            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                        : [cell.value]
                    if parts.count > 1 { hasLineBreaks = true }
                    for part in parts {
                        let units = part.prefix(100).reduce(0) {
                            $0 + ($1.unicodeScalars.contains { $0.value >= 0x2E80 } ? 2 : 1)
                        }
                        columns[column].units = max(columns[column].units, units)
                    }
                }
            }
            maximumWidth = max(maximumWidth, MarkdownTableGeometry.widthUnits(for: columns))
            rows[index + 1].table = TableLine(columns: columns, cells: [], hasLineBreaks: hasLineBreaks)
            for row in group {
                rows[row.index].table = TableLine(columns: columns, cells: Array(row.cells.prefix(columns.count)),
                                                  hasLineBreaks: hasLineBreaks)
            }
            index = next
        }
        return maximumWidth
    }

    private static func tableRow(_ line: Line) -> MarkdownTableRow? {
        MarkdownTableRow((line.raw as NSString).substring(to: line.contentLength), allowSingleCell: true)
    }

    private static func markBlockBoundaries(_ lines: inout [Line], source: String) {
        typealias Fence = (marker: Character, length: Int, row: Int, language: String)
        var opening: Fence?
        var inHTMLComment = false
        var budget = CodeHighlight.documentBudget
        var tokenBudget = 8_192
        var detectionBudget = CodeLanguageDetector.documentBudget
        let sourceText = source as NSString

        func highlight(from fence: Fence, to end: Int) {
            guard fence.row + 1 < end else { return }
            let start = lines[fence.row + 1].range.location
            let length = NSMaxRange(lines[end - 1].range) - start
            let language: String
            if fence.language.isEmpty {
                let count = min(length, CodeLanguageDetector.sampleLimit)
                guard count <= detectionBudget else { return }
                detectionBudget -= count
                let sample = sourceText.substring(with: NSRange(location: start, length: count))
                guard let inferred = CodeLanguageDetector.language(for: sample, complete: count == length) else { return }
                lines[fence.row].inferredCodeLanguage = inferred
                language = inferred
            } else {
                language = fence.language
            }
            guard tokenBudget > 0, length <= budget, length <= CodeHighlight.blockLimit,
                  CodeHighlight.supports(language) else { return }
            budget -= length
            let tokens = CodeHighlight.tokens(in: source, range: NSRange(location: start, length: length),
                                              language: language, limit: tokenBudget)
            tokenBudget -= tokens.count
            var row = fence.row + 1
            for token in tokens {
                while row < end, NSMaxRange(lines[row].range) <= token.range.location { row += 1 }
                var index = row
                while index < end, lines[index].range.location < NSMaxRange(token.range) {
                    let line = lines[index]
                    let body = NSRange(location: line.range.location, length: line.contentLength)
                    let overlap = NSIntersectionRange(body, token.range)
                    if overlap.length > 0 {
                        let local = NSRange(location: overlap.location - body.location, length: overlap.length)
                        lines[index].codeTokens.append(.init(range: local, kind: token.kind))
                    }
                    index += 1
                }
            }
        }

        for index in lines.indices {
            let text = (lines[index].raw as NSString).substring(to: lines[index].contentLength)
            if let candidate = MarkdownEditingContext.fence(in: text) {
                if let current = opening {
                    if candidate.marker == current.marker, candidate.length >= current.length, candidate.canClose {
                        lines[index].role = .fence
                        lines[index].codePart = .closing
                        if current.language.lowercased() == "mermaid" {
                            let opening = lines[current.row].range.location
                            let range = NSRange(location: opening, length: NSMaxRange(lines[index].range) - opening)
                            let start = NSMaxRange(lines[current.row].range)
                            let length = lines[index].range.location - start
                            let content = (1...MermaidPreview.maximumLength).contains(length)
                                ? (source as NSString).substring(with: NSRange(location: start, length: length)) : nil
                            let diagram = Diagram(range: range, source: content)
                            for row in current.row...index { lines[row].diagram = diagram }
                        } else {
                            highlight(from: current, to: index)
                        }
                        opening = nil
                        continue
                    }
                } else {
                    let markerEnd = text.prefix { $0 == " " }.count + candidate.length
                    let tail = text.dropFirst(markerEnd)
                    let start = markerEnd + tail.prefix(while: { $0 == " " || $0 == "\t" }).count
                    let name = tail.drop(while: { $0 == " " || $0 == "\t" }).prefix(while: { !$0.isWhitespace })
                    lines[index].role = .fence
                    lines[index].codePart = .opening(language: name.isEmpty ? nil :
                        NSRange(location: start, length: name.utf16.count))
                    opening = (candidate.marker, candidate.length, index, String(name))
                    continue
                }
            }
            if let opening {
                lines[index].codeLineNumber = index - opening.row
                lines[index].role = .code
                lines[index].codePart = .body
            } else if inHTMLComment, lines[index].role == .body {
                lines[index].role = .htmlComment
                if text.contains("-->") { inHTMLComment = false }
            } else if lines[index].role == .body,
                      text.trimmingCharacters(in: .whitespaces).hasPrefix("<!--") {
                lines[index].role = .htmlComment
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                if !trimmed.dropFirst(4).contains("-->") {
                    inHTMLComment = true
                }
            } else if lines[index].role == .body,
                      text.range(of: #"^ {0,3}<a[ \t]+(?:id|name)[ \t]*=[ \t]*["'][^"']+["'][ \t]*(?:>[ \t]*</a>|/>)[ \t]*$"#,
                                 options: [.regularExpression, .caseInsensitive]) != nil {
                lines[index].role = .htmlAnchor
            } else if !lines[index].hasParsedContent,
                      MarkdownInlineSyntax.definitionWithDestination(text) {
                lines[index].role = .linkDefinition
            } else if index > 0, lines[index - 1].role == .table(true),
                      text.range(of: #"^[ \t|:-]+$"#, options: .regularExpression) != nil, text.contains("-") {
                lines[index].role = .tableDivider
            } else if index > 0, case .heading = lines[index - 1].role,
                      text.range(of: #"^ {0,3}(?:=+|-+)[ \t]*$"#, options: .regularExpression) != nil,
                      !lines[index - 1].raw.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                lines[index].role = .setext
            } else if lines[index].role == .body,
                      text.range(of: #"^ {0,3}(?:(?:\*\s*){3,}|(?:-\s*){3,}|(?:_\s*){3,})$"#, options: .regularExpression) != nil {
                lines[index].role = .rule
            }
        }
        if let opening { highlight(from: opening, to: lines.count) }
    }
}
