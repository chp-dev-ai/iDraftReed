#if DRAG_PEAK_PROBE
import AppKit
import QuartzCore

/// Diagnostic builds only. All measured view, drawing and transaction callbacks run on the main thread.
enum DragPeakProbe {
    enum Work: String, CaseIterable {
        case body, table, display, flush, automatic
    }

    private struct Stamp {
        let time = ProcessInfo.processInfo.systemUptime
        let thread = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let process = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    }

    private struct Interval {
        let work: Work
        let start: Stamp
        let end: Stamp
    }

    enum BodyStep: String, CaseIterable {
        case allocate, glyphs, contextFlush
        #if GLYPH_CPU_PROBE
        case warm, shape, replay
        #endif
    }

    // Nested in .body. Preserve inclusive body totals for comparison with earlier runs.
    private static var steps: [(Int, BodyStep, Stamp, Stamp)] = []
    private static var sizes: [(Int, Int)] = []

    static func beginBody(width: Int, height: Int) {
        if active { sizes.append((width, height)) }
    }

    static func measure<T>(_ step: BodyStep, _ work: () -> T) -> T {
        guard active else { return work() }
        let start = Stamp()
        let result = work()
        steps.append((sizes.count - 1, step, start, Stamp()))
        return result
    }

    #if GLYPH_CPU_PROBE
    private static var paragraphs: [(Int, Int, CGFloat, CGFloat, CGFloat, Int, Int)] = []

    // Diagnostic only. Keep the original pixels untouched and repeat the same TextKit draw
    // on a new bitmap with the same transform. CTLine construction is a separate reference
    // for shaping cost, not a claim that TextKit creates lines during the draw.
    @MainActor
    static func repeatBody(_ fragment: RevisitProbeFragment, key: Int, source: CGContext, scale: CGFloat) {
        guard active, let space = source.colorSpace,
              let buffer = CGContext(data: nil, width: source.width, height: source.height,
                                     bitsPerComponent: source.bitsPerComponent, bytesPerRow: source.bytesPerRow,
                                     space: space, bitmapInfo: source.bitmapInfo.rawValue) else { return }
        let transform = source.ctm
        buffer.concatenate(transform)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: buffer, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }
        measure(.warm) { fragment.drawOriginal(at: .zero, in: buffer) }
        buffer.flush()
        let lines = fragment.textLineFragments
        let strings = lines.compactMap { line -> NSAttributedString? in
            let range = line.characterRange
            guard range.length > 0, NSMaxRange(range) <= line.attributedString.length else { return nil }
            return line.attributedString.attributedSubstring(from: range)
        }
        let shaped = measure(.shape) { strings.map { CTLineCreateWithAttributedString($0) } }
        let count = shaped.reduce(0) { $0 + CTLineGetGlyphCount($1) }
        measure(.replay) { fragment.drawOriginal(at: .zero, in: buffer) }
        buffer.flush()
        paragraphs.append((sizes.count - 1, key, scale, transform.a, abs(transform.d), strings.count, count))
    }
    #endif

    private static var stack: [Work] = []
    private static var intervals: [Interval] = []
    private static var calls: [(Work, Double)] = []
    private static var last: Stamp?
    private static var observers: [CFRunLoopObserver] = []
    private static var active = false

    // Attribute each interval only to its innermost scope.
    private static func split() -> Stamp {
        let now = Stamp()
        if let work = stack.last, let last {
            intervals.append(Interval(work: work, start: last, end: now))
        }
        last = now
        return now
    }

    static func enter(_ work: Work) {
        guard active else { return }
        let stamp = split()
        stack.append(work)
        calls.append((work, stamp.time))
    }

    static func leave() {
        guard active else { return }
        _ = split()
        stack.removeLast()
    }

    static func start() {
        #if GLYPH_CPU_PROBE
        paragraphs.removeAll(keepingCapacity: true)
        #endif
        steps.removeAll(keepingCapacity: true)
        sizes.removeAll(keepingCapacity: true)
        steps.reserveCapacity(256)
        sizes.reserveCapacity(64)
        calls.removeAll(keepingCapacity: true)
        intervals.removeAll(keepingCapacity: true)
        calls.reserveCapacity(2048)
        intervals.reserveCapacity(4096)
        // Bound the automatic display/commit phase without forcing additional transactions.
        // Other observers can run in this interval. Report it separately from explicit flush.
        let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
        for order in [-1_000_000, 3_000_000] {
            let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, order) { _, _ in
                if order < 0 { enter(.automatic) } else if stack.last == .automatic { leave() }
            }!
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            observers.append(observer)
        }
        active = true
    }

    static func finish(pass: String, origin: Double, from start: Double, to end: Double) {
        active = false
        for observer in observers { CFRunLoopObserverInvalidate(observer) }
        observers.removeAll()
        stack.removeAll()
        last = nil
        #if GLYPH_CPU_PROBE
        for (index, key, scale, sx, sy, lines, glyphs) in paragraphs {
            print(String(format: "paragraph %@ %d key=%d target=%.1f sx=%.7f sy=%.7f lines=%d glyphs=%d",
                         pass, index, key, scale, sx, sy, lines, glyphs))
        }
        #endif
        for (index, step, a, b) in steps {
            let (width, height) = sizes[index]
            print(String(format: "cold %@ %d %dx%d %@ %.5f..%.5f main=%.6f process=%.6f",
                         pass, index, width, height, step.rawValue, (a.time-origin)*1000, (b.time-origin)*1000,
                         Double(b.thread-a.thread)/1e6, Double(b.process-a.process)/1e6))
        }
        for work in Work.allCases {
            let all = intervals.filter { $0.work == work }
            let inside = all.filter { $0.start.time >= start && $0.end.time <= end }
            let crossing = all.filter { $0.start.time < end && $0.end.time > start &&
                ($0.start.time < start || $0.end.time > end) }
            let count = calls.filter { $0.0 == work && $0.1 >= start && $0.1 < end }.count
            func ms(_ samples: [Interval], _ key: KeyPath<Stamp, UInt64>) -> Double {
                samples.reduce(0.0) { $0 + Double($1.end[keyPath: key] - $1.start[keyPath: key]) / 1e6 }
            }
            print(String(format: "focus %@ %@ from=%.3f to=%.3f count=%d thread=%.4f process=%.4f crossing=%d crossThread=%.4f allThread=%.4f",
                         pass, work.rawValue, (start-origin)*1000, (end-origin)*1000, count, ms(inside, \.thread),
                         ms(inside, \.process), crossing.count, ms(crossing, \.thread), ms(all, \.thread)))
            if pass == "pass1" {
                for sample in inside where sample.end.time - sample.start.time > 0.00015 {
                    print(String(format: "detail %@ %.3f..%.3f main=%.3f process=%.3f", work.rawValue,
                                 1000*(sample.start.time-origin), 1000*(sample.end.time-origin),
                                 ms([sample], \.thread), ms([sample], \.process)))
                }
            }
        }
    }
}
#endif
