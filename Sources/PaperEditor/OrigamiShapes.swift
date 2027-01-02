import Foundation
import PaperModel
import PaperEngine

nonisolated extension OrigamiGraph.SourcePort {
    /// Untagged layers can group Color, Width, Start and End under Stroke.
    func strokeProperty(at index: Int, trimStart: Int?) -> LayerProperty? {
        switch tag {
        case 18: .strokeColor
        case 20: .strokeWidth
        case 21: .strokeStart
        case 22: .strokeEnd
        case 0:
            switch name {
            case "Stroke Color": .strokeColor
            case "Color" where trimStart == index + 2: .strokeColor
            case "Stroke Width": .strokeWidth
            case "Width" where trimStart == index + 1: .strokeWidth
            case "Stroke Start", "Start": .strokeStart
            case "Stroke End", "End": .strokeEnd
            default: nil
            }
        default: nil
        }
    }
}

nonisolated extension OrigamiGraph {
    func handlesShapes(_ source: SourcePatch) -> Bool {
        if [6000, 6002, 6003, 6004, 6101, 9004].contains(source.builtin) { return true }
        let inputs = Set(source.inputs.map(\.name))
        return source.prototype.hasPrefix("com.facebook.local.") && inputs.contains("Sample") && inputs.contains("Position") &&
            source.outputs.contains(where: { $0.name == "Shape" })
    }

    mutating func prepareShapes() throws {
        for id in patchOrder {
            guard let source = patches[id] else { continue }
            if var layer = layers[id] {
                if source.builtin == 7001 {
                    layer.set(.shapePath, .array([]))
                    if source.inputs.contains(where: { $0.name == "Size" }) {
                        layer.set(.fitShape, .bool(true))
                    } else {
                        // A Shape layer without a Size port is Origami's legacy one: it has no
                        // measure function, so no size, and DRViewRenderer draws its path unscaled
                        // around the layer's origin. Without an Anchor port its anchor is the
                        // parent's center (RenderLayerConfigurator sets relativeTo_ to 0.5, 0.5).
                        layer.set(.size, .size(Size2(width: 0, height: 0)))
                        if !source.inputs.contains(where: { $0.name == "Anchor" }) {
                            layer.set(.anchor, .point(Point2(x: 0.5, y: 0.5)))
                        }
                    }
                    if let input = source.inputs.first(where: { $0.name == "Shape" }),
                       let table = valueTables[input.id] ?? input.defaultTable {
                        if try buffer.scalar(table, 0, 1) == 10, let path = try shapeValue(table) {
                            layer.set(.shapePath, path)
                        } else {
                            warnings.append("Shape on “\(layer.name)” contains an unsupported path value or instruction.")
                        }
                    }
                }
                let start = source.inputs.firstIndex { $0.name == "Start" }
                for (index, input) in source.inputs.enumerated() where input.outlineProperty == nil {
                    guard layer.kind == .view || layer.kind == .ellipse else { continue }
                    let shape = source.builtin == 7001 && input.name == "Shape"
                    guard let property = shape ? .shapePath : input.strokeProperty(at: index, trimStart: start) else { continue }
                    ports[id, default: [:]][input.id] = property.rawValue
                    if property != .shapePath, let value = (values[input.id] ?? input.defaultValue)?.coerced(to: property.type) {
                        layer.set(property, value)
                    }
                }
                layers[id] = layer
                continue
            }
            guard handlesShapes(source) else { continue }
            let kind: String
            switch source.builtin {
            case 6000: kind = "origamiRoundRect"
            case 6002: kind = "origamiCircle"
            case 6003: kind = "origamiTriangle"
            case 6004: kind = "origamiEllipse"
            case 6101: kind = "origamiShapeUnion"
            case 9004: kind = "origamiArrayCount"
            default: kind = "origamiDrawing"
            }
            var node = PatchNode(kind: kind, position: source.position ?? .zero)
            let inputIDs: [String]
            // Origami serializes a builtin's ports in its prototype's order.
            switch source.builtin {
            case 6000: inputIDs = ["position", "size", "radius"]
            case 6002: inputIDs = ["position", "radius"]
            case 6003: inputIDs = ["first", "second", "third"]
            case 6004: inputIDs = ["position", "size"]
            case 6101: inputIDs = ["a", "b"]
            case 9004: inputIDs = ["array"]
            default: inputIDs = source.inputs.map {
                switch $0.name { case "Sample": "sample"; case "Position": "position"; case "Reset": "reset"; default: "" }
            }
            }
            for (index, input) in source.inputs.enumerated() {
                // ShapeRoundRect and ShapeCircle read their inputs by tag (1, 2, 3…), which the file keeps.
                let tagged = [6000, 6002].contains(source.builtin) && input.tag >= 1 && input.tag <= UInt64(inputIDs.count)
                let place = tagged ? Int(input.tag) - 1 : index
                guard place < inputIDs.count, !inputIDs[place].isEmpty else { continue }
                let port = inputIDs[place]
                ports[id, default: [:]][input.id] = port
                if let value = values[input.id] ?? input.defaultValue { node.inputs[port] = value }
            }
            if let output = source.outputs.first { ports[id, default: [:]][output.id] = kind == "origamiArrayCount" ? "count" : "shape" }
            nodes[id] = node
        }
    }

    func shapeValue(_ value: Int) throws -> Value? {
        guard let path = try buffer.table(value, 9) else { return .array([]) }
        var commands: [Value] = []
        for element in try buffer.vector(path, 0) {
            let instruction = try buffer.scalar(element, 0, 1)
            let counts = [1, 1, 3, 2, 0, 3]
            guard instruction < UInt64(counts.count) else { return nil }
            let needed = counts[Int(instruction)]
            var points: [Point2] = []
            if let vector = try buffer.table(element, 1) {
                let count = Int(try buffer.uint(vector, 4))
                guard count == needed, vector <= buffer.data.count - 4,
                      count <= (buffer.data.count - vector - 4) / 16 else { throw OrigamiImport.Error.invalidGraph }
                for i in 0..<count {
                    let offset = vector + 4 + i * 16
                    points.append(try Point2(x: buffer.double(offset), y: buffer.double(offset + 8)))
                }
            } else if needed != 0 { throw OrigamiImport.Error.invalidGraph }
            let command: Value
            switch instruction {
            case 0, 1:
                command = .object(["op": .text(instruction == 0 ? "move" : "line"), "position": .point(points[0])])
            case 2:
                command = .object(["op": .text("curve"), "first": .point(points[0]), "second": .point(points[1]), "position": .point(points[2])])
            case 3:
                command = .object(["op": .text("quad"), "first": .point(points[0]), "position": .point(points[1])])
            case 4: command = .object(["op": .text("close")])
            case 5:
                command = .object(["op": .text("arc"), "first": .point(points[0]), "second": .point(points[1]), "angles": .point(points[2])])
            default: return nil
            }
            commands.append(command)
        }
        return .array(commands)
    }

    mutating func connectShapes(screen: Layer, cables: inout [Connection]) throws {
        for id in patchOrder {
            guard let source = patches[id], source.builtin == 6101, source.inputs.count > 2,
                  let first = nodes[id], let output = source.outputs.first else { continue }
            var previous = PortRef(node: first.id, port: "shape")
            for (index, input) in source.inputs.dropFirst(2).enumerated() {
                var next = PatchNode(kind: "origamiShapeUnion", position: Point2(x: first.position.x + Double(index + 1) * 288, y: first.position.y))
                if let value = values[input.id] ?? input.defaultValue { next.inputs["b"] = value }
                generated.append(next)
                cables.append(Connection(from: previous, to: PortRef(node: next.id, port: "a")))
                routedInputs[id, default: [:]][input.id] = PortRef(node: next.id, port: "b")
                previous = PortRef(node: next.id, port: "shape")
            }
            routedOutputs[id, default: [:]][output.id] = previous
        }
    }
}

extension PatchGuide {
    static let origamiShapes: [String: PatchGuide] = [
        "origamiEllipse": PatchGuide("Draws an oval as four quarter curves starting on its right; a negative width starts it on its left.", inputs: ["position": "Center of the oval.", "size": "Width and height."], outputs: ["shape": "Closed oval path."], tags: ["shape", "oval"]),
        "origamiTriangle": PatchGuide("Joins three vertices.", inputs: ["first": "First vertex.", "second": "Second vertex.", "third": "Last vertex."], outputs: ["shape": "Closed triangle path."], tags: ["shape", "triangle"]),
        "origamiRoundRect": PatchGuide("Draws a rectangle with round corners as four lines and four quarter curves.", inputs: ["position": "Top-left corner.", "size": "Width and height.", "radius": "Corner radius, at most half the shorter side."], outputs: ["shape": "Closed rounded rectangle path."], tags: ["shape", "rounded rectangle", "rect", "corner radius"]),
        "origamiCircle": PatchGuide("Draws a circle as four quarter curves starting on its right.", inputs: ["position": "Center of the circle.", "radius": "Distance from the center to the edge."], outputs: ["shape": "Closed circle path."], tags: ["shape", "circle", "radius"]),
        "origamiShapeUnion": PatchGuide("Combines paths in their input order.", inputs: ["a": "First path.", "b": "Path to append."], outputs: ["shape": "Combined commands."], tags: ["path", "union"]),
        "origamiArrayCount": PatchGuide("Counts array elements or object fields.", inputs: ["array": "Array or object to count."], outputs: ["count": "Number of elements or fields."], tags: ["array", "length"]),
        "origamiDrawing": PatchGuide("Records a stroke for each touch.", inputs: ["position": "Point to record.", "sample": "Draw while on.", "reset": "Clear all strokes."], outputs: ["shape": "Recorded strokes.", "structure": "Object with a path field when the drawing has strokes."], tags: ["drawing", "path"]),
    ]
}
