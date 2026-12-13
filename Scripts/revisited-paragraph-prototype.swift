import AppKit
import QuartzCore
import IOSurface

/// Release verification only. This cache lives for two drags on an immutable, fixed-scale document.
@MainActor
final class RevisitedParagraphPrototype: NSView {
    private struct Surface {
        let layer: CALayer
        let localBounds: CGRect
        let bytes: Int
        var generation: Int
        // The layer keeps the same pixels after the first drag consumes this reference.
        var displayImage: CGImage?
    }

    private weak var editor: MarkdownTextView?
    private let controller: NSTextViewportLayoutController
    nonisolated private static let mode = ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_MODE"]
    static let cold = mode == "repeat-drag-cold"
    static let matchesDisplay = cold || mode == "repeat-drag-color"
    static let sRGBWindow = mode == "repeat-drag-srgb"
    static var atlas: GlyphAtlasPrototype?
    static let direct = mode == "repeat-drag-direct"
    static let selective = mode == "repeat-drag-selective"
    static let clipsLongParagraphs = selective || mode == "repeat-drag-clipped"
    private var splitPositions: [Int: CGFloat] = [:]
    static let drawsLines = mode == "repeat-drag-lines"
    static let grayscaleMasks = mode == "repeat-drag-masks"
    private(set) var lineParagraphs = 0
    private(set) var lineCount = 0
    static let alignsBodyGlyphs = mode == "repeat-drag-aligned"
    static let staged = mode == "repeat-drag-staged" || mode == "repeat-drag-ahead"
    nonisolated static let sharedRows = mode == "repeat-drag-shared" || mode == "repeat-drag-staged"
    static let sharesDisplaySurface = mode == "repeat-drag-display-surface"
    static let spacesBody = mode == "repeat-drag-spaced"
    static let keepsLanding = spacesBody || mode == "repeat-drag-landing"
    static let uniformScale = mode == "repeat-drag-uniform"
    static let trackingScale: CGFloat? = mode == "repeat-drag-half" ? 1 : (uniformScale || mode == "repeat-drag-threequarters" ? 1.5 : nil)
    static let retainsDisplay = warmsCommon || warmsLines || trackingScale != nil || keepsLanding || sharesDisplaySurface || mode == "repeat-drag-display"
    static let reusesGlyphs = mode == "repeat-drag-reuse"
    let glyphMasks = reusesGlyphs ? GlyphMaskPrototype() : nil
    static let drawsTextKitSurfaces = retainsDisplay || reusesGlyphs || clipsLongParagraphs || drawsLines || grayscaleMasks ||
        sharedRows || staged || alignsBodyGlyphs || direct || mode == "repeat-drag-once"
    static let tracksAtRefresh = drawsTextKitSurfaces || mode == "repeat-drag-atlas" || matchesDisplay || sRGBWindow || mode == "repeat-drag-tracking"
    static let prepared = mode == "repeat-drag-prepared"
    static let ownsRenderingSurfaces = tracksAtRefresh || prepared || mode == "repeat-drag-pan" || mode == "repeat-drag-surfaces"
    private(set) var pan: DragContainerPrototype?
    static let cachesScrollerImages = ownsRenderingSurfaces || ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_MODE"] == "repeat-drag-scroller"
    static let enabled = ownsRenderingSurfaces || ProcessInfo.processInfo.environment["WORKSPACE_VERIFY_MODE"] == "repeat-drag-layers"
    private var rowLayers: [Int: CALayer] = [:]
    private var configuredRows: Set<Int> = []
    private(set) var rowAssignments = 0
    private(set) var skipped = 0
    private let scale: CGFloat
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private lazy var surfaceProfile = colorSpace.copyPropertyList()
    private let limit = 24 * 1024 * 1024
    private var surfaces: [Int: Surface] = [:]
    private var attached: Set<Int> = []
    private var configured: Set<Int> = []
    private var generation = 0
    // Reuse Quartz's already hot glyph masks on the initial, visible screen.
    private var capturingInitialViewport = false
    func captureInitialViewport() {
        capturingInitialViewport = true
        defer { capturingInitialViewport = false }
        controller.layoutViewport()
    }
    private(set) var sharedRowCount = 0
    private(set) var aheadBody = 0
    private(set) var aheadTable = 0
    private var preparedRows: Set<Int> = []
    private var cursor: NSTextLocation?
    private(set) var directSurfaces = 0
    private(set) var draws = 0
    private(set) var remounts = 0
    private(set) var evictions = 0
    private(set) var bytes = 0

    // Use the normal screen draw to produce an immutable image. The pan layer can reuse it.
    // Tables and attachments keep their normal AppKit path until the drag begins.
    private enum Phase { case display, frozen, drag }
    private var phase: Phase = .drag
    private var displayWidth: CGFloat = 0
    private(set) var displayCount = 0
    private(set) var displayDraws = 0
    private(set) var displayHits = 0
    private(set) var displayHitBytes = 0

    func drawDisplayed(_ fragment: RevisitProbeFragment, at point: CGPoint, in context: CGContext) -> Bool {
        guard phase == .display, fragment.row == nil,
              let storage = controller.textLayoutManager?.textContentManager,
              place(fragment, allowNew: true, prepareOnly: true) else { return false }
        let key = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
        guard let surface = surfaces[key], let image = surface.displayImage else { return false }
        // Preserve the native fragment origin and clip.
        let local = surface.localBounds
        context.saveGState()
        context.translateBy(x: point.x + local.minX, y: point.y + local.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: local.size))
        context.restoreGState()
        return true
    }

    // Only cold body images during the fast forward probe may use a smaller backing.
    // Keep text layout and document frames on the physical pixel grid throughout.
    private(set) var reducedDraws = 0
    private(set) var restoredDraws = 0
    private(set) var reducedPixels = 0
    private(set) var restoredPixels = 0
    private var bodyScale: CGFloat {
        guard let target = Self.trackingScale, phase == .drag, let pan, pan.collecting,
              pan.releasedAt == 0 else { return scale }
        return min(target, scale)
    }

    func restoreVisibleResolution() {
        guard Self.trackingScale != nil, pan?.collecting == true else { return }
        // Mouse up already ended tracking. Reconfigure the landing before the final flush.
        controller.layoutViewport()
    }

    var isSharpAtRest: Bool {
        !configured.isEmpty && configured.allSatisfy { surfaces[$0]?.layer.contentsScale == scale }
    }


    static let warmsLines = mode == "repeat-drag-warmline"
    static let warmsCommon = mode == "repeat-drag-warm"
    static let observesIdle = warmsLines || warmsCommon || mode == "repeat-drag-display"

    // A probe only for a fixed, immutable document. Never prepare layout, keep a new
    // paragraph image or extend the pause before the first drag.
    func warmGlyphs(until deadline: Double) async {
        let begin = WorkspaceVerification.cpu()
        guard phase == .frozen, scale == 2, let editor, let window = editor.window,
              let scroll = editor.enclosingScrollView, let manager = editor.textLayoutManager,
              let storage = manager.textContentManager else { return }
        let clip = scroll.contentView.bounds
        let origin = editor.textContainerOrigin
        let width = Int(ceil(clip.width * scale))
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let scratch = CGContext(data: nil, width: width, height: 128, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: colorSpace, bitmapInfo: format) else { return }
        var lines: [NSTextLineFragment] = []
        var examined = 0
        var counts: [UniChar: Int] = [:]
        var font: NSFont?
        manager.enumerateTextLayoutFragments(from: storage.documentRange.location, options: []) { fragment in
            examined += 1
            guard examined <= 128, fragment.state == .layoutAvailable else { return false }
            let box = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            guard box.minY < clip.maxY + 4 * clip.height else { return false }
            guard box.minY >= clip.maxY, let body = fragment as? RevisitProbeFragment, body.row == nil,
                  body.textLineFragments.count >= 2 else { return true }
            let key = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
            guard self.surfaces[key] == nil else { return true }
            for line in body.textLineFragments {
                let range = line.characterRange
                guard range.length > 0, range.length <= 128, line.typographicBounds.height <= 52,
                      NSMaxRange(range) <= line.attributedString.length else { continue }
                lines.append(line)
                if Self.warmsCommon {
                    let text = line.attributedString
                    let string = text.string as NSString
                    for index in range.location..<NSMaxRange(range) {
                        let c = string.character(at: index)
                        guard (0x4E00...0x9FFF).contains(c) else { continue }
                        if font == nil { font = text.attribute(.font, at: index, effectiveRange: nil) as? NSFont }
                        counts[c, default: 0] += 1
                    }
                }
                if lines.count >= 48 { return false }
            }
            return true
        }
        let ranked = counts.keys.filter { counts[$0, default: 0] >= 2 }.sorted {
            let a = counts[$0, default: 0], b = counts[$1, default: 0]
            return a == b ? $0 < $1 : a > b
        }
        let setup = WorkspaceVerification.cpu() - begin
        var work = setup
        var largest = 0.0
        var cursor = 0
        var batches = 0
        var offset = 0
        var warmed = 0
        let count = Self.warmsLines ? lines.count : (font == nil ? 0 : ranked.count)
        // Keep 50 ms windows separate. Stop between batches once the CPU allowance is spent.
        while cursor < count, work < 0.009, WorkspaceVerification.time() + 0.070 < deadline {
            await WorkspaceVerification.pause(0.060)
            guard !Task.isCancelled, window.occlusionState.contains(.visible), editor.window === window,
                  scroll.contentView.bounds == clip, editor.textContainer?.size.width == displayWidth,
                  !editor.hasMarkedText(), WorkspaceVerification.time() + 0.005 < deadline else { break }
            let cpu = WorkspaceVerification.cpu()
            autoreleasepool {
                scratch.saveGState()
                scratch.translateBy(x: 0, y: 128)
                scratch.scaleBy(x: scale, y: -scale)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: scratch, flipped: true)
                if Self.warmsLines {
                    let line = lines[cursor]
                    let text = line.attributedString
                    let range = line.characterRange
                    let slice = NSRange(location: range.location + offset, length: min(8, range.length - offset))
                    let part = (text.string as NSString).rangeOfComposedCharacterSequences(for: slice)
                    if part.length <= 16, NSMaxRange(part) <= NSMaxRange(range) {
                        text.attributedSubstring(from: part).draw(at: CGPoint(x: 4, y: 4))
                        warmed += part.length
                    }
                    offset = NSMaxRange(part) - range.location
                    if offset >= range.length { cursor += 1; offset = 0 }
                } else if let font {
                    let end = min(cursor + 8, ranked.count)
                    let text = String(decoding: ranked[cursor..<end], as: UTF16.self)
                    let run = NSAttributedString(string: text, attributes: [.font: font])
                    run.draw(at: CGPoint(x: 4, y: 4))
                    warmed += end - cursor
                    cursor = end
                }
                NSGraphicsContext.restoreGraphicsState()
                scratch.restoreGState()
                scratch.flush()
            }
            let cost = WorkspaceVerification.cpu() - cpu
            work += cost
            largest = max(largest, cost)
            batches += 1
            if cost >= 0.0018 { break }
        }
        WorkspaceVerification.log(String(format: "warmup examined=%d lines=%d ranked=%d batches=%d warmed=%d setupMs=%.3f workMs=%.3f maxBatchMs=%.3f",
            examined, lines.count, ranked.count, batches, warmed, setup*1000, work*1000, largest*1000))
    }

    func freezeDisplay() {
        editor?.revisitProbe = nil
        phase = .frozen
        displayDraws = draws
        displayCount = surfaces.count
    }

    func startDrag(in scroll: NSScrollView) -> Bool {
        guard phase == .frozen, let editor, editor.revisitProbe == nil,
              editor.textContainer?.size.width == displayWidth, editor.window?.backingScaleFactor == scale,
              displayDraws == draws else { return false }
        phase = .drag
        frame = editor.bounds
        pan = DragContainerPrototype(scroll: scroll, editor: editor)
        return true
    }

    init?(editor: MarkdownTextView, normalDisplay: Bool = false) {
        guard let controller = editor.textLayoutManager?.textViewportLayoutController,
              let window = editor.window else { return nil }
        self.editor = editor
        self.controller = controller
        self.scale = window.backingScaleFactor
        super.init(frame: editor.bounds)
        if normalDisplay {
            phase = .display
            displayWidth = editor.textContainer?.size.width ?? 0
        } else if Self.tracksAtRefresh || Self.prepared || Self.mode == "repeat-drag-pan", let scroll = editor.enclosingScrollView {
            pan = DragContainerPrototype(scroll: scroll, editor: editor)
        }
        wantsLayer = true
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func attach() {
        guard let editor, editor.revisitProbe !== self else { return }
        if phase == .drag { editor.addSubview(self, positioned: .above, relativeTo: nil) }
        editor.revisitProbe = self
    }

    func detach() {
        guard let editor, editor.revisitProbe === self else { return }
        editor.revisitProbe = nil
        removeFromSuperview()
        if Self.ownsRenderingSurfaces {
            controller.layoutViewport()
        }
        // Restore pixels on the existing surfaces without discarding TextKit's scroll anchor.
        func redisplay(_ view: NSView) {
            view.needsDisplay = true
            for child in view.subviews { redisplay(child) }
        }
        redisplay(editor)
    }

    func beginLayout() {
        pan?.beginLayout()
        generation += 1
        configured.removeAll(keepingCapacity: true)
        configuredRows.removeAll(keepingCapacity: true)
    }

    func configure(_ fragment: RevisitProbeFragment, forDrag: Bool = false) -> Bool {
        guard phase == .drag, let editor else { return false }
        let origin = editor.textContainerOrigin
        let box = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
        guard forDrag || box.intersects(editor.visibleRect.insetBy(dx: 0, dy: -40)) else { return false }
        if let row = fragment.row {
            // A wrapped row already owns a Retina raster. Keep a reference only while it is on screen.
            guard let root = layer, let storage = controller.textLayoutManager?.textContentManager else { return false }
            let rect = fragment.frameForTextAttachment(at: fragment.rangeInElement.location)
                .offsetBy(dx: box.minX, dy: box.minY)
            let key = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
            guard !rect.isEmpty else { return false }
            if let atlas = Self.atlas {
                let priorRows = atlas.rows
                if let output = atlas.row(row, key: key, size: rect.size, scale: scale) {
                    if priorRows != atlas.rows {
                        rowAssignments += 1
                        (editor.enclosingScrollView?.verticalScroller as? EditorScroller)?.didRasterizeTableRow()
                    }
                    let rowLayer = output.layer
                    if rowLayer.superlayer !== root || rowLayer.frame != rect {
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        rowLayer.frame = rect
                        if rowLayer.superlayer !== root { root.addSublayer(rowLayer) }
                        CATransaction.commit()
                    }
                    pan?.remember(key, layer: rowLayer)
                    rowLayers[key] = rowLayer
                    configuredRows.insert(key)
                    return true
                }
            }
            guard let image = row.rasterImage(for: rect.size, scale: scale, in: editor) else { return false }
            if forDrag, let pan {
                pan.insert(key, frame: rect, scale: scale, contents: image)
                rowAssignments += 1
                return true
            }
            if Self.staged, preparedRows.remove(key) != nil {
                (editor.enclosingScrollView?.verticalScroller as? EditorScroller)?.didRasterizeTableRow()
            }
            let contents: AnyObject = row.rowSurface ?? (image as AnyObject)
            let rowLayer = rowLayers[key] ?? CALayer()
            if rowLayer.superlayer !== root || rowLayer.frame != rect || (rowLayer.contents as AnyObject?) !== contents {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                rowLayer.contentsScale = scale
                rowLayer.frame = rect
                if (rowLayer.contents as AnyObject?) !== contents {
                    rowLayer.contents = contents
                    if row.rowSurface != nil { sharedRowCount += 1 }
                    rowAssignments += 1
                }
                if rowLayer.superlayer !== root { root.addSublayer(rowLayer) }
                CATransaction.commit()
            }
            pan?.remember(key, layer: rowLayer)
            rowLayers[key] = rowLayer
            configuredRows.insert(key)
            return true
        }
        return place(fragment, allowNew: true, forDrag: forDrag)
    }

    private var landingBody: Set<Int> = []
    private var landingRows: Set<Int> = []
    private var lastWork = 0
    private var lastTop: CGFloat = 0
    private var cooldown = 0
    private var preparedBody: Set<Int> = []
    private(set) var consumedBody = 0

    // Only retain the last visible layer set, within the fixed layout of this probe.
    func rememberLanding() {
        landingBody = configured
        landingRows = configuredRows
    }

    // Use spare refreshes during forward tracking. Never force layout or prepaint tables.
    func prepareLongBody() {
        guard pan?.collecting == true, let editor, let clip = editor.enclosingScrollView?.contentView.bounds else { return }
        let work = draws + rowAssignments
        defer {
            lastTop = clip.minY
            lastWork = draws + rowAssignments
        }
        if cooldown > 0 { cooldown -= 1; return }
        guard clip.minY > 0, lastTop == clip.minY, work == lastWork else { return }
        prepareNextFragment()
    }

    // One cold fragment per refresh, only while the thumb advances on the first pass.
    // Keep the native scrolling cadence. No layer is published until TextKit asks for it.
    func prepareNextFragment() {
        guard pan?.collecting == true, let editor, let manager = editor.textLayoutManager,
              let storage = manager.textContentManager, let clip = editor.enclosingScrollView?.contentView.bounds,
              clip.minY > 0 else { return }
        let origin = editor.textContainerOrigin
        let horizon = clip.maxY + clip.height * (Self.spacesBody ? 2 : 0.6)
        manager.enumerateTextLayoutFragments(from: cursor, options: []) { fragment in
            let range = fragment.rangeInElement
            self.cursor = range.location
            guard fragment.state == .layoutAvailable else { return false }
            let box = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            guard box.minY < horizon else { return false }
            self.cursor = range.endLocation
            guard box.minY >= clip.maxY, let paragraph = fragment as? RevisitProbeFragment else { return true }
            if Self.spacesBody {
                guard paragraph.row == nil, box.height >= 44, box.minY > clip.maxY + 40 else { return true }
            }
            let key = storage.offset(from: storage.documentRange.location, to: range.location)
            if let row = paragraph.row {
                guard !row.atlasCached else { return true }
                let size = paragraph.frameForTextAttachment(at: range.location).size
                if row.rasterImage(for: size, scale: self.scale) != nil {
                    self.preparedRows.insert(key)
                    self.aheadTable += 1
                }
            } else {
                guard self.surfaces[key] == nil, !paragraph.nativeBounds.isEmpty else { return true }
                if self.place(paragraph, allowNew: true, prepareOnly: true) {
                    self.aheadBody += 1
                    if Self.spacesBody {
                        self.preparedBody.insert(key)
                        self.cooldown = 3
                    }
                }
            }
            return false
        }
    }

    func place(_ fragment: RevisitProbeFragment, allowNew: Bool, forDrag: Bool = false, prepareOnly: Bool = false) -> Bool {
        guard let editor, let root = layer,
              let storage = controller.textLayoutManager?.textContentManager,
              !fragment.nativeBounds.isEmpty else { return false }
        let key = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
        if !allowNew, surfaces[key] == nil { return false }
        let origin = editor.textContainerOrigin
        let point = CGPoint(x: origin.x + fragment.layoutFragmentFrame.minX, y: origin.y + fragment.layoutFragmentFrame.minY)
        let ink = fragment.nativeBounds.offsetBy(dx: point.x, dy: point.y)
        if Self.clipsLongParagraphs, let split = splitPosition(fragment, key: key, ink: ink, originY: point.y, editor: editor) {
            let halves = ink.divided(atDistance: split - ink.minY, from: .minYEdge)
            let visible = editor.visibleRect.insetBy(dx: 0, dy: -4)
            // Negative keys are disjoint from the original document offsets.
            for (id, part) in [(key, halves.slice), (~key, halves.remainder)] where part.intersects(visible) {
                guard placeSurface(fragment, key: id, point: point, ink: part, root: root,
                                   forDrag: false, prepareOnly: false) else { return false }
            }
            return true
        }
        let placed = placeSurface(fragment, key: key, point: point, ink: ink, root: root,
                                  forDrag: forDrag, prepareOnly: prepareOnly)
        if placed && allowNew && !Self.ownsRenderingSurfaces { skipped += 1 }
        return placed
    }

    // Fixed layout for the pair of drags. Never change a cached paragraph's partition.
    private func splitPosition(_ fragment: RevisitProbeFragment, key: Int, ink: CGRect,
                               originY: CGFloat, editor: MarkdownTextView) -> CGFloat? {
        if Self.selective {
            if let split = splitPositions[key] { return split }
            guard surfaces[key] == nil, ink.maxY > editor.visibleRect.maxY + 4 else { return nil }
        }
        let lines = fragment.textLineFragments
        guard lines.count >= 4 else { return nil }
        // Keep native decorations and snap both bitmap edges to the same physical pixel.
        let middle = originY + lines[lines.count / 2].typographicBounds.minY
        let split = (middle * scale).rounded() / scale
        guard split > ink.minY, split < ink.maxY else { return nil }
        if Self.selective {
            guard split > editor.visibleRect.maxY + 4 else { return nil }
            splitPositions[key] = split
        }
        return split
    }

    private func placeSurface(_ fragment: RevisitProbeFragment, key: Int, point: CGPoint, ink: CGRect,
                              root: CALayer, forDrag: Bool, prepareOnly: Bool) -> Bool {
        let frame = ink.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
            .applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
        let local = frame.offsetBy(dx: -point.x, dy: -point.y)
        var surface: Surface
        let requestedScale = bodyScale
        if let existing = surfaces[key], existing.localBounds == local, existing.layer.contentsScale >= requestedScale {
            surface = existing
            if phase == .drag, surface.displayImage != nil, pan?.collecting == true {
                surface.displayImage = nil
                displayHits += 1
                displayHitBytes += existing.bytes
            }
            if Self.spacesBody, !prepareOnly, preparedBody.remove(key) != nil { consumedBody += 1 }
            if existing.layer.superlayer == nil { remounts += 1 }
        } else {
            let upgrading = surfaces[key].map { $0.layer.contentsScale < requestedScale } ?? false
            discard(key)
            let width = Int(ceil(frame.width * requestedScale))
            let height = Int(ceil(frame.height * requestedScale))
            let cost = width * height * 4
            // The moving document retains its layers until the second drag finishes.
            if (forDrag || prepareOnly) && cost > limit - bytes { return false }
            while bytes + cost > limit, let victim = surfaces.filter({ $0.value.layer.superlayer == nil })
                .min(by: { $0.value.generation < $1.value.generation })?.key {
                discard(victim)
                evictions += 1
            }
            guard cost > 0, cost <= limit - bytes, let built = render(fragment, in: local, scale: requestedScale, width: width, height: height) else {
                return false
            }
            if Self.uniformScale, requestedScale < scale {
                // Anchor the crop at the text origin. The flipped bitmap has padding at
                // its lower edge, so the source rectangle must end at unit Y = 1.
                let fraction = local.height * requestedScale / CGFloat(height)
                built.layer.contentsRect = CGRect(x: 0, y: 1 - fraction,
                                                  width: local.width * requestedScale / CGFloat(width), height: fraction)
            }
            if requestedScale < scale {
                reducedDraws += 1
                reducedPixels += width * height
            } else if upgrading {
                restoredDraws += 1
                restoredPixels += width * height
            }
            surface = built
            bytes += built.bytes
            draws += 1
        }
        surface.generation = generation
        surfaces[key] = surface
        if prepareOnly { return true }
        if forDrag, let pan, let contents = surface.layer.contents {
            pan.insert(key, frame: frame, scale: scale, contents: contents)
            return true
        }
        configured.insert(key)
        if surface.layer.frame != frame || surface.layer.superlayer !== root {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            surface.layer.frame = frame
            if surface.layer.superlayer !== root { root.addSublayer(surface.layer) }
            CATransaction.commit()
        }
        pan?.remember(key, layer: surface.layer)
        attached.insert(key)
        return true
    }

    func noteNativeDrawSkipped() { skipped += 1 }

    func endLayout() {
        Self.atlas?.finishViewport()
        pan?.endLayout()
        if Self.keepsLanding, pan?.collecting == false {
            configured.formUnion(landingBody)
            configuredRows.formUnion(landingRows)
        }
        for key in attached.subtracting(configured) { surfaces[key]?.layer.removeFromSuperlayer() }
        attached = configured
        for key in rowLayers.keys where !configuredRows.contains(key) {
            rowLayers.removeValue(forKey: key)?.removeFromSuperlayer()
        }
    }

    private func discard(_ key: Int) {
        if let old = surfaces.removeValue(forKey: key) {
            old.layer.removeFromSuperlayer()
            bytes -= old.bytes
        }
    }

    private func render(_ fragment: RevisitProbeFragment, in local: CGRect, scale: CGFloat, width: Int, height: Int) -> Surface? {
        #if DRAG_PEAK_PROBE
        DragPeakProbe.enter(.body)
        defer { DragPeakProbe.leave() }
        #endif
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        if !Self.drawsTextKitSurfaces, !capturingInitialViewport, let output = Self.atlas?.paragraph(fragment, local: local, scale: scale) {
            return Surface(layer: output.layer, localBounds: local, bytes: output.bytes, generation: generation)
        }
        let destination = MarkdownWrappedTableRow.dragColorSpace ?? colorSpace
        guard width > 0, height > 0, width <= 8192, height <= 8192 else { return nil }
        #if DRAG_PEAK_PROBE
        DragPeakProbe.beginBody(width: width, height: height)
        #endif
        // Draw the existing layout once. The immutable surface becomes the layer contents.
        if phase == .drag || Self.sharesDisplaySurface, Self.drawsTextKitSurfaces, let surfaceProfile, let pixels = allocateSurface(width: width, height: height),
           IOSurfaceGetAllocSize(pixels) <= limit - bytes, pixels.lock(options: [], seed: nil) == 0 {
            if let context = CGContext(data: pixels.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                       bytesPerRow: pixels.bytesPerRow, space: destination, bitmapInfo: format) {
                IOSurfaceSetValue(pixels, kIOSurfaceColorSpace, surfaceProfile)
                draw(fragment, in: context, height: height, local: local)
                #if DRAG_PEAK_PROBE
                DragPeakProbe.measure(.contextFlush) { context.flush() }
                #else
                context.flush()
                #endif
                glyphMasks?.finish(in: context)
                pixels.unlock(options: [], seed: nil)
                let backing = CALayer()
                backing.contentsScale = scale
                backing.contents = pixels
                // For normal onscreen drawing, expose the same immutable storage to Quartz.
                // The pan container still gets exactly the IOSurface used by the once baseline.
                var displayImage: CGImage?
                if phase == .display {
                    let owner = Unmanaged.passRetained(pixels)
                    guard let provider = CGDataProvider(dataInfo: owner.toOpaque(), data: pixels.baseAddress,
                                                        size: pixels.bytesPerRow * height, releaseData: { info, _, _ in
                        if let info { Unmanaged<IOSurface>.fromOpaque(info).release() }
                    }) else {
                        owner.release()
                        return nil
                    }
                    displayImage = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                           bytesPerRow: pixels.bytesPerRow, space: destination,
                                           bitmapInfo: CGBitmapInfo(rawValue: format), provider: provider,
                                           decode: nil, shouldInterpolate: false, intent: .defaultIntent)
                    guard displayImage != nil else { return nil }
                }
                directSurfaces += 1
                return Surface(layer: backing, localBounds: local, bytes: IOSurfaceGetAllocSize(pixels),
                               generation: generation, displayImage: displayImage)
            }
            pixels.unlock(options: [], seed: nil)
        }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: destination, bitmapInfo: format) else { return nil }
        draw(fragment, in: context, height: height, local: local)
        if let glyphMasks {
            context.flush()
            glyphMasks.finish(in: context)
        }
        guard let image = context.makeImage() else { return nil }
        let backing = CALayer()
        backing.contentsScale = scale
        backing.contents = image
        return Surface(layer: backing, localBounds: local, bytes: image.bytesPerRow * height,
                       generation: generation, displayImage: phase == .display ? image : nil)
    }

    private func allocateSurface(width: Int, height: Int) -> IOSurface? {
        let create = {
            IOSurface(properties: [
                .width: width, .height: height, .bytesPerElement: 4, .pixelFormat: UInt32(0x42475241)
            ])
        }
        #if DRAG_PEAK_PROBE
        return DragPeakProbe.measure(.allocate, create)
        #else
        return create()
        #endif
    }

    private func draw(_ fragment: RevisitProbeFragment, in context: CGContext, height: Int, local: CGRect) {
        if Self.grayscaleMasks, scale >= 2 {
            // Leave antialiasing and glyph positions intact, suppress LCD font smoothing.
            context.setAllowsFontSmoothing(false)
            context.setShouldSmoothFonts(false)
        }
        if Self.alignsBodyGlyphs, scale >= 2 {
            // Keep TextKit positions and line breaks. Limit Quartz glyph masks to device pixels.
            context.setAllowsFontSubpixelPositioning(false)
            context.setShouldSubpixelPositionFonts(false)
        }
        context.translateBy(x: 0, y: CGFloat(height))
        // The uniform variant crops padding. Other variants use the full bitmap extent.
        if Self.uniformScale, let target = Self.trackingScale, bodyScale == target, target < scale {
            context.scaleBy(x: target, y: -target)
        } else {
            context.scaleBy(x: CGFloat(context.width) / local.width, y: -CGFloat(height) / local.height)
        }
        context.translateBy(x: -local.minX, y: -local.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        #if DRAG_PEAK_PROBE
        DragPeakProbe.measure(.glyphs) { drawGlyphs(fragment, in: context, local: local) }
        #if GLYPH_CPU_PROBE
        if phase == .drag, local.height >= 64, let storage = controller.textLayoutManager?.textContentManager {
            let key = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
            DragPeakProbe.repeatBody(fragment, key: key, source: context, scale: bodyScale)
        }
        #endif
        #else
        drawGlyphs(fragment, in: context, local: local)
        #endif
        NSGraphicsContext.restoreGraphicsState()
    }

    private func plainLines(_ fragment: RevisitProbeFragment) -> [NSTextLineFragment]? {
        guard let text = (fragment.textElement as? NSTextParagraph)?.attributedString else { return nil }
        // Route decorated runs to the native fragment before drawing any ink.
        var simple = true
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, stop in
            if attributes[.backgroundColor] != nil || attributes[.underlineStyle] != nil ||
                attributes[.strikethroughStyle] != nil || attributes[.attachment] != nil {
                simple = false
                stop.pointee = true
            }
        }
        return simple ? fragment.textLineFragments : nil
    }

    private func drawGlyphs(_ fragment: RevisitProbeFragment, in context: CGContext, local: CGRect) {
        if let glyphMasks, let editor {
            glyphMasks.indexIfNeeded(editor)
            glyphMasks.draw(fragment, in: context, local: local, scale: scale)
            return
        }
        if Self.drawsLines, let group = plainLines(fragment), !group.isEmpty {
            for line in group {
                line.draw(at: line.typographicBounds.origin, in: context)
            }
            lineParagraphs += 1
            lineCount += group.count
        } else {
            fragment.drawOriginal(at: .zero, in: context)
        }
    }
}

extension RevisitedParagraphPrototype {
    /// Compare the composited viewport against native TextKit at the same document position.
    /// Hiding just our ink gives a reference for how much of the screen the prototype actually paints.
    func checkPixels(in scroll: NSScrollView, directory: URL) async throws {
        guard let editor, let window, let root = scroll.layer else { throw CocoaError(.fileReadUnknown) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        func capture(_ label: String) throws -> [Double] {
            window.displayIfNeeded()
            CATransaction.flush()
            let width = Int(root.bounds.width * scale), height = Int(root.bounds.height * scale)
            guard let cg = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let data = cg.data?.assumingMemoryBound(to: UInt8.self) else { throw CocoaError(.fileReadUnknown) }
            cg.setFillColor(NSColor.white.cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
            cg.scaleBy(x: scale, y: scale)
            root.render(in: cg)
            if let image = cg.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                try png.write(to: directory.appendingPathComponent(label + ".png"))
            }
            let endX = min(width, Int(scroll.contentView.frame.maxX * scale))
            let block = max(1, Int(3 * scale))
            var result: [Double] = []
            for y in stride(from: block, through: height - 2 * block, by: block) {
                for x in stride(from: block, through: endX - 2 * block, by: block) {
                    var sum = 0
                    for row in y..<(y + block) {
                        var offset = 4 * (row * width + x)
                        for _ in 0..<block {
                            sum += Int(data[offset]) + Int(data[offset + 1]) + Int(data[offset + 2])
                            offset += 4
                        }
                    }
                    result.append(Double(sum) / Double(block * block * 3))
                }
            }
            return result
        }

        if Self.retainsDisplay { _ = try capture("released") }
        var valid = true
        for fraction in [0.15, 0.48, 0.80] {
            attach()
            let y = fraction * (editor.bounds.height - scroll.contentView.bounds.height)
            if let pan {
                scroll.contentView.scroll(to: .zero)
                scroll.reflectScrolledClipView(scroll.contentView)
                controller.layoutViewport()
                await WorkspaceVerification.pause(0.1)
                try WorkspaceVerification.require(pan.show(y: y) && pan.superview === scroll, "Missing cached pixels")
            }
            let prefix = String(Int((fraction * 100).rounded()))
            let cached = pan != nil ? try capture(prefix + "-pan") : nil
            pan?.hide()
            scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            controller.layoutViewport()
            await WorkspaceVerification.pause(0.2)
            let position = scroll.contentView.bounds
            let on = try cached ?? capture(prefix + "-layers")
            isHidden = true
            let blank = try capture(prefix + "-hidden")
            isHidden = false
            detach()
            await WorkspaceVerification.pause(0.2)
            let native = try capture(prefix + "-native")
            try WorkspaceVerification.require(position == scroll.contentView.bounds, "Viewport moved during pixel comparison")
            let error = zip(on, native).reduce(0) { $0 + abs($1.0 - $1.1) }
            let signal = zip(native, blank).reduce(0) { $0 + abs($1.0 - $1.1) }
            let ratio = error / max(1, signal)
            WorkspaceVerification.log(String(format: "visual fraction=%.2f nativeInk=%.1f errorOverInk=%.4f", fraction, signal, ratio))
            valid = valid && signal > 1000 && ratio < 0.20
        }
        try WorkspaceVerification.require(valid, "Composited paragraph layers differ from native text")
    }
}

final class RevisitProbeFragment: NSTextLayoutFragment {
    private weak var editor: MarkdownTextView?

    let row: MarkdownWrappedTableRow.Cell?
    var composited = false
    var nativeBounds: CGRect { super.renderingSurfaceBounds }

    override var renderingSurfaceBounds: CGRect {
        // TextKit keeps the layout frame for scrolling and hit testing. The overlay owns the pixels.
        if composited, Thread.isMainThread, MainActor.assumeIsolated({ editor?.revisitProbe != nil }) { return .zero }
        return super.renderingSurfaceBounds
    }

    init(paragraph: NSTextParagraph, editor: MarkdownTextView, row: MarkdownWrappedTableRow.Cell? = nil) {
        self.row = row
        self.editor = editor
        super.init(textElement: paragraph, range: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(at point: CGPoint, in context: CGContext) {
        if Thread.isMainThread, NSGraphicsContext.current?.isDrawingToScreen == true,
           MainActor.assumeIsolated({
               guard let probe = editor?.revisitProbe else { return false }
               if RevisitedParagraphPrototype.retainsDisplay, probe.drawDisplayed(self, at: point, in: context) { return true }
               if RevisitedParagraphPrototype.ownsRenderingSurfaces {
                   if composited { probe.noteNativeDrawSkipped() }
                   return composited
               }
               return probe.place(self, allowNew: true)
           }) {
            return
        }
        super.draw(at: point, in: context)
    }

    func drawOriginal(at point: CGPoint, in context: CGContext) {
        super.draw(at: point, in: context)
    }
}

/// Only for the immutable, fixed-width drag probe. The clip stays fixed while the document layer moves.
@MainActor
final class DragContainerPrototype: NSView {
    private weak var scroll: NSScrollView?
    private let document = CALayer()
    private let size: CGSize
    private let scale: CGFloat
    private var copies: [Int: CALayer] = [:]
    private var waitingForGPU: [Int: CALayer] = [:]
    private var complete = true
    private(set) var collecting = true
    private(set) var coveredThrough: CGFloat = 0
    private(set) var hits = 0
    private(set) var misses = 0
    private(set) var releasedAt: Double = 0
    private var pendingY: CGFloat?
    private(set) var moves = 0
    var count: Int { copies.count }
    var displayedY: CGFloat? { isHidden ? nil : -document.frame.minY }

    init(scroll: NSScrollView, editor: MarkdownTextView) {
        self.scroll = scroll
        size = editor.bounds.size
        scale = editor.window?.backingScaleFactor ?? 2
        super.init(frame: scroll.contentView.frame)
        wantsLayer = true
        isHidden = true
        layer?.masksToBounds = true
        layer?.backgroundColor = editor.editorTheme.background.cgColor
        document.frame = editor.bounds
        layer?.addSublayer(document)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func beginReplay() {
        hits = 0
        misses = 0
        releasedAt = 0
        moves = 0
    }

    func beginLayout() { complete = true }

    func remember(_ key: Int, layer source: CALayer) {
        guard collecting else { return }
        if let existing = copies[key] {
            existing.frame = source.frame
            if RevisitedParagraphPrototype.trackingScale != nil, source.contentsScale > existing.contentsScale {
                existing.contentsScale = source.contentsScale
                existing.contents = source.contents
                existing.contentsRect = source.contentsRect
            }
            return
        }
        if let contents = source.contents {
            insert(key, frame: source.frame, scale: source.contentsScale, contents: contents)
            if RevisitedParagraphPrototype.uniformScale { copies[key]?.contentsRect = source.contentsRect }
        } else if RevisitedParagraphPrototype.atlas != nil {
            waitingForGPU[key] = source
        }
    }

    func insert(_ key: Int, frame: CGRect, scale: CGFloat, contents: Any) {
        let copy = CALayer()
        copy.frame = frame
        copy.contentsScale = scale
        copy.contents = contents
        copies[key] = copy
        if !collecting {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            document.addSublayer(copy)
            CATransaction.commit()
        }
    }

    func observeNative(_ fragment: NSTextLayoutFragment, in editor: MarkdownTextView, forDrag: Bool = false) {
        let origin = editor.textContainerOrigin
        let box = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
        guard forDrag || box.intersects(editor.visibleRect), !fragment.renderingSurfaceBounds.isEmpty else { return }
        guard let paragraph = fragment.textElement as? NSTextParagraph, paragraph.attributedString.length > 0,
              let diagram = paragraph.attributedString.attribute(.attachment, at: 0, effectiveRange: nil) as? MermaidDiagramAttachment,
              let image = diagram.image, let storage = editor.textLayoutManager?.textContentManager else {
            complete = false
            return
        }
        let key = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
        if copies[key] != nil { return }
        let frame = fragment.frameForTextAttachment(at: fragment.rangeInElement.location).offsetBy(dx: box.minX, dy: box.minY)
        let imageScale = image.recommendedLayerContentsScale(scale)
        insert(key, frame: frame, scale: imageScale, contents: image.layerContents(forContentsScale: imageScale))
    }

    // Extend the contiguous prefix only as new fragments enter the moving viewport.
    // On any missing surface, leave the range unclaimed so the tracker uses AppKit.
    private var filling = false
    private var nextLocation: NSTextLocation?

    func startFilling() {
        guard collecting, let scroll else { return }
        collecting = false
        filling = true
        scroll.addSubview(self, positioned: .above, relativeTo: scroll.contentView)
        extend(to: bounds.height)
    }

    private func extend(to bottom: CGFloat, oneFragment: Bool = false) {
        guard let editor = scroll?.documentView as? MarkdownTextView, let probe = editor.revisitProbe,
              let manager = editor.textLayoutManager, let storage = manager.textContentManager else { return }
        let origin = editor.textContainerOrigin
        manager.enumerateTextLayoutFragments(from: nextLocation, options: [.ensuresLayout]) { fragment in
            let box = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            self.nextLocation = fragment.rangeInElement.location
            if box.minY >= bottom {
                self.coveredThrough = bottom
                return false
            }
            let key = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
            if self.copies[key] == nil && !fragment.renderingSurfaceBounds.isEmpty {
                if let paragraph = fragment as? RevisitProbeFragment {
                    guard probe.configure(paragraph, forDrag: true) else { return false }
                } else {
                    self.observeNative(fragment, in: editor, forDrag: true)
                    guard self.copies[key] != nil else { return false }
                }
            }
            self.nextLocation = fragment.rangeInElement.endLocation
            self.coveredThrough = max(self.coveredThrough, box.maxY)
            return !oneFragment && self.coveredThrough < bottom
        }
    }

    func endLayout() {
        if !waitingForGPU.isEmpty {
            for (key, source) in waitingForGPU {
                guard let contents = source.contents else { complete = false; continue }
                insert(key, frame: source.frame, scale: source.contentsScale, contents: contents)
            }
            waitingForGPU.removeAll(keepingCapacity: true)
        }
        guard collecting, complete, let clip = scroll?.contentView.bounds, clip.minY <= coveredThrough else { return }
        coveredThrough = max(coveredThrough, clip.maxY)
    }

    func finishReplay() {
        filling = false
        hide()
        guard collecting, let scroll else { return }
        collecting = false
        document.sublayers = copies.keys.sorted().compactMap { copies[$0] }
        scroll.addSubview(self, positioned: .above, relativeTo: scroll.contentView)
    }

    func enqueue(y: CGFloat) -> Bool {
        guard !collecting else { return false }
        let target = (y * scale).rounded() / scale
        if filling, target >= 0, scroll?.documentView?.bounds.size == size {
            let bottom = target + bounds.height
            if bottom > coveredThrough {
                extend(to: bottom)
            } else if coveredThrough < bottom + bounds.height / 3 {
                // Use a refresh with no missing pixels to prepare at most one upcoming fragment.
                extend(to: bottom + bounds.height / 3, oneFragment: true)
            }
        }
        guard target >= 0, target + bounds.height <= coveredThrough,
              scroll?.documentView?.bounds.size == size else {
            misses += 1
            hide()
            return false
        }
        pendingY = target
        hits += 1
        return true
    }

    func present() {
        guard let target = pendingY else { return }
        pendingY = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if RevisitedParagraphPrototype.tracksAtRefresh {
            (scroll?.verticalScroller as? EditorScroller)?.positionTrackedThumb()
        }
        document.position.y = size.height / 2 - target
        if isHidden { isHidden = false }
        CATransaction.commit()
        moves += 1
    }

    func show(y: CGFloat) -> Bool {
        guard enqueue(y: y) else { return false }
        present()
        return true
    }

    func released() { releasedAt = ProcessInfo.processInfo.systemUptime }

    func hide() {
        pendingY = nil
        if !isHidden { isHidden = true }
    }
}
