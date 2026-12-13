import AppKit

@main
enum ReaderScrollEngineTests {
    @MainActor static func main() {
        let engine = ReaderScrollEngine(start: 150, anchor: 20, extent: 3400,
                                        slope: -5, scale: 2, height: 600)
        precondition(engine.nextStep() == nil)
        precondition(engine.target(-1000) == 3400 && engine.target(500) == 0)
        precondition(engine.target(19.87) == 150.5)
        engine.receive(19.87)
        let fine = engine.nextStep()!
        precondition(!fine.fast && fine.move && fine.position == 150.5)

        engine.receive(0)
        let skip = engine.nextStep()!
        precondition(!skip.move && skip.fast)
        engine.receive(-5)
        engine.receive(-10)
        let jump = engine.nextStep()!
        precondition(jump.move && jump.fast && jump.position == 300)

        engine.receive(-30)
        precondition(!engine.nextStep()!.move)
        engine.receive(20)
        let back = engine.nextStep()!
        precondition(back.reversed && back.move && back.position == 150)

        // A stationary pointer must not leave a pending fast step undisplayed.
        engine.receive(60)
        precondition(!engine.nextStep()!.move)
        let stop = engine.nextStep()!
        precondition(stop.move && stop.position == 0)
        precondition(engine.nextStep() == nil)
        engine.receive(70)
        precondition(!engine.nextStep()!.move)
        print("PASS reader scroll bounds, rounding, fine movement, coalescing and reversal")
    }
}
