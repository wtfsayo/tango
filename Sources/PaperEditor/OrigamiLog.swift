import PaperEngine
import PaperModel

nonisolated extension OrigamiGraph.SourcePatch {
    var isLog: Bool { builtin == 1020 || (builtin == 0 && prototype == "builtin.debugOutputLog") }
}

nonisolated extension OrigamiGraph {
    /// DebugOutputLogPatch::Ports. A saved graph may reorder the ports, rename them,
    /// or retain a hidden type selector. Older graphs have only prototype order.
    mutating func createLog(_ source: SourcePatch, id: UInt64, unplaced: inout Int) throws {
        let name = source.name.isEmpty ? "Log" : source.name
        let inputs = source.inputs.filter { $0.tag != UInt64.max }
        var enable = inputs.first { $0.tag == 1 }
        var value = inputs.first { $0.tag == 2 }
        var untagged = inputs.lazy.filter { $0.tag == 0 }.makeIterator()
        if enable == nil { enable = untagged.next() }
        if value == nil { value = untagged.next() }
        guard let value, inputs.count == (enable == nil ? 1 : 2), source.outputs.isEmpty else {
            warnings.append("“\(name)” has unsupported Log ports and was omitted.")
            return
        }
        let variant = value.type == nil ? source.inputs.first { $0.tag == UInt64.max } ?? value : value
        guard let type = variantPortType(variant) else {
            warnings.append("“\(name)” logs a value type Tango can’t represent and was omitted.")
            return
        }
        var node = PatchNode(kind: "origamiLog", name: source.name.isEmpty ? nil : source.name, valueType: type)
        if let position = source.position { node.position = position }
        else {
            node.position = .init(x: Double(unplaced % 5) * 360, y: Double(unplaced / 5) * 360)
            unplaced += 1
        }
        switch variant.type {
        case 2: node.origamiLogType = .vec3
        case 3: node.origamiLogType = .vec4
        case 6: node.origamiLogType = .integer
        case 10: node.origamiLogType = .path
        case 16: node.origamiLogType = .dimension
        case 17: node.origamiLogType = .dimensionPair
        case 18: node.origamiLogType = .textAttributes
        case 19: node.origamiLogType = .spacing
        case 20: node.origamiLogType = .spacingPair
        case 24: node.origamiLogType = .patchIndexPath
        case 26: node.origamiLogType = .layerEffects
        case 28: node.origamiLogType = .rawData
        case 7, 8, 9, 14, 15, 21, 23, 25, 27, 29:
            warnings.append("“\(name)” logs Tango’s resource text instead of an Origami resource identifier.")
        default: break
        }
        var mapped = [value.id: "value"]
        if let enable {
            mapped[enable.id] = "enable"
            if let flag = values[enable.id] ?? enable.defaultValue { node.inputs["enable"] = flag.coerced(to: .bool) }
        }
        if type != .pulse {
            let literal = type == .json ? try jsonLiteral(value) : try scalarLiteral(value, builtin: 1020)
            if let stored = literal?.coerced(to: type) { node.inputs["value"] = stored }
            else if literal != nil || valueTables[value.id] != nil || value.defaultTable != nil {
                warnings.append("“\(name)” has an unsupported Log value. Tango’s default was used.")
            }
        }
        nodes[id] = node
        ports[id] = mapped
    }
}
