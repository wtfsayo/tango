import Foundation
import PaperEngine
import PaperModel

nonisolated extension OrigamiGraph.SourcePatch {
    /// Tango's own Equal allows a tolerance even for two numbers.
    var comparisonKind: String? {
        guard (3000...3004).contains(builtin), outputs.count == 1 else { return nil }
        let type = inputs.first?.type
        if builtin == 3000 { return type == 6 ? "origamiEqualsExactlyIndex" : "origamiEqualsExactly" }
        if inputs.count == 2 && (type == nil || type == 0 || type == 5) { return nil }
        let kind = ["origamiGreater", "origamiLess", "origamiGreaterEqual", "origamiLessEqual"][Int(builtin - 3001)]
        return kind + (type == 6 ? "Index" : "")
    }
}

nonisolated extension OrigamiGraph {
    mutating func createComparison(_ source: SourcePatch, kind: String, id: UInt64, unplaced: inout Int) throws {
        let registry = PatchRegistry.standard
        var node = PatchNode(kind: kind, name: source.name.isEmpty ? nil : source.name)
        if kind == "origamiEqualsExactly", let first = source.inputs.first {
            guard let type = variantPortType(first) else {
                warnings.append("“\(source.name.isEmpty ? "Equals Exactly" : source.name)” compares a value type Tango can’t represent and was omitted.")
                return
            }
            node.valueType = type
        }
        guard let definition = registry.definition(node.kind) else { throw OrigamiImport.Error.invalidGraph }
        guard let variable = definition.variableInputs, variable.range.contains(source.inputs.count) else {
            warnings.append("“\(definition.name)” needs 2–100 inputs and was omitted.")
            return
        }
        node.inputCount = source.inputs.count
        if let position = source.position {
            node.position = position
        } else {
            node.position = .init(x: Double(unplaced % 5) * 360, y: Double(unplaced / 5) * 360)
            unplaced += 1
        }
        let native = registry.ports(for: node)
        var mapped: [UInt64: String] = [:]
        for (port, target) in zip(source.inputs, native.inputs.suffix(source.inputs.count)) {
            mapped[port.id] = target.id
            guard target.type != .pulse, let literal = try comparisonLiteral(port, builtin: source.builtin),
                  let value = literal.coerced(to: target.type) else { continue }
            node.inputs[target.id] = value
        }
        if let output = source.outputs.first { mapped[output.id] = "result" }
        nodes[id] = node
        ports[id] = mapped
    }

    /// The Tango port for an arbitrary Origami value (Equals Exactly and Log).
    func variantPortType(_ port: SourcePort) -> PortType? {
        guard let type = port.type else { return (values[port.id] ?? port.defaultValue)?.type ?? .number }
        switch type {
        case 0, 6, 16: return .number
        case 1: return port.subtype == 2 ? .size : .point
        case 17: return .size
        case 3: return port.subtype == 4 ? .color : .array
        case 2, 10, 18, 19, 20, 24, 26: return .array
        case 30: return .color
        case 5: return port.subtype == 1 ? .pulse : .bool
        case 7, 8, 9, 11, 14, 15, 21, 23, 25, 27, 28, 29: return .text
        case 13: return port.subtype == 1 ? .text : .json
        default: return nil
        }
    }

    /// Dimension and DimensionVec2 constants keep every amount, whatever their mode;
    /// Spacing keeps its mode beside its amount. Other types decode as elsewhere.
    private mutating func comparisonLiteral(_ port: SourcePort, builtin: UInt64) throws -> Value? {
        guard let raw = valueTables[port.id] ?? port.defaultTable else { return values[port.id] ?? port.defaultValue }
        func amount(_ dimension: Int?) throws -> Double {
            try dimension.flatMap { try buffer.field($0, 1) }.map { try buffer.double($0) } ?? 0
        }
        switch try buffer.scalar(raw, 0, 1) {
        case 16: return .number(try amount(buffer.table(raw, 11)))
        case 17:
            let axes = try buffer.table(raw, 12)
            return .size(.init(width: try amount(axes.flatMap { try buffer.table($0, 0) }),
                               height: try amount(axes.flatMap { try buffer.table($0, 1) })))
        case 19, 20: return try buffer.value(raw)
        default: return try scalarLiteral(port, builtin: builtin)
        }
    }
}
