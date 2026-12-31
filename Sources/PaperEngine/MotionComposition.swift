import Foundation
import PaperModel

// Spec 6.4: a progress value composes timing, paths and shared geometry.
extension StandardPatches {
    private struct TimelineState: Sendable {
        var progress = 0.0
    }

    private struct RepeatState: Sendable {
        var phase = 0.0
    }

    private static func motionNumber(_ id: String, _ name: String, _ value: Double = 0) -> PortSpec {
        PortSpec(id, name, .number, .number(value))
    }

    private static func motionProgress(_ value: Double) -> Double {
        value.clampedFinite(0...1)
    }

    // Keep interpolation and its derivative finite even for hostile document values.
    private static func motionCoordinate(_ value: Double) -> Double {
        value.clampedFinite(-1e150...1e150)
    }

    private static func motionMix(_ a: Double, _ b: Double, _ t: Double) -> Double {
        let a = motionCoordinate(a), b = motionCoordinate(b)
        if t == 0 { return a }
        if t == 1 { return b }
        return a * (1 - t) + b * t
    }

    static let motionComposition: [PatchDefinition] = [
        PatchDefinition(kind: "stagger", name: "Stagger", category: .animation,
            summary: "Offsets a shared progress for each index, so repeated elements animate in order.",
            inputs: [motionNumber("progress", "Progress"), motionNumber("index", "Index"),
                     motionNumber("count", "Count", 1), motionNumber("delay", "Delay", 0.2)],
            outputs: [motionNumber("progress", "Progress")]) { ctx in
                let progress = motionProgress(ctx.number(0))
                let count = ctx.number(2).clampedFinite(1...4096).rounded(.down)
                let index = ctx.number(1).clampedFinite(0...(count - 1)).rounded(.down)
                let delay = ctx.number(3).clampedFinite(0...1)
                ctx.outputs[0] = .number(motionProgress(progress * (1 + delay * (count - 1)) - index * delay))
            },
        PatchDefinition(kind: "sequence", name: "Sequence", category: .animation,
            summary: "Maps shared progress to one sequential step, including when progress reverses.",
            inputs: [motionNumber("progress", "Progress"), motionNumber("index", "Index"),
                     motionNumber("count", "Count", 1)],
            outputs: [motionNumber("progress", "Progress")]) { ctx in
                let count = ctx.number(2).clampedFinite(1...4096).rounded(.down)
                let index = ctx.number(1).clampedFinite(0...(count - 1)).rounded(.down)
                ctx.outputs[0] = .number(motionProgress(motionProgress(ctx.number(0)) * count - index))
            },
        PatchDefinition(kind: "timeline", name: "Timeline", category: .animation,
            summary: "Play or scrub normalized progress; reset returns it to the start.",
            inputs: [PortSpec("playing", "Playing", .bool), motionNumber("duration", "Duration", 1),
                     motionNumber("speed", "Speed", 1), PortSpec("scrubbing", "Scrubbing", .bool),
                     motionNumber("seek", "Seek"), PortSpec("reset", "Reset", .pulse)],
            outputs: [motionNumber("progress", "Progress"), PortSpec("playing", "Playing", .bool),
                      PortSpec("ended", "Ended", .pulse)]) { ctx in
                var state = ctx.state(as: TimelineState.self) ?? TimelineState()
                let speed = ctx.number(2).clampedFinite(-1e6...1e6)
                let duration = ctx.number(1).clampedFinite(1e-6...1e9)
                let previous = state.progress
                if ctx.pulse(5) {
                    state.progress = 0
                } else if ctx.bool(3) {
                    state.progress = motionProgress(ctx.number(4))
                } else if ctx.bool(0) && speed != 0 {
                    let dt = ctx.dt.clampedFinite(0...1e9)
                    state.progress = motionProgress(state.progress + dt * speed / duration)
                }
                let active = ctx.bool(0) && !ctx.bool(3) && speed != 0 &&
                    (speed > 0 ? state.progress < 1 : state.progress > 0)
                let ended = !ctx.pulse(5) && !ctx.bool(3) && ctx.bool(0) &&
                    ((speed > 0 && previous < 1 && state.progress == 1) ||
                     (speed < 0 && previous > 0 && state.progress == 0))
                ctx.state = state
                ctx.outputs[0] = .number(state.progress)
                ctx.outputs[1] = .bool(active)
                ctx.outputs[2] = .pulse(ended)
                ctx.wantsNextFrame = active
            },
        PatchDefinition(kind: "repeatAnimation", name: "Repeat Animation", category: .animation,
            summary: "Repeat a normalized animation while running, with a pulse at each completed cycle.",
            inputs: [PortSpec("running", "Running", .bool), motionNumber("duration", "Duration", 1),
                     PortSpec("reset", "Reset", .pulse)],
            outputs: [motionNumber("progress", "Progress"), PortSpec("cycle", "Cycle", .pulse)]) { ctx in
                var state = ctx.state(as: RepeatState.self) ?? RepeatState()
                var cycle = false
                if ctx.pulse(2) {
                    state.phase = 0
                } else if ctx.bool(0) {
                    let duration = ctx.number(1).clampedFinite(1e-6...1e9)
                    let elapsed = ctx.dt.clampedFinite(0...1e9) / duration
                    let next = state.phase + elapsed
                    cycle = next >= 1
                    state.phase = next.truncatingRemainder(dividingBy: 1)
                }
                ctx.state = state
                ctx.outputs[0] = .number(state.phase)
                ctx.outputs[1] = .pulse(cycle)
                ctx.wantsNextFrame = ctx.bool(0)
            },
        PatchDefinition(kind: "path2D", name: "Bézier Path 2D", category: .animation,
            summary: "Sample a cubic Bézier path and its unit tangent at a normalized progress.",
            inputs: [motionNumber("progress", "Progress"), PortSpec("start", "Start", .point),
                     PortSpec("control1", "Control 1", .point), PortSpec("control2", "Control 2", .point),
                     PortSpec("end", "End", .point)],
            outputs: [PortSpec("position", "Position", .point), PortSpec("tangent", "Tangent", .point),
                      motionNumber("angle", "Angle")]) { ctx in
                let t = motionProgress(ctx.number(0)), u = 1 - t
                let points = (1...4).map { ctx.point($0) }
                func coordinate(_ key: KeyPath<Point2, Double>) -> (Double, Double) {
                    let a = motionCoordinate(points[0][keyPath: key]), b = motionCoordinate(points[1][keyPath: key])
                    let c = motionCoordinate(points[2][keyPath: key]), d = motionCoordinate(points[3][keyPath: key])
                    let ab = motionMix(a, b, t), bc = motionMix(b, c, t), cd = motionMix(c, d, t)
                    return (motionMix(motionMix(ab, bc, t), motionMix(bc, cd, t), t),
                            3 * (u * u * (b - a) + 2 * u * t * (c - b) + t * t * (d - c)))
                }
                let x = coordinate(\.x), y = coordinate(\.y)
                let length = hypot(x.1, y.1)
                let tangent = length > 0 ? Point2(x: x.1 / length, y: y.1 / length) : .zero
                ctx.outputs[0] = .point(Point2(x: x.0, y: y.0))
                ctx.outputs[1] = .point(tangent)
                ctx.outputs[2] = .number(length > 0 ? atan2(tangent.y, tangent.x) * 180 / .pi : 0)
            },
        PatchDefinition(kind: "sharedGeometry", name: "Shared Geometry", category: .animation,
            summary: "Interpolate the position and size of a shared element between two frames.",
            inputs: [motionNumber("progress", "Progress"), PortSpec("fromPosition", "From Position", .point),
                     PortSpec("fromSize", "From Size", .size), PortSpec("toPosition", "To Position", .point),
                     PortSpec("toSize", "To Size", .size)],
            outputs: [PortSpec("position", "Position", .point), PortSpec("size", "Size", .size),
                      motionNumber("x", "X"), motionNumber("y", "Y"), motionNumber("width", "Width"), motionNumber("height", "Height")]) { ctx in
                let t = motionProgress(ctx.number(0))
                let a = ctx.point(1), b = ctx.point(3)
                let s = ctx.inputs[2].sizeValue, e = ctx.inputs[4].sizeValue
                let x = motionMix(a.x, b.x, t), y = motionMix(a.y, b.y, t)
                let width = motionMix(s.width, e.width, t), height = motionMix(s.height, e.height, t)
                ctx.outputs[0] = .point(Point2(x: x, y: y))
                ctx.outputs[1] = .size(Size2(width: width, height: height))
                ctx.outputs[2] = .number(x); ctx.outputs[3] = .number(y)
                ctx.outputs[4] = .number(width); ctx.outputs[5] = .number(height)
            },
    ]
}
