import AppKit
import Darwin
import QuartzCore

@main
@MainActor
enum WorkspaceVerification {
    static func positionTestWindow(_ window: NSWindow) {
        guard let screen = window.screen ?? NSScreen.main else { return }
        if RevisitedParagraphPrototype.sRGBWindow { window.colorSpace = .sRGB }
        // The two-drag probe uses one fixed display. Match its profile when creating cold layers.
        if RevisitedParagraphPrototype.matchesDisplay, MarkdownWrappedTableRow.dragColorSpace == nil {
            MarkdownWrappedTableRow.dragColorSpace = window.colorSpace?.cgColorSpace ?? screen.colorSpace?.cgColorSpace
        }
        let area = screen.visibleFrame
        window.setFrameTopLeftPoint(NSPoint(x: max(area.minX, area.maxX - window.frame.width), y: area.maxY))
    }

    private static let request = ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_MODE"] ?? "features"
    private static let engineSuite = request.hasPrefix("engine-")
    private static let mode = engineSuite ? String(request.dropFirst("engine-".count)) : request

    // Never let an engine run silently exercise the other editor.
    private static func activeInput(in view: NSView?) -> (any WorkspaceEditor & NSTextInputClient)? {
        if engineSuite { return engine(in: view) }
        return editor(in: view)
    }
    static let readerBaseline = mode == "repeat-drag-reader-base"
    private static let readerPixels = mode == "reader-line-pixels" || mode == "reader-frame-pixels"
    static let readerLines = readerPixels || mode == "repeat-drag-reader-lines" || mode == "reader-preview-lines"
    static let glyphReader = mode == "repeat-drag-reader-glyph" || mode == "reader-preview-glyph"
    static let retainedReader = mode == "repeat-drag-reader-retained" || mode == "reader-preview-retained"
    static let panReader = retainedReader || mode == "repeat-drag-reader-pan" || mode == "reader-preview-pan"
    static let surfaceReader = panReader || mode == "repeat-drag-reader-surface" || mode == "reader-preview-surface"
    static let batchReader = surfaceReader || mode == "repeat-drag-reader-batch" || mode == "reader-preview-batch"
    static let demandReader = batchReader || glyphReader || mode == "repeat-drag-reader-visible" || mode == "reader-preview-visible"
    static let gridReader = mode == "repeat-drag-reader-grid" || mode == "reader-preview-grid"
    static let coldReader = mode == "repeat-drag-reader-cold" || mode == "reader-preview-cold"
    static let trackingReader = demandReader || gridReader || coldReader || mode == "repeat-drag-reader-track" || mode == "reader-preview-track"
    static let cachedReader = trackingReader || mode == "repeat-drag-reader-warm" || mode == "reader-preview-warm"
    private static let readerMode = batchReader || glyphReader || mode == "repeat-drag-reader-visible" || mode == "repeat-drag-reader-grid" || mode == "repeat-drag-reader-cold" || mode == "repeat-drag-reader-track" || mode == "repeat-drag-reader-warm" || readerBaseline || mode == "repeat-drag-reader" || mode == "repeat-drag-reader-lines"
    private static let engineMode = mode == "repeat-drag-engine"
    private static let readerComparison = engineMode || readerMode || mode == "repeat-drag-native"

    static func main() {
        let app = NSApplication.shared
        MarkdownWrappedTableRow.disableReaderSmoothing = glyphReader
        MarkdownWrappedTableRow.shareReaderRows = surfaceReader
        let repeatedDrag = [
            "repeat-drag-engine", "repeat-drag-native", "repeat-drag-reader", "repeat-drag-reader-base", "repeat-drag-reader-lines", "repeat-drag-reader-warm", "repeat-drag-reader-track", "repeat-drag-reader-cold", "repeat-drag-reader-grid", "repeat-drag-reader-visible", "repeat-drag-reader-glyph", "repeat-drag-reader-batch", "repeat-drag-reader-surface", "repeat-drag-reader-pan", "repeat-drag-reader-retained",
            "repeat-drag", "repeat-drag-layers", "repeat-drag-surfaces", "repeat-drag-pan",
            "repeat-drag-tracking", "repeat-drag-atlas", "repeat-drag-direct", "repeat-drag-once", "repeat-drag-display",
            "repeat-drag-warm", "repeat-drag-warmline",
            "repeat-drag-half", "repeat-drag-threequarters", "repeat-drag-uniform", "repeat-drag-display-surface",
            "repeat-drag-landing", "repeat-drag-spaced", "repeat-drag-reuse",
            "repeat-drag-lines", "repeat-drag-clipped", "repeat-drag-selective", "repeat-drag-masks",
            "repeat-drag-shared", "repeat-drag-staged", "repeat-drag-ahead", "repeat-drag-aligned",
            "repeat-drag-cold", "repeat-drag-color", "repeat-drag-srgb",
            "repeat-drag-prepared", "repeat-drag-scroller"
        ].contains(mode)
        let measuresSingleDocument = repeatedDrag || mode == "single-document-cpu" || mode == "single-document-scroll-cpu"
        app.setActivationPolicy(measuresSingleDocument ? .prohibited : .regular)
        _ = RecentDocumentController()
        AppPreferences.registerDefaults()
        EngineEditor.enabled = engineMode || engineSuite || mode == "engine"
        if measuresSingleDocument { AppPreferences.theme = .system }
        AppPreferences.openNewDocumentOnLaunch = false
        AppPreferences.launchLocation = nil
        if mode != "restore", mode != "tab-reorder-restore" { AppPreferences.previousSession = [] }
        let delegate = ApplicationDelegate()
        app.delegate = delegate
        delegate.installMenus(on: app)
        if mode == "outline-click" {
            app.finishLaunching()
            do {
                try verifyOutlineClick()
                exit(0)
            } catch {
                fputs("\(error)\n", stderr)
                exit(1)
            }
        }
        withExtendedLifetime(delegate) {
            Task {
                do {
                    app.activate(ignoringOtherApps: true)
                    switch mode {
                    case "engine": try await verifyEngine()
                    case "large-open": try await verifyLargeOpens()
                    case "audit", "pixels", "metal-revisit", "compatibility", "conflict", "samples", "large", "long-line":
                        try await verifyEngineScenario(mode)
                    case "rapid-input": try await verifyRapidInput()
                    case "benchmark": try await benchmark(delegate.locations)
                    case "save-before-open": try await verifySaveBeforeOpen(delegate.locations)
                    case "deferred-open": try await verifyDeferredOpen(delegate.locations)
                    case "rapid-open": try await verifyRapidOpen(delegate.locations)
                    case "burst-cpu": try await benchmarkBurstCPU(delegate.locations)
                    case "rapid-tabs": try await verifyRapidTabs()
                    case "directory": try await benchmarkDirectory(delegate.locations)
                    case "sidebar-browse": try await verifySidebarBrowse()
                    case "file-tree": try await verifySharedFileTree(delegate.locations)
                    case "switch-state": try await verifySwitchState()
                    case "tab-height": try await verifyTabHeight()
                    case "tab-reorder": try await verifyTabReorder(delegate.locations)
                    case "tab-reorder-restore": try await verifyTabReorderRelaunch()
                    case "table-scroll-rows": try await verifyTableScrollRows()
                    case "table-borders": try await verifyTableBorders()
                    case "initial-projection": try await verifyInitialProjection(delegate.locations)
                    case "knob-drag": try await benchmarkKnobDrag(delegate.locations)
                    case "single-document-cpu", "single-document-scroll-cpu":
                        try await benchmarkWideScroll(delegate.locations, checkBudget: true, includeLoadInBudget: mode == "single-document-cpu")
                    case "reader-preview", "reader-preview-lines", "reader-preview-warm", "reader-preview-track", "reader-preview-cold", "reader-preview-grid", "reader-preview-visible", "reader-preview-glyph", "reader-preview-batch", "reader-preview-surface", "reader-preview-pan", "reader-preview-retained", "reader-line-pixels", "reader-frame-pixels":
                        AppPreferences.rendersMermaid = true
                        guard let path = ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_SCROLL_FILE"] else {
                            throw CocoaError(.fileReadNoSuchFile)
                        }
                        let source = try MarkdownFile(data: Data(contentsOf: URL(fileURLWithPath: path))).text
                        let (host, reader) = CoreTextReader.open(source, interactive: !readerPixels)
                        _ = try await reader.prepare()
                        if readerPixels {
                            try reader.measureBody(reference: mode == "reader-frame-pixels")
                            try reader.checkLinePixels()
                            log("PASS reader line pixels")
                        } else {
                            host.displayIfNeeded()
                            try reader.report("preview")
                            while host.isVisible { await pause(0.2) }
                            log("PASS reader preview")
                        }
                    case _ where repeatedDrag:
                        if mode == "repeat-drag-atlas" || RevisitedParagraphPrototype.direct {
                            let start = time(), initialCPU = cpu()
                            RevisitedParagraphPrototype.atlas = try GlyphAtlasPrototype()
                            log(String(format: "metalSetup wallMs=%.2f cpuMs=%.2f", (time()-start)*1000, (cpu()-initialCPU)*1000))
                        }
                        try await benchmarkWideScroll(delegate.locations, checkBudget: true, includeLoadInBudget: readerComparison, repeatForwardDrag: true)
                    case "wide-scroll": try await benchmarkWideScroll(delegate.locations)
                    case "wide-scroll-partial": try await benchmarkWideScroll(delegate.locations, partial: true)
                    case "wide-scroll-fragments": try await benchmarkWideScroll(delegate.locations, fragments: true)
                    case "restore": try await verifyRestoredSession()
                    case "pinyin": try await verifySystemPinyin()
                    default: try await verifyFeatures(delegate.locations)
                    }
                    exit(0)
                } catch {
                    fputs("\(error)\n", stderr)
                    exit(1)
                }
            }
            app.run()
        }
    }

    static func verifyOutlineClick() throws {
        let source = "# 第一节\n\n# 第二节\n"
        let headings = DocumentHeadings.read(source)
        var jumps: [Int] = []
        let sidebar = DocumentSidebar(
            drop: { _, _ in }, openFile: { _, _, _ in }, openHit: { _, _, _ in },
            snapshots: { [:] }, outlineInput: { .headings(headings) }, jump: { jumps.append($0) }
        )
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 280, height: 320),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = sidebar
        positionTestWindow(window)
        window.makeKeyAndOrderFront(nil)
        sidebar.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        func table(in view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.lazy.compactMap { table(in: $0) }.first
        }
        guard let outline = table(in: sidebar), outline.numberOfRows == 2 else {
            throw NSError(domain: "Missing outline", code: 1)
        }

        window.makeFirstResponder(outline)
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        for (click, row) in [1, 1, 0].enumerated() {
            jumps.removeAll()
            let rect = outline.rect(ofRow: row)
            let point = outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            NSApp.discardEvents(matching: [.leftMouseDragged, .leftMouseUp], before: nil)
            NSApp.postEvent(mouse(.leftMouseUp, at: point, in: window), atStart: true)
            outline.mouseDown(with: mouse(.leftMouseDown, at: point, in: window))
            try require(jumps == [headings[row].offset], "Outline row \(row) jumped \(jumps.count) times on click \(click + 1), selected \(outline.selectedRow)")
        }

        jumps.removeAll()
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                   timestamp: time(), windowNumber: window.windowNumber,
                                   context: nil, characters: down, charactersIgnoringModifiers: down,
                                   isARepeat: false, keyCode: 125)!
        outline.keyDown(with: key)
        try require(jumps == [headings[1].offset], "Keyboard outline navigation should jump once")
        log("PASS outline mouse and keyboard navigation")
    }

    static func verifyRapidInput() async throws {
        let previousWrap = AppPreferences.wrapsLines
        let previousCompletion = AppPreferences.emojiCompletion
        defer {
            AppPreferences.wrapsLines = previousWrap
            AppPreferences.emojiCompletion = previousCompletion
        }
        let keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { _ in nil }
        defer { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }
        AppPreferences.wrapsLines = true
        AppPreferences.emojiCompletion = false
        let workspace = DocumentWorkspace()
        let document = MarkdownDocument()
        let initial = "# 文章"
        try document.read(from: Data((initial + "\n下一行\n").utf8), ofType: "Markdown")
        workspace.add(document)
        workspace.show(document)
        workspace.host.contentView?.layoutSubtreeIfNeeded()
        guard let input = activeInput(in: workspace.host.contentView) else { throw CocoaError(.fileReadUnknown) }
        let examples: [(String, Int)] = [
            ("普通正文", 4), ("# 文章", 4), ("- 列表", 4), ("> 引用", 4),
            ("**加粗**", 4), ("[链接](https://example.com)", 3), ("行尾  ", 2),
            ("| A | B |\n| --- | --- |\n| x | y |", 33), ("    代码", 6),
            ("---", 3), ("标题\n---", 2), ("# title\n", 8), ("", 0),
            ("$$\na\n$$", 4), ("plain *abc* end", 10)
        ]
        let noRange = NSRange(location: NSNotFound, length: 0)
        var failures: [String] = []
        for (text, offset) in examples {
            let original = text + "\n下一行\n"
            let utf = original as NSString
            guard offset <= utf.length else { continue }
            for useIME in [false, true] {
                try document.read(from: Data(original.utf8), ofType: "Markdown")
                workspace.host.makeFirstResponder(input)
                let insertion = NSRange(location: offset, length: 0)
                if let native = input as? MarkdownTextView {
                    native.setSelectedRange(insertion, affinity: .upstream, stillSelecting: false)
                } else { input.setSelectedRange(insertion) }
                var expected = original
                var expectedPos = offset
                for i in 0..<12 {
                    let token = useIME ? "中" : (i.isMultiple(of: 2) ? "a" : "b")
                    if useIME {
                        input.setMarkedText("zh", selectedRange: NSRange(location: 2, length: 0), replacementRange: noRange)
                        input.insertText(token, replacementRange: input.markedRange())
                    } else {
                        input.insertText(token, replacementRange: noRange)
                    }
                    expected = (expected as NSString).replacingCharacters(in: NSRange(location: expectedPos, length: 0), with: token)
                    expectedPos += token.utf16.count
                    if document.committedText != expected || input.selectedRange().location != expectedPos {
                        failures.append("\(text.debugDescription) IME=\(useIME) step=\(i) cursor=\(input.selectedRange().location)/\(expectedPos) expected=\(expected.debugDescription) actual=\(document.committedText.debugDescription)")
                        break
                    }
                }
            }
        }
        for wraps in [true, false] {
            AppPreferences.wrapsLines = wraps
            input.applyPreferences()
            for source in ["", "短句\n下一行", "# 短标题\n下一行", "短标题\n====\n下一行",
                           "> [!NOTE]\n> 引用\n下一行"] {
                try document.read(from: Data(source.utf8), ofType: "Markdown")
                workspace.host.contentView?.layoutSubtreeIfNeeded()
                workspace.host.displayIfNeeded()
                let start = (source as NSString).range(of: "\n").location
                let offset = start == NSNotFound ? source.utf16.count : start
                input.setSelectedRange(NSRange(location: offset, length: 0))
                var previousText = source
                let firstY = input.firstRect(forCharacterRange: input.selectedRange(), actualRange: nil).minY
                let tokens = Array(repeating: ["a", "b", "c", " "], count: 5).flatMap { $0 }
                for (index, token) in tokens.enumerated() {
                    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                        timestamp: time(), windowNumber: workspace.host.windowNumber,
                                                        context: nil, characters: token, charactersIgnoringModifiers: token,
                                                        isARepeat: false, keyCode: ["a": 0, "b": 11, "c": 8, " ": 49][token]!) else { continue }
                    input.keyDown(with: event)
                    let caret = input.selectedRange()
                    let position = offset + index
                    previousText = (previousText as NSString).replacingCharacters(in: NSRange(location: position, length: 0), with: token)
                    if caret.location != position + 1 || document.committedText != previousText {
                        failures.append("key source=\(source.debugDescription) wraps=\(wraps) step=\(index) committed=\(document.committedText.debugDescription) expected=\(previousText.debugDescription) caret=\(caret.location)/\(position + 1)")
                        break
                    }
                    let rect = input.firstRect(forCharacterRange: caret, actualRange: nil)
                    if firstY != 0, rect.minY != 0, abs(firstY - rect.minY) > 15 {
                        failures.append("visual source=\(source.debugDescription) wraps=\(wraps) step=\(index) y=\(rect.minY)/\(firstY) width=\(input.frame.width)")
                        break
                    }
                    if index % 8 == 7 { await pause(0.010) }
                }
            }
        }
        for failure in failures { log(failure) }
        try require(failures.isEmpty, "Unexpected line or caret during a fast input burst")
        input.insertNewline(nil)
        try require(document.committedText.filter { $0 == "\n" }.count == 3, "Explicit Return did not insert a newline")

        AppPreferences.wrapsLines = true
        input.applyPreferences()
        let longLine = String(repeating: "可以自然折行的长句", count: 24)
        try document.read(from: Data(longLine.utf8), ofType: "Markdown")
        let top = input.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
        let bottom = input.firstRect(forCharacterRange: NSRange(location: longLine.utf16.count - 1, length: 1), actualRange: nil)
        let saved = try document.data(ofType: "Markdown")
        try require(bottom.minY < top.minY && saved == Data(longLine.utf8),
                    "Soft wrapping must preserve the long line on disk")
        log("PASS fast plain and marked-text input preserves line and caret")
    }

    static func log(_ line: String) { print(line); fflush(stdout) }
    static func time() -> Double { ProcessInfo.processInfo.systemUptime }
    static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw NSError(domain: message, code: 1) }
    }

    static func wait(_ description: String, for condition: () -> Bool) async throws {
        let deadline = time() + 5
        while !condition(), time() < deadline { await pause(0.03) }
        if !condition() {
            for workspace in DocumentWorkspace.open {
                let host = workspace.host
                log("timeout key=\(host.isKeyWindow) active=\(NSApp.isActive) first=\(String(describing: host.firstResponder.map { type(of: $0) })) selected=\(workspace.selected?.fileURL?.lastPathComponent ?? "-") tabs=\(workspace.tabs.count)")
            }
            throw NSError(domain: description, code: 1)
        }
    }

    nonisolated static func cpu() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) +
            Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let code = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(code == KERN_SUCCESS)
        return Double(info.phys_footprint) / 1048576
    }

    static func editor(in view: NSView?) -> MarkdownTextView? {
        if let editor = view as? MarkdownTextView { return editor }
        return view?.subviews.lazy.compactMap { editor(in: $0) }.first
    }

    static func fixtures(in target: URL) throws -> [URL] {
        let root = ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_CORPUS"] ?? "/Users/cheng/Code/DBUDevAgent/doc"
        let directory = URL(fileURLWithPath: root, isDirectory: true)
        let manager = FileManager.default
        let all = manager.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey],
                                     options: .skipsHiddenFiles)?.allObjects as? [URL] ?? []
        let sorted = all.filter { $0.pathExtension == "md" }.sorted { $0.path < $1.path }
        let chosen = sorted.enumerated().filter { $0.offset % max(1, sorted.count / 30) == 0 }.prefix(30).map(\.element)
        try require(chosen.count == 30, "Corpus must contain 30 fixtures")
        let files = try chosen.enumerated().map { index, original in
            let copy = target.appendingPathComponent("\(index)-\(original.lastPathComponent)")
            try manager.copyItem(at: original, to: copy)
            return copy
        }
        let size = try files.reduce(0) { try $0 + Data(contentsOf: $1).count }
        log("fixtures=\(files.count),bytes=\(size)")
        return files
    }

    static func verifySaveBeforeOpen(_ locations: OpenLocations) async throws {
        AppPreferences.savesBeforeSwitching = false
        let root = try fixtureRoot().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.md")
        let target = root.appendingPathComponent("target.md")
        let baseline = "# 正文\n"
        try baseline.write(to: source, atomically: true, encoding: .utf8)
        try "# 目标\n".write(to: target, atomically: true, encoding: .utf8)
        locations.open([source])
        try await wait("Source file did not open") {
            DocumentWorkspace.open.contains { $0.selected?.fileURL == source }
        }
        let workspace = DocumentWorkspace.open.first { $0.selected?.fileURL == source }!
        let document = workspace.selected!
        let insertion = NSRange(location: 0, length: 0)

        func choose(_ title: String) async throws {
            try await wait("Missing opening confirmation button: \(title)") {
                find(in: workspace.host.attachedSheet?.contentView, title: L10n.text(title)) != nil
            }
            find(in: workspace.host.attachedSheet?.contentView, title: L10n.text(title))?.performClick(nil)
        }

        func insert(_ text: String, range: NSRange) throws {
            guard let client = activeInput(in: workspace.host.contentView) else { throw CocoaError(.fileReadUnknown) }
            client.insertText(text, replacementRange: range)
            finishSyntheticInput(in: workspace.host)
        }
        try insert("存储 ", range: insertion)
        try await wait("Source document not marked edited") { document.isDocumentEdited }
        locations.openFromMenu([target], origin: workspace.host, directory: nil)
        try await choose("Cancel")
        try await wait("Cancel did not dismiss confirmation") { workspace.canChangeTab }
        let cancelledDisk = try String(contentsOf: source, encoding: .utf8)
        try require(workspace.selected === document && document.committedText == "存储 " + baseline &&
                    NSDocumentController.shared.document(for: target) == nil && cancelledDisk == baseline,
                    "Cancel changed the current editor, disk, or target")

        locations.openFromSidebar(target, root: root, mode: .files, origin: workspace.host)
        try await choose("Save")
        try await wait("Saving did not open the target") { workspace.selected?.fileURL == target }
        let saved = try String(contentsOf: source, encoding: .utf8)
        try require(saved == "存储 " + baseline && !document.isDocumentEdited,
                    "Save did not commit the Markdown bytes")
        try require(workspace.select(document), "Could not return to saved document")
        guard let originalEditor = activeInput(in: workspace.host.contentView), originalEditor.documentURL == source else {
            throw NSError(domain: "Saved source editor was not restored", code: 1)
        }
        workspace.host.makeFirstResponder(originalEditor)
        originalEditor.setSelectedRange(insertion)
        try insert("放弃 ", range: NSRange(location: NSNotFound, length: 0))
        try require(document.committedText == "放弃 " + saved, "Second edit did not reach the source editor")
        try await wait("Second edit was not marked dirty") { document.isDocumentEdited }
        locations.openFromSidebar(target, root: root, mode: .files, origin: workspace.host)
        try await choose("Don’t Save")
        try await wait("Discarding changes did not activate the target") { workspace.selected?.fileURL == target }
        let discardedDisk = try String(contentsOf: source, encoding: .utf8)
        try require(document.committedText == saved && discardedDisk == saved && !document.isDocumentEdited &&
                    document.undoManager?.canUndo != true, "Discard left unsaved changes or altered the disk")

        workspace.newTab(nil)
        let draft = workspace.selected!
        try require(draft.fileURL == nil, "New draft not selected")
        try insert("草稿", range: insertion)
        try await wait("Draft not marked edited") { draft.isDocumentEdited }
        locations.openFromSidebar(target, root: root, mode: .files, origin: workspace.host)
        try await choose("Don’t Save")
        try await wait("Discarding the draft did not activate the target") { workspace.selected?.fileURL == target }
        try require(draft.committedText.isEmpty && !draft.isDocumentEdited && draft.undoManager?.canUndo != true,
                    "Discard left the unnamed draft dirty")
        log("PASS opening confirmation: cancel, save UTF-8, discard existing edits, discard untitled draft")
    }

    static func verifyDeferredOpen(_ locations: OpenLocations) async throws {
        let root = try fixtureRoot().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootURL = root.resolvingSymlinksInPath()
        let batch = try (1...3).map { index in
            let url = rootURL.appendingPathComponent("deferred-\(index).md")
            try "# Original".write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        let workspace = DocumentWorkspace()
        let first = MarkdownDocument()
        let other = MarkdownDocument()
        for (content, document) in [("First", first), ("Other", other)] {
            try document.read(from: Data(content.utf8), ofType: "Markdown")
            workspace.add(document)
        }
        workspace.show(first)
        for url in batch {
            locations.openFromSidebar(url, root: rootURL, mode: .files, origin: workspace.host)
        }
        // Selecting another tab before the batch commits must cancel activation, not the path tabs.
        workspace.requestTabSelection(.document(other))
        try await wait("The deferred paths should appear in the tab strip") {
            batch.allSatisfy { url in workspace.tabs.contains { $0.url == url } }
        }
        await pause(0.45)
        try require(workspace.selected === other && batch.allSatisfy { NSDocumentController.shared.document(for: $0) == nil },
                    "A queued file must stay unread after selecting another tab")

        let changed = "# Picked up when selected"
        try changed.write(to: batch[2], atomically: true, encoding: .utf8)
        guard let deferred = workspace.tabs.first(where: { $0.url == batch[2] }) else {
            throw CocoaError(.fileReadUnknown)
        }
        let tabBar = workspace.host.contentView?.subviews.compactMap { $0 as? WorkspaceTabs }.first
        let scroll = tabBar?.subviews.compactMap { $0 as? NSScrollView }.first
        let stack = scroll?.documentView as? NSStackView
        guard let button = stack?.arrangedSubviews.compactMap({ $0 as? NSButton })
            .first(where: { $0.toolTip == batch[2].path }) else {
            throw NSError(domain: "The deferred path has no tab button", code: 1)
        }
        try require(button.subviews.compactMap { $0 as? NSButton }.isEmpty,
                    "An unselected tab should defer its close button")
        workspace.requestTabSelection(deferred)
        try await wait("The deferred tab should load after selection") { workspace.selected?.fileURL == batch[2] }
        try require(workspace.selected?.committedText == changed, "Deferred tab must read current disk contents")
        try require(batch.prefix(2).allSatisfy { NSDocumentController.shared.document(for: $0) == nil },
                    "Loading one path must leave the others stopped")
        try require(stack?.arrangedSubviews.contains(where: { $0 === button }) == true,
                    "The loaded document should reuse the path tab button")
        guard let close = button.subviews.compactMap({ $0 as? NSButton }).first, !close.isHidden else {
            throw NSError(domain: "The selected document has no visible close button", code: 1)
        }
        close.performClick(nil)
        try await wait("Closing the loaded tab must remove the loaded document") {
            !workspace.tabs.contains { $0.url == batch[2] }
        }
        for tab in workspace.tabs { tab.close() }

        let longSource = String(repeating: "A paragraph with **formatting**.\n", count: 400)
        var checks = 0
        do {
            _ = try MarkdownLiveLayout(longSource, cancelled: { checks += 1; return checks == 4 })
            throw NSError(domain: "Cancelled parsing returned a layout", code: 1)
        } catch is CancellationError {
            try require(checks == 4, "Parser should stop at its next cancellation checkpoint")
        }
        log("PASS queued opens stay unread when the tab selection changes")
    }

    private final class CPUPeak: @unchecked Sendable {
        private let queue = DispatchQueue(label: "workspace-verification.cpu-peak")
        private let timer: DispatchSourceTimer
        private var lastTime = ProcessInfo.processInfo.systemUptime
        private var lastCPU = 0.0
        private var peak = (percent: 0.0, start: 0.0, end: 0.0)
        private(set) var windows: [(percent: Double, start: Double, end: Double)]?

        init(recordsWindows: Bool = false) {
            if recordsWindows { windows = [] }
            timer = DispatchSource.makeTimerSource(queue: queue)
            lastCPU = WorkspaceVerification.cpu()
            timer.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50))
            timer.setEventHandler { [weak self] in self?.sample() }
            timer.resume()
        }

        private func sample(tail: Bool = false) {
            let now = ProcessInfo.processInfo.systemUptime
            let usage = WorkspaceVerification.cpu()
            guard now > lastTime else { return }
            let elapsed = now - lastTime
            let percent = 100 * (usage - lastCPU) / (tail ? max(0.05, elapsed) : elapsed)
            windows?.append((percent, lastTime, now))
            if percent > peak.percent { peak = (percent, lastTime, now) }
            lastCPU = usage
            lastTime = now
        }

        func finishWindow(includingTail: Bool = false) -> (percent: Double, start: Double, end: Double) {
            queue.sync {
                timer.cancel()
                if includingTail { sample(tail: true) }
                return peak
            }
        }

        @MainActor func logWindows(_ phase: String, since origin: Double) {
            for sample in windows ?? [] {
                WorkspaceVerification.log(String(format: "%@ windowMs=%.1f..%.1f cpu=%.2f withinBudget=%@",
                    phase, 1000 * (sample.start - origin), 1000 * (sample.end - origin), sample.percent,
                    sample.percent <= 5 ? "yes" : "no"))
            }
        }

        func finish() -> Double { finishWindow().percent }
    }

    static func benchmarkBurstCPU(_ locations: OpenLocations) async throws {
        let root = try fixtureRoot().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try fixtures(in: root).map { $0.resolvingSymlinksInPath() }

        for (range, interval) in [(0..<8, 0.040), (8..<16, 0.120), (16..<23, 0.180), (23..<30, 0.240)] {
            let workspace = DocumentWorkspace()
            let seed = MarkdownDocument()
            try seed.read(from: Data("Existing text\n".utf8), ofType: "Markdown")
            seed.useFolder(root)
            workspace.add(seed)
            workspace.show(seed)
            workspace.host.contentView?.layoutSubtreeIfNeeded()
            await pause(0.35)
            let sampler = CPUPeak()
            let initial = cpu()
            let start = time()
            let files = Array(urls[range])
            var previous = time()
            var lastClick = previous
            var presentations: Set<URL> = []
            for (index, file) in files.enumerated() {
                let deadline = start + Double(index) * interval
                while time() < deadline {
                    if let shown = workspace.selected?.fileURL { presentations.insert(shown) }
                    let now = time()
                    await pause(min(0.010, max(0, deadline - now)))
                }
                previous = lastClick
                lastClick = time()
                locations.openFromSidebar(file, root: root, mode: .files, origin: workspace.host)
            }
            let lastInterval = (lastClick - previous) * 1000
            let limit = time() + 5
            while workspace.selected?.fileURL != files.last, time() < limit {
                if let shown = workspace.selected?.fileURL { presentations.insert(shown) }
                await pause(0.005)
            }
            if workspace.selected?.fileURL != files.last {
                log("Burst later state: expected=\(files.last?.lastPathComponent ?? "none"), selected=\(workspace.selected?.fileURL?.lastPathComponent ?? "none"), visible=\(workspace.host.isVisible), tabs=\(workspace.tabs.map(\.displayName))")
            }
            try require(workspace.selected?.fileURL == files.last, "The latest queued file did not become visible")
            workspace.host.displayIfNeeded()
            CATransaction.flush()
            let latency = (time() - lastClick) * 1000
            presentations.insert(files.last!)
            let requested = workspace.tabs.compactMap(\.url).filter(files.contains)
            try require(requested.count == files.count && Set(requested) == Set(files),
                        "The batch did not preserve all requested paths")
            try require(editor(in: workspace.host.contentView)?.string == workspace.selected?.committedText,
                        "The rendered document differs from the last selected document")
            await pause(0.50)
            let peak = sampler.finish()
            let retained = files.count { NSDocumentController.shared.document(for: $0) != nil }
            log(String(format: "burst spacingMs=%.0f lastSpacingMs=%.1f files=%d retained=%d presented=%d peakCPU=%.1f cpuMs=%.1f finalMs=%.1f footprintMiB=%.2f",
                       interval * 1000, lastInterval, files.count, retained, presentations.count,
                       peak, (cpu() - initial) * 1000, latency, footprint()))
            workspace.tabs.forEach { $0.close() }
        }
        log("PASS measured 30 document opens")
    }

    static func verifyRapidOpen(_ locations: OpenLocations) async throws {
        let root = try fixtureRoot().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try fixtures(in: root).map { $0.resolvingSymlinksInPath() }
        let workspace = DocumentWorkspace()
        let seed = MarkdownDocument()
        try seed.read(from: Data("Existing text\n".utf8), ofType: "Markdown")
        workspace.add(seed)
        workspace.show(seed)
        AppPreferences.dropBehavior = .current

        func verifyBatch(_ files: [URL], open: () async -> Void) async throws {
            let initialCPU = cpu()
            await open()
            try await wait("All requested files should be in the same window") {
                workspace.tabs.filter { $0.url.map(files.contains) == true }.count == files.count &&
                    workspace.selected?.fileURL == files.last
            }
            workspace.host.displayIfNeeded()
            let newTabs = workspace.tabs.filter { $0.url.map(files.contains) == true }
            let registeredPaths = files.filter { NSDocumentController.shared.document(for: $0) != nil }
            let initialized = newTabs.compactMap(\.document).filter(\.hasRetainedWorkspaceEditor).count
            log(String(format: "rapidOpen files=%d,retainedEditors=%d,cpu=%.3f,footprintMiB=%.2f",
                       files.count, initialized, cpu() - initialCPU, footprint()))
            log("rapidOpen registeredDocuments=\(registeredPaths.count)")
            try require(registeredPaths == [files.last!], "Earlier paths must have no NSDocument or source")
            try require(newTabs.compactMap(\.url) == files, "Tab order should follow open requests")
            try require(initialized == 1, "Only the last opened document should have an editor")
            try require(activeInput(in: workspace.host.contentView)?.string == workspace.selected?.committedText,
                        "Latest file should be displayed")
            let fresh = "# Updated after the tab was created\n"
            try fresh.write(to: files[0], atomically: true, encoding: .utf8)
            workspace.requestTabSelection(newTabs[0])
            try await wait("The previous path should activate after reading") { workspace.selected?.fileURL == files[0] }
            try require(workspace.selected?.hasRetainedWorkspaceEditor == true &&
                        activeInput(in: workspace.host.contentView)?.string == fresh,
                        "The tab should read the latest bytes when selected")
        }

        let dropped = Array(urls.prefix(15))
        try await verifyBatch(dropped) { locations.openDropped(dropped, in: workspace.host) }
        for (index, spacing) in [0.040, 0.120, 0.180].enumerated() {
            let start = 15 + index * 5
            let browsed = Array(urls[start..<(start + 5)])
            try await verifyBatch(browsed) {
                for (index, file) in browsed.enumerated() {
                    if index != 0 { await pause(spacing) }
                    locations.openFromSidebar(file, root: root, mode: .files, origin: workspace.host)
                }
            }
        }
        try require(workspace.selected?.visibleSidebarMode == .files,
                    "Deferred file tree tab did not restore the sidebar mode")
        let panelFiles = try urls.prefix(3).enumerated().map { index, source in
            let file = root.appendingPathComponent("panel-\(index).md")
            try FileManager.default.copyItem(at: source, to: file)
            return file.resolvingSymlinksInPath()
        }
        let blankWorkspace = DocumentWorkspace()
        let blank = MarkdownDocument()
        blankWorkspace.add(blank)
        blankWorkspace.show(blank)
        locations.openFromMenu(panelFiles, origin: blankWorkspace.host, directory: nil)
        try await wait("Open panel did not replace the empty tab with the batch") {
            blankWorkspace.tabs.compactMap(\.url) == panelFiles && blank.workspace == nil
        }
        try require(blankWorkspace.selected?.fileURL == panelFiles.last &&
                    blankWorkspace.documents.compactMap(\.fileURL) == [panelFiles.last!],
                    "Open panel mounted an intermediate editor")
        let systemFiles = try urls.suffix(3).enumerated().map { index, source in
            let file = root.appendingPathComponent("system-\(index).md")
            try FileManager.default.copyItem(at: source, to: file)
            return file.resolvingSymlinksInPath()
        }
        NSApp.delegate?.application?(NSApp, open: Array(systemFiles.prefix(2)))
        await pause(0.015)
        NSApp.delegate?.application?(NSApp, open: [systemFiles[2]])
        func systemWorkspace() -> DocumentWorkspace? {
            DocumentWorkspace.open.first { $0.selected?.fileURL == systemFiles.last }
        }
        try await wait("System file opening should select the newest request") { systemWorkspace() != nil }
        let systemTabs = systemWorkspace()?.tabs.filter { $0.url.map(systemFiles.contains) == true } ?? []
        try require(systemTabs.compactMap(\.url) == systemFiles &&
                    systemTabs.compactMap(\.document).count == 1,
                    "Separate system deliveries should share one lazy batch")
        // Closing or moving a path-only tab must not create a document.
        guard let toClose = systemTabs.first, let toMove = systemTabs.dropFirst().first, let owner = systemWorkspace()
        else { throw CocoaError(.fileReadUnknown) }
        owner.requestClose([toClose])
        let target = DocumentWorkspace()
        owner.move(toMove, to: target)
        try require(toClose.workspace == nil && toMove.workspace === target &&
                    systemFiles.prefix(2).allSatisfy { NSDocumentController.shared.document(for: $0) == nil },
                    "Closing or moving an unread tab triggered a read")

        guard let firstPanel = blankWorkspace.tabs.first else { throw CocoaError(.fileReadUnknown) }
        NSApp.activate(ignoringOtherApps: true)
        blankWorkspace.host.makeKeyAndOrderFront(nil)
        try await wait("Panel window must receive keyboard focus") { blankWorkspace.host.isKeyWindow }
        let lastPanelText = blankWorkspace.selected?.committedText
        let firstPanelText = try MarkdownFile(data: Data(contentsOf: panelFiles[0])).text
        guard let pendingKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                               timestamp: time(), windowNumber: blankWorkspace.host.windowNumber, context: nil,
                                               characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6)
        else { throw CocoaError(.fileReadUnknown) }
        blankWorkspace.requestTabSelection(firstPanel)
        NSApp.postEvent(pendingKey, atStart: true)
        do {
            try await wait("Typing must wait for the unread file") {
                blankWorkspace.selected?.fileURL == panelFiles[0] && blankWorkspace.selected?.committedText != firstPanelText
            }
        } catch {
            log("keyFocus=\(blankWorkspace.host.isKeyWindow),sourceLoaded=\(blankWorkspace.selected?.fileURL == panelFiles[0]),previousChanged=\(blankWorkspace.documents.last?.committedText != lastPanelText)")
            throw error
        }
        try require(blankWorkspace.documents.last?.committedText == lastPanelText, "Typing changed the previous tab")
        blankWorkspace.selected?.undoManager?.undo()
        try await wait("Undo must restore the first panel tab") { blankWorkspace.selected?.committedText == firstPanelText }

        let entries = locations.sessionLocations().filter { $0.workspace == blankWorkspace.id }
        try require(entries.map(\.file) == panelFiles.map(Optional.some) && entries[1].unread == true,
                    "Session should retain the path and unread status")
        for tab in blankWorkspace.tabs { tab.close() }
        let decoded = try JSONDecoder().decode([SessionLocation].self, from: JSONEncoder().encode(entries))
        await withCheckedContinuation { continuation in
            locations.restoreSession(decoded) { continuation.resume() }
        }
        let restored = DocumentWorkspace.open.first { $0.id == blankWorkspace.id }
        try require(restored?.tabs.compactMap(\.url) == panelFiles && restored?.selected?.fileURL == panelFiles.first &&
                    NSDocumentController.shared.document(for: panelFiles[1]) == nil,
                    "Session restore must keep unread paths in order")
        let queued = try urls.prefix(3).enumerated().map { index, source in
            let file = root.appendingPathComponent("queue-\(index).md").resolvingSymlinksInPath()
            try FileManager.default.copyItem(at: source, to: file)
            return WorkspaceTab.unread(UnreadDocumentTab(url: file, root: nil, mode: nil))
        }
        workspace.addUnselectedTabs(queued)
        for tab in queued { workspace.select(tab) }
        try await wait("Newest queued selection did not open") { workspace.selected?.fileURL == queued.last?.url }
        try require(queued.dropLast().allSatisfy {
            guard let url = $0.url else { return false }
            return NSDocumentController.shared.document(for: url) == nil && workspace.index(of: $0) != nil
        }, "Superseded queued paths should remain unread")
        log("PASS rapid open loads the last editor")
    }

    static func verifyRapidTabs() async throws {
        let root = try fixtureRoot().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try fixtures(in: root)
        let workspace = DocumentWorkspace()
        let documents = try urls.map { url in
            let document = MarkdownDocument()
            try document.read(from: Data(contentsOf: url), ofType: "Markdown")
            document.fileURL = url
            workspace.add(document, activate: false)
            return document
        }
        let host = workspace.host
        workspace.show(documents[0])
        NSApp.activate(ignoringOtherApps: true)
        host.makeKeyAndOrderFront(nil)
        try await wait("Rapid tabs window must be visible") { host.isVisible }
        host.displayIfNeeded()
        await pause(1)
        var presented = 0
        var selectionCPU: Double = 0
        var peakDispatchCPU: Double = 0
        var finalLatencies: [Double] = []
        var peakMemory = footprint()
        let initialCPU = cpu()
        for burst in 0..<6 {
            let first = time()
            let target = documents[(burst + 1) * 5 % documents.count]
            var last = first
            for click in 0..<5 {
                let scheduledTime = first + Double(click) * 0.030
                if scheduledTime > time() { await pause(scheduledTime - time()) }
                let previous = workspace.selected
                last = time()
                let before = cpu()
                workspace.selectRelative(1)
                host.displayIfNeeded()
                let spent = cpu() - before
                peakDispatchCPU = max(peakDispatchCPU, spent)
                selectionCPU += spent
                if workspace.selected !== previous { presented += 1 }
                peakMemory = max(peakMemory, footprint())
            }
            if workspace.selected !== target {
                let deadline = time() + 5
                while workspace.selected !== target, time() < deadline { await pause(0.002) }
                try require(workspace.selected === target, "Latest relative tab selection")
                presented += 1
            }
            host.displayIfNeeded()
            finalLatencies.append((time() - last) * 1000)
            peakMemory = max(peakMemory, footprint())
            try require(activeInput(in: host.contentView)?.string == target.committedText, "Latest tab must show its own text")
            await pause(0.15)
        }
        log(String(format: "rapidTabs requests=30,presentations=%d,cpu=%.3f,dispatchCPU=%.3f,maxDispatchCPUMs=%.2f,finalP95Ms=%.2f,peakMiB=%.2f",
                   presented, cpu() - initialCPU, selectionCPU, peakDispatchCPU * 1000,
                   finalLatencies.max() ?? 0, peakMemory))
        try require(presented == 6, "Only the final cold tab of each burst should be presented")

        func tabButton(in view: NSView?, for url: URL) -> NSButton? {
            if let button = view as? NSButton, button.toolTip == url.path { return button }
            return view?.subviews.lazy.compactMap { tabButton(in: $0, for: url) }.first
        }
        func click(_ document: MarkdownDocument) throws {
            guard let url = document.fileURL, let button = tabButton(in: host.contentView, for: url),
                  let action = button.action, NSApp.sendAction(action, to: button.target, from: button) else {
                throw NSError(domain: "Tab button action was unavailable", code: 1)
            }
        }
        try click(documents[25])
        try require(workspace.selected === documents[25], "Retained tab should be immediate")
        try click(documents[1])
        try click(documents[2])
        try require(workspace.selected === documents[25], "Cold request mounted an intermediate editor")
        try await wait("Last clicked tab did not open") { workspace.selected === documents[2] }

        try click(documents[3])
        workspace.requestClose([documents[3]])
        await pause(0.13)
        try require(documents[3].workspace == nil && workspace.selected === documents[2],
                    "Closing a pending tab left a stale selection")

        let source = documents[4].committedText
        let previous = documents[2].committedText
        try click(documents[4])
        guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                         timestamp: time(), windowNumber: host.windowNumber, context: nil,
                                         characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6)
        else { throw CocoaError(.fileReadUnknown) }
        NSApp.postEvent(key, atStart: true)
        try await wait("Keystroke did not reach the requested tab") {
            workspace.selected === documents[4] && documents[4].committedText != source
        }
        try require(documents[2].committedText == previous, "Keystroke changed the previously selected document")
        documents[4].undoManager?.undo()
        try await wait("Undo did not restore the new tab") { documents[4].committedText == source }
        log("PASS rapid tabs latest presentation")
    }

    static func benchmark(_ locations: OpenLocations) async throws {
        let keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { _ in nil }
        defer { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try fixtures(in: root)
        let source = try urls.map { try MarkdownFile(data: Data(contentsOf: $0)).text }
        let start = cpu()
        locations.open([urls[0]], from: root)
        try await wait("First document window") { DocumentWorkspace.open.first?.selected?.fileURL == urls[0] }
        let workspace = DocumentWorkspace.open[0]
        for url in urls.dropFirst() {
            locations.openFromSidebar(url, root: root, mode: .outline, origin: workspace.host)
            try await wait("Sidebar did not select \(url.lastPathComponent)") { workspace.selected?.fileURL == url }
            workspace.host.displayIfNeeded()
            await pause(0.06)
        }
        try require(DocumentWorkspace.open.count == 1 && workspace.documents.count == 30, "Shared window count")
        log(String(format: "openCPU=%.3f,windows=1,tabs=30", cpu() - start))
        let viewport = activeInput(in: workspace.host.contentView)?.enclosingScrollView?.contentView.bounds ?? .zero
        log("viewport=\(viewport.width)x\(viewport.height),window=\(workspace.host.frame.size)")
        try require(viewport.width > 500 && viewport.height > 400, "Comparable editor viewport")
        await settled("visible")
        workspace.host.miniaturize(nil)
        try await wait("Window did not minimize") { workspace.host.isMiniaturized }
        await settled("minimized")
        workspace.host.deminiaturize(nil)
        try await wait("Window did not restore") { !workspace.host.isMiniaturized }
        try require(activeInput(in: workspace.host.contentView)?.string == source[29], "Content after restoring minimized window")
        let targets = workspace.documents
        for (phase, sequence) in [("cold", Array(0..<30)), ("warm", (0..<20).map { $0.isMultiple(of: 2) ? 28 : 29 })] {
            let initialCPU = cpu()
            var measurements: [Double] = []
            for index in sequence {
                try autoreleasepool {
                    let started = time()
                    try require(workspace.select(targets[index]), "Could not switch to \(index)")
                    workspace.host.contentView?.layoutSubtreeIfNeeded()
                    workspace.host.displayIfNeeded()
                    measurements.append((time() - started) * 1000)
                    try require(activeInput(in: workspace.host.contentView)?.string.utf8.elementsEqual(source[index].utf8) == true,
                                "Stale content for \(index)")
                }
                await pause(0.06)
            }
            let sorted = measurements.sorted()
            let p95 = sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1]
            log(String(format: "phase=%@,p50=%.2f,p95=%.2f,cpuSeconds=%.3f,endingMiB=%.2f",
                       phase, sorted[sorted.count / 2], p95, cpu() - initialCPU, footprint()))
        }
    }

    static func benchmarkDirectory(_ locations: OpenLocations) async throws {
        let keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { _ in nil }
        defer { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_CORPUS"] ?? "/Users/cheng/Code/DBUDevAgent/doc", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        let all = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension.lowercased() == "md" }
            .map { $0.resolvingSymlinksInPath().standardizedFileURL }.sorted { $0.path < $1.path }
        let docs = Array(all.enumerated().filter { $0.offset % max(1, all.count / 30) == 0 }.prefix(30).map(\.element))
        try require(docs.count == 30, "Directory benchmark requires at least 30 Markdown documents")
        let bytes = try docs.reduce(0) { try $0 + Data(contentsOf: $1).count }
        log("corpus=\(all.count),fixtures=\(docs.count),bytes=\(bytes),pid=\(getpid())")
        let start = cpu()
        locations.open([root])
        try await wait("Workspace did not open directory") { DocumentWorkspace.open.first?.selected?.sessionFolder == root }
        let workspace = DocumentWorkspace.open.first!
        log(String(format: "folderCPU=%.3f", cpu() - start))
        workspace.selected?.showSidebar(.files)
        let openStart = cpu()
        let openWall = time()
        log("begin=open")
        for url in docs {
            locations.openFromSidebar(url, root: root, mode: .files, origin: workspace.host)
            try await wait("Sidebar did not select \(url.path)") {
                workspace.selected?.fileURL?.resolvingSymlinksInPath().standardizedFileURL.path == url.path
            }
            workspace.host.displayIfNeeded()
            await pause(0.06)
        }
        log(String(format: "phase=open,cpu=%.3f,wall=%.3f", cpu() - openStart, time() - openWall))
        await settled("idle")
        log("begin=cold")
        let switchCPU = cpu()
        let switchStart = time()
        var latencies: [Double] = []
        var busyTimes: [Double] = []
        for _ in 0..<2 {
            for url in docs {
                let eventStart = time()
                let eventCPU = cpu()
                try autoreleasepool {
                    guard let document = workspace.documents.first(where: { $0.fileURL?.resolvingSymlinksInPath().standardizedFileURL.path == url.path }) else {
                        throw NSError(domain: "Fixture did not stay open", code: 1)
                    }
                    try require(workspace.select(document), "Could not switch document")
                    workspace.host.contentView?.layoutSubtreeIfNeeded()
                    workspace.host.displayIfNeeded()
                    guard let view = activeInput(in: workspace.host.contentView) else { throw NSError(domain: "Missing editor", code: 1) }
                    try require(view.documentURL?.resolvingSymlinksInPath().standardizedFileURL.path == url.path && view.string == document.committedText, "Wrong active editor")
                    try require(workspace.selected?.visibleSidebarMode == .files, "Restored sidebar mode differs")
                }
                latencies.append((time() - eventStart) * 1000)
                busyTimes.append((cpu() - eventCPU) * 1000)
                await pause(0.06)
            }
        }
        let p95 = Int(ceil(0.95 * Double(latencies.count))) - 1
        log(String(format: "phase=cold,cpu=%.3f,wall=%.3f,p95Ms=%.2f,p95CPUMs=%.2f",
                   cpu() - switchCPU, time() - switchStart, latencies.sorted()[p95], busyTimes.sorted()[p95]))
        let bySize = try all.map { ($0, try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        guard let heavy = bySize.max(by: { $0.1 < $1.1 })?.0 else {
            throw NSError(domain: "The directory has no readable Markdown documents", code: 1)
        }
        locations.openFromSidebar(heavy, root: root, mode: .files, origin: workspace.host)
        try await wait("Large sample did not open") { workspace.selected?.fileURL?.resolvingSymlinksInPath().standardizedFileURL.path == heavy.path }
        await pause(2)
        guard let editor = activeInput(in: workspace.host.contentView), let scroll = editor.enclosingScrollView else {
            throw NSError(domain: "No scroll view", code: 1)
        }
        let height = editor.bounds.height - scroll.contentView.bounds.height
        try require(height > 0, "Large sample did not create scrollable content")
        log("begin=scroll,document=\(heavy.lastPathComponent),height=\(height)")
        let scrollCPU = cpu()
        let scrollStart = time()
        for step in 0..<240 {
            autoreleasepool {
                let y = min(height, CGFloat(min(step, 240 - step)) * 95)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
                workspace.host.displayIfNeeded()
            }
            await pause(1.0 / 120)
        }
        log(String(format: "phase=scroll,cpu=%.3f,wall=%.3f", cpu() - scrollCPU,time() - scrollStart))
        await settled("afterScroll")

        guard let selected = workspace.selected else { throw NSError(domain: "Missing large sample", code: 1) }
        editor.setSelectedRange(NSRange(location: 2, length: 1))
        scroll.magnification = 1.25
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 100))
        scroll.reflectScrolledClipView(scroll.contentView)
        let origin = scroll.contentView.bounds.origin
        let expanded = selected.fileTreeState?.expanded
        for document in workspace.documents.filter({ $0 !== selected }).prefix(4) {
            try require(workspace.select(document), "Could not evict large sample")
        }
        try require(workspace.select(selected), "Could not restore large sample")
        guard let restored = self.activeInput(in: workspace.host.contentView), let restoredScroll = restored.enclosingScrollView else {
            throw NSError(domain: "Missing restored editor", code: 1)
        }
        try require(restored !== editor, "Large clean editor stayed in the recent presentation pool")
        try require(restored.selectedRange() == NSRange(location: 2, length: 1) &&
                    restoredScroll.magnification == 1.25 &&
                    abs(restoredScroll.contentView.bounds.minY - origin.y) <= 1 &&
                    selected.fileTreeState?.expanded == expanded, "Restored editor or sidebar state differs")
        log("PASS directory workspace state after cold reopen")
    }

    static func verifyInitialProjection(_ locations: OpenLocations) async throws {
        let root = try fixtureRoot()
        let file = root.appendingPathComponent("initial-projection.md").resolvingSymlinksInPath()
        let head = "# First heading\n\n| Linked | Column |\n| --- | --- |\n| [Target][reference] | Cell |\n\n"
        let filler = String(repeating: "A regular paragraph that occupies a full paragraph in the editor.\n\n", count: 420)
        let tail = "\n---\n\n## End heading\n\n[reference]: https://example.org\n"
        let source = head + filler + tail
        try source.write(to: file, atomically: true, encoding: .utf8)
        let workspace = DocumentWorkspace()
        let seed = MarkdownDocument()
        workspace.add(seed)
        workspace.show(seed)
        let host = workspace.host
        host.setContentSize(NSSize(width: 880, height: 450))
        positionTestWindow(host)
        locations.openFromSidebar(file, root: root, mode: .files, origin: host)
        try await wait("Large document should finish opening") { workspace.selected?.fileURL == file }
        guard let editor = editor(in: host.contentView) else { throw CocoaError(.fileReadUnknown) }
        try require(editor.currentHeadings?.map(\.title) == ["First heading", "End heading"],
                    "Both headings must be available on the first presentation")
        try require(editor.string == source, "Initial projection must preserve Markdown bytes")
        let firstLine = (source as NSString).lineRange(for: NSRange(location: 0, length: 0))
        guard let content = editor.textLayoutManager?.textContentManager as? NSTextContentStorage,
              let delegate = content.delegate,
              let first = delegate.textContentStorage?(content, textParagraphWith: firstLine),
              let second = delegate.textContentStorage?(content, textParagraphWith: firstLine) else {
            throw CocoaError(.fileReadUnknown)
        }
        try require(first.attributedString === second.attributedString,
                    "Repeated TextKit requests should share the immutable paragraph storage")
        let layout = MarkdownLiveLayout(source)
        let link = (source as NSString).range(of: "[Target]")
        let firstTableCell = (source as NSString).lineRange(for: link).location
        try require(layout.lines[firstTableCell]?.inline.contains(where: { $0.link?.host == "example.org" }) == true,
                    "The table link should resolve a reference beyond the first screen")
        let rule = (source as NSString).range(of: "\n---\n").location + 1
        try require(layout.blockDecorationRange(in: 0..<head.utf16.count) == nil &&
                    layout.blockDecorationRange(in: rule..<source.utf16.count) == rule...rule,
                    "The offscreen rule should be selected only after entering its source range")
        let target = (source as NSString).range(of: "End heading")
        editor.scrollRangeToVisible(target)
        await pause(0.20)
        host.displayIfNeeded()
        CATransaction.flush()
        guard let manager = editor.textLayoutManager, let storage = manager.textContentManager,
              let viewport = manager.textViewportLayoutController.viewportRange else { throw CocoaError(.fileReadUnknown) }
        let start = storage.offset(from: storage.documentRange.location, to: viewport.location)
        let end = storage.offset(from: storage.documentRange.location, to: viewport.endLocation)
        try require((start..<end).contains(rule), "Scrolling to the end must put the previously offscreen rule in the viewport")
        for tab in workspace.tabs { tab.close() }
        log("PASS large initial projection and offscreen decoration range")
    }

    static func verifyTableScrollRows() async throws {
        AppPreferences.theme = .github
        let rows = (1...80).map { row in
            "| Row \(row) | " + String(repeating: "第\(row)行的折行内容 ", count: 4 + row % 9) + "|"
        }
        let source = (["| Row | Detail |", "| --- | --- |"] + rows).joined(separator: "\n")
        let document = MarkdownDocument()
        try document.read(from: Data(source.utf8), ofType: "Markdown")
        let workspace = DocumentWorkspace()
        workspace.add(document)
        workspace.show(document)
        defer { document.close() }
        let host = workspace.host
        host.appearance = NSAppearance(named: .aqua)
        host.setContentSize(NSSize(width: 950, height: 690))
        positionTestWindow(host)
        host.contentView?.layoutSubtreeIfNeeded()
        guard let view = editor(in: host.contentView), let scroll = view.enclosingScrollView,
              let overlay = view.scrollTileOverlay else { throw CocoaError(.fileReadUnknown) }
        let clip = scroll.contentView
        func move(to y: CGFloat) {
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            host.displayIfNeeded()
        }
        // Compare ink in the same interior rectangle at both resolutions, including row wraps and borders.
        func ink(of view: NSView, in rect: CGRect) throws -> [UInt8] {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { throw CocoaError(.fileReadUnknown) }
            view.cacheDisplay(in: rect, to: rep)
            let w = Int(rect.width / 6), h = Int(rect.height / 6)
            guard let cg = rep.cgImage,
                  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
                  let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw CocoaError(.fileReadUnknown) }
            let bounds = CGRect(x: 0, y: 0, width: w, height: h)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(bounds)
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: bounds)
            return (0..<(w * h)).map { 255 - bytes[$0] }
        }
        await pause(0.7)
        for y: CGFloat in [768, 1024, 1280, 1536] {
            move(to: y)
            await pause(0.3)
            overlay.captureVisibleTiles(of: view, in: scroll)
        }
        for y: CGFloat in [795, 1037, 795] {
            move(to: y)
            let visible = clip.bounds
            try require(overlay.hasCoverage(for: y, viewportHeight: visible.height,
                                            documentWidth: view.bounds.width, documentHeight: view.bounds.height),
                        "Missing cached rows at y=\(y)")
            let sample = CGRect(x: 30, y: 30, width: visible.width - 60, height: visible.height - 70)
            let expected = try ink(of: view, in: sample.offsetBy(dx: visible.minX, dy: visible.minY))
            overlay.show(at: y, in: scroll)
            host.displayIfNeeded()
            CATransaction.flush()
            let actual = try ink(of: overlay, in: sample)
            let error = zip(expected, actual).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            let totalInk = expected.reduce(0) { $0 + Int($1) }
            try require(totalInk > 0 && Double(error) / Double(totalInk) < 0.35,
                        "Cached rows differ from native rows at y=\(y), ink error \(error)/\(totalInk)")
            overlay.hide()
        }
        try require(view.string == source, "Scrolling altered the Markdown source")
        log("PASS cached scroll matches native table rows in both directions")
    }

    static func verifyTableBorders() async throws {
        AppPreferences.theme = .github
        let workspace = DocumentWorkspace()
        let document = MarkdownDocument()
        let source = """
        | First | Second | Third |
        | --- | --- | --- |
        | A | B | C |
        | D | E | F |

        """
        try document.read(from: Data(source.utf8), ofType: "Markdown")
        workspace.add(document)
        workspace.show(document)
        let host = workspace.host
        host.appearance = NSAppearance(named: .aqua)
        defer { document.close() }
        host.setContentSize(NSSize(width: 880, height: 450))
        positionTestWindow(host)
        host.contentView?.layoutSubtreeIfNeeded()
        guard let view = editor(in: host.contentView) else { throw CocoaError(.fileReadUnknown) }

        func checkGrid(_ label: String) async throws {
            await pause(0.20)
            host.displayIfNeeded()
            CATransaction.flush()
            let bounds = view.visibleRect
            let rect = NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: min(135, bounds.height))
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) else { throw CocoaError(.fileReadUnknown) }
            view.cacheDisplay(in: rect, to: bitmap)
            let pixels = bitmap.pixelsWide
            var strokes = 0
            for y in 0..<bitmap.pixelsHigh {
                let painted = stride(from: pixels / 10, to: pixels * 9 / 10, by: 3).count { x in
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                    return max(color.redComponent, color.greenComponent, color.blueComponent) < 0.86
                }
                if painted > pixels / 6 { strokes += 1 }
            }
            try require(strokes >= 3, "\(label) lost horizontal borders for the header or body")
        }
        try await checkGrid("Initial narrow-content table")
        let cell = (view.string as NSString).range(of: "E")
        try require(cell.location != NSNotFound, "Body cell must have an editing position")
        view.setSelectedRange(cell)
        view.insertText("Changed", replacementRange: cell)
        try require(view.string.contains("| D | Changed | F |"), "Body edit must insert into the second cell")
        try await checkGrid("Edited body row")
        view.breakUndoCoalescing()
        try require(document.undoManager?.canUndo == true, "Body edit must register undo")
        document.undoManager?.undo()
        try await checkGrid("Restored body row")
        try require(view.string == source, "Undo must restore the Markdown bytes")

        let wideSource = """
        | 边界／建议目录 | 负责什么 | 可依赖什么；禁止什么 |
        | --- | --- | --- |
        | React · `features/intake` | 外部需求登记视图、产品评估与补件、同案读数；按服务端返回的可办动作展示 | 只调用 Go 接口。页面不保存连接密钥，不凭角色名判定能否受理 |
        | Go · `transport/http` | 解析会话、来源和命令，校验格式；组装脱敏视图和错误 | 调用应用用例；不能在路由内派单或接受客户端自报授权 |

        """
        let wideDocument = MarkdownDocument()
        try wideDocument.read(from: Data(wideSource.utf8), ofType: "Markdown")
        workspace.add(wideDocument)
        workspace.show(wideDocument)
        defer { wideDocument.close() }
        host.contentView?.layoutSubtreeIfNeeded()
        guard let wideView = editor(in: host.contentView) else { throw CocoaError(.fileReadUnknown) }
        await pause(0.25)
        host.displayIfNeeded()
        CATransaction.flush()
        let wideBounds = wideView.visibleRect
        let wideRect = NSRect(x: wideBounds.minX, y: wideBounds.minY, width: wideBounds.width, height: min(220, wideBounds.height))
        guard let wideBitmap = wideView.bitmapImageRepForCachingDisplay(in: wideRect) else { throw CocoaError(.fileReadUnknown) }
        wideView.cacheDisplay(in: wideRect, to: wideBitmap)
        let widePixels = wideBitmap.pixelsWide
        var wideStrokes = 0
        for y in 0..<wideBitmap.pixelsHigh {
            let painted = stride(from: widePixels / 10, to: widePixels * 9 / 10, by: 3).count { x in
                guard let color = wideBitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                return max(color.redComponent, color.greenComponent, color.blueComponent) < 0.86
            }
            if painted > widePixels / 6 { wideStrokes += 1 }
        }
        try require(wideStrokes >= 3, "Wrapped table lost horizontal borders or rendered blank")

        log("PASS table borders survive initial display, edits, and undo")
    }

    static func benchmarkKnobDrag(_ locations: OpenLocations) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["WORKSPACE_VERIFY_SCROLL_FILE"] else { throw CocoaError(.fileReadNoSuchFile) }
        let source = try Data(contentsOf: URL(fileURLWithPath: path))
        let file = try fixtureRoot().appendingPathComponent("knob-drag.md")
        try source.write(to: file)
        locations.open([file])
        try await wait("Missing scrollbar test document") { DocumentWorkspace.open.first?.selected?.fileURL == file }
        _ = try await measureKnobDrag(DocumentWorkspace.open[0].host, source: MarkdownFile(data: source).text)
        log("PASS native scrollbar drag")
    }

    static func measureKnobDrag(_ window: NSWindow, source: String, requireVisible: Bool = false,
                                repeatForwardDrag: Bool = false,
                                displayed: RevisitedParagraphPrototype? = nil, reader: CoreTextReader? = nil) async throws -> [(String, Double)] {
        window.setContentSize(reader == nil ? NSSize(width: 1060, height: 700)
                              : NSSize(width: window.contentView!.frame.width, height: 666))
        positionTestWindow(window)
        let textView = reader == nil ? editor(in: window.contentView) : nil
        let custom = engine(in: window.contentView)
        guard let view: NSView = (reader as NSView?) ?? (custom as NSView?) ?? textView, let scroll = view.enclosingScrollView,
              let bar = scroll.verticalScroller else { throw CocoaError(.fileReadUnknown) }
        scroll.scrollerStyle = .legacy
        window.contentView?.layoutSubtreeIfNeeded()
        // Match the historical drag viewport even when the status row
        // no longer changes height during the preceding scroll.
        if engineMode, repeatForwardDrag, let content = window.contentView {
            let delta = 666 - scroll.contentView.bounds.height
            if delta != 0 {
                window.setContentSize(NSSize(width: content.frame.width, height: content.frame.height + delta))
                positionTestWindow(window)
                window.contentView?.layoutSubtreeIfNeeded()
            }
        }
        var idle: [(String, Double)] = []
        if RevisitedParagraphPrototype.observesIdle, let displayed {
            let sampler = CPUPeak(recordsWindows: true)
            let start = time(), initial = cpu(), before = footprint()
            let deadline = start + 2
            await pause(0.2)
            if RevisitedParagraphPrototype.warmsCommon || RevisitedParagraphPrototype.warmsLines {
                await displayed.warmGlyphs(until: deadline)
            }
            if time() < deadline { await pause(max(0, deadline - time())) }
            let result = sampler.finishWindow(includingTail: true)
            let wall = time() - start, used = cpu() - initial
            log(String(format: "idle wall=%.4f cpuMs=%.3f meanCPU=%.3f peakCPU50ms=%.3f beforeMiB=%.2f afterMiB=%.2f",
                       wall, used*1000, used*100/wall, result.percent, before, footprint()))
            for sample in sampler.windows ?? [] {
                log(String(format: "idle windowMs=%.2f..%.2f cpu=%.4f withinBudget=%@",
                           1000*(sample.start-start), 1000*(sample.end-start), sample.percent, sample.percent <= 5 ? "yes" : "no"))
            }
            idle = [("idle", result.percent)]
        } else {
            await pause(2)
        }
        // Resolve the long document's height before deriving a pointer trajectory from the thumb size.
        if let view = textView {
            view.scrollRangeToVisible(NSRange(location: (view.string as NSString).length, length: 0))
            window.displayIfNeeded()
            view.scrollRangeToVisible(NSRange(location: 0, length: 0))
            window.displayIfNeeded()
        }
        await pause(0.3)
        let keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { _ in nil }
        defer { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }

        if repeatForwardDrag, let area = window.screen?.visibleFrame {
            if RevisitedParagraphPrototype.sRGBWindow {
                try require(window.colorSpace == .sRGB, "The drag window did not retain the sRGB profile")
            }
            let right = area.maxX - window.frame.maxX
            let top = area.maxY - window.frame.maxY
            log(String(format: "testWindow rightInset=%.1f topInset=%.1f", right, top))
            try require(abs(right) <= 1 && abs(top) <= 1, "Test window left the upper-right corner")
        }
        let usesLayers = RevisitedParagraphPrototype.enabled
        let prototype = displayed ?? (usesLayers ? textView.flatMap { RevisitedParagraphPrototype(editor: $0) } : nil)
        try require(!usesLayers || prototype != nil, "Missing paragraph layer prototype")
        defer {
            prototype?.pan?.removeFromSuperview()
            prototype?.detach()
        }

        func replay(_ stops: [Double], name: String) throws -> (updates: Int, peak: Double) {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            window.displayIfNeeded()
            let knob = bar.rect(for: .knob)
            let slot = bar.rect(for: .knobSlot)
            let start = bar.convert(NSPoint(x: knob.midX, y: knob.midY), to: nil)
            let travel = (slot.height - knob.height) * (bar.isFlipped ? -1.0 : 1.0)
            try require(abs(travel) > 200, "Missing scrollbar thumb")
            let windowID = window.windowNumber
            var updates = 0
            var maxFraction = 0.0
            var previousY = scroll.contentView.bounds.minY
            let observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                                  object: scroll.contentView, queue: nil) { _ in
                MainActor.assumeIsolated {
                    let y = scroll.contentView.bounds.minY
                    guard y != previousY else { return }
                    previousY = y
                    updates += 1
                    maxFraction = max(maxFraction, y / max(1, view.bounds.height - scroll.contentView.bounds.height))
                }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            var draws: [Double] = []
            var displayTicks: [(start: Double, flush: Double, end: Double)] = []
            var lastDisplayedY: CGFloat = 0
            var displayedMoves = 0
            var layerMoves = 0
            var layerMaxY: CGFloat = 0
            var missingCoverage = false
            if cachedReader { reader?.hasRefreshDriver = true }
            defer { if cachedReader { reader?.hasRefreshDriver = false } }
            var allTicksVisible = true
            let tick = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let before = time()
                    #if DRAG_PEAK_PROBE
                    if readerMode { DragPeakProbe.displayTick(); DragPeakProbe.enter(.displayTick) }
                    defer { if readerMode { DragPeakProbe.leave() } }
                    #endif
                    if requireVisible && !window.occlusionState.contains(.visible) { allTicksVisible = false }
                    if RevisitedParagraphPrototype.tracksAtRefresh, prototype?.pan?.collecting == false {
                        (bar as? EditorScroller)?.presentTrackedPosition()
                    }
                    reader?.refreshThumb?()
                    prototype?.pan?.present()
                    if RevisitedParagraphPrototype.staged { prototype?.prepareNextFragment() }
                    if RevisitedParagraphPrototype.spacesBody { prototype?.prepareLongBody() }
                    window.displayIfNeeded()
                    let flush = repeatForwardDrag ? time() : 0
                    #if DRAG_PEAK_PROBE
                    DragPeakProbe.enter(.flush)
                    #endif
                    CATransaction.flush()
                    #if DRAG_PEAK_PROBE
                    DragPeakProbe.leave()
                    #endif
                    let end = time()
                    if let pan = prototype?.pan {
                        let y = pan.displayedY ?? scroll.contentView.bounds.minY
                        if y != lastDisplayedY {
                            displayedMoves += 1
                            lastDisplayedY = y
                        }
                    }
                    // Count only distinct, actually displayed offsets after the
                    // display transaction, not received events or queued targets.
                    if let custom, let rect = custom.draggedViewport, rect.minY != lastDisplayedY {
                        if !custom.hasDisplayCoverage(rect, scale: window.backingScaleFactor) {
                            missingCoverage = true
                        }
                        layerMoves += 1
                        layerMaxY = max(layerMaxY, rect.minY)
                        lastDisplayedY = rect.minY
                    }
                    if cachedReader, let y = reader?.translatedY, y != lastDisplayedY {
                        layerMoves += 1
                        layerMaxY = max(layerMaxY, y)
                        lastDisplayedY = y
                    }
                    draws.append(1000 * (end - before))
                    if repeatForwardDrag { displayTicks.append((before, flush, end)) }
                }
            }
            RunLoop.main.add(tick, forMode: .common)
            defer { tick.invalidate() }
            let down = mouse(.leftMouseDown, at: start, in: window)
            #if DRAG_PEAK_PROBE
            if repeatForwardDrag { DragPeakProbe.start() }
            #endif
            if name == "pass1", ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_READER_TRACE"] == "1" {
                reader?.startPaintTrace()
            }
            let peak = CPUPeak(recordsWindows: repeatForwardDrag)
            let initialCPU = cpu()
            let begin = time()
            let atlas = RevisitedParagraphPrototype.atlas
            let previousGlyphs = atlas?.unique ?? 0
            let previousSubmissions = atlas?.submissions ?? 0
            let priorLookups = prototype?.glyphMasks?.lookups ?? 0
            let priorDisplayHits = displayed?.displayHits ?? 0
            let priorDraws = prototype?.draws ?? 0
            let priorRemounts = prototype?.remounts ?? 0
            let priorSkipped = prototype?.skipped ?? 0
            let priorRows = prototype?.rowAssignments ?? 0
            if let displayed, name == "pass1" {
                try require(displayed.startDrag(in: scroll), "Display cache geometry or draw count changed before drag")
            }
            prototype?.attach()
            if let pan = prototype?.pan {
                pan.beginReplay()
                if pan.collecting {
                    if RevisitedParagraphPrototype.cold {
                        pan.startFilling()
                    } else if atlas != nil {
                        prototype?.captureInitialViewport()
                    } else {
                        textView?.textLayoutManager?.textViewportLayoutController.layoutViewport()
                    }
                }
            }
            let count = (stops.count - 1) * 120
            log("begin=\(name),height=\(view.bounds.height),viewport=\(scroll.contentView.bounds.size),visible=\(window.occlusionState.contains(.visible))")
            DispatchQueue.global(qos: .userInteractive).async {
                #if DRAG_PEAK_PROBE
                // Separate thread. Never touch the main-thread probe stack here.
                let inputStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                #endif
                for n in 1...count + 1 {
                    autoreleasepool {
                        let due = begin + Double(n) / 120
                        Thread.sleep(forTimeInterval: max(0, due - ProcessInfo.processInfo.systemUptime))
                        let index = min(n, count) - 1
                        let leg = index / 120
                        let t = Double(index % 120 + 1) / 120
                        let fraction = stops[leg] + t * (stops[leg + 1] - stops[leg])
                        let point = NSPoint(x: start.x, y: start.y + travel * fraction)
                        let up = n > count
                        let event = NSEvent.mouseEvent(with: up ? .leftMouseUp : .leftMouseDragged, location: point,
                            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowID,
                            context: nil, eventNumber: n, clickCount: 1, pressure: up ? 0 : 1)!
                        NSApplication.shared.postEvent(event, atStart: false)
                        #if DRAG_PEAK_PROBE
                        DragPeakProbe.didPost(n)
                        #endif
                    }
                }
                #if DRAG_PEAK_PROBE
                let inputCPU = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - inputStart) / 1e6
                print(String(format: "replayCPU %@ events=%d threadMs=%.4f", name, count + 1, inputCPU))
                #endif
            }
            // Both trackers consume the same window events through NSScroller.mouseDown.
            #if DRAG_PEAK_PROBE
            // Exclusive main-thread cost in the tracking loop also includes unscoped AppKit callbacks.
            if readerMode { DragPeakProbe.enter(.tracking) }
            #endif
            bar.mouseDown(with: down)
            #if DRAG_PEAK_PROBE
            if readerMode { DragPeakProbe.leave() }
            #endif
            let beforeRestore = cpu()
            prototype?.restoreVisibleResolution()
            if RevisitedParagraphPrototype.tracksAtRefresh, let pan = prototype?.pan, !pan.collecting {
                // Show the final native position and remove the cached view in a single display pass.
                pan.finishReplay()
                window.displayIfNeeded()
            } else {
                window.displayIfNeeded()
                if let pan = prototype?.pan {
                    if RevisitedParagraphPrototype.keepsLanding, pan.collecting { prototype?.rememberLanding() }
                    pan.finishReplay()
                    window.displayIfNeeded()
                }
            }
            #if DRAG_PEAK_PROBE
            if readerMode { DragPeakProbe.enter(.flush) }
            #endif
            CATransaction.flush()
            #if DRAG_PEAK_PROBE
            if readerMode { DragPeakProbe.leave() }
            #endif
            let wall = time() - begin
            let finishedCPU = cpu()
            let mean = 100 * (finishedCPU - initialCPU) / wall
            let fraction = scroll.contentView.bounds.minY / max(1, view.bounds.height - scroll.contentView.bounds.height)
            let sorted = draws.sorted()
            try require(!sorted.isEmpty, "Missing display samples")
            let busiest = peak.finishWindow(includingTail: requireVisible)
            if name == "pass1" { reader?.finishPaintTrace(origin: begin) }
            #if DRAG_PEAK_PROBE
            if readerMode {
                if name == "pass1", let windows = peak.windows {
                    DragPeakProbe.reportReaderWindows(origin: begin, windows: windows)
                }
                DragPeakProbe.finish(pass: name, origin: begin, from: busiest.start, to: busiest.end)
            } else if let sample = peak.windows?.first(where: { $0.start <= begin + 0.375 && $0.end > begin + 0.375 }) {
                DragPeakProbe.finish(pass: name, origin: begin, from: sample.start, to: sample.end)
            }
            #endif
            if let custom {
                let extent = max(1, view.bounds.height - scroll.contentView.bounds.height)
                let maximum = layerMaxY / extent
                log("engineTrack phase=\(name) moves=\(layerMoves) native=\(updates) max=\(maximum) last=\(lastDisplayedY / extent)")
                try require(custom.draggedViewport == nil && !missingCoverage, "Drag left a translation or missing Metal content")
                if layerMoves > 0 {
                    try require(updates == 1 && layerMoves >= (name == "fine" ? 25 : 16), "Drag did not move and land once")
                    try require(abs(lastDisplayedY / extent - fraction) < 0.05, "Drag landed away from the displayed viewport")
                    if name == "fine" {
                        try require(maximum >= 0.034 && maximum > fraction + 0.015, "Fine drag missed its reversal")
                    }
                    maxFraction = max(maxFraction, maximum)
                    updates += layerMoves
                }
            }
            if cachedReader, let reader {
                log("cachedTrack phase=\(name) moves=\(reader.cachedMoves) observed=\(layerMoves) native=\(updates) lastY=\(lastDisplayedY) fallback=\(reader.fellBack) fineMoves=\(reader.fineMoves)")
                try require(reader.translatedY == nil, "Cached displacement survived thumb release")
                if reader.cachedMoves > 0 {
                    try require(layerMoves >= 16 && lastDisplayedY > 0, "Too few intermediate layer positions")
                    if !reader.fellBack {
                        let last = lastDisplayedY / max(1, view.bounds.height - scroll.contentView.bounds.height)
                        try require(abs(last - fraction) < 0.05 && updates == 1, "Cached drag did not land on the native viewport")
                    }
                    let maximum = layerMaxY / max(1, view.bounds.height - scroll.contentView.bounds.height)
                    maxFraction = max(maxFraction, maximum)
                    if name == "fine" && !reader.fellBack {
                        try require(maximum >= 0.034 && maximum > fraction + 0.015, "Fine drag missed its reversal")
                    }
                    updates += layerMoves
                }
            }
            log(String(format: "%@ meanCPU=%.2f peakCPU50ms=%.1f peakWindowMs=%.0f..%.0f updates=%d maxFraction=%.4f endFraction=%.4f p95DrawMs=%.2f ticks=%d",
                       name, mean, busiest.percent, 1000 * (busiest.start - begin), 1000 * (busiest.end - begin), updates, maxFraction, fraction,
                       sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1], sorted.count))
            if let pan = prototype?.pan {
                log("pan pass=\(name) hits=\(pan.hits) misses=\(pan.misses) native=\(updates) displayed=\(displayedMoves) coverage=\(pan.coveredThrough) layers=\(pan.count) moves=\(pan.moves) releaseMs=\((pan.releasedAt - begin) * 1000)")
                try require(displayedMoves >= 16 && pan.displayedY == nil, "Missing displayed positions or final synchronization")
                if pan.hits > 0 {
                    let travelDistance = view.bounds.height - scroll.contentView.bounds.height
                    try require(pan.moves > 0 && lastDisplayedY >= 0.74 * travelDistance,
                                "Container did not follow the drag")
                    if pan.misses == 0 {
                        try require(pan.moves == displayedMoves && updates == 1, "Unexpected native update on a cache hit")
                    }
                    updates = displayedMoves
                }
                if name == "pass2" || RevisitedParagraphPrototype.prepared || RevisitedParagraphPrototype.cold {
                    try require(pan.hits > 0, "No complete cached viewport during drag")
                    if let view = textView, let controller = view.textLayoutManager?.textViewportLayoutController {
                        let viewportY = controller.viewportBounds.minY + view.textContainerOrigin.y
                        try require(abs(viewportY - scroll.contentView.bounds.minY) <= 1,
                                    "TextKit viewport did not reach the released thumb")
                    }
                }
            }
            try require(updates > 8 && maxFraction >= stops.max()! - 0.025 &&
                        abs(fraction - stops.last!) < 0.01, "Thumb trajectory or final position mismatch")
            try require(allTicksVisible, "Scrollbar viewport was occluded; repeat the CPU measurement")
            if let windows = peak.windows {
                log(String(format: "passMemory phase=%@ footprintMiB=%.2f wallMs=%.2f", name, footprint(), wall * 1000))
                for sample in windows {
                    func overlap(_ start: Double, _ end: Double) -> Double {
                        1000 * max(0, min(end, sample.end) - max(start, sample.start))
                    }
                    let display = displayTicks.reduce(0) { $0 + overlap($1.start, $1.flush) }
                    let flush = displayTicks.reduce(0) { $0 + overlap($1.flush, $1.end) }
                    log(String(format: "%@ windowMs=%.1f..%.1f cpu=%.2f tickDisplayMs=%.3f tickFlushMs=%.3f withinBudget=%@",
                               name, 1000 * (sample.start - begin), 1000 * (sample.end - begin), sample.percent, display, flush, sample.percent <= 5 ? "yes" : "no"))
                }
            }
            if let prototype {
                log("layers pass=\(name) rasterized=\(prototype.draws - priorDraws) remounted=\(prototype.remounts - priorRemounts) nativeDrawsSkipped=\(prototype.skipped - priorSkipped) evictions=\(prototype.evictions) bytes=\(prototype.bytes) rowImageAssignments=\(prototype.rowAssignments - priorRows)")
                try require(name != "pass2" || prototype.remounts > priorRemounts || (prototype.pan?.hits ?? 0) > 0, "Second drag did not reuse a detached paragraph layer")
            }
            if RevisitedParagraphPrototype.drawsTextKitSurfaces, let prototype {
                if RevisitedParagraphPrototype.sharedRows || RevisitedParagraphPrototype.staged {
                    log("shared pass=\(name) rows=\(prototype.sharedRowCount) aheadBody=\(prototype.aheadBody) aheadTable=\(prototype.aheadTable)")
                    try require(!RevisitedParagraphPrototype.sharedRows || prototype.sharedRowCount > 0, "Missing shared table layers")
                }
                if let displayed {
                    log("displayReuse pass=\(name) displayed=\(displayed.displayCount) normalDraws=\(displayed.displayDraws) reused=\(displayed.displayHits) reusedBytes=\(displayed.displayHitBytes)")
                    try require(displayed.displayHits > 0 && displayed.displayHits <= displayed.displayCount &&
                                displayed.displayHitBytes > 0 && displayed.displayCount <= displayed.displayDraws,
                                "No displayed body layer survived the first drag")
                    if let target = RevisitedParagraphPrototype.trackingScale {
                        try require(displayed.reducedDraws > 0 && displayed.restoredDraws > 0 && displayed.isSharpAtRest,
                                    "Fast drag did not restore the native resolution")
                        log("resolution pass=\(name) scale=\(target) reduced=\(displayed.reducedDraws) restored=\(displayed.restoredDraws) reducedPixels=\(displayed.reducedPixels) restoredPixels=\(displayed.restoredPixels)")
                    }
                    log(String(format: "afterMouseUp pass=%@ cpuMs=%.4f", name, 1000 * (finishedCPU - beforeRestore)))
                    if RevisitedParagraphPrototype.keepsLanding {
                        log("landing pass=\(name) prepared=\(displayed.aheadBody) used=\(displayed.consumedBody)")
                        try require(name != "pass2" || (displayed.remounts == priorRemounts && displayed.rowAssignments == priorRows),
                                    "Restoring the same landing remounted content")
                    }
                    if RevisitedParagraphPrototype.sharesDisplaySurface {
                        try require(displayed.directSurfaces == displayed.draws, "Missing shared display IOSurface")
                    }
                    try require(name != "pass2" || (displayed.displayHits == priorDisplayHits &&
                                displayed.draws == priorDraws && displayed.pan?.misses == 0),
                                "Second drag required additional display work")
                }
                if let masks = prototype.glyphMasks {
                    log("reuse pass=\(name) lookups=\(masks.lookups - priorLookups) totalHits=\(masks.hits) unique=\(masks.count) bytes=\(masks.bytes) paragraphs=\(masks.reusedParagraphs)")
                    try require(masks.hits > 0 && (name != "pass2" || masks.lookups == priorLookups),
                                "Missing glyph reuse or unexpected second-pass mask work")
                }
                if RevisitedParagraphPrototype.drawsLines {
                    log("lines pass=\(name) paragraphs=\(prototype.lineParagraphs) lines=\(prototype.lineCount)")
                    try require(prototype.lineParagraphs > 0, "No TextKit lines drawn")
                }
                log("direct pass=\(name) surfaces=\(prototype.directSurfaces) newBody=\(prototype.draws - priorDraws)")
                try require(prototype.directSurfaces > 0 && (name != "pass2" || prototype.draws == priorDraws),
                            "Missing direct surfaces or unnecessary second-pass text redraw")
            }
            if let atlas {
                log("atlas pass=\(name) unique=\(atlas.unique) hits=\(atlas.hits) body=\(atlas.body) rows=\(atlas.rows) submissions=\(atlas.submissions - previousSubmissions) newGlyphs=\(atlas.unique - previousGlyphs) gpuTotalMs=\(atlas.gpuMS) waitTotalMs=\(atlas.waitMS)")
                log("layout pass=\(name) bodyCTLines=\(atlas.bodyCTLines) directSurfaces=\(prototype?.directSurfaces ?? 0) preflightSkips=\(atlas.preflightSkips) lateSkips=\(atlas.lateSkips) cellFrames=\(atlas.cellFrames)")
                if RevisitedParagraphPrototype.direct {
                    try require(atlas.bodyCTLines == 0 && atlas.body == 0 && atlas.lateSkips == 0,
                                "Rebuilt body text or discovered unsupported styling during glyph collection")
                } else {
                    try require(atlas.body > 0, "Missing GPU body text")
                }
                try require(atlas.failures == 0 && atlas.rows > 0 && atlas.hits > 0, "Missing GPU table or glyph reuse")
                try require(name != "pass2" || (atlas.unique == previousGlyphs && atlas.submissions == previousSubmissions),
                            "Second drag unexpectedly rebuilt glyphs or submitted GPU work")
            }
            if readerComparison {
                let gaps = zip(displayTicks, displayTicks.dropFirst()).map { ($1.start - $0.start) * 1000 }.sorted()
                try require(!gaps.isEmpty, "Missing display tick gaps")
                log(String(format: "tickGap phase=%@ p95=%.2f over20ms=%d", name,
                           gaps[Int(ceil(Double(gaps.count) * 0.95)) - 1], gaps.count(where: { $0 > 20 })))
                try reader?.report(name)
                try custom?.reportEngine(name)
            }
            return (updates, busiest.percent)
        }
        if repeatForwardDrag {
            let height = view.bounds.height
            let viewport = scroll.contentView.bounds.size
            if readerComparison {
                try require(viewport == CGSize(width: 819, height: 666), "Unexpected drag viewport \(viewport)")
            }
            if RevisitedParagraphPrototype.prepared, let prototype, let pan = prototype.pan {
                prototype.attach()
                for y in stride(from: CGFloat.zero, to: height - viewport.height, by: viewport.height / 2) {
                    scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
                    textView?.textLayoutManager?.textViewportLayoutController.layoutViewport()
                    window.displayIfNeeded()
                }
                pan.finishReplay()
                scroll.contentView.scroll(to: .zero)
                scroll.reflectScrolledClipView(scroll.contentView)
                window.displayIfNeeded()
                CATransaction.flush()
                await pause(0.4)
            }
            let first = try replay([0, 0.8], name: "pass1")
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            window.displayIfNeeded()
            CATransaction.flush()
            await pause(0.4)
            try require(view.bounds.height == height && scroll.contentView.bounds.size == viewport &&
                        scroll.contentView.bounds.minY == 0, "Geometry changed between forward drags")
            let second = try replay([0, 0.8], name: "pass2")
            try require(min(first.updates, second.updates) >= 16, "Forward drag skipped too many intermediate positions")
            try require((reader?.source ?? custom?.string ?? textView?.string)?.utf8.elementsEqual(source.utf8) == true, "Repeated drag changed Markdown")
            if let prototype, let path = ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_SCROLL_VISUALS"], !path.isEmpty {
                try await prototype.checkPixels(in: scroll, directory: URL(fileURLWithPath: path))
            }
            var results = idle + [("pass1", first.peak), ("pass2", second.peak)]
            if readerComparison {
                await pause(0.4)
                let fine = try replay([0, 0.035, 0.015], name: "fine")
                try require(fine.updates >= 25, "Fine drag skipped too many intermediate positions")
                try require((reader?.source ?? custom?.string ?? textView?.string)?.utf8.elementsEqual(source.utf8) == true,
                            "Fine drag changed Markdown")
                results.append(("fine", fine.peak))
                if let path = ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_SCROLL_VISUALS"], !path.isEmpty {
                    try await CoreTextReader.capture(scroll, reader: reader, directory: URL(fileURLWithPath: path))
                }
            }
            return results
        }
        let fast = try replay([0, 0.8, 0.1, 0.8, 0.35], name: "fast")
        await pause(0.4)
        let fine = try replay([0, 0.035, 0.015], name: "fine")
        try require(fast.updates < 170, "Fast drag did not coalesce viewport updates")
        try require(fast.updates >= 64 && fine.updates >= 25, "Thumb drag skipped too many intermediate positions")
        try require((reader?.source ?? custom?.string ?? textView?.string)?.utf8.elementsEqual(source.utf8) == true, "Scrollbar drag changed Markdown")
        return [("fast", fast.peak), ("fine", fine.peak)]
    }

    static func benchmarkWideScroll(_ locations: OpenLocations, partial: Bool = false, fragments: Bool = false,
                                   checkBudget: Bool = false, includeLoadInBudget: Bool = true,
                                   repeatForwardDrag: Bool = false) async throws {
        let path = ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_SCROLL_FILE"] ??
            "/Users/cheng/Code/DBUDevAgent/doc/research/product-evolution/research-prechecks.md"
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let source = try MarkdownFile(data: Data(contentsOf: file)).text
        if checkBudget { AppPreferences.rendersMermaid = true }
        let keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { _ in nil }
        defer { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }
        let loadSampler = checkBudget ? CPUPeak(recordsWindows: readerComparison) : nil
        let loadStart = time()
        let loadCPU = cpu()
        let host: NSWindow
        let reader: CoreTextReader?
        if readerMode {
            (host, reader) = CoreTextReader.open(try MarkdownFile(data: Data(contentsOf: file)).text, interactive: false)
        } else {
            reader = nil
            locations.open([file])
            try await wait("Open the table document") { DocumentWorkspace.open.first?.selected?.fileURL == file }
            host = DocumentWorkspace.open.first!.host
        }
        if checkBudget {
            host.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            host.level = .floating
            host.ignoresMouseEvents = true
            host.orderFrontRegardless()
        }
        var lastActivation = -Double.infinity
        try await wait("Probe window must be visible") {
            if (checkBudget || host.isKeyWindow), host.occlusionState.contains(.visible) { return true }
            if time() - lastActivation > 0.25 {
                lastActivation = time()
                NSApp.activate(ignoringOtherApps: true)
                host.makeKeyAndOrderFront(nil)
            }
            return false
        }
        if reader == nil { host.setContentSize(NSSize(width: 1060, height: 700)) }
        positionTestWindow(host)
        host.contentView?.layoutSubtreeIfNeeded()
        let textView = reader == nil ? editor(in: host.contentView) : nil
        let custom = engine(in: host.contentView)
        guard let documentView: NSView = (reader as NSView?) ?? (custom as NSView?) ?? textView, let scroll = documentView.enclosingScrollView else {
            throw CocoaError(.fileReadUnknown)
        }
        host.displayIfNeeded()
        var loadPeak = 0.0
        if let loadSampler {
            let layout: MarkdownLiveLayout
            if let reader {
                layout = try await reader.prepare()
            } else if let custom, let ready = custom.reusableLayout, custom.isEditable {
                layout = ready
            } else if let view = textView {
                try await wait("Initial Markdown layout did not complete") { view.reusableLayout != nil && view.isEditable }
                guard let ready = view.reusableLayout else { throw CocoaError(.fileReadUnknown) }
                layout = ready
            } else { throw CocoaError(.fileReadUnknown) }
            let diagrams = Set(layout.lines.values.compactMap { $0.diagram?.source })
            if !diagrams.isEmpty {
                try await wait("Expected Mermaid output was not rendered") {
                    diagrams.allSatisfy { MermaidPreview.shared.cachedImage(for: $0) != nil }
                }
            }
            let ready = time() - loadStart
            // Include asynchronous projection refresh and layout prewarming following the first display.
            await pause(1)
            host.displayIfNeeded()
            CATransaction.flush()
            let window = loadSampler.finishWindow(includingTail: true)
            loadPeak = window.percent
            if readerComparison {
                log(String(format: "layoutReadyMs=%.2f footprintMiB=%.2f", ready * 1000, footprint()))
                loadSampler.logWindows("load", since: loadStart)
                try require(scroll.contentView.bounds.size == CGSize(width: 819, height: 674), "Unexpected scroll viewport")
                try reader?.report("load")
                try custom?.reportEngine("load")
            }
            log(String(format: "phase=load diagrams=%d wall=%.3f meanCPU=%.2f peakCPU50ms=%.2f peakWindowMs=%.0f..%.0f",
                       diagrams.count, time() - loadStart, 100 * (cpu() - loadCPU) / (time() - loadStart),
                       loadPeak, 1000 * (window.start - loadStart), 1000 * (window.end - loadStart)))
        } else {
            await pause(3)
        }
        let overlay = partial ? ScrollRepaintPrototype(frame: .zero) : nil
        overlay?.attach(to: scroll)
        let fragmentOverlay = fragments ? TextKitFragmentPrototype(frame: .zero) : nil
        fragmentOverlay?.attach(to: scroll, background: textView?.backgroundColor ?? scroll.backgroundColor)
        let backingScale = host.backingScaleFactor
        let scrollSampler = checkBudget ? CPUPeak(recordsWindows: readerComparison) : nil
        let start = time()
        let initial = cpu()
        var allFramesVisible = true
        var stableEngineViewport = true
        let initialClipSize = scroll.contentView.bounds.size
        var durations: [Double] = []
        var maxScroll: CGFloat = 0
        var gaps: [Double] = []
        var previousFrame: Double?
        var footprintPeak: Double = 0
        let before = footprint()
        let yLimit: CGFloat = checkBudget ? min(2 * scroll.contentView.bounds.height, documentView.bounds.height - scroll.contentView.bounds.height) : 11000
        try require(yLimit > 0 && documentView.bounds.height > yLimit, "Document is not tall enough")
        log("begin=scroll,frameCount=480,pid=\(getpid()),partial=\(partial),fragments=\(fragments),width=\(scroll.contentView.bounds.width),viewportHeight=\(scroll.contentView.bounds.height),height=\(documentView.bounds.height),scale=\(backingScale)")
        var segmentStart = start
        var segmentCPU = initial
        let displayed = repeatForwardDrag && RevisitedParagraphPrototype.retainsDisplay
            ? textView.flatMap { RevisitedParagraphPrototype(editor: $0, normalDisplay: true) } : nil
        try require(!RevisitedParagraphPrototype.retainsDisplay || displayed != nil, "Missing display cache")
        displayed?.attach()
        defer { if textView?.revisitProbe === displayed { displayed?.detach() } }
        for index in 0..<480 {
            let target = start + Double(index) / 60.0
            if target > time() { await pause(target - time()) }
            let frame = time()
            if checkBudget && !host.occlusionState.contains(.visible) { allFramesVisible = false }
            if let previousFrame { gaps.append((frame - previousFrame) * 1000) }
            previousFrame = frame
            autoreleasepool {
                let direction = index % 240
                let fraction = CGFloat(min(direction, 240 - direction)) / 120
                let y = (yLimit * fraction * backingScale).rounded() / backingScale
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                if let overlay, let view = textView {
                    view.textLayoutManager?.textViewportLayoutController.layoutViewport()
                    overlay.drawViewport(of: view, clip: scroll.contentView)
                }
                if let view = textView { fragmentOverlay?.drawViewport(of: view, clip: scroll.contentView) }
                scroll.reflectScrolledClipView(scroll.contentView)
                host.displayIfNeeded()
                CATransaction.flush()
                let clipBounds = scroll.contentView.bounds
                maxScroll = max(maxScroll, clipBounds.minY)
                if engineMode && clipBounds.size != initialClipSize { stableEngineViewport = false }
            }
            durations.append((time() - frame) * 1000)
            if index % 15 == 0 { footprintPeak = max(footprintPeak, footprint()) }
            if (index + 1).isMultiple(of: 120) {
                let now = time()
                let used = cpu()
                log(String(format: "segment=%d,meanCPU=%.2f", (index + 1) / 120,
                           100 * (used - segmentCPU) / (now - segmentStart)))
                segmentStart = now
                segmentCPU = used
            }
        }
        displayed?.freezeDisplay()
        let elapsed = time() - start
        let CPU = cpu() - initial
        let scrollWindow = scrollSampler?.finishWindow(includingTail: true)
        let sorted = durations.sorted()
        let sortedGaps = gaps.sorted()
        let drawP95 = sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1]
        let gapP95 = sortedGaps[Int(ceil(Double(sortedGaps.count) * 0.95)) - 1]
        try require(maxScroll > yLimit * 0.95, "Scroll trajectory did not reach target")
        log(String(format: "frameGapP95=%.2f,gapOver20ms=%d,maxScroll=%.0f", gapP95, gaps.count(where: { $0 > 20 }), maxScroll))
        try require((reader?.source ?? custom?.string ?? textView?.string)?.utf8.elementsEqual(source.utf8) == true, "Document content changed")
        log(String(format: "scroll wall=%.3f cpu=%.3f meanCPU=%.2f p50=%.2f p95=%.2f over16ms=%d beforeMiB=%.2f peakMiB=%.2f",
                   elapsed, CPU, 100 * CPU / elapsed, sorted[sorted.count / 2], drawP95,
                   durations.count(where: { $0 > 1000 / 60 }), before, footprintPeak))
        if let window = scrollWindow {
            log(String(format: "phase=scroll peakCPU50ms=%.2f peakWindowMs=%.0f..%.0f budget=5.00",
                       window.percent, 1000 * (window.start - start), 1000 * (window.end - start)))
            try require(allFramesVisible, "Scroll viewport was occluded; repeat the CPU measurement")
            scrollSampler?.logWindows("scroll", since: start)
            try reader?.report("scroll")
            if engineMode {
                log("engine stableViewport=\(stableEngineViewport) frames=\(durations.count) clip=\(initialClipSize)")
                try require(stableEngineViewport && durations.count == 480, "Editor viewport changed size during scroll")
            }
            try custom?.reportEngine("scroll")
            let knobPeaks = try await measureKnobDrag(host, source: source, requireVisible: true, repeatForwardDrag: repeatForwardDrag, displayed: displayed, reader: reader)
            #if READER_GLYPH_PROBE
            try reader?.checkGlyphReuse()
            #endif
            var peaks = [("scroll", window.percent)] + knobPeaks
            if includeLoadInBudget { peaks.insert(("load", loadPeak), at: 0) }
            let failures = peaks.filter { $0.1 > 5 }.map { String(format: "%@ %.2f%%", $0.0, $0.1) }
            try require(failures.isEmpty, "Single-document CPU exceeded 5% (\(failures.joined(separator: ", ")))")
            if repeatForwardDrag {
                log("PASS repeated forward drag CPU budget")
            } else {
                log(includeLoadInBudget ? "PASS single-document CPU budget" : "PASS single-document scroll CPU budget")
            }
            return
        }
        guard let view = textView else { throw CocoaError(.fileReadUnknown) }
        if let overlay {
            log(String(format: "paintedAreaPercent=%.2f,peakStripMiB=%.2f,captureFailures=%d",
                       100 * overlay.paintedArea / overlay.viewportArea,
                       Double(overlay.peakStripBytes) / 1048576, overlay.captureFailures))
            try require(overlay.captureFailures == 0, "Partial repaint fell back to native drawing")
            let handoff = time()
            overlay.detach()
            host.displayIfNeeded()
            CATransaction.flush()
            log(String(format: "handoffMs=%.2f", (time() - handoff) * 1000))
        }
        if let fragmentOverlay {
            log(String(format: "fragmentDraws=%d,reused=%d,peakSurfaceMiB=%.2f,badFrames=%d",
                       fragmentOverlay.renderCount, fragmentOverlay.reuseCount,
                       Double(fragmentOverlay.peakBytes) / 1048576, fragmentOverlay.badFrames))
            fragmentOverlay.detach()
            host.displayIfNeeded()
            CATransaction.flush()
            try require(fragmentOverlay.badFrames == 0, "Fragment overlay had missing surfaces")
        }
        await pause(5)
        let idleStart = time()
        let idleCPU = cpu()
        await pause(3)
        log(String(format: "settledMiB=%.2f,idleCPU=%.2f",
                   footprint(), 100 * (cpu() - idleCPU) / (time() - idleStart)))
        if let fragmentOverlay {
            fragmentOverlay.attach(to: scroll, background: view.backgroundColor)
            defer { fragmentOverlay.detach() }
            let path = ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_SCROLL_VISUALS"] ?? ""
            let export = path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
            for y in [CGFloat(1000), 1092, 1184, 1092, 1000, 5500, 5592, 11000, 10908] {
                scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
                fragmentOverlay.drawViewport(of: view, clip: scroll.contentView)
                guard let difference = fragmentOverlay.visualDifference(from: view, clip: scroll.contentView, export: export) else {
                    throw NSError(domain: "Could not compare rendered fragment viewport", code: 1)
                }
                log(String(format: "visual y=%.0f,pixelsDeltaOver16=%.3f%%", y, 100 * difference))
                try require(difference <= 0.001, "Fragment overlay differs materially from native drawing at y=\(y)")
            }
        }
        if let overlay {
            overlay.attach(to: scroll)
            defer { overlay.detach() }
            for y in [CGFloat(1000), 1092, 1184, 1092, 1000, 5500, 5592, 11000, 10908] {
                scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
                view.textLayoutManager?.textViewportLayoutController.layoutViewport()
                overlay.drawViewport(of: view, clip: scroll.contentView)
                try require(overlay.compare(to: view, clip: scroll.contentView),
                            "Partial repaint differed from native capture at y=\(y)")
            }
            log("PASS 9 partial repaint frames match native capture byte for byte")
        }
    }

    static func settled(_ phase: String) async {
        await pause(12)
        let start = time()
        let initialCPU = cpu()
        var samples: [Double] = []
        for _ in 0..<12 {
            await pause(0.5)
            samples.append(footprint())
        }
        log(String(format: "phase=%@,settledMiB=%.2f,averageCPU=%.3f%%",
                   phase, samples.sorted()[samples.count / 2], (cpu() - initialCPU) / (time() - start) * 100))
    }

    static func fixtureRoot() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_FILES"] else {
            throw NSError(domain: "WORKSPACE_VERIFY_FILES is required", code: 1)
        }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    }

    static func verifySwitchState() async throws {
        let root = try fixtureRoot()
        let workspace = DocumentWorkspace()
        var docs: [MarkdownDocument] = []
        for index in 0..<6 {
            let url = root.appendingPathComponent("switch-\(index).md")
            let source = "# 文稿 \(index)\n" + String(repeating: "正文 \(index)\n\n", count: 200)
            try source.write(to: url, atomically: true, encoding: .utf8)
            let doc = MarkdownDocument()
            try doc.read(from: Data(source.utf8), ofType: "net.daringfireball.markdown")
            doc.fileURL = url
            workspace.add(doc, activate: false)
            docs.append(doc)
        }
        let first = docs[0], second = docs[1]
        workspace.show(first)
        first.showSidebar(.files)
        first.setSidebarWidth(306)
        workspace.host.contentView?.layoutSubtreeIfNeeded()
        guard let width = first.sidebarWidth, abs(width - 306) < 2,
              let original = activeInput(in: workspace.host.contentView), let scroll = original.enclosingScrollView else {
            throw NSError(domain: "First tab geometry was not established", code: 1)
        }
        scroll.magnification = 1.25
        original.setSelectedRange(NSRange(location: 3, length: 2))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 120))
        scroll.reflectScrolledClipView(scroll.contentView)
        let origin = scroll.contentView.bounds.origin
        try require(workspace.select(second), "Could not select second tab")
        second.showSidebar(.outline)
        second.toggleSidebar(nil)
        try require(second.visibleSidebarMode == nil, "Second sidebar did not collapse")
        func checkFirst(_ phase: String) throws {
            let beforeLayout = activeInput(in: workspace.host.contentView)?.enclosingScrollView?.contentView.bounds.origin
            workspace.host.contentView?.layoutSubtreeIfNeeded()
            guard let view = activeInput(in: workspace.host.contentView), let current = view.enclosingScrollView else {
                throw NSError(domain: "No visible editor", code: 1)
            }
            try require(view.string == first.committedText && view.selectedRange() == NSRange(location: 3, length: 2),
                        "Selection or document text leaked across tabs")
            try require(current.magnification == 1.25 && abs(current.contentView.bounds.minY - origin.y) <= 1,
                        "\(phase) scroll=\(current.contentView.bounds.origin), expected=\(origin), zoom=\(current.magnification), height=\(view.bounds.height), beforeLayout=\(String(describing: beforeLayout))")
            try require(first.visibleSidebarMode == .files && abs((first.sidebarWidth ?? 0) - width) < 2,
                        "Sidebar mode or width leaked across tabs")
        }
        try require(workspace.select(first), "Could not resume warm tab")
        try checkFirst("warm")
        try require(workspace.select(second) && second.visibleSidebarMode == nil, "Warm tab lost collapsed sidebar")
        for doc in docs.dropFirst(2) { try require(workspace.select(doc), "Could not evict first editor") }
        try require(workspace.select(first), "Could not resume cold tab")
        try checkFirst("cold")
        try require(activeInput(in: workspace.host.contentView) !== original, "Cold tab retained old text view")
        try require(workspace.select(second) && second.visibleSidebarMode == nil, "Cold tab lost collapsed sidebar")
        log("PASS independent selection, scroll, zoom, sidebar width and collapse on warm and cold switches")
    }

    static func verifyTabHeight() async throws {
        let workspace = DocumentWorkspace()
        let documents = (1...30).map { _ in MarkdownDocument() }
        workspace.add(documents[0])
        workspace.show(documents[0])
        let root = workspace.host.contentView!
        guard let bar = root.subviews.compactMap({ $0 as? WorkspaceTabs }).first,
              let scroll = bar.subviews.compactMap({ $0 as? NSScrollView }).first,
              let stack = scroll.documentView as? NSStackView else {
            throw NSError(domain: "Tab bar geometry missing", code: 1)
        }
        root.layoutSubtreeIfNeeded()
        try require(bar.isHidden && bar.frame.height == 0, "Single tab bar should be collapsed")
        for document in documents.dropFirst() {
            workspace.add(.document(document), after: workspace.tabs.last, activate: false)
        }

        func verifyVisibleHeight(_ style: NSScroller.Style) async throws {
            scroll.scrollerStyle = style
            bar.needsLayout = true
            root.layoutSubtreeIfNeeded()
            root.layoutSubtreeIfNeeded()
            let heights = stack.arrangedSubviews.map { $0.frame.height }
            try require(!scroll.hasHorizontalScroller && !scroll.hasVerticalScroller &&
                        bar.frame.height == 38 && scroll.contentView.bounds.height == 38,
                        "Tab strip reserved space for a scrollbar in style \(style.rawValue)")
            try require(heights.count == documents.count && heights.allSatisfy { $0 >= 30 },
                        "Clipped tabs in style \(style.rawValue): tabs \(heights)")
            try require(stack.frame.width > scroll.contentView.bounds.width, "Tab list must overflow")
            try require(workspace.select(documents[0]), "First tab must be selectable")
            scroll.contentView.scroll(to: .zero)
            let origin = scroll.contentView.bounds.minX
            try require(workspace.select(documents[documents.count - 1]), "Last tab must be selectable")
            try require(scroll.contentView.bounds.minX > origin, "The selected tab must scroll into view")
            try require(workspace.select(documents[0]), "First tab must be selectable again")
            // Let selection reveal finish before sending an independent wheel event.
            await pause(0.15)
            guard let gesture = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                        wheel1: 0, wheel2: -180, wheel3: 0),
                  let scrollEvent = NSEvent(cgEvent: gesture) else { throw CocoaError(.featureUnsupported) }
            scroll.scrollWheel(with: scrollEvent)
            try await wait("Horizontal wheel input must move tabs without a scrollbar") {
                scroll.contentView.bounds.minX > origin
            }
        }

        try await verifyVisibleHeight(.overlay)
        try await verifyVisibleHeight(.legacy)
        workspace.host.toggleFullScreen(nil)
        try await wait("Window did not enter full screen") { workspace.host.styleMask.contains(.fullScreen) }
        await pause(0.5)
        try await verifyVisibleHeight(.overlay)
        try await verifyVisibleHeight(.legacy)
        log("PASS tab height in overlay and legacy scrollbar styles, windowed and full screen")
    }

    static func verifyTabReorder(_ locations: OpenLocations) async throws {
        let root = try fixtureRoot().resolvingSymlinksInPath()
        let files = try (0...2).map { index in
            let file = root.appendingPathComponent("tab-order-\(index).md")
            try "# Document \(index)\n".write(to: file, atomically: true, encoding: .utf8)
            return file
        }
        locations.open(files)
        try await wait("Three tabs should open in one window") {
            DocumentWorkspace.open.contains { $0.tabs.compactMap(\.url) == files && $0.selected?.fileURL == files[2] }
        }
        let workspace = DocumentWorkspace.open.first { $0.tabs.compactMap(\.url) == files }!
        let host = workspace.host
        host.setContentSize(NSSize(width: 880, height: 450))
        positionTestWindow(host)
        host.contentView?.layoutSubtreeIfNeeded()
        let active = workspace.selected
        let originalEditor = activeInput(in: host.contentView)

        func tabButton(_ file: URL) throws -> NSButton {
            guard let button = find(in: host.contentView, title: file.lastPathComponent) else {
                throw NSError(domain: "Missing tab button", code: 1)
            }
            return button
        }

        func drag(_ file: URL, to destination: NSPoint) throws {
            let button = try tabButton(file)
            let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            NSApp.discardEvents(matching: [.leftMouseDragged, .leftMouseUp], before: nil)
            for kind in [NSEvent.EventType.leftMouseUp, .leftMouseDragged] {
                NSApp.postEvent(mouse(kind, at: destination, in: host), atStart: true)
            }
            button.mouseDown(with: mouse(.leftMouseDown, at: center, in: host))
            host.contentView?.layoutSubtreeIfNeeded()
        }

        let lastButton = try tabButton(files[2])
        try drag(files[1], to: lastButton.convert(NSPoint(x: lastButton.bounds.maxX - 4, y: lastButton.bounds.midY), to: nil))
        try require(workspace.tabs.compactMap(\.url) == [files[0], files[2], files[1]],
                    "Dragging a tab to the right did not reorder it")
        try require(NSDocumentController.shared.document(for: files[1]) == nil,
                    "Reordering an unread tab caused a load")

        let firstButton = try tabButton(files[0])
        try drag(files[2], to: firstButton.convert(NSPoint(x: firstButton.bounds.minX + 4, y: firstButton.bounds.midY), to: nil))
        let order = [files[2], files[0], files[1]]
        try require(workspace.tabs.compactMap(\.url) == order,
                    "Dragging a tab to the left did not reorder it")
        try require(workspace.selected === active && activeInput(in: host.contentView) === originalEditor,
                    "Reordering replaced the active editor")

        let moved = workspace.tabs.last!
        let end = try tabButton(files[1])
        try drag(files[1], to: NSPoint(x: end.convert(.zero, to: nil).x, y: -120))
        guard let detached = moved.workspace, detached !== workspace else {
            throw NSError(domain: "Dragging outside did not detach the tab", code: 1)
        }
        detached.move(moved, to: workspace, index: workspace.tabs.count)
        try require(workspace.tabs.compactMap(\.url) == order,
                    "Returning a detached tab broke the new order")

        let entries = locations.sessionLocations().filter { $0.workspace == workspace.id }
        try require(entries.compactMap(\.file) == order && entries.first?.selected == true,
                    "Session snapshot did not capture the new order and selection")
        AppPreferences.previousSession = entries
        AppPreferences.sessionRestore = .documents
        log("PASS mouse drag reordered tabs and retained the active editor")
    }

    static func verifyTabReorderRelaunch() async throws {
        let order = ["tab-order-2.md", "tab-order-0.md", "tab-order-1.md"]
        try await wait("Relaunch should restore the reordered tabs") {
            DocumentWorkspace.open.contains {
                $0.tabs.map(\.displayName) == order && $0.selected?.fileURL?.lastPathComponent == order[0]
            }
        }
        try require(DocumentWorkspace.open.first(where: { $0.tabs.map(\.displayName) == order })?
            .tabs.dropFirst().allSatisfy { $0.unread != nil } == true,
            "Relaunch loaded unselected reordered tabs")
        log("PASS actual relaunch preserved the dragged tab order")
    }

    static func verifySidebarBrowse() async throws {
        let path = ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_CORPUS"] ?? "/Users/cheng/Code/DBUDevAgent/doc"
        let root = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let browser = try FolderBrowser(root: root, drop: { _, _ in }, openFile: { _ in })
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 650),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        host.contentView = browser
        positionTestWindow(host)
        NSApp.activate(ignoringOtherApps: true)
        host.makeKeyAndOrderFront(nil)
        defer { host.orderOut(nil) }
        host.contentView?.layoutSubtreeIfNeeded()
        guard let scroll = browser.subviews.compactMap({ $0 as? NSScrollView }).first,
              let tree = scroll.documentView as? NSOutlineView else { throw CocoaError(.fileReadUnknown) }

        var before = cpu()
        tree.expandItem(nil, expandChildren: true)
        host.displayIfNeeded()
        CATransaction.flush()
        let expandCPU = cpu() - before
        let rows = tree.numberOfRows
        try require(rows > 50, "Directory must fill multiple viewports")
        guard let firstFolder = tree.item(atRow: 0) else { throw CocoaError(.fileReadUnknown) }
        let fullyExpanded = browser.navigationState
        func visibleRows() -> Range<Int> {
            let visible = tree.rows(in: tree.visibleRect)
            guard visible.location != NSNotFound else { return 0..<0 }
            return visible.location..<NSMaxRange(visible)
        }
        let topViews = visibleRows().compactMap { row -> (Int, NSView)? in
            tree.view(atColumn: 0, row: row, makeIfNecessary: false).map { (row, $0) }
        }
        // Keep the original views alive so reallocations cannot be mistaken for reuse.
        defer { withExtendedLifetime(topViews) {} }
        let topIdentities = Dictionary(uniqueKeysWithValues: topViews.map { (ObjectIdentifier($0.1), $0.0) })

        log("begin=sidebar-scroll,pid=\(getpid()),rows=\(rows)")
        let beginning = time()
        before = cpu()
        var durations: [Double] = []
        var reused: Set<ObjectIdentifier> = []
        let steps = 360
        let clip = scroll.contentView
        let range = max(0, tree.bounds.height - clip.bounds.height)
        try require(range > clip.bounds.height * 2, "Directory scroll range must cover several viewports")
        var maxPosition: CGFloat = 0
        for index in 0..<steps {
            let target = beginning + Double(index) / 60
            if target > time() { await pause(target - time()) }
            let start = time()
            autoreleasepool {
                let slot = index % 120
                let fraction = CGFloat(min(slot, 120 - slot)) / 60
                clip.scroll(to: NSPoint(x: 0, y: range * fraction))
                scroll.reflectScrolledClipView(clip)
                host.displayIfNeeded()
                CATransaction.flush()
                maxPosition = max(maxPosition, clip.bounds.minY)
                if index % 10 == 0, fraction > 0.3 {
                    for row in visibleRows() {
                        if let cell = tree.view(atColumn: 0, row: row, makeIfNecessary: false),
                           let originalRow = topIdentities[ObjectIdentifier(cell)], row != originalRow {
                            reused.insert(ObjectIdentifier(cell))
                        }
                    }
                }
            }
            durations.append((time() - start) * 1000)
        }
        let scrollCPU = cpu() - before
        try require(maxPosition > range * 0.8, "Directory did not reach the intended scroll positions")
        let measuredP95 = durations.sorted()[341]
        before = cpu()
        var expandedTotal = 0
        for _ in 0..<2400 { expandedTotal += browser.navigationState.expanded.count }
        let stateCPU = cpu() - before
        tree.collapseItem(firstFolder)
        let collapsed = browser.navigationState
        try require(collapsed.expanded.isStrictSubset(of: fullyExpanded.expanded),
                    "Collapsed folders must disappear from saved expansions")
        browser.restore(fullyExpanded, selecting: nil)
        try require(browser.navigationState.expanded == fullyExpanded.expanded && rows == tree.numberOfRows,
                    "Restored tree must return to all originally expanded folders")

        log(String(format: "sidebar rows=%d,expandCPU=%.4f,scrollCPU=%.4f,scrollP95=%.2f,stateCPU=%.4f,expansions=%d,reused=%d",
                   rows, expandCPU, scrollCPU, measuredP95, stateCPU, expandedTotal, reused.count))
        try require(!reused.isEmpty, "Directory outline must reuse its file and folder views while scrolling")
        log("PASS sidebar browse reuses rows and restores expansions")
    }

    static func verifySharedFileTree(_ locations: OpenLocations) async throws {
        func outline(in view: NSView?) -> NSOutlineView? {
            if let view = view as? NSOutlineView { return view }
            return view?.subviews.lazy.compactMap { outline(in: $0) }.first
        }
        func sidebar(in view: NSView?) -> DocumentSidebar? {
            if let sidebar = view as? DocumentSidebar { return sidebar }
            return view?.subviews.lazy.compactMap { sidebar(in: $0) }.first
        }
        let fixtures = try fixtureRoot().appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = fixtures.appendingPathComponent("workspace", isDirectory: true)
        let nested = root.appendingPathComponent("nested", isDirectory: true)
        let otherRoot = fixtures.appendingPathComponent("other", isDirectory: true)
        for directory in [nested, otherRoot] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let firstURL = root.appendingPathComponent("a.md")
        let secondURL = nested.appendingPathComponent("b.md")
        let otherURL = otherRoot.appendingPathComponent("c.md")
        for url in [firstURL, secondURL, otherURL] {
            try "# 文稿\n".write(to: url, atomically: true, encoding: .utf8)
        }

        locations.open([firstURL], from: root)
        try await wait("File tree fixture did not open") { DocumentWorkspace.open.first?.selected?.fileURL == firstURL }
        let workspace = DocumentWorkspace.open[0]
        let first = workspace.selected!
        first.showSidebar(.files)
        guard let tree = outline(in: workspace.host.contentView), let folder = tree.item(atRow: 0) else {
            throw NSError(domain: "File tree folder row missing", code: 1)
        }
        let mountedSidebar = sidebar(in: workspace.host.contentView)
        try require(mountedSidebar != nil, "Missing mounted sidebar")
        let collapsed = first.fileTreeState!
        tree.expandItem(folder)
        try require(tree.numberOfRows == 3, "Expanded folder contents missing")
        tree.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        try await wait("File tree selection did not open the nested document") { workspace.selected?.fileURL == secondURL }
        let second = workspace.selected!
        try require(outline(in: workspace.host.contentView) === tree && tree.selectedRow == 1,
                    "Same-root tab rebuilt the file tree or lost its selection")
        try require(sidebar(in: workspace.host.contentView) === mountedSidebar, "File selection remounted the sidebar")
        first.restoreFileTree(collapsed, for: firstURL)
        try require(workspace.select(first) && !tree.isItemExpanded(folder), "First tab lost its collapsed folder")
        try require(workspace.select(second) && tree.isItemExpanded(folder), "Second tab lost its expanded folder")

        let other = MarkdownDocument()
        try other.read(from: Data(contentsOf: otherURL), ofType: "net.daringfireball.markdown")
        other.fileURL = otherURL
        other.useFolder(otherRoot)
        workspace.add(other)
        other.showSidebar(.files)
        try require(outline(in: workspace.host.contentView) !== tree, "Different roots shared the same outline")
        try require(workspace.select(second), "Could not return to the original root")
        let expandedPaths = second.fileTreeState?.expanded.map { $0.resolvingSymlinksInPath().standardizedFileURL.path } ?? []
        try require(expandedPaths.contains(nested.resolvingSymlinksInPath().standardizedFileURL.path),
                    "Returning to \(nested.path) restored \(expandedPaths)")

        let inserted = root.appendingPathComponent("new.md")
        try "# 新稿\n".write(to: inserted, atomically: true, encoding: .utf8)
        DirectoryIndex.shared.invalidate(root)
        try require(workspace.select(first), "Could not select first tab after updating the directory")
        try require(outline(in: workspace.host.contentView)?.numberOfRows == 3,
                    "Shared file tree missed the directory update")

        first.showSidebar(.documents)
        let listSidebar = sidebar(in: workspace.host.contentView)
        first.setSidebarWidth(308)
        workspace.host.contentView?.layoutSubtreeIfNeeded()
        locations.openFromSidebar(secondURL, root: root, mode: .documents, origin: workspace.host)
        try await wait("Document list switch") { workspace.selected === second }
        try require(sidebar(in: workspace.host.contentView) === listSidebar &&
                    second.visibleSidebarMode == .documents && abs((second.sidebarWidth ?? 0) - 308) < 2,
                    "Document list must stay mounted at the source width")
        second.showSidebar(.files)
        locations.openFromSidebar(firstURL, root: root, mode: .files, origin: workspace.host)
        try await wait("Return from document list") { workspace.selected === first }
        first.showSidebar(.outline)
        try require(outline(in: workspace.host.contentView) == nil, "File tree covered the outline")
        first.showSidebar(.files)
        workspace.host.contentView?.layoutSubtreeIfNeeded()
        guard let activeTree = outline(in: workspace.host.contentView) else {
            throw NSError(domain: "File tree missing after leaving outline", code: 1)
        }
        try require(activeTree.window === workspace.host && activeTree.visibleRect.height > 20,
                    "Restored tree did not receive a visible frame")
        let sourceTree = outline(in: workspace.host.contentView)
        workspace.move(first, to: nil)
        try require(first.workspace !== workspace && first.workspace != nil &&
                    outline(in: first.workspace?.host.contentView) !== sourceTree &&
                    outline(in: workspace.host.contentView) === sourceTree, "Detached window shared or stole the source outline")
        log("PASS shared file tree selection, tab state, directory updates and window isolation")
    }

    static func verifyFeatures(_ locations: OpenLocations) async throws {
        let root = try fixtureRoot()
        let urls = ["one", "two", "three"].map { root.appendingPathComponent($0 + ".md") }
        for (index, file) in urls.enumerated() {
            try "# 文稿 \(index)\n\n正文\n".write(to: file, atomically: true, encoding: .utf8)
        }
        locations.open([urls[0]], from: root)
        try await wait("First file did not open") { DocumentWorkspace.open.first?.selected?.fileURL == urls[0] }
        let workspace = DocumentWorkspace.open[0]
        for url in urls.dropFirst() {
            locations.openLinkedDocument(url, anchor: nil, from: workspace.selected!)
            try await wait("Linked file did not open in workspace") { workspace.selected?.fileURL == url }
        }
        let originals = workspace.documents
        let initialWorkspaces = Set(DocumentWorkspace.open.map(\.id))
        let first = originals[0]
        let second = originals[1]
        try require(originals.map(\.fileURL) == urls, "Tab order")
        try require(workspace.select(first), "Select first editor")
        guard let firstEditor = activeInput(in: workspace.host.contentView) else { throw CocoaError(.fileReadUnknown) }
        let baseline = first.committedText
        firstEditor.setSelectedRange(.init(location: 0, length: 0))
        let position = NSRange(location: 0, length: 0)
        let originalSelection = NSRange(location: 2, length: 2)
        firstEditor.setSelectedRange(originalSelection)
        firstEditor.setMarkedText("preedit", selectedRange: .init(location: 7, length: 0), replacementRange: originalSelection)
        try require(firstEditor.hasMarkedText() && first.committedText == baseline, "Replacement preedit leaked")
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: time(),
                                      windowNumber: workspace.host.windowNumber, context: nil, characters: "\u{1b}",
                                      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        firstEditor.keyDown(with: escape)
        try require(!firstEditor.hasMarkedText() && firstEditor.string == baseline && first.committedText == baseline &&
                    firstEditor.selectedRange() == originalSelection && !first.isDocumentEdited, "Escape failed to restore selection and text")
        await pause(0.1)
        try require(!first.isDocumentEdited && first.undoManager?.canUndo != true, "Cancelled composition left an undo action")
        firstEditor.setSelectedRange(position)
        firstEditor.setMarkedText("zhong", selectedRange: .init(location: 5, length: 0), replacementRange: position)
        try require(firstEditor.hasMarkedText() && first.committedText == baseline, "Provisional IME text leaked into Markdown")
        try require(!workspace.select(second) && workspace.selected === first && firstEditor.hasMarkedText(),
                    "A tab switch interrupted active composition")
        firstEditor.insertText("中文", replacementRange: firstEditor.markedRange())
        try require(!firstEditor.hasMarkedText() && first.committedText == "中文" + baseline, "IME commit did not update Markdown")
        (firstEditor as? MarkdownTextView)?.breakUndoCoalescing()
        try require(workspace.select(second) && workspace.select(first), "Switching after IME composition")
        try require(activeInput(in: workspace.host.contentView) === firstEditor, "Dirty editor detached from its undo history")
        first.undoManager?.undo()
        try require(first.committedText == baseline && second.committedText.hasPrefix("# 文稿 1"), "Document-specific undo yielded \(first.committedText.debugDescription)")
        first.undoManager?.redo()
        try require(first.committedText == "中文" + baseline, "Document-specific redo")
        log("PASS marked-text commit, tab switch, document undo and redo")

        // Drive the actual tab button's event loop with mouse-down, drag and drop.
        workspace.host.contentView?.layoutSubtreeIfNeeded()
        guard let button = find(in: workspace.host.contentView, title: second.displayName) else {
            throw NSError(domain: "Tab button missing", code: 1)
        }
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let outside = NSPoint(x: center.x, y: -120)
        try require(button.bounds.width > 0 && workspace.canChangeTab, "Tab button was not interactive")
        NSApp.discardEvents(matching: [.leftMouseDragged, .leftMouseUp], before: nil)
        for kind in [NSEvent.EventType.leftMouseUp, .leftMouseDragged] {
            NSApp.postEvent(mouse(kind, at: outside, in: workspace.host), atStart: true)
        }
        button.mouseDown(with: mouse(.leftMouseDown, at: center, in: workspace.host))
        let detached = DocumentWorkspace.open.filter { !initialWorkspaces.contains($0.id) }
        try require(detached.count == 1 && second.workspace === detached.first &&
                    second.workspace?.selected === second && workspace.documents.count == 2, "Drag through tab button")
        if initialWorkspaces.count != 1 {
            log("Additional startup windows: \(DocumentWorkspace.open.filter { $0 !== workspace && $0 !== detached.first }.map { $0.tabs.map(\.displayName) })")
        }
        second.workspace?.move(second, to: workspace, index: 1)
        try require(Set(DocumentWorkspace.open.map(\.id)) == initialWorkspaces &&
                    workspace.documents.map(\.fileURL) == urls, "Merge by tab transfer")
        try require(activeInput(in: workspace.host.contentView)?.string == second.committedText, "Editor did not follow the returned tab")
        log("PASS mouse-event drag out and ordered transfer back")

        let middle = find(in: workspace.host.contentView, title: second.displayName)!
        let rightClick = mouse(.rightMouseDown, at: middle.convert(.zero, to: nil), in: workspace.host)
        let contextItems = middle.menu(for: rightClick)?.items ?? []
        let left = contextItems.first { $0.title == L10n.text("Close Tabs to the Left") }
        let right = contextItems.first { $0.title == L10n.text("Close Tabs to the Right") }
        let leftTabs = left?.representedObject as? [WorkspaceTab]
        let rightTabs = right?.representedObject as? [WorkspaceTab]
        try require(left?.isEnabled == true && leftTabs?.first?.document === first &&
                    right?.isEnabled == true && rightTabs?.first?.document === originals[2], "Directional close menu targets")


        workspace.newTab(nil)
        let draft = workspace.selected!
        try require(draft.fileURL == nil && draft !== second, "New tab")
        activeInput(in: workspace.host.contentView)?.insertText("需要确认保存", replacementRange: position)
        finishSyntheticInput(in: workspace.host)
        try await wait("Dirty untitled document") { draft.isDocumentEdited }
        workspace.requestClose([draft])
        try await wait("Native save confirmation not displayed") { workspace.host.attachedSheet != nil }
        try await wait("Native confirmation buttons did not appear") { !buttons(in: workspace.host.attachedSheet?.contentView).isEmpty }
        let firstSheet = workspace.host.attachedSheet!
        let cancel = buttons(in: firstSheet.contentView).first { $0.keyEquivalent == "\u{1b}" ||
            $0.title == "Cancel" || $0.title == "取消"
        }
        try require(cancel != nil, "Missing Cancel button: \(buttons(in: firstSheet.contentView).map(\.title))")
        cancel?.performClick(nil)
        try await wait("Cancel did not dismiss sheet") { workspace.host.attachedSheet == nil && workspace.canChangeTab }
        try require(draft.workspace === workspace && draft.committedText == "需要确认保存", "Cancel discarded text")
        workspace.requestClose([draft])
        try await wait("Native save confirmation did not reopen") { workspace.host.attachedSheet != nil }
        try await wait("Native confirmation buttons did not reappear") { !buttons(in: workspace.host.attachedSheet?.contentView).isEmpty }
        let sheetButtons = buttons(in: workspace.host.attachedSheet?.contentView)
        guard let discard = sheetButtons.first(where: { $0.title.contains("Delete") || $0.title.contains("Don’t Save") ||
            $0.title.contains("Don't Save") || $0.title.contains("删除") || $0.title.contains("不存储") || $0.title == "放弃" || $0.title == "Discard" }) else {
            throw NSError(domain: "Discard button missing: \(sheetButtons.map(\.title))", code: 1)
        }
        discard.performClick(nil)
        try await wait("Discard did not close draft") { draft.workspace == nil && workspace.canChangeTab }
        try require(workspace.documents.count == 3, "Draft close affected other tabs")
        _ = workspace.select(first)
        first.save(nil)
        try await wait("Save did not finish") { !first.isDocumentEdited }
        let disk = try String(contentsOf: urls[0], encoding: .utf8)
        try require(disk == "中文" + baseline, "Saved Markdown bytes")
        log("PASS native Cancel and Discard confirmations and saving to disk")

        for other in DocumentWorkspace.open where other !== workspace {
            try require(other.documents.allSatisfy { $0.isBlankDropTarget }, "Unexpected auxiliary tabs in the test session")
            other.requestClose(other.tabs)
        }
        workspace.move(originals[2], to: nil)
        _ = workspace.select(second)
        let entries = locations.sessionLocations()
        try require(entries.count == 3 && entries[0].workspace == entries[1].workspace &&
                    entries[2].workspace != entries[1].workspace && entries[1].selected == true, "Session group and selection")
        AppPreferences.sessionRestore = .documents
        log("PASS built two-window session with group order and selection")
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        await pause(5)
        throw NSError(domain: "Application did not quit through the normal termination flow", code: 1)
    }

    static func verifySystemPinyin() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("iDraftReed-Pinyin-\(UUID().uuidString).md")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let draft = try await NSDocumentController.shared.openDocument(withContentsOf: file, display: true).0 as! MarkdownDocument
        guard let window = draft.workspace?.host else { throw NSError(domain: "IME window was not created", code: 1) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        try await wait("IME window did not become key") { window.isKeyWindow }

        guard let text = activeInput(in: window.contentView) else { throw CocoaError(.featureUnsupported) }
        window.makeFirstResponder(text)
        let context = text.inputContext!
        let source = "com.apple.inputmethod.SCIM.ITABC"
        let previous = context.selectedKeyboardInputSource
        defer { if let previous { context.selectedKeyboardInputSource = previous } }
        try require(context.keyboardInputSources?.contains(source) == true, "System Pinyin input source is unavailable")
        context.selectedKeyboardInputSource = source
        try await wait("System Pinyin did not activate") { context.selectedKeyboardInputSource == source }
        if ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_PINYIN_COMMIT_ONLY"] == "1" {
            log("READY system Pinyin — type nihao, then choose a candidate.")
        } else {
            log("READY system Pinyin — type nihao, press Escape, type nihao again, then choose a candidate.")
            try await waitForPinyin("first composition") { text.hasMarkedText() }
            try require(draft.committedText.isEmpty, "Pinyin preedit leaked into storage")
            try await waitForPinyin("Escape cancellation") { !text.hasMarkedText() }
            try require(draft.committedText.isEmpty && text.string.isEmpty, "Pinyin cancellation changed the draft")
            log("PASS system Pinyin Escape cancellation")
        }
        try await waitForPinyin("candidate displayed as Chinese text") {
            text.string.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
        }
        if text.hasMarkedText() {
            let deadline = time() + 3
            while text.hasMarkedText(), time() < deadline { await pause(0.05) }
            if text.hasMarkedText() { text.unmarkText() }
        }
        let confirmed = draft.committedText.trimmingCharacters(in: .whitespacesAndNewlines)
        try require(!confirmed.isEmpty && confirmed.unicodeScalars.allSatisfy { (0x3400...0x9FFF).contains($0.value) },
                    "Confirmed candidate did not become Markdown text")
        try require(text.string == draft.committedText, "Visible candidate text differs from stored Markdown")
        draft.save(nil)
        try await wait("Saved Pinyin candidate differs from the editor") {
            (try? String(contentsOf: file, encoding: .utf8)) == draft.committedText
        }
        log("PASS system macOS Pinyin candidate commit and Markdown save")
    }

    static func waitForPinyin(_ stage: String, until condition: () -> Bool) async throws {
        let deadline = time() + 180
        while !condition(), time() < deadline { await pause(0.02) }
        try require(condition(), "Timed out waiting for \(stage)")
    }

    static func verifyRestoredSession() async throws {
        let entries = AppPreferences.previousSession
        try require(entries.count == 3, "Session did not persist to a new process")
        try await wait("Relaunch did not restore grouped windows") {
            DocumentWorkspace.open.count == 2 && DocumentWorkspace.open.reduce(0) { $0 + $1.documents.count } == 3
        }
        for workspace in DocumentWorkspace.open {
            try require(activeInput(in: workspace.host.contentView)?.string == workspace.selected?.committedText,
                        "Restored view does not match selected document or requested engine")
            let expected = entries.filter { $0.workspace == workspace.id }
            try require(workspace.documents.map(\.fileURL) == expected.map(\.file), "Restored tab order")
            try require(workspace.selected?.fileURL == expected.first(where: { $0.selected == true })?.file, "Restored active tab")
            try require(workspace.documents.allSatisfy { $0.sessionFolder == expected.first?.folder }, "Restored folder scope")
        }
        log("PASS actual relaunch restored window groups, folder scope, tab order and selected tabs")
    }

    static func mouse(_ type: NSEvent.EventType, at location: NSPoint, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: time(),
                           windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                           clickCount: 1, pressure: 1)!
    }

    static func buttons(in view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        return (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
    }

    static func find(in view: NSView?, title: String) -> NSButton? {
        buttons(in: view).first { $0.title == title }
    }

}
