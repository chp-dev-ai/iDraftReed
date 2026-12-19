import AppKit

enum MarkdownLiveParagraph {
    static let tableDecorationKey = NSAttributedString.Key("iDraftReed.tableDecoration")

    struct TableDecoration {
        let edges: [CGFloat]
        let headerFill: Bool
        let isHeader: Bool
    }

    struct Projection {
        let text: NSAttributedString
        let hiddenRanges: [NSRange]
    }

    private static let headingPrefix = regex(#"^ {0,3}#{1,6}(?:[ \t]+|$)"#)
    private static let headingSuffix = regex(#"[ \t]+#+[ \t]*$"#)
    private static let tableCode = regex(#"(?<!`)(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
    private static let escapedPipe = regex(#"(\\+)\|"#)
    private static let alertSyntax = regex(#"\[![A-Za-z]+\]"#)
    private static let quotePrefix = regex(#"^ {0,3}(?:>[ \t]?)+[ \t]*"#)
    private static let listPrefix = regex(#"([ \t]*)([-+*])(?=[ \t])"#)
    private static let taskPrefix = regex(#"[ \t]*[-+*][ \t]+\[([ xX])\](?=[ \t]|$)"#)
    private static let underline = regex(#"<u>([^\r\n]+?)</u>"#)
    private static let highlight = regex(#"(?<!\\)==([^=\r\n]+)==(?![=])"#)

    private static let subscripts = regex(#"(?<![~\\])~([^~\s]+)~(?!~)"#)
    private static let superscripts = regex(#"(?<![\^\\])\^([^\^\s]+)\^(?!\^)"#)
    private static let wordJoinerPool = String(repeating: "\u{2060}", count: 512)

    private static func wordJoiners(_ count: Int) -> String {
        guard count > 0 else { return "" }
        if count <= 512 {
            let end = wordJoinerPool.utf16.index(wordJoinerPool.utf16.startIndex, offsetBy: count)
            return String(wordJoinerPool[..<end])
        }
        return String(repeating: "\u{2060}", count: count)
    }

    static func project(
        _ line: MarkdownLiveLayout.Line, size: CGFloat, theme: EditorTheme, original: NSAttributedString? = nil,
        marked: NSRange? = nil, tableWidth: CGFloat? = nil, fillsTableWidth: Bool = false,
        tableLayout preparedTableLayout: MarkdownTableGeometry.RowLayout? = nil, showFence: Bool = false,
        extensions: MarkdownExtensions = MarkdownExtensions(), image: ((URL) -> NSTextAttachment?)? = nil,
        math: ((MarkdownMath.Span, CGFloat) -> NSTextAttachment?)? = nil
    ) -> Projection {
        let tableLayout = preparedTableLayout ?? line.table.map {
            MarkdownTableGeometry.RowLayout(columns: $0.columns, size: size, availableWidth: tableWidth,
                                            fillsWidth: fillsTableWidth)
        }
        let tableFit: MarkdownTableGeometry.Fit? = if let tableLayout {
            tableLayout.fit ?? (line.role != .tableDivider &&
                (line.table?.hasLineBreaks == true || !MarkdownInlineSyntax.lineBreaks(in: line).isEmpty)
                ? MarkdownTableGeometry.Fit(columnEdges: tableLayout.geometry.columnEdges, padding: tableLayout.geometry.unit)
                : nil)
        } else {
            nil
        }
        let paragraph = original.map { NSMutableAttributedString(attributedString: $0) } ?? NSMutableAttributedString(string: line.raw)
        let body = NSRange(location: 0, length: line.contentLength)
        let full = NSRange(location: 0, length: paragraph.length)
        let source = (line.raw as NSString).substring(with: body) as NSString
        let style = NSMutableParagraphStyle()
        style.lineSpacing = theme.lineSpacing
        var font = theme.font(size: size)
        var color = theme.text
        var background: NSColor?
        var markers: [(NSRange, String)] = []
        var attachments: [Int: NSTextAttachment] = [:]

        var listStart = 0
        if line.isQuoted || line.role == .quote {
            color = theme.secondary
            style.firstLineHeadIndent = 9
            style.headIndent = 9
            if let range = quotePrefix.firstMatch(in: source as String, range: body)?.range {
                addMarker(range, replacement: range.length > 1 ? "▎ " : "▎", to: &markers)
                listStart = NSMaxRange(range)
            }
        }

        switch line.role {
        case .heading(let level):
            let scale = [2.15, 1.57, 1.31, 1.17, 1.08, 1.0][max(0, min(5, level - 1))]
            font = theme.font(size: (size * scale).rounded(), heading: true)
            color = theme.heading
            style.paragraphSpacingBefore = level < 3 ? 12 : 8
            style.paragraphSpacing = level == 1 ? 8 : 4
            addMarker(headingPrefix.firstMatch(in: source as String, range: body)?.range, to: &markers)
            addMarker(headingSuffix.firstMatch(in: source as String, range: body)?.range, to: &markers)
        case .quote:
            if extensions.alerts, let alert = line.alertHeading, let tag = alertSyntax.firstMatch(in: source as String, range: body)?.range {
                color = alert == .warning || alert == .caution ? theme.codeColor(.number) : theme.accent
                font = theme.font(size: size, heading: true)
                addMarker(tag, replacement: alert.title, to: &markers)
            }
        case .list:
            let listRange = NSRange(location: listStart, length: body.length - listStart)
            if let match = taskPrefix.firstMatch(in: source as String, options: .anchored, range: listRange) {
                let checked = source.substring(with: match.range(at: 1)).lowercased() == "x"
                addMarker(match.range, replacement: checked ? "☑" : "☐", to: &markers)
            } else {
                addMarker(listPrefix.firstMatch(in: source as String, options: .anchored, range: listRange)?.range(at: 2),
                          replacement: "•", to: &markers)
            }
        case .ordered:
            break
        case .code, .fence:
            font = .monospacedSystemFont(ofSize: size, weight: .regular)
            style.firstLineHeadIndent = 14
            style.headIndent = 14
            style.tailIndent = -14
            style.alignment = .left
            style.lineSpacing = 2
            style.defaultTabInterval = ("    " as NSString).size(withAttributes: [.font: font]).width
            style.tabStops = []

            switch line.codePart {
            case .opening(let language):
                color = theme.secondary
                style.paragraphSpacingBefore = 8
                style.paragraphSpacing = 3
                if showFence { break }
                if let language {
                    font = .monospacedSystemFont(ofSize: max(10, size * 0.8), weight: .medium)
                    let name = source.substring(with: language).prefix(40).utf16.count
                    addMarker(NSRange(location: 0, length: language.location), to: &markers)
                    let end = language.location + name
                    addMarker(NSRange(location: end, length: body.length - end), to: &markers)
                } else if let inferred = line.inferredCodeLanguage {
                    font = .monospacedSystemFont(ofSize: max(10, size * 0.8), weight: .medium)
                    let label = NSAttributedString(string: inferred, attributes: [.font: font, .foregroundColor: color])
                    let size = label.size()
                    let image = NSImage(size: NSSize(width: ceil(size.width), height: ceil(size.height)), flipped: false) { bounds in
                        label.draw(at: bounds.origin)
                        return true
                    }
                    let attachment = NSTextAttachment()
                    attachment.attachmentCell = NSTextAttachmentCell(imageCell: image)
                    attachments[body.location] = attachment
                    addMarker(body, replacement: "\u{fffc}", to: &markers)
                } else {
                    font = .systemFont(ofSize: 5)
                    addMarker(body, to: &markers)
                }
            case .closing:
                style.paragraphSpacing = 9
                if !showFence {
                    font = .systemFont(ofSize: 5)
                    addMarker(body, to: &markers)
                }
            case .body:
                break
            case nil:
                background = theme.codeBackground
            }
        case .setext, .linkDefinition, .htmlComment, .htmlAnchor:
            font = .systemFont(ofSize: 5)
            addMarker(body, to: &markers)
        case .table(let header):
            font = .monospacedSystemFont(ofSize: size * 0.95, weight: header ? .semibold : .regular)
            if let table = line.table, let tableLayout {
                styleTable(table, source: source, font: font, style: style,
                           layout: tableLayout, usesAttachment: body.length > 0 && tableFit != nil,
                           markers: &markers)
            } else {
                background = header ? theme.tableHeaderBackground : nil
                addTableMarkers(source, divider: false, to: &markers)
            }
        case .tableDivider:
            font = .monospacedSystemFont(ofSize: size * 0.95, weight: .regular)
            color = theme.secondary
            if line.table != nil {
                font = .systemFont(ofSize: 4)
                addMarker(body, to: &markers)
                if tableLayout?.fit != nil {
                    font = .systemFont(ofSize: 1)
                    style.lineSpacing = 0
                }
            } else {
                addTableMarkers(source, divider: true, to: &markers)
            }
        case .rule:
            addMarker(body, to: &markers)
        case .body:
            break
        }

        paragraph.addAttributes([.font: font, .foregroundColor: color, .paragraphStyle: style], range: full)
        if let background, body.length > 0 {
            paragraph.addAttribute(.backgroundColor, value: background, range: body)
        }
        switch line.role {
        case .code:
            for token in line.codeTokens {
                paragraph.addAttribute(.foregroundColor, value: theme.codeColor(token.kind), range: token.range)
            }
        case .fence, .setext, .linkDefinition, .htmlComment, .htmlAnchor:
            break
        default:
            let structural = markers
            let allowsLineBreaks = line.role != .tableDivider && (line.table == nil || tableFit != nil)
            applyInline(line, to: paragraph, font: font, source: source, theme: theme, extensions: extensions,
                        allowsLineBreaks: allowsLineBreaks, markers: &markers, attachments: &attachments, math: math)
            if line.table != nil {
                // An attachment reads only the cell ranges. Its outer separators never reach TextKit.
                let drawsCells = tableFit != nil && line.role != .tableDivider
                let inlineMarkers = markers.dropFirst(structural.count).filter { marker in
                    !structural.contains { NSIntersectionRange($0.0, marker.0).length > 0 }
                }
                markers = drawsCells ? inlineMarkers : structural + inlineMarkers
            }
            for item in MarkdownInlineSyntax.images(in: line) {
                markers.removeAll { NSIntersectionRange($0.0, item.range).length > 0 }
                if let attachment = image?(item.url) {
                    attachments[item.range.location] = attachment
                    addMarker(item.range, replacement: "\u{fffc}", to: &markers)
                } else {
                    surround(item.range, content: item.label, replacement: "▧ ", markers: &markers)
                    paragraph.addAttribute(.foregroundColor, value: theme.secondary, range: item.label)
                }
            }
        }

        var hidden: [NSRange] = []
        var end = body.length
        for (range, replacement) in markers.sorted(by: { $0.0.location > $1.0.location }) {
            guard NSMaxRange(range) <= end, replacement.utf16.count <= range.length,
                  marked.map({ NSIntersectionRange(range, $0).length == 0 }) != false else { continue }
            let invisible = range.length - replacement.utf16.count
            paragraph.replaceCharacters(in: range, with: replacement.isEmpty ? wordJoiners(invisible) : replacement + wordJoiners(invisible))
            if let attachment = attachments[range.location], replacement == "\u{fffc}" {
                paragraph.addAttribute(.attachment, value: attachment, range: NSRange(location: range.location, length: 1))
            }
            if invisible > 0 {
                hidden.append(NSRange(location: range.location + replacement.utf16.count, length: invisible))
            }
            end = range.location
        }
        if let marked, marked.length > 0, let original {
            original.enumerateAttributes(in: marked, options: []) { attributes, range, _ in
                paragraph.addAttributes(attributes, range: range)
            }
        }
        if body.length > 0, case .table(let header) = line.role, let table = line.table,
           let fit = tableFit {
            let attachment = MarkdownWrappedTableRow.attachment(from: paragraph, table: table, fit: fit,
                                                                 header: header, theme: theme, font: font)
            paragraph.replaceCharacters(in: body, with: "\u{fffc}" + wordJoiners(body.length - 1))
            let rowStyle = NSMutableParagraphStyle()
            rowStyle.lineSpacing = 0
            rowStyle.paragraphSpacing = 0
            rowStyle.paragraphSpacingBefore = 0
            paragraph.setAttributes([.font: NSFont.systemFont(ofSize: 0.1), .foregroundColor: NSColor.clear,
                                     .paragraphStyle: rowStyle], range: full)
            paragraph.addAttribute(.attachment, value: attachment, range: NSRange(location: 0, length: 1))
            return Projection(text: paragraph, hiddenRanges: [NSRange(location: 1, length: body.length - 1)])
        }
        if let tableLayout, tableLayout.fit != nil, line.role == .tableDivider, line.table != nil, full.length > 0 {
            paragraph.addAttribute(MarkdownLiveEditor.collapsedDiagramLine, value: true, range: full)
            return Projection(text: paragraph, hiddenRanges: hidden.reversed())
        }
        if let tableLayout, tableLayout.fit == nil, full.length > 0 {
            let isHeader = line.role == .table(true)
            let fill = isHeader || line.role == .tableDivider
            let decoration = TableDecoration(edges: tableLayout.geometry.columnEdges, headerFill: fill, isHeader: isHeader)
            paragraph.addAttribute(tableDecorationKey, value: decoration, range: full)
        }
        return Projection(text: paragraph, hiddenRanges: hidden.reversed())
    }

    private static func applyInline(
        _ line: MarkdownLiveLayout.Line, to paragraph: NSMutableAttributedString, font: NSFont,
        source: NSString, theme: EditorTheme, extensions: MarkdownExtensions, allowsLineBreaks: Bool,
        markers: inout [(NSRange, String)], attachments: inout [Int: NSTextAttachment],
        math: ((MarkdownMath.Span, CGFloat) -> NSTextAttachment?)?
    ) {
        let body = NSRange(location: 0, length: source.length)
        for run in line.inline {
            let range = run.range
            guard NSMaxRange(range) <= body.length else { continue }
            let traits: NSFontTraitMask = run.intent.contains(.stronglyEmphasized) ? [.boldFontMask] : []
            if run.intent.contains(.code) && line.table == nil {
                paragraph.addAttributes([
                    .font: NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.93, weight: .regular),
                    .foregroundColor: theme.accent,
                    .backgroundColor: theme.accent.withAlphaComponent(0.11)
                ], range: range)
            } else if !traits.isEmpty {
                paragraph.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: traits), range: range)
            }
            if run.intent.contains(.emphasized) {
                paragraph.addAttribute(.obliqueness, value: 0.19, range: range)
            }
            if run.intent.contains(.strikethrough) {
                paragraph.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }

        }

        let inlineRanges = line.inline.sorted { $0.range.location < $1.range.location }
        if let recovered = line.recoveredEmphasisMarkers {
            for marker in recovered { addMarker(marker, to: &markers) }
        } else {
            for (index, run) in inlineRanges.enumerated() where !run.intent.isEmpty {
                if line.table != nil && run.intent.contains(.code) { continue }
                let before = index > 0 ? NSMaxRange(inlineRanges[index - 1].range) : 0
                let after = index + 1 < inlineRanges.count ? inlineRanges[index + 1].range.location : body.length
                var left = run.range.location
                while left > before, isDelimiter(source.character(at: left - 1), intent: run.intent) { left -= 1 }
                addMarker(NSRange(location: left, length: run.range.location - left), to: &markers)
                let runEnd = NSMaxRange(run.range)
                var right = runEnd
                while right < after, isDelimiter(source.character(at: right), intent: run.intent) { right += 1 }
                addMarker(NSRange(location: runEnd, length: right - runEnd), to: &markers)
            }
        }

        var tablePipeEscapes: [NSRange] = []
        var tableCodeContents: [NSRange] = []
        if let table = line.table {
            let hasCode = line.raw.utf8.contains(96)
            let hasEscapedPipe = line.raw.utf8.contains(92) && line.raw.range(of: #"\|"#, options: .literal) != nil
            if hasCode {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular),
                    .foregroundColor: theme.accent,
                    .backgroundColor: theme.accent.withAlphaComponent(0.11)
                ]
                for cell in table.cells {
                    for match in tableCode.matches(in: line.raw, range: cell.range) {
                        let content = match.range(at: 2)
                        tableCodeContents.append(content)
                        paragraph.addAttributes(attributes, range: content)
                        surround(match.range, content: content, markers: &markers)
                    }
                }
            }
            if hasEscapedPipe {
                for cell in table.cells {
                    for match in escapedPipe.matches(in: line.raw, range: cell.range) {
                        let slashes = match.range(at: 1)
                        let inCode = tableCodeContents.contains { NSLocationInRange(slashes.location, $0) }
                        let keep = inCode ? slashes.length - 1 : (slashes.length - 1) / 2
                        addMarker(NSRange(location: slashes.location + keep, length: slashes.length - keep), to: &markers)
                        tablePipeEscapes.append(match.range)
                    }
                }
            }
        }
        let links = MarkdownInlineSyntax.links(line, automatic: extensions.automaticLinks)
        for link in links {
            paragraph.addAttributes([.foregroundColor: theme.accent, .underlineStyle: NSUnderlineStyle.single.rawValue],
                                    range: link.label)
            if line.table != nil {
                paragraph.addAttribute(MarkdownWrappedTableRow.linkAttribute, value: link.url, range: link.label)
            }
            surround(link.range, content: link.label, markers: &markers)
        }
        let exclusions = inlineRanges.filter { $0.intent.contains(.code) || $0.image != nil }.map(\.range) + links.map(\.range)
        func isExcluded(_ range: NSRange) -> Bool {
            exclusions.contains { NSIntersectionRange($0, range).length > 0 }
        }
        var styles: [(NSRegularExpression, [NSAttributedString.Key: Any])] = []
        if line.raw.utf8.contains(60), line.raw.range(of: "<u>", options: .literal) != nil {
            styles.append((underline, [.underlineStyle: NSUnderlineStyle.single.rawValue]))
        }
        if extensions.highlight, line.raw.utf8.contains(61), line.raw.range(of: "==", options: .literal) != nil {
            styles.append((highlight, [.backgroundColor: NSColor.systemYellow.withAlphaComponent(0.28)]))
        }
        let hasSubscript = extensions.subscriptText && line.raw.utf8.contains(126)
        let hasSuperscript = extensions.superscriptText && line.raw.utf8.contains(94)
        if hasSubscript || hasSuperscript {
            let scriptFont = NSFontManager.shared.convert(font, toSize: font.pointSize * 0.76)
            if hasSubscript { styles.append((subscripts, [.font: scriptFont, .baselineOffset: -font.pointSize * 0.20])) }
            if hasSuperscript { styles.append((superscripts, [.font: scriptFont, .baselineOffset: font.pointSize * 0.36])) }
        }
        for (expression, attributes) in styles {
            for match in expression.matches(in: line.raw, range: body) {
                guard !isExcluded(match.range) else { continue }
                let content = match.range(at: 1)
                if expression === subscripts {
                    paragraph.removeAttribute(.strikethroughStyle, range: content)
                    markers.removeAll { NSIntersectionRange($0.0, match.range).length > 0 }
                }
                paragraph.addAttributes(attributes, range: content)
                surround(match.range, content: content, markers: &markers)
            }
        }
        let spans = MarkdownMath.inline(in: line, extensions: extensions, excluding: exclusions)
        for span in spans {
            markers.removeAll { NSIntersectionRange($0.0, span.range).length > 0 }
            let paragraphStyle = paragraph.attribute(.paragraphStyle, at: span.range.location, effectiveRange: nil) as? NSParagraphStyle
            paragraph.setAttributes([.font: font, .foregroundColor: theme.text,
                                     .paragraphStyle: paragraphStyle ?? .default], range: span.range)
            if let rendered = math?(span, font.pointSize) {
                attachments[span.range.location] = rendered
                addMarker(span.range, replacement: "\u{fffc}", to: &markers)
            }
        }
        for (range, decoded) in MarkdownInlineSyntax.substitutions(
            in: line, excluding: markers.map(\.0) + spans.map(\.range) + tablePipeEscapes + tableCodeContents,
            lineBreaks: allowsLineBreaks
        ) {
            addMarker(range, replacement: decoded, to: &markers)
        }
    }

    private static func isDelimiter(_ character: unichar, intent: InlinePresentationIntent) -> Bool {
        switch character {
        case 42, 95: intent.contains(.emphasized) || intent.contains(.stronglyEmphasized)
        case 96: intent.contains(.code)
        case 126: intent.contains(.strikethrough)
        default: false
        }
    }

    private static func surround(_ whole: NSRange, content: NSRange, replacement: String = "", markers: inout [(NSRange, String)]) {
        addMarker(NSRange(location: whole.location, length: content.location - whole.location), replacement: replacement, to: &markers)
        addMarker(NSRange(location: NSMaxRange(content), length: NSMaxRange(whole) - NSMaxRange(content)), to: &markers)
    }

    private static func styleTable(_ table: MarkdownLiveLayout.TableLine, source: NSString, font: NSFont,
                                   style: NSMutableParagraphStyle, layout: MarkdownTableGeometry.RowLayout,
                                   usesAttachment: Bool, markers: inout [(NSRange, String)]) {
        guard let first = table.cells.first, let column = table.columns.first else { return }
        if !usesAttachment {
            let geometry = layout.geometry
            style.alignment = .left
            style.headIndent = geometry.unit
            style.paragraphSpacing = 3
            style.lineSpacing = 1
            style.firstLineHeadIndent = geometry.starts[0]
            if column.alignment != .left {
                let contentWidth = (first.value as NSString).size(withAttributes: [.font: font]).width
                let slack = max(0, geometry.widths[0] - contentWidth)
                style.firstLineHeadIndent += column.alignment == .center ? slack / 2 : slack
            }
            style.tabStops = layout.tabStops
        }
        // Keep one blank glyph so TextKit can place the caret inside an empty cell.
        let visibleCells = table.cells.map { cell in
            let range = cell.range
            guard range.length == 0, range.location > 0,
                  source.character(at: range.location - 1) == 32 else { return range }
            return NSRange(location: range.location - 1, length: 1)
        }
        guard let firstVisible = visibleCells.first, let last = visibleCells.last else { return }
        addMarker(NSRange(location: 0, length: firstVisible.location), to: &markers)
        for (previous, current) in zip(visibleCells, visibleCells.dropFirst()) {
            let start = NSMaxRange(previous)
            addMarker(NSRange(location: start, length: current.location - start), replacement: "\t", to: &markers)
        }
        let end = NSMaxRange(last)
        addMarker(NSRange(location: end, length: source.length - end), to: &markers)
    }

    private static func addTableMarkers(_ source: NSString, divider: Bool, to markers: inout [(NSRange, String)]) {
        var previous: UInt16?
        for position in 0..<source.length {
            let character = source.character(at: position)
            if character == 124 && previous != 92 {
                addMarker(NSRange(location: position, length: 1), replacement: divider ? "┼" : "│", to: &markers)
            } else if divider && character == 45 {
                addMarker(NSRange(location: position, length: 1), replacement: "─", to: &markers)
            }
            previous = character
        }
    }

    private static func addMarker(_ range: NSRange?, replacement: String = "", to markers: inout [(NSRange, String)]) {
        guard let range, range.length > 0 else { return }
        markers.append((range, replacement))
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }
}
