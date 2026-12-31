import CoreGraphics
import QuartzCore
import Testing
@testable import PaperEngine
import PaperModel
@testable import PaperRender

@Suite struct OrigamiLoopStackingTests {
    private func looped(imported: Bool) -> (Layer, Layer) {
        var card = Layer(name: "Card", kind: .view, properties: [.size: .size(Size2(width: 100, height: 100))])
        if imported { card.origamiTransform = true }
        let screen = Layer(
            name: "Screen", kind: .screen,
            properties: [.size: .size(Size2(width: 100, height: 100))], children: [card]
        )
        return (screen, card)
    }

    @Test func importedLoopCopiesPaintFirstInstanceOnTop() throws {
        let (screen, card) = looped(imported: true)
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(screen, loops: [card.id: [.positionZ: [.number(0), .number(0)]]]))
        let siblings = try #require(renderer.layer(for: screen.id)?.sublayers)
        #expect(siblings.count == 2)
        #expect(siblings.last === renderer.layer(for: card.id, instance: 0))
        #expect(siblings.first === renderer.layer(for: card.id, instance: 1))
    }

    @Test func nativeLoopCopiesPaintLastInstanceOnTop() throws {
        let (screen, card) = looped(imported: false)
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(screen, loops: [card.id: [.positionZ: [.number(0), .number(0)]]]))
        let siblings = try #require(renderer.layer(for: screen.id)?.sublayers)
        #expect(siblings.count == 2)
        #expect(siblings.last === renderer.layer(for: card.id, instance: 1))
        #expect(siblings.first === renderer.layer(for: card.id, instance: 0))
    }

    @Test func depthStillOrdersImportedLoopCopies() throws {
        let (screen, card) = looped(imported: true)
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(screen, loops: [card.id: [.positionZ: [.number(10), .number(20)]]]))
        let siblings = try #require(renderer.layer(for: screen.id)?.sublayers)
        #expect(siblings.last === renderer.layer(for: card.id, instance: 1), "higher position Z paints on top")
    }

    @Test func depthSortKeepsPaintOrderForEqualDepth() throws {
        let front = Layer(name: "Front", kind: .view, properties: [
            .size: .size(Size2(width: 10, height: 10)), .positionZ: .number(5),
        ])
        let flat = (0..<24).map { index in
            Layer(name: "Flat\(index)", kind: .view, properties: [.size: .size(Size2(width: 10, height: 10))])
        }
        let screen = Layer(
            name: "Screen", kind: .screen,
            properties: [.size: .size(Size2(width: 100, height: 100))], children: [front] + flat
        )
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(screen))
        let siblings = try #require(renderer.layer(for: screen.id)?.sublayers)
        #expect(siblings.count == flat.count + 1)
        for (index, layer) in flat.enumerated() {
            #expect(siblings[index] === renderer.layer(for: layer.id), "flat child \(index) kept its place")
        }
        #expect(siblings.last === renderer.layer(for: front.id))
    }
}
