import Foundation
import PaperModel

/// One loop row of Origami's Momentum Scrolling Engine (builtin 4010, `builtin.momentumScrolling`),
/// ported from `MomentumScrollingPatch.cpp` so an imported prototype coasts as it did there
/// (spec 7.9). It is not Tango's own Momentum patch (`momentum`, MotionPhysics.swift), which
/// snaps to detents: this one follows its value while sampling, then coasts on the speed it
/// measured and springs back to a boundary it reaches.
///
/// Origami's build compiles with clang's default `-ffp-contract=on`, so the integration fuses
/// the damping into the force and the velocity into the position, as `addingProduct` does here.
struct OrigamiMomentumScroller: Sendable, Equatable {
    /// One row's inputs, in Origami's units: points and seconds.
    struct Inputs: Sendable {
        var sample = false
        var value = 0.0
        var scrollingFriction = 4.0
        var rubberBandFriction = 8.0
        var start = -1.0
        var end = -1.0
        var rubberBandTension = 100.0
        var stick = false
    }

    var tension = 0.0
    var friction = 0.0
    var inputSamples = 0
    var firstFrame = true
    var inputValue = 0.0
    var value = 0.0
    var velocity = 0.0
    /// While bouncing, the row hangs on a spring at `target`, the boundary it reached.
    /// Origami's state starts bouncing at the end.
    var bouncingStart = false
    var bouncingEnd = true
    var target = 0.0

    var force: Double { bouncingStart || bouncingEnd ? tension * (target - value) : 0 }

    /// Still and with no spring force left, within Origami's tolerances.
    var isDone: Bool { abs(force) < 0.001 && abs(velocity) < 0.0001 }

    /// Runs one evaluation and returns its output: the position this frame reached. A row that
    /// settles on a boundary stores the boundary itself, which only a later evaluation shows.
    mutating func step(_ input: Inputs, dt: Double) -> Double {
        let previous = value
        var currentVelocity = velocity
        var currentValue = value
        var samples = inputSamples
        let inputValue = input.value.isNaN ? 0 : input.value
        if firstFrame {
            // The logical start of scrolling is the end boundary, whatever Value holds.
            currentValue = input.end
            currentVelocity = 0
        } else if input.sample {
            if samples == 0 {
                // Touching down stops a coasting scroll dead.
                currentVelocity = 0
                samples = 1
            } else if dt > 0 {
                // The first measurement is the speed; later ones are averaged half and half.
                let inputVelocity = (inputValue - self.inputValue) / dt
                currentVelocity = samples == 1 ? inputVelocity : 0.5 * currentVelocity + 0.5 * inputVelocity
                samples += 1
            }
            // Tango redraws the Viewer with a frame of no time, which Origami's clock never
            // gives a running prototype: that frame follows the value but measures no speed.
            currentValue = inputValue
        } else {
            // Eight steps with the previous frame's spring and friction.
            let step = dt / 8
            for _ in 0..<8 {
                let force = bouncingStart || bouncingEnd ? tension * (target - currentValue) : 0
                let acceleration = force.addingProduct(-friction, currentVelocity)
                currentValue = currentValue.addingProduct(step, currentVelocity)
                currentVelocity += acceleration * dt / 8
            }
            samples = 0
        }
        // End wins when the boundaries cross. Sticking keeps a row on the spring it reached
        // until the next sample; without it the spring lets go back inside the range.
        let bouncingEnd = !input.sample && ((self.bouncingEnd && input.stick) || currentValue >= input.end)
        let bouncingStart = !input.sample && !bouncingEnd && ((self.bouncingStart && input.stick) || currentValue <= input.start)
        let bouncing = bouncingStart || bouncingEnd
        self.bouncingStart = bouncingStart
        self.bouncingEnd = bouncingEnd
        friction = bouncing ? input.rubberBandFriction : input.scrollingFriction
        tension = bouncing ? input.rubberBandTension : 0
        velocity = currentVelocity
        value = currentValue
        target = bouncing ? (bouncingStart ? input.start : input.end) : 0
        self.inputValue = inputValue
        inputSamples = samples
        firstFrame = false
        if !value.isFinite || !velocity.isFinite {
            // Origami carries a value that overflowed on forever and never settles. Here the
            // row rests where it last was, off the spring, until an input changes.
            value = previous
            velocity = 0
            self.bouncingStart = false
            self.bouncingEnd = false
            tension = 0
            target = 0
            return value
        }
        if !input.sample, isDone {
            velocity = 0
            if bouncingStart { value = input.start } else if bouncingEnd { value = input.end }
        }
        return currentValue
    }
}

extension StandardPatches {
    static let origamiMomentumScrolling = PatchDefinition(
        kind: "origamiMomentumScrolling", name: "Momentum Scrolling Engine", category: .animation,
        summary: "Follows a value while sampling, then coasts on its speed and springs back to its boundaries, as Origami’s Momentum Scrolling Engine does.",
        inputs: [
            PortSpec("sample", "Sample Value", .bool, .bool(false)),
            PortSpec("value", "Value", .number, .number(0)),
            PortSpec("scrollingFriction", "Scrolling Friction", .number, .number(4)),
            PortSpec("rubberBandFriction", "Rubber Band Friction", .number, .number(8)),
            PortSpec("start", "Start Boundary", .number, .number(-1)),
            PortSpec("end", "End Boundary", .number, .number(-1)),
            PortSpec("tension", "Rubber Band Tension", .number, .number(100)),
            PortSpec("stick", "Stick To Boundaries", .bool, .bool(false)),
        ],
        outputs: [PortSpec("value", "Value", .number, .number(0))]
    ).wholeLoop { ctx in
        // Origami runs a patch once at least: an empty loop is one row that reads 0 and off.
        // Each row keeps its own state; a row that leaves the loop forgets it, and a new one
        // starts at its end boundary.
        let count = max(1, ctx.inputs.lazy.map(\.count).max() ?? 1)
        func read(_ port: Int, _ row: Int) -> Value? {
            let loop = ctx.inputs[port]
            return loop.isEmpty ? nil : loop[row % loop.count]
        }
        func number(_ port: Int, _ row: Int) -> Double { read(port, row)?.numberValue ?? 0 }
        func flag(_ port: Int, _ row: Int) -> Bool { read(port, row)?.boolValue ?? false }
        var rows = ctx.state(as: [OrigamiMomentumScroller].self) ?? []
        if rows.count > count { rows.removeLast(rows.count - count) }
        while rows.count < count { rows.append(OrigamiMomentumScroller()) }
        var outputs: [[Value]] = []
        outputs.reserveCapacity(count)
        var running = false
        for row in 0..<count {
            let input = OrigamiMomentumScroller.Inputs(
                sample: flag(0, row), value: number(1, row), scrollingFriction: number(2, row),
                rubberBandFriction: number(3, row), start: number(4, row), end: number(5, row),
                rubberBandTension: number(6, row), stick: flag(7, row))
            outputs.append([.number(rows[row].step(input, dt: ctx.dt))])
            // Sampling, or still moving, asks for the next frame.
            running = running || input.sample || !rows[row].isDone
        }
        ctx.outputs = outputs
        ctx.state = rows
        ctx.wantsNextFrame = running
    }
}
