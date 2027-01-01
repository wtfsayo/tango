import Foundation
import PaperModel
import PaperEngine

nonisolated extension OrigamiGraph {
    func handlesShapes(_ source: SourcePatch) -> Bool {
        if [6003, 6004, 6101, 9004].contains(source.builtin) { return true }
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
                for (index, input) in source.inputs.enumerated() {
                    let property: LayerProperty?
                    switch input.name {
                    case "Shape" where source.builtin == 7001: property = .shapePath
                    case "Stroke Start", "Start": property = .strokeStart
                    case "Stroke End", "End": property = .strokeEnd
                    case "Stroke Color": property = .strokeColor
                    case "Stroke Width": property = .strokeWidth
                    case "Color" where start.map({ index + 2 == $0 }) == true: property = .strokeColor
                    case "Width" where start.map({ index + 1 == $0 }) == true: property = .strokeWidth
                    default: property = nil
                    }
                    guard let property else { continue }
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
            case 6003: kind = "origamiTriangle"
            case 6004: kind = "origamiEllipse"
            case 6101: kind = "origamiShapeUnion"
            case 9004: kind = "origamiArrayCount"
            default: kind = "origamiDrawing"
            }
            var node = PatchNode(kind: kind, position: source.position ?? .zero)
            let inputIDs: [String]
            switch source.builtin {
            case 6003: inputIDs = ["first", "second", "third"]
            case 6004: inputIDs = ["position", "size"]
            case 6101: inputIDs = ["a", "b"]
            case 9004: inputIDs = ["array"]
            default: inputIDs = source.inputs.map {
                switch $0.name { case "Sample": "sample"; case "Position": "position"; case "Reset": "reset"; default: "" }
            }
            }
            for (index, input) in source.inputs.enumerated() where index < inputIDs.count && !inputIDs[index].isEmpty {
                let port = inputIDs[index]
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
        "origamiEllipse": PatchGuide("Creates an elliptical path.", inputs: ["position": "Center of the oval.", "size": "Width and height."], outputs: ["shape": "Closed oval path."], tags: ["shape", "oval"]),
        "origamiTriangle": PatchGuide("Joins three vertices.", inputs: ["first": "First vertex.", "second": "Second vertex.", "third": "Last vertex."], outputs: ["shape": "Closed triangle path."], tags: ["shape", "triangle"]),
        "origamiShapeUnion": PatchGuide("Combines paths in their input order.", inputs: ["a": "First path.", "b": "Path to append."], outputs: ["shape": "Combined commands."], tags: ["path", "union"]),
        "origamiArrayCount": PatchGuide("Counts array elements or object fields.", inputs: ["array": "Array or object to count."], outputs: ["count": "Number of elements or fields."], tags: ["array", "length"]),
        "origamiDrawing": PatchGuide("Records a stroke for each touch.", inputs: ["position": "Point to record.", "sample": "Draw while on.", "reset": "Clear all strokes."], outputs: ["shape": "Recorded strokes.", "structure": "Object with a path field when the drawing has strokes."], tags: ["drawing", "path"]),
    ]
}
