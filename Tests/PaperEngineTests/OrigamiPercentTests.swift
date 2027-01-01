import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Adaptive layout (spec 7.1): Origami stores percentages as fractions, not points.
@Suite struct OrigamiPercentTests {
    private func box(_ width: Double, _ height: Double, _ layout: String = "None") -> Layer {
        var layer = Layer(kind: .view, properties: [
            .size: .size(Size2(width: width, height: height)), .layout: .text(layout),
        ])
        layer.origamiTransform = true
        return layer
    }

    private func percent(_ width: Double, _ height: Double) -> Layer {
        var layer = box(width, height)
        layer.set(.widthMode, .text("Percent"))
        layer.set(.heightMode, .text("Percent"))
        return layer
    }

    @Test func freeChildTracksItsParentAndKeepsTheDrivenFractionWhenLaidOutAgain() {
        var parent = box(320, 200)
        var child = percent(0.25, 0.5)
        child.set(.anchor, .point(Point2(x: 0.5, y: 0.5)))
        parent.children = [child]
        var result = ResolvedLayer(parent, overrides: [child.id: [.size: .size(Size2(width: 0.75, height: 0.25))]]).laidOut()
        #expect(result.children[0].size == Size2(width: 240, height: 50))
        #expect(result.children[0].origin == Point2(x: 40, y: 75))
        result.overrides[.size] = .size(Size2(width: 160, height: 400))
        let resized = result.laidOut().children[0]
        #expect(resized.size == Size2(width: 120, height: 100))
        #expect(resized.origin == Point2(x: 20, y: 150))
    }

    @Test func flexAndAbsolutePercentUseInnerSizeButOnlyFlexConsumesSpace() {
        var row = box(340, 220, "Stack")
        row.set(.axis, .text("Horizontal"))
        row.set(.paddingLeft, .number(10))
        row.set(.paddingRight, .number(30))
        row.set(.paddingTop, .number(12))
        row.set(.paddingBottom, .number(8))
        row.set(.spacing, .number(5))
        var item = percent(0.25, 0.5)
        item.set(.margin, .array([.number(2), .number(4), .number(6), .number(8)]))
        var grow = box(0, 12)
        grow.set(.widthMode, .text("Grow"))
        var overlay = percent(0.25, 0.5)
        overlay.set(.absolute, .bool(true))
        row.children = [grow, overlay, item]
        let result = ResolvedLayer(row).laidOut()
        #expect(result.children[2].origin == Point2(x: 18, y: 14))
        #expect(result.children[2].size == Size2(width: 75, height: 100))
        #expect(result.children[0].origin.x == 102)
        #expect(result.children[0].size.width == 208)
        #expect(result.children[1].size == Size2(width: 75, height: 100))
    }

    @Test func growingParentReplansItsColumnAndWrapAtTheAssignedSize() {
        var outer = box(240, 400, "Stack")
        var column = box(0, 0, "Stack")
        column.set(.widthMode, .text("Grow"))
        column.set(.heightMode, .text("Grow"))
        var rest = box(20, 0)
        rest.set(.heightMode, .text("Grow"))
        var wrap = box(0.5, 0.25, "Wrap")
        wrap.set(.axis, .text("Horizontal"))
        wrap.set(.widthMode, .text("Percent"))
        wrap.set(.heightMode, .text("Percent"))
        wrap.children = [percent(0.75, 0.5), percent(0.5, 0.25)]
        column.children = [rest, wrap]
        outer.children = [column, box(10, 80)]
        let result = ResolvedLayer(outer).laidOut().children[0]
        #expect(result.children[0].size.height == 240)
        #expect(result.children[0].origin.y == 80)
        let lines = result.children[1]
        #expect(lines.size == Size2(width: 120, height: 80))
        #expect(lines.children[0].size == Size2(width: 90, height: 40))
        #expect(lines.children[0].origin == Point2(x: 0, y: 20))
    }

    @Test func fractionCableEditsAndReopensWithoutSavingTheMeasuredWidth() throws {
        var parent = box(400, 100)
        var child = box(0.125, 35)
        child.set(.widthMode, .text("Percent"))
        parent.children = [child]
        let source = PatchNode(kind: "add", inputs: ["a": .number(0.25), "b": .number(0)])
        var document = PaperModel.Document(screen: Layer(kind: .screen, children: [parent]), graph: Graph(nodes: [source]))
        let view = try #require(document.graph.viewNode(layer: child.id))
        document.graph.connect(from: .init(node: source.id, port: "result"), to: .init(node: view.id, port: "width"))
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.resolved.find(child.id)?.size == Size2(width: 100, height: 35))
        let index = try #require(document.graph.nodes.firstIndex { $0.id == source.id })
        document.graph.nodes[index].inputs["a"] = .number(0.75)
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.resolved.find(child.id)?.size == Size2(width: 300, height: 35))
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        #expect(reopened.screen.children[0].children[0].value(.size).sizeValue.width == 0.125)
        let replay = Runtime(document: reopened)
        replay.tick(dt: 1 / 60)
        #expect(replay.resolved.find(child.id)?.size == Size2(width: 300, height: 35))
    }

    @Test func autoHeightPropagatesBackUpDeepPercentWidths() {
        var level = box(1, 12)
        level.set(.widthMode, .text("Percent"))
        for _ in 0..<120 {
            var stack = box(1, 0, "Stack")
            stack.set(.widthMode, .text("Percent"))
            stack.set(.heightMode, .text("Auto"))
            stack.set(.paddingTop, .number(1))
            stack.children = [level]
            level = stack
        }
        var parent = box(200, 300)
        parent.children = [level]
        var result = ResolvedLayer(parent).laidOut().children[0]
        #expect(result.size == Size2(width: 200, height: 132))
        for _ in 0..<120 { result = result.children[0] }
        #expect(result.size == Size2(width: 200, height: 12))
    }

    @Test func nestedPercentStacksUseEachImmediateParentOnce() {
        var level = percent(1.25, 0.5)
        for _ in 0..<120 {
            var stack = percent(1, 1)
            stack.set(.layout, .text("Stack"))
            stack.set(.paddingLeft, .number(1))
            stack.children = [level]
            level = stack
        }
        var parent = box(320, 600)
        parent.children = [level]
        var result = ResolvedLayer(parent).laidOut().children[0]
        for _ in 0..<120 { result = result.children[0] }
        #expect(result.size == Size2(width: 250, height: 300))
    }
}
