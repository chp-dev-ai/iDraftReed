import AppKit
import CryptoKit
import PDFKit
import IOSurface

extension WorkspaceVerification {
    static let enginePasteboard = NSPasteboard.withUniqueName()

    @MainActor
    private final class Audit {
        var passed = 0
        var failures: [String] = []
        let doc = MarkdownDocument()
        let workspace = DocumentWorkspace()
        let folder: URL
        let view: EngineEditor
        var window: NSWindow { workspace.host }

        init() throws {
            folder = try fixtureRoot().appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try doc.read(from: Data("# Start\n".utf8), ofType: "Markdown")
            workspace.add(doc)
            workspace.show(doc)
            WorkspaceVerification.positionTestWindow(workspace.host)
            workspace.host.contentView?.layoutSubtreeIfNeeded()
            guard let mounted = WorkspaceVerification.engine(in: workspace.host.contentView),
                  WorkspaceVerification.editor(in: workspace.host.contentView) == nil else { throw CocoaError(.fileReadUnknown) }
            view = mounted
        }

        func check(_ id: String, _ value: Bool) {
            if value { passed += 1 } else { failures.append(id) }
            WorkspaceVerification.log("CHECK \(id) \(value ? "PASS" : "FAIL")")
        }
        func reset(_ source: String, at index: Int? = nil) throws {
            try doc.read(from: Data(source.utf8), ofType: "Markdown")
            view.setSelectedRange(NSRange(location: index ?? source.utf16.count, length: 0))
        }
        func render() {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
        }
        func disk() throws -> Data { try doc.data(ofType: "Markdown") }

        func checkStatusBar() async throws {
            guard let scroll = view.enclosingScrollView else { throw CocoaError(.fileReadUnknown) }
            let original = AppPreferences.showsWordCount
            let frame = window.frame
            defer {
                window.setFrame(frame, display: true)
                AppPreferences.showsWordCount = original
                doc.applyEditorPreferences()
            }
            let buttons = WorkspaceVerification.buttons(in: window.contentView).filter {
                $0.action == #selector(MarkdownTextView.zoomEditor(_:)) && $0.target === view
            }
            guard buttons.count == 3, let row = buttons.first?.superview?.superview,
                  let words = row.subviews.compactMap({ $0 as? NSTextField }).first else {
                throw NSError(domain: "Missing editor status controls", code: 1)
            }
            for width: CGFloat in [360, 1060] {
                window.setContentSize(NSSize(width: width, height: 700))
                WorkspaceVerification.positionTestWindow(window)
                render()
                let initial = scroll.frame.height
                for (step, show) in [false, true, false].enumerated() {
                    AppPreferences.showsWordCount = show
                    doc.applyEditorPreferences()
                    if show {
                        try await WorkspaceVerification.wait("Visible word count missing") {
                            !words.isHidden && !words.stringValue.isEmpty
                        }
                    }
                    render()
                    let frames = buttons.map { $0.convert($0.bounds, to: row) }
                    let label = words.convert(words.bounds, to: row)
                    let fits = frames.allSatisfy { row.bounds.contains($0) && $0.width > 8 && $0.height > 8 }
                    check("status.geometry.\(Int(width)).\(step).\(show)", initial == scroll.frame.height &&
                          fits && words.isHidden != show && (!show || (label.width > 0 && row.bounds.contains(label) &&
                          frames.allSatisfy { !$0.intersects(label) })))
                }
            }
            let zoomSteps = [(MarkdownTextView.Zoom.larger, 1.25), (.actualSize, 1), (.smaller, 0.75), (.actualSize, 1)]
            for (step, (command, factor)) in zoomSteps.enumerated() {
                let button = buttons.first { $0.tag == command.rawValue }
                button?.performClick(nil)
                render()
                check("status.zoom.\(step).\(factor)", scroll.magnification == CGFloat(factor))
            }
        }

        func checkTitleBar() async throws {
            let original = window.frame
            defer { window.setFrame(original, display: true) }
            let views = window.titlebarAccessoryViewControllers.map(\.view) +
                (window.toolbar?.items.compactMap(\.view) ?? [])
            let buttons = views.flatMap { WorkspaceVerification.buttons(in: $0) }
            guard let source = buttons.first(where: { $0.toolTip == L10n.text("Source Code Mode") }),
                  let sidebar = buttons.first(where: { $0.toolTip == L10n.text("Toggle Sidebar") }),
                  let title = buttons.first(where: { $0.menu != nil }) else {
                throw NSError(domain: "Missing document title or commands", code: 1)
            }
            let prior = doc.fileURL
            let file = folder.appendingPathComponent(String(repeating: "长文稿 title ", count: 12) + ".md")
            doc.fileURL = file
            workspace.updateTitle(for: doc)
            defer {
                doc.fileURL = prior
                workspace.updateTitle(for: doc)
            }
            check("title.path", title.menu?.items.first?.title == file.path)
            for width: CGFloat in [360, 1060] {
                window.setContentSize(NSSize(width: width, height: 640))
                WorkspaceVerification.positionTestWindow(window)
                await WorkspaceVerification.pause(0.08)
                let frames = [sidebar, title, source].map { $0.convert($0.bounds, to: nil) }
                check("title.visible.\(Int(width))", [sidebar, title, source].allSatisfy {
                    $0.window === self.window && !$0.isHiddenOrHasHiddenAncestor &&
                        $0.visibleRect.width > 8 && $0.visibleRect.height > 8
                })
                let zoom = window.standardWindowButton(.zoomButton)
                let zoomFrame = zoom.map { $0.convert($0.bounds, to: nil) } ?? .zero
                check("title.trafficLights.\(Int(width))", !zoomFrame.isEmpty && !frames[0].intersects(zoomFrame))
                check("title.frames.\(Int(width))", frames.allSatisfy { $0.minX >= 0 && $0.maxX <= width + 1 } &&
                      !frames[0].intersects(frames[1]) && !frames[1].intersects(frames[2]))
            }
            let before = view.usesSourceMode
            source.performClick(nil)
            check("title.source", view.usesSourceMode != before)
            source.performClick(nil)
            check("title.restore", view.usesSourceMode == before)
        }

        func sourceAndEditing() throws {
            let bom = Data([239,187,191])
            for (i, raw) in ["", "  abc\t\n\n", "e\u{301}🌏\n", "段落\r\n第二行\r\n", "a\r\nb\n", "a\nb\r\n"].enumerated() {
                for prefix in [Data(), bom] {
                    let input = prefix + Data(raw.utf8)
                    let label = "R03.\(i).\(prefix.count)"
                    try doc.read(from: input, ofType: "Markdown")
                    check(label + ".unchanged", try disk() == input)
                    view.insertText("甲")
                    let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
                    let result = raw.contains("\r\n") && !raw.hasPrefix("a\n") ? normalized.replacingOccurrences(of: "\n", with: "\r\n") : normalized
                    check(label + ".edited", try disk() == prefix + Data(("甲" + result).utf8))
                }
            }
            for (i, bytes) in [[0xff,0xff],[65,0,66]].enumerated() {
                var rejected = false
                do { try doc.read(from: Data(bytes.map(UInt8.init)), ofType: "Markdown") }
                catch { rejected = true }
                check("R03.invalid.\(i)", rejected)
            }
            try reset("中文🌍")
            view.selectAll(nil)
            view.copy(nil)
            check("R02.copy", view.editingPasteboard.string(forType: .string) == "中文🌍")
            view.cut(nil)
            check("R02.cut", doc.committedText.isEmpty)
            view.paste(nil)
            check("R02.paste", doc.committedText == "中文🌍")
            view.editingPasteboard.clearContents()
            view.editingPasteboard.setString("é\r\n中文\n", forType: .string)
            view.pasteAsPlainText(nil)
            check("R02.multiline", doc.committedText == "中文🌍é\n中文\n")
            try reset("a👩🏽‍💻b", at: 1)
            view.moveRightAndModifySelection(nil)
            check("R02.graphemeSelection", view.accessibilitySelectedText() == "👩🏽‍💻")
            view.deleteForward(nil)
            check("R02.graphemeDelete", doc.committedText == "ab")
            for (i, pair) in [("- hi","- hi\n- "), ("1. hi","1. hi\n2. "), ("> 引用","> 引用\n> "), ("- ","")].enumerated() {
                try reset(pair.0)
                view.insertNewline(nil)
                check("R02.return.\(i)", doc.committedText == pair.1)
            }
            try reset("abc abc")
            view.replaceCharacters(in: NSRange(location: 4, length: 3), with: "甲")
            view.didReplaceCharacters()
            check("R02.finderClientReplace", doc.committedText == "abc 甲")
            for (i, pair) in [(MarkdownCommand.bold,"**text**"),(.italic,"*text*"),(.inlineCode,"`text`"),
                              (.strikethrough,"~~text~~"),(.highlight,"==text=="),(.heading(2),"## text"),
                              (.quote,"> text"),(.unorderedList,"- text"),(.orderedList,"1. text"),(.taskList,"- [ ] text")].enumerated() {
                try reset("text")
                view.selectAll(nil)
                let item = NSMenuItem()
                item.representedObject = pair.0
                view.applyMarkdownCommand(item)
                check("R10.format.\(i)", doc.committedText == pair.1)
                doc.undoManager?.undo()
                check("R10.undo.\(i)", doc.committedText == "text")
            }
            let table = "| A | B |\n|---|---|\n| x | y |\n"
            let index = (table as NSString).range(of: "y").location
            for (i, key) in ["tab","enter"].enumerated() {
                try reset(table, at: index)
                if key == "tab" { view.insertTab(nil) } else { view.insertNewline(nil) }
                let before = doc.committedText
                view.insertText("甲")
                check("R10.row.\(i)", before.hasPrefix(table) && doc.committedText.contains("|  甲") && view.selection.location > table.utf16.count)
            }
            try reset(table, at: index)
            view.insertBacktab(nil)
            check("R10.backtab", view.selection.location == (table as NSString).range(of: "x").location)
            let prose = String(repeating: "正文\n\n", count: 50)
            let duplicate = "# 标题\n" + prose + "# 标题\n" + prose
            try reset(duplicate)
            let second = (duplicate as NSString).range(of: "标题", options: .backwards).location
            let jumped = doc.revealMarkdownAnchor("标题-1")
            check("R05.duplicate", jumped && view.selection.location == second)
            view.move(to: 0)
            view.insertText("prefix\n\n")
            check("R05.revision", doc.revealMarkdownAnchor("标题-1") && view.selection.location == second + 8)
            try reset("长文稿\n")
            let original = view.syntax?.lines
            doc.toggleEditorSource(nil)
            doc.toggleEditorSource(nil)
            check("R04.source", view.syntax?.lines == original && doc.committedText == "长文稿\n")
            let size = AppPreferences.editorFontSize
            let old = view.placements[0].rect.height
            AppPreferences.editorFontSize = size + 4
            doc.applyEditorPreferences()
            check("R11.font", view.placements[0].rect.height > old)
            AppPreferences.editorFontSize = size
            let originalTheme = AppPreferences.theme
            AppPreferences.theme = .night
            doc.applyEditorPreferences()
            check("R11.theme", view.editorTheme.background == EditorTheme.palette(for: .night).resolved(for: view.effectiveAppearance).background)
            AppPreferences.theme = originalTheme
            doc.applyEditorPreferences()
            let originalZoom = view.enclosingScrollView!.magnification
            let zoom = NSMenuItem()
            zoom.tag = MarkdownTextView.Zoom.larger.rawValue
            view.zoomEditor(zoom)
            check("R09.zoom", view.enclosingScrollView!.magnification > originalZoom)
            zoom.tag = MarkdownTextView.Zoom.actualSize.rawValue
            view.zoomEditor(zoom)
            check("R09.zoomReset", view.enclosingScrollView!.magnification == 1)
            check("R09.accessibility", view.accessibilityRole() == .textArea && view.accessibilityValue() as? String == doc.committedText)
        }
        func files() throws {
            let url = folder.appendingPathComponent("title.md")
            try Data("disk".utf8).write(to: url)
            doc.fileURL = url
            try reset("disk")
            view.insertText(" unsaved token")
            let snapshot = doc.committedText
            let hits = DirectorySearch.run(root: folder, query: "TOKEN", snapshots: [url.standardizedFileURL: snapshot], cancelled: { false })
            check("R13.unsaved", hits.hits.first?.range == (snapshot as NSString).range(of: "token"))
            let names = DirectorySearch.run(root: folder, query: "title", snapshots: [:], cancelled: { false })
            check("R13.filename", names.hits.first?.url.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path && names.hits.first?.line == nil)
            let stopped = DirectorySearch.run(root: folder, query: "title", snapshots: [:], cancelled: { true })
            check("R13.cancelled", stopped.hits.isEmpty)
            let invalid = folder.appendingPathComponent("title.md/failure")
            var failed = false
            do { try doc.writeSafely(to: invalid, ofType: "Markdown", for: .saveToOperation) }
            catch { failed = true }
            check("R07.failedWrite", try failed && view.string == snapshot && doc.committedText == snapshot && Data(contentsOf: url) == Data("disk".utf8))
            let retry = folder.appendingPathComponent("retry.md")
            try doc.writeSafely(to: retry, ofType: "Markdown", for: .saveToOperation)
            check("R01.copy", try doc.fileURL == url && Data(contentsOf: retry) == Data(snapshot.utf8))
            try reset("# 中文\n\n**bold**\n")
            for format in DocumentExport.allCases {
                let output = folder.appendingPathComponent("export." + format.rawValue)
                try format.write(doc, to: output)
                let data = try Data(contentsOf: output)
                switch format {
                case .markdown: check("R11.markdown", data == Data(doc.committedText.utf8))
                case .html: check("R11.html", String(decoding: data, as: UTF8.self).contains("<strong>bold</strong>"))
                case .pdf: check("R11.pdf", (PDFDocument(data: data)?.pageCount ?? 0) > 0)
                }
            }
            var refused = false
            do { try DocumentExport.markdown.write(doc, to: url) } catch { refused = true }
            check("R07.exportGuard", refused)
        }

        func conflict() async throws {
            let url = folder.appendingPathComponent("external.md")
            let disk = Data("original".utf8)
            try disk.write(to: url)
            doc.fileURL = url
            doc.fileType = "net.daringfireball.markdown"
            try doc.read(from: disk, ofType: doc.fileType!)
            let updated = Data("external revision".utf8)
            try updated.write(to: url, options: .atomic)
            doc.checkForExternalModificationIfNeeded()
            try await WorkspaceVerification.wait("No clean reload prompt") { self.window.attachedSheet != nil }
            let reload = WorkspaceVerification.find(in: window.attachedSheet?.contentView, title: L10n.text("Reload"))
            try WorkspaceVerification.require(reload != nil, "No reload command")
            reload?.performClick(nil)
            try await WorkspaceVerification.wait("Reload failed") { self.view.string == "external revision" && self.window.attachedSheet == nil }
            check("R07.cleanReload", try diskBytesEqual(updated))
            view.insertText("local")
            WorkspaceVerification.finishSyntheticInput(in: window)
            try await WorkspaceVerification.wait("Missing change count") { self.doc.isDocumentEdited }
            let local = doc.committedText
            try Data("external revision updated again".utf8).write(to: url, options: .atomic)
            doc.checkForExternalModificationIfNeeded()
            try await WorkspaceVerification.wait("No conflict prompt") { self.window.attachedSheet != nil }
            let buttons = WorkspaceVerification.buttons(in: window.attachedSheet?.contentView)
            WorkspaceVerification.log("Dirty conflict buttons: \(buttons.map(\.title))")
            check("R07.copyOnConflict", buttons.contains { $0.title == L10n.text("Save a Copy…") })
            let keep = buttons.first { $0.title == L10n.text("Keep Current") || $0.keyEquivalent == "\u{1b}" }
            keep?.performClick(nil)
            try await WorkspaceVerification.wait("Conflict sheet remained open") { self.window.attachedSheet == nil }
            check("R07.keepLocal", try doc.committedText == local && Data(contentsOf: url) == Data("external revision updated again".utf8))
        }
        func diskBytesEqual(_ data: Data) throws -> Bool { try disk() == data }

        func compatibility() throws {
            func titles(_ menu: NSMenu?) -> [String] {
                menu?.items.flatMap { [$0.title] + titles($0.submenu) } ?? []
            }
            for (kind, sample, token, title) in [
                ("link","[example](https://example.com)","example","Open Link"),
                ("table","| A | B |\n|---|---|\n| item | text |\n","item","Delete Table"),
                ("code","~~~swift\nlet item = 1\n~~~\n","item","Copy Code Block Contents"),
                ("math","$$\nx+y\n$$\n","x+y","Edit Formula"),
                ("plain","text","text","Copy as Markdown")
            ] {
                try reset(sample)
                let hit = (sample as NSString).range(of: token).location
                view.move(to: hit)
                render()
                let rect = view.caretRect(at: hit)
                let point = view.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
                let menu = view.menu(for: WorkspaceVerification.mouse(.rightMouseDown, at: point, in: window))
                let names = titles(menu)
                WorkspaceVerification.log("Menu \(kind) \(menu?.items.map(\.title) ?? [])")
                check("R10.menu." + kind, names.contains(L10n.text(title)))
            }
            let link = "[target](#destination)\n\n# Destination\n"
            try reset(link, at: 0)
            render()
            let rect = view.caretRect(at: 3)
            let point = view.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
            view.mouseDown(with: WorkspaceVerification.mouse(.leftMouseDown, at: point, in: window))
            check("R06.anchorClick", view.selection.location == (link as NSString).range(of: "Destination").location)
            let fixture = URL(fileURLWithPath: ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_SAMPLES"]!)
            let png = fixture.appendingPathComponent("assets/sample image.png")
            let imageURL = folder.appendingPathComponent("fixture.png")
            try FileManager.default.copyItem(at: png, to: imageURL)
            try WorkspaceVerification.require(NSImage(contentsOf: imageURL) != nil, "Invalid image fixture")
            let saved = folder.appendingPathComponent("image.md")
            let markdown = "![local](fixture.png)\n"
            try Data(markdown.utf8).write(to: saved)
            doc.fileURL = saved
            try reset(markdown)
            render()
            check("R06.localImage", view.placements.first?.block.diagram != nil)
            try reset("**text**")
            view.selectAll(nil)
            view.copy(nil)
            check("R10.richClipboard", view.editingPasteboard.types?.contains(TyporaClipboard.type) == true)
            AppPreferences.pairsBrackets = true
            try reset("")
            view.insertText("(")
            check("R11.pair", view.string == "()" && view.selection.location == 1)
            try reset("abc")
            view.setSelectedRange(NSRange(location: 0, length: 2))
            view.setMarkedText("拼", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selection)
            view.cancelOperation(nil)
            check("R02.cancelSelection", doc.committedText == "abc" && view.selection == NSRange(location: 0, length: 2))
            let sample = "| A | B |\n|---|---|\n| x | y |\n|   |   |\n"
            let before = (sample as NSString).range(of: "|   |").location
            try reset(sample, at: before + 4)
            view.deleteBackward(nil)
            check("R10.emptyRowDelete", view.string == String(sample.prefix(before)))
            try reset("abc")
            view.insertText("z")
            check("R02.undoTarget", window.undoManager === doc.undoManager && doc.undoManager?.canUndo == true)
        }

        func samples() async throws {
            let env = ProcessInfo.processInfo.environment
            let root = URL(fileURLWithPath: env["WORKSPACE_VERIFY_SAMPLES"]!)
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "md" }
            try WorkspaceVerification.require(!files.isEmpty, "No Markdown fixtures")
            AppPreferences.rendersMermaid = false
            for file in files.sorted(by: { $0.path < $1.path }) {
                let bytes = try Data(contentsOf: file)
                try doc.read(from: bytes, ofType: "Markdown")
                doc.toggleEditorSource(nil)
                doc.toggleEditorSource(nil)
                check("R04.fixture." + file.lastPathComponent, try disk() == bytes && !view.placements.isEmpty)
            }
            if let path = env["WORKSPACE_VERIFY_SPEC_CASES"], !path.isEmpty {
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                let cases = try JSONDecoder().decode([String].self, from: data)
                try WorkspaceVerification.require(cases.count == 1329, "Incomplete CommonMark/GFM fixtures")
                var mismatches = [Int]()
                for (index, source) in cases.enumerated() {
                    try autoreleasepool {
                        let bytes = Data(source.utf8)
                        try doc.read(from: bytes, ofType: "Markdown")
                        doc.toggleEditorSource(nil)
                        doc.toggleEditorSource(nil)
                        if try disk() != bytes || view.placements.isEmpty { mismatches.append(index + 1) }
                    }
                }
                WorkspaceVerification.log("Standards roundtrip \(cases.count) mismatches \(mismatches)")
                check("R04.standardRoundtrip", mismatches.isEmpty)
            }
            let rows = (1...180).map { "| \($0) | 重访第 \($0) 行 " + String(repeating: "中文换行 ", count: 20) + " |\n" }
            try reset("| A | B |\n|---|---|\n" + rows.joined(), at: 0)
            let clip = view.enclosingScrollView!.contentView
            clip.scroll(to: CGPoint(x: 0, y: 360))
            render()
            await WorkspaceVerification.pause(0.1)
            // Pin the baseline after AppKit has settled the content insets.
            clip.scroll(to: CGPoint(x: 0, y: 360))
            view.renderer.capturePixels = true
            view.renderer.invalidate()
            view.needsDisplay = true
            render()
            await WorkspaceVerification.pause(0.1)
            let initialBounds = view.visibleRect
            let strip = view.renderer.surface.frame
            let image = view.renderer.snapshot
            clip.scroll(to: CGPoint(x: 0, y: 1800))
            render()
            await WorkspaceVerification.pause(0.1)
            let changed = view.renderer.snapshot != image && clip.bounds.minY > 1000
            clip.scroll(to: CGPoint(x: 0, y: 360))
            render()
            await WorkspaceVerification.pause(0.1)
            WorkspaceVerification.log("Table changed=\(changed) before=\(initialBounds) after=\(view.visibleRect) strips=\(strip),\(view.renderer.surface.frame) image=\(image?.count ?? -1) now=\(view.renderer.snapshot?.count ?? -1) submissions=\(view.renderer.submissions)")
            check("R10.tableRevisit", changed && initialBounds == view.visibleRect &&
                  strip == view.renderer.surface.frame && image != nil && image == view.renderer.snapshot)
            view.renderer.capturePixels = false
            AppPreferences.rendersMermaid = true
            let bytes = try Data(contentsOf: root.appendingPathComponent("mermaid-complex.md"))
            try doc.read(from: bytes, ofType: "Markdown")
            let deadline = WorkspaceVerification.time() + 20
            while view.placements.filter({ $0.block.diagram != nil }).count < 9, WorkspaceVerification.time() < deadline {
                await WorkspaceVerification.pause(0.1)
            }
            let diagrams = view.placements.filter { $0.block.diagram != nil }
            WorkspaceVerification.log("Mermaid previews \(diagrams.count)")
            check("R10.diagrams", diagrams.count == 9)
            check("R10.invalidDiagram", view.placements.contains { $0.line.diagram != nil && $0.block.diagram == nil })
            if let item = diagrams.first, let offset = item.line.diagram?.opening {
                view.move(to: offset)
                view.editMermaidSource(nil)
                check("R10.editDiagram", try disk() == bytes && view.placement(at: offset)?.block.diagram == nil)
            }
        }

        func checkNeighborPixels() async throws {
            guard let scale = view.window?.backingScaleFactor else { throw CocoaError(.fileReadUnknown) }
            let renderer = view.renderer
            let clip = view.enclosingScrollView!.contentView
            let beforeScroll = renderer.submissions
            var firstBandStep: Int?
            for step in 0..<480 {
                if renderer.covers(view.bounds, scale: scale) { break }
                let offset = min(step % 240, 240 - step % 240)
                clip.scroll(to: CGPoint(x: 0, y: CGFloat(offset) * clip.bounds.height / 60))
                render()
                if firstBandStep == nil, renderer.extensionLayer.sublayers?.isEmpty == false {
                    firstBandStep = step
                }
                await WorkspaceVerification.pause(1.0 / 60)
            }
            CATransaction.flush()
            let tiles = renderer.extensionLayer.sublayers ?? []
            let firstHeight = tiles.first?.frame.height ?? 0
            WorkspaceVerification.log("neighbors firstStep=\(firstBandStep ?? -1) height=\(firstHeight) extraSubmissions=\(renderer.submissions - beforeScroll)")
            check("neighbors.coverage", !tiles.isEmpty && view.hasDisplayCoverage(view.bounds, scale: scale))
            check("neighbors.budget", renderer.bytes <= 128 * 1024 * 1024)
            let painted = renderer.paints, submitted = renderer.submissions
            let end = view.bounds.height - clip.bounds.height
            var complete = true
            for fraction: CGFloat in [0.8, 0.1, 1, 0.35, 0] {
                clip.scroll(to: CGPoint(x: 0, y: end * fraction))
                render()
                complete = complete && view.hasDisplayCoverage(clip.bounds, scale: scale)
            }
            check("neighbors.revisit", complete && painted == renderer.paints && submitted == renderer.submissions)
            WorkspaceVerification.log("neighbors bytes=\(renderer.bytes) layers=\(tiles.count)")
            if let item = view.placements.first(where: {
                $0.block.diagram != nil && $0.rect.height * scale > 1024 &&
                    !renderer.surface.frame.intersects($0.rect)
            }) {
                // Force a jump from layer translation back to the regular
                // Metal path. It should blit the very same diagram storage.
                let count = renderer.paints
                renderer.capturePixels = true
                renderer.invalidate()
                renderer.present(item.rect, placements: view.blocks(in: item.rect), scale: scale, theme: view.editorTheme)
                let shared = renderer.snapshot
                check("diagram.shared", renderer.sharedDiagrams > 0 && renderer.paints == count &&
                      renderer.submissions == submitted + 1 && shared != nil)
                renderer.invalidate(clear: true)
                renderer.present(item.rect, placements: view.blocks(in: item.rect), scale: scale, theme: view.editorTheme)
                check("diagram.pixels", renderer.paints > count && renderer.snapshot == shared)
            }
            // Compare each displayed surface with the original full-width
            // Metal path. This includes pixel rounding at cell borders and
            // the GPU clear in margins between adjacent paragraphs.
            renderer.invalidate(clear: true)
            check("neighbors.discard", renderer.extensionLayer.sublayers?.isEmpty != false && renderer.bytes == 0)
            renderer.capturePixels = true
            renderer.fullWidthReference = true
            var matched = 0
            for tile in tiles {
                renderer.invalidate(clear: true)
                let before = renderer.submissions
                renderer.present(tile.frame, placements: view.blocks(in: tile.frame), scale: scale, theme: view.editorTheme)
                guard let pixels = tile.contents as? IOSurface,
                      renderer.metal, renderer.submissions == before + 1,
                      let reference = renderer.snapshot, reference.count == pixels.width * pixels.height * 4,
                      pixels.lock(options: .readOnly, seed: nil) == 0 else { throw CocoaError(.fileReadUnknown) }
                defer { pixels.unlock(options: .readOnly, seed: nil) }
                let bytes = pixels.width * 4
                let equal = reference.withUnsafeBytes { buffer in
                    (0..<pixels.height).allSatisfy { row in
                        memcmp(buffer.baseAddress! + row * bytes, pixels.baseAddress + row * pixels.bytesPerRow, bytes) == 0
                    }
                }
                if equal { matched += 1 } else {
                    WorkspaceVerification.log("Neighbor mismatch at \(tile.frame)")
                }
            }
            WorkspaceVerification.log("neighbors pixels=\(matched)/\(tiles.count)")
            check("neighbors.pixels", matched == tiles.count)
            renderer.fullWidthReference = false
            renderer.invalidate(clear: true)
            renderer.capturePixels = false
            view.needsDisplay = true
            render()
            view.setMemoryConstrained(true)
            check("neighbors.pressure", renderer.bytes == 0 && renderer.extensionLayer.sublayers?.isEmpty != false)
            render()
            check("neighbors.pressureFallback", view.hasDisplayCoverage(clip.bounds, scale: scale))
            view.setMemoryConstrained(false)
        }

        // The cache must match both the full document and the diagram.
        // Exercise the same authenticated bytes used when reopening from disk.
        func checkDiagramCache() async throws {
            let original = "# \(UUID().uuidString)\n\n```mermaid\nflowchart LR\nA --> B\n```\n"
            func prepare(_ text: String) throws -> EngineDiagramCache.Preview {
                let result = EngineDiagramCache.prepare(document: text, layout: MarkdownLiveLayout(text),
                                                        cancelled: { false })
                guard let preview = result.values.first else { throw CocoaError(.fileReadUnknown) }
                return preview
            }
            let item = try prepare(original)
            let url = item.entry.file
            defer { try? FileManager.default.removeItem(at: url) }
            check("PDF.cold", item.pdf == nil)
            let bytes = Data(original.utf8)
            item.entry.save(bytes)
            await withCheckedContinuation { done in
                EngineDiagramCache.queue.async { done.resume() }
            }
            var stored = try Data(contentsOf: url)
            check("PDF.noPlaintext", stored.range(of: bytes) == nil)
            check("PDF.exact", try prepare(original).pdf == bytes)
            check("PDF.newRevision", try prepare(original + "\n").pdf == nil)
            check("PDF.newDiagram", try prepare(original.replacingOccurrences(of: "B", with: "C")).pdf == nil)
            stored[stored.count / 2] ^= 1
            try stored.write(to: url)
            check("PDF.tamper", try prepare(original).pdf == nil)
            try stored.prefix(5).write(to: url)
            check("PDF.truncated", try prepare(original).pdf == nil)
        }

        func loadPixelFixture(_ bytes: Data) async throws {
            try doc.read(from: bytes, ofType: "Markdown")
            try await WorkspaceVerification.wait("Timed out waiting for Mermaid in pixel reference") {
                guard let layout = self.view.syntax else { return false }
                let openings = layout.lines.values.filter { $0.range.location == $0.diagram?.opening }.count
                return openings > 0 && openings == self.view.placements.filter { $0.block.diagram != nil }.count
            }
            render()
            await WorkspaceVerification.pause(0.15)
        }

        // Read back the real Metal drawable after the viewport has left the
        // cache. Each reference uses a fresh render at the exact same offset.
        func checkRevisitPixels() async throws {
            let input = ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_SCROLL_FILE"]!
            let bytes = try Data(contentsOf: URL(fileURLWithPath: input))
            try await loadPixelFixture(bytes)
            func checkSource(_ stage: String) throws {
                check("metal.source.\(stage)", try disk() == bytes)
                check("metal.unedited.\(stage)", !doc.isDocumentEdited && !view.hasMarkedText())
            }
            try checkSource("loaded")
            let renderer = view.renderer
            let clip = view.enclosingScrollView!.contentView
            let saved = clip.bounds.origin
            renderer.capturePixels = true
            renderer.fullWidthReference = false
            defer {
                renderer.capturePixels = false
                renderer.invalidate(clear: true)
                clip.scroll(to: saved)
                view.needsDisplay = true
                render()
            }
            let bottom = view.bounds.height - clip.bounds.height
            let stops = stride(from: CGFloat.zero, to: bottom, by: clip.bounds.height * 0.9).map { $0 } + [bottom]
            var reference: [SHA256.Digest] = []
            func visit(_ y: CGFloat) throws -> SHA256.Digest {
                clip.scroll(to: CGPoint(x: 0, y: y))
                // Keep caches, force a presentation even on overlapping stops.
                renderer.invalidate()
                let before = renderer.submissions
                view.needsDisplay = true
                render()
                guard renderer.metal, renderer.submissions > before, renderer.bytes <= 64 * 1024 * 1024,
                      view.hasDisplayCoverage(clip.bounds, scale: window.backingScaleFactor),
                      let pixels = renderer.snapshot else { throw CocoaError(.fileReadUnknown) }
                return SHA256.hash(data: pixels)
            }
            for y in stops {
                renderer.invalidate(clear: true)
                reference.append(try visit(y))
            }
            try checkSource("reference")
            renderer.invalidate(clear: true)
            let before = renderer.restores
            for round in 1...2 {
                var matches = 0
                for (i, y) in stops.enumerated() where try visit(y) == reference[i] { matches += 1 }
                check("metal.revisit.\(round)", matches == stops.count)
                try checkSource("revisit.\(round)")
            }
            WorkspaceVerification.log("metal.revisit stops=\(stops.count) restored=\(renderer.restores - before)")
            check("metal.restore", renderer.restores > before)
            renderer.invalidate(clear: true)
            check("metal.release", renderer.bytes == 0)
        }

        // The initial display is a Core Animation surface. Compare it to
        // a separately rendered full-width Metal frame, including margins.
        func checkOpeningPixels() throws {
            let renderer = view.renderer
            guard let layout = view.syntax, layout.hasDiagrams, let scale = view.window?.backingScaleFactor
            else { throw CocoaError(.fileReadUnknown) }
            let clip = view.enclosingScrollView!.contentView
            clip.scroll(to: .zero)
            let count = renderer.submissions
            view.loadInitialMarkdown(view.string, layout: layout, selection: nil, affinity: .downstream)
            render()
            let rect = renderer.surface.frame
            guard view.placements.count <= 384, rect.width * scale <= 2048, rect.height * scale <= 2048,
                  view.bounds.height <= rect.height * EditorRenderer.heightLimit else {
                check("opening.outsideLimit", !renderer.hasOpeningSurface && renderer.submissions > count)
                return
            }
            check("opening.mounted", renderer.hasOpeningSurface && renderer.submissions == count &&
                  view.hasDisplayCoverage(clip.bounds, scale: scale))
            guard let original = renderer.surface.contents as? IOSurface else { throw CocoaError(.fileReadUnknown) }
            let visible = view.blocks(in: rect)
            let paints = renderer.paints
            renderer.invalidate()
            let cached = renderer.bytes
            let displayed = renderer.presentOpening(rect, placements: visible, scale: scale, theme: view.editorTheme)
            check("opening.reuse", displayed && (renderer.surface.contents as? IOSurface) === original &&
                  renderer.paints == paints && renderer.bytes == cached && cached >= IOSurfaceGetAllocSize(original))
            renderer.capturePixels = true
            renderer.fullWidthReference = true
            defer {
                renderer.fullWidthReference = false
                renderer.capturePixels = false
                renderer.invalidate(clear: true)
                view.needsDisplay = true
                render()
            }
            renderer.invalidate()
            renderer.present(rect, placements: visible, scale: scale, theme: view.editorTheme)
            check("opening.jump", !renderer.hasOpeningSurface && renderer.submissions == count + 1 &&
                  view.hasDisplayCoverage(clip.bounds, scale: scale))
            guard let data = renderer.snapshot, data.count == original.width * original.height * 4,
                  original.lock(options: .readOnly, seed: nil) == 0 else { throw CocoaError(.fileReadUnknown) }
            defer { original.unlock(options: .readOnly, seed: nil) }
            let rowSize = original.width * 4
            let equal = data.withUnsafeBytes { bytes in
                (0..<original.height).allSatisfy { row in
                    memcmp(bytes.baseAddress! + row * rowSize,
                           original.baseAddress + row * original.bytesPerRow, rowSize) == 0
                }
            }
            check("opening.pixels", equal)
            renderer.invalidate(clear: true)
            check("opening.clear", !renderer.hasOpeningSurface && renderer.bytes == 0)
        }

        func pixels() async throws {
            let env = ProcessInfo.processInfo.environment
            let source = try Data(contentsOf: URL(fileURLWithPath: env["WORKSPACE_VERIFY_SCROLL_FILE"]!))
            try await loadPixelFixture(source)
            let clip = view.enclosingScrollView!.contentView
            check("neighbors.noIdleWork", view.renderer.extensionLayer.sublayers?.isEmpty != false)
            // Whole-document coverage only applies to bounded inputs. Exercise
            // that path on a separate table when the input is too tall, then
            // compare every viewport of the original input at full width.
            let oversized = view.bounds.height > view.renderer.surface.frame.height * 16
            if oversized {
                WorkspaceVerification.log("Checking neighbor surfaces on a separate bounded table")
                let rows = (1...48).map { "| \($0) | Markdown 表格 \($0) |" }.joined(separator: "\n")
                try reset("| ID | Text |\n|---|---|\n" + rows, at: 0)
                clip.scroll(to: .zero)
                render()
            }
            clip.scroll(to: CGPoint(x: 0, y: 12))
            render()
            try await checkNeighborPixels()
            if oversized {
                view.renderer.capturePixels = false
                try await loadPixelFixture(source)
            }
            clip.scroll(to: .zero)
            view.renderer.capturePixels = true
            func capture(full: Bool) throws -> Data {
                view.renderer.fullWidthReference = full
                view.renderer.invalidate(clear: true)
                let before = view.renderer.submissions
                view.needsDisplay = true
                render()
                guard view.renderer.submissions > before, let image = view.renderer.snapshot else {
                    throw CocoaError(.fileReadUnknown)
                }
                return image
            }
            let maxY = view.bounds.height - clip.bounds.height
            var y: CGFloat = 0
            var n = 0
            while true {
                clip.scroll(to: CGPoint(x: 0, y: y))
                let actual = try capture(full: false)
                let rect = view.renderer.surface.frame
                let reference = try capture(full: true)
                check("pixels.\(n)", rect == view.renderer.surface.frame && actual == reference)
                n += 1
                if y >= maxY { break }
                y = min(maxY, y + clip.bounds.height * 0.8)
            }
            view.renderer.capturePixels = false
            try checkOpeningPixels()
            check("pixels.source", try disk() == source)
            check("pixels.unedited", !doc.isDocumentEdited && !view.hasMarkedText())
        }

        func large(width: Int) throws {
            let line = String(repeating: "a", count: width - 1) + "\n"
            let text = String(repeating: line, count: 5 * 1024 * 1024 / width) + "目标"
            let start = WorkspaceVerification.time()
            try reset(text)
            WorkspaceVerification.log("large width=\(width) loaded=\(WorkspaceVerification.time() - start)")
            let match = (text as NSString).range(of: "目标", options: .backwards)
            doc.revealSearchMatch("目标", near: match)
            check("R08.find.\(width)", view.selection == match)
            view.insertText("Z")
            render()
            check("R08.edit.\(width)", try disk() == Data((text.dropLast(2) + "Z").utf8))
            WorkspaceVerification.log("large width=\(width) elapsed=\(WorkspaceVerification.time() - start)")
        }
    }

    static func verifyLargeOpens() async throws {
        let folder = try fixtureRoot().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var slow: [String] = []
        for label in ["lines", "single"] {
            let count = 5 * 1024 * 1024
            let line = label == "lines" ? String(repeating: "a", count: 511) + "\n" : "a"
            let bytes = Data(String(repeating: line, count: count / line.utf8.count).utf8)
            var times: [Double] = []
            for index in 1...10 {
                let url = folder.appendingPathComponent("\(label)-\(index).md")
                try bytes.write(to: url)
                let start = time()
                let (opened, existing) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
                guard !existing, let doc = opened as? MarkdownDocument, let host = doc.workspace?.host else {
                    throw CocoaError(.fileReadUnknown)
                }
                positionTestWindow(host)
                host.contentView?.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                CATransaction.flush()
                guard let view = engine(in: host.contentView), view.isEditable,
                      view.window === host, view.renderer.metal, view.renderer.submissions > 0,
                      view.placements.last.map({ NSMaxRange($0.range) }) == count else {
                    throw NSError(domain: "No editable large document", code: 1)
                }
                let elapsed = time() - start
                times.append(elapsed)
                log("open sample=\(label) run=\(index) seconds=\(elapsed) MiB=\(footprint())")
                let encoded = try doc.data(ofType: "Markdown")
                try require(encoded == bytes, "Large document changed on open")
                doc.close()
                try FileManager.default.removeItem(at: url)
                await pause(0.1)
            }
            times.sort()
            let median = (times[4] + times[5]) / 2
            log("open sample=\(label) median=\(median)")
            if median > 2 { slow.append(label) }
        }
        try require(slow.isEmpty, "Large open exceeded 2 seconds: \(slow)")
        log("PASS engine large-open")
    }

    static func verifyEngineScenario(_ mode: String) async throws {
        let audit = try Audit()
        defer { enginePasteboard.releaseGlobally() }
        await pause(0.2)
        switch mode {
        case "audit":
            try await audit.checkTitleBar()
            try await audit.checkStatusBar()
            try audit.sourceAndEditing()
            try audit.files()
            try await audit.checkDiagramCache()
        case "compatibility": try audit.compatibility()
        case "conflict": try await audit.conflict()
        case "samples": try await audit.samples()
        case "pixels": try await audit.pixels()
        case "metal-revisit": try await audit.checkRevisitPixels()
        case "large": try audit.large(width: 512)
        case "long-line":
            // Core Text can block the main thread. Bound this isolated stress process.
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) {
                fputs("FAIL long-line timed out after 30 seconds\n", stderr)
                exit(1)
            }
            try audit.large(width: 5 * 1024 * 1024)
        default: throw CocoaError(.featureUnsupported)
        }
        log("RESULT \(mode) passed=\(audit.passed) failures=\(audit.failures)")
        try require(audit.failures.isEmpty, "Engine \(mode) failed \(audit.failures)")
        log("PASS engine \(mode)")
    }
}
