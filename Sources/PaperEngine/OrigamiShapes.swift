import Foundation
import PaperModel

// Tango renders a path as an array of commands. Origami's Path::asUnstructured
// instead publishes a nonempty path as an object with a single "path" field.
//
// Drawing stands in for the Drawing component of Origami's Layer_Drawing example
// (com.facebook.local.4921658947177106905), evaluated as its patches are wired. It keeps
// the four latest touch positions, newest first (D, C, B, A): the first frame of a stroke
// fills them with the position if it moved or else pushes it, each later frame pushes it
// when it moves, and the frame the stroke ends pushes the previous frame's position. It
// offers a moveTo D on the first frame of a stroke and otherwise a curveTo C with handles
// B + (C - A) * k and C - (D - B) * k, k being the component's curvature 0.1618 (0 when
// B == C). What it offers is appended when it changes, and always when the stroke ends.
// So the stroke trails the touch by one sample, and a tap ends in a zero-length curve:
// a dot under a round cap.
extension StandardPatches {
    public static let origamiShapes: [PatchDefinition] = [
        // Origami's ShapeEllipse (builtin 6004): PathBuilder.ellipse around Position with half
        // of Size as its axes. A negative Size mirrors the contour, as Origami's does, so a
        // trim starts on the other side and runs the other way.
        PatchDefinition(kind: "origamiEllipse", name: "Oval", category: .math,
                        summary: "Makes an elliptical path around a position.",
                        inputs: [PortSpec("position", "Position", .point), PortSpec("size", "Size", .point, .point(Point2(x: 20, y: 20)))],
                        outputs: [PortSpec("shape", "Shape", .array)]) { ctx in
            let size = ctx.point(1)
            var path = OrigamiPathBuilder()
            path.ellipse(center: ctx.point(0), axes: Point2(x: size.x * 0.5, y: size.y * 0.5))
            ctx.outputs[0] = .array(path.commands)
        },
        // Origami's ShapeTriangle (builtin 6003): a moveTo First Point, lineTo the other two, a close.
        PatchDefinition(kind: "origamiTriangle", name: "Triangle", category: .math,
                        summary: "Makes a closed path through three points.",
                        inputs: [PortSpec("first", "First Point", .point),
                                 PortSpec("second", "Second Point", .point, .point(Point2(x: 0, y: -100))),
                                 PortSpec("third", "Third Point", .point, .point(Point2(x: 100, y: 0)))],
                        outputs: [PortSpec("shape", "Shape", .array)]) { ctx in
            var path = OrigamiPathBuilder()
            path.move(to: ctx.point(0))
            path.line(to: ctx.point(1))
            path.line(to: ctx.point(2))
            path.close()
            ctx.outputs[0] = .array(path.commands)
        },
        // Origami's ShapeRoundRect (builtin 6000): PathBuilder.roundRect from the top-left
        // Position, its corners' radius limited to half the smaller side.
        PatchDefinition(kind: "origamiRoundRect", name: "Rounded Rectangle", category: .math,
                        summary: "Makes a rounded rectangle path from its top-left corner.",
                        inputs: [PortSpec("position", "Position", .point),
                                 PortSpec("size", "Size", .point, .point(Point2(x: 100, y: 100))),
                                 PortSpec("radius", "Radius", .number, .number(10))],
                        outputs: [PortSpec("shape", "Shape", .array)]) { ctx in
            var path = OrigamiPathBuilder()
            path.roundRect(origin: ctx.point(0), size: ctx.point(1), radius: ctx.number(2))
            ctx.outputs[0] = .array(path.commands)
        },
        // Origami's ShapeCircle (builtin 6002): PathBuilder.circle around Position.
        PatchDefinition(kind: "origamiCircle", name: "Circle", category: .math,
                        summary: "Makes a circular path around a position.",
                        inputs: [PortSpec("position", "Position", .point), PortSpec("radius", "Radius", .number, .number(10))],
                        outputs: [PortSpec("shape", "Shape", .array)]) { ctx in
            var path = OrigamiPathBuilder()
            path.circle(center: ctx.point(0), radius: ctx.number(1))
            ctx.outputs[0] = .array(path.commands)
        },
        PatchDefinition(kind: "origamiShapeUnion", name: "Union", category: .math,
                        summary: "Combines paths in order.",
                        inputs: [PortSpec("a", "Shape", .array), PortSpec("b", "Shape", .array)],
                        outputs: [PortSpec("shape", "Shape", .array)]) { ctx in
            guard case let .array(a) = ctx.inputs[0], case let .array(b) = ctx.inputs[1] else { return }
            ctx.outputs[0] = .array(a + b)
        },
        PatchDefinition(kind: "origamiArrayCount", name: "Array Count", category: .data,
                        summary: "Counts array elements or object fields.",
                        inputs: [PortSpec("array", "Array", .json)],
                        outputs: [PortSpec("count", "Count", .number)]) { ctx in
            switch ctx.inputs[0] {
            case let .array(values): ctx.outputs[0] = .number(Double(values.count))
            case let .object(fields): ctx.outputs[0] = .number(Double(fields.count))
            default: ctx.outputs[0] = .number(0)
            }
        },
        PatchDefinition(kind: "origamiDrawing", name: "Drawing", category: .input,
                        summary: "Records a path while Sample is on; Reset clears it.",
                        inputs: [PortSpec("sample", "Sample", .bool), PortSpec("position", "Position", .point), PortSpec("reset", "Reset", .pulse)],
                        outputs: [PortSpec("shape", "Shape", .array), PortSpec("structure", "Shape JSON", .json)]) { ctx in
            var state = ctx.state(as: OrigamiDrawingState.self) ?? OrigamiDrawingState()
            let sample = ctx.bool(0), point = ctx.point(1)
            // Like the component's erase, Reset empties the path before this frame's append.
            if ctx.pulse(2) { state.commands.removeAll() }
            let turnedOn = sample && !state.sampling, turnedOff = !sample && state.sampling
            // A stationary touch still changes from a move to a curve on the next tick.
            ctx.wantsNextFrame = turnedOn
            // Pulse on Change does not fire on the first frame.
            let moved = state.position.map { $0 != point } ?? false
            switch (moved && sample ? 1 : 0) + (turnedOn ? 1 : 0) + (turnedOff ? 3 : 0) {
            case 1: state.history.insert(point, at: 0)
            case 2: state.history = [point, point, point, point]
            case 3: state.history.insert(state.position ?? .zero, at: 0)
            default: break
            }
            if state.history.count > 4 { state.history.removeLast(state.history.count - 4) }
            // Value at Index past the end is empty JSON, read as the zero point.
            func at(_ index: Int) -> Point2 { index < state.history.count ? state.history[index] : .zero }
            let d = at(0), c = at(1), b = at(2), a = at(3)
            let element: Value
            if turnedOn {
                element = .object(["op": .text("move"), "position": .point(d)])
            } else {
                let amount = b == c ? 0 : OrigamiDrawingState.curvature
                // The handle is the segment's direction (Arctangent in degrees, then Cosine
                // and Sine) times its Length times the curve amount.
                func handle(_ from: Point2, _ to: Point2) -> Point2 {
                    let dx = to.x - from.x, dy = to.y - from.y
                    let radians = atan2(dy, dx) * 180 / .pi * .pi / 180
                    let length = (dx * dx + dy * dy).squareRoot() * amount
                    return Point2(x: cos(radians) * length, y: sin(radians) * length)
                }
                let after = handle(a, c), before = handle(b, d)
                element = .object([
                    "op": .text("curve"),
                    "first": .point(Point2(x: b.x + after.x, y: b.y + after.y)),
                    "second": .point(Point2(x: c.x - before.x, y: c.y - before.y)),
                    "position": .point(c),
                ])
            }
            if turnedOff || state.element.map({ $0 != element }) == true { state.commands.append(element) }
            state.element = element
            state.sampling = sample
            state.position = point
            ctx.outputs[0] = .array(state.commands)
            ctx.outputs[1] = state.commands.isEmpty ? .object([:]) : .object(["path": .array(state.commands)])
            ctx.state = state
        },
    ]
}

private struct OrigamiDrawingState: Sendable {
    /// The component's `curvature` broadcaster.
    static let curvature = 0.1618
    var commands: [Value] = []
    /// The latest touch positions, newest first.
    var history: [Point2] = []
    /// What the last frame offered for appending.
    var element: Value?
    var sampling = false
    /// The last frame's position, as the component's Delay 1 keeps it.
    var position: Point2?
}
