import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct OrigamiPopSwitchAuthoringTests {
    private let card = Layer(name: "Card", kind: .view, properties: [
        .anchor: .point(.zero), .position: .point(.zero), .size: .size(Size2(width: 240, height: 240)), .scale: .number(0.75),
    ])

    private func store(with child: Layer) -> DocumentStore {
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .size: .size(Size2(width: 375, height: 667)),
        ], children: [child])
        return DocumentStore(package: DocumentPackage(document: PaperModel.Document(screen: screen)))
    }

    private func step(_ runtime: Runtime, _ event: InputEvent) {
        runtime.send(event)
        runtime.tick(dt: 1.0 / 60)
    }

    @Test func oneUndoAndReopenKeepAScreenSpaceSwipeAndSpring() throws {
        let store = store(with: card)
        store.selectedLayers = [card.id]
        let before = store.fullDocument
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        let added = store.addPopSwitch(for: card.id)
        undo.endUndoGrouping()
        let pop = try #require(added)
        #expect(store.selectedLayers == [card.id])
        #expect(store.selectedNodes.contains(pop.output))
        undo.undo()
        #expect(store.fullDocument == before)
        undo.redo()
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        let selector = try #require(reopened.graph.node(pop.selector))
        #expect(store.registry.ports(for: selector).input("value")?.options == [
            "None", "Swipe X", "Swipe Y", "Pinch Scale", "Pinch Rotate", "Pinch X", "Pinch Y",
        ])
        let runtime = Runtime(document: reopened)
        let value = PortRef(node: pop.output, port: "value")
        runtime.tick(dt: 0)
        step(runtime, .touchDown(Point2(x: 140, y: 140)))
        step(runtime, .touchMoved(Point2(x: 20, y: 100)))
        #expect(runtime.outputValue(value) == .number(-20))
        #expect(runtime.outputValue(.init(node: pop.interaction, port: "down")) == .bool(true))
        step(runtime, .touchUp(Point2(x: 20, y: 100)))
        #expect(runtime.outputValue(.init(node: pop.output, port: "on")) == .bool(true))
        #expect(runtime.settle(within: 2))
        let end = try #require(runtime.outputValue(value)?.numberValue)
        #expect(abs(end + 100) < 0.001)
    }

    @Test func changingGestureSelectsVerticalNoneAndGlobalTwoFingerMotion() throws {
        let store = store(with: card)
        let pop = try #require(store.addPopSwitch(for: card.id, gesture: 2, select: false))
        let value = PortRef(node: pop.output, port: "value")
        func swipe(at point: Point2) -> Value? {
            let runtime = Runtime(document: store.document)
            runtime.tick(dt: 0)
            step(runtime, .touchDown(point))
            step(runtime, .touchMoved(point - Point2(x: 25, y: 70)))
            return runtime.outputValue(value)
        }
        let inside = Point2(x: 120, y: 120)
        #expect(swipe(at: inside) == .number(30))
        #expect(swipe(at: Point2(x: 300, y: 300)) == .number(100))
        store.setLiteral(.number(0), node: pop.selector, port: "value")
        #expect(swipe(at: inside) == .number(100))
        store.setLiteral(.number(5), node: pop.selector, port: "value")
        store.setLiteral(.bool(false), node: pop.interaction, port: "enabled")
        let runtime = Runtime(document: try PaperModel.Document.decode(from: store.document.encoded()))
        runtime.tick(dt: 0)
        runtime.send(.touchBegan(id: 0, Point2(x: 150, y: 400)))
        step(runtime, .touchBegan(id: 1, Point2(x: 250, y: 400)))
        runtime.send(.touchChanged(id: 0, Point2(x: 110, y: 410)))
        step(runtime, .touchChanged(id: 1, Point2(x: 210, y: 410)))
        #expect(runtime.outputValue(value) == .number(60))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
    func authoredChoicesMatchTheStockGesturePort() throws {
        let (source, imported) = try OrigamiFixture.stock("origami.PopSwitch")
        let gesture = try #require(source.patches[42]?.inputs.first { $0.name == "Gesture" })
        let table = try #require(gesture.enumPort)
        var budget = OrigamiFlatbuffer.EnumBudget()
        let labels = try source.buffer.enumOptions(table, budget: &budget)
        let route = try #require(source.routedInputs[42]?[gesture.id])
        let importedSelector = try #require(imported.graph.node(route.node))
        #expect(PatchRegistry.standard.ports(for: importedSelector).input(route.port)?.options == labels)
        let store = store(with: card)
        let pop = try #require(store.addPopSwitch(for: card.id))
        let authoredSelector = try #require(store.document.graph.node(pop.selector))
        #expect(store.registry.ports(for: authoredSelector).input("value")?.options == labels)
    }

    @Test func nestedBundleFitsBesideTheViewWithoutReplacingItsDrivers() throws {
        let holder = Layer(name: "Group", kind: .view, children: [card])
        let store = store(with: holder)
        let view = try #require(store.viewNode(for: card.id))
        let driver = PatchNode(kind: "value", valueType: .number)
        let input = PortRef(node: view.id, port: "x")
        store.apply("Drive X") { document in
            document.graph.add(driver)
            document.graph.connect(from: .init(node: driver.id, port: "value"), to: input)
        }
        let before = store.document.graph
        #expect(store.addPopSwitch(for: card.id, gesture: 7) == nil)
        #expect(store.document.graph == before)
        let pop = try #require(store.addPopSwitch(for: card.id))
        #expect(store.openView == holder.id)
        let graph = store.document.graph
        #expect(graph.connection(into: input)?.from.node == driver.id)
        #expect(!graph.connections.contains { $0.from.node == pop.output })
        let level = store.levelGraph
        for node in graph.nodes where before.node(node.id) == nil {
            #expect(level.node(node.id) != nil)
            let frame = PatchLayout(node: node, ports: store.visiblePorts(for: node)).frame
            for other in level.nodes where other.id != node.id {
                let otherFrame = PatchLayout(node: other, ports: store.visiblePorts(for: other)).frame
                #expect(!frame.intersects(otherFrame))
            }
        }
    }
}
