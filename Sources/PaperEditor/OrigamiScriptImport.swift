import Foundation
import PaperEngine
import PaperModel

nonisolated extension OrigamiFlatbuffer {
    /// FlatBuffers may share vectors and strings. Bound expanded work, not just file size.
    struct EnumBudget {
        var entries = 100_000
        var bytes = 16 * 1024 * 1024
    }

    /// PortEditorData stores enum labels in the port's editorData map, not TypeInfoF.
    func enumOptions(_ port: Int, budget: inout EnumBudget) throws -> [String] {
        guard let editor = try table(port, 5) else { return [] }
        func entries(_ table: Int, _ slot: Int) throws -> [Int] {
            let items = try vector(table, slot)
            guard items.count <= budget.entries else { throw OrigamiImport.Error.invalidGraph }
            budget.entries -= items.count
            return items
        }
        func text(_ table: Int, _ slot: Int) throws -> String? {
            let value = try string(table, slot, limit: min(Self.stringLimit, budget.bytes))
            budget.bytes -= value?.utf8.count ?? 0
            return value
        }
        for entry in try entries(editor, 1) where try text(entry, 0) == "enumOptions" {
            guard let value = try table(entry, 1), try scalar(value, 0, 1) == 2,
                  let array = try table(value, 2) else { return [] }
            var labels: [String] = []
            for item in try entries(array, 0) {
                guard try scalar(item, 0, 1) == 6, let label = try text(item, 5) else { return [] }
                labels.append(label)
            }
            return labels
        }
        return []
    }
}

nonisolated extension OrigamiGraph.SourcePatch {
    var isScript: Bool {
        builtin == 12000 || builtin == 12001 ||
            (builtin == 0 && (prototype == "builtin.javascript" || prototype == "builtin.javascript.expression"))
    }
}

nonisolated extension OrigamiGraph.SourcePort {
    private var scriptType: PortType? {
        switch type {
        case 0, 1, 2, 3, 5, 6, 11, 30: signalType
        case 13 where isJSONValue: .json
        default: nil
        }
    }

    func scriptSlot(id: String, buffer: OrigamiFlatbuffer, budget: inout OrigamiFlatbuffer.EnumBudget) throws -> OrigamiScript.Slot? {
        guard let type = scriptType else { return nil }
        let initial: Value
        if type == .pulse {
            initial = .pulse(false)
        } else if type == .json, let table = defaultTable, try buffer.scalar(table, 0, 1) == 13 {
            initial = try buffer.table(table, 10).map { try buffer.unstructured($0) } ?? OrigamiJSON.undefined
        } else if type == .json {
            initial = defaultValue ?? OrigamiJSON.undefined
        } else if type == .array {
            // VEC3 and VEC4 must retain their width, including an all-zero default.
            let width = self.type == 2 ? 3 : 4
            if let table = defaultTable, try buffer.scalar(table, 0, 1) == self.type,
               let offset = try buffer.field(table, width) {
                initial = .array(try (0..<width).map { .number(try buffer.double(offset + 8 * $0)) })
            } else {
                initial = .array(Array(repeating: .number(defaultValue?.numberValue ?? 0), count: width))
            }
        } else {
            initial = defaultValue?.coerced(to: type) ?? Value.defaultValue(for: type)
        }
        let options = try enumPort.map { try buffer.enumOptions($0, budget: &budget) } ?? []
        return .init(id: id, name: name, type: type, defaultValue: initial, options: options)
    }
}

nonisolated extension OrigamiGraph {
    /// JavascriptPatch::evaluate reads the first loop row of input zero as the resource ID.
    /// Both builtins save their executable source there; an expression's title isn't its code.
    mutating func prepareScripts(_ resources: [UInt64: OrigamiImageResource]) throws {
        var scripts: [String: String] = [:]
        var remaining = OrigamiArchive.limit
        var connected: Set<UInt64>?
        for id in patchOrder {
            guard let source = patches[id], source.isScript else { continue }
            let expression = source.builtin == 12001 || (source.builtin == 0 && source.prototype == "builtin.javascript.expression")
            let name = source.name.isEmpty ? (expression ? "Math Expression" : "JavaScript") : source.name
            guard let hidden = source.inputs.first, hidden.type == 15,
                  let table = valueTables[hidden.id] ?? hidden.defaultTable,
                  try [6, 15].contains(buffer.scalar(table, 0, 1)) else {
                warnings.append("“\(name)” (patch \(id)) has no saved script reference and was omitted.")
                continue
            }
            if connected == nil { connected = Set(connections.lazy.map { $0.3 }) }
            if connected?.contains(hidden.id) == true {
                warnings.append("“\(name)” (patch \(id)) has a cabled script reference and was omitted. Only embedded scripts are supported.")
                continue
            }
            // ValueF.intVal holds the full unsigned ID bit pattern, not a Double.
            let resource = try buffer.scalar(table, 7, 8)
            guard resource != 0, resources[resource]?.type == 15, let file = resourceNames[resource], let data = scriptFiles[file] else {
                warnings.append("“\(name)” (patch \(id)) needs embedded script resource \(resource), which was missing or not a script. The patch was omitted.")
                continue
            }
            if scripts[file] == nil { scripts[file] = String(data: data, encoding: .utf8) ?? "" }
            guard let script = scripts[file], !script.isEmpty else {
                warnings.append("“\(name)” (patch \(id)) was omitted because script resource \(resource) is empty or isn’t UTF-8.")
                continue
            }
            // Each node stores its own source in the saved document, even when the archive shares it.
            guard data.count <= remaining else { throw OrigamiImport.Error.invalidGraph }
            remaining -= data.count
            var node = PatchNode(kind: PatchKind.javascript, position: source.position ?? .zero, name: name, script: script)
            var mapped: [UInt64: String] = [:]
            var tags = Set<UInt64>(), repeated = Set<UInt64>()
            for group in [source.inputs.dropFirst(), source.outputs[...]] {
                for port in group where !tags.insert(port.tag).inserted { repeated.insert(port.tag) }
            }
            func slots(_ ports: ArraySlice<SourcePort>, input: Bool) throws -> [OrigamiScript.Slot]? {
                var slots: [OrigamiScript.Slot] = []
                for (index, port) in ports.enumerated() {
                    let key = port.tag != 0 && !repeated.contains(port.tag) ? String(port.tag) : (input ? "input" : "output") + String(index)
                    guard port.id != hidden.id, mapped[port.id] == nil,
                          let slot = try port.scriptSlot(id: key, buffer: buffer, budget: &enumBudget) else {
                        warnings.append("“\(name)” (patch \(id)) has an unsupported or ambiguous script port \(port.id) (type \(port.type.map(String.init) ?? "unknown")). The patch was omitted.")
                        return nil
                    }
                    mapped[port.id] = key
                    slots.append(slot)
                    guard input, slot.type != .pulse else { continue }
                    guard valueTables[port.id] != nil else {
                        if port.defaultTable != nil { node.inputs[key] = slot.defaultValue }
                        continue
                    }
                    let stored: Value?
                    switch slot.type {
                    case .json: stored = try jsonLiteral(port)
                    case .array: stored = try arrayLiteral(port)
                    default: stored = values[port.id]?.coerced(to: slot.type)
                    }
                    if let stored {
                        node.inputs[key] = stored
                    } else {
                        warnings.append("“\(name)” (patch \(id)) couldn’t read script input \(port.id). Its saved default was used.")
                    }
                }
                return slots
            }
            // A missing slot would shift every later positional argument in the archived code.
            guard let inputs = try slots(source.inputs.dropFirst(), input: true),
                  let outputs = try slots(source.outputs[...], input: false) else { continue }
            node.origamiScript = OrigamiScript(inputs: inputs, outputs: outputs, expression: expression)
            nodes[id] = node
            ports[id] = mapped
        }
    }
}
