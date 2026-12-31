import CoreGraphics
import Foundation
import Testing
@testable import PaperEngine
import PaperModel

@Suite struct LoopStackingTests {
    private func card(imported: Bool) -> Layer {
        var card = Layer(name: "Card", kind: .view, properties: [.size: .size(Size2(width: 100, height: 100))])
        if imported { card.origamiTransform = true }
        return card
    }

    private func resolved(imported: Bool, z: [Double] = [0, 0]) -> ResolvedLayer {
        let card = card(imported: imported)
        let screen = Layer(
            name: "Screen", kind: .screen,
            properties: [.size: .size(Size2(width: 100, height: 100))], children: [card]
        )
        return ResolvedLayer(screen, loops: [card.id: [.positionZ: z.map(Value.number)]])
    }

    @Test func importedLoopCopiesKeepLayoutOrderAndPaintFirstInstanceOnTop() {
        let tree = resolved(imported: true)
        #expect(tree.children.map(\.instance) == [0, 1], "layout order stays instance 0 first")
        #expect(tree.paintOrder.map(\.instance) == [1, 0], "Origami paints the last copy first")
        let hits = tree.hits(at: Point2(x: 50, y: 50), options: .editing)
        #expect(hits.first?.layer == tree.children[0].id)
        #expect(hits.first?.instance == 0, "the copy painted on top is hit first")
    }

    @Test func nativeLoopCopiesKeepLayoutOrderAndPaintLastInstanceOnTop() {
        let tree = resolved(imported: false)
        #expect(tree.children.map(\.instance) == [0, 1])
        #expect(tree.paintOrder.map(\.instance) == [0, 1], "native Tango paints later copies on top")
        let hits = tree.hits(at: Point2(x: 50, y: 50), options: .editing)
        #expect(hits.first?.layer == tree.children[0].id)
        #expect(hits.first?.instance == 1)
    }

    @Test func depthStillOrdersHitsOverImportedCopyOrder() {
        let tree = resolved(imported: true, z: [10, 20])
        #expect(tree.children.map(\.instance) == [0, 1])
        #expect(tree.paintOrder.map(\.instance) == [1, 0])
        let hits = tree.hits(at: Point2(x: 50, y: 50), options: .editing)
        #expect(hits.first?.instance == 1, "higher position Z is in front of the copy order")
    }

    @Test func importedLoopCopiesReverseOnlyTheirOwnBlock() {
        let card = card(imported: true)
        let back = Layer(name: "Back", kind: .view, properties: [.size: .size(Size2(width: 100, height: 100))])
        let front = Layer(name: "Front", kind: .view, properties: [.size: .size(Size2(width: 100, height: 100))])
        let screen = Layer(
            name: "Screen", kind: .screen,
            properties: [.size: .size(Size2(width: 100, height: 100))], children: [back, card, front]
        )
        let tree = ResolvedLayer(screen, loops: [card.id: [.positionZ: [.number(0), .number(0)]]])
        #expect(tree.children.map(\.name) == ["Back", "Card", "Card", "Front"])
        #expect(tree.children.map(\.instance) == [0, 0, 1, 0])
        let paint = tree.paintOrder
        #expect(paint.map(\.name) == ["Back", "Card", "Card", "Front"])
        #expect(paint.map(\.instance) == [0, 1, 0, 0], "only the loop's copies reverse")
    }
}
