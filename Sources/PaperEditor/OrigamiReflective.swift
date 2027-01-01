import PaperModel
import PaperEngine

nonisolated extension OrigamiGraph.SourcePatch {
    /// Builtin::PRIVATE_REFLECTIVE_LAYER, PRIVATE_REFLECTIVE_CONTAINER and
    /// PRIVATE_REFLECTIVE_ELEMENT (builtins_generated.h).
    static let reflectiveLayerBuiltin: UInt64 = 7022
    static let reflectiveContainerBuiltin: UInt64 = 7027
    static let reflectiveElementBuiltin: UInt64 = 7028

    /// What a Reflective Container or Reflective Element is in the merged glass; nil for
    /// any other patch, the single Reflective Layer included.
    var reflectiveRole: Layer.ReflectiveRole? {
        switch builtin {
        case Self.reflectiveContainerBuiltin: .container
        case Self.reflectiveElementBuiltin: .element
        default: nil
        }
    }

    /// The view property a reflective layer's own port sets, by tag (layer_ports.h).
    /// ReflectiveLayerPatch::prototypePatches: DRViewRenderer passes Background to
    /// tintColor, not CALayer.backgroundColor. The OSS DRReflectiveLayer just stores that
    /// color and Props, so neither should paint over the backdrop.
    /// ReflectiveContainerLayerPatch: Background is the merged glass's tint the same way,
    /// beside Smoothness (176), Props (177) and Gaussian Radius (178).
    /// ReflectiveElementLayerPatch: Operation (179). Both also have Stack (41) and
    /// Cap & Baseline (417), which every container honours.
    func reflectiveProperty(_ port: OrigamiGraph.SourcePort) -> LayerProperty? {
        switch (builtin, port.tag) {
        case (Self.reflectiveLayerBuiltin, 6), (Self.reflectiveContainerBuiltin, 6): .reflectiveTint
        case (Self.reflectiveLayerBuiltin, 174), (Self.reflectiveContainerBuiltin, 177): .reflectiveProps
        case (Self.reflectiveContainerBuiltin, 176): .reflectiveSmoothness
        case (Self.reflectiveContainerBuiltin, 178): .reflectiveGaussianRadius
        case (Self.reflectiveElementBuiltin, 179): .reflectiveOperation
        case (Self.reflectiveContainerBuiltin, 41), (Self.reflectiveElementBuiltin, 41): .sublayerStacking
        case (Self.reflectiveContainerBuiltin, 417), (Self.reflectiveElementBuiltin, 417): .capBaseline
        default: nil
        }
    }

    /// A stored value as Origami's port holds it: Smoothness and Gaussian Radius are
    /// FLOAT with TypeInfo::MinimumValue(0), Operation and Stack are INTEGER.
    static func reflectiveValue(_ value: Value, for property: LayerProperty) -> Value {
        switch property {
        case .reflectiveSmoothness, .reflectiveGaussianRadius:
            guard let number = value.coerced(to: .number)?.numberValue else { return value }
            return .number(max(0, number))
        case .reflectiveOperation, .sublayerStacking:
            guard let number = value.coerced(to: .number)?.numberValue else { return value }
            return .number(Double(OrigamiAnimation.integer(number)))
        default:
            return value
        }
    }

    /// What the import says about a reflective layer: what it keeps that the open-source
    /// renderer does not draw. Nil for any other patch.
    func reflectiveWarning(name: String) -> String? {
        switch builtin {
        case Self.reflectiveLayerBuiltin:
            "“\(name)” keeps its tint and Props, but the open-source Reflective Layer draws no glass or reflections."
        case Self.reflectiveContainerBuiltin:
            "“\(name)” keeps its tint, Smoothness, Gaussian Radius and Props, but the open-source Reflective Container draws no merged glass. Its Reflective Elements show as plain views."
        case Self.reflectiveElementBuiltin:
            "“\(name)” keeps its Operation, but the open-source Reflective Element adds no shape to any glass. It shows as a plain view with its content."
        default:
            nil
        }
    }
}

nonisolated extension OrigamiGraph {
    /// A Reflective Container builds only its Reflective Element children
    /// (RenderStateBuilder.cpp, shouldSkipReflectiveContainerChild). Says which children of
    /// each container are kept in the document without being drawn.
    mutating func noteReflectiveContainerChildren(_ layers: [Layer]) {
        for layer in layers {
            if layer.kind == .view, layer.origamiReflective == .container {
                let skipped = layer.children.filter { !$0.joinsReflectiveContainer }.map { "“\($0.name)”" }
                if !skipped.isEmpty {
                    warnings.append("Reflective Container “\(layer.name)” shows only Reflective Elements. \(skipped.joined(separator: ", ")) stay in the document but are not drawn, laid out or touched.")
                }
            }
            noteReflectiveContainerChildren(layer.children)
        }
    }
}

nonisolated extension OrigamiGraph.SourcePort {
    // UNSTRUCTURED with subtype 1 is a layer reference, not a JSON value.
    var isJSONValue: Bool { type == 13 && subtype == 0 }
}

nonisolated extension OrigamiGraph {
    func jsonLiteral(_ port: SourcePort) throws -> Value? {
        guard let table = valueTables[port.id] ?? port.defaultTable, try buffer.scalar(table, 0, 1) == 13 else {
            return values[port.id] ?? port.defaultValue
        }
        return try buffer.table(table, 10).map { try buffer.unstructured($0) } ?? OrigamiJSON.undefined
    }
}
