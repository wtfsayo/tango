import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Scroll view settings and commands (spec 7.1–7.2).
@Suite struct ScrollPhysicsTests {
    let frame = 1.0 / 60.0

    func make(_ settings: [LayerProperty: Value] = [:], cabledDeceleration: Double? = nil) -> (Runtime, NodeID) {
        var list = Layer.new(.scrollView)
        list.set(.size, .size(Size2(width: 200, height: 200)))
        for (property, value) in settings { list.set(property, value) }
        list.children = (0..<6).map { _ in
            Layer(kind: .view, properties: [.size: .size(Size2(width: 100, height: 100))])
        }
        let view = PatchNode.view(of: list.id)
        let button = Layer(kind: .view, properties: [
            .position: .point(Point2(x: 220, y: 0)),
            .size: .size(Size2(width: 100, height: 100)),
        ])
        let touch = PatchNode.interaction(on: button.id)
        var graph = Graph(nodes: [touch, view])
        graph.connect(from: PortRef(node: touch.id, port: "tap"), to: PortRef(node: view.id, port: "scrollJump"))
        if let cabledDeceleration {
            let source = PatchNode(kind: "value", inputs: ["value": .number(cabledDeceleration)], valueType: .number)
            graph.add(source)
            graph.connect(from: PortRef(node: source.id, port: "value"), to: PortRef(node: view.id, port: "scrollDeceleration"))
        }
        let runtime = Runtime(document: Document(screen: Layer(kind: .screen, children: [list, button]), graph: graph))
        runtime.tick(dt: frame)
        return (runtime, view.id)
    }

    func offset(_ runtime: Runtime, _ node: NodeID) -> Double {
        runtime.outputValue(PortRef(node: node, port: "offset"))!.numberValue
    }

    func tap(_ runtime: Runtime) {
        let point = Point2(x: 250, y: 50)
        runtime.send(.touchDown(point)); runtime.tick(dt: frame)
        runtime.send(.touchUp(point)); runtime.tick(dt: frame)
    }

    func drag(_ runtime: Runtime, from: Double, to: Double) {
        runtime.send(.touchDown(Point2(x: 50, y: from))); runtime.tick(dt: frame)
        for step in 1...6 {
            let y = from + (to - from) * Double(step) / 6
            runtime.send(.touchMoved(Point2(x: 50, y: y))); runtime.tick(dt: frame)
        }
        runtime.send(.touchUp(Point2(x: 50, y: to))); runtime.tick(dt: frame)
    }

    @Test func jumpIsClampedAndDoesNotSnapAway() {
        let (runtime, node) = make([.pageSize: .number(100), .scrollJumpOffset: .number(-175)])
        tap(runtime)
        #expect(offset(runtime, node) == -175)
        runtime.tick(dt: frame)
        #expect(offset(runtime, node) == -175)
        #expect(runtime.settle(within: 2))

        let (bounded, other) = make([.scrollJumpOffset: .number(-1000)])
        tap(bounded)
        #expect(offset(bounded, other) == -400)
    }

    @Test func animatedJumpCanBeCaughtAndSettles() {
        let (runtime, node) = make([
            .scrollJumpOffset: .number(-300), .scrollJumpAnimated: .bool(true),
            .scrollSnapResponse: .number(0.6), .scrollSnapDamping: .number(1),
        ])
        tap(runtime)
        #expect(offset(runtime, node) < 0 && offset(runtime, node) > -300)
        runtime.advance(seconds: 0.1)
        let before = offset(runtime, node)
        runtime.send(.touchDown(Point2(x: 50, y: 150))); runtime.tick(dt: frame)
        runtime.send(.touchMoved(Point2(x: 50, y: 120))); runtime.tick(dt: frame)
        #expect(abs(offset(runtime, node) - before) < 80)
        runtime.send(.touchUp(Point2(x: 50, y: 120))); runtime.tick(dt: frame)
        #expect(runtime.settle(within: 8))
        #expect(offset(runtime, node).isFinite)
    }

    @Test func pagePaddingChangesTheSnapPitch() {
        let (runtime, node) = make([
            .pageSize: .number(100), .scrollPagePadding: .number(20),
            .scrollPageProjection: .number(0),
        ])
        drag(runtime, from: 170, to: 80)
        #expect(runtime.settle(within: 5))
        #expect(offset(runtime, node) == -120)
    }

    @Test func cabledDecelerationControlsCoasting() {
        let (fastStop, fastNode) = make(cabledDeceleration: 0)
        let (coasting, coastNode) = make(cabledDeceleration: 0.998)
        drag(fastStop, from: 170, to: 100)
        drag(coasting, from: 170, to: 100)
        fastStop.advance(seconds: 0.15)
        coasting.advance(seconds: 0.15)
        #expect(offset(coasting, coastNode) < offset(fastStop, fastNode))
        #expect(fastStop.settle(within: 5))
        #expect(coasting.settle(within: 8))
    }

    @Test func zeroRubberBandKeepsOverscrollAtTheBoundary() {
        let (runtime, node) = make([.scrollRubberBand: .number(0)])
        runtime.send(.touchDown(Point2(x: 50, y: 50))); runtime.tick(dt: frame)
        runtime.send(.touchMoved(Point2(x: 50, y: 150))); runtime.tick(dt: frame)
        #expect(offset(runtime, node) == 0)
        runtime.send(.touchUp(Point2(x: 50, y: 150))); runtime.tick(dt: frame)
        #expect(runtime.settle(within: 5))
    }

    @Test func nonfiniteSettingsKeepMotionFiniteAndStop() {
        let (runtime, node) = make([
            .scrollDeceleration: .number(.nan), .scrollRubberBand: .number(.infinity),
            .scrollPageProjection: .number(.infinity), .scrollSnapResponse: .number(.nan),
            .scrollBoundaryDamping: .number(.infinity),
        ])
        drag(runtime, from: 170, to: 60)
        #expect(runtime.settle(within: 8))
        #expect(offset(runtime, node).isFinite)
        #expect(!runtime.needsAnotherFrame)
    }
}
