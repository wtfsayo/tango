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
        source.prototype == "builtin.layer.convertPosition"
    }

    mutating func prepareSpatial() throws {
        for id in patchOrder {
            guard let source = patches[id] else { continue }
            if handlesSpatial(source) {
                var node = PatchNode(kind: "origamiConvertPosition", position: source.position ?? .zero,
                                     name: source.name.isEmpty ? nil : source.name)
                for (port, name) in zip(source.inputs, ["from", "position", "anchor", "to", "toAnchor"]) {
                    ports[id, default: [:]][port.id] = name
                    if name == "from" || name == "to" {
                        if let target = targets[port.id], target != 0 {
                            node.inputs[name] = .text(layers[target]?.id.uuidString ?? "missing")
                        }
                    } else if name == "position" {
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
                for (port, name) in zip(source.outputs, ["position", "error"]) { ports[id, default: [:]][port.id] = name }
                nodes[id] = node
            }
            guard var layer = layers[id] else { continue }
            for port in source.inputs {
                if source.builtin == 7025, port.isShaderSpecific { continue }
                if source.builtin == 7024, Self.perspectiveProperty(port.tag) != nil { continue }
                if source.builtin == Self.view3DBuiltin, port.isScene3DSpecific { continue }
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
                for port in source.inputs where ["position", "rotation", "pivot"].contains(port.name.lowercased()) {
                    if source.builtin == 7025, port.isShaderSpecific { continue }
                    if source.builtin == 7024, Self.perspectiveProperty(port.tag) != nil { continue }
                    if source.builtin == Self.view3DBuiltin, port.isScene3DSpecific { continue }
                    // Slider publishes Position as a Point, already mapped to the view.
                    if source.prototype == "ios.Slider", port.name == "Position", port.type == 1 { continue }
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
        }
    }
}
