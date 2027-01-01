import Testing
import PaperModel
@testable import PaperEngine

@Suite struct FrameDependencyTests {
    let frame = 1.0 / 60.0

    @Test func scrollMovesItsMeasuredContentOnTheSameTick() throws {
        let content = Layer(kind: .view, properties: [.size: .size(Size2(width: 200, height: 900))])
        let viewport = Layer(kind: .view, properties: [.size: .size(Size2(width: 200, height: 300))], children: [content])
        let scroll = PatchNode(kind: "scroll", inputs: [
            "axis": .text("Vertical"), "modeX": .number(0), "modeY": .number(1),
            "viewportWidth": .number(200), "viewportHeight": .number(300),
        ], layerID: viewport.id)
        let inset = PatchNode(kind: "add", inputs: ["b": .number(40)])
        // Visit Scroll first: walking back through its size inputs used to put Add before Scroll.
        var document = Document(screen: Layer(kind: .screen, children: [viewport]), graph: Graph(nodes: [scroll, inset]))
        let view = try #require(document.graph.viewNode(layer: content.id))
        document.graph.connect(from: .init(node: view.id, port: "frameWidth"), to: .init(node: scroll.id, port: "contentWidth"))
        document.graph.connect(from: .init(node: view.id, port: "frameHeight"), to: .init(node: scroll.id, port: "contentHeight"))
        let offset = PortRef(node: scroll.id, port: "offsetY")
        let position = PortRef(node: inset.id, port: "result")
        document.graph.connect(from: offset, to: .init(node: inset.id, port: "a"))
        document.graph.connect(from: position, to: .init(node: view.id, port: "y"))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        runtime.send(.touchDown(Point2(x: 100, y: 250)))
        runtime.tick(dt: frame)
        for distance in [20.0, 35.0] {
            runtime.send(.touchMoved(Point2(x: 100, y: 250 - distance)))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(offset) == .number(-distance))
            #expect(runtime.outputValue(position) == .number(40 - distance))
            #expect(runtime.resolved.find(content.id)?.position.y == 40 - distance)
        }
    }

    @Test func aFrameReaderBeforeItsViewGetsExactlyTheLastLayout() throws {
        let layer = Layer(kind: .view)
        let count = PatchNode(kind: "add", inputs: ["b": .number(1)])
        let follow = PatchNode(kind: "add", inputs: ["b": .number(10)])
        var document = Document(screen: Layer(kind: .screen, children: [layer]), graph: Graph(nodes: [follow, count]))
        let view = try #require(document.graph.viewNode(layer: layer.id))
        // Ordinary feedback still advances once per tick. The frame cable adds exactly one tick.
        let result = PortRef(node: count.id, port: "result")
        document.graph.connect(from: result, to: .init(node: count.id, port: "a"))
        document.graph.connect(from: result, to: .init(node: view.id, port: "x"))
        document.graph.connect(from: .init(node: view.id, port: "frameX"), to: .init(node: follow.id, port: "a"))
        document.graph.connect(from: .init(node: follow.id, port: "result"), to: .init(node: view.id, port: "y"))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        for x in [2.0, 3.0, 4.0] {
            runtime.tick(dt: frame)
            #expect(runtime.resolved.find(layer.id)?.position == Point2(x: x, y: x - 1 + 10))
        }
    }
}
