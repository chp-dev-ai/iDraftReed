import AppKit

enum PDFPaper: String, CaseIterable, Codable {
    case a4 = "A4", letter = "US Letter"
    var title: String { L10n.text(rawValue) }

    var size: NSSize {
        switch self {
        case .a4: NSSize(width: 595.276, height: 841.89)
        case .letter: NSSize(width: 612, height: 792)
        }
    }
}

@MainActor
enum PDFExport {
    private static let hanCharacters = try! NSRegularExpression(pattern: #"\p{Han}+"#)

    static func data(source: String, title: String, documentURL: URL?, paper: PDFPaper, landscape: Bool) throws -> Data {
        let printInfo = NSPrintInfo(dictionary: [:])
        printInfo.paperSize = paper.size
        printInfo.orientation = landscape ? .landscape : .portrait
        printInfo.topMargin = 45
        printInfo.bottomMargin = 45
        printInfo.leftMargin = 48
        printInfo.rightMargin = 48
        printInfo.isHorizontallyCentered = false
        printInfo.isVerticallyCentered = false
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        let width = printInfo.paperSize.width - printInfo.leftMargin - printInfo.rightMargin

        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 240))
        let appearance = NSAppearance(named: .aqua)
        view.appearance = appearance
        view.isEditable = false
        view.isVerticallyResizable = true
        view.textContainerInset = .zero
        view.maxSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        guard let container = view.textContainer, let manager = view.layoutManager else {
            throw CocoaError(.fileWriteUnknown)
        }
        container.widthTracksTextView = false
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        let content = NSMutableAttributedString()
        let layout = MarkdownLiveLayout(source)
        let extensions = AppPreferences.markdownExtensions
        let lines = layout.lines.values.sorted(by: { $0.range.location < $1.range.location })
        let equationDocument = MarkdownMath.equationDocument(in: layout.lines, source: source, extensions: extensions)
        let equations = equationDocument.map { MathRenderEngine.shared.render($0) }
        var seenFormulas: Set<MathFormula> = []
        var inputs: [MathFormula] = []
        if equations == nil {
            collect: for line in lines {
                for formula in MarkdownMath.formulaInputs(in: line, extensions: extensions) where seenFormulas.insert(formula).inserted {
                    inputs.append(formula)
                    if inputs.count == 160 { break collect }
                }
            }
        }
        let math = inputs.isEmpty ? [:] : MathRenderEngine.shared.render(inputs)
        let diagramSources = AppPreferences.rendersMermaid
            ? lines.compactMap { line -> String? in
                guard let diagram = line.diagram, line.range.location == diagram.opening else { return nil }
                return diagram.source
            }
            : []
        let mermaidImages = diagramSources.isEmpty ? [:] : MermaidPreview.shared.renderSync(sources: diagramSources).images
        func geometry(_ formula: MathFormula, offset: Int) -> RenderedMath? {
            if let equations { return equations[offset] }
            return math[formula]
        }
        var images: [URL: NSImage] = [:]
        var attempts: Set<URL> = []
        let ruleImage = NSImage(size: NSSize(width: width - 12, height: 11), flipped: false) { bounds in
            NSColor(white: 0.65, alpha: 1).setFill()
            NSRect(x: bounds.minX, y: bounds.midY, width: bounds.width, height: 1).fill()
            return true
        }
        let buildContent = {
            for line in lines {
                if let block = line.mathBlock, block.isEnabled(extensions) {
                    if block.isEmpty { continue }
                    if let geometry = geometry(block.formula, offset: block.range.location) {
                        if line.range.location == block.range.location,
                           let attachment = geometry.attachment(size: 12, maximumWidth: width - 12, color: .black, display: true) {
                            let projection = MarkdownMath.blockProjection(line, block: block, attachment: attachment)
                            let output = NSMutableAttributedString(attributedString: projection.text)
                            for hidden in projection.hiddenRanges.reversed() { output.deleteCharacters(in: hidden) }
                            content.append(output)
                        }
                    } else {
                        content.append(MarkdownMath.sourceProjection(line, size: 12, color: .black).text)
                    }
                    continue
                }
                if let diagram = line.diagram, AppPreferences.rendersMermaid,
                   let source = diagram.source, let image = mermaidImages[source] {
                    if line.range.location == diagram.opening {
                        let scale = min(1, (width - 12) / image.size.width, 660 / image.size.height)
                        let sized = NSImage(size: NSSize(width: image.size.width * scale, height: image.size.height * scale))
                        for rep in image.representations { sized.addRepresentation(rep) }
                        let attachment = NSTextAttachment()
                        attachment.attachmentCell = NSTextAttachmentCell(imageCell: sized)
                        let paragraph = NSMutableParagraphStyle()
                        paragraph.paragraphSpacingBefore = 8
                        paragraph.paragraphSpacing = 8
                        let attr = NSMutableAttributedString(attachment: attachment)
                        attr.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: attr.length))
                        attr.append(NSAttributedString(string: "\n"))
                        content.append(attr)
                    }
                    continue
                }
                if line.role == .rule {
                    let attachment = NSTextAttachment()
                    attachment.attachmentCell = NSTextAttachmentCell(imageCell: ruleImage)
                    content.append(NSAttributedString(attachment: attachment))
                    content.append(NSAttributedString(string: "\n"))
                    continue
                }
                let projected = MarkdownLiveParagraph.project(line, size: 12, theme: .native, tableWidth: width - 10,
                    extensions: extensions, image: { reference in
                        guard let file = MarkdownImagePreview.localFile(for: reference, document: documentURL) else { return nil }
                        if images[file] == nil, attempts.count < 32, attempts.insert(file).inserted,
                           let thumbnail = MarkdownImagePreview.thumbnail(for: file) {
                            let w = CGFloat(thumbnail.width)
                            let h = CGFloat(thumbnail.height)
                            let scale = min(1, (width - 16) / w, 320 / h)
                            images[file] = NSImage(cgImage: thumbnail, size: NSSize(width: w * scale, height: h * scale))
                        }
                        guard let image = images[file] else { return nil }
                        let attachment = NSTextAttachment()
                        attachment.attachmentCell = NSTextAttachmentCell(imageCell: image)
                        return attachment
                    }, math: { span, size in
                        geometry(span.formula, offset: line.range.location + span.range.location)?
                            .attachment(size: size, maximumWidth: width - 12, color: .black, display: false)
                    })
                let lineText = NSMutableAttributedString(attributedString: projected.text)
                for hidden in projected.hiddenRanges.reversed() { lineText.deleteCharacters(in: hidden) }
                for link in MarkdownInlineSyntax.links(line, automatic: extensions.automaticLinks) {
                    guard let scheme = link.url.scheme, ["http", "https", "mailto"].contains(scheme),
                          NSMaxRange(link.label) <= projected.text.length else { continue }
                    let prefix = NSRange(location: 0, length: link.label.location)
                    let hiddenBefore = projected.hiddenRanges.reduce(0) { $0 + NSIntersectionRange($1, prefix).length }
                    let hiddenInLabel = projected.hiddenRanges.reduce(0) { $0 + NSIntersectionRange($1, link.label).length }
                    let label = NSRange(location: link.label.location - hiddenBefore, length: link.label.length - hiddenInLabel)
                    if label.length > 0 { lineText.addAttribute(.link, value: link.url, range: label) }
                }
                content.append(lineText)
            }
        }
        if let appearance { appearance.performAsCurrentDrawingAppearance(buildContent) } else { buildContent() }
        if content.length == 0 {
            content.append(NSAttributedString(string: source.isEmpty ? " " : source, attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        }
        setSearchableChineseFont(in: content)
        view.textStorage?.setAttributedString(content)
        manager.ensureLayout(for: container)
        view.setFrameSize(NSSize(width: width, height: max(18, ceil(manager.usedRect(for: container).maxY) + 2)))

        let output = FileManager.default.temporaryDirectory.appendingPathComponent("iDraftReed-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: output) }
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = output
        let operation = NSPrintOperation(view: view, printInfo: printInfo)
        operation.jobTitle = title
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        guard operation.run() else {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: L10n.text("Could not create the PDF.")
            ])
        }
        return try Data(contentsOf: output)
    }

    private static func setSearchableChineseFont(in text: NSMutableAttributedString) {
        let matches = hanCharacters.matches(in: text.string, range: NSRange(location: 0, length: text.length))
        for match in matches {
            text.enumerateAttribute(.font, in: match.range) { value, range, _ in
                let existing = value as? NSFont ?? .systemFont(ofSize: 12)
                let bold = NSFontManager.shared.traits(of: existing).contains(.boldFontMask)
                let preferred = bold ? "HiraginoSansGB-W6" : "HiraginoSansGB-W3"
                // Quartz can encode some PingFang glyphs as Kangxi radicals in searchable PDF text.
                if let font = NSFont(name: preferred, size: existing.pointSize) ??
                    NSFont(name: "HiraginoSansGB-W3", size: existing.pointSize) {
                    text.addAttribute(.font, value: font, range: range)
                }
            }
        }
    }
}
