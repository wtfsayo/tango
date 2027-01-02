import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@Suite struct OrigamiSnapshotImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    /// SnapshotPatch is builtin 7109 (SNAPSHOT) with Ports LayerID 100, Sample 2 and Image
    /// 12: tags, not names, decide them. An unwritten Layer is IDInvalid, the empty path, and
    /// reopens capturing the root; a stored one names its view; one naming no view captures
    /// nothing. Under a cable a stored view is kept, so disconnecting it captures that view.
    @Test func snapshotImportsByBuiltinAndTagsWithTheRootAsItsUnwrittenLayer() throws {
        let card = Layer(name: "Card", kind: .view, properties: [.size: .size(Size2(width: 20, height: 20))])
        for (stored, cabled) in [(nil, false), (5, false), (9, false), (nil, true), (5, true), (9, true)] as [(UInt64?, Bool)] {
            var graph = OrigamiGraph(data: Data(), assets: [:])
            graph.patches[1] = .init(
                builtin: 7109, prototype: "", name: "Grab",
                inputs: [Port(id: 11, name: "Calque", type: 13, tag: 100),
                         Port(id: 12, name: "Layer", defaultValue: .bool(false), type: 5, tag: 2),
                         Port(id: 14, name: "Sample", defaultValue: .bool(true), type: 5, tag: 7)],
                outputs: [Port(id: 13, name: "Bild", type: 13, tag: 12)]
            )
            graph.patchOrder = [1]
            graph.layers[5] = card
            if let stored { graph.targets[11] = stored }
            if cabled { graph.connections.append((2, 21, 1, 11)) }
            #expect(graph.handlesMedia(try #require(graph.patches[1])))
            try graph.prepareMedia()
            #expect(graph.ports[1] == [11: "layer", 12: "sample", 13: "image"])
            let imported = try #require(graph.nodes[1])
            #expect(imported.kind == "origamiSnapshot")
            let expected = stored == nil ? "" : stored == 5 ? card.id.uuidString : "missing"
            if cabled {
                #expect(imported.inputs["layer"] == (stored == 5 ? Value.text(expected) : nil))
                #expect(graph.warnings.isEmpty)
                // Run as the cable's removal leaves it: the stored view, or no literal (the root).
                if stored == 9 { continue }
            } else {
                #expect(imported.inputs["layer"] == .text(expected))
                #expect(graph.warnings.isEmpty == (stored != 9))
            }

            var tango = Graph(nodes: [imported])
            let start = tango.add(PatchNode(kind: "startPulse"))
            tango.connect(from: .init(node: start, port: "pulse"), to: .init(node: imported.id, port: "sample"))
            let document = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(
                PaperModel.Document(screen: Layer(kind: .screen, children: [card]), graph: tango)))
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let effects = runtime.takeEffects()
            #expect(effects.count == 1)
            guard case let .snapshot(layer, instance, _)? = effects.first else { continue }
            #expect(layer == expected && instance == 0)
            #expect(runtime.outputValue(.init(node: imported.id, port: "image")) == .text(""))
        }
    }
}
