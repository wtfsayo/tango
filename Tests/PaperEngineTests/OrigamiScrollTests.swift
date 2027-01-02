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
                                  outputs: [.point(.zero), .bool(false), .size(.zero), .size(.zero)],
                                  state: nil, dt: 1.0 / 60, time: 0, valueType: .number)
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

    // MARK: Scrollaway (the Scrollaway2 component: Velocity sampled inside the bounds, summed and clipped)

    /// A Scrollaway patch run frame by frame.
    struct ScrollawayRig {
        let definition: PatchDefinition
        var state: (any Sendable)?
        var offset: Double
        var bottom: Double
        var top: Double
        var wantsNextFrame = false

        init(offset: Double = 50, bottom: Double = 0, top: Double = 500) throws {
            definition = try #require(StandardPatches.origamiScroll.first { $0.kind == "origamiScrollaway" })
            self.offset = offset
            self.bottom = bottom
            self.top = top
        }

        @discardableResult
        mutating func step(_ position: Double) -> Double {
            var ctx = EvalContext(inputs: [.number(position), .number(offset), .number(bottom), .number(top)],
                                  outputs: [.number(0)], state: state, dt: 1.0 / 60, time: 0, valueType: .number)
            definition.evaluate(&ctx)
            state = ctx.state
            wantsNextFrame = ctx.wantsNextFrame
            return ctx.outputs[0].numberValue
        }
    }

    @Test func scrollawayHidesAsThePositionFallsAndHoldsAsItRises() throws {
        // Bounds that run downward, as a scroll's negative content offset does.
        var falling = try ScrollawayRig(offset: 60, top: -2872)
        #expect(falling.step(0) == 1)
        #expect(falling.step(-7.5) == 0.9375)
        #expect(falling.step(-15) == 0.875)
        // Back up: the bar returns by as much.
        #expect(falling.step(-7.5) == 0.9375)

        // The same scroll negated, with bounds that run upward, never moves.
        var rising = try ScrollawayRig(offset: 60, top: 2872)
        #expect(rising.step(0) == 1)
        #expect(rising.step(7.5) == 1)
        #expect(rising.step(15) == 1)
        #expect(rising.step(7.5) == 0.9375)
    }

    @Test func scrollawayClipsTheDistanceButNeverThePosition() throws {
        var rig = try ScrollawayRig()
        #expect(rig.step(300) == 1)
        #expect(rig.step(200) == 0)
        // Reversing inside the bounds brings it back by the distance travelled.
        #expect(abs(rig.step(220) - 0.2) < 1e-9)
        #expect(rig.step(320) == 1)

        // Past Top Bound the position is not clipped: coming back inside counts the whole step.
        var past = try ScrollawayRig(offset: 100)
        past.step(450)
        #expect(past.step(600) == 1)
        #expect(abs(past.step(490) - 0.45) < 1e-9)
    }

    @Test func scrollawayKeepsTheLastVelocityOutsideItsBounds() throws {
        var rig = try ScrollawayRig()
        rig.step(20)
        #expect(abs(rig.step(10) - 0.9) < 1e-9)
        // Below Bottom Bound the 15-point step is not read; the 10 from before is added
        // again every frame, so it asks for frames until the distance reaches its limit.
        #expect(abs(rig.step(-5) - 0.8) < 1e-9)
        #expect(rig.wantsNextFrame)
        #expect(abs(rig.step(-5) - 0.7) < 1e-9)
        for _ in 0..<7 { rig.step(-5) }
        #expect(rig.step(-5) == 0)
        #expect(!rig.wantsNextFrame)
    }

    @Test func scrollawayNeverReadsADirectionAcrossEmptyBounds() throws {
        var rig = try ScrollawayRig(bottom: 40, top: 40)
        rig.step(0)
        #expect(rig.step(-100) == 1)
        #expect(rig.step(-200) == 1)
        #expect(!rig.wantsNextFrame)
    }

    // MARK: origami.Drag (its documented behavior, with MomentumScrollingPatch run as Origami does)

    /// A Drag patch run frame by frame.
    struct DragRig {
        let definition: PatchDefinition
        var state: (any Sendable)?
        var outputs: [Value] = [.point(.zero), .bool(false), .size(.zero), .size(.zero)]
        var settings: Value
        var start: Point2
        var dt: Double

        init(settings: [String: Value] = [:], start: Point2 = .zero, dt: Double = 1.0 / 60) throws {
            definition = try #require(StandardPatches.origamiScroll.first { $0.kind == "origamiDragPosition" })
            self.settings = .object(settings)
            self.start = start
            self.dt = dt
        }

        @discardableResult
        mutating func step(enabled: Bool = true, down: Bool = false, _ translation: Point2 = .zero, reset: Bool = false) -> Point2 {
            var context = EvalContext(
                inputs: [.bool(enabled), .point(start), .pulse(reset), settings, .bool(down), .point(translation), .point(.zero)],
                outputs: outputs, state: state, dt: dt, time: 0, valueType: .number)
            definition.evaluate(&context)
            state = context.state
            outputs = context.outputs
            return context.outputs[0].pointValue
        }

        var translation: Size2 { outputs[2].sizeValue }
        var velocity: Size2 { outputs[3].sizeValue }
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

    /// Interaction_Drag's run: 2.8125, -5.0025 a frame for 16 frames, then released.
    /// Reference frames 69..115: Position 3,-5 growing by the rounded movement, coasting
    /// from the stored position to 87,-146, with Translation and Velocity the Gesture
    /// patch's own (Velocity's vertical sign flipped) and zero on release.
    @Test func dragRoundsItsStoredPositionAndReportsGestureTranslationAndVelocity() throws {
        var rig = try DragRig(settings: ["Momentum": .number(1), "Rubber Band Friction": .number(4)],
                              dt: 0.016666667)
        rig.step()
        rig.step(down: true)
        var position = Point2.zero
        for frame in 1...16 {
            let translation = Point2(x: 2.8125 * Double(frame), y: -5.0025 * Double(frame))
            position = rig.step(down: true, translation)
            #expect(position == Point2(x: 3 * Double(frame), y: -5 * Double(frame)), "frame \(frame)")
            #expect(rig.translation == Size2(width: translation.x, height: translation.y), "frame \(frame)")
            #expect(abs(rig.velocity.width - 168.749996625) < 1e-6, "frame \(frame)")
            #expect(abs(rig.velocity.height - 300.149993997) < 1e-6, "frame \(frame)")
        }
        #expect(position == Point2(x: 48, y: -80))
        // The Interaction keeps its last translation after the lift; the release frame
        // still adds the last movement and zeroes Translation and Velocity.
        let held = Point2(x: 45, y: -80.04)
        #expect(rig.step(down: false, held) == Point2(x: 51, y: -85))
        #expect(rig.translation == .zero)
        #expect(rig.velocity == .zero)
        for _ in 0..<30 { position = rig.step(down: false, held) }
        #expect(position == Point2(x: 87, y: -146))
        #expect(rig.translation == .zero)
        #expect(rig.velocity == .zero)
    }

    @Test func translationAndVelocityStayZeroUntilTheTouchPassesFourPointsAndWhenDisabled() throws {
        var rig = try DragRig()
        rig.step()
        rig.step(down: true)
        // Under 4 points from where the finger landed: Position still follows, the outputs do not.
        #expect(rig.step(down: true, Point2(x: 2, y: 2)) == Point2(x: 2, y: 2))
        #expect(rig.translation == .zero)
        #expect(rig.velocity == .zero)
        #expect(rig.step(down: true, Point2(x: 3, y: 0)) == Point2(x: 3, y: 0))
        #expect(rig.translation == .zero)
        #expect(rig.velocity == .zero)
        // Past 4 points both jump to the full value: 7 points on in this frame, 2 up.
        #expect(rig.step(down: true, Point2(x: 10, y: -2)) == Point2(x: 10, y: -2))
        #expect(rig.translation == Size2(width: 10, height: -2))
        #expect(rig.velocity == Size2(width: 420, height: 120))
        // Disabling mid-touch reads zero and stops following the finger.
        #expect(rig.step(enabled: false, down: true, Point2(x: 50, y: -2)) == Point2(x: 10, y: -2))
        #expect(rig.translation == .zero)
        #expect(rig.velocity == .zero)
    }

    /// A touch Gesture takes while it is already away from where it landed (turned on
    /// again while held): Position does not jump, and Translation and its slop count from
    /// there (`touchInitialGlobalPosition`).
    @Test func aTouchTakenAwayFromWhereItLandedMeasuresFromWhereItWasTaken() throws {
        var rig = try DragRig()
        rig.step()
        #expect(rig.step(down: true, Point2(x: 60, y: 50)) == .zero)
        #expect(rig.translation == .zero)
        #expect(rig.step(down: true, Point2(x: 63, y: 50)) == Point2(x: 3, y: 0))
        #expect(rig.translation == .zero)
        #expect(rig.velocity == .zero)
        #expect(rig.step(down: true, Point2(x: 70, y: 50)) == Point2(x: 10, y: 0))
        #expect(rig.translation == Size2(width: 10, height: 0))
        #expect(rig.velocity == Size2(width: 420, height: 0))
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
