import CoreGraphics
import QuartzCore
import Testing
import PaperEngine
import PaperModel
@testable import PaperRender

@Suite struct OrigamiShapeRenderingTests {
    @Test func alphaMaskClipsItsSiblingsWithoutPaintingItself() throws {
        let mask = Layer(kind: .ellipse)
        let fill = Layer(kind: .view, properties: [.fill: .color(.white)])
        var group = Layer(kind: .view, children: [mask, fill])
        group.maskGroup = true
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [group])))
        let host = try #require(renderer.layer(for: group.id))
        #expect(host.mask === renderer.layer(for: mask.id))
        #expect(host.sublayers?.count == 1)
        #expect(host.sublayers?.first === renderer.layer(for: fill.id))
        group.maskGroup = nil
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [group])))
        #expect(host.mask == nil)
        #expect(host.sublayers?.count == 2)
    }

    @Test func depthAlsoOrdersOffscreenDrawing() throws {
        let front = Layer(kind: .ellipse, properties: [.positionZ: .number(30)])
        let back = Layer(kind: .view)
        let screen = Layer(kind: .screen, children: [front, back])
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(screen))
        let siblings = try #require(renderer.layer(for: screen.id)?.sublayers)
        #expect(siblings.last === renderer.layer(for: front.id))
    }

    @Test func fittedPathSharesIntrinsicBoundsWithLayout() throws {
        let commands: [Value] = [
            .object(["op": .text("ellipse"), "position": .point(.init(x: 40, y: 50)), "size": .point(.init(x: 30, y: 60))]),
        ]
        let view = Layer(kind: .view, properties: [
            .shapePath: .array(commands), .fitShape: .bool(true), .heightMode: .text("Auto"),
            .size: .size(.init(width: 120, height: 0)),
        ])
        let tree = ResolvedLayer(Layer(kind: .screen, children: [view])).laidOut()
        #expect(tree.children[0].size.height == 60)
        let renderer = LayerRenderer()
        renderer.render(tree)
        let shape = try #require(renderer.layer(for: view.id) as? CAShapeLayer)
        #expect(shape.path?.boundingBoxOfPath == CGRect(x: 0, y: 0, width: 120, height: 60))
    }

    @Test func pathAndTrimReachTheRenderedLayer() {
        let commands: [Value] = [
            .object(["op": .text("move"), "position": .point(Point2(x: 10, y: 20))]),
            .object(["op": .text("line"), "position": .point(Point2(x: 40, y: 60))]),
        ]
        let view = Layer(kind: .view, properties: [
            .shapePath: .array(commands), .strokeWidth: .number(4),
            .strokeStart: .number(0.2), .strokeEnd: .number(0.7),
        ])
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [view])))
        let shape = renderer.layer(for: view.id) as? CAShapeLayer
        #expect(shape?.path?.boundingBox == CGRect(x: 10, y: 20, width: 30, height: 40))
        #expect(shape?.strokeStart == 0.2)
        #expect(shape?.strokeEnd == 0.7)
        #expect(shape?.lineWidth == 4)
    }
}
