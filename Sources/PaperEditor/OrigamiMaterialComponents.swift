import Foundation
import PaperModel

nonisolated extension OrigamiGraph {
    enum ComponentKey: Hashable {
        case local(String)
        case external(main: String, source: String, version: String)
        case legacy(String)
        case migrated(main: String, version: String, prototype: String)

        // Origami assigns this source to external copies migrated before publication.
        static let migratedSource = "face8004-3cc2-4762-9549-d3b670be8968"

        var identity: ComponentKey {
            if case let .migrated(main, version, _) = self {
                return .external(main: main, source: Self.migratedSource, version: version)
            }
            return self
        }
    }

    /// A document instance follows its main through edits. A library instance
    /// refers to one specific version, even if two versions have the same name.
    func componentKey(_ patch: Int, prototype: String) throws -> ComponentKey {
        guard let reference = try buffer.table(patch, 13) else { return .legacy(prototype) }
        func uuid(_ index: Int) throws -> String {
            guard let value = try buffer.table(reference, index) else { return "" }
            return try buffer.string(value, 0) ?? ""
        }
        let main = try uuid(0), source = try uuid(1)
        if main.isEmpty { return .legacy(prototype) }
        if source.isEmpty { return .local(main) }
        let version = try uuid(2)
        if source == ComponentKey.migratedSource, let legacy = try buffer.string(reference, 3), !legacy.isEmpty {
            return .migrated(main: main, version: version, prototype: legacy)
        }
        return .external(main: main, source: source, version: version)
    }

    struct ComponentDefinitions {
        var byKey: [ComponentKey: Int] = [:]
        var containers: [Int] = []
        var published: [String: Set<Int>] = [:]

        subscript(key: ComponentKey) -> Int? {
            if let exact = byKey[key.identity] { return exact }
            guard case let .migrated(_, _, legacy) = key,
                  let candidates = published[legacy], candidates.count == 1 else { return nil }
            return candidates.first
        }
    }

    /// Older files nest dependencies in each cached component. Newer files store
    /// them once in externalComponents. Document definitions take precedence.
    mutating func componentDefinitions(_ root: Int) throws -> ComponentDefinitions {
        var result = ComponentDefinitions()
        var visited = Set<Int>()
        func add(_ prototype: String, _ container: Int, document: Bool = false) throws {
            let patch = try buffer.table(container, 0)
            let key = try patch.map { try componentKey($0, prototype: prototype).identity } ?? .legacy(prototype)
            guard result.byKey[key] == nil else { return }
            result.byKey[key] = container
            result.containers.append(container)
            // Some system files embed the published replacement in documentComponents
            // while their instances still carry the migrated reference.
            if document, case let .external(_, source, version) = key, source != ComponentKey.migratedSource,
               !version.isEmpty, let patch, let reference = try buffer.table(patch, 13),
               let legacy = try buffer.string(reference, 3), !legacy.isEmpty {
                result.published[legacy, default: []].insert(container)
            }
        }
        if let local = try buffer.table(root, 11) {
            for entry in try buffer.vector(local, 0) {
                guard let key = try buffer.string(entry, 0), let value = try buffer.table(entry, 1) else { continue }
                try add(key, value, document: true)
            }
        }
        var queue: [(table: Int, key: String?, depth: Int)] = []
        func enqueue(_ map: Int?, depth: Int) throws {
            guard let map else { return }
            for entry in try buffer.vector(map, 0) {
                guard let value = try buffer.table(entry, 1), visited.insert(value).inserted else { continue }
                guard depth <= 16, queue.count < 10_000 else { throw OrigamiImport.Error.invalidGraph }
                queue.append((value, try buffer.string(entry, 0), depth))
            }
        }
        for table in try buffer.vector(root, 14) where visited.insert(table).inserted {
            guard queue.count < 10_000 else { throw OrigamiImport.Error.invalidGraph }
            queue.append((table, nil, 0))
        }
        try enqueue(buffer.table(root, 12), depth: 0)
        var index = 0
        while index < queue.count {
            let (table, key, depth) = queue[index]
            index += 1
            try enqueue(buffer.table(table, 1), depth: depth + 1)
            guard let container = try buffer.table(table, 0), let patch = try buffer.table(container, 0),
                  let prototype = try buffer.string(patch, 2) ?? key, !prototype.isEmpty else {
                warnings.append("An external component without an embedded definition needs its original library.")
                continue
            }
            try add(prototype, container)
        }
        return result
    }

    /// Origami evaluates every component body. Tango replaces some with native adapters or
    /// the builtins a port-only component maps to, and cannot expand others. Each remaining
    /// instance's body is read from its embedded definition and its patches listed under the
    /// instance's path, so an observer reports their outputs as having no Tango equivalent.
    /// A body that is not in the file, cannot be read or lies past the bounds is opaque.
    mutating func traceUnexpandedBodies(_ definitions: ComponentDefinitions) {
        guard var trace else { return }
        var budget = 10_000
        func walk(_ key: ComponentKey?, path: [UInt64], depth: Int) {
            guard depth < 16, let key, let definition = definitions[key],
                  let body = try? definitionPatches(definition), body.patchOrder.count <= budget else {
                trace.opaque.append(path)
                return
            }
            budget -= body.patchOrder.count
            for old in body.patchOrder {
                guard let patch = body.patches[old] else { continue }
                let local = body.trace?.paths[old] ?? [old]
                trace.skipped.append(SkippedPatch(path: path + local, builtin: patch.builtin, outputs: patch.outputs.map(\.id)))
                if let nested = body.trace?.components[old] {
                    walk(patch.reference, path: path + nested, depth: depth + 1)
                }
            }
        }
        for (id, path) in trace.components.sorted(by: { $0.key < $1.key }) {
            walk(patches[id]?.reference, path: path, depth: 0)
        }
        self.trace = trace
    }

    /// A definition's patches and group paths, without its values: only their identities are read.
    func definitionPatches(_ definition: Int) throws -> OrigamiGraph {
        guard let root = try buffer.table(definition, 0) else { throw OrigamiImport.Error.invalidGraph }
        var graph = OrigamiGraph(data: buffer.data, assets: [:], sourceProfile: sourceProfile)
        graph.trace = SourceTrace()
        try graph.collect(root, depth: 0, isRoot: true)
        return graph
    }

    /// Preserve published output identity even when it has no outgoing cable. A logic-only
    /// instance has no patch of its own once its body replaced it.
    mutating func routeComponentOutputs() {
        for (id, outputs) in componentOutputs where nodes[id] != nil || patches[id] == nil {
            for (port, source) in outputs {
                guard routedOutputs[id]?[port] == nil else { continue }
                if let output = routedOutputs[source.patch]?[source.port] {
                    routedOutputs[id, default: [:]][port] = output
                } else if let node = nodes[source.patch], let name = ports[source.patch]?[source.port] {
                    routedOutputs[id, default: [:]][port] = PortRef(node: node.id, port: name)
                }
            }
        }
    }
}
