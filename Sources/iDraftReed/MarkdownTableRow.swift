import Foundation

struct MarkdownTableRow {
    struct Cell: Equatable {
        let range: NSRange
        let value: String
    }

    let cells: [Cell]
    let hasTrailingPipe: Bool

    static func emptyMarkdown(columns: Int) -> String {
        "|" + String(repeating: "  |", count: columns)
    }

    init?(_ raw: String, allowSingleCell: Bool = false) {
        let text = raw as NSString
        guard text.length <= 16_384, !raw.hasPrefix("    "), !raw.hasPrefix("\t") else { return nil }
        var boundaries: [Int] = []
        var previous: UInt16?
        for (index, unit) in raw.utf16.enumerated() {
            if unit == 124 && previous != 92 { boundaries.append(index) }
            previous = unit
        }
        guard allowSingleCell || !boundaries.isEmpty else { return nil }
        let edges = [-1] + boundaries + [text.length]
        var cells: [Cell] = []
        for index in 0..<(edges.count - 1) {
            var lower = edges[index] + 1
            var upper = edges[index + 1]
            while lower < upper && Self.isPadding(text.character(at: lower)) { lower += 1 }
            while upper > lower && Self.isPadding(text.character(at: upper - 1)) { upper -= 1 }
            let range = NSRange(location: lower, length: upper - lower)
            cells.append(Cell(range: range, value: text.substring(with: range)))
        }
        let leadingPipe = boundaries.first.map { text.substring(to: $0).trimmingCharacters(in: .whitespaces).isEmpty } ?? false
        let trailingPipe = boundaries.last.map { text.substring(from: $0 + 1).trimmingCharacters(in: .whitespaces).isEmpty } ?? false
        if leadingPipe { cells.removeFirst() }
        if trailingPipe { cells.removeLast() }
        guard !cells.isEmpty else { return nil }
        self.cells = cells
        self.hasTrailingPipe = trailingPipe
    }

    static func escapeByteOffsets(in raw: String) -> [[Int]] {
        guard raw.contains(#"\|"#), let row = MarkdownTableRow(raw, allowSingleCell: true) else { return [] }
        return row.cells.map { cell in
            guard cell.value.contains(#"\|"#), let range = Range(cell.range, in: raw) else { return [] }
            let start = raw.utf8.distance(from: raw.utf8.startIndex, to: range.lowerBound)
            var offsets: [Int] = []
            var previous: UInt8?
            for (index, byte) in raw[range].utf8.enumerated() {
                if byte == 124 && previous == 92 { offsets.append(start + index - 1) }
                previous = byte
            }
            return offsets
        }
    }

    private static func isPadding(_ unit: unichar) -> Bool { unit == 32 || unit == 9 }
}
