import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@Suite struct OrigamiQRImportTests {
    @Test func unnamedReorderedPortsKeepLayerAndEveryOutputCable() throws {
        typealias Fixture = OrigamiStructureImportTests
        var b = OrigamiFixture.Builder()
        let file = b.file([3, 4])
        let values = b.table(1, [0])
        b.link(b.slot(file, 3), values)
        let entries = b.vector(2)
        b.link(b.slot(values, 0), entries)
        // The detector stores its own Layer; a Value cable overrides it until removed.
        for (i, port) in [UInt64(21), 32].enumerated() {
            let entry = b.table(2, [0, 1])
            b.link(entries + 4 + 4 * i, entry)
            b.number(b.slot(entry, 0), port, 8)
            let layer = Fixture.Literal.json(.int(i == 0 ? 1 : 4)).write(&b)
            b.link(b.slot(entry, 1), layer)
        }
        let outputs: [(String, UInt64)] = [("detected", 5), ("message", 11), ("topLeft", 1),
                                           ("topRight", 1), ("bottomLeft", 1), ("bottomRight", 1)]
        var patches: [Fixture.SourcePatch] = [
            .init(id: 1, builtin: 7019, name: "Poster", inputs: [], outputs: []),
            .init(id: 4, builtin: 7019, name: "Label", inputs: [], outputs: []),
            .init(id: 2, builtin: 4001, name: "Target", inputs: [.init(id: 21, tag: 1, type: 13, subtype: 1)],
                  outputs: [.init(id: 22, tag: 2, type: 13, subtype: 1)]),
            .init(id: 3, builtin: 7116, name: "Scan", inputs: [
                .init(id: 33, tag: 3, type: 6, literal: .integer(1), subtype: 2),
                .init(id: 31, tag: 1, type: 5), .init(id: 32, tag: 2, type: 13, subtype: 1)
            ], outputs: outputs.indices.reversed().map { i in
                .init(id: UInt64(300 + i), tag: UInt64(100 + i), type: outputs[i].1)
            })
        ]
        var cables: [((UInt64, UInt64), (UInt64, UInt64))] = [((2, 22), (3, 32))]
        for (i, output) in outputs.enumerated() {
            let id = UInt64(10 + i)
            patches.append(.init(id: id, builtin: 4001, name: output.0,
                inputs: [.init(id: id * 10, tag: 1, type: output.1)],
                outputs: [.init(id: id * 10 + 1, tag: 2, type: output.1)]))
            cables.append(((3, UInt64(300 + i)), (id, id * 10)))
        }
        let body = Fixture.body(&b, patches, cables: cables)
        b.link(b.slot(file, 4), body)
        let imported = try OrigamiImport.load(b.data)
        var doc = try PaperModel.Document.decode(from: imported.package.document.encoded())
        let scan = try #require(doc.graph.nodes.first { $0.kind == "origamiQRDetection" })
        let poster = try #require(doc.screen.flattened.first { $0.name == "Poster" })
        let label = try #require(doc.screen.flattened.first { $0.name == "Label" })
        #expect(scan.inputs["layer"] == .text(label.id.uuidString))
        for (name, _) in outputs {
            let reader = try #require(doc.graph.nodes.first { $0.name == name })
            #expect(doc.graph.connection(into: .init(node: reader.id, port: "value"))?.from == .init(node: scan.id, port: name))
        }
        let runtime = Runtime(document: doc)
        runtime.tick(dt: 0)
        let initial = try #require(runtime.imageDetection.requests[scan.id])
        #expect(initial.layer == poster.id)
        #expect(initial.settings == 1)
        doc.graph.disconnect(input: .init(node: scan.id, port: "layer"))
        doc.graph.update(scan.id) { $0.inputs["quality"] = .number(0) }
        runtime.update(document: try PaperModel.Document.decode(from: doc.encoded()))
        runtime.tick(dt: 0)
        let edited = try #require(runtime.imageDetection.requests[scan.id])
        #expect(edited.layer == label.id)
        #expect(edited.settings == 0)

        let text = PatchNode(kind: "value", inputs: ["value": .text(poster.id.uuidString)], valueType: .text)
        let relay = try #require(doc.graph.nodes.first { $0.name == "Target" })
        let store = DocumentStore(package: .init(document: doc))
        var fragment = DocumentFragment()
        fragment.layers = [poster, label]
        fragment.nodes = [relay, scan, text]
        let copy = try #require(store.insertCopy(fragment, into: doc.screen.id, home: nil, actionName: "Duplicate"))
        let copied = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(copied.graph.node(copy.nodes[0])?.inputs["value"] == .text(copy.layers[0].uuidString))
        #expect(copied.graph.node(copy.nodes[1])?.inputs["layer"] == .text(copy.layers[1].uuidString))
        #expect(copied.graph.node(copy.nodes[2])?.inputs["value"] == .text(poster.id.uuidString))
    }
}
