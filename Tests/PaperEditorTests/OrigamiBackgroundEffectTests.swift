import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// The shipped origami.BackgroundEffect: its published Effects (LAYER_EFFECTS, type 26) reach
/// its Blur Effect layer's Effects (port 39) through a group input and a layer binding. Both
/// import as Value patches of arrays, so a chain set on the first reaches the backdrop, live,
/// before and after reopening.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
struct OrigamiBackgroundEffectTests {
    @Test func itsEffectsBindingStaysLiveAndEditable() throws {
        let (graph, document) = try OrigamiFixture.stock("origami.BackgroundEffect")
        #expect(!graph.warnings.contains { $0.contains("Effects") || $0.contains("could not be represented") }, "\(graph.warnings)")
        let backdrop = try #require(document.screen.flattened.first { $0.name == "Blur Effect" })
        // Nothing stored on the backdrop itself: the binding carries the component's chain.
        #expect(backdrop.properties[.effects] == nil)
        let view = try #require(document.graph.nodes.first { $0.layerID == backdrop.id && $0.kind == PatchKind.view })
        let binding = try #require(document.graph.connections.first {
            $0.to == PortRef(node: view.id, port: LayerProperty.effects.rawValue)
        }).from.node
        // Back through the relays to the one nothing feeds: where the component's value is held.
        var head = binding
        var seen: Set<NodeID> = [head]
        while let upstream = document.graph.connections.first(where: { $0.to == PortRef(node: head, port: "value") })?.from.node,
              seen.insert(upstream).inserted {
            head = upstream
        }
        #expect(head != binding)
        let held = try #require(document.graph.nodes.first { $0.id == head })
        #expect(held.valueType == .array)
        #expect(LayerEffect.chain(held.inputs["value"] ?? .array([])).isEmpty)

        let chain = [LayerEffect.Kind.invert.effect(0), LayerEffect.Kind.saturation.effect(0, enabled: false),
                     LayerEffect.Kind.hueRotate.effect(90)]
        var edited = document
        edited.graph.update(head) { $0.inputs["value"] = LayerEffect.stored(chain) }
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(edited))
        for document in [edited, reopened] {
            let runtime = Runtime(document: document)
            for _ in 0..<3 { runtime.tick(dt: 1.0 / 60) }
            let drawn = try #require(runtime.resolvedLayer(backdrop.id))
            #expect(LayerEffect.chain(drawn.value(.effects)) == chain)
            #expect(LayerEffect.drawn(drawn.value(.effects), on: drawn.kind).map(\.kind) == [.invert, .hueRotate])
        }
    }
}
