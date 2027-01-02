import Foundation
import Testing
import PaperModel
@testable import PaperEditor

/// Origami keeps no patch group inline. Grouping patches makes a document component and an
/// instance of it (DEInsertionModel+LocalComponents.mm, createDocumentComponentWithPatches).
/// Only a root or a component definition holds subpatches: DEComponentInstance and
/// DEBuiltinInstance mark patchGraph and subpatches unavailable (DEPatchModel.h), and since
/// format 117, NormalizedComponents, an instance stores no copy of its body
/// (origami_file_version.fbs). A published port reaches the body through an Input patch
/// (builtin.group.input) whose hidden input is cabled from the definition's own port.
///
/// Layer_Padding, as Origami saved it, is the evidence: three Cell instances of one local
/// component, so each Input patch's ID repeats in every copy, and each Cell's Margin B and
/// Rotation Z are cabled from a binding of its own. Only the third Cell sets its Position.
@MainActor
@Suite struct OrigamiPatchGroupTests {
    private static let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Origami/Layer_Padding.origami")

    /// The saved graph and its containers: the root first, then every embedded definition.
    private static func source() throws -> (buffer: OrigamiFlatbuffer, file: Int, containers: [Int]) {
        let entries = try OrigamiArchive(data: Data(contentsOf: url)).read()
        let graph = try #require(entries.first { $0.key.hasSuffix(".diamond/graph") }?.value)
        let buffer = OrigamiFlatbuffer(data: graph)
        let file = Int(try buffer.uint(0, 4))
        let root = try buffer.table(file, 4)
        var containers = [try #require(root)]
        if let components = try buffer.table(file, 11) {
            for entry in try buffer.vector(components, 0) {
                if let values = try buffer.table(entry, 1), let main = try buffer.table(values, 0) { containers.append(main) }
            }
        }
        for external in try buffer.vector(file, 14) {
            if let container = try buffer.table(external, 0), let main = try buffer.table(container, 0) { containers.append(main) }
        }
        return (buffer, file, containers)
    }

    @Test func savedGroupsAreDefinitionsWhoseInstancesCarryNoBody() throws {
        let (buffer, file, containers) = try Self.source()
        let version = try buffer.scalar(file, 1, 4)
        #expect(version >= 117)
        var definitions = 0, inputs = 0
        for container in containers {
            let kind = try buffer.scalar(container, 11, 2)
            #expect(kind == 1 || kind == 2)
            let owner = try buffer.scalar(container, 0, 8)
            var prototypes: [UInt64: String] = [:]
            for patch in try buffer.vector(container, 9) {
                let patchKind = try buffer.scalar(patch, 11, 2)
                let subpatches = try buffer.vector(patch, 9), cables = try buffer.vector(patch, 10)
                #expect(patchKind == 4 || patchKind == 5)
                #expect(subpatches.isEmpty && cables.isEmpty)
                let id = try buffer.scalar(patch, 0, 8)
                prototypes[id] = try buffer.string(patch, 2) ?? ""
            }
            guard kind == 2 else { continue }
            definitions += 1
            let published = Set(try buffer.vector(container, 5).map { try buffer.scalar($0, 0, 8) })
            let results = Set(try buffer.vector(container, 6).map { try buffer.scalar($0, 0, 8) })
            for cable in try buffer.vector(container, 10) {
                let from = try buffer.scalar(cable, 0, 8), output = try buffer.scalar(cable, 1, 8)
                let to = try buffer.scalar(cable, 2, 8), input = try buffer.scalar(cable, 3, 8)
                if from == owner {
                    #expect(published.contains(output))
                    if prototypes[to] == "builtin.group.input" { inputs += 1 }
                }
                if to == owner { #expect(results.contains(input)) }
            }
        }
        #expect(definitions > 0 && inputs > 0)
    }

    /// Each Cell gets its own copy of every Input patch: the cable into one Cell's published
    /// input reaches that Cell's copy alone, becomes a Component Input on that Cell's view,
    /// and the value a Cell sets on its own port is the one its copy holds.
    @Test func everyCellReadsItsOwnPublishedInputsAfterReopening() throws {
        let (buffer, _, containers) = try Self.source()
        let root = containers[0]
        var instances: [String: [Int]] = [:]
        for patch in try buffer.vector(root, 9) where try buffer.scalar(patch, 11, 2) == 5 {
            let prototype = try buffer.string(patch, 2) ?? ""
            instances[prototype, default: []].append(patch)
        }
        var shared: Int?
        for container in containers.dropFirst() {
            let prototype = try buffer.string(container, 2) ?? ""
            if (instances[prototype]?.count ?? 0) > 1 { shared = container }
        }
        let definition = try #require(shared)
        let prototype = try buffer.string(definition, 2) ?? ""
        let cells = try #require(instances[prototype])
        try #require(cells.count == 3)

        // The Input patch each published input feeds, by the port's position in the definition.
        let owner = try buffer.scalar(definition, 0, 8)
        let published = try buffer.vector(definition, 5)
        var offsets: [UInt64: Int] = [:]
        var position: Int?
        for (offset, port) in published.enumerated() {
            let id = try buffer.scalar(port, 0, 8)
            offsets[id] = offset
            if try buffer.scalar(port, 1, 8) == 2 { position = offset }
        }
        var groupInputs = Set<UInt64>()
        for patch in try buffer.vector(definition, 9) where try buffer.string(patch, 2) == "builtin.group.input" {
            groupInputs.insert(try buffer.scalar(patch, 0, 8))
        }
        var fed: [Int: UInt64] = [:]
        for cable in try buffer.vector(definition, 10) {
            let from = try buffer.scalar(cable, 0, 8), output = try buffer.scalar(cable, 1, 8)
            let to = try buffer.scalar(cable, 2, 8)
            guard from == owner, groupInputs.contains(to), let offset = offsets[output] else { continue }
            fed[offset] = to
        }
        let positionOffset = try #require(position)
        try #require(fed[positionOffset] != nil)

        var traced: OrigamiGraph?
        let result = try PrototypeImport.load(Self.url, sourceProfile: .displayP3) { traced = $0 }
        #expect(!result.warnings.contains { $0.contains("Nested patch group") || $0.contains("no matching published port") })
        let graph = try #require(traced)
        let trace = try #require(graph.trace)
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())

        var copies = Set<UInt64>()
        var sources: [PortRef] = []
        var positions: [Value?] = []
        var savedPositions: [Value?] = []
        for cell in cells {
            let id = try buffer.scalar(cell, 0, 8)
            let view = try #require(graph.layers[id]?.id)
            let ports = try buffer.vector(cell, 5)
            for (offset, local) in fed.sorted(by: { $0.key < $1.key }) {
                // Instance ports match the definition's by tag, untagged ones by position.
                let tag = try buffer.scalar(published[offset], 1, 8)
                var match: Int?
                if tag == 0 {
                    if offset < ports.count { match = ports[offset] }
                } else {
                    for port in ports where try buffer.scalar(port, 1, 8) == tag { match = port }
                }
                let outer = try buffer.scalar(try #require(match), 0, 8)
                let paths = trace.paths.filter { $0.value == [id, local] }
                #expect(paths.count == 1)
                let copy = try #require(paths.first?.key)
                let distinct = copies.insert(copy).inserted
                #expect(distinct)
                let patch = try #require(graph.patches[copy])
                #expect(patch.componentRoot == id)
                let input = try #require(patch.inputs.first?.id)
                let authored = graph.values[outer] ?? graph.rootPatches[id]?.inputs.first { $0.id == outer }?.defaultValue
                #expect(graph.values[input] == authored)

                // Root cables into this Cell's port end at this Cell's copy, and at no other copy.
                var wired: [(UInt64, UInt64)] = []
                for cable in try buffer.vector(root, 10) {
                    let to = try buffer.scalar(cable, 2, 8), port = try buffer.scalar(cable, 3, 8)
                    guard to == id, port == outer else { continue }
                    wired.append((try buffer.scalar(cable, 0, 8), try buffer.scalar(cable, 1, 8)))
                }
                for (from, output) in wired {
                    let reached = graph.connections.filter {
                        $0.0 == from && $0.1 == output && graph.patches[$0.2]?.prototype == "builtin.group.input"
                    }
                    #expect(reached.map { $0.2 } == [copy])
                    #expect(reached.map { $0.3 } == [input])
                }

                // A clamped or index Value keeps its node; a Component Input in front of it
                // takes the published value and the cables (createNodes).
                let node = try #require(graph.nodes[copy]?.id)
                var entry = try #require(document.graph.node(node))
                if entry.kind != PatchKind.componentInput {
                    let feeder = document.graph.connections.first { $0.to.node == node }?.from.node
                    entry = try #require(feeder.flatMap { document.graph.node($0) })
                }
                #expect(entry.kind == PatchKind.componentInput)
                #expect(entry.layerID == view)
                let incoming = document.graph.connections.filter { $0.to.node == entry.id }
                #expect(incoming.count == wired.count)
                sources += incoming.map(\.from)
                if offset == positionOffset {
                    positions.append(graph.values[input])
                    savedPositions.append(entry.inputs["value"])
                }
            }
        }
        #expect(!sources.isEmpty && Set(sources).count == sources.count)
        #expect(positions == [Value.point(.zero), Value.point(.zero), Value.point(Point2(x: 0, y: 311))])
        try #require(savedPositions.count == 3)
        #expect(savedPositions[2] != nil)
        #expect(savedPositions[0] == savedPositions[1] && savedPositions[2] != savedPositions[0])
    }
}
