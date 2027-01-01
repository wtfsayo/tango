import Foundation
import PaperModel

// Tango renders a path as an array of commands. Origami's Path::asUnstructured
// instead publishes a nonempty path as an object with a single "path" field.
extension StandardPatches {
    public static let origamiShapes: [PatchDefinition] = [
        PatchDefinition(kind: "origamiEllipse", name: "Oval", category: .math,
                        summary: "Makes an elliptical path around a position.",
                        inputs: [PortSpec("position", "Position", .point), PortSpec("size", "Size", .point, .point(Point2(x: 20, y: 20)))],
                        outputs: [PortSpec("shape", "Shape", .array)]) { ctx in
            ctx.outputs[0] = .array([.object(["op": .text("ellipse"), "position": .point(ctx.point(0)), "size": .point(ctx.point(1))])])
        },
        PatchDefinition(kind: "origamiTriangle", name: "Triangle", category: .math,
                        summary: "Makes a closed path through three points.",
                        inputs: [PortSpec("first", "First Point", .point),
                                 PortSpec("second", "Second Point", .point, .point(Point2(x: 0, y: -100))),
                                 PortSpec("third", "Third Point", .point, .point(Point2(x: 100, y: 0)))],
                        outputs: [PortSpec("shape", "Shape", .array)]) { ctx in
            ctx.outputs[0] = .array([.object(["op": .text("triangle"), "first": .point(ctx.point(0)), "second": .point(ctx.point(1)), "third": .point(ctx.point(2))])])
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
            if ctx.pulse(2) { state.commands.removeAll(); state.sampling = false }
            if ctx.bool(0) {
                let point = ctx.point(1)
                if !state.sampling || state.last != point {
                    state.commands.append(.object(["op": .text(state.sampling ? "line" : "move"), "position": .point(point)]))
                    state.last = point
                }
                state.sampling = true
            } else { state.sampling = false }
            ctx.outputs[0] = .array(state.commands)
            ctx.outputs[1] = state.commands.isEmpty ? .object([:]) : .object(["path": .array(state.commands)])
            ctx.state = state
        },
    ]
}

private struct OrigamiDrawingState: Sendable {
    var commands: [Value] = []
    var sampling = false
    var last = Point2.zero
}
