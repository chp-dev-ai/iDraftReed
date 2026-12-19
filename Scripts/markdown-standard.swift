import AppKit

private struct Example: Decodable {
    let example: Int
    let markdown: String

    static func gfm(in page: String) throws -> [Example] {
        let pattern = #"<div class="example" id="example-(\d+)">.*?<code class="language-markdown">(.*?)</code>"#
        let regex = try NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators)
        let source = page as NSString
        return regex.matches(in: page, range: NSRange(location: 0, length: source.length)).compactMap { match in
            guard let number = Int(source.substring(with: match.range(at: 1))) else { return nil }
            let markup = source.substring(with: match.range(at: 2))
            let unwrapped = markup.replacingOccurrences(of: #"</?span\b[^>]*>"#, with: "", options: .regularExpression)
            let input = unwrapped
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&amp;", with: "&")
            return Example(example: number, markdown: input)
        }
    }
}

private typealias Line = MarkdownLiveLayout.Line

private func projection(_ line: Line) -> NSAttributedString {
    MarkdownLiveParagraph.project(line, size: 14, theme: .native).text
}

private func visible(_ line: Line) -> String {
    projection(line).string
        .replacingOccurrences(of: "\u{2060}", with: "")
        .trimmingCharacters(in: .newlines)
}

private struct SemanticCase {
    let number: Int
    let expectation: String
    let accepts: ([Line]) -> Bool

    init(_ number: Int, _ expectation: String, _ accepts: @escaping ([Line]) -> Bool) {
        self.number = number
        self.expectation = expectation
        self.accepts = accepts
    }
}

@main private struct MarkdownStandard {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        AppPreferences.registerDefaults()
        if Array(CommandLine.arguments.dropFirst()) == ["--offline"] {
            let samplesPassed = try sampleFiles()
            let checksPassed = localChecks()
            if !samplesPassed || !checksPassed { exit(1) }
            return
        }
        guard CommandLine.arguments.count == 3 else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let commonData = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let gfmPage = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
        guard gfmPage.contains("Version 0.29-gfm") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let common = try JSONDecoder().decode([Example].self, from: commonData)
        let gfm = try Example.gfm(in: gfmPage)
        guard common.map(\.example) == Array(1...652), gfm.map(\.example) == Array(1...677) else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let commonPassed = run("CM", examples: common, cases: commonCases)
        let gfmPassed = run("GFM", examples: gfm, cases: gfmCases)
        let rulesPassed = drawThematicBreaks(common[42])
        print("\(rulesPassed ? "PASS" : "FAIL") CM-43-VIEW thematic breaks keep the margins in narrow and wide viewports")
        let editingPassed = try editTable(gfm[197])
        print("\(editingPassed ? "PASS" : "FAIL") GFM-198-EDIT edit, undo, redo and safe save/reopen")
        let reflowPassed = try reflowBesideWideTable()
        print("\(reflowPassed ? "PASS" : "FAIL") APP-REFLOW prose and wide tables fit the editor viewport")
        let formulaInputPassed = try blockInput(.mathBlock)
        print("\(formulaInputPassed ? "PASS" : "FAIL") APP-MATH-INPUT successive keystrokes stay between the formula delimiters")
        let tableInputPassed = try blockInput(.table)
        print("\(tableInputPassed ? "PASS" : "FAIL") APP-CELL-INPUT clicking the empty second cell edits that column")
        let tableProjectionPassed = try tableInputKeepsProjection(wrapped: false) && tableInputKeepsProjection(wrapped: true)
        print("\(tableProjectionPassed ? "PASS" : "FAIL") APP-TABLE-INPUT-PROJECTION typing and deletion preserve the edited row and following rows before layout catches up")
        let tableNavigationPassed = try tableKeyboardNavigation(wrapped: false) && tableKeyboardNavigation(wrapped: true)
        print("\(tableNavigationPassed ? "PASS" : "FAIL") APP-TABLE-TAB cell navigation, last-cell row insertion, immediate typing and undo")
        let omittedCellsPassed = try tabIntoOmittedCells(wrapped: false) && tabIntoOmittedCells(wrapped: true)
        print("\(omittedCellsPassed ? "PASS" : "FAIL") APP-TABLE-TAB-OMITTED Tab and Shift+Tab reach omitted cells")
        let tableQuickActionsPassed = try tableQuickActions()
        print("\(tableQuickActionsPassed ? "PASS" : "FAIL") APP-TABLE-TOOLBAR inserts and deletes rows and columns at the current cell")
        let edgeInsertPassed = try tableEdgeInsert(wrapped: false) && tableEdgeInsert(wrapped: true)
        print("\(edgeInsertPassed ? "PASS" : "FAIL") APP-TABLE-EDGE hover buttons append with immediate layout and undo")
        let checksPassed = localChecks()
        if !commonPassed || !gfmPassed || !rulesPassed || !editingPassed || !reflowPassed ||
            !formulaInputPassed || !tableInputPassed || !tableProjectionPassed || !tableNavigationPassed ||
            !omittedCellsPassed || !tableQuickActionsPassed || !edgeInsertPassed || !checksPassed { exit(1) }
    }

    // Shared with the full suite. These checks need no network, windows or user input.
    @MainActor private static func localChecks() -> Bool {
        let columnsPassed = tableColumnWidths()
        print("\(columnsPassed ? "PASS" : "FAIL") APP-TABLE-WIDTH longer cells use shared width without expanding the table")
        let linksPassed = wrappedTableLinks()
        print("\(linksPassed ? "PASS" : "FAIL") APP-TABLE-LINKS wrapped cells keep separate link regions")
        let insertionPassed = insertedBlockTemplates()
        print("\(insertionPassed ? "PASS" : "FAIL") APP-INSERT-BLOCKS empty table cells and formula bodies have editable positions")
        let adjacentTablePassed = adjacentTableSourcePositions()
        print("\(adjacentTablePassed ? "PASS" : "FAIL") APP-TABLE-ADJACENT-PROSE keeps table headers, prose links and heading offsets")
        let codeDetectionPassed = detectsCodeLanguages()
        print("\(codeDetectionPassed ? "PASS" : "FAIL") APP-CODE-LANGUAGE detects unlabelled fences and preserves explicit or ambiguous input")
        let listEmphasisPassed = listContinuationEmphasis()
        print("\(listEmphasisPassed ? "PASS" : "FAIL") APP-LIST-EMPHASIS list continuations hide parsed delimiters and keep literal ones")
        let sparsePassed = sparseReferenceInvalidation()
        print("\(sparsePassed ? "PASS" : "FAIL") APP-SPARSE-INVALIDATION distant references keep separate ranges")
        let cachePassed = directoryCacheInvalidation()
        print("\(cachePassed ? "PASS" : "FAIL") APP-DIRECTORY-CACHE in-flight refresh and unrelated root isolation")
        let lineBreakPassed = lineBreakTags()
        print("\(lineBreakPassed ? "PASS" : "FAIL") APP-LINE-BREAKS <br> tags render as line breaks while preserving source and code")
        return columnsPassed && linksPassed && insertionPassed && adjacentTablePassed &&
            codeDetectionPassed && listEmphasisPassed && sparsePassed && cachePassed && lineBreakPassed
    }

    @MainActor private static func lineBreakTags() -> Bool {
        let sample = "风险：1、升级一轮测试工作量超出预期，已占用部分客户问题处理时间。<br>2、DBU 7 节点升级时间紧迫，引擎升级副本保留测试待下周开展。<br>应对措施：优先闭环 DBU 7 节点升级，下周集中推进升级测试执行与缺陷修复。"
        let expectedVisible = "风险：1、升级一轮测试工作量超出预期，已占用部分客户问题处理时间。\u{2028}2、DBU 7 节点升级时间紧迫，引擎升级副本保留测试待下周开展。\u{2028}应对措施：优先闭环 DBU 7 节点升级，下周集中推进升级测试执行与缺陷修复。"
        let layout = MarkdownLiveLayout(sample)
        guard let line = layout.lines[0] else { return false }
        let projected = MarkdownLiveParagraph.project(line, size: 14, theme: .native)
        guard projected.text.length == line.raw.utf16.count,
              visible(line) == expectedVisible,
              projected.hiddenRanges.count == 2 else { return false }

        let variants = "a<br>b<br/>c<br />d<BR>e"
        guard let variantLine = MarkdownLiveLayout(variants).lines[0],
              visible(variantLine) == "a\u{2028}b\u{2028}c\u{2028}d\u{2028}e" else { return false }

        let literalCases = "escaped \\<br> and inline `<br>`\n```\n<br>\n```\n"
        let literalLayout = MarkdownLiveLayout(literalCases)
        guard let literalFirst = literalLayout.lines[0],
              visible(literalFirst) == "escaped <br> and inline <br>",
              let codeLine = literalLayout.lines[(literalCases as NSString).range(of: "<br>\n```").location],
              visible(codeLine) == "<br>" else { return false }

        guard MarkdownClipboard.html(for: "a<br>b `<br>`") == "a<br>b <code>&lt;br&gt;</code>",
              MarkdownClipboard.html(for: "a<br>b\n\nc") == "<p>a<br>b</p>\n<p>c</p>\n",
              MarkdownClipboard.plainText(for: "a<br/>b `<br>`") == "a\nb <br>" else { return false }

        let document = MarkdownDocument()
        do {
            try document.read(from: Data(sample.utf8), ofType: "Markdown")
        } catch {
            return false
        }
        document.makeWindowControllers()
        defer { document.close() }
        func findEditor(in view: NSView) -> MarkdownTextView? {
            (view as? MarkdownTextView) ?? view.subviews.lazy.compactMap(findEditor(in:)).first
        }
        guard let window = document.windowForSheet, let view = window.contentView,
              let editor = findEditor(in: view), let manager = editor.textLayoutManager,
              let storage = manager.textContentManager else { return false }
        window.setContentSize(NSSize(width: 900, height: 400))
        window.makeKeyAndOrderFront(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.18))
        manager.ensureLayout(for: storage.documentRange)
        guard let fragment = manager.textLayoutFragment(for: storage.documentRange.location),
              fragment.textLineFragments.count >= 3 else { return false }

        let nsSample = sample as NSString
        let firstBreak = nsSample.range(of: "<br>")
        let afterBreak = NSMaxRange(firstBreak)
        editor.setSelectedRange(NSRange(location: afterBreak, length: 0))
        editor.deleteBackward(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        guard editor.string == nsSample.replacingCharacters(in: firstBreak, with: ""),
              editor.selectedRange() == NSRange(location: firstBreak.location, length: 0) else { return false }

        editor.undoManager?.undo()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        guard editor.string == sample else { return false }

        editor.setSelectedRange(NSRange(location: firstBreak.location + 1, length: 0))
        editor.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        guard editor.string == nsSample.replacingCharacters(in: NSRange(location: afterBreak, length: 0), with: "X") else { return false }

        editor.undoManager?.undo()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        editor.setSelectedRange(NSRange(location: firstBreak.location, length: 0))
        editor.deleteForward(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        guard editor.string == nsSample.replacingCharacters(in: firstBreak, with: "") else { return false }

        let tableDoc = MarkdownDocument()
        do {
            try tableDoc.read(from: Data("| 列1 | 列2 |\n| --- | --- |\n| 甲 | 乙 |\n".utf8), ofType: "Markdown")
        } catch {
            return false
        }
        tableDoc.makeWindowControllers()
        defer { tableDoc.close() }
        guard let tableWindow = tableDoc.windowForSheet, let tableView = tableWindow.contentView,
              let tableEditor = findEditor(in: tableView) else { return false }
        tableWindow.setContentSize(NSSize(width: 800, height: 400))
        tableWindow.makeKeyAndOrderFront(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.12))
        let cellEnd = NSMaxRange((tableEditor.string as NSString).range(of: "甲"))
        tableEditor.setSelectedRange(NSRange(location: cellEnd, length: 0))
        let caretBefore = tableEditor.firstRect(forCharacterRange: tableEditor.selectedRange(), actualRange: nil)
        tableEditor.insertNewline(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        guard tableEditor.string == "| 列1 | 列2 |\n| --- | --- |\n| 甲<br> | 乙 |\n" else { return false }
        let caretAfter = tableEditor.firstRect(forCharacterRange: tableEditor.selectedRange(), actualRange: nil)
        guard caretAfter.minY < caretBefore.minY, caretAfter.minX < caretBefore.minX else { return false }
        tableEditor.insertText("新行", replacementRange: NSRange(location: NSNotFound, length: 0))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        guard tableEditor.string == "| 列1 | 列2 |\n| --- | --- |\n| 甲<br>新行 | 乙 |\n" else { return false }
        let caretLine2 = tableEditor.firstRect(forCharacterRange: tableEditor.selectedRange(), actualRange: nil)
        tableEditor.insertNewline(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        guard tableEditor.string == "| 列1 | 列2 |\n| --- | --- |\n| 甲<br>新行<br> | 乙 |\n" else { return false }
        let caretLine3 = tableEditor.firstRect(forCharacterRange: tableEditor.selectedRange(), actualRange: nil)
        guard caretLine3.minY < caretLine2.minY, caretLine3.minX < caretLine2.minX else { return false }
        guard let threeLineRow = MarkdownLiveLayout(tableEditor.string).lines.values.first(where: { $0.role == .table(false) }) else {
            return false
        }
        let threeLineProj = MarkdownLiveParagraph.project(threeLineRow, size: 14, theme: .native, tableWidth: 700)
        guard threeLineProj.text.length > 0,
              let threeAttach = threeLineProj.text.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment,
              MarkdownWrappedTableRow.cell(for: threeAttach) != nil else { return false }
        let twoLineProj = MarkdownLiveParagraph.project(
            MarkdownLiveLayout("| 列1 | 列2 |\n| --- | --- |\n| 甲<br>新行 | 乙 |\n").lines.values.first(where: { $0.role == .table(false) })!,
            size: 14, theme: .native, tableWidth: 700)
        guard let twoAttach = twoLineProj.text.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment,
              MarkdownWrappedTableRow.cell(for: twoAttach) != nil else { return false }
        let font = NSFont.monospacedSystemFont(ofSize: 14 * 0.95, weight: .regular)
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        guard abs((threeAttach.bounds.height - twoAttach.bounds.height) - lineHeight) <= 1 else { return false }
        tableEditor.undoManager?.undo()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        guard let rowLine = MarkdownLiveLayout(tableEditor.string).lines.values.first(where: { $0.role == .table(false) }) else {
            return false
        }
        let rowProjection = MarkdownLiveParagraph.project(rowLine, size: 14, theme: .native, tableWidth: 700)
        guard rowProjection.text.length > 0,
              let attachment = rowProjection.text.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment,
              let wrapped = MarkdownWrappedTableRow.cell(for: attachment),
              wrapped.visibleText(column: 0, range: NSRange(location: 0, length: "甲<br>新行".utf16.count)) == "甲\u{2028}新行" else {
            return false
        }
        let beforeNew = (tableEditor.string as NSString).range(of: "新行").location
        tableEditor.setSelectedRange(NSRange(location: beforeNew, length: 0))
        tableEditor.deleteBackward(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        guard tableEditor.string == "| 列1 | 列2 |\n| --- | --- |\n| 甲新行 | 乙 |\n" else { return false }

        // T-02, T-03, T-04, T-06, T-07: vertical navigation, pipe escaping, compound deletion, padding Enter, units
        tableEditor.setSelectedRange(NSRange(location: (tableEditor.string as NSString).range(of: "新行").location, length: 0))
        tableEditor.insertText("|", replacementRange: NSRange(location: NSNotFound, length: 0))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        guard tableEditor.string == "| 列1 | 列2 |\n| --- | --- |\n| 甲\\|新行 | 乙 |\n" else { return false }

        tableEditor.deleteToBeginningOfLine(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        guard tableEditor.string == "| 列1 | 列2 |\n| --- | --- |\n| 新行 | 乙 |\n" else { return false }

        // T-02: vertical navigation inside multi-line cell
        tableEditor.setSelectedRange(NSRange(location: NSMaxRange((tableEditor.string as NSString).range(of: "新行")), length: 0))
        tableEditor.insertNewline(nil)
        tableEditor.insertText("二行", replacementRange: NSRange(location: NSNotFound, length: 0))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        let caretRow2Line2 = tableEditor.firstRect(forCharacterRange: tableEditor.selectedRange(), actualRange: nil)
        tableEditor.moveUp(nil)
        let caretRow2Line1 = tableEditor.firstRect(forCharacterRange: tableEditor.selectedRange(), actualRange: nil)
        guard caretRow2Line1.minY > caretRow2Line2.minY else { return false }
        tableEditor.moveUp(nil)
        let caretRow1 = tableEditor.firstRect(forCharacterRange: tableEditor.selectedRange(), actualRange: nil)
        guard caretRow1.minY > caretRow2Line1.minY else { return false }

        // T-07: column units split by <br>
        let brTableLayout = MarkdownLiveLayout("| A | B |\n| --- | --- |\n| 甲<br>乙 | 丙 |\n")
        guard brTableLayout.lines[0]?.table?.columns[0].units == 4 else { return false }

        // D-01, D-02, D-05: multi-line list edit, mid-line list split, indent, prose with '|'
        if let proseEdit = MarkdownEditingContext(source: "A | B\nC | D\n", selection: NSRange(location: 0, length: 9))?
            .edit(for: .unorderedList) {
            guard proseEdit.replacement == "- A | B\n- C | D\n" else { return false }
        } else { return false }
        if let splitEdit = MarkdownEditingContext.continueLine(in: "- abcd", at: 4) {
            guard splitEdit.replacement == "\n- " else { return false }
        } else { return false }
        if let indentEdit = MarkdownEditingContext.indentList(in: "- item", at: NSRange(location: 3, length: 0), indent: true) {
            guard indentEdit.replacement == "  " else { return false }
        } else { return false }

        return true
    }

    private static func sampleFiles() throws -> Bool {
        let root = URL(fileURLWithPath: "doc/markdown-tests", isDirectory: true)
        let samples = ["markdown-samples.md", "advanced-samples.md", "mermaid-complex.md",
                       "unclosed-fence.md", "workspace/utf8-bom-crlf.md", "workspace/mixed-newlines.md"]
        for sample in samples {
            let data = try Data(contentsOf: root.appendingPathComponent(sample))
            let file = try MarkdownFile(data: data)
            guard try file.encoded() == data else {
                print("FAIL source bytes changed in \(sample)")
                return false
            }
            let layout = MarkdownLiveLayout(file.text)
            guard layout.length == file.text.utf16.count,
                  sample != "markdown-samples.md" || (layout.hasTables && layout.hasDiagrams && !layout.headings.isEmpty),
                  sample != "workspace/utf8-bom-crlf.md" || (data.starts(with: [0xef, 0xbb, 0xbf]) && file.lineEnding == .crlf),
                  sample != "workspace/mixed-newlines.md" || file.hasMixedLineEndings else {
                print("FAIL unexpected layout or encoding in \(sample)")
                return false
            }
            print("PASS source round trip and layout for \(sample)")
        }
        return true
    }

    private static func adjacentTableSourcePositions() -> Bool {
        let source = """
        # 开头

        说明里的[正文链接](https://example.org/prose)
        表格备注
        | [甲](https://example.org/table) | **乙** |
        | :--- | ---: |
        | 一 | 二 |

        第二张表
        | 丙 | 丁 |
        | --- | --- |
        | 三 | 四 |

        ```
        | 代码 | 示例 |
        | --- | --- |
        ```

        ## 后续标题

        """
        let text = source as NSString
        let layout = MarkdownLiveLayout(source)
        let headers = layout.lines.values.filter { $0.role == .table(true) }.sorted { $0.range.location < $1.range.location }
        guard headers.count == 2,
              headers[0].range.location == text.range(of: "| [甲]").location,
              headers[1].range.location == text.range(of: "| 丙").location,
              headers[0].table?.columns.map(\.alignment) == [.left, .right],
              layout.lines[text.range(of: "| 代码").location]?.role == .code,
              layout.headings.last?.offset == text.range(of: "后续标题").location,
              let paragraph = layout.lines[text.range(of: "说明里的").location] else { return false }
        let proseLinks = MarkdownInlineSyntax.links(paragraph, automatic: false)
        let headerLinks = MarkdownInlineSyntax.links(headers[0], automatic: false)
        return proseLinks.map(\.url.absoluteString) == ["https://example.org/prose"] &&
            headerLinks.map(\.url.absoluteString) == ["https://example.org/table"] &&
            headers[0].inline.contains { $0.intent.contains(.stronglyEmphasized) }
    }

    private static func detectsCodeLanguages() -> Bool {
        let cases: [(String, String)] = [
            ("cpp", "#include <stdio.h>\n#include <iostream>\nstd::cout << 42;"),
            ("c", "#include <stdio.h>\nint main(void) { return 0; }"),
            ("python", "def answer():\n    return 42"),
            ("go", "package main\nfunc main() { fmt.Println(42) }"),
            ("javascript", "const answer = () => 42;\nconsole.log(answer());"),
            ("json", "{\"答案\": 42}"),
            ("sql", "SELECT id\nFROM items\nWHERE id = 42;"),
            ("dockerfile", "FROM alpine:3.22\nRUN echo 42")
        ]
        for (language, code) in cases {
            let source = "```\n\(code)\n```\n"
            let layout = MarkdownLiveLayout(source)
            guard let opening = layout.lines[0], opening.inferredCodeLanguage == language,
                  opening.raw == "```\n",
                  layout.lines.values.contains(where: { !$0.codeTokens.isEmpty }) else {
                print("FAIL APP-CODE-DETECTION expected=\(language) actual=\(layout.lines[0]?.inferredCodeLanguage ?? "none")")
                return false
            }
            let paragraph = MarkdownLiveParagraph.project(opening, size: 14, theme: .github)
            guard paragraph.text.length == opening.raw.utf16.count,
                  (paragraph.text.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)?.attachmentCell != nil,
                  MarkdownLiveParagraph.project(opening, size: 14, theme: .github, showFence: true).text.string == opening.raw
            else { return false }
        }

        let ambiguous = ["return 42;", "int main() { return 0; }", "const query = \"SELECT id FROM table\";",
                         "interface Config { name: string }\nconsole.log('typed')", "FROM a"]
        guard ambiguous.allSatisfy({ MarkdownLiveLayout("```\n\($0)\n```").lines[0]?.inferredCodeLanguage == nil }),
              MarkdownLiveLayout("```custom\nSELECT id FROM items\n```").lines[0]?.inferredCodeLanguage == nil,
              CodeLanguageDetector.language(for: "{\"value\": 42}", complete: false) == nil else { return false }

        let before = MarkdownLiveLayout("```\nreturn 42\n```")
        let after = MarkdownLiveLayout("```\nprint(None)\ndef f():\n    pass\n```")
        return after.changedParagraphs(from: before).contains { $0.location == 0 }
    }

    @MainActor private static func blockInput(_ command: MarkdownCommand) throws -> Bool {
        let document = MarkdownDocument()
        try document.read(from: Data("正文。\n".utf8), ofType: "Markdown")
        document.makeWindowControllers()
        defer { document.close() }
        func findEditor(in view: NSView) -> MarkdownTextView? {
            (view as? MarkdownTextView) ?? view.subviews.lazy.compactMap(findEditor(in:)).first
        }
        guard let window = document.windowForSheet, let view = window.contentView,
              let editor = findEditor(in: view), let manager = editor.textLayoutManager,
              let storage = manager.textContentManager else { return false }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(editor)
        let menu = MarkdownTextView.commandMenu(.insert, target: editor, context: editor.editingContext)
        guard let item = menu.items.first(where: { $0.title == command.title }), item.isEnabled,
              let action = item.action, NSApp.sendAction(action, to: item.target, from: item) else { return false }
        func settle() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.18)) }
        func type(_ text: String) {
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            settle()
        }
        settle()
        if case .mathBlock = command {
            for character in ["x", "^", "2"] { type(character) }
            editor.insertNewline(nil)
            settle()
            type("y")
            return editor.string.contains("$$\nx^2\ny\n$$")
        }
        guard let row = MarkdownLiveLayout(editor.string).lines.values.first(where: { $0.role == .table(false) }),
              let table = row.table, table.cells.count >= 2,
              let location = storage.location(storage.documentRange.location, offsetBy: row.range.location) else { return false }
        manager.ensureLayout(for: storage.documentRange)
        guard let fragment = manager.textLayoutFragment(for: location) else { return false }
        let geometry = MarkdownTableGeometry(columns: table.columns, size: CGFloat(AppPreferences.editorFontSize),
                                             filling: editor.tableFitWidth)
        let edges = geometry.columnEdges
        let origin = editor.textContainerOrigin
        let point = editor.convert(NSPoint(
            x: origin.x + (editor.textContainer?.lineFragmentPadding ?? 0) + (edges[1] + edges[2]) / 2,
            y: origin.y + fragment.layoutFragmentFrame.midY
        ), to: nil)
        func mouse(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                               clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        }
        guard let down = mouse(.leftMouseDown), let up = mouse(.leftMouseUp) else { return false }
        NSApp.postEvent(up, atStart: true)
        editor.mouseDown(with: down)
        settle()
        guard editor.activeTable?.table.column == 1 else { return false }
        type("乙")
        let cells = MarkdownLiveLayout(editor.string).lines[row.range.location]?.table?.cells
        return cells?.prefix(2).map(\.value) == ["", "乙"]
    }

    @MainActor private static func tableInputKeepsProjection(wrapped: Bool) throws -> Bool {
        let heading = wrapped ? String(repeating: "Very wide header ", count: 14) : "One"
        let source = """
        # Table input

        | \(heading) | Two | Three |
        | --- | --- | --- |
        | Alpha | Bravo | Charlie |
        |  |  |  |
        | Delta | Echo | Foxtrot |

        After table.

        """
        let document = MarkdownDocument()
        try document.read(from: Data(source.utf8), ofType: "Markdown")
        document.makeWindowControllers()
        defer { document.close() }
        func findEditor(in view: NSView) -> MarkdownTextView? {
            (view as? MarkdownTextView) ?? view.subviews.lazy.compactMap(findEditor(in:)).first
        }
        guard let window = document.windowForSheet, let content = window.contentView,
              let editor = findEditor(in: content), let manager = editor.textLayoutManager,
              let storage = manager.textContentManager, let history = document.undoManager else { return false }
        window.setContentSize(NSSize(width: wrapped ? 510 : 890, height: 480))
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(editor)
        editor.updateLayoutWidth()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))

        let start = (source as NSString).range(of: "|  |  |  |").location
        guard let row = MarkdownLiveLayout(source).lines[start]?.table,
              row.cells.count == 3 else { return false }
        let cell = start + row.cells[1].range.location
        editor.setSelectedRange(NSRange(location: cell, length: 0))

        func paragraph(at offset: Int) -> NSAttributedString? {
            manager.ensureLayout(for: storage.documentRange)
            guard let location = storage.location(storage.documentRange.location, offsetBy: offset),
                  let fragment = manager.textLayoutFragment(for: location),
                  let paragraph = fragment.textElement as? NSTextParagraph
            else { return nil }
            return paragraph.attributedString
        }
        func isTableRow(_ text: NSAttributedString?) -> Bool {
            guard let text, text.length > 0, !text.string.contains("|") else { return false }
            if wrapped { return text.attribute(.attachment, at: 0, effectiveRange: nil) != nil }
            let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            return style?.paragraphSpacing == 3 && style?.tabStops.isEmpty == false
        }
        func rowsAreProjected() -> Bool {
            let following = (editor.string as NSString).range(of: "| Delta").location
            return isTableRow(paragraph(at: start)) && isTableRow(paragraph(at: following))
        }

        guard rowsAreProjected() else { return false }
        let alpha = (source as NSString).range(of: "Alpha")
        editor.setSelectedRange(NSRange(location: alpha.location, length: 0))
        editor.deleteBackward(nil)
        guard editor.string == source, editor.selectedRange().location == alpha.location, rowsAreProjected() else {
            print("FAIL APP-TABLE-FIRST-CELL-BACKSPACE wrapped=\(wrapped) source=\(editor.string.debugDescription)")
            return false
        }
        let emptyRow = (source as NSString).lineRange(for: NSRange(location: start, length: 0))
        let withoutEmptyRow = (source as NSString).replacingCharacters(in: emptyRow, with: "")
        editor.setSelectedRange(NSRange(location: start + row.cells[0].range.location, length: 0))
        history.beginUndoGrouping()
        editor.deleteBackward(nil)
        history.endUndoGrouping()
        guard editor.string == withoutEmptyRow, editor.selectedRange().location == alpha.location else {
            print("FAIL APP-TABLE-EMPTY-ROW-BACKSPACE wrapped=\(wrapped) source=\(editor.string.debugDescription)")
            return false
        }
        editor.deleteBackward(nil)
        guard try document.data(ofType: "Markdown") == Data(withoutEmptyRow.utf8) else { return false }
        history.undo()
        guard try document.data(ofType: "Markdown") == Data(source.utf8) else { return false }
        print("PASS APP-TABLE-EMPTY-ROW-BACKSPACE wrapped=\(wrapped)")
        editor.setSelectedRange(alpha)
        history.beginUndoGrouping()
        editor.deleteBackward(nil)
        let emptyFirst = editor.selectedRange()
        editor.deleteBackward(nil)
        history.endUndoGrouping()
        let firstRow = (editor.string as NSString).lineRange(for: emptyFirst).location
        let firstCells = MarkdownLiveLayout(editor.string).lines[firstRow]?.table?.cells
        guard firstCells?.map(\.value) == ["", "Bravo", "Charlie"],
              firstCells?.first.map({ firstRow + $0.range.location }) == emptyFirst.location else { return false }
        history.undo()
        guard try document.data(ofType: "Markdown") == Data(source.utf8) else { return false }
        editor.setSelectedRange(NSRange(location: cell, length: 0))
        print("PASS APP-TABLE-FIRST-CELL-BACKSPACE wrapped=\(wrapped)")
        let beforeTyping = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
        history.beginUndoGrouping()
        var projected = true
        for digit in ["1", "2", "3"] {
            editor.insertText(digit, replacementRange: NSRange(location: NSNotFound, length: 0))
            projected = rowsAreProjected() && projected
        }
        let afterTyping = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
        editor.deleteBackward(nil)
        projected = rowsAreProjected() && projected
        history.endUndoGrouping()
        let cells = MarkdownLiveLayout(editor.string).lines[start]?.table?.cells.map(\.value)
        if wrapped, afterTyping.minX <= beforeTyping.minX {
            print("FAIL APP-TABLE-CARET-ADVANCE caret did not move with input")
            return false
        }
        guard projected, cells == ["", "12", ""], editor.selectedRange().location == cell + 2 else { return false }
        history.undo()
        guard try rowsAreProjected() && document.data(ofType: "Markdown") == Data(source.utf8) else { return false }

        let last = NSRange(location: start + row.cells[2].range.location, length: 0)
        editor.setSelectedRange(last)
        let emptyCaret = editor.firstRect(forCharacterRange: last, actualRange: nil)
        history.beginUndoGrouping()
        editor.insertText("M", replacementRange: NSRange(location: NSNotFound, length: 0))
        history.endUndoGrouping()
        let glyphStart = editor.firstRect(forCharacterRange: last, actualRange: nil)
        let filledCaret = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
        guard abs(glyphStart.minX - emptyCaret.minX) < 1.5, filledCaret.minX > emptyCaret.minX + 4 else {
            print("FAIL APP-TABLE-EMPTY-CARET wrapped=\(wrapped)")
            return false
        }
        history.undo()
        print("PASS APP-TABLE-EMPTY-CARET wrapped=\(wrapped)")
        if wrapped {
            let headingRange = (source as NSString).range(of: "| " + heading)
            let first = NSRange(location: headingRange.location + 2, length: 0)
            editor.scrollRangeToVisible(first)
            window.displayIfNeeded()
            let firstRect = editor.firstRect(forCharacterRange: first, actualRange: nil)
            var hit: (range: NSRange, rect: NSRect)?
            for offset in (first.location + 1)..<NSMaxRange(headingRange) {
                let range = NSRange(location: offset, length: 0)
                let rect = editor.firstRect(forCharacterRange: range, actualRange: nil)
                if firstRect.minY - rect.minY > 8, rect.minX > firstRect.minX + 8 {
                    hit = (range, rect)
                    break
                }
            }
            guard let hit else { return false }
            let point = window.convertPoint(fromScreen: NSPoint(x: hit.rect.minX + 0.05, y: hit.rect.midY))
            guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                eventNumber: 1, clickCount: 1, pressure: 1),
                  let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                                              timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                              eventNumber: 2, clickCount: 1, pressure: 0) else { return false }
            NSApp.postEvent(up, atStart: true)
            editor.mouseDown(with: down)
            guard editor.selectedRange() == hit.range else {
                print("FAIL APP-TABLE-WRAPPED-CLICK expected=\(hit.range) actual=\(editor.selectedRange())")
                return false
            }
            history.beginUndoGrouping()
            editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.breakUndoCoalescing()
            history.endUndoGrouping()
            guard editor.string == (source as NSString).replacingCharacters(in: hit.range, with: "x") else {
                print("FAIL APP-TABLE-WRAPPED-CLICK typed in the wrong position")
                return false
            }
            history.undo()
            print("PASS APP-TABLE-WRAPPED-CLICK selects the clicked visual line and character")
        }
        return try document.data(ofType: "Markdown") == Data(source.utf8)
    }

    @MainActor private static func tableKeyboardNavigation(wrapped: Bool) throws -> Bool {
        // The final row deliberately omits its closing pipe and newline.
        let heading = wrapped ? String(repeating: "宽表格", count: 12) : "A"
        let table = "| \(heading) | B |\n| --- | --- |\n|  |  |\n| 短行 |  |\n| 👩‍💻 | 末格"
        let trailingText = wrapped ? "\n\n表格之后。" : ""
        let markdown = table + trailingText
        let original = Data((wrapped ? markdown.replacingOccurrences(of: "\n", with: "\r\n") : markdown).utf8)
        let document = MarkdownDocument()
        try document.read(from: original, ofType: "Markdown")
        document.makeWindowControllers()
        defer { document.close() }
        func findEditor(in view: NSView) -> MarkdownTextView? {
            (view as? MarkdownTextView) ?? view.subviews.lazy.compactMap(findEditor(in:)).first
        }
        guard let window = document.windowForSheet, let view = window.contentView,
              let editor = findEditor(in: view) else { return false }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(editor)
        if wrapped {
            window.setContentSize(NSSize(width: 520, height: 480))
            view.layoutSubtreeIfNeeded()
            editor.updateLayoutWidth()
        }
        func tab(_ backward: Bool = false) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                               modifierFlags: backward ? [.shift] : [], timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil,
                                               characters: backward ? "\u{19}" : "\t",
                                               charactersIgnoringModifiers: backward ? "\u{19}" : "\t",
                                               isARepeat: false, keyCode: 48) else { return }
            editor.keyDown(with: event)
        }
        let positions = MarkdownLiveLayout(markdown).lines.values.sorted { $0.range.location < $1.range.location }
            .flatMap { row in row.table?.cells.map { row.range.location + $0.range.location } ?? [] }
        guard positions.count == 8, let first = positions.first, let last = positions.last else { return false }
        func press(_ backward: Bool = false, stopsAt position: Int) -> Bool {
            tab(backward)
            return editor.selectedRange() == NSRange(location: position, length: 0)
        }
        editor.setSelectedRange(NSRange(location: first, length: 0))
        guard press(true, stopsAt: first) else { return false }
        for offset in positions.dropFirst() {
            guard press(stopsAt: offset) else { return false }
        }
        editor.setSelectedRange(NSRange(location: table.utf16.count, length: 0))
        guard press(true, stopsAt: positions[6]) else { return false }
        editor.setSelectedRange(NSRange(location: last, length: 0))
        for offset in positions.dropLast().reversed() {
            guard press(true, stopsAt: offset) else { return false }
        }
        guard try document.data(ofType: "Markdown") == original else { return false }

        guard let history = document.undoManager else { return false }
        for term in ["短行", "末格"] {
            let hit = (markdown as NSString).range(of: term)
            let row = (markdown as NSString).lineRange(for: hit)
            let end = NSMaxRange(row)
            let hasNewline = (markdown as NSString).character(at: end - 1) == 10
            let inserted = hasNewline ? "|  |  |\n" : "\n|  |  |"
            let expected = (markdown as NSString).replacingCharacters(in: NSRange(location: end, length: 0), with: inserted)
            editor.setSelectedRange(NSRange(location: hit.location + 1, length: 0))
            guard let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, characters: "\r",
                                               charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
            else { return false }
            history.beginUndoGrouping()
            editor.keyDown(with: enter)
            history.endUndoGrouping()
            let afterEnter = editor.string
            let newCell = end + (hasNewline ? 0 : 1) + "|  ".utf16.count
            guard afterEnter == expected, editor.selectedRange().location == newCell else {
                print("FAIL APP-TABLE-ENTER row split: \(afterEnter.debugDescription)")
                return false
            }
            history.undo()
            guard try document.data(ofType: "Markdown") == original else { return false }
        }
        print("PASS APP-TABLE-ENTER inserts an intact row and undoes, wrapped=\(wrapped)")
        editor.setSelectedRange(NSRange(location: last, length: 0))
        history.beginUndoGrouping()
        tab()
        history.endUndoGrouping()
        let emptyRow = "\n|  |  |"
        guard editor.string == table + emptyRow + trailingText, editor.activeTable?.table.column == 0 else { return false }
        history.undo()
        guard try document.data(ofType: "Markdown") == original else { return false }

        guard let manager = editor.textLayoutManager, let storage = manager.textContentManager else { return false }
        editor.setSelectedRange(NSRange(location: last, length: 0))
        history.beginUndoGrouping()
        var failure: String?
        for index in 0..<8 {
            tab()
            let rowStart = table.utf16.count + 1 + index * emptyRow.utf16.count
            let selection = editor.selectedRange()
            let desired = rowStart + "|  ".utf16.count
            let expected = table + String(repeating: emptyRow, count: index + 1) + trailingText
            let location = storage.location(storage.documentRange.location, offsetBy: rowStart)
            let fragment = location.flatMap { manager.textLayoutFragment(for: $0) }
            let projected = (fragment?.textElement as? NSTextParagraph)?.attributedString.string
            if editor.string != expected || selection.location != desired ||
                projected == nil || projected?.contains("|") == true {
                failure = "row=\(index + 1) wrapped=\(wrapped) offset=\(selection.location)/\(desired) projected=\(String(describing: projected))"
                break
            }
            tab()
        }
        history.endUndoGrouping()
        if let failure {
            print("FAIL APP-TABLE-TAB-REPEAT \(failure)")
            return false
        }
        history.undo()
        guard try document.data(ofType: "Markdown") == original else { return false }
        print("PASS APP-TABLE-TAB-REPEAT all eight inserted rows immediately project, wrapped=\(wrapped)")

        editor.setSelectedRange(NSRange(location: last, length: 0))
        tab()
        editor.insertText("新", replacementRange: NSRange(location: NSNotFound, length: 0))
        let newRowStart = table.utf16.count + 1
        guard MarkdownLiveLayout(editor.string).lines[newRowStart]?.table?.cells.map(\.value) == ["新", ""]
        else { return false }

        let firstBodyCell = NSRange(location: positions[2], length: 0)
        let rowStart = (markdown as NSString).lineRange(for: firstBodyCell).location
        editor.setSelectedRange(firstBodyCell)
        editor.insertText("甲", replacementRange: NSRange(location: NSNotFound, length: 0))
        tab()
        editor.insertText("乙", replacementRange: NSRange(location: NSNotFound, length: 0))
        let updated = MarkdownLiveLayout(editor.string)
        let row = updated.lines[rowStart]
        return row?.table?.cells.map(\.value) == ["甲", "乙"]
    }

    @MainActor private static func tabIntoOmittedCells(wrapped: Bool) throws -> Bool {
        let first = wrapped ? String(repeating: "宽列表头", count: 12) : "A"
        let header = "| \(first) | B | C |\n| --- | --- | --- |\n"
        let short = "| 原值 |"
        let next = "后行 | keep"
        let source = header + short + "\n" + next
        let original = Data(source.utf8)
        let document = MarkdownDocument()
        try document.read(from: original, ofType: "Markdown")
        document.makeWindowControllers()
        defer { document.close() }
        func findEditor(in view: NSView) -> MarkdownTextView? {
            (view as? MarkdownTextView) ?? view.subviews.lazy.compactMap(findEditor(in:)).first
        }
        guard let window = document.windowForSheet, let content = window.contentView,
              let editor = findEditor(in: content), let history = document.undoManager else { return false }
        window.setContentSize(NSSize(width: wrapped ? 520 : 890, height: 480))
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(editor)
        editor.updateLayoutWidth()
        let start = header.utf16.count
        let oldEnd = start + short.utf16.count
        editor.setSelectedRange(NSRange(location: start + 2, length: 0))
        let firstX = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil).minX
        history.beginUndoGrouping()
        editor.insertTab(nil)
        let second = editor.selectedRange().location
        editor.insertTab(nil)
        let third = editor.selectedRange().location
        let thirdX = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil).minX
        let beforeTyping = editor.string
        editor.insertText("末列", replacementRange: NSRange(location: NSNotFound, length: 0))
        let cells = MarkdownLiveLayout(editor.string).lines[start]?.table?.cells.map(\.value)
        editor.insertTab(nil)
        history.endUndoGrouping()
        guard second == oldEnd + 2, third == oldEnd + 5, thirdX > firstX + 5, cells == ["原值", "", "末列"],
              editor.selectedRange().location == oldEnd + 6 + "末列".utf16.count + 1 else {
            print("FAIL APP-TABLE-TAB-OMITTED-FORWARD \(beforeTyping.debugDescription), \(String(describing: cells))")
            return false
        }
        history.undo()
        guard try document.data(ofType: "Markdown") == original else { return false }

        let nextStart = oldEnd + 1
        // Append a complete row after the pipe-less tail, then navigate backward into its missing cell.
        editor.setSelectedRange(NSRange(location: nextStart, length: 0))
        history.beginUndoGrouping()
        if let edit = MarkdownLiveLayout(editor.string).insertingTableRow(below: nextStart) {
            editor.applyTableStructureEdit(edit)
        }
        editor.insertBacktab(nil)
        let backward = editor.selectedRange().location
        editor.insertText("尾", replacementRange: NSRange(location: NSNotFound, length: 0))
        history.endUndoGrouping()
        let backCells = MarkdownLiveLayout(editor.string).lines[nextStart]?.table?.cells.map(\.value)
        guard backward == nextStart + next.utf16.count + 4, backCells == ["后行", "keep", "尾"] else {
            print("FAIL APP-TABLE-TAB-OMITTED-BACKWARD \(editor.string.debugDescription)")
            return false
        }
        history.undo()
        return try document.data(ofType: "Markdown") == original
    }

    @MainActor private static func tableQuickActions() throws -> Bool {
        let markdown = "| 甲 | 乙 |\n| --- | --- |\n| A | B |\n\n尾段。"
        let document = MarkdownDocument()
        try document.read(from: Data(markdown.utf8), ofType: "Markdown")
        document.makeWindowControllers()
        defer { document.close() }
        func findEditor(in view: NSView) -> MarkdownTextView? {
            (view as? MarkdownTextView) ?? view.subviews.lazy.compactMap(findEditor(in:)).first
        }
        func findMenus(in view: NSView) -> [NSMenu] {
            if let menu = (view as? NSButton)?.menu { return [menu] }
            return view.subviews.flatMap(findMenus(in:))
        }
        guard let window = document.windowForSheet, let content = window.contentView,
              let editor = findEditor(in: content) else { return false }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: (markdown as NSString).range(of: "A").location, length: 0))
        editor.updateTableToolbar()
        guard let toolbar = editor.subviews.compactMap({ $0 as? MarkdownTableToolbar }).first,
              !toolbar.isHidden, let history = document.undoManager else { return false }
        history.groupsByEvent = false
        let items = findMenus(in: toolbar).flatMap(\.items)
        func item(for command: MarkdownBlocks.TableAction) -> NSMenuItem? {
            items.first { ($0.representedObject as? MarkdownBlocks.TableAction) == command }
        }
        func perform(_ command: MarkdownBlocks.TableAction) -> Bool {
            editor.updateTableToolbar()
            guard let item = item(for: command), item.isEnabled, let action = item.action else { return false }
            history.beginUndoGrouping()
            let sent = NSApp.sendAction(action, to: item.target, from: item)
            history.endUndoGrouping()
            return sent
        }
        guard perform(.rowBelow),
              editor.string == "| 甲 | 乙 |\n| --- | --- |\n| A | B |\n|  |  |\n\n尾段。",
              editor.activeTable?.table.row == 3, editor.activeTable?.table.column == 0,
              perform(.columnRight),
              editor.activeTable?.table.rows.first == ["甲", "", "乙"],
              editor.activeTable?.table.rows[2] == ["A", "", "B"],
              editor.activeTable?.table.column == 1 else { return false }
        let expanded = editor.string
        guard perform(.deleteColumn),
              editor.activeTable?.table.rows.first == ["甲", "乙"],
              editor.activeTable?.table.rows[2] == ["A", "B"] else { return false }
        let afterColumnDelete = editor.string
        let expected = "| 甲   | 乙   |\n| --- | --- |\n| A   | B   |\n\n尾段。"
        guard perform(.deleteRow),
              try document.data(ofType: "Markdown") == Data(expected.utf8) else {
            print("FAIL APP-TABLE-TOOLBAR-ROW source=\(editor.string.debugDescription)")
            return false
        }
        history.undo()
        guard editor.string == afterColumnDelete else {
            print("FAIL APP-TABLE-TOOLBAR-UNDO-ROW source=\(editor.string.debugDescription)")
            return false
        }
        history.undo()
        guard editor.string == expanded else {
            print("FAIL APP-TABLE-TOOLBAR-UNDO-COLUMN source=\(editor.string.debugDescription)")
            return false
        }
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).range(of: "甲").location, length: 0))
        editor.updateTableToolbar()
        guard item(for: .deleteRow)?.isEnabled == false else {
            print("FAIL APP-TABLE-TOOLBAR-HEADER row deletion should be disabled")
            return false
        }
        guard perform(.delete), editor.activeTable == nil, editor.string.hasSuffix("尾段。") else {
            print("FAIL APP-TABLE-TOOLBAR-DELETE source=\(editor.string.debugDescription)")
            return false
        }
        history.undo()
        return try document.data(ofType: "Markdown") == Data(expanded.utf8)
    }

    @MainActor private static func tableEdgeInsert(wrapped: Bool) throws -> Bool {
        let heading = wrapped ? String(repeating: "宽表格", count: 12) : "A"
        let table = "| \(heading) | B |\n| --- | --- |\n| 甲 | 乙 |"
        let suffix = "\n\n" + String(repeating: "后续正文。\n\n", count: wrapped ? 3600 : 25)
        let markdown = table + suffix
        let document = MarkdownDocument()
        try document.read(from: Data(markdown.utf8), ofType: "Markdown")
        document.makeWindowControllers()
        defer { document.close() }
        func findEditor(in view: NSView) -> MarkdownTextView? {
            (view as? MarkdownTextView) ?? view.subviews.lazy.compactMap(findEditor(in:)).first
        }
        guard let window = document.windowForSheet, let view = window.contentView,
              let editor = findEditor(in: view), let manager = editor.textLayoutManager,
              let storage = manager.textContentManager, let scroll = editor.enclosingScrollView,
              let history = document.undoManager else { return false }
        window.makeKeyAndOrderFront(nil)
        window.setContentSize(NSSize(width: wrapped ? 520 : 850, height: 440))
        view.layoutSubtreeIfNeeded()
        editor.updateLayoutWidth()
        func waitForLayout() -> Bool {
            let deadline = Date(timeIntervalSinceNow: 3)
            while editor.currentHeadings == nil && Date() < deadline {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
            }
            return editor.currentHeadings != nil
        }
        guard waitForLayout() else { return false }
        func fragment(at offset: Int) -> NSTextLayoutFragment? {
            manager.textViewportLayoutController.layoutViewport()
            guard let location = storage.location(storage.documentRange.location, offsetBy: offset) else { return nil }
            return manager.textLayoutFragment(for: location)
        }
        let rows = MarkdownLiveLayout(markdown).lines.values
        guard let body = rows.first(where: { $0.role == .table(false) }), let columns = body.table?.columns,
              let row = fragment(at: body.range.location) else { return false }
        let origin = editor.textContainerOrigin
        let frame = row.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
        let geometry = MarkdownTableGeometry(columns: columns, size: CGFloat(AppPreferences.editorFontSize),
                                             filling: editor.tableFitWidth)
        let bounds: NSRect
        if wrapped {
            guard geometry.fit(to: editor.tableFitWidth) != nil,
                  let glyph = row.textLineFragments.first?.typographicBounds else { return false }
            bounds = glyph.offsetBy(dx: frame.minX, dy: frame.minY)
        } else {
            guard let width = geometry.columnEdges.last else { return false }
            bounds = NSRect(x: origin.x + (editor.textContainer?.lineFragmentPadding ?? 0),
                            y: frame.minY, width: width, height: frame.height)
        }
        func hover(_ point: NSPoint, label: String) -> NSButton? {
            let location = editor.convert(point, to: nil)
            guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil,
                                                eventNumber: 0, clickCount: 0, pressure: 0) else { return nil }
            editor.mouseMoved(with: event)
            return editor.subviews.compactMap { $0 as? NSButton }
                .first { !$0.isHidden && $0.toolTip == L10n.text(label) }
        }
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        guard let bottom = hover(NSPoint(x: bounds.midX, y: bounds.maxY + 1), label: "Append Table Row"),
              hover(NSPoint(x: bottom.frame.midX, y: bottom.frame.midY), label: "Append Table Row") === bottom
        else { return false }
        history.beginUndoGrouping()
        bottom.performClick(nil)
        history.endUndoGrouping()
        let newRow = table.utf16.count + 1
        guard editor.string == table + "\n|  |  |" + suffix, editor.currentHeadings != nil,
              let paragraph = fragment(at: newRow)?.textElement as? NSTextParagraph,
              !paragraph.attributedString.string.contains("|"), editor.activeTable?.table.column == 0 else { return false }
        history.undo()
        guard editor.string == markdown, waitForLayout() else { return false }
        guard let right = hover(NSPoint(x: bounds.maxX + 1, y: bounds.midY), label: "Append Table Column") else { return false }
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 100))
        scroll.reflectScrolledClipView(clip)
        guard right.isHidden else { return false }
        clip.scroll(to: .zero)
        scroll.reflectScrolledClipView(clip)
        // The editor suppresses hover actions until scrolling settles on the main run loop.
        let deadline = Date(timeIntervalSinceNow: 2)
        let point = NSPoint(x: bounds.maxX + 1, y: bounds.midY)
        var column: NSButton?
        repeat {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            column = hover(point, label: "Append Table Column")
        } while column == nil && Date() < deadline
        guard let column else { return false }
        column.performClick(nil)
        let updated = MarkdownLiveLayout(editor.string).lines.values
        return updated.first(where: { $0.role == .table(false) })?.table?.cells.map(\.value) == ["甲", "乙", ""] &&
            editor.currentHeadings != nil && editor.string.hasSuffix(suffix)
    }

    private static func insertedBlockTemplates() -> Bool {
        guard let context = MarkdownEditingContext(source: "", selection: NSRange(location: 0, length: 0)),
              let table = context.edit(for: .table), let formula = context.edit(for: .mathBlock) else { return false }
        let tableLayout = MarkdownLiveLayout(table.replacement)
        guard let row = tableLayout.lines.values.first(where: { $0.role == .table(false) }),
              let cells = row.table?.cells, cells.map(\.value) == ["", ""],
              !visible(row).contains("|") else { return false }
        let insertion = MarkdownBlocks(text: table.replacement as NSString, selection: table.selection,
                                       hit: table.selection.location).table
        guard insertion?.row == 2, insertion?.column == 0 else { return false }
        let outside = MarkdownLiveLayout("|  |  |\n")
        guard outside.lines.values.allSatisfy({ $0.role != .table(false) }) else { return false }
        let formulaLayout = MarkdownLiveLayout(formula.replacement)
        guard let opener = formulaLayout.lines[0], let block = opener.mathBlock else { return false }
        return block.isEmpty && formula.selection.location == block.contentRange.location &&
            MarkdownMath.formulaInputs(in: opener, extensions: MarkdownExtensions()).isEmpty
    }

    private static func listContinuationEmphasis() -> Bool {
        let cases: [(source: String, role: MarkdownLiveLayout.Role, visible: String, bold: String)] = [
            ("- 前一条。\n**- **全部小写**。**\n", .list, "- 全部小写。", "全部小写"),
            ("1. 前一条。\n__继续__，保留 ***\n", .ordered, "继续，保留 ***", "继续")
        ]
        return cases.allSatisfy { example in
            let layout = MarkdownLiveLayout(example.source)
            guard let line = layout.lines.values.max(by: { $0.range.location < $1.range.location }),
                  line.role == example.role, visible(line) == example.visible else { return false }
            let text = projection(line)
            let range = (text.string as NSString).range(of: example.bold)
            guard range.location != NSNotFound,
                  let font = text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return false }
            return NSFontManager.shared.traits(of: font).contains(.boldFontMask)
        }
    }

    private static func sparseReferenceInvalidation() -> Bool {
        let source = "[First][target]\n\n" + String(repeating: "正文保持原样。\n\n", count: 40) +
            "[Last][target]\n\n[target]: https://example.org/a\n"
        let previous = MarkdownLiveLayout(source)
        let current = MarkdownLiveLayout(source.replacingOccurrences(of: "/a\n", with: "/b\n"))
        let ranges = current.changedParagraphs(from: previous)
        let expected = current.lines.values.filter { $0 != previous.lines[$0.range.location] }
            .map(\.range).sorted { $0.location < $1.location }
        return ranges == expected && ranges.count == 3
    }

    private static func directoryCacheInvalidation() -> Bool {
        let index = DirectoryIndex.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let otherRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let key = DirectoryIndex.Key(root, showsHiddenFiles: false)
        let old = root.appendingPathComponent("old.md")
        let new = root.appendingPathComponent("new.md")
        let began = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let succeeded = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            var first = true
            let result = index.documents(key, cancelled: { false }) {
                if first {
                    first = false
                    began.signal()
                    if resume.wait(timeout: .now() + 3) != .success { return .init(urls: [], limited: false) }
                    return .init(urls: [old], limited: false)
                }
                return .init(urls: [new], limited: false)
            }
            if result.urls == [new] { succeeded.signal() }
        }
        guard began.wait(timeout: .now() + 3) == .success else { return false }
        index.invalidate(root)
        resume.signal()
        guard succeeded.wait(timeout: .now() + 3) == .success else { return false }

        let other = DirectoryIndex.Key(otherRoot, showsHiddenFiles: false)
        _ = index.documents(other, cancelled: { false }) {
            index.invalidate(root)
            return .init(urls: [new], limited: false)
        }
        let reused = index.documents(other, cancelled: { false }) { .init(urls: [old], limited: false) }
        return reused.urls == [new]
    }

    @MainActor private static func run(_ label: String, examples: [Example], cases: [SemanticCase]) -> Bool {
        let document = MarkdownDocument()
        var intact = 0
        for example in examples {
            let input = Data(example.markdown.utf8)
            do {
                try document.read(from: input, ofType: "Markdown")
                guard try document.data(ofType: "Markdown") == input else {
                    print("FAIL \(label)-\(example.example) source bytes changed")
                    continue
                }
                intact += 1
            } catch {
                print("FAIL \(label)-\(example.example) document I/O: \(error.localizedDescription)")
            }
        }

        var matched = 0
        for test in cases {
            let layout = MarkdownLiveLayout(examples[test.number - 1].markdown)
            let rows = layout.lines.values.sorted { $0.range.location < $1.range.location }
            let passed = test.accepts(rows)
            if passed { matched += 1 }
            print("\(passed ? "PASS" : "FAIL") \(label)-\(test.number) \(test.expectation)")
            if !passed {
                for line in rows {
                    let table = line.table.map { " cells=\($0.cells.map(\.value))" } ?? ""
                    print("  \(line.role) \(String(reflecting: visible(line)))\(table)")
                }
            }
        }
        print("\(label): \(intact)/\(examples.count) source bytes, \(matched)/\(cases.count) native semantic checks")
        return intact == examples.count && matched == cases.count
    }

    @MainActor private static func drawThematicBreaks(_ example: Example) -> Bool {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 150),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        guard let content = window.contentView else { return false }
        let scroll = NSScrollView(frame: content.bounds)
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.frame = scroll.bounds
        editor.configure()
        window.contentView = scroll
        scroll.documentView = editor
        let wideTable = "\n| \(String(repeating: "a", count: 95)) | detail |\n| --- | --- |\n| value | detail |\n"
        let scenarios: [(width: CGFloat, suffix: String)] = [(420, ""), (660, ""), (1460, ""), (420, wideTable)]
        for (width, suffix) in scenarios {
            window.setContentSize(NSSize(width: width, height: 150))
            scroll.layoutSubtreeIfNeeded()
            let markdown = example.markdown + suffix
            editor.string = markdown
            editor.refreshLiveMarkdown()
            editor.updateLayoutWidth()
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            let documentWidth = editor.bounds.width
            guard abs(documentWidth - width) <= 2, !scroll.hasHorizontalScroller else { return false }
            let rect = NSRect(x: 0, y: 0, width: documentWidth, height: 104)
            guard let bitmap = editor.bitmapImageRepForCachingDisplay(in: rect) else { return false }
            editor.cacheDisplay(in: rect, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / documentWidth
            let inset = editor.textContainerOrigin.x + (editor.textContainer?.lineFragmentPadding ?? 0)
            guard abs(inset - documentWidth * 0.05) < 1 else { return false }
            let expected = (documentWidth - 2 * inset) * scale
            // Count rows containing a full-width stroke. Any rendering using only
            // the three punctuation glyphs will leave this count at zero.
            let strokes = (0..<bitmap.pixelsHigh).filter { y in
                var first: Int?
                var last = 0
                let painted = (0..<bitmap.pixelsWide).count { x in
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                    guard max(color.redComponent, color.greenComponent, color.blueComponent) < 0.73 else { return false }
                    if first == nil { first = x }
                    last = x
                    return true
                }
                guard let first else { return false }
                let left = CGFloat(first) / scale
                let right = CGFloat(bitmap.pixelsWide - last - 1) / scale
                return abs(CGFloat(painted) - expected) <= 3 * scale &&
                    abs(left - inset) <= 2 && abs(right - inset) <= 2
            }
            guard strokes.count == 3, editor.string == markdown else {
                print("  \(width) pt viewport, \(documentWidth) pt document: expected 3 full-width strokes, got \(strokes.count)")
                return false
            }
        }
        return true
    }

    @MainActor private static func editTable(_ example: Example) throws -> Bool {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("iDraftReed-standard-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: output) }
        let document = MarkdownDocument()
        try document.read(from: Data(example.markdown.utf8), ofType: "Markdown")
        document.makeWindowControllers()
        func editor(in view: NSView) -> MarkdownTextView? {
            (view as? MarkdownTextView) ?? view.subviews.lazy.compactMap(editor(in:)).first
        }
        guard let content = document.windowForSheet?.contentView,
              let editor = editor(in: content), let history = document.undoManager else { return false }
        let source = example.markdown as NSString
        let range = source.range(of: "baz")
        guard range.location != NSNotFound else { return false }
        let expected = source.replacingCharacters(in: range, with: "edited")
        history.beginUndoGrouping()
        let didEdit = editor.apply(MarkdownEdit(range: range, replacement: "edited",
                                                selection: NSRange(location: range.location, length: 0)))
        history.endUndoGrouping()
        guard didEdit, editor.string == expected,
              MarkdownLiveLayout(expected).lines.values.contains(where: { $0.table?.cells.first?.value == "edited" })
        else { return false }
        history.undo()
        guard editor.string == example.markdown else { return false }
        history.redo()
        guard editor.string == expected else { return false }
        try document.writeSafely(to: output, ofType: "Markdown", for: .saveAsOperation)
        let bytes = try Data(contentsOf: output)
        let reopened = MarkdownDocument()
        try reopened.read(from: bytes, ofType: "Markdown")
        return bytes == Data(expected.utf8) && reopened.committedText == expected
    }

    private static func tableColumnWidths() -> Bool {
        let size: CGFloat = 14
        let unit = MarkdownTableGeometry.unitWidth(at: size)
        let width = 74 * unit
        func fit(_ lastColumnLength: Int) -> MarkdownTableGeometry.Fit? {
            let row = "| A | \(String(repeating: "b", count: 28)) | \(String(repeating: "c", count: lastColumnLength)) |"
            let source = "| A | B | C |\n| --- | --- | --- |\n\(row)"
            guard let table = MarkdownLiveLayout(source).lines[0]?.table else { return nil }
            return MarkdownTableGeometry(columns: table.columns, size: size).fit(to: width)
        }
        guard let before = fit(54), let after = fit(66) else { return false }
        return abs(after.columnEdges[1] - 6 * unit) < 0.01 &&
            after.columnEdges[2] < before.columnEdges[2] &&
            abs(after.width - width) < 0.01
    }

    @MainActor private static func reflowBesideWideTable() throws -> Bool {
        let prose = String(repeating: "正文自动折行，保留 **加粗文字** 和 editable text。", count: 22)
        let wideHeader = String(repeating: "long field ", count: 17)
        let source = "# 测试\n\n\(prose)\n\n| \(wideHeader) | 值 |\n| --- | ---: |\n| 测试 | 100 |\n"
        let original = Data(source.utf8)
        let document = MarkdownDocument()
        try document.read(from: original, ofType: "Markdown")
        document.makeWindowControllers()
        func findEditor(in view: NSView) -> MarkdownTextView? {
            (view as? MarkdownTextView) ?? view.subviews.lazy.compactMap(findEditor(in:)).first
        }
        guard let window = document.windowForSheet, let content = window.contentView,
              let editor = findEditor(in: content), let scroll = editor.enclosingScrollView,
              let container = editor.textContainer, let manager = editor.textLayoutManager,
              let storage = manager.textContentManager,
              let start = storage.location(storage.documentRange.location,
                                           offsetBy: (source as NSString).range(of: prose).location) else { return false }

        func lines(at width: CGFloat, wideTableVisible: Bool = true) -> Int? {
            window.setContentSize(NSSize(width: width, height: 420))
            content.layoutSubtreeIfNeeded()
            manager.ensureLayout(for: storage.documentRange)
            guard let lines = manager.textLayoutFragment(for: start)?.textLineFragments, !lines.isEmpty else { return nil }
            let viewport = scroll.contentView.bounds.width
            let available = viewport - 2 * (editor.textContainerInset.width + container.lineFragmentPadding)
            guard lines.allSatisfy({ $0.typographicBounds.width <= available + 2 }),
                  abs(editor.bounds.width - viewport) <= 2, !scroll.hasHorizontalScroller else { return nil }
            if wideTableVisible {
                let layout = MarkdownLiveLayout(source)
                guard let row = layout.lines.values.first(where: { $0.role == .table(true) }),
                      let location = storage.location(storage.documentRange.location, offsetBy: row.range.location),
                      let fragment = manager.textLayoutFragment(for: location), fragment.layoutFragmentFrame.height > 24,
                      let table = row.table,
                      let fit = MarkdownTableGeometry(columns: table.columns, size: CGFloat(AppPreferences.editorFontSize))
                        .fit(to: available),
                      abs(fit.width - available) < 1 else { return nil }
            }
            return lines.count
        }

        guard let wide = lines(at: 960), let narrow = lines(at: 580), narrow > wide else { return false }
        document.toggleSidebar(nil)
        guard let hidden = lines(at: 580), hidden < narrow else { return false }
        document.toggleSidebar(nil)
        guard lines(at: 580) == narrow else { return false }
        editor.toggleSourceMode(nil)
        guard lines(at: 580, wideTableVisible: false) != nil else { return false }
        editor.toggleSourceMode(nil)
        guard lines(at: 580) == narrow else { return false }
        return try document.data(ofType: "Markdown") == original
    }

    private static func wrappedTableLinks() -> Bool {
        let prefix = String(repeating: "表格正文", count: 12)
        let label = String(repeating: "章节链接", count: 6)
        let source = """
        | 内容 | 说明 |
        | --- | ---: |
        | \(prefix) [\(label)](#标题) [打开文稿](other.md#part) | 正常 |
        """
        guard let line = MarkdownLiveLayout(source).lines.values.first(where: { $0.role == .table(false) }) else { return false }
        let text = MarkdownLiveParagraph.project(line, size: 14, theme: .native, tableWidth: 260).text
        guard let attachment = text.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment,
              let cell = MarkdownWrappedTableRow.cell(for: attachment) else { return false }
        let bounds = NSRect(origin: .zero, size: cell.cellSize())
        // A fractional proposed width must never push the attachment onto another line.
        let proposed = CGRect(x: 0, y: 0, width: 259.8, height: bounds.height)
        let actual = attachment.attachmentBounds(for: [:], location: NSTextContentStorage().documentRange.location,
                                                 textContainer: nil, proposedLineFragment: proposed, position: .zero)
        guard actual.width <= proposed.width, actual.width > proposed.width - 0.5 else { return false }
        let anchor = URL(string: "#标题")
        let other = URL(string: "other.md#part")
        guard Set(cell.links.map(\.url)) == Set([anchor, other].compactMap { $0 }),
              cell.links.filter({ $0.url == anchor }).count > 1 else { return false }
        return cell.links.allSatisfy { rect, url in
            cell.link(at: NSPoint(x: rect.midX, y: rect.midY), in: bounds) == url
        } && cell.link(at: NSPoint(x: 12, y: 12), in: bounds) == nil
    }

    private static let commonCases = [
        SemanticCase(14, "escaped text is literal") {
            $0.allSatisfy { $0.role == .body && $0.inline.isEmpty } && $0.map(visible) ==
                ["*not emphasized*", "<br/> not a tag", "[not a link](/foo)", "`not code`",
                 "1. not a list", "* not a list", "# not a heading", "[foo]: /url \"not a reference\"",
                 "&ouml; not a character entity"]
        },
        SemanticCase(25, "named entities decode") { $0.map(visible).joined().contains("© Æ Ď") },
        SemanticCase(43, "three thematic breaks") { $0.map(\.role) == [.rule, .rule, .rule] },
        SemanticCase(62, "six ATX heading levels") {
            $0.map(\.role) == (1...6).map { .heading($0) } && $0.map(visible) == Array(repeating: "foo", count: 6)
        },
        SemanticCase(63, "seven hashes stay literal") { $0.map(\.role) == [.body] && $0.map(visible) == ["####### foo"] },
        SemanticCase(80, "Setext levels and hidden underlines") {
            $0.map(\.role) == [.heading(1), .setext, .body, .heading(2), .setext] &&
                $0.map(visible) == ["Foo bar", "", "", "Foo bar", ""]
        },
        SemanticCase(107, "indented code removes four indentation spaces") {
            $0.map(\.role) == [.code, .code] && $0.map(visible) == ["a simple", "  indented code block"]
        },
        SemanticCase(119, "fenced code and literal angle brackets") {
            $0.map(\.role) == [.fence, .code, .code, .fence] && $0.map(visible) == ["", "<", " >", ""]
        },
        SemanticCase(124, "shorter fence stays inside code") {
            $0.map(\.role) == [.fence, .code, .code, .fence] && $0.map(visible) == ["", "aaa", "```", ""]
        },
        SemanticCase(127, "unclosed fence extends to EOF") {
            $0.map(\.role) == [.fence, .code, .code, .code] && $0.map(visible) == ["", "", "```", "aaa"]
        },
        SemanticCase(192, "reference definition is hidden and target retained") {
            $0.first?.role == .linkDefinition && $0.last?.inline.contains { $0.link?.relativeString == "/url" } == true &&
                $0.last.map(visible) == "foo"
        },
        SemanticCase(228, "quoted heading retains heading and quote semantics") {
            $0.map(\.role) == [.heading(1), .quote, .quote] &&
                $0.first.map(visible)?.trimmingCharacters(in: CharacterSet(charactersIn: "▎ ")) == "Foo"
        },
        SemanticCase(301, "three list item markers") { $0.map(\.role) == [.list, .list, .list] && $0.map(visible) == ["• foo", "• bar", "• baz"] },
        SemanticCase(328, "inline code projects the label") {
            $0.first?.inline.contains { $0.intent.contains(.code) } == true && $0.map(visible) == ["foo"]
        },
        SemanticCase(350, "emphasis removes delimiters and applies style") {
            guard let row = $0.first else { return false }
            return visible(row) == "foo bar" && row.inline.contains { $0.intent.contains(.emphasized) }
        },
        SemanticCase(482, "link label and destination") {
            $0.map(visible) == ["link"] && $0.first?.inline.contains { $0.link?.relativeString == "/uri" } == true
        },
        SemanticCase(572, "image target and missing-image alt text") {
            guard let row = $0.first else { return false }
            return row.inline.contains { $0.image?.relativeString == "/url" } && visible(row) == "▧ foo"
        },
        SemanticCase(594, "angle autolink label and destination") {
            $0.map(visible) == ["http://foo.bar.baz"] &&
                $0.first?.inline.contains { $0.link?.absoluteString == "http://foo.bar.baz" } == true
        },
        SemanticCase(634, "backslash hard break hides the delimiter") { $0.map(visible) == ["foo", "baz"] }
    ]

    private static let gfmCases = [
        SemanticCase(198, "basic table with two rows") {
            $0.map(\.role) == [.table(true), .tableDivider, .table(false)] &&
                $0.compactMap { $0.table?.cells.map(\.value) } == [["foo", "bar"], [], ["baz", "bim"]]
        },
        SemanticCase(199, "center and right column alignment without outer pipes") {
            $0.first?.table?.columns.map(\.alignment) == [.center, .right] &&
                $0.last?.table?.cells.map(\.value) == ["bar", "baz"]
        },
        SemanticCase(200, "escaped pipes stay inside their cells") {
            $0.compactMap { $0.table?.cells.count } == [1, 0, 1, 1] &&
                $0.filter { $0.role != .tableDivider }.map {
                    visible($0).trimmingCharacters(in: .whitespaces)
                } == ["f|oo", "b | az", "b | im"]
        },
        SemanticCase(201, "quote terminates table") {
            $0.map(\.role) == [.table(true), .tableDivider, .table(false), .quote] && $0.last?.table == nil
        },
        SemanticCase(202, "pipe-free body row belongs to table until blank line") {
            $0.map(\.role) == [.table(true), .tableDivider, .table(false), .table(false), .body, .body] &&
                $0[3].table?.cells.first?.value == "bar"
        },
        SemanticCase(203, "mismatched header and delimiter are plain text") {
            $0.allSatisfy { $0.role == .body && $0.table == nil } && $0.map(visible) == ["| abc | def |", "| --- |", "| bar |"]
        },
        SemanticCase(204, "missing cell has an empty slot and overflow is ignored") {
            $0.count == 4 && $0[2].table?.columns.count == 2 && $0[2].table?.cells.first?.value == "bar" &&
                $0[2].table?.cells.dropFirst().allSatisfy { $0.value.isEmpty } == true &&
                $0[3].table?.cells.map(\.value) == ["bar", "baz"] && !visible($0[3]).contains("boo")
        },
        SemanticCase(205, "header-only table") { $0.map(\.role) == [.table(true), .tableDivider] && $0.first?.table != nil },
        SemanticCase(279, "unchecked and checked task marks") { $0.map(visible) == ["☐ foo", "☑ bar"] },
        SemanticCase(491, "single and double tilde both strike through") {
            $0.map(visible) == ["Hi Hello, there world!"] &&
                $0.first?.inline.filter { $0.intent.contains(.strikethrough) }.count == 2
        },
        SemanticCase(624, "bare URLs stop before final periods") {
            let links = $0.flatMap(MarkdownInlineSyntax.links)
            return links.map { $0.url.absoluteString } == ["http://www.commonmark.org", "http://www.commonmark.org/a.b"] &&
                zip($0.filter { $0.contentLength > 0 }, links).allSatisfy { row, link in
                    NSMaxRange(link.label) == row.contentLength - 1
                }
        },
        SemanticCase(630, "bare email resolves to mailto") {
            $0.flatMap(MarkdownInlineSyntax.links).map { $0.url.absoluteString } == ["mailto:foo@bar.baz"]
        }
    ]
}
