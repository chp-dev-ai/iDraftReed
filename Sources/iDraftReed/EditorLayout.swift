import AppKit
import CoreText

extension MarkdownLiveLayout {
    /// Plain edits inside an existing word cannot introduce a block marker.
    /// Reparse structural edits and any ambiguous cross-line dependencies.
    init?(editing old: Self, source: NSString, range: NSRange, replacement: String) {
        let delta = replacement.utf16.count - range.length
        guard source.length <= Self.maximumLength, !old.lines.isEmpty, !replacement.contains(where: { $0.isNewline }),
              range.location > 0, range.location < source.length else { return nil }
        let start = source.lineRange(for: NSRange(location: range.location, length: 0)).location
        guard let line = old.lines[start], line.role == .body, line.inline.isEmpty,
              line.mathBlock == nil, line.diagram == nil,
              range.location > start, NSMaxRange(range) < start + line.contentLength,
              range.location < start + line.contentLength + delta else { return nil }
        let newRange = NSRange(location: start, length: line.range.length + delta)
        guard EditorBuffer.valid(newRange, in: source) else { return nil }
        let raw = source.substring(with: newRange)
        let simple = CharacterSet.letters.union(.whitespaces).inverted
        func plain(_ text: String, _ n: Int) -> Bool {
            let body = (text as NSString).substring(to: n)
            return body.first?.isLetter == true && body.rangeOfCharacter(from: simple) == nil
        }
        guard plain(line.raw, line.contentLength), plain(raw, line.contentLength + delta),
              raw.hasSuffix("\n") == line.raw.hasSuffix("\n") else { return nil }
        var rows: [Int: Line] = [:]
        var ends: [Int: Int] = [:]
        for (offset, original) in old.lines {
            var row = original
            if offset == start {
                row = Line(range: newRange, raw: raw, contentLength: line.contentLength + delta,
                           hasParsedContent: line.hasParsedContent)
            } else if offset > start && delta != 0 {
                guard row.mathBlock == nil else { return nil }
                row.range.location += delta
                if let diagram = row.diagram {
                    row.diagram = Diagram(range: NSRange(location: diagram.opening + delta, length: diagram.range.length),
                                          source: diagram.source)
                }
            }
            rows[row.range.location] = row
            ends[NSMaxRange(row.range)] = row.range.location
        }
        func moved(_ offset: Int) -> Int { offset > start ? offset + delta : offset }
        length = source.length
        lines = rows
        lineStartsByEnd = ends
        headings = old.headings.map { .init(level: $0.level, title: $0.title, offset: moved($0.offset)) }
        blockDecorationOffsets = old.blockDecorationOffsets.map(moved)
        hasDiagrams = old.hasDiagrams
        hasLinkMarkup = old.hasLinkMarkup
        hasBareLinkCandidates = old.hasBareLinkCandidates
        maximumTableUnits = old.maximumTableUnits
    }
}

/// Positioned Core Text runs use offsets relative to the source paragraph.
/// A block can be moved after edits above it without changing its pixels.
@MainActor
final class EditorBlock {
    struct Run {
        let line: CTLine
        let base: Int
        let range: NSRange
        let bounds: CGRect
        let baseline: CGFloat
        var end: Int { NSMaxRange(range) }

        func x(at offset: Int) -> CGFloat {
            bounds.minX + CTLineGetOffsetForStringIndex(line, min(end, max(range.location, offset)) - base, nil)
        }
        func hit(_ point: CGPoint) -> Int {
            let x = point.x - bounds.minX
            let index = CTLineGetStringIndexForPosition(line, CGPoint(x: x, y: 0))
            if index == kCFNotFound { return x <= 0 ? range.location : end }
            return min(end, max(range.location, base + index))
        }
    }
    var runs: [Run] = []
    var height: CGFloat = 0
    var width: CGFloat
    // Layout stays full width. Leave empty right margins to the GPU clear.
    private var inkEnd: CGFloat = 0
    var rasterWidth: CGFloat {
        if diagram != nil || fill != nil || rule != nil { return width }
        return contentLength == 0 ? 0 : min(width, inkEnd)
    }
    var hidden: [NSRange] = []
    var diagram: NSImage?
    var edges: [CGFloat] = []
    var fill: CGColor?
    var rule: CGColor?
    var before: CGFloat = 0
    var after: CGFloat = 0
    let rawMode: Bool
    let contentLength: Int

    init(_ line: MarkdownLiveLayout.Line, width: CGFloat, size: CGFloat, scale: CGFloat,
         theme: EditorTheme, rawMode: Bool, image: NSImage?, wrap: Bool) {
        self.width = width
        self.rawMode = rawMode
        contentLength = line.contentLength
        func align(_ v: CGFloat) -> CGFloat { ceil(v * scale) / scale }
        if let image {
            diagram = image
            let ratio = min(1, width / max(1, image.size.width), 660 / max(1, image.size.height))
            self.width = align(image.size.width * ratio)
            height = align(image.size.height * ratio)
            before = 8
            after = 8
            return
        }
        if !rawMode, let table = line.table, !table.columns.isEmpty {
            let geometry = MarkdownTableGeometry(columns: table.columns, size: size, filling: width)
            let fit = geometry.fit(to: wrap ? width : nil)
            edges = fit?.columnEdges ?? geometry.columnEdges
            self.width = max(width, edges.last ?? 0)
            rule = theme.tableBorderCGColor
            let header = line.role == .table(true)
            if header { fill = theme.tableHeaderCGColor }
            let font = theme.font(size: size, heading: header)
            for i in table.columns.indices {
                let padding = fit?.padding ?? geometry.unit
                let cell = i < table.cells.count ? table.cells[i] :
                    MarkdownTableRow.Cell(range: NSRange(location: line.contentLength, length: 0), value: "")
                let style = NSMutableParagraphStyle()
                switch table.columns[i].alignment {
                case .center: style.alignment = .center
                case .right: style.alignment = .right
                case .left: style.alignment = .left
                }
                let label = NSAttributedString(string: cell.value, attributes: [
                    .font: font, .foregroundColor: theme.text, .paragraphStyle: style])
                typeset(label, base: cell.range.location, x: edges[i] + padding, y: 5,
                        width: max(size, edges[i+1] - edges[i] - 2 * padding), size: size, scale: scale)
            }
            height += 5
            return
        }
        let content: NSAttributedString
        if rawMode || line.contentLength == 0 {
            let text = (line.raw as NSString).substring(to: line.contentLength)
            var attributes: [NSAttributedString.Key: Any] = [
                .font: rawMode ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : theme.font(size: size),
                .foregroundColor: theme.text
            ]
            // For an unbroken ASCII word, word wrapping repeatedly scans back to
            // the beginning before taking the same character break.
            if wrap, line.contentLength >= 4096, text.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
            }) {
                let style = NSMutableParagraphStyle()
                style.lineBreakMode = .byCharWrapping
                attributes[.paragraphStyle] = style
            }
            content = NSAttributedString(string: text, attributes: attributes)
        } else {
            let projection = MarkdownLiveParagraph.project(line, size: size, theme: theme)
            content = projection.text.attributedSubstring(from: NSRange(location: 0, length: line.contentLength))
            hidden = projection.hiddenRanges
            if let style = content.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle {
                before = align(style.paragraphSpacingBefore)
                after = align(style.paragraphSpacing)
            }
            if line.codePart != nil { fill = theme.codeBackground.cgColor }
            if line.role == .rule { rule = theme.tableBorderCGColor }
        }
        if !wrap { self.width = max(width, align(content.size().width + 32)) }
        typeset(content, base: 0, x: 0, y: 0, width: self.width, size: size, scale: scale)
    }

    private func typeset(_ text: NSAttributedString, base: Int, x: CGFloat, y: CGFloat,
                         width: CGFloat, size: CGFloat, scale: CGFloat) {
        let length = text.length
        let value = length == 0 ? NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: size)]) : text
        let setter = CTFramesetterCreateWithAttributedString(value)
        let range = CFRange(location: 0, length: value.length)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(setter, range, nil,
            CGSize(width: width, height: .greatestFiniteMagnitude), nil)
        var h = ceil((fit.height + 2) * scale) / scale
        func makeFrame() -> CTFrame {
            let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: h), transform: nil)
            return CTFramesetterCreateFrame(setter, range, path, nil)
        }
        var frame = makeFrame()
        if CTFrameGetVisibleStringRange(frame).length < value.length {
            h += size * 3
            frame = makeFrame()
        }
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        if !lines.isEmpty { CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins) }
        for (line, origin) in zip(lines, origins) {
            let r = CTLineGetStringRange(line)
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let advance = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            // Allow overhangs. Never crop cell edges, fills or attachments.
            inkEnd = max(inkEnd, x + origin.x + advance + 2 * (ascent + descent))
            let baseline = y + h - origin.y
            let bounds = CGRect(x: x + origin.x, y: baseline - ascent, width: width - origin.x, height: ascent + descent)
            runs.append(Run(line: line, base: base, range: NSRange(location: base + r.location, length: min(length, r.length)),
                            bounds: bounds, baseline: baseline))
        }
        height = max(height, y + h)
    }

    func drawBackground(in cg: CGContext, scale: CGFloat) {
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        if let fill { cg.setFillColor(fill); cg.fill(rect) }
        if let rule {
            cg.setStrokeColor(rule)
            cg.setLineWidth(1 / scale)
            if edges.isEmpty {
                cg.move(to: CGPoint(x: 0, y: height / 2))
                cg.addLine(to: CGPoint(x: width, y: height / 2))
            } else {
                cg.stroke(rect.insetBy(dx: 0.5 / scale, dy: 0.5 / scale))
                for x in edges.dropFirst().dropLast() {
                    cg.move(to: CGPoint(x: x, y: 0))
                    cg.addLine(to: CGPoint(x: x, y: height))
                }
            }
            cg.strokePath()
        }
        if let diagram {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
            diagram.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
        cg.textMatrix = .identity
        cg.scaleBy(x: 1, y: -1)
    }

    func drawLine(_ run: Run, in cg: CGContext) {
        cg.textPosition = CGPoint(x: run.bounds.minX, y: -run.baseline)
        CTLineDraw(run.line, cg)
    }

    func draw(in cg: CGContext, clip: CGRect, scale: CGFloat) {
        drawBackground(in: cg, scale: scale)
        // Table runs are grouped by column. Plain text has increasing baselines.
        var first = 0
        if rawMode && runs.count > 64 {
            var hi = runs.count
            while first < hi {
                let mid = (first + hi) / 2
                if runs[mid].baseline < clip.minY - 128 { first = mid + 1 } else { hi = mid }
            }
        }
        for run in runs[first...] {
            if rawMode && run.baseline > clip.maxY + 128 { break }
            guard run.bounds.insetBy(dx: -8, dy: -8).intersects(clip) else { continue }
            drawLine(run, in: cg)
        }
    }
}
