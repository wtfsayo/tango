import Foundation
import PaperModel

// Origami's timing patches (spec 7.9), evaluated as Origami's engine evaluates them. Each
// runs when an input changes or it asked for the next frame, which is when Origami runs it.
extension StandardPatches {
    /// What the motion patches animate: each component of these types moves on its own.
    private static let animatable: [PortType] = blendable + [.array]

    private static func components(_ value: Value, _ type: PortType) -> [Double] {
        switch type {
        case .point: let p = value.pointValue; return [p.x, p.y]
        case .size: let s = value.sizeValue; return [s.width, s.height]
        case .color: let c = value.colorValue; return [c.red, c.green, c.blue, c.alpha]
        case .array: return value.arrayValue.map(\.numberValue)
        default: return [value.numberValue]
        }
    }

    private static func value(_ components: [Double], _ type: PortType) -> Value {
        func at(_ index: Int) -> Double { index < components.count ? components[index] : 0 }
        switch type {
        case .point: return .point(Point2(x: at(0), y: at(1)))
        case .size: return .size(Size2(width: at(0), height: at(1)))
        case .color: return .color(ColorValue(red: at(0), green: at(1), blue: at(2), alpha: at(3)))
        case .array: return .array(components.map(Value.number))
        default: return .number(at(0))
        }
    }

    /// A loop's numeric vector can change length; Origami pads a shorter one with zeros.
    private static func fitted(_ vector: [Double], _ count: Int) -> [Double] {
        vector.count == count ? vector : (0..<count).map { $0 < vector.count ? vector[$0] : 0 }
    }

    private static func same(_ a: [Value], _ b: [Value]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { DelayState.same($0, $1) }
    }

    static func delayOne(_ ctx: inout LoopContext, initial: [Value], project: (Value) -> [Value]) {
        let input = ctx.inputs[0]
        if let previous = ctx.state(as: [Value].self) {
            ctx.outputs = previous.map(project)
            ctx.wantsNextFrame = ctx.triggerForcedDirty || !same(previous, input)
        } else {
            // DelayOnePatch starts at the current width, then returns the previous
            // width too, even when the new loop is empty.
            ctx.outputs = Array(repeating: initial, count: input.count)
            ctx.wantsNextFrame = true
        }
        ctx.state = input
    }

    struct OrigamiPopState: Sendable {
        var value: [Double]
        var velocity: [Double]
    }

    struct OrigamiClassicState: Sendable {
        var smoothing = false
        var startValue: [Double]
        var startTime = 0.0
        var lastValue: [Double]
        var inputs: [Value]
    }

    struct OrigamiRepeatState: Sendable {
        var increasing = true
        var startTime = 0.0
        var elapsed = 0.0
        var progress = 0.0
        var lastTime: Double?
        var duration: Value?
        var mirrored: Value?
    }

    private struct WaitState: Sendable {
        var starts: [Value] = []
        var times: [Double?] = []
    }

    struct OrigamiDelayState: Sendable {
        static let limit = 65_536
        var input: Value?
        var queue: [(time: Double, value: Value)] = []
    }

    private struct FluidState: Sendable {
        var value: [Double]
        var velocity: [Double] = []
        var liftOff: Value?

        func initialVelocity(count: Int) -> [Double] {
            guard let liftOff else { return fitted(velocity, count) }
            switch liftOff {
            case .point, .size, .array, .color:
                return fitted(components(liftOff, liftOff.type), count)
            default:
                return Array(repeating: liftOff.numberValue, count: count)
            }
        }
    }

    struct OrigamiSpringState: Sendable {
        var value: [Double]
        var velocity: [Double]
        var releaseVelocity = 0.0
        var gestureWasActive = false
        var solver = OrigamiAnimation.SpringSolver()
    }

    static let origamiAnimation: [PatchDefinition] = [
        PatchDefinition(kind: "origamiPopAnimation", name: "Pop Animation", category: .animation,
            summary: "Springs to its number with Origami's bounciness and speed.",
            inputs: [.generic("value", "Number"), PortSpec("bounciness", "Bounciness", .number, .number(5)),
                     PortSpec("speed", "Speed", .number, .number(10))],
            outputs: [.generic("value", "Value")], genericTypes: animatable
        ) { ctx in
            let type = ctx.valueType, number = ctx.inputs[0]
            let target = components(number, type)
            // A new patch, or a new loop item, starts on its number.
            guard var state = ctx.state(as: OrigamiPopState.self) else {
                ctx.outputs[0] = number
                ctx.state = OrigamiPopState(value: target, velocity: target.map { _ in 0 })
                return
            }
            state.value = fitted(state.value, target.count)
            state.velocity = fitted(state.velocity, target.count)
            let spring = OrigamiAnimation.popSpring(speed: ctx.number(2), bounciness: ctx.number(1))
            OrigamiAnimation.popStep(value: &state.value, velocity: &state.velocity, target: target,
                                     tension: spring.tension, friction: spring.friction, dt: ctx.dt)
            if !state.value.allSatisfy(\.isFinite) || !state.velocity.allSatisfy(\.isFinite) {
                state.value = target
                state.velocity = target.map { _ in 0 }
            }
            let stable = OrigamiAnimation.isStable(value: state.value, target: target, velocity: state.velocity)
            if stable { state.value = target }
            // Within a millionth of its number it shows the number itself.
            if OrigamiAnimation.valueEqual(state.value, target) {
                state.value = target
                ctx.outputs[0] = number
            } else {
                ctx.outputs[0] = value(state.value, type)
            }
            ctx.wantsNextFrame = !stable
            ctx.state = state
        },
        PatchDefinition(kind: "origamiClassicAnimation", name: "Classic Animation", category: .animation,
            summary: "Eases to its number over a duration along one of Origami's curves.",
            inputs: [.generic("value", "Number"), PortSpec("duration", "Duration", .number, .number(0.4)),
                     PortSpec("curve", "Curve", .number)],
            outputs: [.generic("value", "Value")], genericTypes: animatable
        ) { ctx in
            let type = ctx.valueType, number = ctx.inputs[0]
            guard var state = ctx.state(as: OrigamiClassicState.self) else {
                let end = components(number, type)
                ctx.outputs[0] = number
                ctx.state = OrigamiClassicState(startValue: end, lastValue: end, inputs: ctx.inputs)
                return
            }
            // Any change to an input starts again from where the value is now, so a number
            // that changes every frame holds the value still until it settles.
            if !state.smoothing || !same(state.inputs, ctx.inputs) {
                state.startValue = state.lastValue
                state.startTime = ctx.time
            }
            state.inputs = ctx.inputs
            let elapsed = ctx.time - state.startTime
            let duration = ctx.number(1)
            let percent = duration > Double.ulpOfOne ? min(elapsed / duration, 1.0) : 1.0
            let end = components(number, type)
            if OrigamiAnimation.floatsEqual(percent, 1) {
                ctx.outputs[0] = number
                state.lastValue = end
            } else {
                let curve = OrigamiAnimation.integer(ctx.number(2))
                let start = fitted(state.startValue, end.count)
                var eased = end.indices.map {
                    OrigamiAnimation.ease(curve, start[$0], end[$0], percent, classicScalar: type == .number)
                }
                if !eased.allSatisfy(\.isFinite) { eased = end }
                ctx.outputs[0] = value(eased, type)
                state.lastValue = eased
            }
            state.smoothing = percent < 1.0
            ctx.wantsNextFrame = state.smoothing
            ctx.state = state
        },
        PatchDefinition(kind: "origamiRepeatingAnimation", name: "Repeating Animation", category: .animation,
            summary: "Repeats progress from 0 to 1 along one of Origami's curves, back and forth when mirrored.",
            inputs: [PortSpec("enabled", "Enable", .bool, .bool(true)), PortSpec("duration", "Duration", .number, .number(1)),
                     PortSpec("curve", "Curve", .number, .number(3)), PortSpec("mirrored", "Mirrored", .bool, .bool(true)),
                     PortSpec("reset", "Reset", .pulse)],
            outputs: [PortSpec("progress", "Progress", .number)]
        ) { ctx in
            let now = ctx.time
            var state = ctx.state(as: OrigamiRepeatState.self) ?? OrigamiRepeatState()
            // Origami treats a start time of exactly zero as not yet started.
            var startTime = state.startTime != 0 ? state.startTime : now
            let enabled = ctx.bool(0), duration = ctx.number(1), mirrored = ctx.bool(3)
            let durationChanged = state.duration.map { !DelayState.same($0, ctx.inputs[1]) } ?? true
            let mirrorChanged = state.mirrored.map { !DelayState.same($0, ctx.inputs[3]) } ?? true
            state.duration = ctx.inputs[1]
            state.mirrored = ctx.inputs[3]
            if ctx.pulse(4) || durationChanged || mirrorChanged {
                state.increasing = true
                startTime = now
                state.elapsed = 0
                state.progress = 0
            }
            // A frame went by without this patch, because it was off: resume where it stopped.
            let skipped = state.lastTime.map { startTime < now && $0 < now - ctx.dt - 1e-7 } ?? false
            state.lastTime = now
            if skipped {
                startTime = now - state.elapsed
            } else if !enabled {
                state.startTime = startTime
                ctx.outputs[0] = .number(state.progress)
                ctx.state = state
                return
            }
            state.elapsed = now - startTime
            if duration < Double.ulpOfOne {
                state.progress = 0
            } else {
                var percent = min(state.elapsed / duration, 1.0)
                if !state.increasing { percent = 1 - percent }
                let progress = OrigamiAnimation.ease(OrigamiAnimation.integer(ctx.number(2)), 0, 1, percent)
                state.progress = progress.isFinite ? progress : 0
            }
            if state.elapsed >= duration {
                if mirrored { state.increasing.toggle() }
                startTime += duration
            }
            state.startTime = startTime
            ctx.outputs[0] = .number(state.progress)
            // A frame skipped while off still runs once, without asking for the next.
            ctx.wantsNextFrame = enabled
            ctx.state = state
        },
        PatchDefinition(kind: "origamiDelayOne", name: "Delay 1", category: .state,
            summary: "Returns the previous frame’s value, including the entire loop.",
            inputs: [.generic("value", "Value")], outputs: [.generic("value", "Value")],
            genericTypes: loopValue + [.array, .pulse]
        ).wholeLoop { ctx in
            let initial = ctx.outputs.first ?? [Value.defaultValue(for: ctx.valueType)]
            delayOne(&ctx, initial: initial) { [$0] }
        },
        PatchDefinition(kind: "origamiWait", name: "Wait", category: .state,
            summary: "Turns on after the duration and stays on until the next Start pulse.",
            inputs: [.generic("start", "Start"), PortSpec("duration", "Duration", .number, .number(1))],
            outputs: [PortSpec("fired", "Fired", .bool)], genericTypes: [.pulse, .bool, .number]
        ).wholeLoop { ctx in
            let starts = ctx.inputs[0], durations = ctx.inputs[1]
            // Origami's maxInputLoopSize is at least one. valueAtLoopIndex wraps shorter
            // loops and reads an empty loop as false (zero seconds for Duration).
            let count = max(1, starts.count, durations.count)
            var state = ctx.state(as: WaitState.self) ?? WaitState()
            // isDirtyAtLoopIndex is true for a changed port (all rows), or a new row.
            let dirty = ctx.triggerForcedDirty || !same(state.starts, starts)
            let previousCount = state.times.count
            state.starts = starts
            if previousCount > count { state.times.removeLast(previousCount - count) }
            if ctx.outputs.count > count { ctx.outputs.removeLast(ctx.outputs.count - count) }
            while state.times.count < count { state.times.append(nil) }
            while ctx.outputs.count < count { ctx.outputs.append([.bool(false)]) }
            for row in 0..<count {
                let start = (dirty || row >= previousCount) && !starts.isEmpty && starts[row % starts.count].boolValue
                if start { state.times[row] = ctx.time }
                guard let time = state.times[row] else { continue }
                let duration = durations.isEmpty ? 0 : durations[row % durations.count].numberValue
                if ctx.time >= time + duration {
                    ctx.outputs[row][0] = .bool(true)
                    state.times[row] = nil
                } else {
                    if start { ctx.outputs[row][0] = .bool(false) }
                    ctx.wantsNextFrame = true
                }
            }
            ctx.state = state
        },
        PatchDefinition(kind: "origamiDelay", name: "Delay Queue", category: .state,
            summary: "Passes on each change after the duration, one change per frame, as Origami's Delay does.",
            inputs: [.generic("value", "Value"), PortSpec("duration", "Duration", .number, .number(1)),
                     PortSpec("style", "Style", .number)],
            outputs: [.generic("value", "Value")], genericTypes: loopValue + [.array]
        ) { ctx in
            var state = ctx.state(as: OrigamiDelayState.self) ?? OrigamiDelayState()
            let input = ctx.inputs[0]
            // The first value is a change too: it waits like any other.
            if state.input.map({ !DelayState.same($0, input) }) ?? true {
                state.input = input
                let style = OrigamiAnimation.integer(ctx.number(2))
                let delays: Bool
                if style == 0 || ![.number, .bool].contains(ctx.valueType) {
                    delays = true
                } else if style == 1 {
                    delays = input.numberValue > ctx.outputs[0].numberValue
                } else {
                    delays = input.numberValue < ctx.outputs[0].numberValue
                }
                if delays {
                    state.queue.append((ctx.time, input))
                    if state.queue.count > OrigamiDelayState.limit { state.queue.removeFirst() }
                } else {
                    state.queue.removeAll()
                    ctx.outputs[0] = input
                }
            }
            if let oldest = state.queue.first, oldest.time + ctx.number(1) <= ctx.time {
                ctx.outputs[0] = oldest.value
                state.queue.removeFirst()
            }
            ctx.wantsNextFrame = !state.queue.isEmpty
            ctx.state = state
        },
        PatchDefinition(kind: "origamiSmoothValue", name: "Hysteresis Smoothing", category: .animation,
            summary: "Moves part of the way to its value every frame, with separate rates for rising and falling.",
            inputs: [PortSpec("value", "Value", .number), PortSpec("rising", "Rising Hysteresis", .number, .number(0.4)),
                     PortSpec("falling", "Falling Hysteresis", .number, .number(-1)), PortSpec("reset", "Reset", .bool)],
            outputs: [PortSpec("value", "Value", .number)]
        ) { ctx in
            let input = ctx.number(0)
            let previous = ctx.outputs[0].numberValue
            guard !OrigamiAnimation.floatsEqual(input, previous) else { return }
            var output = previous
            var smoothing = false
            if !ctx.bool(3) {
                let rising = ctx.number(1), falling = ctx.number(2)
                let hysteresis = input > previous ? rising : input < previous ? (falling == -1 ? rising : falling) : 0
                // SmoothPatch rounds the input share before fusing the previous value's share.
                output = ((1.0 - hysteresis) * input).addingProduct(previous, hysteresis)
                if !output.isFinite { output = input }
                // A step that rounds back onto itself has reached all it can.
                smoothing = !OrigamiAnimation.floatsEqual(input, output) && output != previous
            }
            ctx.outputs[0] = smoothing ? .number(output) : ctx.inputs[0]
            ctx.wantsNextFrame = smoothing
        },
        PatchDefinition(kind: "origamiSpringAnimation", name: "Tension Spring", category: .animation,
            summary: "Springs to its number with a tension, friction and mass, as Origami's Spring Animation does.",
            inputs: [.generic("value", "Number"), PortSpec("mass", "Mass", .number, .number(1)),
                     PortSpec("tension", "Tension", .number, .number(130.5)), PortSpec("friction", "Friction", .number, .number(18.85)),
                     PortSpec("gestureActive", "Gesture Active", .bool), PortSpec("gestureVelocity", "Gesture Velocity", .number)],
            outputs: [.generic("value", "Value")], genericTypes: animatable
        ) { ctx in
            let type = ctx.valueType, number = ctx.inputs[0]
            let target = components(number, type)
            guard var state = ctx.state(as: OrigamiSpringState.self) else {
                ctx.outputs[0] = number
                ctx.state = OrigamiSpringState(value: target, velocity: target.map { _ in 0 })
                return
            }
            let tension = ctx.number(2), friction = ctx.number(3)
            let gesture = ctx.bool(4)
            if gesture || (OrigamiAnimation.isZero(tension) && OrigamiAnimation.isZero(friction)) {
                ctx.outputs[0] = number
                state.value = target
                state.velocity = target.map { _ in 0 }
                state.releaseVelocity = ctx.number(5)
                state.gestureWasActive = gesture
                ctx.state = state
                return
            }
            var velocity = fitted(state.velocity, target.count)
            if state.gestureWasActive {
                velocity = target.map { _ in state.releaseVelocity }
                state.gestureWasActive = false
            }
            // This solver's state is the distance to go, target minus value.
            var p = zip(target, fitted(state.value, target.count)).map { $0 - $1 }
            state.solver.stiffness = tension
            state.solver.damping = friction
            state.solver.mass = ctx.number(1)
            state.solver.advance(p: &p, v: &velocity, dt: ctx.dt)
            state.velocity = velocity.map(OrigamiAnimation.killNaN)
            state.value = zip(target, p).map { t, p in (t - p).isFinite ? t - p : t }
            let stable = OrigamiAnimation.isStable(value: state.value, target: target, velocity: state.velocity)
            if stable { state.value = target }
            ctx.outputs[0] = state.value == target ? number : value(state.value, type)
            ctx.wantsNextFrame = !stable
            ctx.state = state
        },
        PatchDefinition(kind: "origamiFluidSpring", name: "Fluid Spring Animation", category: .animation,
            summary: "Springs to its value with SwiftUI's response and damping fraction, solved exactly each frame.",
            inputs: [.generic("value", "Value"), PortSpec("response", "Response", .number, .number(0.5)),
                     PortSpec("damping", "Damping", .number, .number(0.825)),
                     PortSpec("gestureActive", "Gesture Active", .bool),
                     // Keep a scalar default but carry vector cables intact to the solver.
                     PortSpec("gestureVelocity", "Gesture Velocity", .json, .number(0))],
            outputs: [.generic("value", "Value"), PortSpec("settled", "Settled", .bool)], genericTypes: animatable
        ) { ctx in
            let type = ctx.valueType, number = ctx.inputs[0]
            let target = components(number, type)
            guard var state = ctx.state(as: FluidState.self) else {
                ctx.outputs[0] = number
                ctx.outputs[1] = .bool(true)
                ctx.state = FluidState(value: target)
                return
            }
            let response = OrigamiAnimation.atLeastZero(ctx.number(1))
            let damping = OrigamiAnimation.atLeastZero(ctx.number(2))
            let gesture = ctx.bool(3)
            if gesture || OrigamiAnimation.isZero(response) {
                ctx.outputs[0] = number
                ctx.outputs[1] = .bool(!gesture)
                ctx.state = FluidState(value: target, liftOff: gesture ? ctx.inputs[4] : nil)
                return
            }
            var velocity = state.initialVelocity(count: target.count)
            state.liftOff = nil
            // This solver's state is the displacement, value minus target.
            var p = zip(fitted(state.value, target.count), target).map { $0 - $1 }
            let spring = OrigamiAnimation.fluidSpring(response: response, damping: damping)
            OrigamiAnimation.analyticAdvance(p: &p, v: &velocity, stiffness: spring.stiffness, damping: spring.damping,
                                             mass: 1, dt: ctx.dt)
            state.velocity = velocity.map(OrigamiAnimation.killNaN)
            state.value = zip(target, p).map { t, p in (t + p).isFinite ? t + p : t }
            let stable = OrigamiAnimation.isStable(value: state.value, target: target, velocity: state.velocity)
            if stable { state.value = target }
            // Origami reports equality separately from stability: a zero-time lift-off
            // can be exactly on target and still need a frame. Keep the solved velocity.
            let settled = state.value == target
            ctx.outputs[0] = settled ? number : value(state.value, type)
            ctx.outputs[1] = .bool(settled)
            ctx.wantsNextFrame = !stable
            ctx.state = state
        },
        PatchDefinition(kind: "origamiFluidSpringConverter", name: "Fluid Spring Converter", category: .animation,
            summary: "Converts SwiftUI's duration and bounce into a Fluid Spring Animation's response and damping.",
            inputs: [PortSpec("duration", "Duration", .number, .number(0.5)), PortSpec("bounce", "Bounce", .number)],
            outputs: [PortSpec("response", "Response", .number), PortSpec("damping", "Damping", .number)]
        ) { ctx in
            let settings = OrigamiAnimation.fluidSettings(duration: ctx.number(0), bounce: ctx.number(1))
            ctx.outputs[0] = .number(settings.response)
            ctx.outputs[1] = .number(settings.damping)
        },
        PatchDefinition(kind: "origamiSpringConverter", name: "Spring Converter", category: .animation,
            summary: "Converts a response and damping fraction into tension and friction, and into Pop Animation's bounciness and speed.",
            inputs: [PortSpec("response", "Response", .number, .number(0.55)),
                     PortSpec("dampingFraction", "Damping Fraction", .number, .number(0.825)),
                     PortSpec("mass", "Mass", .number, .number(1))],
            outputs: [PortSpec("tension", "Tension", .number), PortSpec("friction", "Friction", .number),
                      PortSpec("bounciness", "Bounciness", .number), PortSpec("speed", "Speed", .number)]
        ) { ctx in
            let settings = OrigamiAnimation.springSettings(response: OrigamiAnimation.atLeastZero(ctx.number(0)),
                                                           dampingFraction: OrigamiAnimation.atLeastZero(ctx.number(1)),
                                                           mass: ctx.number(2))
            for (index, number) in [settings.tension, settings.friction, settings.bounciness, settings.speed].enumerated() {
                ctx.outputs[index] = .number(number.isFinite ? number : 0)
            }
        },
        PatchDefinition(kind: "origamiBouncyConverter", name: "Bouncy Converter", category: .animation,
            summary: "Converts Pop Animation's bounciness and speed into a spring's friction and tension.",
            inputs: [PortSpec("bounciness", "Bounciness", .number, .number(5)), PortSpec("speed", "Speed", .number, .number(10))],
            outputs: [PortSpec("friction", "Friction", .number, .number(16.04479)),
                      PortSpec("tension", "Tension", .number, .number(193.41441))]
        ) { ctx in
            let spring = OrigamiAnimation.popSpring(speed: ctx.number(1), bounciness: ctx.number(0))
            ctx.outputs[0] = .number(spring.friction.clampedFinite)
            ctx.outputs[1] = .number(spring.tension.clampedFinite)
        },
        origamiPopSwitch,
        origamiMomentumScrolling,
        origamiCubicBezier,
        origamiCubicBezierAnimation,
    ]
}
