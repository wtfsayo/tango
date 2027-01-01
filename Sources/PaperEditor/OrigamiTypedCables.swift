import PaperEngine
import PaperModel

nonisolated extension OrigamiGraph {
    // Keep the original JSON output for untyped consumers. A typed reader is
    // shared only by cables from that output requesting the same conversion.
    mutating func jsonCable(_ output: PortRef, as type: PortType, at origin: Point2,
                            readers: inout [PortRef: [PortType: PortRef]], cables: inout [Connection]) -> PortRef? {
        if let reader = readers[output]?[type] { return reader }
        guard PatchRegistry.standard.definition("origamiReadJSON")?.genericTypes.contains(type) == true else { return nil }
        var read = PatchNode(kind: "origamiReadJSON", position: .init(x: origin.x - 288, y: origin.y), valueType: type)
        if type == .color, sourceProfile == .displayP3 {
            read.inputs["colorSpace"] = .text(OrigamiColorSpace.displayP3.rawValue)
        }
        generated.append(read)
        cables.append(.init(from: output, to: .init(node: read.id, port: "json")))
        let reader = PortRef(node: read.id, port: "value")
        readers[output, default: [:]][type] = reader
        return reader
    }

    // ToBoolVisitor reads X != 0 || Y != 0. Combine before detecting edges:
    // moving from (1, 0) to (0, 1) must not fire a second pulse.
    mutating func pointState(_ output: PortRef, at origin: Point2, cables: inout [Connection]) -> PortRef {
        let split = PatchNode(kind: "splitPoint", position: .init(x: origin.x - 576, y: origin.y))
        let either = PatchNode(kind: "or", position: .init(x: origin.x - 288, y: origin.y))
        generated.append(split)
        generated.append(either)
        cables.append(.init(from: output, to: .init(node: split.id, port: "point")))
        cables.append(.init(from: .init(node: split.id, port: "x"), to: .init(node: either.id, port: "a")))
        cables.append(.init(from: .init(node: split.id, port: "y"), to: .init(node: either.id, port: "b")))
        return .init(node: either.id, port: "result")
    }

    mutating func layoutAlignmentCable(_ output: PortRef, patch: SourcePatch, id: UInt64, layer: Layer,
                                       target: PortRef, at origin: Point2, cables: inout [Connection]) -> PortRef {
        let spacing = patch.inputs.first(where: \.isLayoutSpacing)
        let layout: NodeID
        if let spacing, let route = routedInputs[id]?[spacing.id], route.port == "value" {
            // Presentation already wired the live direction and spacing to Distribution.
            layout = route.node
        } else {
            var node = PatchNode(kind: "origamiSpacingLayout", position: .init(x: origin.x - 288, y: origin.y))
            layout = node.id
            node.inputs["axis"] = (screenContainers[id]?.sublayer ?? layer).value(.axis)
            if let spacing { node.inputs["value"] = values[spacing.id] ?? spacing.defaultValue }
            if let direction = patch.inputs.first(where: { $0.tag == 401 || $0.name == "Direction" }),
               let route = routedInputs[id]?[direction.id], route.port == "direction" {
                cables.append(.init(from: .init(node: route.node, port: "axis"), to: .init(node: layout, port: "axis")))
            }
            generated.append(node)
            cables.append(.init(from: .init(node: layout, port: "distribution"),
                                to: .init(node: target.node, port: LayerProperty.distribution.rawValue)))
        }
        cables.append(.init(from: output, to: .init(node: layout, port: "alignment")))
        return .init(node: layout, port: "crossAlignment")
    }
}
