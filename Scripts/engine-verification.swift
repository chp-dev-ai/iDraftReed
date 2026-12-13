import AppKit

extension WorkspaceVerification {
    static func engine(in view: NSView?) -> EngineEditor? {
        if let editor = view as? EngineEditor { return editor }
        return view?.subviews.lazy.compactMap { engine(in: $0) }.first
    }

    static func finishSyntheticInput(in host: NSWindow) {
        // Let AppKit close the event group as it would after dispatching a key.
        if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
            timestamp: time(), windowNumber: host.windowNumber, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(wake, atStart: false)
        }
    }

    static func verifyEngine() async throws {
        let tree = EditorBuffer()
        var expected = ""
        var seed: UInt64 = 1001
        func random(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % n
        }
        for _ in 0..<1000 {
            let a = random(expected.count + 1)
            let start = expected.index(expected.startIndex, offsetBy: a)
            let end = expected.index(start, offsetBy: random(min(4, expected.count - a) + 1))
            let value = ["中文", "a", "\n", "", "👩🏽‍💻", "e\u{301}", "1234"][random(7)]
            let range = NSRange(start..<end, in: expected)
            expected.replaceSubrange(start..<end, with: value)
            try require(tree.replace(range, with: value) && tree.string.utf8.elementsEqual(expected.utf8), "Piece tree mismatch")
        }
        try require(!EditorBuffer("🌲").replace(NSRange(location: 1, length: 0), with: "x"), "Split a surrogate pair")
        let original = "# 标题\n\nHello world\n\n| A | B |\n|---|---|\n| 你好 | 示例 |\n\n## 目标\n" +
            String(repeating: "原始文稿\n\n", count: 140)
        let disk = Data([0xef, 0xbb, 0xbf]) + Data(original.replacingOccurrences(of: "\n", with: "\r\n").utf8)
        let url = try fixtureRoot().appendingPathComponent("engine.md")
        try disk.write(to: url)
        let doc = MarkdownDocument()
        let type = "net.daringfireball.markdown"
        try doc.read(from: disk, ofType: type)
        doc.fileURL = url
        let workspace = DocumentWorkspace()
        let host = workspace.host
        positionTestWindow(host)
        workspace.add(doc)
        workspace.show(doc)
        positionTestWindow(host)
        await pause(0.25)
        host.displayIfNeeded()
        CATransaction.flush()
        guard let view = engine(in: host.contentView), let scroll = view.enclosingScrollView,
              let undo = doc.undoManager else { throw NSError(domain: "Engine not mounted", code: 1) }
        try require(editor(in: host.contentView) == nil && view.string == original, "Unexpected TextKit or source")
        let initial = try doc.data(ofType: type)
        try require(initial == disk && !doc.isDocumentEdited, "Initial round trip failed")
        let location = (original as NSString).range(of: "world").location + 1
        let imeDefault = NSRange(location: NSNotFound, length: 0)
        let caret = NSRange(location: location, length: 0)
        view.setSelectedRange(caret)
        let hit = view.caretRect(at: location)
        try require(view.offset(at: CGPoint(x: hit.minX, y: hit.midY)) == location, "Caret hit mismatch")
        let table = (original as NSString).range(of: "你好").location
        let cell = view.caretRect(at: table)
        try require(view.offset(at: CGPoint(x: cell.minX, y: cell.midY)) == table, "Table hit mismatch")
        let stable = view.placement(at: 0)?.block
        let other = MarkdownDocument()
        try other.read(from: Data("另一篇".utf8), ofType: type)
        workspace.add(other, activate: false)
        view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: imeDefault)
        view.setMarkedText("你", selectedRange: NSRange(location: 1, length: 0), replacementRange: imeDefault)
        let whileMarked = try doc.data(ofType: type)
        try require(whileMarked == disk && doc.hasWorkspaceComposition && !workspace.select(other), "Composition leaked")
        view.cancelOperation(nil)
        try require(!undo.canUndo && view.selectedRange() == caret && view.string == original, "Cancel changed document")
        view.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: imeDefault)
        view.insertText("中", replacementRange: imeDefault)
        let edited = (original as NSString).replacingCharacters(in: caret, with: "中")
        finishSyntheticInput(in: host)
        try require(doc.committedText == edited, "Commit did not reach NSDocument")
        try require(undo.canUndo, "Missing undo registration")
        try await wait("Document has no change count") { doc.isDocumentEdited }
        try require(stable === view.placement(at: 0)?.block, "Unchanged block was replaced")
        try require(view.syntax?.headings == MarkdownLiveLayout(edited).headings, "Stale incremental headings")
        undo.undo()
        try require(view.string == original && doc.committedText == original, "Undo failed")
        undo.redo()
        try require(doc.committedText == edited, "Redo failed")
        let saved = try doc.data(ofType: type)
        let expectedDisk = Data([0xef, 0xbb, 0xbf]) + Data(edited.replacingOccurrences(of: "\n", with: "\r\n").utf8)
        try require(saved == expectedDisk, "BOM or CRLF changed")
        let copy = try fixtureRoot().appendingPathComponent("engine-save.md")
        try doc.writeSafely(to: copy, ofType: type, for: .saveToOperation)
        let reopened = MarkdownDocument()
        try reopened.read(from: Data(contentsOf: copy), ofType: type)
        try require(reopened.committedText == edited, "Reopen failed")
        view.insertText("👩🏽‍💻")
        view.deleteBackward(nil)
        try require(view.string == edited, "Grapheme deletion failed")
        view.setSelectedRange(NSRange(location: table + 1, length: 0))
        view.insertTab(nil)
        try require(view.selection.location == (edited as NSString).range(of: "示例").location, "Tab across cells failed")
        let before = view.selection
        doc.toggleEditorSource(nil)
        try require(view.usesSourceMode && view.selection == before, "Source lost selection")
        doc.toggleEditorSource(nil)
        doc.revealSearchMatch("目标", near: (edited as NSString).range(of: "目标"))
        try require(view.selection.length == 2, "Search selection missing")
        try require(doc.revealMarkdownAnchor("目标"), "Anchor failed")
        let anchor = view.selection
        view.renderer.capturePixels = true
        let origin = scroll.contentView.bounds.origin
        try require(workspace.select(other) && engine(in: host.contentView)?.string == "另一篇", "New tab wrong")
        try require(view.renderer.bytes == 0 && view.renderer.extensionLayer.sublayers?.isEmpty != false,
                    "Inactive tab retained rendering surfaces")
        try require(workspace.select(doc) && engine(in: host.contentView) === view && view.selection == anchor &&
                    scroll.contentView.bounds.origin == origin && undo.canUndo, "Tab state lost")
        host.displayIfNeeded()
        CATransaction.flush()
        await pause(0.1)
        let image = view.renderer.snapshot
        try require(image != nil && Set(image!.prefix(1200000)).count > 8, "Metal produced an empty image")
        let count = view.renderer.paints
        scroll.contentView.scroll(to: CGPoint(x: 0, y: origin.y + 390))
        host.displayIfNeeded()
        CATransaction.flush()
        await pause(0.05)
        let first = view.renderer.paints
        scroll.contentView.scroll(to: origin)
        host.displayIfNeeded()
        CATransaction.flush()
        await pause(0.05)
        log("GPU metal=\(view.renderer.metal) paints=\(count),\(first),\(view.renderer.paints) submissions=\(view.renderer.submissions) origin=\(origin) clip=\(scroll.contentView.bounds) frame=\(view.frame)")
        try require(view.renderer.metal && count > 0 && first > count && first == view.renderer.paints, "Metal cache reuse failed")
        try require(view.renderer.bytes <= 64*1024*1024, "Texture cache overflow")
        try require(image == view.renderer.snapshot && view.renderer.submissions > 2, "Metal revisit changed pixels")
        view.renderer.useSoftwareForTest()
        view.needsDisplay = true
        host.displayIfNeeded()
        CATransaction.flush()
        await pause(0.06)
        try require(view.fallback.contents != nil, "No Quartz fallback")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: time(),
            windowNumber: host.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a",
            isARepeat: false, keyCode: 0) {
            view.keyDown(with: key)
        }
        try require(doc.committedText == "a" + edited, "AppKit key input failed")
        log("PASS engine workspace, input, undo, storage and Metal cache")
    }
}

extension EngineEditor {
    // Match every visible block against a real attachment, independently of
    // the renderer’s cached coverage rectangle.
    func hasDisplayCoverage(_ rect: CGRect, scale: CGFloat) -> Bool {
        guard renderer.covers(rect, scale: scale), renderer.surface.superlayer === layer,
              !renderer.surface.isHidden else { return false }
        let first = renderer.surface.frame
        if first.contains(rect) { return true }
        let container = renderer.extensionLayer
        guard container.superlayer === layer, !container.isHidden else { return false }
        for item in blocks(in: rect) where item.block.rasterWidth > 0 {
            let ink = CGRect(origin: item.rect.origin, size: CGSize(width: item.block.rasterWidth, height: item.rect.height))
            if first.contains(ink.intersection(rect)) { continue }
            guard let mounted = renderer.attachment(at: item.rect.minY),
                  mounted.superlayer === container, mounted.frame.contains(ink), mounted.contents != nil,
                  !mounted.isHidden, mounted.contentsScale == scale else { return false }
        }
        return true
    }

    func reportEngine(_ phase: String) throws {
        let diagrams = placements.filter { $0.block.diagram != nil }.count
        WorkspaceVerification.log("engine phase=\(phase) metal=\(renderer.metal) paints=\(renderer.paints) submissions=\(renderer.submissions) bytes=\(renderer.bytes) diagrams=\(diagrams) height=\(bounds.height) layouts=\(layoutPasses) attached=\(renderer.extensionLayer.sublayers?.count ?? 0) restores=\(renderer.restores) encodes=\(renderer.encodes) sharedDiagrams=\(renderer.sharedDiagrams) openingPaints=\(renderer.openingPaints)")
        let direct = renderer.hasOpeningSurface && renderer.openingPaints > 0 &&
            renderer.surface.superlayer === layer && !renderer.surface.isHidden &&
            renderer.surface.contentsScale == window?.backingScaleFactor
        try WorkspaceVerification.require(renderer.metal && (renderer.hasOpeningSurface ? direct : renderer.submissions > 0),
                                          "No displayed IOSurface or Metal submission")
        try WorkspaceVerification.require(syntax?.hasDiagrams != true || diagrams > 0, "Diagram missing")
    }
}
