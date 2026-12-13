import AppKit

/// One gesture in an immutable reader. The owner supplies the display clock
/// and commits the real clip position only when tracking ends.
@MainActor
final class ReaderScrollEngine {
    struct Step {
        let position: CGFloat
        let delta: CGFloat
        let move: Bool
        let fast: Bool
        let reversed: Bool
    }

    let start: CGFloat
    let slope: CGFloat
    private let anchor: CGFloat
    private let extent: CGFloat
    private let scale: CGFloat
    private let threshold: CGFloat
    private var latest: CGFloat?
    private var displayed: CGFloat
    private var waiting = false
    private var lastDelta: CGFloat = 0

    init(start: CGFloat, anchor: CGFloat, extent: CGFloat, slope: CGFloat,
         scale: CGFloat, height: CGFloat) {
        self.start = start
        self.anchor = anchor
        self.extent = extent
        self.slope = slope
        self.scale = scale
        self.threshold = height / 24
        displayed = start
    }

    func target(_ y: CGFloat) -> CGFloat {
        min(extent, max(0, ((start + (y - anchor) * slope) * scale).rounded() / scale))
    }

    func receive(_ y: CGFloat) { latest = y }

    func nextStep() -> Step? {
        guard let y = latest else { return nil }
        let position = target(y)
        let delta = position - displayed
        let reversed = delta * lastDelta < 0
        let fast = abs(delta) > threshold
        // Present every fine movement. A fast movement can wait at most one
        // refresh, even when the pointer stops before the next event.
        waiting = fast && !waiting && !reversed
        if !waiting {
            displayed = position
            latest = nil
        }
        lastDelta = delta
        return Step(position: position, delta: delta, move: !waiting && delta != 0,
                    fast: fast, reversed: reversed)
    }

    func track(window: NSWindow) -> CGFloat {
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                           until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            let y = event.locationInWindow.y
            if event.type == .leftMouseUp { return target(y) }
            receive(y)
        }
        return latest.map(target) ?? displayed
    }
}
