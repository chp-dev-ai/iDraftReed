import AppKit

extension EngineEditor {
    func placement(at index: Int) -> EditorPlacement? {
        guard !placements.isEmpty else { return nil }
        return placements[max(0, lowerBound { $0.range.location > index } - 1)]
    }

    func run(at offset: Int, in item: EditorPlacement) -> EditorBlock.Run? {
        let local = offset - item.range.location
        return item.block.runs.last(where: { $0.range.location <= local }) ?? item.block.runs.first
    }

    func caretRect(at index: Int) -> CGRect {
        guard let item = placement(at: index) else { return CGRect(x: 0, y: 20, width: 1, height: 18) }
        guard let run = run(at: index, in: item) else {
            return CGRect(origin: item.rect.origin, size: CGSize(width: 1, height: item.rect.height))
        }
        let x = run.x(at: index - item.range.location) + item.rect.minX
        return CGRect(x: x, y: item.rect.minY + run.bounds.minY, width: 1.25, height: run.bounds.height)
    }

    func boxes(for range: NSRange) -> [CGRect] {
        guard range.length > 0, range.location != NSNotFound else { return [] }
        var boxes: [CGRect] = []
        for item in visibleBlocks where NSIntersectionRange(range, item.range).length > 0 {
            if item.block.diagram != nil { boxes.append(item.rect); continue }
            for run in item.block.runs {
                let lo = max(range.location - item.range.location, run.range.location)
                let hi = min(NSMaxRange(range) - item.range.location, run.end)
                if hi <= lo && !(run.range.length == 0 && hi == lo) { continue }
                let left = run.x(at: lo), right = run.x(at: hi)
                boxes.append(CGRect(x: min(left, right) + item.rect.minX, y: item.rect.minY + run.bounds.minY,
                                    width: max(3, abs(right - left)), height: run.bounds.height))
            }
        }
        return boxes
    }

    func offset(at point: CGPoint) -> Int {
        let index = lowerBound { $0.rect.maxY > point.y }
        guard index < placements.count else { return string.utf16.count }
        let item = placements[index]
        let local = CGPoint(x: point.x - item.rect.minX, y: point.y - item.rect.minY)
        let edges = item.block.edges
        let column = max(0, min(edges.count - 2, (edges.firstIndex { $0 > local.x } ?? edges.count) - 1))
        let candidates = edges.isEmpty ? item.block.runs : item.block.runs.filter {
            $0.bounds.minX >= edges[column] && $0.bounds.minX < edges[column + 1]
        }
        guard let run = candidates.first(where: { $0.bounds.maxY >= local.y }) ?? candidates.last else {
            return item.range.location
        }
        var hit = run.hit(local)
        for hidden in item.block.hidden where NSLocationInRange(hit, hidden) { hit = NSMaxRange(hidden) }
        return item.range.location + min(hit, item.block.contentLength)
    }

    func setSelectedRange(_ range: NSRange) {
        guard EditorBuffer.valid(range, in: string as NSString) else { return }
        selection = range
        anchor = range.location
        if let expandedDiagram, placement(at: range.location)?.line.diagram?.opening != expandedDiagram {
            self.expandedDiagram = nil
            rebuild()
        }
        needsDisplay = true
        inputContext?.invalidateCharacterCoordinates()
        NSAccessibility.post(element: self, notification: .selectedTextChanged)
    }

    func move(to index: Int, extend: Bool = false, reveal: Bool = true) {
        let target = max(0, min(index, string.utf16.count))
        let fixed = extend ? anchor : target
        setSelectedRange(NSRange(location: min(target, fixed), length: abs(target - fixed)))
        anchor = fixed
        if reveal { scrollRangeToVisible(NSRange(location: target, length: 0)) }
    }

    func scrollRangeToVisible(_ range: NSRange) {
        scrollToVisible(caretRect(at: range.location).insetBy(dx: -4, dy: -6))
    }
    func scrollHeadingToTop(_ position: NSRange) {
        guard let scroll = enclosingScrollView else { return }
        var proposed = scroll.contentView.bounds
        proposed.origin.y = caretRect(at: position.location).minY - 20
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window, range.location <= string.utf16.count else { return .zero }
        let index = range.location
        var box = caretRect(at: index)
        var count = 0
        if let item = placement(at: index), let run = run(at: index, in: item) {
            let local = index - item.range.location
            count = min(range.length, max(0, run.end - local))
            box.size.width = max(box.width, abs(run.x(at: local + count) - run.x(at: local)))
        }
        actualRange?.pointee = NSRange(location: index, length: count)
        return window.convertToScreen(convert(box, to: nil))
    }
    func characterIndex(for point: NSPoint) -> Int {
        guard let window else { return NSNotFound }
        return offset(at: convert(window.convertPoint(fromScreen: point), from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if hasMarkedText() { unmarkText() }
        let point = convert(event.locationInWindow, from: nil)
        let index = offset(at: point)
        let text = string as NSString
        if event.clickCount >= 3 {
            setSelectedRange(text.lineRange(for: NSRange(location: index, length: 0)))
        } else if event.clickCount == 2, index < text.length {
            if let item = placement(at: index), item.block.diagram != nil {
                move(to: index, reveal: false)
                viewMermaidDiagram(nil)
                return
            }
            let line = text.lineRange(for: NSRange(location: index, length: 0))
            let unit = text.substring(with: line) as NSString
            var word = unit.rangeOfComposedCharacterSequence(at: index - line.location)
            unit.enumerateSubstrings(in: NSRange(location: 0, length: unit.length), options: .byWords) { _, range, _, stop in
                if NSLocationInRange(index - line.location, range) { word = range; stop.pointee = true }
            }
            setSelectedRange(NSRange(location: line.location + word.location, length: word.length))
        } else {
            move(to: index, extend: event.modifierFlags.contains(.shift), reveal: false)
        }
    }
    override func mouseDragged(with event: NSEvent) {
        autoscroll(with: event)
        move(to: offset(at: convert(event.locationInWindow, from: nil)), extend: true, reveal: false)
    }
    override func selectAll(_ sender: Any?) { setSelectedRange(NSRange(location: 0, length: string.utf16.count)) }

    @objc func viewMermaidDiagram(_ sender: Any?) {
        guard let window, let diagram = placement(at: selection.location)?.line.diagram,
              let source = diagram.source, let image = MermaidPreview.shared.cachedImage(for: source) else { return }
        let panel = MermaidPanel(image: image)
        panel.onClose = { [weak self, weak panel] in
            if self?.viewer === panel { self?.viewer = nil }
        }
        viewer = panel
        panel.show(in: window)
    }
    @objc func editMermaidSource(_ sender: Any?) {
        guard !hasMarkedText(), let item = placement(at: selection.location), let diagram = item.line.diagram else { return }
        expandedDiagram = diagram.opening
        rebuild()
        move(to: NSMaxRange(item.line.range))
    }

    var visibleCharacterRanges: [NSValue] {
        guard let first = visibleBlocks.first, let last = visibleBlocks.last else { return [] }
        return [NSValue(range: NSUnionRange(first.range, last.range))]
    }
    func rects(forCharacterRange range: NSRange) -> [NSValue]? { boxes(for: range).map(NSValue.init(rect:)) }
    func contentView(at index: Int, effectiveCharacterRange range: NSRangePointer) -> NSView {
        range.pointee = NSRange(location: 0, length: string.utf16.count)
        return self
    }
    override func performTextFinderAction(_ sender: Any?) {
        guard !hasMarkedText(), let sender = sender as? NSMenuItem, let action = NSTextFinder.Action(rawValue: sender.tag) else { return }
        finder.performAction(action)
    }
    func shouldReplaceCharacters(inRanges ranges: [NSValue], with strings: [String]) -> Bool {
        !hasMarkedText() && ranges.allSatisfy { EditorBuffer.valid($0.rangeValue, in: string as NSString) }
    }
    func replaceCharacters(in range: NSRange, with string: String) { replace(range, with: string) }
    func didReplaceCharacters() { needsDisplay = true }

    override func accessibilityValue() -> Any? { string }
    override func accessibilitySelectedTextRange() -> NSRange { selection }
    override func accessibilitySelectedText() -> String? { (string as NSString).substring(with: selection) }
    override func setAccessibilitySelectedTextRange(_ range: NSRange) { setSelectedRange(range) }
}
