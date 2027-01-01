import Foundation
import PaperEngine
import PaperModel

nonisolated extension OrigamiGraph.SourcePatch {
    var scalarKind: String? {
        switch builtin {
        case 1011: "origamiLength"
        case 1013: "origamiSine"
        case 1014: "origamiCosine"
        case 1015: "origamiPower"
        case 1016: "origamiSquareRoot"
        case 4019: "origamiCombinerBasic"
        case 4024: "origamiOptionEqualsLegacy"
        case 4037: "origamiOptionEquals"
        default: nil
        }
    }
}

nonisolated extension OrigamiGraph {
    mutating func createScalarSignal(_ source: SourcePatch, kind: String, id: UInt64, unplaced: inout Int) throws {
        // The combiner's Value is renamed to the property. Its hidden Start has a
        // smaller tag but comes last. Option choices and Power operands use order.
        var inputs = source.inputs
        var outputs = source.outputs
        if source.builtin == 4019, inputs.count == 3, Set(inputs.map(\.tag)) == [1, 2, 3] {
            inputs = [UInt64(1), 3, 2].compactMap { tag in source.inputs.first { $0.tag == tag } }
        }
        let comparison = source.builtin == 4024 || source.builtin == 4037
        if comparison {
            if let index = inputs.firstIndex(where: { $0.tag == 10 }), index != 0 {
                let value = inputs.remove(at: index)
                inputs.insert(value, at: 0)
            }
            if outputs.count == 2, outputs[0].tag == 100 || outputs[1].tag == 101 { outputs.swapAt(0, 1) }
        }
        let typed = source.builtin == 4019 ? (inputs.dropFirst().last ?? outputs.first) : inputs.first
        let index = typed?.type == 6 && source.builtin != 1013 && source.builtin != 1014
        let registry = PatchRegistry.standard
        var node = PatchNode(kind: kind + (index ? "Index" : ""), name: source.name.isEmpty ? nil : source.name)
        guard let definition = registry.definition(node.kind) else { throw OrigamiImport.Error.invalidGraph }
        if definition.isGeneric, let typed {
            let type: PortType?
            switch typed.type {
            case 13 where typed.subtype != 1: type = .json
            case 24, 26: type = .array
            case 19: type = comparison || source.builtin == 4019 ? .array : .number
            case 20: type = comparison || source.builtin == 4019 ? .array : .size
            case 14, 15, 21, 23, 25, 28, 29: type = .text
            default: type = typed.signalType ?? (values[typed.id] ?? typed.defaultValue)?.type
            }
            if let type, definition.genericTypes.contains(type) {
                node.valueType = type
            } else if typed.type != nil {
                warnings.append("“\(definition.name)” uses a value type Tango can’t represent and was omitted.")
                return
            }
        }
        if let variable = definition.variableInputs {
            node.inputCount = inputs.count - definition.inputs.count + 1
            guard let count = node.inputCount, variable.range.contains(count) else {
                warnings.append("“\(definition.name)” needs 2–100 \(comparison ? "choices" : "inputs") and was omitted.")
                return
            }
        }
        let native = registry.ports(for: node)
        guard inputs.count == native.inputs.count, outputs.count == native.outputs.count else {
            warnings.append("“\(definition.name)” has an unexpected number of ports and was omitted.")
            return
        }
        if let position = source.position { node.position = position }
        else {
            node.position = .init(x: Double(unplaced % 5) * 360, y: Double(unplaced / 5) * 360)
            unplaced += 1
        }
        var mapped: [UInt64: String] = [:]
        for (port, target) in zip(inputs, native.inputs) {
            mapped[port.id] = target.id
            guard target.type != .pulse, let literal = try scalarLiteral(port, builtin: source.builtin) else { continue }
            switch (literal, target.type) {
            case let (.number(n), .color): node.inputs[target.id] = .color(.init(white: n, alpha: n))
            case let (.point(p), .number): node.inputs[target.id] = .number(p.x)
            case let (.size(s), .number): node.inputs[target.id] = .number(s.width)
            case let (.color(c), .number): node.inputs[target.id] = .number(c.red)
            default: node.inputs[target.id] = literal.coerced(to: target.type)
            }
        }
        for (port, output) in zip(outputs, native.outputs) { mapped[port.id] = output.id }
        nodes[id] = node
        ports[id] = mapped
    }

    mutating func scalarLiteral(_ port: SourcePort, builtin: UInt64) throws -> Value? {
        let value = values[port.id] ?? port.defaultValue
        let raw = valueTables[port.id] ?? port.defaultTable
        if let raw {
            let type = try buffer.scalar(raw, 0, 1)
            switch type {
            case 7, 8, 9, 14, 15, 21, 23, 25, 27, 29:
                let resource = try buffer.scalar(raw, 7, 8)
                if let value { return value }
                if let name = resourceNames[resource] { return .text(name) }
                return .text(resource == 0 ? "" : String(resource))
            case 10: return try shapeValue(raw)
            case 13:
                if let object = try buffer.table(raw, 10) {
                    var remaining = 100_000
                    return try buffer.scalarObject(object, depth: 0, remaining: &remaining)
                }
            case 18:
                // Decode the same range overrides as a Text view, without collapsing
                // a full-length range into the view's own formatting controls.
                var style = port
                style.tag = 189
                var text = Layer(name: "", kind: .text)
                try applyText(.init(builtin: 7002, prototype: "", name: "", inputs: [style], outputs: []), to: &text)
                return text.value(.textStyles)
            case 24:
                guard let path = try buffer.table(raw, 16) else { return .array([]) }
                return .array(try buffer.vector(path, 0).map { step in
                    .object(["patch": .text(String(try buffer.scalar(step, 0, 8))),
                             "index": .text(String(try buffer.scalar(step, 1, 8)))])
                })
            case 26:
                guard let effects = try buffer.table(raw, 18) else { return .array([]) }
                var remaining = 100_000
                return .array(try buffer.vector(effects, 0).map { effect in
                    var fields: [String: Value] = [
                        "filter": .text(try buffer.string(effect, 0) ?? ""),
                        "input": .text(try buffer.string(effect, 1) ?? ""),
                        "value": .number(try buffer.field(effect, 2).map(buffer.double) ?? 0),
                    ]
                    if let parameters = try buffer.table(effect, 3) {
                        fields["parameters"] = try buffer.scalarObject(parameters, depth: 0, remaining: &remaining)
                    }
                    return .object(fields)
                })
            case 28:
                guard let data = try buffer.table(raw, 19), let bytes = try buffer.table(data, 0) else { return .text("") }
                let count = Int(try buffer.uint(bytes, 4))
                guard count <= buffer.data.count - bytes - 4 else { throw OrigamiImport.Error.invalidGraph }
                let start = buffer.data.startIndex + bytes + 4
                return .text(buffer.data[start..<(start + count)].base64EncodedString())
            case 30:
                if let gradient = try buffer.table(raw, 20), try buffer.scalar(gradient, 1, 1) != 0 {
                    warnings.append("A gradient on “\(port.name)” uses its first color in Tango.")
                }
            case 16, 17, 19, 20:
                if (type == 19 || type == 20) && (builtin == 4019 || builtin == 4024 || builtin == 4037) {
                    return try buffer.value(raw)
                }
                let size = type == 17 || type == 20
                let dimension = type == 16 || type == 17
                guard let payload = try buffer.table(raw, (dimension ? 11 : 14) + (size ? 1 : 0)) else { return value }
                func axis(_ table: Int) throws -> Double {
                    let mode = try buffer.scalar(table, 0, 1)
                    let number = try buffer.field(table, 1).map { try buffer.double($0) } ?? 0
                    if mode != 0 && builtin != 1011 {
                        warnings.append("A size or spacing mode on “\(port.name)” was converted to a number.")
                    }
                    return mode == 0 || (dimension && mode == 3) || (!size && builtin == 1011) ? number : 0
                }
                if !size { return .number(try axis(payload)) }
                return try .size(.init(width: buffer.table(payload, 0).map(axis) ?? 0,
                                       height: buffer.table(payload, 1).map(axis) ?? 0))
            default: break
            }
        }
        if port.type == 2 {
            if let vector = try arrayLiteral(port) { return vector }
            if case .array = value { return value }
            if case let .point(p) = value { return .array([.number(p.x), .number(p.y), .number(0)]) }
            return .array(Array(repeating: value ?? .number(0), count: 3))
        }
        if port.isCornerRadius, let value, let radii = OrigamiCornerRadii(value: value) { return radii.arrayValue }
        if port.type == 3 {
            if port.signalType == .array {
                if let vector = try arrayLiteral(port) { return vector }
                if case let .color(c) = value { return .array([c.red, c.green, c.blue, c.alpha].map(Value.number)) }
                return value ?? .array(Array(repeating: .number(0), count: 4))
            }
            return value ?? .color(.clear)
        }
        return value
    }
}

nonisolated extension OrigamiFlatbuffer {
    // UnstructuredF stores the selected JSON value, not its printed representation.
    // Also reads a layer effect's additional parameters (`storedLayerEffects`).
    func scalarObject(_ object: Int, depth: Int, remaining: inout Int) throws -> Value? {
        guard depth < 128, remaining > 0 else { throw OrigamiImport.Error.invalidGraph }
        remaining -= 1
        switch try scalar(object, 0, 1) {
        case 1:
            var result: [String: Value] = [:]
            for entry in try vector(object, 1) {
                guard let key = try string(entry, 0), let child = try table(entry, 1) else { throw OrigamiImport.Error.invalidGraph }
                result[key] = try scalarObject(child, depth: depth + 1, remaining: &remaining)
            }
            return .object(result)
        case 2:
            guard let array = try table(object, 2) else { return .array([]) }
            return .array(try vector(array, 0).map { child in
                try scalarObject(child, depth: depth + 1, remaining: &remaining) ?? .object([:])
            })
        case 3: return .number(try field(object, 3).map(double) ?? 0)
        case 4: return .number(Double(Int64(bitPattern: try scalar(object, 4, 8))))
        case 5: return .text(String(try scalar(object, 4, 8)))
        case 6: return .text(try string(object, 5) ?? "")
        case 7:
            guard let resource = try table(object, 6) else { return nil }
            return .object(["type": .number(Double(try scalar(resource, 0, 1))),
                            "id": .text(String(try scalar(resource, 1, 8)))])
        case 8: return .bool(try scalar(object, 7, 1) != 0)
        default: return nil
        }
    }
}
