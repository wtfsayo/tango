import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiScrollTests {
    @Test func dragRetainsMovementAndUsesDynamicBounds() throws {
        let definition = try #require(StandardPatches.origamiScroll.first { $0.kind == "origamiDragPosition" })
        let settings: Value = .object(["Clip": .number(1), "Min X": .number(-10), "Min Y": .number(0),
                                       "Max X": .number(10), "Max Y": .number(0)])
        var context = EvalContext(inputs: [.bool(true), .point(.zero), .pulse(false), settings, .bool(true),
                                           .point(.zero), .point(.zero)],
                                  outputs: [.point(.zero), .bool(false)], state: nil, dt: 1.0 / 60, time: 0, valueType: .number)
        definition.evaluate(&context)
        var next = EvalContext(inputs: [.bool(true), .point(.zero), .pulse(false), settings, .bool(true),
                                        .point(.init(x: 30, y: 4)), .point(.zero)],
                               outputs: context.outputs, state: context.state, dt: 1.0 / 60, time: 0, valueType: .number)
        definition.evaluate(&next)
        #expect(next.outputs[0] == .point(.init(x: 10, y: 0)))
        var reset = EvalContext(inputs: [.bool(true), .point(.init(x: 4, y: 0)), .pulse(true), settings, .bool(false),
                                         .point(.zero), .point(.zero)],
                                outputs: next.outputs, state: next.state, dt: 1.0 / 60, time: 0, valueType: .number)
        definition.evaluate(&reset)
        #expect(reset.outputs[0] == .point(.init(x: 4, y: 0)))
    }

    @Test func scrollawayReversesWithinBounds() throws {
        let definition = try #require(StandardPatches.origamiScroll.first { $0.kind == "origamiScrollaway" })
        var state: (any Sendable)?
        func progress(_ position: Double) -> Double {
            var ctx = EvalContext(inputs: [.number(position), .number(50), .number(0), .number(500)],
                                  outputs: [.number(0)], state: state, dt: 1.0 / 60, time: 0, valueType: .number)
            definition.evaluate(&ctx)
            state = ctx.state
            return ctx.outputs[0].numberValue
        }
        #expect(progress(0) == 1)
        #expect(progress(100) == 0)
        #expect(abs(progress(80) - 0.2) < 1e-9)
        #expect(progress(600) == 0)
    }

    // MARK: origami.Drag (its documented behavior, with MomentumScrollingPatch run as Origami does)

    /// A Drag patch run frame by frame.
    struct DragRig {
        let definition: PatchDefinition
        var state: (any Sendable)?
        var outputs: [Value] = [.point(.zero), .bool(false)]
        var settings: Value
        var start: Point2

        init(settings: [String: Value] = [:], start: Point2 = .zero) throws {
            definition = try #require(StandardPatches.origamiScroll.first { $0.kind == "origamiDragPosition" })
            self.settings = .object(settings)
            self.start = start
        }

        @discardableResult
        mutating func step(down: Bool = false, _ translation: Point2 = .zero, reset: Bool = false) -> Point2 {
            var context = EvalContext(
                inputs: [.bool(true), .point(start), .pulse(reset), settings, .bool(down), .point(translation), .point(.zero)],
                outputs: outputs, state: state, dt: 1.0 / 60, time: 0, valueType: .number)
            definition.evaluate(&context)
            state = context.state
            outputs = context.outputs
            return context.outputs[0].pointValue
        }
    }

    @Test func dragsAddUpAndAFreshTouchNeverJumps() throws {
        var rig = try DragRig()
        rig.step()
        // 30 right and 10 down: the first frame of a touch counts nothing.
        rig.step(down: true)
        #expect(rig.step(down: true, Point2(x: 30, y: 10)) == Point2(x: 30, y: 10))
        #expect(rig.step() == Point2(x: 30, y: 10))
        rig.step()
        // The next touch lands wherever, and moving 5 left from there is what counts.
        rig.step(down: true)
        #expect(rig.step(down: true, Point2(x: -5, y: 0)) == Point2(x: 25, y: 10))
    }

    @Test func clippingHidesTheOverdragButTheLayerStaysUnderTheFingerUntilANewTouch() throws {
        var rig = try DragRig(
            settings: ["Clip": .number(1), "Min X": .number(0), "Max X": .number(300), "Min Y": .number(0), "Max Y": .number(0)],
            start: Point2(x: 250, y: 0))
        rig.step()
        rig.step(down: true)
        // 250 to 400 stops at the edge; 50 back in the same touch is still at the edge.
        #expect(rig.step(down: true, Point2(x: 150, y: 0)).x == 300)
        #expect(rig.step(down: true, Point2(x: 100, y: 0)).x == 300)
        #expect(rig.step(down: true, Point2(x: 40, y: 0)).x == 290)
        rig.step()
        // A new touch begins from where the layer was seen, 290, not from 340.
        rig.step(down: true)
        #expect(rig.step(down: true, Point2(x: -20, y: 0)).x == 270)
    }

    @Test func momentumCoastsByTheReleaseSpeedOverFriction() throws {
        // 10 points a frame is 600 a second; friction 8 carries it 600 / 8 = 75 points on.
        var rig = try DragRig(settings: ["Momentum": .number(1), "Rubber Band Friction": .number(8)])
        rig.step()
        rig.step(down: true)
        var position = Point2.zero
        for frame in 1...10 { position = rig.step(down: true, Point2(x: 10 * Double(frame), y: 0)) }
        #expect(position == Point2(x: 100, y: 0))
        for _ in 0..<600 { position = rig.step() }
        #expect(abs(position.x - 175) < 0.01)
        #expect(position.y == 0)
        // Quiet: the patch asks for no more frames.
        var done = EvalContext(inputs: [.bool(true), .point(.zero), .pulse(false), rig.settings, .bool(false), .point(.zero), .point(.zero)],
                               outputs: rig.outputs, state: rig.state, dt: 1.0 / 60, time: 0, valueType: .number)
        rig.definition.evaluate(&done)
        #expect(!done.wantsNextFrame)
    }

    @Test func aTouchThatStopsBeforeItLiftsLeavesNoMomentum() throws {
        var rig = try DragRig(settings: ["Momentum": .number(1)])
        rig.step()
        rig.step(down: true)
        var position = Point2.zero
        for frame in 1...10 { position = rig.step(down: true, Point2(x: 10 * Double(frame), y: 0)) }
        for _ in 0..<12 { position = rig.step(down: true, Point2(x: 100, y: 0)) }
        let held = position
        for _ in 0..<120 { position = rig.step() }
        // The speed is averaged over the frames, so the last few that did not move dilute it
        // to almost nothing: under a point of coasting.
        #expect(abs(position.x - held.x) < 1)
    }

    @Test func resetWithMomentumSpringsBackToStartAndHoldsThere() throws {
        var rig = try DragRig(settings: ["Momentum": .number(1)], start: Point2(x: 10, y: 20))
        rig.step()
        rig.step(down: true)
        for frame in 1...10 { rig.step(down: true, Point2(x: 10 * Double(frame), y: 5 * Double(frame))) }
        for _ in 0..<300 { rig.step() }
        #expect(rig.step().x > 100)
        var position = rig.step(reset: true)
        for _ in 0..<600 { position = rig.step() }
        #expect(position == Point2(x: 10, y: 20))
    }
}
