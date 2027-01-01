import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor @Suite struct OrigamiKeyframes1Tests {
    private typealias Fixture = OrigamiStructureImportTests

    private func source(cabled: Bool) -> Data {
        let data = Fixture.Literal.json(.map([
            ("canvas_size", .array([.float(240.5), .string("120")])),
            ("animation_frame_count", .float(60.75)), ("frame_rate", .int(30)),
            ("layers", .array([.map([("name", .string("Ink"))])])),
        ]))
        var patches = [Fixture.SourcePatch(id: 1, builtin: 7013, name: "Legacy", inputs: [
            .init(id: 11, tag: 1, type: 5, literal: .bool(true)),
            .init(id: 12, tag: 501, type: 13, literal: cabled ? nil : data),
            .init(id: 13, tag: 141, type: 5, literal: .bool(true)),
            .init(id: 14, tag: 26, type: 6, literal: .integer(1), subtype: 2),
            .init(id: 15, tag: 145, type: 5, literal: .bool(true)),
            .init(id: 16, tag: 142, type: 5, literal: .bool(false)),
            .init(id: 17, tag: 143, type: 0, literal: .number(1.75)),
        ], outputs: [
            .init(id: 18, tag: 1001, type: 0), .init(id: 19, tag: 1002, type: 0),
            .init(id: 20, tag: 1004, type: 2, subtype: 2),
        ])]
        guard cabled else { return Fixture.file(patches, cables: []) }
        patches += [
            .init(id: 2, builtin: 4001, name: "Data", inputs: [.init(id: 21, tag: 1, type: 13, literal: data)],
                  outputs: [.init(id: 22, tag: 2, type: 13)]),
            .init(id: 3, builtin: 4001, name: "Seek", inputs: [.init(id: 31, tag: 1, type: 5, literal: .bool(true))],
                  outputs: [.init(id: 32, tag: 2, type: 5)]),
            .init(id: 4, builtin: 4001, name: "Readout", inputs: [.init(id: 41, tag: 1, type: 0)],
                  outputs: [.init(id: 42, tag: 2, type: 0)]),
            .init(id: 5, builtin: 4001, name: "Show", inputs: [.init(id: 51, tag: 1, type: 5, literal: .bool(true))],
                  outputs: [.init(id: 52, tag: 2, type: 5)]),
        ]
        return Fixture.file(patches, cables: [((2, 22), (1, 12)), ((3, 32), (1, 16)),
                                              ((1, 18), (4, 41)), ((5, 52), (1, 11))])
    }

    @Test func literalKeepsArtworkAndReadsMetadataWithoutInventingAPlayer() throws {
        let imported = try OrigamiImport.load(source(cabled: false))
        #expect(imported.warnings.contains { $0.contains("Simulate Playback") })
        let doc = try PaperModel.Document.decode(from: imported.package.document.encoded())
        let player = try #require(doc.graph.nodes.first { $0.kind == "origamiKeyframes1" })
        #expect(player.inputs["vectorData"]?.value(atPath: "layers") == .array([.object(["name": .text("Ink")])]))
        #expect(player.inputs["fillStyle"] == .number(1))
        let runtime = Runtime(document: doc)
        runtime.tick(dt: 0)
        runtime.tick(dt: 0.5)
        #expect(runtime.outputValue(.init(node: player.id, port: "duration")) == .number(2))
        #expect(runtime.outputValue(.init(node: player.id, port: "size")) == .size(.init(width: 240.5, height: 120)))
        #expect(runtime.outputValue(.init(node: player.id, port: "time")) == .number(0))
        #expect(runtime.resolved.children.first?.value(.fill) == .color(.clear))
        let store = DocumentStore(package: DocumentPackage(document: doc))
        store.setLiteral(.object(["frame_rate": .number(10), "animation_frame_count": .number(5),
                                  "canvas_size": .array([.number(50), .number(40)])]), node: player.id, port: "vectorData")
        let edited = Runtime(document: try PaperModel.Document.decode(from: store.document.encoded()))
        edited.tick(dt: 0)
        #expect(edited.outputValue(.init(node: player.id, port: "duration")) == .number(0.5))
    }

    @Test func optionalClockFollowsLiveCablesAfterReopening() throws {
        let imported = try OrigamiImport.load(source(cabled: true))
        #expect(!imported.warnings.contains { $0.contains("omitted") })
        var doc = imported.package.document
        let player = try #require(doc.graph.nodes.first { $0.kind == "origamiKeyframes1" })
        let seek = try #require(doc.graph.nodes.first { $0.name == "Seek" })
        let data = try #require(doc.graph.nodes.first { $0.name == "Data" })
        let show = try #require(doc.graph.nodes.first { $0.name == "Show" })
        let readout = try #require(doc.graph.nodes.first { $0.name == "Readout" })
        let time = PortRef(node: readout.id, port: "value")
        let duration = PortRef(node: player.id, port: "duration")
        let original = Runtime(document: doc)
        original.tick(dt: 0)
        original.tick(dt: 0.5)
        // A seek does not replace the time the open-source Apple player reports.
        #expect(original.outputValue(time) == .number(0))
        #expect(original.outputValue(duration) == .number(2))
        doc.graph.update(player.id) { $0.inputs["simulate"] = .bool(true) }
        doc = try PaperModel.Document.decode(from: doc.encoded())
        let runtime = Runtime(document: doc)
        func edit(_ node: PatchNode, _ port: String, _ value: Value) {
            doc.graph.update(node.id) { $0.inputs[port] = value }
            runtime.update(document: doc)
            runtime.tick(dt: 0)
        }
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(time) == .number(1.75))
        edit(player, "scrubTime", .number(4))
        #expect(runtime.outputValue(time) == .number(2))
        edit(player, "scrubTime", .number(1.75))
        edit(seek, "value", .bool(false))
        runtime.tick(dt: 0.5)
        #expect(runtime.outputValue(time) == .number(0.25))
        edit(player, "play", .bool(false))
        runtime.tick(dt: 0.5)
        #expect(runtime.outputValue(time) == .number(0.25))
        edit(player, "loop", .bool(false))
        edit(player, "play", .bool(true))
        runtime.tick(dt: 2)
        #expect(runtime.outputValue(time) == .number(2))
        edit(show, "value", .bool(false))
        #expect(runtime.outputValue(time) == .number(0))
        #expect(runtime.outputValue(duration) == .number(2))
        #expect(runtime.resolved.children.isEmpty)
        edit(show, "value", .bool(true))
        edit(data, "value", .object(["frame_rate": .number(12), "animation_frame_count": .number(36),
                                      "canvas_size": .array([.number(64), .number(32)])]))
        #expect(runtime.outputValue(duration) == .number(3))
        runtime.tick(dt: 0.5)
        #expect(runtime.outputValue(time) == .number(0.5))
        edit(data, "value", .object(["frame_rate": .number(12), "animation_frame_count": .number(36),
                                      "canvas_size": .array([.number(64)])]))
        #expect(runtime.outputValue(time) == .number(0))
        #expect(runtime.outputValue(duration) == .number(0))
        #expect(runtime.outputValue(.init(node: player.id, port: "size")) == .size(.zero))
    }
}
