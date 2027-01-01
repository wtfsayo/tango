import Foundation
import Testing
@testable import PaperModel
@testable import PaperEngine
@testable import PaperEditor

/// Origami's Scroll (builtin 7502) follows only touches on its Content Layer, inside its
/// bounds, and keeps its own state for each copy of that layer (ScrollPatch.cpp:
/// `filter_touches`, `ctx.stateAtLoopIndex`). The parent is only the viewport it measures.
@MainActor
@Suite struct OrigamiScrollContentTests {
    let frame = 1.0 / 60.0

    /// Two contents side by side in one clipping viewport, each with its own imported Scroll
    /// and Scroll Settings, an imported Interaction on the viewport, and a button below that
    /// taps each scroll's Jump to Y. Imported, saved and reopened.
    private func reopened() throws -> (document: PaperModel.Document, a: Layer, b: Layer, scrolls: (NodeID, NodeID)) {
        typealias Port = OrigamiGraph.SourcePort
        let contentA = Layer(name: "A", kind: .view, properties: [
            .position: .point(.zero), .size: .size(Size2(width: 90, height: 1000)),
        ])
        let contentB = Layer(name: "B", kind: .view, properties: [
            .position: .point(Point2(x: 110, y: 0)), .size: .size(Size2(width: 90, height: 1000)),
        ])
        var viewport = Layer(name: "Viewport", kind: .view, properties: [
            .position: .point(.zero), .size: .size(Size2(width: 200, height: 400)), .clips: .bool(true),
        ])
        viewport.children = [contentA, contentB]
        let buttonA = Layer(name: "Jump A", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 500)), .size: .size(Size2(width: 90, height: 80)),
        ])
        let buttonB = Layer(name: "Jump B", kind: .view, properties: [
            .position: .point(Point2(x: 110, y: 500)), .size: .size(Size2(width: 90, height: 80)),
        ])
        var screen = Layer(kind: .screen, children: [viewport, buttonA, buttonB])
        screen.set(.size, .size(Size2(width: 200, height: 700)))

        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.layers = [1: contentA, 2: contentB, 3: viewport]
        for (id, layer) in graph.layers { graph.nodes[id] = PatchNode.view(of: layer.id) }
        func scrollSource(_ id: UInt64, _ base: UInt64) -> OrigamiGraph.SourcePatch {
            .init(builtin: 7502, prototype: "builtin.layer.scroll", name: "Scroll \(id)", inputs: [
                Port(id: base, name: "Content Layer"),
                Port(id: base + 1, name: "Settings"),
                Port(id: base + 2, name: "Scroll X", defaultValue: .number(0)),
                Port(id: base + 3, name: "Scroll Y", defaultValue: .number(1)),
            ], outputs: [
                Port(id: base + 4, name: "X"), Port(id: base + 5, name: "Y"),
                Port(id: base + 6, name: "Page X"), Port(id: base + 7, name: "Page Y"),
            ])
        }
        graph.patches = [10: scrollSource(10, 100), 11: scrollSource(11, 110)]
        graph.patchOrder = [10, 11]
        graph.nodes[10] = PatchNode(kind: "scroll")
        graph.nodes[11] = PatchNode(kind: "scroll")
        // Instant jumps to different places.
        graph.nodes[20] = PatchNode(kind: "origamiScrollSettings", inputs: ["jumpStyleY": .number(1), "jumpPositionY": .number(-300)])
        graph.nodes[21] = PatchNode(kind: "origamiScrollSettings", inputs: ["jumpStyleY": .number(1), "jumpPositionY": .number(-100)])
        graph.targets = [100: 1, 110: 2]
        graph.connections = [(20, 200, 10, 101), (21, 210, 11, 111)]
        var cables: [Connection] = []
        graph.attachInputs(to: screen, cables: &cables)
        try graph.connectScroll(screen: screen, cables: &cables)

        let scrollA = try #require(graph.nodes[10]), scrollB = try #require(graph.nodes[11])
        #expect(scrollA.layerID == contentA.id && scrollB.layerID == contentB.id)
        let viewportNode = try #require(graph.nodes[3])
        for scroll in [scrollA, scrollB] {
            for (from, to) in [("frameWidth", "viewportWidth"), ("frameHeight", "viewportHeight")] {
                #expect(cables.contains { $0.from == PortRef(node: viewportNode.id, port: from) && $0.to == PortRef(node: scroll.id, port: to) })
            }
        }

        var interaction = PatchNode(kind: PatchKind.interaction, layerID: viewport.id)
        interaction.origamiInteraction = true
        interaction.observesDescendantTouches = true
        let tapA = PatchNode(kind: PatchKind.tap, layerID: buttonA.id)
        let tapB = PatchNode(kind: PatchKind.tap, layerID: buttonB.id)
        for (settings, scroll, content, tap) in [(20 as UInt64, scrollA, UInt64(1), tapA), (21, scrollB, 2, tapB)] {
            let settingsNode = try #require(graph.nodes[settings])
            let contentNode = try #require(graph.nodes[content])
            cables += [
                Connection(from: PortRef(node: settingsNode.id, port: "settings"), to: PortRef(node: scroll.id, port: "settings")),
                Connection(from: PortRef(node: scroll.id, port: "offsetY"), to: PortRef(node: contentNode.id, port: "y")),
                Connection(from: PortRef(node: tap.id, port: "tapped"), to: PortRef(node: settingsNode.id, port: "jumpY")),
            ]
        }
        let document = Document(screen: screen, graph: Graph(
            nodes: Array(graph.nodes.values) + graph.generated + [interaction, tapA, tapB], connections: cables))
        let reopened = try PaperModel.Document.decode(from: document.encoded())
        return (reopened, contentA, contentB, (scrollA.id, scrollB.id))
    }

    private func value(_ runtime: Runtime, _ node: NodeID, _ port: String = "offsetY") -> Value {
        runtime.outputValue(PortRef(node: node, port: port)) ?? .number(.nan)
    }

    private func drag(_ runtime: Runtime, at x: Double, lift: Bool = true) {
        var point = Point2(x: x, y: 300)
        runtime.send(.touchDown(point))
        runtime.tick(dt: frame)
        for _ in 0..<8 {
            point.y -= 12
            runtime.send(.touchMoved(point))
            runtime.tick(dt: frame)
        }
        guard lift else { return }
        runtime.send(.touchUp(point))
        runtime.tick(dt: frame)
        runtime.advance(seconds: 4)
    }

    private func tap(_ runtime: Runtime, _ point: Point2) {
        runtime.send(.touchDown(point))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(point))
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
    }

    @Test func siblingContentsInOneViewportScrollAndJumpOnTheirOwnAfterReopening() throws {
        let (document, a, b, (scrollA, scrollB)) = try reopened()
        #expect(document.graph.nodes.first { $0.id == scrollA }?.layerID == a.id)
        #expect(document.graph.nodes.first { $0.id == scrollB }?.layerID == b.id)
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        func y(_ node: NodeID) -> Double { value(runtime, node).numberValue }

        // The viewport between the two contents is no content: nothing scrolls.
        drag(runtime, at: 100)
        #expect(y(scrollA) == 0 && y(scrollB) == 0)

        // A finger on A moves A alone, though the viewport it is in has an Interaction.
        drag(runtime, at: 45)
        let scrolledA = y(scrollA)
        #expect(scrolledA < -20 && scrolledA >= -600)
        #expect(y(scrollB) == 0)
        #expect(runtime.resolved.find(a.id)?.origin.y == scrolledA)
        #expect(runtime.resolved.find(b.id)?.origin == Point2(x: 110, y: 0))

        // Each Jump to Y moves its own content only.
        tap(runtime, Point2(x: 45, y: 540))
        #expect(y(scrollA) == -300)
        #expect(y(scrollB) == 0)
        tap(runtime, Point2(x: 155, y: 540))
        #expect(y(scrollB) == -100)
        #expect(y(scrollA) == -300)

        // B follows its finger from where it jumped; A holds its jump.
        drag(runtime, at: 155, lift: false)
        #expect(value(runtime, scrollB, "dragging") == .bool(true))
        #expect(value(runtime, scrollA, "dragging") == .bool(false))
        #expect(y(scrollB) < -100)
        #expect(y(scrollA) == -300)
        runtime.send(.touchUp(Point2(x: 155, y: 204)))
        runtime.tick(dt: frame)
        runtime.advance(seconds: 4)
        #expect(y(scrollB) < -100 && y(scrollB) >= -600)
        #expect(y(scrollA) == -300)
        #expect(runtime.resolved.find(a.id)?.origin.y == -300)
        #expect(runtime.resolved.find(b.id)?.origin.y == y(scrollB))
    }
}
