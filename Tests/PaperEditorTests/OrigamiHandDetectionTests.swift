import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@Suite struct OrigamiHandImportTests {
    @Test func reorderedTagsKeepLayerCableAndStructuredOutputAcrossEdits() throws {
        typealias Fixture = OrigamiStructureImportTests
        var b = OrigamiFixture.Builder()
        let file = b.file([3, 4])
        let values = b.table(1, [0])
        b.link(b.slot(file, 3), values)
        let entries = b.vector(1)
        b.link(b.slot(values, 0), entries)
        let entry = b.table(2, [0, 1])
        b.link(entries + 4, entry)
        b.number(b.slot(entry, 0), 21, 8)
        let target = Fixture.Literal.json(.int(1)).write(&b)
        b.link(b.slot(entry, 1), target)
        let body = Fixture.body(&b, [
            .init(id: 1, builtin: 7019, name: "Photo", inputs: [], outputs: []),
            .init(id: 2, builtin: 4001, name: "Source", inputs: [.init(id: 21, tag: 1, type: 13, subtype: 1)],
                  outputs: [.init(id: 22, tag: 2, type: 13, subtype: 1)]),
            .init(id: 3, builtin: 7125, name: "Pose", inputs: [
                .init(id: 34, tag: 4, type: 6, literal: .integer(1), subtype: 2),
                .init(id: 32, tag: 2, type: 13, subtype: 1),
                .init(id: 31, tag: 1, type: 5, literal: .bool(false)),
                .init(id: 33, tag: 3, type: 6, literal: .integer(3))
            ], outputs: [.init(id: 35, tag: 100, type: 13)]),
            .init(id: 4, builtin: 4001, name: "Results", inputs: [.init(id: 41, tag: 1, type: 13)],
                  outputs: [.init(id: 42, tag: 2, type: 13)])
        ], cables: [((2, 22), (3, 32)), ((3, 35), (4, 41))])
        b.link(b.slot(file, 4), body)
        var document = try OrigamiImport.load(b.data).package.document
        let scan = try #require(document.graph.nodes.first { $0.kind == "origamiHandDetection" })
        let source = try #require(document.graph.nodes.first { $0.name == "Source" })
        let photo = try #require(document.screen.flattened.first { $0.name == "Photo" })
        let results = try #require(document.graph.nodes.first { $0.name == "Results" })
        #expect(source.inputs["value"] == .text(photo.id.uuidString))
        #expect(scan.inputs["enable"] == .bool(false))
        #expect(scan.inputs["maxHands"] == .number(3))
        #expect(scan.inputs["positioning"] == .number(1))
        document.graph.update(scan.id) {
            $0.inputs["enable"] = .bool(true)
            $0.inputs["maxHands"] = .number(1)
            $0.inputs["positioning"] = .number(0)
        }
        let reopened = try PaperModel.Document.decode(from: document.encoded())
        let edited = try #require(reopened.graph.node(scan.id))
        #expect(edited.inputs["enable"] == .bool(true))
        #expect(edited.inputs["maxHands"] == .number(1))
        #expect(edited.inputs["positioning"] == .number(0))
        #expect(reopened.graph.connection(into: .init(node: scan.id, port: "layer"))?.from == .init(node: source.id, port: "value"))
        #expect(reopened.graph.connection(into: .init(node: results.id, port: "value"))?.from == .init(node: scan.id, port: "hands"))
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: results.id, port: "value")) == [.array([])])
    }
}
