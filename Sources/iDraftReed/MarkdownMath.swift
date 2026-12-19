import AppKit
import JavaScriptCore

struct MathFormula: Hashable, Sendable {
    static let maximumLength = 8_192
    let tex: String
    let display: Bool
}

enum MarkdownMath {
    enum Delimiter: Equatable { case dollar, latex, fence }
    static let emptyBlock = "$$\n\n$$"
    static let emptyBlockBodyOffset = "$$\n".utf16.count

    struct Block: Equatable {
        let range: NSRange
        let contentRange: NSRange
        let delimiter: Delimiter
        let formula: MathFormula
        let isEmpty: Bool
        let isMultiline: Bool

        func isEnabled(_ extensions: MarkdownExtensions) -> Bool {
            switch delimiter {
            case .dollar: extensions.blockMath
            case .latex: extensions.blockMath && extensions.latexMathDelimiters
            case .fence: extensions.fencedMath
            }
        }
    }

    struct Span {
        let range: NSRange
        let contentStart: Int
        let formula: MathFormula
    }

    struct Occurrence: Equatable, Sendable {
        let offset: Int
        let formula: MathFormula
    }

    struct EquationDocument: Equatable, Sendable {
        let numbering: EquationNumbering
        let occurrences: [Occurrence]
    }

    static func equationDocument(in lines: [Int: MarkdownLiveLayout.Line], source: String,
                                 extensions: MarkdownExtensions) -> EquationDocument? {
        guard extensions.equationNumbering != .none ||
                (source.utf8.contains(92) &&
                 [#"\label"#, #"\ref"#, #"\eqref"#, #"\tag"#].contains(where: { source.contains($0) })) else { return nil }
        var occurrences: [Occurrence] = []
        var size = 0
        collect: for line in lines.values.sorted(by: { $0.range.location < $1.range.location }) {
            for occurrence in formulaOccurrences(in: line, extensions: extensions) {
                size += occurrence.formula.tex.utf16.count
                if occurrences.count == 512 || size > 192 * 1024 { break collect }
                occurrences.append(occurrence)
            }
        }
        return occurrences.isEmpty ? nil : EquationDocument(numbering: extensions.equationNumbering, occurrences: occurrences)
    }

    private static let strict = try! NSRegularExpression(pattern: #"(?<![\\$])\$(?![\s$])((?:\\.|[^\\$\r\n])+?)(?<![\\\s$])\$(?![$0-9])"#)
    private static let legacy = try! NSRegularExpression(pattern: #"(?<![\\$])\$(?!\$)((?:\\.|[^\\$\r\n])+?)\$(?!\$)"#)
    private static let latex = try! NSRegularExpression(pattern: #"(?<!\\)\\\(((?:\\(?!\))|[^\\\r\n])+?)\\\)"#)

    static func inline(in line: MarkdownLiveLayout.Line, extensions: MarkdownExtensions,
                       excluding excluded: [NSRange] = []) -> [Span] {
        guard extensions.inlineMath, line.contentLength <= 16_384, line.role != .code, line.role != .fence,
              line.role != .linkDefinition, line.role != .htmlComment, line.role != .htmlAnchor,
              line.raw.utf8.contains(36) ||
                (extensions.latexMathDelimiters && line.raw.utf8.contains(92) &&
                 line.raw.range(of: #"\("#, options: .literal) != nil) else { return [] }
        let raw = line.raw as NSString
        let body = NSRange(location: 0, length: line.contentLength)
        let expressions = extensions.latexMathDelimiters ? [latex, extensions.legacyInlineMath ? legacy : strict] :
                                                            [extensions.legacyInlineMath ? legacy : strict]
        var spans: [Span] = []
        for expression in expressions {
            for match in expression.matches(in: line.raw, range: body) {
                let content = match.range(at: 1)
                guard (1...MathFormula.maximumLength).contains(content.length),
                      !excluded.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                      !spans.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }) else { continue }
                let tex = raw.substring(with: content)
                guard !tex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                spans.append(Span(range: match.range, contentStart: content.location, formula: MathFormula(tex: tex, display: false)))
            }
        }
        return spans.sorted { $0.range.location < $1.range.location }
    }

    static func markBlocks(in rows: inout [MarkdownLiveLayout.Line], source: NSString) {
        var index = 0
        while index < rows.count {
            let row = rows[index]
            let raw = (row.raw as NSString).substring(to: row.contentLength)
            let startOfText = raw.prefix { $0 == " " }.count
            let text = raw.trimmingCharacters(in: .whitespaces)
            let delimiter: Delimiter
            let closing: String
            let opening: String
            if case let .opening(language) = row.codePart,
               let language, (row.raw as NSString).substring(with: language).lowercased() == "math" {
                delimiter = .fence
                opening = ""
                closing = ""
            } else if row.role != .code, row.codePart == nil, startOfText <= 3, text.hasPrefix("$$"), !text.hasPrefix("$$$") {
                delimiter = .dollar
                opening = "$$"
                closing = "$$"
            } else if row.role != .code, row.codePart == nil, startOfText <= 3, text.hasPrefix(#"\["#) {
                delimiter = .latex
                opening = #"\["#
                closing = #"\]"#
            } else {
                index += 1
                continue
            }

            var last = index
            let content: NSRange
            if delimiter != .fence, text != opening {
                let middle = text.dropFirst(opening.count)
                guard middle.hasSuffix(closing) else { index += 1; continue }
                let tex = middle.dropLast(closing.count)
                content = NSRange(location: row.range.location + startOfText + opening.utf16.count, length: tex.utf16.count)
            } else {
                let start = NSMaxRange(row.range)
                last += 1
                while last < rows.count, rows[last].range.location - start <= MathFormula.maximumLength {
                    let candidate = rows[last]
                    if delimiter == .fence {
                        if case .closing = candidate.codePart { break }
                    } else {
                        if candidate.codePart != nil { break }
                        if candidate.raw.trimmingCharacters(in: .whitespacesAndNewlines) == closing { break }
                    }
                    last += 1
                }
                guard last < rows.count else { index += 1; continue }
                if delimiter == .fence {
                    guard case .closing = rows[last].codePart else { index += 1; continue }
                } else {
                    guard rows[last].raw.trimmingCharacters(in: .whitespacesAndNewlines) == closing,
                          rows[last].codePart == nil else { index += 1; continue }
                }
                content = NSRange(location: start, length: rows[last].range.location - start)
            }
            guard (1...MathFormula.maximumLength).contains(content.length) else { index += 1; continue }
            let tex = source.substring(with: content)
            let range = NSRange(location: row.range.location, length: NSMaxRange(rows[last].range) - row.range.location)
            let block = Block(range: range, contentRange: content, delimiter: delimiter,
                              formula: MathFormula(tex: tex, display: true),
                              isEmpty: tex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                              isMultiline: last != index)
            for entry in index...last { rows[entry].mathBlock = block }
            index = last + 1
        }
    }

    static func formulaInputs(in line: MarkdownLiveLayout.Line, extensions: MarkdownExtensions) -> [MathFormula] {
        formulaOccurrences(in: line, extensions: extensions).map(\.formula)
    }

    private static func formulaOccurrences(in line: MarkdownLiveLayout.Line, extensions: MarkdownExtensions) -> [Occurrence] {
        if let block = line.mathBlock, block.isEnabled(extensions) {
            return !block.isEmpty && line.range.location == block.range.location ?
                [Occurrence(offset: line.range.location, formula: block.formula)] : []
        }
        let exclusions = inlineExclusions(in: line, extensions: extensions)
        return inline(in: line, extensions: extensions, excluding: exclusions).map {
            Occurrence(offset: line.range.location + $0.range.location, formula: $0.formula)
        }
    }

    static func inlineExclusions(in line: MarkdownLiveLayout.Line, extensions: MarkdownExtensions) -> [NSRange] {
        line.inline.filter { $0.intent.contains(.code) || $0.image != nil }.map(\.range) +
            MarkdownInlineSyntax.links(line, automatic: extensions.automaticLinks).map(\.range)
    }

    @MainActor
    static func sourceProjection(_ line: MarkdownLiveLayout.Line, size: CGFloat, color: NSColor) -> MarkdownLiveParagraph.Projection {
        .init(text: NSAttributedString(string: line.raw, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: color
        ]), hiddenRanges: [])
    }

    @MainActor
    static func emptyAttachment(size: CGFloat, theme: EditorTheme) -> NSTextAttachment {
        let label = L10n.text("Enter a formula") as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size), .foregroundColor: theme.secondary
        ]
        let labelSize = label.size(withAttributes: attributes)
        let image = NSImage(size: NSSize(width: ceil(labelSize.width) + 24, height: ceil(labelSize.height) + 12),
                            flipped: true) { bounds in
            theme.codeBackground.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
            label.draw(at: NSPoint(x: bounds.minX + 12, y: bounds.minY + 6), withAttributes: attributes)
            return true
        }
        image.accessibilityDescription = label as String
        let attachment = NSTextAttachment()
        attachment.attachmentCell = NSTextAttachmentCell(imageCell: image)
        return attachment
    }

    @MainActor
    static func blockProjection(_ line: MarkdownLiveLayout.Line, block: Block,
                                attachment: NSTextAttachment?) -> MarkdownLiveParagraph.Projection {
        let displaysAttachment = line.range.location == block.range.location && attachment != nil
        let visible = displaysAttachment ? "\u{fffc}" : ""
        let visibleLength = displaysAttachment ? 1 : 0
        let hidden = NSRange(location: visibleLength, length: line.contentLength - visibleLength)
        let newline = (line.raw as NSString).substring(from: line.contentLength)
        let style = NSMutableParagraphStyle()
        if displaysAttachment {
            style.alignment = .center
            style.paragraphSpacingBefore = 7
            style.paragraphSpacing = 7
        } else {
            style.maximumLineHeight = 1
            style.minimumLineHeight = 1
        }
        let output = NSMutableAttributedString(string: visible + String(repeating: "\u{2060}", count: hidden.length) + newline,
                                               attributes: [.font: NSFont.systemFont(ofSize: 1), .paragraphStyle: style])
        if displaysAttachment, let attachment {
            output.addAttribute(.attachment, value: attachment, range: NSRange(location: 0, length: 1))
        }
        return .init(text: output, hiddenRanges: hidden.length > 0 ? [hidden] : [])
    }
}

struct RenderedMath: Sendable {
    let svg: String
    let width: Double
    let height: Double
    let depth: Double
    let fullWidth: Bool
    let bodyWidth: Double
    let labelWidth: Double
    let anchors: [String]
    let references: [String]

    init?(value: JSValue) {
        guard !value.isNull, !value.isUndefined,
              let dictionary = value.toDictionary(),
              let svg = dictionary["svg"] as? String, svg.utf8.count <= 1_048_576,
              let width = dictionary["width"] as? Double, let height = dictionary["height"] as? Double,
              let depth = dictionary["depth"] as? Double, let fullWidth = dictionary["fullWidth"] as? Bool,
              let bodyWidth = dictionary["bodyWidth"] as? Double, let labelWidth = dictionary["labelWidth"] as? Double else { return nil }
        self.svg = svg
        self.width = width
        self.height = height
        self.depth = depth
        self.fullWidth = fullWidth
        self.bodyWidth = bodyWidth
        self.labelWidth = labelWidth
        self.anchors = dictionary["anchors"] as? [String] ?? []
        self.references = dictionary["references"] as? [String] ?? []
    }

    @MainActor
    func attachment(size: CGFloat, maximumWidth: CGFloat, color: NSColor, display: Bool) -> NSTextAttachment? {
        let rgb = color.usingColorSpace(.sRGB) ?? .black
        let hex = String(format: "#%02x%02x%02x", Int(rgb.redComponent * 255 + 0.5),
                         Int(rgb.greenComponent * 255 + 0.5), Int(rgb.blueComponent * 255 + 0.5))
        let scale = min(size, maximumWidth / width, 560 / height)
        guard scale.isFinite, scale > 0 else { return nil }
        let imageWidth = fullWidth ? maximumWidth : width * scale
        var svg = svg.replacingOccurrences(of: "color=\"MATH_TEXT_COLOR\"", with: "color=\"\(hex)\"")
        if fullWidth {
            let ems = imageWidth / scale
            svg = svg.replacingOccurrences(of: "MATH_IMAGE_WIDTH", with: String(ems * 16))
                .replacingOccurrences(of: "MATH_VIEWPORT_WIDTH", with: String(ems * 1000))
                .replacingOccurrences(of: "MATH_CENTER_X", with: String((ems - bodyWidth) * 500))
                .replacingOccurrences(of: "MATH_END_X", with: String((ems - labelWidth) * 1000))
        }
        guard let image = NSImage(data: Data(svg.utf8)) else { return nil }
        image.cacheMode = .never
        image.size = NSSize(width: imageWidth, height: height * scale)
        let attachment = NSTextAttachment()
        let cell = MathAttachmentCell(imageCell: image)
        cell.baseline = display ? 0 : -depth * scale
        attachment.attachmentCell = cell
        return attachment
    }
}

private final class MathAttachmentCell: NSTextAttachmentCell {
    var baseline: CGFloat = 0
    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: baseline) }
}

final class MathRenderEngine: @unchecked Sendable {
    static let shared = MathRenderEngine()
    private let queue = DispatchQueue(label: "local.idraftreed.math", qos: .userInitiated)
    private var context: JSContext?
    private var initialized = false
    private var idle: DispatchWorkItem?

    // The lock covers only cache bookkeeping. JavaScript never runs under it.
    enum CachedFormula { case rendered(RenderedMath), failed }
    private let cacheLock = NSLock()
    private var entries: [MathFormula: CachedFormula] = [:]
    private var order: [MathFormula] = []
    private var bytes = 0

    func cachedFormula(_ formula: MathFormula) -> CachedFormula? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return entries[formula]
    }

    func render(_ formulas: [MathFormula]) -> [MathFormula: RenderedMath] {
        queue.sync { renderOnQueue(formulas) }
    }

    @discardableResult
    func request(_ formulas: [MathFormula], completion: @escaping @MainActor ([MathFormula: RenderedMath]) -> Void) -> DispatchWorkItem {
        let work = DispatchWorkItem {
            let result = self.renderOnQueue(formulas)
            DispatchQueue.main.async { completion(result) }
        }
        queue.async(execute: work)
        return work
    }

    func render(_ document: MarkdownMath.EquationDocument) -> [Int: RenderedMath] {
        queue.sync { renderDocumentOnQueue(document) }
    }

    @discardableResult
    func request(_ document: MarkdownMath.EquationDocument, completion: @escaping @MainActor ([Int: RenderedMath]) -> Void) -> DispatchWorkItem {
        let work = DispatchWorkItem {
            let result = self.renderDocumentOnQueue(document)
            DispatchQueue.main.async { completion(result) }
        }
        queue.async(execute: work)
        return work
    }

    private func renderDocumentOnQueue(_ document: MarkdownMath.EquationDocument) -> [Int: RenderedMath] {
        let inputs: [[String: Any]] = document.occurrences.map {
            ["source": $0.formula.tex, "display": $0.formula.display]
        }
        guard let array = renderer("renderMarkdownMathDocument")?.call(withArguments: [inputs, document.numbering.rawValue]),
              array.isArray else { return [:] }
        var result: [Int: RenderedMath] = [:]
        var resultBytes = 0
        for (index, occurrence) in document.occurrences.enumerated() {
            if let value = array.objectAtIndexedSubscript(index), let rendered = RenderedMath(value: value) {
                resultBytes += rendered.svg.utf8.count
                if resultBytes > 12 * 1024 * 1024 { break }
                result[occurrence.offset] = rendered
            }
        }
        return result
    }

    private func renderOnQueue(_ formulas: [MathFormula]) -> [MathFormula: RenderedMath] {
        var results: [MathFormula: RenderedMath] = [:]
        var resultBytes = 0
        for formula in formulas {
            let geometry: RenderedMath?
            if let entry = cachedFormula(formula) {
                if case let .rendered(cached) = entry { geometry = cached } else { geometry = nil }
            } else {
                let result = typeset(formula)
                geometry = result.map { $0.svg.utf8.count <= 12 * 1024 * 1024 } == true ? result : nil
                cache(geometry, for: formula)
            }
            guard let geometry else { continue }
            resultBytes += geometry.svg.utf8.count
            if resultBytes > 12 * 1024 * 1024 { break }
            results[formula] = geometry
        }
        return results
    }

    private func typeset(_ formula: MathFormula) -> RenderedMath? {
        guard (1...MathFormula.maximumLength).contains(formula.tex.utf16.count),
              let value = renderer("renderMarkdownMath")?.call(withArguments: [formula.tex, formula.display]) else { return nil }
        return RenderedMath(value: value)
    }

    private func renderer(_ name: String) -> JSValue? {
        if !initialized {
            initialized = true
            if let url = Bundle.main.url(forResource: "mathjax-svg", withExtension: "js", subdirectory: "Math"),
               let script = try? String(contentsOf: url, encoding: .utf8), let context = JSContext() {
                context.evaluateScript(script, withSourceURL: url)
                self.context = context
            }
        }
        guard let context else { return nil }
        idle?.cancel()
        let release = DispatchWorkItem { [weak self] in
            self?.context = nil
            self?.initialized = false
            self?.idle = nil
        }
        idle = release
        queue.asyncAfter(deadline: .now() + 25, execute: release)
        return context.objectForKeyedSubscript(name)
    }

    private func cache(_ render: RenderedMath?, for formula: MathFormula) {
        let newBytes = render?.svg.utf8.count ?? 0
        cacheLock.lock()
        defer { cacheLock.unlock() }
        while order.count >= 256 || bytes + newBytes > 12 * 1024 * 1024 {
            let oldest = order.removeFirst()
            if case let .rendered(previous) = entries.removeValue(forKey: oldest) { bytes -= previous.svg.utf8.count }
        }
        order.append(formula)
        entries[formula] = render.map(CachedFormula.rendered) ?? .failed
        bytes += newBytes
    }
}
