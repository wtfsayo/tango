import Foundation
import PaperEngine
import PaperModel

nonisolated extension OrigamiGraph.SourcePort {
    /// Origami's VEC4 CornerRadius: four radii in TL, TR, BL, BR order, not a color.
    var isCornerRadius: Bool { type == 3 && subtype == 13 }

    var signalType: PortType? {
        switch type {
        case 0, 6, 16: .number
        case 1: .point
        case 2: .array
        case 3 where subtype == 12: .array
        case 3 where subtype == 13: .array
        case 3, 30: .color
        case 5: subtype == 1 ? .pulse : .bool
        case 7, 8, 9, 11, 27: .text
        case 13 where subtype == 1: .text
        case 10, 18: .array
        case 17: .size
        default: nil
        }
    }
}

nonisolated extension OrigamiGraph {
    func arrayLiteral(_ port: SourcePort) throws -> Value? {
        guard let raw = valueTables[port.id] ?? port.defaultTable else { return nil }
        switch try buffer.scalar(raw, 0, 1) {
        case 2:
            guard let offset = try buffer.field(raw, 3) else { return .array([.number(0), .number(0), .number(0)]) }
            return .array(try [0, 8, 16].map { .number(try buffer.double(offset + $0)) })
        case 3 where port.subtype == 12:
            guard case let .color(c)? = values[port.id] ?? port.defaultValue else { return nil }
            let right = c.green == -10000 ? c.red : c.green
            return .array([c.red, right, c.blue == -10000 ? c.red : c.blue, c.alpha == -10000 ? right : c.alpha].map(Value.number))
        default: return nil
        }
    }

    mutating func readValues(_ map: Int?) throws {
        guard let map else { return }
        for entry in try buffer.vector(map, 0) {
            let id = try buffer.scalar(entry, 0, 8)
            guard let table = try buffer.table(entry, 1) else { continue }
            valueTables[id] = table
            let type = try buffer.scalar(table, 0, 1)
            if type == 7 || type == 8 || type == 9 || type == 27 {
                let resource = try buffer.scalar(table, 7, 8)
                if let name = resourceNames[resource] { values[id] = .text(name) }
                else if resource != 0 { warnings.append("Resource \(resource) referenced by port \(id) was not found.") }
            } else if type == 13, let object = try buffer.table(table, 10), try (4...5).contains(buffer.scalar(object, 0, 1)) {
                targets[id] = try buffer.scalar(object, 4, 8)
            } else if type == 24, let path = try buffer.table(table, 16) {
                if let last = try buffer.vector(path, 0).last { targets[id] = try buffer.scalar(last, 0, 8) }
            } else if let value = try buffer.value(table) {
                values[id] = value
            }
        }
    }

    // Local patch and port identifiers repeat in every instance. Give each copy its
    // own namespace, keeping the outer layer ID for hit targets and the hierarchy.
    mutating func expandComponents(_ local: Int?, cached: Int?, external: [Int]) throws {
        var definitions = try externalComponentDefinitions(external)
        for map in [cached, local].compactMap({ $0 }) {
            for entry in try buffer.vector(map, 0) {
                guard let key = try buffer.string(entry, 0), let value = try buffer.table(entry, 1) else { continue }
                definitions[key] = map == cached ? try buffer.table(value, 0) : value
            }
        }
        guard !definitions.isEmpty else { return }
        var reserved = Set(patchOrder)
        for patch in patches.values {
            reserved.formUnion(patch.inputs.map(\.id))
            reserved.formUnion(patch.outputs.map(\.id))
        }
        var next = UInt64.max
        func fresh() -> UInt64 {
            while !reserved.insert(next).inserted { next -= 1 }
            defer { next -= 1 }
            return next
        }
        var published: [UInt64: (UInt64, UInt64)] = [:]
        var depths: [UInt64: Int] = [:]
        var index = 0
        while index < patchOrder.count {
            let id = patchOrder[index]
            index += 1
            guard let instance = patches[id], instance.builtin == 7000, let definition = definitions[instance.prototype],
                  let root = try buffer.table(definition, 0), let hierarchy = try buffer.table(root, 3) else { continue }
            let children = try buffer.vector(hierarchy, 1)
            guard children.count == 1 else {
                // Long Press, Edge Swipe and the other logic components publish ports
                // only; their patches already run as builtins.
                if !children.isEmpty { warnings.append("“\(instance.name)” needs a component with a single root layer.") }
                continue
            }
            let depth = depths[id, default: 0]
            guard depth < 16 else { throw OrigamiImport.Error.invalidGraph }
            let body = try buffer.scalar(children[0], 0, 8), owner = try buffer.scalar(root, 0, 8)
            var inner = OrigamiGraph(data: buffer.data, assets: assets, sourceProfile: sourceProfile)
            inner.resourceNames = resourceNames
            try inner.readValues(buffer.table(definition, 1))
            try inner.collect(root, depth: 0, isRoot: true)
            guard inner.patches[body] != nil, inner.patchOrder.count <= 10_000 - patchOrder.count,
                  inner.portCount <= 100_000 - portCount, inner.connections.count <= 100_000 - connections.count else {
                throw OrigamiImport.Error.invalidGraph
            }
            warnings += inner.warnings
            portCount += inner.portCount
            var ids: [UInt64: UInt64] = [:]
            for old in inner.patchOrder { ids[old] = old == body ? id : fresh() }
            componentChildren[id] = (children[0], ids)
            var portIDs: [UInt64: UInt64] = [:]
            for old in inner.patchOrder {
                guard let new = ids[old], var patch = inner.patches[old] else { throw OrigamiImport.Error.invalidGraph }
                func copy(_ port: SourcePort) -> SourcePort {
                    let newID = fresh()
                    portIDs[port.id] = newID
                    values[newID] = inner.values[port.id]
                    valueTables[newID] = inner.valueTables[port.id]
                    if let target = inner.targets[port.id] { targets[newID] = ids[target] ?? target }
                    var result = port
                    result.id = newID
                    return result
                }
                patch.inputs = patch.inputs.map(copy)
                patch.outputs = patch.outputs.map(copy)
                if patch.prototype == "builtin.group.input" { patch.componentRoot = id }
                if new == id {
                    patch.name = instance.name
                    patch.position = instance.position
                } else {
                    depths[new] = depth + 1
                    patchOrder.append(new)
                }
                patches[new] = patch
            }
            var interface: [UInt64: SourcePort] = [:]
            for (slot, ports) in [(5, instance.inputs), (6, instance.outputs)] {
                for (offset, port) in try buffer.vector(root, slot).enumerated() {
                    let tag = try buffer.scalar(port, 1, 8)
                    let match = tag == 0 ? (offset < ports.count ? ports[offset] : nil) : ports.first { $0.tag == tag }
                    interface[try buffer.scalar(port, 0, 8)] = match
                }
            }
            for (a, x, b, y) in inner.connections {
                if a == owner, let outer = interface[x], let to = ids[b], let input = portIDs[y] {
                    let value = values[outer.id] ?? outer.defaultValue
                    let table = valueTables[outer.id] ?? outer.defaultTable
                    published[outer.id] = (to, input)
                    values[input] = value
                    valueTables[input] = table
                    targets[input] = targets[outer.id]
                    // The instance's authored value is what the body layers should hold as
                    // their own, not the component definition's default on the value patch.
                    if let source = inner.patches[b], passesValue(source) {
                        propagate(value, table: table, from: b, owner: owner, inner: inner,
                                  ids: ids, portIDs: portIDs, target: targets[outer.id])
                    }
                } else if b == owner, let outer = interface[y], let from = ids[a], let output = portIDs[x] {
                    published[outer.id] = (from, output)
                    componentOutputs[id, default: [:]][outer.id] = (patch: from, port: output)
                } else if let from = ids[a], let output = portIDs[x], let to = ids[b], let input = portIDs[y] {
                    connections.append((from, output, to, input))
                } else {
                    warnings.append("A connection from patch \(a) to \(b) in “\(instance.name)” has no matching published port and was omitted.")
                }
            }
        }
        for i in connections.indices {
            let (a, x, b, y) = connections[i]
            let from = published[x] ?? (a, x), to = published[y] ?? (b, y)
            connections[i] = (from.0, from.1, to.0, to.1)
        }
    }

    /// Whether a patch relays its input straight to its output, as the value patches a
    /// component uses to carry a published input into its body do.
    private func passesValue(_ patch: SourcePatch) -> Bool {
        (patch.builtin == 4001 || patch.builtin == 4018) && patch.inputs.count == 1 && patch.outputs.count == 1
    }

    /// Carries a published input's authored value and typed table through the value patches
    /// that relay it, so every layer and nested component it feeds starts with that value.
    private mutating func propagate(
        _ value: Value?, table: Int?, from source: UInt64, owner: UInt64,
        inner: OrigamiGraph, ids: [UInt64: UInt64], portIDs: [UInt64: UInt64], target: UInt64?
    ) {
        var queue = [source]
        var visited = Set<UInt64>()
        while let patch = queue.popLast() {
            guard visited.insert(patch).inserted else { continue }
            for (a, _, b, y) in inner.connections where a == patch && b != owner {
                guard ids[b] != nil, let input = portIDs[y] else { continue }
                if let value { values[input] = value }
                if let table { valueTables[input] = table }
                if let target { targets[input] = target }
                if let next = inner.patches[b], passesValue(next) { queue.append(b) }
            }
        }
    }

    mutating func bridgeVector(_ source: PortRef, to3D: Bool, at p: Point2, cables: inout [Connection]) -> PortRef {
        let split = PatchNode(kind: to3D ? "splitPoint" : "split3D", position: .init(x: p.x - 576, y: p.y))
        let join = PatchNode(kind: to3D ? "vector3D" : "makePoint", position: .init(x: p.x - 288, y: p.y))
        generated += [split, join]
        cables.append(.init(from: source, to: .init(node: split.id, port: to3D ? "point" : "vector")))
        for axis in ["x", "y"] { cables.append(.init(from: .init(node: split.id, port: axis), to: .init(node: join.id, port: axis))) }
        return .init(node: join.id, port: to3D ? "vector" : "point")
    }
}
