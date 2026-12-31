import Foundation
import PaperModel
import PaperEngine

nonisolated extension OrigamiGraph {
    func handlesSpatial(_ source: SourcePatch) -> Bool {
        source.builtin == 8001 || source.builtin == 8004 || source.prototype == "builtin.layer.convertPosition"
    }

    mutating func prepareSpatial() throws {
        for id in patchOrder {
            guard let source = patches[id] else { continue }
            if handlesSpatial(source) {
                let make = source.builtin == 8001
                let convert = source.prototype == "builtin.layer.convertPosition"
                var node = PatchNode(kind: convert ? "origamiConvertPosition" : make ? "vector3D" : "split3D",
                                     name: source.name.isEmpty ? nil : source.name)
                if let position = source.position { node.position = position }
                let inputNames = convert ? ["from", "position", "anchor", "to", "toAnchor"] : make ? ["x", "y", "z"] : ["vector"]
                let outputNames = convert ? ["position", "error"] : make ? ["vector"] : ["x", "y", "z"]
                for (port, name) in zip(source.inputs, inputNames) {
                    ports[id, default: [:]][port.id] = name
                    if convert && (name == "from" || name == "to") {
                        if let target = targets[port.id], target != 0 {
                            node.inputs[name] = .text(layers[target]?.id.uuidString ?? "missing")
                        }
                    } else if (convert && name == "position") || (!make && !convert && name == "vector") {
                        if let raw = valueTables[port.id] ?? port.defaultTable,
                           try buffer.scalar(raw, 0, 1) == 2, let vector = try buffer.field(raw, 3) {
                            node.inputs[name] = .array([.number(try buffer.double(vector)),
                                                        .number(try buffer.double(vector + 8)),
                                                        .number(try buffer.double(vector + 16))])
                        }
                    } else if let value = values[port.id] ?? port.defaultValue {
                        node.inputs[name] = value
                    }
                }
                for (port, name) in zip(source.outputs, outputNames) { ports[id, default: [:]][port.id] = name }
                nodes[id] = node
            }
            guard var layer = layers[id] else { continue }
            for port in source.inputs {
                let name = port.name.lowercased()
                guard ["position", "rotation", "pivot"].contains(name),
                      let raw = valueTables[port.id] ?? port.defaultTable,
                      try buffer.scalar(raw, 0, 1) == 2,
                      let vector = try buffer.field(raw, 3) else { continue }
                let x = try buffer.double(vector), y = try buffer.double(vector + 8), z = try buffer.double(vector + 16)
                switch name {
                case "position":
                    layer.set(.position, .point(.init(x: x, y: y)))
                    layer.set(.positionZ, .number(z))
                case "rotation":
                    layer.set(.rotationX, .number(x)); layer.set(.rotationY, .number(y)); layer.set(.rotation, .number(z))
                case "pivot":
                    layer.set(.pivot, .point(Point2(x: x, y: y))); layer.set(.pivotZ, .number(z))
                default: break
                }
            }
            layers[id] = layer
        }
    }

    mutating func connectSpatial(screen: Layer, cables: inout [Connection]) throws {
        for id in patchOrder {
            guard let source = patches[id] else { continue }
            if layers[id] != nil, let view = nodes[id] {
                for port in source.inputs where ["position", "rotation", "pivot"].contains(port.name.lowercased()) {
                    guard connections.contains(where: { $0.2 == id && $0.3 == port.id }) else { continue }
                    let name = port.name.lowercased()
                    let split = PatchNode(kind: "split3D", position: .init(x: view.position.x - 300, y: view.position.y))
                    generated.append(split)
                    routedInputs[id, default: [:]][port.id] = .init(node: split.id, port: "vector")
                    if name == "rotation" {
                        for (axis, input) in [("x", "rotationX"), ("y", "rotationY"), ("z", "rotation")] {
                            cables.append(Connection(from: .init(node: split.id, port: axis), to: .init(node: view.id, port: input)))
                        }
                    } else {
                        let join = PatchNode(kind: "makePoint", position: .init(x: view.position.x - 150, y: view.position.y))
                        generated.append(join)
                        for axis in ["x", "y"] {
                            cables.append(Connection(from: .init(node: split.id, port: axis), to: .init(node: join.id, port: axis)))
                        }
                        cables.append(Connection(from: .init(node: join.id, port: "point"), to: .init(node: view.id, port: name)))
                        cables.append(Connection(from: .init(node: split.id, port: "z"), to: .init(node: view.id, port: name == "position" ? "positionZ" : "pivotZ")))
                    }
                }
            }
            if source.builtin == 7100,
               let port = source.outputs.first(where: { $0.name == "Position" }),
               connections.contains(where: { $0.0 == id && $0.1 == port.id }),
               let input = source.inputs.first(where: { $0.name == "Layer" }),
               let target = targets[input.id], let view = nodes[target] {
                let join = PatchNode(kind: "makePoint", position: .init(x: view.position.x + 300, y: view.position.y))
                generated.append(join)
                for (axis, output) in [("x", "frameX"), ("y", "frameY")] {
                    cables.append(Connection(from: .init(node: view.id, port: output), to: .init(node: join.id, port: axis)))
                }
                routedOutputs[id, default: [:]][port.id] = .init(node: join.id, port: "point")
            }
        }
    }
}
