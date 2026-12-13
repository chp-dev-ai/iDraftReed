#if DRAG_PEAK_PROBE
import AppKit
import QuartzCore

/// Diagnostic builds only. All measured view, drawing and transaction callbacks run on the main thread.
enum DragPeakProbe {
    enum Work: String, CaseIterable {
        case body, table, display, flush, automatic, action, tracking, viewport
        case nextEvent, coordinates, displayTick, refresh
        case frameDraw, bodyImage, rowLabels, rowText, rowRules, rowImage, mountBody, mountRow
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

    // Observe the event-tracking run loop without peeking at (or draining) AppKit's queue.
    // Only the completed post number is shared with the synthetic mouse producer.
    private static let postLock = NSLock()
    private static var posted = 0
    private static var arrivals: [(number: Int, delay: Double, backlog: Int, wake: Int)] = []
    private static var wakes = 0
    private static var displayWakes = Set<Int>()

    static func didPost(_ number: Int) {
        postLock.withLock { posted = number }
    }

    static func received(_ event: NSEvent) {
        guard active else { return }
        let number = event.eventNumber
        let delay = (ProcessInfo.processInfo.systemUptime - event.timestamp) * 1000
        let queued = postLock.withLock { max(0, posted - number) }
        arrivals.append((number, delay, queued, wakes))
    }

    static func displayTick() {
        if active { displayWakes.insert(wakes) }
    }

    private static func startTracking() {
        postLock.withLock { posted = 0 }
        arrivals.removeAll(keepingCapacity: true)
        arrivals.reserveCapacity(256)
        displayWakes.removeAll(keepingCapacity: true)
        wakes = 0
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue,
                                                          true, 0) { _, _ in wakes += 1 }!
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        observers.append(observer)
    }

    private static func reportTracking(_ phase: String) {
        guard !arrivals.isEmpty else { return }
        let inputs = Set(arrivals.map(\.wake)).subtracting([0])
        let ticks = displayWakes.subtracting([0])
        let delays = arrivals.map(\.delay).sorted()
        let missed = arrivals.enumerated().filter { $0.element.number != $0.offset + 1 }.count
        let p95 = delays[(delays.count - 1) * 95 / 100]
        print("eventQueue phase=\(phase) events=\(arrivals.count) sequenceErrors=\(missed)" +
              " backlogEvents=\(arrivals.filter { $0.backlog > 0 }.count) maxBacklog=\(arrivals.map(\.backlog).max()!)" +
              " wakes=\(wakes) inputOnly=\(inputs.subtracting(ticks).count) tickOnly=\(ticks.subtracting(inputs).count)" +
              " both=\(inputs.intersection(ticks).count) other=\(wakes - inputs.union(ticks).count)" +
              String(format: " p95DelayMs=%.4f maxDelayMs=%.4f", p95, delays.last!))
    }

    static func start() {
        startTracking()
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

    // Called after the CPU sampler stops. Only completed inner scopes are
    // attributed to a bitmap. Transaction commits remain separate.
    static func reportPaint(index: Int, start: Double, end: Double) {
        let scopes = intervals.filter { $0.start.time >= start && $0.end.time <= end }
        for work in [Work.body, .frameDraw, .bodyImage, .mountBody,
                     .table, .rowLabels, .rowText, .rowRules, .rowImage, .mountRow] {
            let samples = scopes.filter { $0.work == work }
            guard !samples.isEmpty else { continue }
            let main = samples.reduce(0) { $0 + ($1.end.thread - $1.start.thread) }
            let cpu = samples.reduce(0) { $0 + ($1.end.process - $1.start.process) }
            let wall = samples.reduce(0.0) { $0 + ($1.end.time - $1.start.time) }
            print(String(format: "paintScope index=%d work=%@ wall=%.6f main=%.6f process=%.6f",
                         index, work.rawValue, wall * 1000, Double(main) / 1e6, Double(cpu) / 1e6))
        }
    }

    // Match the two real timer samples centered around 475 and 525 ms.
    // Keep crossing intervals separate. A proportional split would assume
    // uniform CPU usage while the main thread can be asleep inside nextEvent.
    static func reportReaderWindows(origin: Double, windows: [(percent: Double, start: Double, end: Double)]) {
        for window in windows {
            let midpoint = (window.start + window.end) / 2 - origin
            guard midpoint >= 0.45 && midpoint < 0.55 else { continue }
            for work in Work.allCases {
                var main: UInt64 = 0, process: UInt64 = 0, crossing: UInt64 = 0
                for sample in intervals where sample.work == work &&
                    sample.end.time > window.start && sample.start.time < window.end {
                    let spent = sample.end.process - sample.start.process
                    if sample.start.time < window.start || sample.end.time > window.end {
                        crossing += spent
                    } else {
                        main += sample.end.thread - sample.start.thread
                        process += spent
                    }
                }
                print(String(format: "readerWindow start=%.5f end=%.5f cpu=%.5f work=%@ main=%.6f process=%.6f crossing=%.6f",
                    (window.start-origin)*1000, (window.end-origin)*1000, window.percent, work.rawValue,
                    Double(main)/1e6, Double(process)/1e6, Double(crossing)/1e6))
            }
        }
    }

    static func finish(pass: String, origin: Double, from start: Double, to end: Double) {
        active = false
        for observer in observers { CFRunLoopObserverInvalidate(observer) }
        observers.removeAll()
        reportTracking(pass)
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
            print(String(format: "focus %@ %@ from=%.3f to=%.3f count=%d thread=%.4f process=%.4f crossing=%d crossThread=%.4f allThread=%.4f allProcess=%.4f calls=%d",
                         pass, work.rawValue, (start-origin)*1000, (end-origin)*1000, count, ms(inside, \.thread),
                         ms(inside, \.process), crossing.count, ms(crossing, \.thread), ms(all, \.thread), ms(all, \.process), calls.filter { $0.0 == work }.count))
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
