import Foundation
import PaperEngine
import PaperModel

nonisolated extension OrigamiGraph.SourcePort {
    /// Origami's VEC4 CornerRadius: four radii in TL, TR, BL, BR order, not a color.
    var isCornerRadius: Bool { type == 3 && subtype == 13 }

    var signalType: PortType? {
        switch type {
        case 0, 6, 16: .number
        case 1: subtype == 2 ? .size : .point
        case 2, 19, 20: .array
        case 3: subtype == 4 ? .color : .array
        case 30: .color
        case 5: subtype == 1 ? .pulse : .bool
        case 7, 8, 9, 11, 14, 27: .text
        case 13 where subtype == 1: .text
        // PATH, TEXT_ATTRIBUTES and LAYER_EFFECTS (a chain `LayerEffect` reads).
        case 10, 18, 26: .array
        case 17: .size
        default: nil
        }
    }
}

nonisolated extension OrigamiGraph {
    /// Where Origami evaluates what the import flattened, expanded or replaced. A path is a
    /// root graph patch ID, then each container's local patch ID down to the patch itself,
    /// as the definitions store them. Only an import with an observer keeps one.
    struct SourceTrace {
        /// Patches nested in Origami: flattened group members and expanded component copies.
        var paths: [UInt64: [UInt64]] = [:]
        /// The definition port ID behind each fresh port ID of an expanded copy.
        var ports: [UInt64: UInt64] = [:]
        /// The expanded instances around each copy, outermost first. A copy repeats with them.
        var enclosing: [UInt64: [UInt64]] = [:]
        /// Component instances with their own path, until expansion replaces them.
        var components: [UInt64: [UInt64]] = [:]
        /// Patches of bodies Origami evaluates and Tango does not import.
        var skipped: [SkippedPatch] = []
        /// Container paths whose body is not in the file, cannot be read or lies past the bounds.
        var opaque: [[UInt64]] = []
    }

    struct SkippedPatch {
        var path: [UInt64]
        var builtin: UInt64
        /// Definition port IDs.
        var outputs: [UInt64]
    }

    func arrayLiteral(_ port: SourcePort) throws -> Value? {
        guard let raw = valueTables[port.id] ?? port.defaultTable else { return nil }
        switch try buffer.scalar(raw, 0, 1) {
        case 2:
            guard let offset = try buffer.field(raw, 3) else { return .array([.number(0), .number(0), .number(0)]) }
            return .array(try [0, 8, 16].map { .number(try buffer.double(offset + $0)) })
        case 3 where port.signalType == .array && port.subtype != 12:
            return (values[port.id] ?? port.defaultValue).map(OrigamiVec4.read)
        case 3 where port.subtype == 12:
            guard case let .color(c)? = values[port.id] ?? port.defaultValue else { return nil }
            let right = c.green == -10000 ? c.red : c.green
            return .array([c.red, right, c.blue == -10000 ? c.red : c.blue, c.alpha == -10000 ? right : c.alpha].map(Value.number))
        default: return nil
        }
    }

    func literal(_ table: Int) throws -> Value? {
        switch try buffer.scalar(table, 0, 1) {
        case 7, 8, 9, 27:
            return try resourceNames[buffer.scalar(table, 7, 8)].map(Value.text)
        case 14:
            return .text(try dataFiles[buffer.scalar(table, 7, 8)] ?? "")
        default:
            return try buffer.value(table)
        }
    }

    mutating func readValues(_ map: Int?) throws {
        guard let map else { return }
        for entry in try buffer.vector(map, 0) {
            let id = try buffer.scalar(entry, 0, 8)
            guard let table = try buffer.table(entry, 1) else { continue }
            valueTables[id] = table
            let type = try buffer.scalar(table, 0, 1)
            if type == 13, let object = try buffer.table(table, 10), try (4...5).contains(buffer.scalar(object, 0, 1)) {
                targets[id] = try buffer.scalar(object, 4, 8)
            } else if type == 24, let path = try buffer.table(table, 16) {
                if let last = try buffer.vector(path, 0).last { targets[id] = try buffer.scalar(last, 0, 8) }
            } else if type == 11, try buffer.hasLargeText(table) {
                // The value map precedes the port declarations. Only a Base64 payload
                // may exceed the normal string limit; collect checks the destination.
                largeTextPorts.insert(id)
            } else if let value = try literal(table) {
                values[id] = value
                if type == 14 { try checkDataFile(table, port: id) }
            } else if [7, 8, 9, 27].contains(type) {
                let resource = try buffer.scalar(table, 7, 8)
                if resource != 0 { warnings.append("Resource \(resource) referenced by port \(id) was not found.") }
            }
        }
    }

    /// A local enum can have editor data but no choices. Only actual labels take
    /// precedence over the published input; the final reader charges each expanded copy.
    private mutating func enumSource(for input: SourcePort, inheriting published: Int) throws -> Int? {
        guard input.type == 6 || input.type == 0 else { return nil }
        if let local = input.enumPort, try !buffer.enumOptions(local, budget: &enumBudget).isEmpty { return local }
        return published
    }

    // Local patch and port identifiers repeat in every instance. Give each copy its
    // own namespace, keeping the outer layer ID for hit targets and the hierarchy.
    // A local logic-only instance has no layer to stand in for it: its body replaces it.
    // A single root that is itself an instance keeps the outer ID and is expanded in turn.
    mutating func expandComponents(_ definitions: ComponentDefinitions) throws {
        guard !definitions.byKey.isEmpty else {
            for id in patchOrder { if let instance = patches[id] { warnMissingDefinition(instance) } }
            traceUnexpandedBodies(definitions)
            return
        }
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
        // Every body input a published input feeds, and the body output driving a published output.
        var fed: [UInt64: [(UInt64, UInt64)]] = [:]
        var driven: [UInt64: (UInt64, UInt64)] = [:]
        // Logic-only instances whose bodies replaced them.
        var replaced = Set<UInt64>()
        var logicBodies: [ComponentKey: Bool] = [:]
        // Different references can resolve to the same definition table (e.g. a migrated library).
        var definitionIDs: [Int: UUID] = [:]
        var depths: [UInt64: Int] = [:]
        // The definitions each layer instance's chain of single roots has expanded in its place.
        var rootDefinitions: [UInt64: Set<Int>] = [:]
        var index = 0
        while index < patchOrder.count {
            let id = patchOrder[index]
            index += 1
            // A Virtual Sublayer's main is empty; the hierarchy fills its place (EvalTreeBuilder.cpp).
            guard let instance = patches[id], let key = instance.reference, !instance.isVirtualSublayer else { continue }
            guard let definition = definitions[key] else {
                warnMissingDefinition(instance)
                continue
            }
            if Self.interfaceAdapters.contains(instance.prototype) { continue }
            let logic = instance.builtin != 7000
            if logic {
                guard isLogicInstance(instance, definitions: definitions),
                      importsLogicBody(key, definitions: definitions, cache: &logicBodies)
                else { continue }
            }
            guard let root = try buffer.table(definition, 0) else { continue }
            // The root layer standing in for the instance, and its hierarchy entry.
            let body: (id: UInt64?, layer: Int)?
            if !logic {
                guard let hierarchy = try buffer.table(root, 3) else { continue }
                let children = try buffer.vector(hierarchy, 1)
                guard let first = children.first else { continue }
                // A single root can replace the instance at import. With several,
                // Enable chooses the root at playback, so keep each one's own ID.
                body = children.count == 1 ? (try buffer.scalar(first, 0, 8), first) : (nil, hierarchy)
            } else {
                body = nil
            }
            let depth = depths[id, default: 0]
            guard depth < 16 else { throw OrigamiImport.Error.invalidGraph }
            let owner = try buffer.scalar(root, 0, 8)
            var inner = OrigamiGraph(data: buffer.data, assets: assets, sourceProfile: sourceProfile)
            inner.resourceNames = resourceNames
            inner.dataFiles = dataFiles
            try inner.readValues(buffer.table(definition, 1))
            try inner.collect(root, depth: 0, isRoot: true)
            guard body?.id.map({ inner.patches[$0] != nil }) ?? true, inner.patchOrder.count <= 10_000 - patchOrder.count,
                  inner.portCount <= 100_000 - portCount, inner.connections.count <= 100_000 - connections.count else {
                throw OrigamiImport.Error.invalidGraph
            }
            warnings += inner.warnings
            portCount += inner.portCount
            var ids: [UInt64: UInt64] = [:]
            for old in inner.patchOrder { ids[old] = old == body?.id ? id : fresh() }
            if let body {
                let slot = inner.patchOrder.first { inner.patches[$0]?.builtin == 7008 }.flatMap { ids[$0] }
                componentChildren[id, default: []].append((body.layer, ids, slot, body.id == nil))
            }
            guard let instanceOrigin = instance.origin else { throw OrigamiImport.Error.invalidGraph }
            let definitionID = definitionIDs[definition] ?? UUID()
            definitionIDs[definition] = definitionID
            trace?.components[id] = nil
            let enclosing = trace.map { ($0.enclosing[id] ?? []) + [id] }
            // A logic body keeps its own arrangement, moved to where its instance was placed.
            var shift = Point2.zero
            if logic, let origin = instance.position {
                let placed = inner.patchOrder.compactMap { inner.patches[$0]?.position }
                if let x = placed.map(\.x).min(), let y = placed.map(\.y).min() {
                    shift = Point2(x: origin.x - x, y: origin.y - y)
                }
            }
            var portIDs: [UInt64: UInt64] = [:]
            for old in inner.patchOrder {
                guard let new = ids[old], var patch = inner.patches[old], let local = patch.origin else {
                    throw OrigamiImport.Error.invalidGraph
                }
                func copy(_ port: SourcePort) -> SourcePort {
                    let newID = fresh()
                    portIDs[port.id] = newID
                    trace?.ports[newID] = port.id
                    values[newID] = inner.values[port.id]
                    valueTables[newID] = inner.valueTables[port.id]
                    if let target = inner.targets[port.id] { targets[newID] = ids[target] ?? target }
                    var result = port
                    result.id = newID
                    return result
                }
                patch.inputs = patch.inputs.map(copy)
                patch.outputs = patch.outputs.map(copy)
                let path = instanceOrigin.path + local.localPath
                patch.origin = OrigamiOrigin(path: path, definition: definitionID, localPath: local.localPath)
                // A single root takes the instance's ID. Diagnostics still observe the instance
                // at its own path, while edits address the actual patch inside its definition.
                if let enclosing {
                    if new != id {
                        trace?.paths[new] = path
                        trace?.enclosing[new] = enclosing
                    }
                    if patch.reference != nil { trace?.components[new] = path }
                }
                if patch.prototype == "builtin.group.input" { patch.componentRoot = id }
                if new == id {
                    patch.name = instance.name
                    patch.position = instance.position
                } else {
                    patch.position = patch.position.map { Point2(x: $0.x + shift.x, y: $0.y + shift.y) }
                    depths[new] = depth + 1
                    patchOrder.append(new)
                }
                patches[new] = patch
            }
            var interface: [UInt64: SourcePort] = [:]
            var inputModes: [UInt64: UInt64] = [:]
            // The instance's inputs whose definition port is set to Loop the Component.
            var looping: [SourcePort] = []
            for (slot, ports) in [(5, instance.inputs), (6, instance.outputs)] {
                for (offset, port) in try buffer.vector(root, slot).enumerated() {
                    let tag = try buffer.scalar(port, 1, 8)
                    var match = tag == 0 ? (offset < ports.count ? ports[offset] : nil) : ports.first { $0.tag == tag }
                    // A definition may store the editor data only on its root input.
                    if slot == 6 {
                        match?.enumPort = nil
                    } else if let input = match, input.type == 0 || input.type == 6, let info = try buffer.table(port, 3) {
                        let type = try buffer.scalar(info, 0, 1)
                        if input.limitInfo == nil { match?.limitInfo = try buffer.limitInfo(info, type: type) }
                        if type == 6, try buffer.scalar(info, 1, 1) == 2, try buffer.field(port, 5) != nil {
                            match?.enumPort = try enumSource(for: input, inheriting: port)
                        }
                    }
                    let portID = try buffer.scalar(port, 0, 8)
                    interface[portID] = match
                    guard slot == 5 else { continue }
                    let mode = try buffer.scalar(port, 6, 1)
                    inputModes[portID] = mode
                    if mode == 2, let match, !looping.contains(where: { $0.id == match.id }) { looping.append(match) }
                }
            }
            // Before per-port modes, any looped input repeated the component's layer.
            let legacyLoops = inputModes.values.allSatisfy { $0 == 0 }
            // Once any input has a mode of its own, the body runs once per index of the longest
            // loop on an input set to Loop the Component, and all others pass their whole loop
            // in (ExecPatch.cpp, computeUsesInputLoopBehaviors; EvalContainerInstance.cpp,
            // evaluationLoopCount). A body without modes runs once on whole loops.
            let bodies = legacyLoops ? instance.bodies : instance.bodies + [UUID()]
            if !bodies.isEmpty {
                for new in ids.values {
                    patches[new]?.bodies = bodies
                    if !legacyLoops, patches[new]?.componentRoot == id { patches[new]?.loopBoundary = true }
                }
            }
            // Published outputs a value patch carries: from a published input, or nothing inside.
            var relays: [(input: SourcePort?, output: SourcePort)] = []
            for (a, x, b, y) in inner.connections {
                if a == owner, b == owner, let outer = interface[x], let result = interface[y] {
                    relays.append((input: outer, output: result))
                } else if a == owner, let outer = interface[x], let to = ids[b], let input = portIDs[y] {
                    let value = values[outer.id] ?? outer.defaultValue
                    let table = valueTables[outer.id] ?? outer.defaultTable
                    fed[outer.id, default: []].append((to, input))
                    if legacyLoops || inputModes[x] == 2, patches[to]?.componentRoot == id {
                        patches[to]?.repeatsComponent = true
                    }
                    values[input] = value
                    valueTables[input] = table
                    targets[input] = targets[outer.id]
                    // Only the group input represents this published control. The
                    // other consumers of its value have independent editors.
                    if let group = patches[to], group.componentRoot == id, group.inputs.count == 1,
                       let local = group.inputs.first, local.id == input, local.type == 0 || local.type == 6 {
                        if local.limitInfo == nil, let info = outer.limitInfo { patches[to]?.inputs[0].limitInfo = info }
                        if let published = outer.enumPort, try buffer.field(published, 5) != nil {
                            let source = try enumSource(for: local, inheriting: published)
                            patches[to]?.inputs[0].enumPort = source
                        }
                    }
                    // The instance's authored value is what the body layers should hold as
                    // their own, not the component definition's default on the value patch.
                    if let source = inner.patches[b], passesValue(source) {
                        propagate(value, table: table, from: b, owner: owner, inner: inner,
                                  ids: ids, portIDs: portIDs, target: targets[outer.id])
                    }
                } else if b == owner, let outer = interface[y], let from = ids[a], let output = portIDs[x] {
                    driven[outer.id] = (from, output)
                    componentOutputs[id, default: [:]][outer.id] = (patch: from, port: output)
                } else if let from = ids[a], let output = portIDs[x], let to = ids[b], let input = portIDs[y] {
                    connections.append((from, output, to, input))
                } else {
                    warnings.append("A connection from patch \(a) to \(b) in “\(instance.name)” has no matching published port and was omitted.")
                }
            }
            if logic {
                // A published output nothing inside drives holds its port's default value: Origami
                // keeps static values on inputs only (EvalPatchInstance.cpp, copyStaticValueToPort).
                for port in instance.outputs where driven[port.id] == nil && !relays.contains(where: { $0.output.id == port.id })
                    && connections.contains(where: { $0.0 == id && $0.1 == port.id }) {
                    relays.append((input: nil, output: port))
                }
            }
            for (input, output) in relays {
                guard patchOrder.count < 10_000, portCount <= 100_000 - 2 else { throw OrigamiImport.Error.invalidGraph }
                let value = input.map { values[$0.id] ?? $0.defaultValue } ?? output.defaultValue
                let table = input.map { valueTables[$0.id] ?? $0.defaultTable } ?? output.defaultTable
                let into = SourcePort(id: fresh(), name: "", defaultValue: value, defaultTable: table,
                                      type: output.type, subtype: output.subtype,
                                      enumPort: output.type == 6 || output.type == 0 ? input?.enumPort : nil,
                                      limitInfo: output.type == 6 || output.type == 0 ? input?.limitInfo : nil)
                let from = SourcePort(id: fresh(), name: "", defaultValue: nil, defaultTable: nil, type: output.type, subtype: output.subtype)
                let relay = fresh()
                patches[relay] = SourcePatch(builtin: 4001, prototype: "builtin.value", name: instance.name,
                                             inputs: [into], outputs: [from], position: instance.position, bodies: bodies)
                patchOrder.append(relay)
                portCount += 2
                if let input {
                    fed[input.id, default: []].append((relay, into.id))
                    targets[into.id] = targets[input.id]
                }
                driven[output.id] = (relay, from.id)
                componentOutputs[id, default: [:]][output.id] = (patch: relay, port: from.id)
            }
            // Each copy reads its own index of an input set to Loop the Component
            // (CopyPortValueUtils.cpp, copyPortValues). Where such an input reaches patches
            // without a group input, one is put in front of them to hand out that index.
            if !legacyLoops {
                for outer in looping {
                    let all = fed[outer.id] ?? []
                    let direct = all.filter { patches[$0.0]?.componentRoot != id }
                    guard !direct.isEmpty else { continue }
                    guard patchOrder.count < 10_000, portCount <= 100_000 - 2 else { throw OrigamiImport.Error.invalidGraph }
                    let into = SourcePort(id: fresh(), name: "", defaultValue: values[outer.id] ?? outer.defaultValue,
                                          defaultTable: valueTables[outer.id] ?? outer.defaultTable, type: outer.type, subtype: outer.subtype,
                                          enumPort: outer.enumPort, limitInfo: outer.limitInfo)
                    let from = SourcePort(id: fresh(), name: "", defaultValue: nil, defaultTable: nil, type: outer.type, subtype: outer.subtype)
                    let boundary = fresh()
                    patches[boundary] = SourcePatch(builtin: 4001, prototype: "builtin.group.input", name: outer.name,
                                                    inputs: [into], outputs: [from], position: instance.position, componentRoot: id,
                                                    repeatsComponent: true, bodies: bodies, loopBoundary: true)
                    patchOrder.append(boundary)
                    portCount += 2
                    targets[into.id] = targets[outer.id]
                    for (to, input) in direct { connections.append((boundary, from.id, to, input)) }
                    fed[outer.id] = all.filter { patches[$0.0]?.componentRoot == id } + [(boundary, into.id)]
                }
            }
            if logic {
                patches[id] = nil
                index -= 1
                patchOrder.remove(at: index)
                replaced.insert(id)
                trace?.paths[id] = nil
                trace?.enclosing[id] = nil
            } else if body?.id != nil, let standIn = patches[id], let next = standIn.reference, !standIn.isVirtualSublayer,
                      !Self.interfaceAdapters.contains(standIn.prototype) {
                // The root is an instance nested in this one (EvalTreeBuilder.cpp, buildEvalLayers): its
                // own definition fills the same view next, reading the ports this body just wired.
                rootDefinitions[id, default: []].insert(definition)
                if let nested = definitions[next], rootDefinitions[id]?.contains(nested) == true {
                    warnings.append("The root layer of “\(instance.name)” is an instance of a component it is already inside. "
                        + "That instance was imported with only its own properties.")
                } else {
                    depths[id] = depth + 1
                    index -= 1
                }
            }
        }
        // A published port can lead to another instance's published port; follow both to the body.
        func driver(_ end: (UInt64, UInt64)) -> (UInt64, UInt64) {
            var end = end
            for _ in 0...16 {
                guard let next = driven[end.1] else { break }
                end = next
            }
            return end
        }
        var rewired: [(UInt64, UInt64, UInt64, UInt64)] = []
        rewired.reserveCapacity(connections.count)
        func connect(_ from: (UInt64, UInt64), _ end: (UInt64, UInt64), depth: Int = 0) throws {
            if let next = fed[end.1] {
                guard depth < 16 else { throw OrigamiImport.Error.invalidGraph }
                for input in next { try connect(from, input, depth: depth + 1) }
            } else if !replaced.contains(end.0) {
                guard rewired.count < 100_000 else { throw OrigamiImport.Error.invalidGraph }
                rewired.append((from.0, from.1, end.0, end.1))
            }
        }
        for (a, x, b, y) in connections { try connect(driver((a, x)), (b, y)) }
        connections = rewired
        for (id, outputs) in componentOutputs {
            for (port, source) in outputs {
                let end = driver((source.patch, source.port))
                componentOutputs[id]?[port] = (patch: end.0, port: end.1)
            }
        }
        traceUnexpandedBodies(definitions)
    }

    /// Components whose native adapter reads the instance's interface, not its body's ports.
    private static let interfaceAdapters: Set<String> = [
        "ios.Screen", "desktop.Screen", "material.Screen", "ios.TextField", "ios.VisualEffect", "ios.Slider", "origami.Shimmer",
    ]

    /// A logic-only instance that no native patch replaces needs its definition to run.
    private mutating func warnMissingDefinition(_ instance: SourcePatch) {
        guard instance.reference != nil, !instance.isVirtualSublayer, !importsNatively(instance) else { return }
        if instance.builtin == 0 {
            warnings.append("“\(instance.name)” was omitted because its component definition is not in the file.")
        } else if instance.builtin == 7000 {
            warnings.append("“\(instance.name)” has no matching component definition. Only the view’s own properties were imported.")
        }
    }

    /// Origami's layer builtins, which Tango imports as views.
    static func isLayer(_ builtin: UInt64) -> Bool { (7000..<7030).contains(builtin) || builtin == view3DBuiltin }

    /// Patches one Tango patch replaces without reading their body.
    func importsNatively(_ patch: SourcePatch) -> Bool {
        hasDedicatedImporter(patch) || patch.vectorBuiltin != nil || patch.scalarKind != nil || patch.isLog
            || patch.comparisonKind != nil || patch.typedArithmetic != nil || Self.componentKinds[patch.prototype] != nil
            || Self.isLayerEffectPatch(patch.builtin)
    }

    /// An instance of a definition the document embeds whose body has no layer of its own,
    /// and which no native patch replaces. A definition that cannot be read is not one.
    private func isLogicInstance(_ patch: SourcePatch, definitions: ComponentDefinitions) -> Bool {
        guard let key = patch.reference, patch.builtin == 0, !importsNatively(patch),
              let definition = definitions[key] else { return false }
        do {
            guard let root = try buffer.table(definition, 0), try !Self.isLayer(buffer.scalar(root, 1, 2)) else { return false }
            return try buffer.table(root, 3).map { try buffer.vector($0, 1).isEmpty } ?? true
        } catch {
            return false
        }
    }

    /// Whether a logic-only body imports without dropping a cable: every patch a cable inside
    /// it reaches is one Tango imports, natively, as a builtin or as a nested logic body that
    /// does. Otherwise the instance stays unsupported, as it was. A body that contains itself
    /// or nests too deep never imports.
    private func importsLogicBody(
        _ key: ComponentKey, definitions: ComponentDefinitions,
        cache: inout [ComponentKey: Bool], depth: Int = 0
    ) -> Bool {
        if let known = cache[key] { return known }
        guard depth < 16, let definition = definitions[key],
              let root = try? buffer.table(definition, 0), let owner = try? buffer.scalar(root, 0, 8),
              let body = try? definitionPatches(definition) else { return false }
        cache[key] = false
        let registry = PatchRegistry.standard
        for (a, _, b, _) in body.connections {
            for end in [a, b] where end != owner {
                guard let patch = body.patches[end] else { return false }
                if importsNatively(patch) { continue }
                if patch.reference == nil, let kind = Self.builtinKinds[patch.builtin] ?? (patch.builtin == 4018 ? "value" : nil),
                   registry.definition(kind) != nil { continue }
                guard let nested = patch.reference, isLogicInstance(patch, definitions: definitions),
                      importsLogicBody(nested, definitions: definitions,
                                       cache: &cache, depth: depth + 1) else { return false }
            }
        }
        cache[key] = true
        return true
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
