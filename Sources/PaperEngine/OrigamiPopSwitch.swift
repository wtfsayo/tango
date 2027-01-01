import Foundation
import PaperModel

// Origami's Pop Switch: a Momentum Scrolling Engine settles toward the selected stop while
// an embedded 2 Page Paging decides which stop is selected, as in origami.PopSwitch.
extension StandardPatches {
    struct OrigamiPopSwitchState: Sendable {
        var value: Double
        var velocity = 0.0
        var inputValue: Double
        var inputSamplesCount = 0
        var firstFrame = true
        var bouncingStart = false
        var bouncingEnd = true
        var targetValue = 0.0
        var tension = 0.0
        var friction = 0.0
        var on = false
        var pastStart = false
        var pastEnd = false
        var prevActive = false
        var prevDrag: Double
        var prevSample = false
        var prevDelta1 = 0.0
        var prevDelta2 = 0.0
    }

    static let origamiPopSwitch = PatchDefinition(kind: "origamiPopSwitch", name: "Pop Switch", category: .animation,
        summary: "Drags between two stops and springs to the one chosen by position and release velocity, as Origami’s Pop Switch does.",
        inputs: [
            PortSpec("start", "Start Value", .number, .number(100)),
            PortSpec("end", "End Value", .number, .number(-100)),
            PortSpec("flip", "Flip", .pulse),
            PortSpec("turnOn", "Turn On", .pulse),
            PortSpec("turnOff", "Turn Off", .pulse),
            PortSpec("hold", "Hold", .bool),
            PortSpec("drag", "Drag", .number),
            PortSpec("bounciness", "Bounciness", .number, .number(1)),
            PortSpec("speed", "Speed", .number, .number(9)),
            PortSpec("enabled", "Enable", .bool, .bool(true)),
            PortSpec("twoFinger", "Two Finger", .bool, .bool(false)),
        ],
        outputs: [
            PortSpec("value", "Value", .number),
            PortSpec("progress", "Progress", .number),
            PortSpec("on", "On / Off", .bool),
        ]
    ) { ctx in
        func finite(_ x: Double) -> Double { x.isFinite ? x : 0 }
        let start = finite(ctx.number(0))
        let end = finite(ctx.number(1))
        let flip = ctx.pulse(2)
        let turnOnPulse = ctx.pulse(3)
        let turnOffPulse = ctx.pulse(4)
        let hold = ctx.bool(5)
        let drag = finite(ctx.number(6))
        let bounciness = finite(ctx.number(7))
        let speed = finite(ctx.number(8))
        let enabled = ctx.bool(9)
        // Existing direct evaluation calls may still supply only the original ten inputs.
        let twoFinger = ctx.inputs.count > 10 ? ctx.bool(10) : false
        let dt = ctx.dt.isFinite ? ctx.dt : 0

        // 2 Page Paging compares the stops within Origami's tolerance.
        let equalStops = abs(end - start) <= 6.666666666666667e-05
        let enablePaging = !equalStops
        let span = end - start
        let lower = min(start, end), upper = max(start, end)
        let spring = OrigamiAnimation.popSpring(speed: speed, bounciness: bounciness)

        var state = ctx.state(as: OrigamiPopSwitchState.self)
            ?? OrigamiPopSwitchState(value: start, inputValue: start, prevDrag: drag)

        let active = hold && (twoFinger || enabled)
        let sample = active && state.prevActive
        let release = state.prevSample && !sample
        let rawDelta = drag - state.prevDrag
        state.prevDrag = drag

        // The embedded Smooth Velocity averages the last three per-frame deltas; the
        // delta is zero on release. It is normalized by the signed range.
        let velocityInput = sample ? rawDelta : 0
        let smoothedDelta = (velocityInput + state.prevDelta1 + state.prevDelta2) / 3
        state.prevDelta2 = state.prevDelta1
        state.prevDelta1 = velocityInput
        let normalizedVelocity = equalStops ? smoothedDelta : smoothedDelta / span

        let oldValue = state.value

        if state.firstFrame {
            if enablePaging {
                if flip { state.on.toggle() }
                else if turnOnPulse { state.on = true }
                else if turnOffPulse { state.on = false }
            } else if flip {
                state.on.toggle()
            }
            let target = state.on ? end : start
            state.value = target
            state.velocity = 0
            state.inputValue = target
            state.inputSamplesCount = 0
            state.bouncingStart = false
            state.bouncingEnd = true
            state.targetValue = target
            state.tension = spring.tension
            state.friction = spring.friction
            state.firstFrame = false
            state.prevActive = active
            state.prevSample = sample
            ctx.outputs[0] = .number(target.clampedFinite)
            ctx.outputs[1] = .number(equalStops || span == 0 ? 0 : ((target - start) / span).clampedFinite)
            ctx.outputs[2] = .bool(state.on)
            ctx.wantsNextFrame = active
            ctx.state = state
            return
        }

        // While sampling, Slip halves the gesture delta once the old position is outside
        // the stops. Momentum follows the new position and samples its velocity.
        var decisionValue = oldValue
        var sampledValue = oldValue
        if sample {
            let outside = oldValue < lower || oldValue > upper
            let slip = rawDelta * (outside ? 0.5 : 1)
            sampledValue = oldValue + slip
            decisionValue = sampledValue
        }

        // 2 Page Paging decides the target page on release, or at once past either stop.
        let progress = equalStops || span == 0 ? 0 : (decisionValue - start) / span
        let velocityTolerance = 6.666666666666667e-05
        let moving = abs(normalizedVelocity) > velocityTolerance
        let offRelease = release && !state.on && progress >= 0
            && (progress > 0.3 || (normalizedVelocity > 0 && moving))
        let onRelease = release && state.on && progress <= 1
            && (progress < 0.7 || moving)
        // Switch responds to a rising comparison, not every frame of spring overshoot.
        // The external inputs are already pulses, including back-to-back events.
        let pastStart = enablePaging && progress < 0
        let pastEnd = enablePaging && progress > 1
        let turnOn = enablePaging && (turnOnPulse || offRelease || (pastEnd && !state.pastEnd))
        let turnOff = enablePaging && (turnOffPulse || onRelease || (pastStart && !state.pastStart))
        state.pastStart = pastStart
        state.pastEnd = pastEnd
        // Origami's Switch gives Flip priority, then Turn On, then Turn Off.
        if flip { state.on.toggle() }
        else if turnOn { state.on = true }
        else if turnOff { state.on = false }

        var done = false
        if sample {
            let inputValue = sampledValue
            var currentVelocity = state.velocity
            if state.inputSamplesCount > 0 {
                let inputDelta = inputValue - state.inputValue
                let inputVelocity = dt > 0 ? inputDelta / dt : 0
                if state.inputSamplesCount == 1 {
                    currentVelocity = inputVelocity
                } else {
                    currentVelocity = 0.5 * currentVelocity + 0.5 * inputVelocity
                }
            } else {
                currentVelocity = 0
            }
            state.inputSamplesCount += 1
            state.value = inputValue
            state.velocity = currentVelocity
            state.inputValue = inputValue
            // A sampled frame has no spring force; the spring is latched below on release.
            state.bouncingStart = false
            state.bouncingEnd = false
            state.tension = 0
            state.friction = 0
            state.targetValue = 0
        } else {
            // Integrate with the previous frame's target and coefficients, then latch the
            // new ones, as Momentum Scrolling Engine does.
            var currentValue = state.value
            var currentVelocity = state.velocity
            let step = dt / 8
            for _ in 0..<8 {
                // MomentumScrollingPatch.cpp rounds force separately, then fuses damping
                // and position. Velocity divides the product before adding it.
                let force = (state.bouncingStart || state.bouncingEnd)
                    ? state.tension * (state.targetValue - currentValue) : 0
                let acceleration = force.addingProduct(-state.friction, currentVelocity)
                currentValue = currentValue.addingProduct(step, currentVelocity)
                currentVelocity += acceleration * dt / 8
            }
            let target = state.on ? end : start
            let bouncingEnd = currentValue >= target
            let bouncingStart = !bouncingEnd && currentValue <= target
            let bouncing = bouncingStart || bouncingEnd
            state.bouncingStart = bouncingStart
            state.bouncingEnd = bouncingEnd
            state.tension = bouncing ? spring.tension : 0
            state.friction = bouncing ? spring.friction : 0
            state.targetValue = bouncing ? target : 0
            state.value = currentValue
            state.velocity = currentVelocity
            state.inputValue = oldValue
            state.inputSamplesCount = 0
            let force = (state.bouncingStart || state.bouncingEnd)
                ? state.tension * (state.targetValue - state.value) : 0
            done = abs(force) < 0.001 && abs(state.velocity) < 0.0001
            if !state.value.isFinite || !state.velocity.isFinite {
                state.value = target
                state.velocity = 0
            }
        }

        state.prevActive = active
        state.prevSample = sample
        // The engine publishes currentValue, snapping only the stored state for next time.
        let value = state.value
        if done {
            state.velocity = 0
            if state.bouncingStart || state.bouncingEnd { state.value = state.targetValue }
        }
        ctx.outputs[0] = .number(value.clampedFinite)
        ctx.outputs[1] = .number(equalStops || span == 0 ? 0 : ((value - start) / span).clampedFinite)
        ctx.outputs[2] = .bool(state.on)
        ctx.wantsNextFrame = active || !done
        ctx.state = state
    }
}
