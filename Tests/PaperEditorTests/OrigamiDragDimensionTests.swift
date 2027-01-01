import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// `origami.Drag` reports Translation and Velocity as Origami's DIMENSION_VEC2 (width and
/// height). Drag Position reports them as sizes itself, so the imported outputs keep
/// their type and values without a Value patch in between.
@MainActor
@Suite struct OrigamiDragDimensionTests {
    private typealias Port = OrigamiGraph.SourcePort

    private struct Fixture {
        let graph: OrigamiGraph
        let screen: Layer
        let cables: [Connection]
    }

    private func dragFixture(target: UInt64? = 99, wired: Bool = false) throws -> Fixture {
        let square = Layer(name: "Square", kind: .view, properties: [
            .position: .point(Point2(x: 20, y: 20)),
            .size: .size(Size2(width: 80, height: 80)),
        ])
        let screen = Layer(name: "Screen", kind: .screen,
                           properties: [.size: .size(Size2(width: 375, height: 667))], children: [square])
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.layers[99] = square
        graph.patches[1] = .init(builtin: 0, prototype: "origami.Drag", name: "Drag", inputs: [
            Port(id: 11, name: "Enable", defaultValue: .bool(true), type: 5),
            Port(id: 12, name: "Layer", type: 13),
            Port(id: 13, name: "Start", defaultValue: .point(.zero), type: 1),
            Port(id: 14, name: "Reset", defaultValue: .pulse(false), type: 5),
            Port(id: 15, name: "Settings", type: 13),
        ], outputs: [
            Port(id: 21, name: "Position", type: 1),
            Port(id: 22, name: "Velocity", type: 17),
            Port(id: 23, name: "Translation", type: 17),
        ])
        graph.patchOrder = [1]
        graph.targets[12] = target
        if wired { graph.connections.append((2, 31, 1, 12)) }
        try graph.createNodes()
        var cables: [Connection] = []
        graph.attachInputs(to: screen, cables: &cables)
        try graph.connectScroll(screen: screen, cables: &cables)
        return Fixture(graph: graph, screen: screen, cables: cables)
    }

    @Test func aMissingLayerIsNotAnEmptyLayerAfterReopening() throws {
        for target: UInt64? in [nil, 0, 100] {
            let fixture = try dragFixture(target: target)
            let graph = fixture.graph
            let input = try #require(graph.nodes[1])
            let position = try #require(graph.routedOutputs[1]?[21])
            let document = Document(screen: fixture.screen, graph: Graph(nodes: [input] + graph.generated,
                                                                         connections: fixture.cables))
            let runtime = Runtime(document: try Document.decode(from: document.encoded()))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchDown(Point2(x: 200, y: 300)))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchChanged(id: 0, Point2(x: 215, y: 320)))
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValue(position) == .point(target == 100 ? .zero : Point2(x: 15, y: 20)))
            #expect(graph.warnings.contains { $0.contains("missing view 100") } == (target == 100))
        }
    }

    @Test func wiredLayerOverridesTheStoredScreenAfterReopening() throws {
        let fixture = try dragFixture(target: 0, wired: true)
        let graph = fixture.graph
        let input = try #require(graph.nodes[1])
        let port = try #require(graph.ports[1]?[12])
        let position = try #require(graph.routedOutputs[1]?[21])
        let square = try #require(graph.layers[99])
        let target = PatchNode(kind: "value", inputs: ["value": .text(square.id.uuidString)], valueType: .text)
        let cable = Connection(from: .init(node: target.id, port: "value"), to: .init(node: input.id, port: port))
        let document = Document(screen: fixture.screen, graph: Graph(nodes: [target, input] + graph.generated,
                                                                     connections: fixture.cables + [cable]))
        let runtime = Runtime(document: try Document.decode(from: document.encoded()))
        runtime.tick(dt: 1 / 60)
        for x in [200.0, 40.0] {
            runtime.send(.touchBegan(id: 1, Point2(x: x, y: 40)))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchChanged(id: 1, Point2(x: x + 20, y: 40)))
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValue(position) == .point(x == 200 ? .zero : Point2(x: 20, y: 0)))
            runtime.send(.touchEnded(id: 1, Point2(x: x + 20, y: 40)))
            runtime.tick(dt: 1 / 60)
        }
    }

    @Test func dragTranslationAndVelocityKeepOrigamiSizeTypeAndValues() throws {
        let fixture = try dragFixture()
        let graph = fixture.graph
        let interaction = try #require(graph.nodes[1])
        let translationRoute = try #require(graph.routedOutputs[1]?[23])
        let velocityRoute = try #require(graph.routedOutputs[1]?[22])
        let positionRoute = try #require(graph.routedOutputs[1]?[21])
        #expect(interaction.kind == PatchKind.interaction)
        #expect(positionRoute.node != interaction.id && positionRoute.port == "position")
        #expect(translationRoute.node == positionRoute.node && translationRoute.port == "translation")
        #expect(velocityRoute.node == positionRoute.node && velocityRoute.port == "velocity")
        // No Value patch stands in for the Drag's own size outputs.
        #expect(!graph.generated.contains { $0.kind == "value" })

        let drag = try #require(graph.generated.first { $0.id == positionRoute.node })
        let ports = PatchRegistry.standard.ports(for: drag)
        #expect(ports.output("translation")?.type == .size)
        #expect(ports.output("velocity")?.type == .size)
        // A size output still reaches a point input, so existing downstream wiring holds.
        #expect(Value.canConnect(from: .size, to: .point))

        let document = Document(
            screen: fixture.screen,
            graph: Graph(nodes: graph.patchOrder.compactMap { graph.nodes[$0] } + graph.generated,
                         connections: fixture.cables))
        let runtime = Runtime(document: document)
        let frame = 1.0 / 60
        runtime.tick(dt: frame)
        runtime.send(.touchBegan(id: 0, Point2(x: 40, y: 50)))
        runtime.tick(dt: frame)
        runtime.send(.touchChanged(id: 0, Point2(x: 70, y: 35)))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(translationRoute) == .size(Size2(width: 30, height: -15)))
        // 30 and 15 points in one frame, with the vertical sign flipped.
        #expect(runtime.outputValue(velocityRoute) == .size(Size2(width: 30 / frame, height: 15 / frame)))
        #expect(runtime.outputValue(positionRoute) == .point(Point2(x: 30, y: -15)))
    }
}
