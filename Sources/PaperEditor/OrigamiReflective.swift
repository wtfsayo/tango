import PaperModel
import PaperEngine

nonisolated extension OrigamiGraph.SourcePatch {
    /// ReflectiveLayerPatch::prototypePatches, layer_ports.h. DRViewRenderer passes
    /// Background to tintColor, not CALayer.backgroundColor. The OSS DRReflectiveLayer
    /// just stores that color and Props, so neither should paint over the backdrop.
    func reflectiveProperty(_ port: OrigamiGraph.SourcePort) -> LayerProperty? {
        guard builtin == 7022 else { return nil }
        switch port.tag {
        case 6: return .reflectiveTint
        case 174: return .reflectiveProps
        default: return nil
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
