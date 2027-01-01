import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiPopSwitchTouchTests {
    @Test(arguments: [nil, 0, 99] as [UInt64?])
    func secondPressOnChildInterruptsScreenSwitchOnlyForScreenTargets(target: UInt64?) throws {
        let card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(.zero), .anchor: .point(.zero), .size: .size(Size2(width: 200, height: 200)),
        ])
        var page = Layer.newPage(name: "Page")
        page.children = [card]
        let screen = Layer(name: "Screen", kind: .screen, children: [page])
        let tap = PatchNode(kind: PatchKind.interaction, position: .zero, layerID: card.id)
        let pop = PatchNode(kind: "origamiPopSwitch", position: .zero, inputs: ["start": .number(0), "end": .number(100)])
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 0, prototype: "origami.PopSwitch", name: "Pop Switch", inputs: [
            .init(id: 11, name: "Layer"), .init(id: 12, name: "Gesture", defaultValue: .number(1)),
        ], outputs: [.init(id: 13, name: "Value")])
        graph.targets[11] = target
        graph.nodes[1] = pop
        var cables = [Connection(from: .init(node: tap.id, port: "tap"), to: .init(node: pop.id, port: "flip"))]
        graph.attachInputs(to: screen, cables: &cables)
        let drag = graph.generated.first { $0.kind == PatchKind.interaction }
        #expect(drag?.layerID == (target == 99 ? nil : screen.id))
        let runtime = Runtime(document: Document(screen: screen, graph: Graph(nodes: [tap, pop] + graph.generated, connections: cables)))
        let frame = 1.0 / 60
        let center = Point2(x: 80, y: 80)
        let value = PortRef(node: pop.id, port: "value")
        runtime.tick(dt: frame)
        runtime.send(.touchDown(center))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(center))
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        runtime.send(.touchDown(center))
        runtime.tick(dt: frame)
        let interrupted = try #require(runtime.outputValue(value)?.numberValue)
        #expect(interrupted > 0 && interrupted < 100)
        runtime.send(.touchMoved(Point2(x: 78, y: 86)))
        runtime.tick(dt: frame)
        let moved = try #require(runtime.outputValue(value)?.numberValue)
        if target == 99 {
            // An unresolved view must not turn into a screen-wide gesture.
            #expect(moved > interrupted)
        } else {
            #expect(moved == interrupted - 2)
        }
    }
}
