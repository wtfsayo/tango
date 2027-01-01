import Foundation
import PaperEngine
import PaperModel

nonisolated extension OrigamiFlatbuffer {
    func arithmeticVariant(_ port: Int) throws -> Bool {
        guard let editor = try table(port, 5) else { return false }
        for entry in try vector(editor, 1) where try string(entry, 0) == "isVariant" {
            guard let value = try table(entry, 1) else { return false }
            return try scalar(value, 7, 1) != 0
        }
        return false
    }
}

nonisolated extension OrigamiGraph.SourcePort {
    var operand: OrigamiArithmetic.Operand? {
        switch type {
        case 0, 16: .number
        case 6: .index
        case 1: subtype == 2 ? .size : .point
        case 2: .vector3
        case 3: subtype == 4 ? .legacyColor : .vector4
        case 17: .size
        case 19: .spacingAxis
        case 20: .spacing
        case 30: .color
        default: nil
        }
    }
}

nonisolated extension OrigamiGraph.SourcePatch {
    var typedArithmetic: OrigamiArithmetic.Operation? {
        guard (1000...1003).contains(builtin) || (builtin == 0 && prototype.hasPrefix("builtin.math.")) else { return nil }
        // Only plain Float math matches Tango's number patches. An Integer patch reads each
        // operand through floatToInteger and its Division truncates (math_operators.h div_op).
        func typed(_ port: OrigamiGraph.SourcePort) -> Bool {
            guard let operand = port.operand else { return false }
            return operand != .number
        }
        guard inputs.contains(where: typed) || outputs.contains(where: typed) else { return nil }
        switch builtin {
        case 1000: return .add
        case 1001: return .subtract
        case 1002: return .multiply
        case 1003: return .divide
        default:
            switch prototype {
            case "builtin.math.add": return .add
            case "builtin.math.sub": return .subtract
            case "builtin.math.mul": return .multiply
            case "builtin.math.div": return .divide
            default: return nil
            }
        }
    }
}

nonisolated extension OrigamiGraph {
    mutating func createArithmetic(_ source: SourcePatch, operation: OrigamiArithmetic.Operation, id: UInt64, unplaced: inout Int) throws {
        // typeInfoForPatch checks marked inputs, then marked outputs, then the
        // last variable input. The result port drops the variant's subtype.
        let result = source.outputs.first { $0.tag == 1 } ?? source.outputs.first
        let variant = source.inputs.first(where: \.isVariant) ?? source.outputs.first(where: \.isVariant) ?? source.inputs.last
        guard let evaluation = variant?.operand ?? result?.operand else { throw OrigamiImport.Error.invalidGraph }
        let math = OrigamiArithmetic(inputs: source.inputs.map { $0.operand ?? evaluation }, evaluation: evaluation,
                                     output: result?.operand ?? evaluation, displayP3: sourceProfile == .displayP3)
        var node = PatchNode(kind: operation.rawValue, name: source.name.isEmpty ? nil : source.name,
                             inputCount: min(100, max(2, source.inputs.count)))
        node.origamiArithmetic = math
        if let position = source.position { node.position = position }
        else {
            node.position = .init(x: Double(unplaced % 5) * 360, y: Double(unplaced / 5) * 360)
            unplaced += 1
        }
        let native = PatchRegistry.standard.ports(for: node)
        if source.inputs.count > native.inputs.count { warnings.append("“\(operation.name)” has more inputs than Tango supports.") }
        for (port, target) in zip(source.inputs, native.inputs) {
            ports[id, default: [:]][port.id] = target.id
            node.inputs[target.id] = try arithmeticLiteral(port, type: target.type)
        }
        if let result { ports[id, default: [:]][result.id] = "result" }
        nodes[id] = node
    }

    mutating func arithmeticLiteral(_ port: SourcePort, type: PortType) throws -> Value? {
        let value = values[port.id] ?? port.defaultValue
        if let raw = valueTables[port.id] ?? port.defaultTable {
            switch try buffer.scalar(raw, 0, 1) {
            case 2:
                if let vector = try arrayLiteral(port) {
                    if port.type == 2 { return vector }
                    if port.type == 3 { return OrigamiVec4.read(vector) }
                }
            case 3, 30:
                if type == .color, case let .color(color)? = try buffer.value(raw) {
                    if let gradient = try buffer.table(raw, 20), try buffer.scalar(gradient, 1, 1) != 0 {
                        warnings.append("A gradient on “\(port.name)” uses its first color in Tango.")
                    }
                    let space: OrigamiColorSpace = sourceProfile == .displayP3 ? .displayP3 : .sRGB
                    return .color(space.color(fromSource: color))
                }
            case 16, 17:
                func axis(_ table: Int) throws -> Double {
                    let mode = try buffer.scalar(table, 0, 1)
                    guard mode == 0 || mode == 3 else { return 0 }
                    return try buffer.field(table, 1).map { try buffer.double($0) } ?? 0
                }
                if let pair = try buffer.table(raw, 12) {
                    return try .size(.init(width: buffer.table(pair, 0).map(axis) ?? 0, height: buffer.table(pair, 1).map(axis) ?? 0))
                }
                if let dimension = try buffer.table(raw, 11) { return try Value.number(axis(dimension)).coerced(to: type) }
            default: break
            }
        }
        guard let value else { return nil }
        if type == .array {
            switch port.type {
            case 2: return .array(Array(OrigamiVec4.read(value).arrayValue.prefix(3)))
            case 3: return OrigamiVec4.read(value)
            case 19: return OrigamiSpacing.pair(value).arrayValue[0]
            case 20: return OrigamiSpacing.pair(value)
            default: break
            }
        }
        if type == .color, case let .number(n) = value { return .color(.init(white: n, alpha: n)) }
        return value.coerced(to: type)
    }
}
