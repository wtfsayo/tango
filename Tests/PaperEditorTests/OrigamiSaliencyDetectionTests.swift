import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@Suite struct OrigamiSaliencyImportTests {
    @Test func unnamedReorderedTagsPreserveTargetModeAndCablesAfterEditing() throws {
        typealias Fixture = OrigamiStructureImportTests
        var b = OrigamiFixture.Builder()
        let file = b.file([3, 4])
        let values = b.table(1, [0])
        b.link(b.slot(file, 3), values)
        let entries = b.vector(1)
        b.link(b.slot(values, 0), entries)
        let entry = b.table(2, [0, 1])
        b.link(entries + 4, entry)
        b.number(b.slot(entry, 0), 32, 8)
        let target = Fixture.Literal.json(.int(1)).write(&b)
        b.link(b.slot(entry, 1), target)

        let outputs: [(String, UInt64)] = [("detected", 5), ("position", 1), ("size", 1), ("error", 5), ("errorDescription", 11)]
        var patches: [Fixture.SourcePatch] = [
            .init(id: 1, builtin: 7019, name: "Photo", inputs: [], outputs: []),
            .init(id: 3, builtin: 7117, name: "Focus", inputs: [
                .init(id: 33, tag: 3, type: 6, literal: .integer(1), subtype: 2),
                .init(id: 31, tag: 1, type: 5, literal: .bool(false)),
                .init(id: 32, tag: 2, type: 13, subtype: 1)
            ], outputs: outputs.indices.reversed().map { i in
                .init(id: UInt64(300 + i), tag: UInt64(100 + i), type: outputs[i].1)
            })
        ]
        var cables: [((UInt64, UInt64), (UInt64, UInt64))] = []
        for (i, output) in outputs.enumerated() {
            let id = UInt64(10 + i)
            patches.append(.init(id: id, builtin: 4001, name: output.0,
                inputs: [.init(id: id * 10, tag: 1, type: output.1)],
                outputs: [.init(id: id * 10 + 1, tag: 2, type: output.1)]))
            cables.append(((3, UInt64(300 + i)), (id, id * 10)))
        }
        let body = Fixture.body(&b, patches, cables: cables)
        b.link(b.slot(file, 4), body)
        var doc = try OrigamiImport.load(b.data).package.document
        let scan = try #require(doc.graph.nodes.first { $0.kind == "origamiSaliencyDetection" })
        let photo = try #require(doc.screen.flattened.first { $0.name == "Photo" })
        #expect(scan.inputs["enable"] == .bool(false))
        #expect(scan.inputs["type"] == .number(1))
        #expect(scan.inputs["layer"] == .text(photo.id.uuidString))
        doc.graph.update(scan.id) {
            $0.inputs["enable"] = .bool(true)
            $0.inputs["type"] = .number(0)
        }
        let reopened = try PaperModel.Document.decode(from: doc.encoded())
        let edited = try #require(reopened.graph.node(scan.id))
        #expect(edited.inputs["enable"] == .bool(true))
        #expect(edited.inputs["type"] == .number(0))
        #expect(edited.inputs["layer"] == .text(photo.id.uuidString))
        for (name, _) in outputs {
            let reader = try #require(reopened.graph.nodes.first { $0.name == name })
            #expect(reopened.graph.connection(into: .init(node: reader.id, port: "value"))?.from == .init(node: scan.id, port: name))
        }
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: scan.id, port: "detected")) == [.bool(false)])
        #expect(runtime.outputValues(.init(node: scan.id, port: "size")) == [.point(.zero)])
        #expect(runtime.outputValues(.init(node: scan.id, port: "errorDescription")) == [.text("")])
    }
}
