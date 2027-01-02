import Foundation
import PaperModel
import PaperEngine

nonisolated extension OrigamiFlatbuffer {
    /// An UNSTRUCTURED constant (`UnstructuredF`, schemas/unstructured.fbs) as Tango JSON, as
    /// `__UnPackUnstructured` (foundation/unstructured_schema_helpers.cpp) reads it: a map
    /// skips entries without a key or value and keeps a repeated key's first value; an
    /// unknown type is UNDEFINED. Fields: 0 type, 1 mapVal [MapF{key, value}], 2 arrayVal
    /// ArrayF{value}, 3 floatVal, 4 intVal, 5 strVal, 6 resourceVal, 7 boolVal.
    /// Numbers that are not finite become the nearest finite ones, as Parse JSON's do.
    func unstructured(_ table: Int) throws -> Value {
        var budget = 100_000
        return try unstructured(table, depth: 0, budget: &budget)
    }

    private func unstructured(_ table: Int, depth: Int, budget: inout Int) throws -> Value {
        // Offsets only point forward, but tables may be shared: bound the expanded size.
        // FlatBuffers' verifier stops at 64 levels of nesting.
        guard depth <= 64, budget > 0 else { throw OrigamiImport.Error.invalidGraph }
        budget -= 1
        switch try scalar(table, 0, 1) {
        case 1:
            var fields: [String: Value] = [:]
            for entry in try vector(table, 1) {
                guard let key = try string(entry, 0), let value = try self.table(entry, 1) else { continue }
                let item = try unstructured(value, depth: depth + 1, budget: &budget)
                if fields[key] == nil { fields[key] = item }
            }
            return .object(fields)
        case 2:
            guard let array = try self.table(table, 2) else { return .array([]) }
            return .array(try vector(array, 0).map { try unstructured($0, depth: depth + 1, budget: &budget) })
        case 3:
            return .number(try field(table, 3).map { Double(bitPattern: try uint($0, 8)).clampedFinite } ?? 0)
        case 4:
            return .number(Double(Int64(bitPattern: try scalar(table, 4, 8))))
        case 5:
            // An ID prints as its unsigned digits.
            return .text(String(try scalar(table, 4, 8)))
        case 6:
            return .text(try string(table, 5) ?? "")
        case 8:
            return .bool(try scalar(table, 7, 1) != 0)
        default:
            // UNDEFINED, and a resource reference, whose text is empty.
            return OrigamiJSON.undefined
        }
    }
}

nonisolated extension OrigamiGraph {
    /// DATAFILE values are resource IDs in Origami. Carry the archived JSON text instead
    /// so a Value or Option Picker can still select a file, without runtime file access.
    mutating func readDataFiles(_ resources: [UInt64: OrigamiImageResource]) {
        for (id, resource) in resources where resource.type == 14 {
            guard let name = resourceNames[id], let bytes = assets[name] else { continue }
            guard let text = String(data: bytes, encoding: .utf8) else {
                warnings.append("JSON File “\(name)” isn’t UTF-8. Its contents were left empty.")
                continue
            }
            dataFiles[id] = text
            if Value.parseJSON(bytes) == nil {
                warnings.append("JSON File “\(name)” contains invalid JSON. Edit the text to read its contents.")
            }
        }
    }

    mutating func checkDataFile(_ table: Int, port: UInt64) throws {
        let id = try buffer.scalar(table, 7, 8)
        if id != 0, dataFiles[id] == nil {
            warnings.append("JSON File resource \(id) referenced by port \(port) was missing or not a readable data file.")
        }
    }

    /// Origami's structure builtins (Engine/builtins/structure_patches.h and
    /// structure_formatter.h): their Tango kinds, and each source port tag's Tango port.
    private static let structurePatches: [UInt64: (kind: String, inputs: [UInt64: String], outputs: [UInt64: String])] = [
        9001: ("origamiJSONToText", [1: "json"], [2: "text"]),
        9002: ("origamiValueAtIndex", [1: "array", 2: "index"], [10: "value"]),
        9003: ("origamiValueForKey", [1: "object", 2: "key"], [10: "value"]),
        9006: ("origamiArrayAppend", [1: "array", 2: "item", 3: "append"], [10: "array"]),
        9007: ("origamiJSONArray", [:], [10: "array"]),
        9008: ("origamiSubarray", [1: "array", 2: "location", 3: "length"], [10: "subarray"]),
        9009: ("origamiDataFile", [10: "resource"], [100: "contents"]),
        9010: ("origamiJSONObject", [1: "key", 2: "value"], [100: "object"]),
        9011: ("origamiSetValueForKey", [1: "object", 2: "key", 3: "value"], [100: "object"]),
        9012: ("origamiValueAtPath", [1: "object", 2: "path"], [10: "value"]),
        9013: ("origamiIndexOf", [1: "array", 2: "item"], [11: "index", 10: "contains"]),
        9014: ("origamiIndexOf", [1: "array", 2: "item"], [11: "index", 10: "contains"]),
        9015: ("origamiArrayReverse", [1: "array"], [10: "array"]),
        9016: ("origamiArraySort", [1: "array", 2: "ascending"], [10: "array"]),
        9017: ("origamiGetKeys", [1: "object"], [10: "keys"]),
        9018: ("origamiArrayJoin", [:], [10: "array"]),
        9019: ("origamiJSONToShape", [1: "json", 3: "coordinateSpace"], [2: "shape", 4: "error"]),
        9020: ("origamiJSONToLottie", [1: "json"], [100: "animation", 101: "error"]),
        9021: ("origamiObjectJoin", [:], [10: "object"]),
        9022: ("origamiTextToJSON", [1: "text"], [2: "json"]),
    ]

    func handlesStructure(_ source: SourcePatch) -> Bool { Self.structurePatches[source.builtin] != nil }

    /// Legacy VEC4 and modern COLOR share an editable color port, but not a JSON representation.
    private static func structureType(_ port: SourcePort) -> PortType? {
        switch port.type {
        case nil, 13?: .json
        case 0?, 6?, 16?: .number
        case 5?: .bool
        case 11?: .text
        case 1?: port.subtype == 2 ? .size : .point
        case 17?: .size
        case 30?: .color
        case 3? where port.subtype == 4: .color
        default: nil
        }
    }

    mutating func prepareStructure() throws {
        let registry = PatchRegistry.standard
        for id in patchOrder {
            guard let source = patches[id], let spec = Self.structurePatches[source.builtin] else { continue }
            var node = PatchNode(kind: spec.kind, position: source.position ?? .zero, name: source.name.isEmpty ? nil : source.name)
            func port(_ ports: [SourcePort], tag: UInt64, index: Int) -> SourcePort? {
                ports.first { $0.tag == tag } ?? (ports.indices.contains(index) ? ports[index] : nil)
            }
            // The variant's type: the Value output of a reader, the Value input of a writer.
            let variant: SourcePort?
            switch source.builtin {
            case 9002, 9003, 9012: variant = port(source.outputs, tag: 10, index: 0)
            case 9007: variant = source.inputs.first
            case 9010, 9013, 9014: variant = port(source.inputs, tag: 2, index: 1)
            case 9011: variant = port(source.inputs, tag: 3, index: 2)
            default: variant = nil
            }
            if let variant {
                if let type = Self.structureType(variant) {
                    node.valueType = type
                    if variant.type == 3, variant.subtype == 4 {
                        node.origamiJSONVectorSpace = sourceProfile == .displayP3 ? .displayP3 : .sRGB
                    }
                } else {
                    node.valueType = .json
                    warnings.append("“\(source.name.isEmpty ? source.prototype : source.name)” reads its value as a type Tango’s JSON patches don’t hold; it was read as JSON.")
                }
            }
            var mapped: [UInt64: String] = [:]
            if spec.inputs.isEmpty { node.inputCount = source.inputs.count }
            let native = registry.ports(for: node)
            if spec.inputs.isEmpty {
                node.inputCount = native.inputs.count
                if source.inputs.count > native.inputs.count { warnings.append("“\(source.name)” has more inputs than Tango supports.") }
                for (input, port) in zip(source.inputs, native.inputs) { mapped[input.id] = port.id }
            } else {
                // Untagged ports are in tag order.
                let byIndex = spec.inputs.sorted { $0.key < $1.key }.map(\.value)
                for (index, input) in source.inputs.enumerated() {
                    if let name = spec.inputs[input.tag] ?? (input.tag == 0 && index < byIndex.count ? byIndex[index] : nil) {
                        mapped[input.id] = name
                    }
                }
            }
            for (index, output) in source.outputs.enumerated() {
                if let name = spec.outputs[output.tag] {
                    mapped[output.id] = name
                } else if output.tag == 0, native.outputs.indices.contains(index) {
                    mapped[output.id] = native.outputs[index].id
                }
            }
            for input in source.inputs {
                guard let name = mapped[input.id], let type = native.input(name)?.type else { continue }
                let table = valueTables[input.id] ?? input.defaultTable
                let literal: Value?
                if source.builtin == 9009 {
                    guard let table, try buffer.scalar(table, 0, 1) == 14 else { continue }
                    if valueTables[input.id] == nil { try checkDataFile(table, port: input.id) }
                    literal = try self.literal(table)
                } else if type == .json {
                    literal = try jsonLiteral(input)?.coerced(to: type)
                } else if let table, try buffer.scalar(table, 0, 1) == 13 {
                    if type == .color, let space = node.origamiJSONVectorSpace {
                        literal = try jsonLiteral(input).map {
                            OrigamiJSON.readVectorColor($0, in: space == .displayP3 ? .displayP3 : .sRGB)
                        }
                    } else {
                        literal = try jsonLiteral(input).map { OrigamiJSON.read($0, as: type) }
                    }
                } else if type == .color, node.origamiJSONVectorSpace != nil {
                    literal = try arithmeticLiteral(input, type: type)
                } else {
                    literal = (values[input.id] ?? input.defaultValue)?.coerced(to: type)
                }
                if let literal { node.inputs[name] = literal }
            }
            nodes[id] = node
            ports[id] = mapped
        }
    }
}
