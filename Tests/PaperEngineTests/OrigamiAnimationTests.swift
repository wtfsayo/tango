import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Expected numbers come from Origami's engine: its own tests (`xplat/diamond/Engine/EngineTests`)
/// or its algorithms compiled as C++ (`pop_extras.cpp`, `BouncyPatch.cpp`, `spring_solver.h`,
/// `analytic_spring_solver.h`) and run at 60 frames a second.
@Suite struct OrigamiAnimationTests {
    /// Runs a patch as the runtime does: on its first frame, when an input changes, a pulse
    /// arrives or it asked for the next frame.
    struct Driver {
        let definition: PatchDefinition
        let type: PortType
        var outputs: [Value]
        var state: (any Sendable)?
        var last: [Value]?
        var wants = false
        var time = 0.0
        var evaluations = 0

        init(_ kind: String, _ type: PortType = .number) throws {
            definition = try #require(StandardPatches.origamiAnimation.first { $0.kind == kind })
            self.type = type
            let ports = PatchRegistry.standard.ports(for: PatchNode(kind: kind, valueType: type))
            outputs = ports.outputs.map(\.defaultValue)
        }

        @discardableResult
        mutating func frame(_ inputs: [Value], dt: Double) -> Value {
            time += dt
            defer { last = inputs }
            guard last == nil || wants || inputs.contains(where: \.pulseValue) || last! != inputs else { return outputs[0] }
            var context = EvalContext(inputs: inputs, outputs: outputs, state: state, dt: dt, time: time, valueType: type)
            definition.evaluate(&context)
            outputs = context.outputs
            state = context.state
            wants = context.wantsNextFrame
            evaluations += 1
            return outputs[0]
        }
    }

    @Test func transitionPassesThroughEndpointsWithoutClippingOvershoot() throws {
        let definition = try #require(PatchRegistry.standard.definition("origamiTransition"))
        func transition(_ progress: Double, _ start: Double, _ end: Double) -> Value {
            var context = EvalContext(inputs: [.number(progress), .number(start), .number(end)],
                                      outputs: [.number(0)], state: nil, dt: 0, time: 0, valueType: .number)
            definition.evaluate(&context)
            return context.outputs[0]
        }
        let epsilon = Double.ulpOfOne
        #expect(transition(epsilon / 2, 0, 1) == .number(0))
        #expect(transition(epsilon, 0, 1) == .number(epsilon))
        #expect(transition(1 - 1.5 * epsilon, 1e20, 7) == .number(7))
        #expect(transition(1 + epsilon, 1e20, 7) == .number(7))
        #expect(transition(-0.5, 10, 30) == .number(0))
        #expect(transition(2, 0, .greatestFiniteMagnitude) == .number(.greatestFiniteMagnitude))
    }

    @Test func onlyColorTransitionsClampAndTheyBlendInTheSourceSpace() throws {
        let transition = try #require(PatchRegistry.standard.definition("origamiTransition"))
        let vector = try #require(PatchRegistry.standard.definition("transition4D"))
        let space = OrigamiColorSpace.displayP3
        let red = space.color(fromSource: .init(red: 1, green: 0, blue: 0, alpha: -1))
        let blue = space.color(fromSource: .init(red: 0, green: 0, blue: 1, alpha: 1))
        var color = EvalContext(inputs: [.number(0.5), .color(red), .color(blue), .text(space.rawValue)],
                                outputs: [.color(.clear)], state: nil, dt: 0, time: 0, valueType: .color)
        transition.evaluate(&color)
        #expect(color.outputs[0] == .color(space.color(fromSource: .init(red: 0.5, green: 0, blue: 0.5, alpha: 0.5))))
        color = EvalContext(inputs: [.number(0), .color(red), .color(blue), .text(space.rawValue)],
                            outputs: color.outputs, state: nil, dt: 0, time: 0, valueType: .color)
        transition.evaluate(&color)
        #expect(color.outputs[0] == .color(red))
        var raw = EvalContext(inputs: [.number(0.5), .array([1, 0, 0, -1].map(Value.number)),
                                       .array([0, 0, 1, 1].map(Value.number))],
                              outputs: [.array([])], state: nil, dt: 0, time: 0, valueType: .array)
        vector.evaluate(&raw)
        #expect(raw.outputs[0] == .array([0.5, 0, 0.5, 0].map(Value.number)))
    }

    @Test func vectorTransitionsRoundBeforeAddingTheStart() throws {
        let transition = try #require(PatchRegistry.standard.definition("origamiTransition"))
        var point = EvalContext(inputs: [.number(0.7511111064888889), .point(.init(x: 150, y: 150)),
                                         .point(.init(x: 375, y: 667))],
                                outputs: [.point(.zero)], state: nil, dt: 0, time: 0, valueType: .point)
        transition.evaluate(&point)
        #expect(point.outputs[0] == .point(.init(x: 318.99999895999997, y: 538.3244420547555)))

        let spatial = try #require(PatchRegistry.standard.definition("transition3D"))
        let zero = Value.array([.number(0), .number(0), .number(0)])
        var position = EvalContext(inputs: [.number(0.8711111086222223), .array([.number(25.5), .number(84.5), .number(0)]), zero],
                                   outputs: [zero], state: nil, dt: 0, time: 0, valueType: .array)
        spatial.evaluate(&position)
        #expect(position.outputs[0] == .array([.number(3.28666673013333), .number(10.891111321422215), .number(0)]))
    }

    // MARK: Pop Animation

    @Test func popSpringMatchesOrigamisConversion() {
        // bouncy_patch_tests.mm testConversion.
        let a = OrigamiAnimation.popSpring(speed: 12, bounciness: 4)
        #expect(abs(a.tension - 342.10058823529414) < 1e-9 && abs(a.friction - 30.486979648244255) < 1e-9)
        let b = OrigamiAnimation.popSpring(speed: 3, bounciness: 0)
        #expect(abs(b.tension - 150.93264705882353) < 1e-9 && abs(b.friction - 21.435387287591595) < 1e-9)
        let dismissal = OrigamiAnimation.popSpring(speed: 11.5, bounciness: 0)
        #expect(dismissal.friction == 36.32561992581812)
        let inverse = OrigamiAnimation.popSettings(tension: a.tension, friction: a.friction)
        #expect(abs(inverse.bounciness - 4) < 1e-9 && abs(inverse.speed - 12) < 1e-9)
    }

    @Test func popAnimationStartsOnItsNumberAndFollowsOrigamisTrajectory() throws {
        var pop = try Driver("origamiPopAnimation")
        let dt = 1.0 / 60
        #expect(pop.frame([.number(0), .number(5), .number(10)], dt: 0) == .number(0))
        // From the C++ of BouncyPatch.cpp: eight Euler steps a frame, then the snap.
        let expected: [Int: Double] = [1: 3.2476576409313243, 2: 11.926267870292405, 6: 59.779675976988948,
                                       12: 97.43793126589749, 20: 101.63221544364575, 40: 99.981865459598097]
        var settled = 0
        for frame in 1...200 {
            let value = pop.frame([.number(100), .number(5), .number(10)], dt: dt).numberValue
            if let want = expected[frame] { #expect(abs(value - want) < 1e-9, "frame \(frame)") }
            if !pop.wants { settled = frame; #expect(value == 100); break }
        }
        #expect(settled == 80)
    }

    @Test func popAnimationSpringsEachComponentOfAPoint() throws {
        var pop = try Driver("origamiPopAnimation", .point)
        pop.frame([.point(.zero), .number(5), .number(10)], dt: 0)
        let first = pop.frame([.point(Point2(x: 100, y: 100)), .number(5), .number(10)], dt: 1.0 / 60).pointValue
        #expect(abs(first.x - 3.2476576409313243) < 1e-9 && first.x == first.y)
        while pop.wants { pop.frame([.point(Point2(x: 100, y: 100)), .number(5), .number(10)], dt: 1.0 / 60) }
        #expect(pop.outputs[0] == .point(Point2(x: 100, y: 100)))
    }

    @Test func popAnimationFusesANumbersArithmeticButNotAVectors() throws {
        // Origami 2.1.337 captures at its replay frame time of 0.016666667 seconds: Component_Visual
        // Blur (speed 10, bounciness 5) and Animation_States (speed 22, bounciness 11) spring a
        // number from 0 to 1; Animation_Options springs a point from (0.5, 1) to (0, 0.5). Rounding
        // each product of a number on its own misses by one or two units in the last place;
        // fusing a point's components misses by up to three.
        let dt = 0.016666667
        for (speed, bounciness, frames) in [(10.0, 5.0, [0.032476577632985774, 0.11926268281875718, 0.23464180382961819]),
                                            (22.0, 11.0, [0.06016904776290813, 0.218891701781228, 0.42176322422341767])] {
            var pop = try Driver("origamiPopAnimation")
            pop.frame([.number(0), .number(bounciness), .number(speed)], dt: 0)
            for want in frames {
                #expect(pop.frame([.number(1), .number(bounciness), .number(speed)], dt: dt) == .number(want), "speed \(speed)")
            }
        }
        var point = try Driver("origamiPopAnimation", .point)
        point.frame([.point(Point2(x: 0.5, y: 1)), .number(5), .number(10)], dt: 0)
        for _ in 1..<10 { point.frame([.point(Point2(x: 0, y: 0.5)), .number(5), .number(10)], dt: dt) }
        #expect(point.frame([.point(Point2(x: 0, y: 0.5)), .number(5), .number(10)], dt: dt)
                == .point(Point2(x: 0.04800425998097149, y: 0.5480042599809715)))
    }

    // MARK: Pop Switch

    private func popInputs(start: Double = 100, end: Double = -100, flip: Bool = false,
                           turnOn: Bool = false, turnOff: Bool = false, hold: Bool = false,
                           drag: Double = 0, bounciness: Double = 1, speed: Double = 9,
                           enabled: Bool = true) -> [Value] {
        [.number(start), .number(end), .pulse(flip), .pulse(turnOn), .pulse(turnOff),
         .bool(hold), .number(drag), .number(bounciness), .number(speed), .bool(enabled)]
    }

    @Test func popSwitchFollowsOrigamisDragReleaseAndSpringTrajectory() throws {
        var pop = try Driver("origamiPopSwitch")
        let dt = 1.0 / 60
        #expect(pop.frame(popInputs(), dt: 0) == .number(100))
        #expect(pop.outputs[1] == .number(0) && pop.outputs[2] == .bool(false))
        // The first active frame grabs without moving; the next adds the gesture delta.
        #expect(pop.frame(popInputs(hold: true, drag: 0), dt: dt) == .number(100))
        #expect(pop.frame(popInputs(hold: true, drag: -20), dt: dt) == .number(80))
        #expect(abs(pop.outputs[1].numberValue - 0.1) < 1e-12)
        #expect(pop.frame(popInputs(hold: true, drag: -60), dt: dt) == .number(40))
        #expect(pop.outputs[2] == .bool(false))
        // Release coasts one frame with the sampled velocity, then the spring starts.
        #expect(pop.frame(popInputs(hold: false, drag: -60), dt: dt) == .number(6.938893903907228e-17))
        #expect(pop.outputs[2] == .bool(true) && abs(pop.outputs[1].numberValue - 0.5) < 1e-12)
        let firstSpring = pop.frame(popInputs(hold: false, drag: -60), dt: dt).numberValue
        #expect(abs(firstSpring - (-34.56922113389399)) < 1e-9)
        var overshoot = 0.0
        var settled = false
        for _ in 0..<120 {
            let value = pop.frame(popInputs(hold: false, drag: -60), dt: dt).numberValue
            overshoot = max(overshoot, -100 - value)
            if !pop.wants {
                settled = true
                // The settling frame publishes the integrated position, not the snapped state.
                #expect(value == -99.9999971007386)
                #expect(pop.outputs[1] == .number((value - 100) / -200) && pop.outputs[2] == .bool(true))
                break
            }
        }
        #expect(settled && overshoot > 1)
        #expect(pop.frame(popInputs(drag: -60), dt: dt) == .number(-99.9999971007386))
        #expect(pop.frame(popInputs(drag: 0), dt: dt) == .number(-100))
        #expect(!pop.wants)
    }

    @Test func popSwitchMatchesMomentumScrollingSubstepRounding() throws {
        let dt = 0.016666667
        // Replay the overscrolled tail of Interaction_Swipe and Interaction_Pinch.
        // Slip halves deltas after the first sample, then release coasts for one frame.
        for (end, bounce, speed, drags, frames) in [
            (150.0, 1.0, 9.0, [-60.0, -67.5],
             [-67.5, -68.46326098348007, -64.81660482338947, -58.69487027582283, -51.50034710538978, -44.12013247433585]),
            (90.0, 5.0, 10.0, [-355.4260787400991, -345.0685828218625, -336.8014094863519],
             [-341.4575767997885, -326.5705964236515, -294.7822083857409, -254.42229339334224, -211.3722855486587]),
        ] {
            var pop = try Driver("origamiPopSwitch")
            func inputs(_ hold: Bool, _ drag: Double) -> [Value] {
                popInputs(start: 0, end: end, hold: hold, drag: drag, bounciness: bounce, speed: speed)
            }
            pop.frame(inputs(false, 0), dt: 0)
            pop.frame(inputs(true, 0), dt: dt)
            for drag in drags { pop.frame(inputs(true, drag), dt: dt) }
            for value in frames {
                #expect(pop.frame(inputs(false, 0), dt: dt) == .number(value))
                #expect(pop.outputs[1] == .number(value / end))
            }
        }

        // Release from rest toward zero as in Layer_Swipe Menu and Layer_Bottom Sheet.
        for (start, frames) in [
            (-112.461477813778, [-109.12954084073887, -100.46671164401715, -89.21514354441202, -77.13973269057466]),
            (126.14672649727414, [122.40933170027436, 112.69233734260663, 100.07158478521445]),
        ] {
            var pop = try Driver("origamiPopSwitch")
            pop.frame(popInputs(start: start, end: 0), dt: 0)
            pop.frame(popInputs(start: start, end: 0, flip: true), dt: dt)
            for value in frames {
                #expect(pop.frame(popInputs(start: start, end: 0), dt: dt) == .number(value))
            }
        }
    }

    @Test func popSwitchReversedStopsAndFlickChoice() throws {
        let dt = 1.0 / 60
        // Stops increasing from 0 to 100 still drag, decide and settle in the right direction.
        var reversed = try Driver("origamiPopSwitch")
        #expect(reversed.frame(popInputs(start: 0, end: 100), dt: 0) == .number(0))
        reversed.frame(popInputs(start: 0, end: 100, hold: true, drag: 0), dt: dt)
        #expect(reversed.frame(popInputs(start: 0, end: 100, hold: true, drag: 20), dt: dt) == .number(20))
        #expect(reversed.frame(popInputs(start: 0, end: 100, hold: true, drag: 50), dt: dt) == .number(50))
        #expect(reversed.frame(popInputs(start: 0, end: 100, hold: false, drag: 50), dt: dt) == .number(80))
        #expect(reversed.outputs[2] == .bool(true) && abs(reversed.outputs[1].numberValue - 0.8) < 1e-12)
        while reversed.wants { reversed.frame(popInputs(start: 0, end: 100, hold: false, drag: 50), dt: dt) }
        #expect(reversed.outputs[0] == .number(99.99999682163126))
        #expect(reversed.outputs[1] == .number(99.99999682163126 / 100))

        // At 25% a flick toward End Value switches on; the same position released still stays off.
        var flick = try Driver("origamiPopSwitch")
        flick.frame(popInputs(), dt: 0)
        flick.frame(popInputs(hold: true, drag: 0), dt: dt)
        flick.frame(popInputs(hold: true, drag: -10), dt: dt)
        flick.frame(popInputs(hold: true, drag: -30), dt: dt)
        #expect(flick.frame(popInputs(hold: true, drag: -50), dt: dt) == .number(50))
        #expect(flick.outputs[2] == .bool(false))
        #expect(flick.frame(popInputs(hold: false, drag: -50), dt: dt) == .number(30))
        #expect(flick.outputs[2] == .bool(true))

        var still = try Driver("origamiPopSwitch")
        still.frame(popInputs(), dt: 0)
        still.frame(popInputs(hold: true, drag: 0), dt: dt)
        still.frame(popInputs(hold: true, drag: -10), dt: dt)
        still.frame(popInputs(hold: true, drag: -30), dt: dt)
        still.frame(popInputs(hold: true, drag: -50), dt: dt)
        for _ in 0..<4 { #expect(still.frame(popInputs(hold: true, drag: -50), dt: dt) == .number(50)) }
        #expect(abs(still.outputs[1].numberValue - 0.25) < 1e-12 && still.outputs[2] == .bool(false))
        #expect(still.frame(popInputs(hold: false, drag: -50), dt: dt) == .number(48.75))
        #expect(still.outputs[2] == .bool(false))
    }

    @Test func popSwitchLatchesTargetAfterIntegratingThePriorFrame() throws {
        var pop = try Driver("origamiPopSwitch")
        let dt = 1.0 / 60
        pop.frame(popInputs(), dt: 0)
        // The flip frame still integrates with the old target and coefficients.
        #expect(pop.frame(popInputs(flip: true), dt: dt) == .number(100))
        #expect(pop.outputs[2] == .bool(true))
        let firstMove = pop.frame(popInputs(), dt: dt).numberValue
        #expect(abs(firstMove - 94.07452771663918) < 1e-9)

        // Flip wins over Turn On, which wins over Turn Off.
        var pulses = try Driver("origamiPopSwitch")
        pulses.frame(popInputs(), dt: 0)
        pulses.frame(popInputs(flip: true, turnOn: true, turnOff: true), dt: dt)
        #expect(pulses.outputs[2] == .bool(true))
        pulses.frame(popInputs(turnOff: true), dt: dt)
        #expect(pulses.outputs[2] == .bool(false))
        pulses.frame(popInputs(turnOn: true, turnOff: true), dt: dt)
        #expect(pulses.outputs[2] == .bool(true))
    }

    @Test func tapReversesPopSwitchDuringOvershoot() throws {
        let dt = 1.0 / 60
        for initiallyOn in [false, true] {
            var pop = try Driver("origamiPopSwitch")
            pop.frame(popInputs(turnOn: initiallyOn), dt: 0)
            pop.frame(popInputs(flip: true), dt: dt)
            func beyondTarget(_ value: Value) -> Bool {
                initiallyOn ? value.numberValue < 0 : value.numberValue > 1
            }
            for _ in 0..<60 {
                pop.frame(popInputs(), dt: dt)
                if beyondTarget(pop.outputs[1]) { break }
            }
            pop.frame(popInputs(), dt: dt)
            try #require(beyondTarget(pop.outputs[1]))
            pop.frame(popInputs(turnOn: initiallyOn, turnOff: !initiallyOn), dt: dt)
            #expect(pop.outputs[2] == .bool(initiallyOn))
            for _ in 0..<120 { pop.frame(popInputs(), dt: dt) }
            #expect(!pop.wants)
            #expect(pop.outputs[1] == .number(initiallyOn ? 1.0000000020295525 : -2.029552561566561e-9))
        }
    }

    @Test func popSwitchEqualStopsMoveFreelyAndReturnWithZeroProgress() throws {
        var pop = try Driver("origamiPopSwitch")
        let dt = 1.0 / 60
        #expect(pop.frame(popInputs(start: 50, end: 50), dt: 0) == .number(50))
        pop.frame(popInputs(start: 50, end: 50, hold: true, drag: 0), dt: dt)
        #expect(pop.frame(popInputs(start: 50, end: 50, hold: true, drag: 20), dt: dt) == .number(70))
        // Past the equal stops the drag moves at half speed.
        #expect(pop.frame(popInputs(start: 50, end: 50, hold: true, drag: 40), dt: dt) == .number(80))
        #expect(pop.outputs[1] == .number(0) && pop.outputs[2] == .bool(false))
        while pop.wants { pop.frame(popInputs(start: 50, end: 50, hold: false, drag: 40), dt: dt) }
        #expect(pop.outputs[0] == .number(49.99999772470767) && pop.outputs[1] == .number(0))
        // Flip still changes On / Off when the stops are equal.
        pop.frame(popInputs(start: 50, end: 50, flip: true), dt: dt)
        #expect(pop.outputs[2] == .bool(true))
    }

    // MARK: Classic Animation

    @Test func classicCurvesAreOrigamis() {
        // Penner's equations as easing_functions.h writes them, from 2 to −3.
        let expected: [[Double]] = [
            [1.5, 0.75, -0.5, -1.75, -2.5],
            [1.95, 1.6875, 0.75, -0.8125, -2.0499999999999998],
            [1.05, -0.1875, -1.75, -2.6875, -2.9500000000000002],
            [1.8999999999999999, 1.375, -0.5, -2.375, -2.9000000000000004],
            [1.9950000000000001, 1.921875, 1.375, -0.109375, -1.6450000000000005],
            [0.64500000000000046, -0.890625, -2.375, -2.921875, -2.9950000000000001],
            [1.98, 1.6875, -0.5, -2.6875, -2.9800000000000004],
            [1.9951124144672532, 1.9772392265420704, 1.8484848484848484, 1.1201400978311038, -0.49755620723362703],
            [-0.50244379276637341, -2.1201400978311034, -2.8484848484848486, -2.9772392265420704, -2.9951124144672532],
            [1.9926686217008798, 1.9242424242424243, -0.5, -2.9242424242424243, -2.9926686217008798],
            [1.9384417029756893, 1.6193976625564339, 0.53553390593273775, -1.086582838174551, -2.217827674798845],
            [1.2178276747988457, 0.086582838174551036, -1.5355339059327373, -2.6193976625564339, -2.9384417029756893],
            [1.8776412907378839, 1.2677669529663689, -0.49999999999999956, -2.2677669529663689, -2.8776412907378841],
        ]
        for (curve, values) in expected.enumerated() {
            for (percent, want) in zip([0.1, 0.25, 0.5, 0.75, 0.9], values) {
                #expect(abs(OrigamiAnimation.ease(curve, 2, -3, percent) - want) < 1e-12, "curve \(curve) at \(percent)")
            }
            #expect(OrigamiAnimation.ease(curve, 2, -3, 0) == 2 && OrigamiAnimation.ease(curve, 2, -3, 1) == -3)
        }
        // An unknown curve is linear.
        #expect(OrigamiAnimation.ease(13, 0, 1, 0.3) == 0.3 && OrigamiAnimation.ease(-1, 0, 1, 0.3) == 0.3)
    }

    @Test func classicQuadraticInFusesOnlyTheFinalScalarProduct() throws {
        var classic = try Driver("origamiClassicAnimation")
        classic.frame([.number(0.7), .number(1), .number(1)], dt: 0)
        let target: [Value] = [.number(0), .number(1), .number(1)]
        classic.frame(target, dt: 0)
        // (total * percent) is rounded before the fused multiply-add in easeQuadraticIn.
        #expect(classic.frame(target, dt: 0.9).numberValue == 0.13299999999999992)
        #expect(OrigamiAnimation.ease(1, 0.7, 0, 0.9) == 0.1329999999999999)
    }

    @Test func classicAnimationRestartsOnItsFirstFrameAndEasesOverTheDuration() throws {
        // classic_animation_patch_tests.mm testCurveLinear: ten frames a second, one second.
        var classic = try Driver("origamiClassicAnimation")
        for _ in 0..<10 { classic.frame([.number(0), .number(1), .number(0)], dt: 0.1) }
        #expect(classic.outputs[0] == .number(0))
        for tenth in 0...10 {
            let value = classic.frame([.number(1), .number(1), .number(0)], dt: 0.1).numberValue
            #expect(abs(value - Double(tenth) / 10) < 1e-5, "frame \(tenth)")
        }
        #expect(classic.outputs[0] == .number(1) && !classic.wants)
    }

    @Test func classicAnimationHoldsWhileItsNumberKeepsChanging() throws {
        var classic = try Driver("origamiClassicAnimation")
        classic.frame([.number(0), .number(0.25), .number(2)], dt: 0)
        for step in 1...5 {
            #expect(classic.frame([.number(Double(step) * 10), .number(0.25), .number(2)], dt: 1.0 / 60) == .number(0))
        }
        // Once the number stays, it eases from where it was along Quadratic Out.
        let value = classic.frame([.number(50), .number(0.25), .number(2)], dt: 1.0 / 60).numberValue
        let percent = (1.0 / 60) / 0.25
        #expect(abs(value - OrigamiAnimation.ease(2, 0, 50, percent)) < 1e-9)
    }

    @Test func classicAnimationEasesAPointAndJumpsWithoutDuration() throws {
        var classic = try Driver("origamiClassicAnimation", .point)
        classic.frame([.point(Point2(x: 1, y: 0)), .number(1), .number(0)], dt: 0.1)
        classic.frame([.point(Point2(x: 1, y: 1)), .number(1), .number(0)], dt: 0.1)
        let mid = classic.frame([.point(Point2(x: 1, y: 1)), .number(1), .number(0)], dt: 0.1).pointValue
        #expect(mid.x == 1 && abs(mid.y - 0.1) < 1e-9)
        var instant = try Driver("origamiClassicAnimation")
        instant.frame([.number(0), .number(-1), .number(0)], dt: 0.1)
        #expect(instant.frame([.number(4), .number(-1), .number(0)], dt: 0.1) == .number(4) && !instant.wants)
    }

    // MARK: Repeating Animation

    private func repeating(_ frames: Int, duration: (Int) -> Double = { _ in 0.5 }, enabled: (Int) -> Bool = { _ in true },
                           reset: Int? = nil, curve: Double = 0, mirrored: Bool = true) throws -> [Double] {
        var driver = try Driver("origamiRepeatingAnimation")
        return (0...frames).map { frame in
            driver.frame([.bool(enabled(frame)), .number(duration(frame)), .number(curve), .bool(mirrored), .pulse(frame == reset)],
                         dt: 0.1).numberValue
        }
    }

    private func expectClose(_ values: [Double], _ expected: [Double]) {
        #expect(values.count == expected.count)
        for (index, (value, want)) in zip(values, expected).enumerated() { #expect(abs(value - want) < 1e-5, "frame \(index)") }
    }

    @Test func repeatingAnimationMirrorsPausesResetsAndRestartsLikeOrigami() throws {
        // repeating_motion_patch_tests.mm, ten frames a second.
        try expectClose(repeating(10), [0, 0.2, 0.4, 0.6, 0.8, 1, 0.8, 0.6, 0.4, 0.2, 0])
        try expectClose(repeating(10, enabled: { $0 < 4 || $0 >= 6 }), [0, 0.2, 0.4, 0.6, 0.6, 0.6, 0.6, 0.8, 1, 0.8, 0.6])
        try expectClose(repeating(10, reset: 5), [0, 0.2, 0.4, 0.6, 0.8, 0, 0.2, 0.4, 0.6, 0.8, 1])
        try expectClose(repeating(10, duration: { $0 < 4 ? 0.5 : 1 }), [0, 0.2, 0.4, 0.6, 0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6])
        try expectClose(repeating(10, duration: { _ in -1 }), Array(repeating: 0, count: 11))
        try expectClose(repeating(10, duration: { _ in 0 }), Array(repeating: 0, count: 11))
        try expectClose(repeating(10, duration: { _ in 1 }, enabled: { _ in false }), Array(repeating: 0, count: 11))
    }

    @Test func repeatingAnimationStartsOverWhenNotMirroredAndUsesItsCurve() throws {
        try expectClose(repeating(7, mirrored: false), [0, 0.2, 0.4, 0.6, 0.8, 1, 0.2, 0.4])
        let eased = try repeating(3, duration: { _ in 1 }, curve: 3)
        #expect(abs(eased[2] - OrigamiAnimation.ease(3, 0, 1, 0.2)) < 1e-9)
    }

    // MARK: Delay

    private func delay(_ inputs: [Double], durations: [Double], style: Double) throws -> [Double] {
        // delay_patch_tests.mm: one frame a second, after a first frame with no duration.
        var driver = try Driver("origamiDelay")
        driver.frame([.number(0), .number(0), .number(style)], dt: 1)
        return zip(inputs, durations).map { driver.frame([.number($0), .number($1), .number(style)], dt: 1).numberValue }
    }

    @Test func delayQueuesEachChangeAndReadsTheDurationWhenItLeaves() throws {
        #expect(try delay([5, 5, 5, 5, 5, 5], durations: Array(repeating: 3, count: 6), style: 0) == [0, 0, 0, 5, 5, 5])
        #expect(try delay([5, 10, 10, 1, 1, 1], durations: Array(repeating: 2, count: 6), style: 0) == [0, 0, 5, 10, 10, 1])
        #expect(try delay([5, 5, 5, 5, 5, 5], durations: [3, 3, 3, 4, 4, 4], style: 0) == [0, 0, 0, 0, 5, 5])
        #expect(try delay([-5, -6, -4, -4, -4, -5], durations: Array(repeating: 2, count: 6), style: 1) == [-5, -6, -6, -6, -4, -5])
        #expect(try delay([5, 6, 4, 4, 4, 5], durations: Array(repeating: 2, count: 6), style: 2) == [5, 6, 6, 6, 4, 5])
    }

    @Test func delayWaitsWithItsFirstValueAndReleasesOneChangePerFrame() throws {
        var driver = try Driver("origamiDelay", .bool)
        #expect(driver.frame([.bool(true), .number(0.5), .number(0)], dt: 0) == .bool(false))
        driver.frame([.bool(true), .number(0.5), .number(0)], dt: 0.25)
        #expect(driver.frame([.bool(true), .number(0.5), .number(0)], dt: 0.25) == .bool(true))
        #expect(!driver.wants)

        var burst = try Driver("origamiDelay")
        burst.frame([.number(1), .number(0), .number(0)], dt: 0.1)
        burst.frame([.number(2), .number(1), .number(0)], dt: 0.1)
        burst.frame([.number(3), .number(1), .number(0)], dt: 0.1)
        // Both are due by now; the second leaves a frame after the first.
        #expect(burst.frame([.number(3), .number(0), .number(0)], dt: 0.1) == .number(2))
        #expect(burst.frame([.number(3), .number(0), .number(0)], dt: 0.1) == .number(3))
    }

    // MARK: Smooth Value

    @Test func smoothValueKeepsItsHysteresisEachFrameFromZero() throws {
        var smooth = try Driver("origamiSmoothValue")
        // It starts at zero, not at its value.
        #expect(abs(smooth.frame([.number(1), .number(0.8), .number(-1), .bool(false)], dt: 1.0 / 60).numberValue - 0.2) < 1e-12)
        #expect(abs(smooth.frame([.number(1), .number(0.8), .number(-1), .bool(false)], dt: 1.0 / 60).numberValue - 0.36) < 1e-12)
        // Falling uses its own share; frame length does not matter.
        let falling = smooth.frame([.number(0), .number(0.8), .number(0.5), .bool(false)], dt: 1).numberValue
        #expect(abs(falling - 0.18) < 1e-12)
        #expect(smooth.frame([.number(0), .number(0.8), .number(0.5), .bool(true)], dt: 1) == .number(0))
        var settles = try Driver("origamiSmoothValue")
        for _ in 0..<400 { settles.frame([.number(123.4), .number(0.8), .number(-1), .bool(false)], dt: 1.0 / 60) }
        #expect(settles.outputs[0] == .number(123.4) && !settles.wants)
    }

    // MARK: Springs

    @Test func tensionSpringStepsAMillisecondAtATime() throws {
        var spring = try Driver("origamiSpringAnimation")
        let settings: [Value] = [.number(1), .number(130.5), .number(18.85), .bool(false), .number(0)]
        spring.frame([.number(0)] + settings, dt: 0)
        // From the C++ of spring_solver.h, its fractional remainder carried across frames.
        let expected: [Int: Double] = [1: 1.4521185826984606, 2: 5.46140108739732, 6: 33.224740162236358,
                                       20: 96.532710888007358, 60: 99.989654798254563, 110: 100.00000287514069]
        var settled = 0
        for frame in 1...300 {
            let value = spring.frame([.number(100)] + settings, dt: 1.0 / 60).numberValue
            if let want = expected[frame] { #expect(abs(value - want) < 1e-9, "frame \(frame)") }
            if !spring.wants { settled = frame; break }
        }
        #expect(settled == 112 && spring.outputs[0] == .number(100))
    }

    @Test func tensionSpringFollowsAGestureAndLeavesWithItsVelocity() throws {
        var spring = try Driver("origamiSpringAnimation")
        spring.frame([.number(0), .number(1), .number(130.5), .number(18.85), .bool(true), .number(0)], dt: 0)
        #expect(spring.frame([.number(40), .number(1), .number(130.5), .number(18.85), .bool(true), .number(-500)], dt: 1.0 / 60) == .number(40))
        // Its velocity is the distance to go's: −500 carries the value past its number.
        let released = spring.frame([.number(40), .number(1), .number(130.5), .number(18.85), .bool(false), .number(-500)], dt: 1.0 / 60)
        #expect(released.numberValue > 40)
    }

    @Test func fluidHandoffUsesLastActiveVelocityAndSeparatesEqualityFromRest() throws {
        var fluid = try Driver("origamiFluidSpring")
        func inputs(_ active: Bool, _ speed: Double, response: Double = 0.5) -> [Value] {
            [.number(20), .number(response), .number(1), .bool(active), .number(speed)]
        }
        // New items start settled even when the gesture is already active.
        fluid.frame(inputs(true, 400), dt: 0)
        #expect(fluid.outputs == [.number(20), .bool(true)])
        fluid.frame(inputs(false, 400), dt: 0.02)
        #expect(!fluid.wants && fluid.outputs[0] == .number(20))

        fluid.frame(inputs(true, -200), dt: 0)
        #expect(fluid.outputs == [.number(20), .bool(false)] && !fluid.wants)
        fluid.frame(inputs(true, 800), dt: 0.01)
        fluid.frame(inputs(false, 0), dt: 0)
        #expect(fluid.outputs == [.number(20), .bool(true)] && fluid.wants)
        let released = fluid.frame(inputs(false, -900), dt: 0.05).numberValue
        #expect(abs(released - (20 + 40 * exp(-0.2 * Double.pi))) < 1e-10)
        #expect(fluid.outputs[1] == .bool(false))
        fluid.frame(inputs(false, 800, response: 0), dt: 0)
        fluid.frame(inputs(false, 800), dt: 0.05)
        #expect(fluid.outputs == [.number(20), .bool(true)] && !fluid.wants)
    }

    @Test func fluidSnapPreservesResidualVelocityUntilReset() throws {
        var fluid = try Driver("origamiFluidSpring")
        func inputs(_ target: Double, active: Bool = false, speed: Double = 0) -> [Value] {
            [.number(target), .number(1), .number(1), .bool(active), .number(speed)]
        }
        fluid.frame(inputs(0), dt: 0)
        fluid.frame(inputs(0, active: true, speed: 0.00008), dt: 0)
        fluid.frame(inputs(0), dt: 0)
        #expect(fluid.outputs == [.number(0), .bool(true)] && !fluid.wants)
        // Like the reference, the stability snap changes position, not velocity.
        let retarget = fluid.frame(inputs(1), dt: 0.05).numberValue
        let fromRest = 1 - (1 + 0.1 * Double.pi) * exp(-0.1 * Double.pi)
        #expect(abs(retarget - fromRest - 0.000004 * exp(-0.1 * Double.pi)) < 1e-12)
        fluid.frame(inputs(0, active: true), dt: 0)
        let reset = fluid.frame(inputs(1), dt: 0.05).numberValue
        #expect(abs(reset - fromRest) < 1e-12)
    }

    @Test func fluidVelocityCablesSurviveReopening() throws {
        var graph = Graph()
        let vector = graph.add(PatchNode(kind: "makePoint", inputs: ["x": .number(60), "y": .number(-120)]))
        let scalar = graph.add(PatchNode(kind: "value", inputs: ["value": .number(60)], valueType: .number))
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("a")]))
        let sources = [PortRef(node: vector, port: "point"), PortRef(node: scalar, port: "value")]
        var springs: [NodeID] = []
        for source in sources {
            let spring = graph.add(PatchNode(kind: "origamiFluidSpring", valueType: .point))
            let input = PortRef(node: spring, port: "gestureVelocity")
            #expect(PatchRegistry.standard.canConnect(from: source, to: input, in: graph))
            graph.connect(from: source, to: input)
            graph.connect(from: .init(node: key, port: "down"), to: .init(node: spring, port: "gestureActive"))
            springs.append(spring)
        }
        let unconnected = graph.add(PatchNode(kind: "origamiFluidSpring", valueType: .point))
        let data = try JSONEncoder().encode(Document(graph: graph))
        let reopened = try JSONDecoder().decode(Document.self, from: data)
        let node = try #require(reopened.graph.node(unconnected))
        let velocity = try #require(PatchRegistry.standard.ports(for: node).input("gestureVelocity"))
        #expect(PatchRegistry.standard.literal(for: velocity, of: node) == .number(0))
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        runtime.send(.keyDown("a")); runtime.tick(dt: 0.01)
        runtime.send(.keyUp("a")); runtime.tick(dt: 0.01)
        let points = try springs.map { id in
            try #require(runtime.outputValue(.init(node: id, port: "value"))).pointValue
        }
        #expect(points[0].x > 0 && points[0].y == -2 * points[0].x)
        #expect(points[1].x == points[0].x && points[1].y == points[1].x)
    }

    @Test func fluidRetargetCarriesSizeVelocityAcrossParameterChanges() throws {
        var fluid = try Driver("origamiFluidSpring", .size)
        func inputs(_ width: Double, _ height: Double, response: Double, damping: Double) -> [Value] {
            [.size(.init(width: width, height: height)), .number(response), .number(damping), .bool(false), .number(0)]
        }
        fluid.frame(inputs(0, 30, response: 1, damping: 0), dt: 0)
        // A quarter period brings both axes to target at peak velocity.
        fluid.frame(inputs(10, 10, response: 1, damping: 0), dt: 0.25)
        let reverse = inputs(0, 30, response: 0.5, damping: 1)
        let next = fluid.frame(reverse, dt: 0.01).sizeValue
        let x = (10 + 0.6 * Double.pi) * exp(-0.04 * Double.pi)
        #expect(abs(next.width - x) < 1e-10 && abs(next.height - (30 - 2 * x)) < 1e-10)
        fluid.frame(reverse, dt: 2)
        #expect(fluid.outputs == [reverse[0], .bool(true)] && !fluid.wants)
    }

    @Test func fluidFourChannelVelocityAndVectorResize() throws {
        let lift = Value.array([.number(2), .number(-1), .number(0), .number(3)])
        for type in [PortType.color, .array] {
            var fluid = try Driver("origamiFluidSpring", type)
            let base = type == .color ? Value.color(.init(red: 0, green: 0, blue: 0, alpha: 0)) :
                .array(Array(repeating: .number(0), count: 4))
            let idle: [Value] = [base, .number(1), .number(1), .bool(false), .number(0)]
            fluid.frame(idle, dt: 0)
            fluid.frame([base, .number(1), .number(1), .bool(true), lift], dt: 0)
            let result = fluid.frame(idle, dt: 0.05)
            let c = result.colorValue
            let channels = type == .color ? [c.red, c.green, c.blue, c.alpha] : result.arrayValue.map(\.numberValue)
            let step = 0.05 * exp(-0.1 * Double.pi)
            #expect(channels.elementsEqual([2 * step, -step, 0, 3 * step]) { abs($0 - $1) < 1e-12 })
            if type == .array {
                var smaller = idle
                smaller[0] = .array([.number(0), .number(0)])
                fluid.frame(smaller, dt: 0)
                let grown = fluid.frame(idle, dt: 0.01).arrayValue
                #expect(grown.suffix(2) == [.number(0), .number(0)])
                let first = try #require(grown.first)
                #expect(first.numberValue > channels[0])
            }
        }
    }

    @Test func fluidLoopRegrowthStartsFreshWithoutStoppingExistingMotion() throws {
        var graph = Graph()
        let loop = graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([.number(0), .number(40)])], valueType: .number))
        let spring = graph.add(PatchNode(kind: "origamiFluidSpring"))
        graph.connect(from: .init(node: loop, port: "value"), to: .init(node: spring, port: "value"))
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        for targets in [[100.0, 0], [100], [100, 80]] {
            document.graph.update(loop) { $0.inputs["array"] = .array(targets.map(Value.number)) }
            runtime.update(document: document)
            runtime.tick(dt: 0.01)
        }
        let values = runtime.outputValues(.init(node: spring, port: "value"))
        let first = try #require(values.first)
        #expect(first.numberValue > 0 && first.numberValue < 100)
        #expect(values.last == .number(80))
        #expect(runtime.outputValues(.init(node: spring, port: "settled")) == [.bool(false), .bool(true)])
        #expect(runtime.settle(within: 3))
        #expect(runtime.outputValues(.init(node: spring, port: "value")) == [.number(100), .number(80)])
    }

    @Test func fluidSpringIsSolvedExactly() throws {
        var fluid = try Driver("origamiFluidSpring")
        let settings: [Value] = [.number(0.5), .number(0.825), .bool(false), .number(0)]
        fluid.frame([.number(0)] + settings, dt: 0)
        #expect(fluid.outputs[1] == .bool(true))
        let expected: [Int: Double] = [1: 1.9540141140364113, 2: 6.9601904680907865, 6: 39.360771974270136,
                                       30: 100.84019628799633, 90: 100.00003017338301]
        var settled = 0
        for frame in 1...300 {
            let value = fluid.frame([.number(100)] + settings, dt: 1.0 / 60).numberValue
            if let want = expected[frame] { #expect(abs(value - want) < 1e-9, "frame \(frame)") }
            #expect(fluid.outputs[1] == .bool(!fluid.wants))
            if !fluid.wants { settled = frame; break }
        }
        #expect(settled == 100 && fluid.outputs[0] == .number(100))
    }

    @Test func convertersMatchOrigami() throws {
        let fluid = OrigamiAnimation.fluidSettings(duration: 0.4, bounce: 0.3)
        #expect(fluid.response == 0.4 && abs(fluid.damping - 0.7) < 1e-12)
        let overdamped = OrigamiAnimation.fluidSettings(duration: -2, bounce: -0.5)
        #expect(overdamped.response == 0 && overdamped.damping == 2)
        #expect(OrigamiAnimation.fluidSettings(duration: 1, bounce: -3).damping == 1e4)
        let spring = OrigamiAnimation.springSettings(response: 0.55, dampingFraction: 0.825, mass: 1)
        #expect(abs(spring.tension - 130.50716563423941) < 1e-9 && abs(spring.friction - 18.849555921538759) < 1e-9)
        #expect(abs(spring.bounciness - -0.56204594192871449) < 1e-9 && abs(spring.speed - 2.0383882794889709) < 1e-9)
        let none = OrigamiAnimation.springSettings(response: 0, dampingFraction: 1, mass: 1)
        #expect([none.tension, none.friction, none.bounciness, none.speed] == [0, 0, 0, 0])
    }
}
