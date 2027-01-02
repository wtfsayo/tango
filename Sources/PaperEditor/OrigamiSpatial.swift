import Foundation
import PaperModel
import PaperEngine

nonisolated extension OrigamiGraph {
    // Both camera tilt and ordinary layer rotation are named "Rotation".
    static func perspectiveProperty(_ tag: UInt64) -> LayerProperty? {
        switch tag {
        case 12100: .perspective
        case 12101: .cameraOrigin
        case 12102: .cameraRotation
        case 41: .sublayerStacking
        case 417: .capBaseline
        default: nil
        }
    }
    func handlesSpatial(_ source: SourcePatch) -> Bool {
        source.builtin == 7112 || (source.builtin == 0 && source.prototype == "builtin.layer.convertPosition")
    }

    // ConvertPositionPatch.h: the declaration order is not the tag order.
    private static func conversionPort(_ port: SourcePort, input: Bool, index: Int) -> String? {
        switch (input, port.tag) {
        case (true, 1000), (false, 2000): return "position"
        case (true, 1001): return "anchor"
        case (true, 1002): return "from"
        case (true, 1003): return "to"
        case (true, 1004): return "toAnchor"
        case (false, 2001): return "error"
        case (_, 0):
            switch (input, port.name.lowercased()) {
            case (true, "from parent"): return "from"
            case (true, "to parent"): return "to"
            case (true, "anchor"): return "anchor"
            case (true, "to anchor"): return "toAnchor"
            case (false, "error"): return "error"
            case (_, "position"), (false, "converted position"): return "position"
            default:
                if port.type == 2 { return "position" }
                let order = input ? ["from", "position", "anchor", "to", "toAnchor"] : ["position", "error"]
                return order.indices.contains(index) ? order[index] : nil
            }
        default: return nil
        }
    }

    private func conversionParent(_ port: SourcePort) throws -> Value? {
        // Component expansion has already remapped references from the value map.
        let target: UInt64
        if let id = targets[port.id] {
            target = id
        } else if let raw = valueTables[port.id] ?? port.defaultTable {
            switch try buffer.scalar(raw, 0, 1) {
            case 13:
                guard let object = try buffer.table(raw, 10),
                      try (4...5).contains(buffer.scalar(object, 0, 1)) else { return .text("missing") }
                target = try buffer.scalar(object, 4, 8)
            case 24:
                guard let path = try buffer.table(raw, 16), let last = try buffer.vector(path, 0).last else { return nil }
                target = try buffer.scalar(last, 0, 8)
            default: return .text("missing")
            }
        } else {
            return nil
        }
        return target == 0 ? nil : .text(layers[target]?.id.uuidString ?? "missing")
    }

    private func conversionPosition(_ port: SourcePort) throws -> Value? {
        if let vector = try arrayLiteral(port) { return vector }
        guard let value = values[port.id] ?? port.defaultValue else { return nil }
        switch value {
        case .point, .size:
            let point = value.pointValue
            return .array([.number(point.x), .number(point.y), .number(0)])
        case .number: return .array([value, value, value])
        case .array: return value
        default: return nil
        }
    }

    private static func spatialAxis(_ port: SourcePort) -> String? {
        if port.type == 2 {
            switch port.tag {
            case 2: return "position"
            case 4: return "rotation"
            case 5: return "pivot"
            default: break
            }
        }
        let name = port.name.lowercased()
        return ["position", "rotation", "pivot"].contains(name) ? name : nil
    }

    mutating func prepareSpatial() throws {
        for id in patchOrder {
            guard let source = patches[id] else { continue }
            if handlesSpatial(source) {
                var node = PatchNode(kind: "origamiConvertPosition", position: source.position ?? .zero,
                                     name: source.name.isEmpty ? nil : source.name)
                for (index, port) in source.inputs.enumerated() {
                    guard let name = Self.conversionPort(port, input: true, index: index) else { continue }
                    ports[id, default: [:]][port.id] = name
                    switch name {
                    case "from", "to": node.inputs[name] = try conversionParent(port)
                    case "position":
                        // The cable adapters also need to know this is a VEC3 when
                        // the file supplies only a tag, or an older VEC2 literal.
                        if port.type != 2 { patches[id]?.inputs[index].type = 2 }
                        node.inputs[name] = try conversionPosition(port)
                    default: node.inputs[name] = values[port.id] ?? port.defaultValue
                    }
                }
                for (index, port) in source.outputs.enumerated() {
                    guard let name = Self.conversionPort(port, input: false, index: index) else { continue }
                    ports[id, default: [:]][port.id] = name
                    if name == "position", port.type != 2 { patches[id]?.outputs[index].type = 2 }
                }
                nodes[id] = node
            }
            guard var layer = layers[id] else { continue }
            for port in source.inputs {
                if source.builtin == 7025, port.isShaderSpecific { continue }
                if source.builtin == 7024, Self.perspectiveProperty(port.tag) != nil { continue }
                if source.builtin == Self.view3DBuiltin, port.isScene3DSpecific { continue }
                guard let name = Self.spatialAxis(port),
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

    /// Only auto axes follow edits to X. Keep even equal literals underneath a cable.
    func importScaleAxes(y: Double, z: Double, into layer: inout Layer) {
        if !OrigamiLayerScale.isAuto(y) { layer.set(.scaleY, .number(y)) }
        if !OrigamiLayerScale.isAuto(z) { layer.set(.scaleZ, .number(z)) }
    }

    /// The imported 2D view a cable into `target` scales, when `target` is its Scale.
    /// A Scene 3D view and a particle emitter's Scale are not the view's axes.
    func scaleTarget(_ id: UInt64, target: PortRef) -> Layer? {
        guard target.port == LayerProperty.scale.rawValue, let source = patches[id],
              source.builtin != Self.view3DBuiltin, source.builtin != 7005 else { return nil }
        // A material Screen's Scale reaches its content (`screenContentProperties`).
        if let content = screenContainers[id]?.sublayer, screenContainerViews[id]?.sublayer == target.node { return content }
        guard let node = nodes[id], node.id == target.node, node.kind == PatchKind.view,
              let layer = layers[id], layer.origamiTransform == true else { return nil }
        return layer
    }

    /// ToFloatVec3Visitor promotes points and sizes with a zero Z, not an auto Z.
    mutating func scaleCable(_ output: PortRef, vector: Bool, at origin: Point2,
                             cables: inout [Connection]) -> (x: PortRef, y: PortRef, z: PortRef) {
        let split = PatchNode(kind: vector ? "split3D" : "splitPoint", position: .init(x: origin.x - 288, y: origin.y))
        generated.append(split)
        cables.append(Connection(from: output, to: .init(node: split.id, port: vector ? "vector" : "point")))
        let depth: PortRef
        if vector {
            depth = .init(node: split.id, port: "z")
        } else {
            let zero = PatchNode(kind: "value", position: .init(x: origin.x - 288, y: origin.y + 216),
                                 name: "Scale Z", inputs: ["value": .number(0)], valueType: .number)
            generated.append(zero)
            depth = .init(node: zero.id, port: "value")
        }
        return (.init(node: split.id, port: "x"), .init(node: split.id, port: "y"), depth)
    }

    mutating func connectSpatial(screen: Layer, cables: inout [Connection]) throws {
        for id in patchOrder {
            guard let source = patches[id] else { continue }
            if layers[id] != nil, let view = nodes[id] {
                for port in source.inputs {
                    guard let name = Self.spatialAxis(port) else { continue }
                    if source.builtin == 7025, port.isShaderSpecific { continue }
                    if source.builtin == 7024, Self.perspectiveProperty(port.tag) != nil { continue }
                    if source.builtin == Self.view3DBuiltin, port.isScene3DSpecific { continue }
                    // Slider publishes Position as a Point, already mapped to the view.
                    if source.prototype == "ios.Slider", port.name == "Position", port.type == 1 { continue }
                    guard connections.contains(where: { $0.2 == id && $0.3 == port.id }) else { continue }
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
        }
    }
}
