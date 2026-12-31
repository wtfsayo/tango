import Foundation
import PaperModel

// Spec 6.4 and 8: composable motion relationships, shared by the Mac and player.
enum MotionPhysics {
    static func finite(_ value: Double, fallback: Double = 0) -> Double {
        guard value.isFinite else { return fallback }
        return min(1e12, max(-1e12, value))
    }

    static func time(_ dt: Double) -> Double {
        dt.isFinite ? min(1, max(0, dt)) : 0
    }

    static func decay(position: Double, velocity: Double, rate: Double, dt: Double) -> (Double, Double) {
        let k = max(0.01, min(100, finite(rate, fallback: 4)))
        let factor = exp(-k * time(dt))
        return (finite(position + velocity * (1 - factor) / k), finite(velocity * factor))
    }

    static func rubber(_ value: Double, lower: Double, upper: Double, dimension: Double) -> Double {
        let lo = min(lower, upper), hi = max(lower, upper)
        let edge = min(hi, max(lo, value))
        let distance = value - edge
        let size = max(0.001, abs(dimension))
        return finite(edge + distance * size / (size + abs(distance)))
    }

    static func detent(_ value: Double, velocity: Double, projection: Double, points: [Value]) -> Double {
        let projected = finite(value + velocity * max(0, min(10, projection)))
        var closest = value
        var distance = Double.infinity
        for point in points.prefix(1024) {
            let n = point.numberValue
            guard n.isFinite else { continue }
            let candidate = finite(n)
            let d = abs(candidate - projected)
            if d < distance { closest = candidate; distance = d }
        }
        return closest
    }

    struct VelocityState: Sendable { var value: Double; var velocity: Double }
    struct ValueState: Sendable { var value: Double }
    struct SwitchState: Sendable {
        var on = false
        var position: Double
        var velocity = 0.0
        var grab: Double?
    }
    struct MomentumState: Sendable {
        var position: Double
        var velocity: Double = 0
        var offset: Double? = nil
        var destination: Double? = nil
    }
}

extension StandardPatches {
    static let motionPhysics: [PatchDefinition] = [
        PatchDefinition(kind: "fluidSpring", name: "Fluid Spring Parameters", category: .animation,
            summary: "Converts a duration and bounce into spring response and damping.",
            inputs: [PortSpec("duration", "Duration", .number, .number(0.4)), PortSpec("bounce", "Bounce", .number, .number(0.2))],
            outputs: [PortSpec("response", "Response", .number), PortSpec("damping", "Damping", .number)]
        ) { ctx in
            let duration = MotionPhysics.finite(ctx.number(0), fallback: 0.4)
            let bounce = MotionPhysics.finite(ctx.number(1), fallback: 0.2)
            ctx.outputs[0] = .number(max(0.01, duration))
            ctx.outputs[1] = .number(max(0.05, min(2, 1 - bounce)))
        },
        PatchDefinition(kind: "motionVelocity", name: "Velocity", category: .animation,
            summary: "Measures the rate of change of a number in units per second.",
            inputs: [PortSpec("value", "Value", .number)],
            outputs: [PortSpec("velocity", "Velocity", .number)]
        ) { ctx in
            let value = MotionPhysics.finite(ctx.number(0))
            var state = ctx.state(as: MotionPhysics.VelocityState.self) ?? .init(value: value, velocity: 0)
            let dt = MotionPhysics.time(ctx.dt)
            if dt > 0 {
                state.velocity = MotionPhysics.finite((value - state.value) / dt)
                state.value = value
                ctx.wantsNextFrame = state.velocity != 0
            } else if value != state.value {
                ctx.wantsNextFrame = true
            }
            ctx.outputs[0] = .number(state.velocity)
            ctx.state = state
        },
        PatchDefinition(kind: "smoothValue", name: "Smooth Value", category: .animation,
            summary: "Smooths a changing number with an exponential time constant.",
            inputs: [PortSpec("value", "Value", .number), PortSpec("time", "Time", .number, .number(0.15))],
            outputs: [PortSpec("value", "Value", .number)]
        ) { ctx in
            let target = MotionPhysics.finite(ctx.number(0))
            var state = ctx.state(as: MotionPhysics.ValueState.self) ?? .init(value: target)
            let duration = max(0, MotionPhysics.finite(ctx.number(1), fallback: 0.15))
            let dt = MotionPhysics.time(ctx.dt)
            if duration == 0 { state.value = target }
            else if dt > 0 { state.value = MotionPhysics.finite(state.value + (target - state.value) * (1 - exp(-dt / duration))) }
            if abs(state.value - target) < 0.0005 { state.value = target }
            else { ctx.wantsNextFrame = true }
            ctx.outputs[0] = .number(state.value)
            ctx.state = state
        },
        PatchDefinition(kind: "motionDecay", name: "Decay", category: .animation,
            summary: "Coasts from a position and velocity, slowing exponentially after a trigger.",
            inputs: [PortSpec("position", "Position", .number), PortSpec("velocity", "Velocity", .number), PortSpec("start", "Start", .pulse), PortSpec("rate", "Decay Rate", .number, .number(4))],
            outputs: [PortSpec("value", "Value", .number), PortSpec("velocity", "Velocity", .number), PortSpec("moving", "Moving", .bool)]
        ) { ctx in
            var state = ctx.state(as: MotionPhysics.MomentumState.self) ?? .init(position: MotionPhysics.finite(ctx.number(0)))
            if ctx.pulse(2) { state.position = MotionPhysics.finite(ctx.number(0)); state.velocity = MotionPhysics.finite(ctx.number(1)) }
            if abs(state.velocity) >= 0.005 {
                (state.position, state.velocity) = MotionPhysics.decay(position: state.position, velocity: state.velocity, rate: ctx.number(3), dt: ctx.dt)
            }
            if abs(state.velocity) < 0.005 { state.velocity = 0 }
            ctx.wantsNextFrame = state.velocity != 0
            ctx.outputs[0] = .number(state.position)
            ctx.outputs[1] = .number(state.velocity)
            ctx.outputs[2] = .bool(state.velocity != 0)
            ctx.state = state
        },
        PatchDefinition(kind: "rubberBand", name: "Rubber Band", category: .animation,
            summary: "Compresses movement beyond lower and upper boundaries.",
            inputs: [PortSpec("value", "Value", .number), PortSpec("minimum", "Minimum", .number), PortSpec("maximum", "Maximum", .number, .number(100)), PortSpec("dimension", "Resistance Distance", .number, .number(100))],
            outputs: [PortSpec("value", "Value", .number)]
        ) { ctx in
            ctx.outputs[0] = .number(MotionPhysics.rubber(MotionPhysics.finite(ctx.number(0)), lower: MotionPhysics.finite(ctx.number(1)), upper: MotionPhysics.finite(ctx.number(2)), dimension: MotionPhysics.finite(ctx.number(3), fallback: 100)))
        },
        PatchDefinition(kind: "magneticAttraction", name: "Magnetic Attraction", category: .animation,
            summary: "Attracts a value toward a target within a chosen distance.",
            inputs: [PortSpec("value", "Value", .number), PortSpec("target", "Target", .number), PortSpec("range", "Range", .number, .number(20)), PortSpec("strength", "Strength", .number, .number(1))],
            outputs: [PortSpec("value", "Value", .number)]
        ) { ctx in
            let value = MotionPhysics.finite(ctx.number(0)), target = MotionPhysics.finite(ctx.number(1))
            let range = max(0, MotionPhysics.finite(ctx.number(2)))
            let strength = max(0, min(1, MotionPhysics.finite(ctx.number(3))))
            let distance = abs(target - value)
            let weight = range > 0 ? max(0, 1 - distance / range) * strength : 0
            ctx.outputs[0] = .number(MotionPhysics.finite(value + (target - value) * weight))
        },
        PatchDefinition(kind: "motionHysteresis", name: "Hysteresis", category: .logic,
            summary: "Turns on above the upper threshold and off below the lower threshold.",
            inputs: [PortSpec("value", "Value", .number), PortSpec("lower", "Lower", .number), PortSpec("upper", "Upper", .number, .number(1))],
            outputs: [PortSpec("on", "On", .bool)]
        ) { ctx in
            let value = MotionPhysics.finite(ctx.number(0)), a = MotionPhysics.finite(ctx.number(1)), b = MotionPhysics.finite(ctx.number(2))
            var on = ctx.state(as: Bool.self) ?? false
            if value >= max(a, b) { on = true } else if value <= min(a, b) { on = false }
            ctx.state = on
            ctx.outputs[0] = .bool(on)
        },
        PatchDefinition(kind: "detentSnap", name: "Detent Snap", category: .animation,
            summary: "Chooses the detent nearest a velocity-projected position.",
            inputs: [PortSpec("value", "Value", .number), PortSpec("velocity", "Velocity", .number), PortSpec("projection", "Projection Time", .number, .number(0.2)), PortSpec("points", "Detents", .array)],
            outputs: [PortSpec("target", "Target", .number)]
        ) { ctx in
            let target = MotionPhysics.detent(MotionPhysics.finite(ctx.number(0)), velocity: MotionPhysics.finite(ctx.number(1)), projection: MotionPhysics.finite(ctx.number(2)), points: ctx.inputs[3].arrayValue)
            ctx.outputs[0] = .number(target)
        },
        momentumPatch,
        springSwitch,
    ]

    static let springSwitch = PatchDefinition(kind: "springSwitch", name: "Spring Switch", category: .animation,
        summary: "Drag or toggle between two values. Release velocity helps choose the destination.",
        inputs: [
            PortSpec("start", "Start Value", .number), PortSpec("end", "End Value", .number, .number(1)),
            PortSpec("flip", "Flip", .pulse), PortSpec("turnOn", "Turn On", .pulse), PortSpec("turnOff", "Turn Off", .pulse),
            PortSpec("hold", "Hold", .bool), PortSpec("drag", "Drag", .number),
            PortSpec("response", "Response", .number, .number(0.4)), PortSpec("damping", "Damping", .number, .number(0.8)),
            PortSpec("enabled", "Enable", .bool, .bool(true)),
        ],
        outputs: [PortSpec("value", "Value", .number), PortSpec("progress", "Progress", .number), PortSpec("on", "On / Off", .bool)]
    ) { ctx in
        let start = MotionPhysics.finite(ctx.number(0)), end = MotionPhysics.finite(ctx.number(1))
        var state = ctx.state(as: MotionPhysics.SwitchState.self) ?? .init(position: start)
        let dt = MotionPhysics.time(ctx.dt)
        let holding = ctx.bool(9) && ctx.bool(5)
        if holding {
            let drag = MotionPhysics.finite(ctx.number(6))
            if state.grab == nil { state.grab = state.position - drag }
            let position = (state.grab ?? 0) + drag
            let next = start == end ? position : min(max(start, end), max(min(start, end), position))
            if dt > 0 { state.velocity = MotionPhysics.finite((next - state.position) / dt) }
            state.position = next
        } else if state.grab != nil {
            state.grab = nil
            if ctx.bool(9), start != end {
                let projected = state.position + state.velocity * 0.18
                state.on = abs(end - projected) < abs(start - projected)
            }
        }
        if ctx.bool(9) {
            if ctx.pulse(2) { state.on.toggle() }
            if ctx.pulse(3) { state.on = true }
            if ctx.pulse(4) { state.on = false }
        }
        if !holding {
            let target = state.on ? end : start
            let step = Spring.step(position: state.position, velocity: state.velocity, target: target,
                                   response: ctx.number(7), dampingRatio: ctx.number(8), dt: dt)
            state.position = MotionPhysics.finite(step.position, fallback: target)
            state.velocity = MotionPhysics.finite(step.velocity)
            if Spring.isAtRest(position: state.position, velocity: state.velocity, target: target) {
                state.position = target
                state.velocity = 0
            } else {
                ctx.wantsNextFrame = true
            }
        }
        let progress = end == start ? (state.on ? 1.0 : 0.0) : (state.position - start) / (end - start)
        ctx.outputs[0] = .number(state.position)
        ctx.outputs[1] = .number(MotionPhysics.finite(progress))
        ctx.outputs[2] = .bool(state.on)
        ctx.state = state
    }

    static let momentumPatch = PatchDefinition(kind: "momentum", name: "Momentum", category: .animation,
        summary: "Follows a drag without jumping, then coasts or springs to a velocity-projected detent on release.",
        inputs: [PortSpec("initial", "Initial", .number), PortSpec("hold", "Hold", .bool), PortSpec("drag", "Drag", .number), PortSpec("releaseVelocity", "Release Velocity", .number), PortSpec("rate", "Decay Rate", .number, .number(4)), PortSpec("detents", "Detents", .array), PortSpec("projection", "Projection Time", .number, .number(0.2)), PortSpec("response", "Response", .number, .number(0.4)), PortSpec("damping", "Damping", .number, .number(0.8))],
        outputs: [PortSpec("value", "Value", .number), PortSpec("velocity", "Velocity", .number), PortSpec("moving", "Moving", .bool)]
    ) { ctx in
        var state = ctx.state(as: MotionPhysics.MomentumState.self) ?? .init(position: MotionPhysics.finite(ctx.number(0)))
        if ctx.bool(1) {
            let drag = MotionPhysics.finite(ctx.number(2))
            if let offset = state.offset {
                state.position = MotionPhysics.finite(drag + offset)
            } else {
                state.offset = state.position - drag
            }
            state.velocity = MotionPhysics.finite(ctx.number(3))
            state.destination = nil
        } else {
            if state.offset != nil {
                state.offset = nil
                state.velocity = MotionPhysics.finite(ctx.number(3))
                let points = ctx.inputs[5].arrayValue
                if !points.isEmpty {
                    state.destination = MotionPhysics.detent(state.position, velocity: state.velocity, projection: MotionPhysics.finite(ctx.number(6)), points: points)
                }
            }
            if let target = state.destination {
                let next = Spring.step(position: state.position, velocity: state.velocity, target: target, response: ctx.number(7), dampingRatio: ctx.number(8), dt: MotionPhysics.time(ctx.dt))
                state.position = MotionPhysics.finite(next.position)
                state.velocity = MotionPhysics.finite(next.velocity)
                if Spring.isAtRest(position: state.position, velocity: state.velocity, target: target) {
                    state.position = target; state.velocity = 0; state.destination = nil
                }
            } else {
                if abs(state.velocity) >= 0.005 {
                    (state.position, state.velocity) = MotionPhysics.decay(position: state.position, velocity: state.velocity, rate: ctx.number(4), dt: ctx.dt)
                }
                if abs(state.velocity) < 0.005 { state.velocity = 0 }
            }
        }
        let moving = !ctx.bool(1) && (state.destination != nil || state.velocity != 0)
        ctx.wantsNextFrame = moving
        ctx.outputs[0] = .number(state.position)
        ctx.outputs[1] = .number(state.velocity)
        ctx.outputs[2] = .bool(moving)
        ctx.state = state
    }
}
