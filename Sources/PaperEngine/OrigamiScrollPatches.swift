import Foundation
import PaperModel

/// Origami's Scrollaway component (`jonhammondsystem.Scrollaway2`) keeps three values between frames.
private struct OrigamiScrollawayState: Sendable {
    /// Its Velocity's Delay 1: the position seen last frame, 0 before the first.
    var previous = 0.0
    /// Its Sample and Hold: the last velocity taken while the position was inside the bounds.
    var held = 0.0
    /// The Clip that feeds back into its Add: how far the bar has scrolled away.
    var distance = 0.0
}

/// Origami's Momentum Scrolling patch (`MomentumScrollingPatch.cpp`) for one axis, which
/// `origami.Drag` runs its position through: it follows its input while a finger is down,
/// reading the speed off the input, and coasts on friction (or springs to a boundary) after.
private struct OrigamiMomentum: Sendable {
    var tension = 0.0
    var friction = 0.0
    var inputSamples = 0
    var firstFrame = true
    var inputValue = 0.0
    var value = 0.0
    var velocity = 0.0
    var bouncingStart = false
    var bouncingEnd = true
    var target = 0.0

    var isDone: Bool {
        let force = bouncingStart || bouncingEnd ? tension * (target - value) : 0
        return abs(force) < 0.001 && abs(velocity) < 0.0001
    }

    /// Returns the output and whether it is still running. The rubber band spring is
    /// 100 tension and 8 friction, as the component leaves them; `scrollFriction` is the
    /// drag's own.
    mutating func step(
        sampling sample: Bool, input: Double, start: Double, end: Double, scrollFriction: Double, dt: Double
    ) -> (value: Double, running: Bool) {
        var currentVelocity = velocity
        var currentValue = value
        var samples = inputSamples
        let input = input.isNaN ? 0 : input
        if firstFrame {
            // Its logical start is the end boundary: the drag puts that at its start position.
            currentValue = end
            currentVelocity = 0
        } else if sample {
            if samples > 0 {
                let speed = (input - inputValue) / dt
                if samples == 1 {
                    currentVelocity = speed
                } else {
                    currentVelocity = 0.5 * currentVelocity + 0.5 * speed
                }
            } else {
                // A tap stops it.
                currentVelocity = 0
            }
            currentValue = input
            samples += 1
        } else {
            let steps = 8
            for _ in 0..<steps {
                let force = self.bouncingStart || self.bouncingEnd ? self.tension * (self.target - currentValue) : 0
                let acceleration = force - self.friction * currentVelocity
                currentValue += dt / Double(steps) * currentVelocity
                currentVelocity += acceleration * dt / Double(steps)
            }
            samples = 0
        }
        let atEnd = !sample && currentValue >= end
        let atStart = !sample && !atEnd && currentValue <= start
        let bouncing = atStart || atEnd
        bouncingStart = atStart
        bouncingEnd = atEnd
        friction = bouncing ? 8 : scrollFriction
        tension = bouncing ? 100 : 0
        velocity = currentVelocity
        value = currentValue
        target = bouncing ? (atStart ? start : end) : 0
        inputValue = input
        inputSamples = samples
        firstFrame = false
        if !sample, isDone {
            velocity = 0
            // Quiesce on the boundary instead of close to it.
            if atStart { value = start } else if atEnd { value = end }
        }
        return (currentValue, sample || !isDone)
    }
}

/// Drag feeds its rounded position back into the next frame. The momentum
/// solver keeps the unrounded sample for coasting after release.
private struct OrigamiDragState: Sendable {
    /// What Origami calls the stored position: not clipped, so a finger that goes past an
    /// edge and back finds the layer where it left it, and kept to whole pixels.
    var position: Point2
    var lastTranslation = Point2.zero
    /// The Translation input on the frame the touch was taken: Gesture measures
    /// Translation and its slop from where the touch was then (`touchInitialGlobalPosition`),
    /// which for a touch taken back after Enable was turned on again is not where it landed.
    var anchor = Point2.zero
    var wasDown = false
    /// Gesture's 4-point slop, kept for the rest of the touch once passed.
    var moved = false
    var x = OrigamiMomentum()
    var y = OrigamiMomentum()
    /// With momentum, a reset springs to Start and holds there until the next touch.
    var resetting = true
}

/// Gesture's own slop before a touch counts as a drag: 4 points from where it landed.
private let origamiDragSlop = 4.0

extension StandardPatches {
    static let origamiScroll: [PatchDefinition] = [
        PatchDefinition(
            kind: "origamiScrollaway", name: "Scrollaway", category: .input,
            summary: "Tracks scroll direction to hide and reveal a bar within its bounds.",
            inputs: [
                PortSpec("position", "Scroll Position", .number),
                PortSpec("offset", "Scrollaway Offset", .number),
                PortSpec("bottom", "Bottom Bound", .number),
                PortSpec("top", "Top Bound", .number, .number(1)),
            ],
            outputs: [PortSpec("progress", "Progress", .number)]
        ) { ctx in
            // The component's graph: the bounds only gate when the direction is read; the
            // position itself is never clipped to them.
            let position = ctx.number(0).clampedFinite
            var state = ctx.state(as: OrigamiScrollawayState.self) ?? OrigamiScrollawayState()
            let bottom = ctx.number(2), span = ctx.number(3) - bottom
            // Progress patch: 0 across a zero span, so the direction is never read there.
            let place = abs(span) < .ulpOfOne ? 0 : (position - bottom) / span
            // This Velocity subtracts the current value from the previous one, so a falling
            // position scrolls the bar away and a rising one brings it back.
            let velocity = state.previous - position
            state.previous = position
            // Greater Than 0 and Less Than 1 sample it; outside the bounds the last one is held.
            if place > 0, place < 1 { state.held = velocity }
            let extent = ctx.number(1) * 2
            let sum = state.held + state.distance
            // Clip with Min 0 and Max twice the offset; Min wins when they cross.
            let distance = sum < 0 ? 0 : (extent < sum ? extent : sum)
            // The Clip feeds the Add one frame later, so a held velocity keeps moving it.
            ctx.wantsNextFrame = distance != state.distance
            state.distance = distance
            ctx.state = state
            // Progress over 0...extent, then Reverse Progress.
            ctx.outputs[0] = .number(1 - (abs(extent) < .ulpOfOne ? 0 : distance / extent))
        },
        PatchDefinition(
            kind: "origamiDragPosition", name: "Origami Drag Position", category: .input,
            summary: "Accumulates a drag from its start position, with clipping and momentum.",
            inputs: [
                PortSpec("enabled", "Enable", .bool, .bool(true)), PortSpec("start", "Start", .point),
                PortSpec("reset", "Reset", .pulse), PortSpec("settings", "Settings", .json),
                PortSpec("down", "Down", .bool), PortSpec("translation", "Translation", .point),
                PortSpec("velocity", "Velocity", .point),
            ],
            outputs: [
                PortSpec("position", "Position", .point), PortSpec("enabled", "Enabled", .bool),
                PortSpec("translation", "Translation", .size), PortSpec("velocity", "Velocity", .size),
            ]
        ) { ctx in
            var state = ctx.state(as: OrigamiDragState.self) ?? OrigamiDragState(position: ctx.point(1))
            let options: [String: Value]
            if case let .object(value) = ctx.inputs[3] { options = value } else { options = [:] }
            let momentum = options["Momentum"]?.boolValue == true
            let clips = options["Clip"]?.boolValue == true
            let enabled = ctx.bool(0)
            let down = enabled && ctx.bool(4)
            let translation = ctx.point(5)
            let start = ctx.point(1)
            let dt = max(1.0 / 1000, min(ctx.dt, 0.1))
            let first = ctx.state == nil
            let began = down && !state.wasDown
            if began { state.anchor = translation }
            let travel = translation - state.anchor
            // Gesture gates these outputs, but Position follows even a sub-threshold move.
            state.moved = down && state.wasDown && (state.moved || travel.length > origamiDragSlop)
            let reportedTranslation = state.moved ? travel : .zero
            let delta = translation - state.lastTranslation
            let reportedVelocity = state.moved && ctx.dt > 0
                ? Point2(x: delta.x / ctx.dt, y: -delta.y / ctx.dt) : .zero

            func clipped(_ point: Point2) -> Point2 {
                guard clips else { return point }
                let minX = options["Min X"]?.numberValue ?? 0, maxX = options["Max X"]?.numberValue ?? 0
                let minY = options["Min Y"]?.numberValue ?? 0, maxY = options["Max Y"]?.numberValue ?? 0
                return Point2(x: Swift.min(Swift.max(point.x, minX), maxX), y: Swift.min(Swift.max(point.y, minY), maxY))
            }

            if began {
                // A new touch starts from where the layer was seen, not from where it was dragged.
                state.position = clipped(state.position)
                state.resetting = false
            }
            var resetting = false
            if ctx.pulse(2) || first {
                resetting = true
                state.resetting = true
                if !momentum { state.position = start }
            }
            // The movement of the finger since the frame before, counted once it has been
            // down for two frames.
            let movement = down && state.wasDown ? delta : .zero
            var running = false
            var input = state.position + movement
            if resetting, !momentum { input = start }
            if momentum {
                // Resetting makes the boundaries the start position, which it springs to.
                let low = -99_999.0, high = 99_999.0
                let sample = down || first
                let friction = options["Rubber Band Friction"]?.numberValue ?? 8
                let xs = state.x.step(
                    sampling: sample, input: resetting && !down ? start.x : input.x,
                    start: state.resetting ? start.x : low, end: state.resetting ? start.x : high, scrollFriction: friction, dt: dt)
                let ys = state.y.step(
                    sampling: sample, input: resetting && !down ? start.y : input.y,
                    start: state.resetting ? start.y : low, end: state.resetting ? start.y : high, scrollFriction: friction, dt: dt)
                input = Point2(x: xs.value, y: ys.value)
                running = xs.running || ys.running
            }
            state.position = Point2(x: input.x.rounded(), y: input.y.rounded())
            state.lastTranslation = translation
            state.wasDown = down
            ctx.wantsNextFrame = running && (momentum || down)
            ctx.state = state
            ctx.outputs[0] = .point(clipped(state.position))
            ctx.outputs[1] = .bool(enabled)
            ctx.outputs[2] = .size(Size2(width: reportedTranslation.x, height: reportedTranslation.y))
            ctx.outputs[3] = .size(Size2(width: reportedVelocity.x, height: reportedVelocity.y))
        },
        PatchDefinition(
            kind: "origamiScrollSettings", name: "Origami Scroll Settings", category: .input,
            summary: "Sets paging, deceleration and programmatic jumps for an Origami scroll.",
            inputs: [
                PortSpec("contentSize", "Content Size", .size),
                PortSpec("directionLocking", "Direction Locking", .bool, .bool(true)),
                PortSpec("pageSize", "Page Size", .size),
                PortSpec("pagePadding", "Page Padding", .size),
                PortSpec("jumpStyleX", "Jump Style X", .number, .number(1)),
                PortSpec("jumpX", "Jump to X", .pulse),
                PortSpec("jumpPositionX", "Jump Position X", .number),
                PortSpec("jumpStyleY", "Jump Style Y", .number, .number(1)),
                PortSpec("jumpY", "Jump to Y", .pulse),
                PortSpec("jumpPositionY", "Jump Position Y", .number),
                PortSpec("deceleration", "Deceleration Rate", .number),
                PortSpec("contentPadding", "Content Padding", .size),
                PortSpec("contentAnchor", "Content Anchor", .point),
            ],
            outputs: [PortSpec("settings", "Settings", .json)]
        ) { ctx in
            ctx.wantsNextFrame = ctx.pulse(5) || ctx.pulse(8)
            ctx.outputs[0] = .object([
                "ContentSize": ctx.inputs[0], "DirectionalLockEnabled": ctx.inputs[1],
                "PageSize": ctx.inputs[2], "PagePadding": ctx.inputs[3],
                "JumpStyleX": ctx.inputs[4], "JumpX": .bool(ctx.pulse(5)), "JumpPositionX": ctx.inputs[6],
                "JumpStyleY": ctx.inputs[7], "JumpY": .bool(ctx.pulse(8)), "JumpPositionY": ctx.inputs[9],
                "DecelerationRate": ctx.inputs[10],
                "ContentPadding": ctx.inputs[11], "ContentAnchor": ctx.inputs[12],
            ])
        },
        PatchDefinition(
            kind: "origamiDragSettings", name: "Origami Drag Settings", category: .input,
            summary: "Bundles clipping and momentum options for an Origami drag.",
            inputs: [PortSpec("clip", "Clip", .bool), PortSpec("min", "Min", .point),
                     PortSpec("max", "Max", .point), PortSpec("momentum", "Momentum", .bool),
                     PortSpec("friction", "Momentum Friction", .number, .number(8))],
            outputs: [PortSpec("settings", "Settings", .json)]
        ) { ctx in
            let min = ctx.inputs[1].pointValue, max = ctx.inputs[2].pointValue
            ctx.outputs[0] = .object([
                "Clip": .number(ctx.bool(0) ? 1 : 0), "Min X": .number(min.x), "Min Y": .number(min.y),
                "Max X": .number(max.x), "Max Y": .number(max.y),
                "Momentum": .number(ctx.bool(3) ? 1 : 0), "Rubber Band Friction": ctx.inputs[4],
            ])
        },
    ]
}
