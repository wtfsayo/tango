import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@MainActor
@Suite struct OrigamiPressureAuthoringTests {
    private func store(with views: [Layer]) -> DocumentStore {
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .size: .size(Size2(width: 375, height: 667)),
        ], children: views)
        return DocumentStore(package: .init(document: PaperModel.Document(screen: screen)))
    }

    private func view(_ name: String, x: Double = 0, width: Double = 160, children: [Layer] = []) -> Layer {
        Layer(name: name, kind: .view, properties: [
            .anchor: .point(.zero), .position: .point(Point2(x: x, y: 0)),
            .size: .size(Size2(width: width, height: 160)),
        ], children: children)
    }

    @Test func undoRedoAndReopenKeepPressureOnTheCardAndItsInteractiveChild() throws {
        let child = view("Button", width: 80)
        let card = view("Card", children: [child]), sibling = view("Other", x: 190)
        let store = store(with: [card, sibling])
        let button = store.addInteraction(for: child.id)
        let other = store.addInteraction(for: sibling.id)
        store.selectedLayers = [card.id]
        let before = store.fullDocument
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        let added = store.addTouchSignal(.peekPop, for: card.id)
        undo.endUndoGrouping()
        let peek = try #require(added)
        #expect(store.selectedLayers == [card.id])
        #expect(store.selectedNodes.contains(peek.output))
        undo.undo()
        #expect(store.fullDocument == before)
        undo.redo()

        var document = try PaperModel.Document.decode(from: store.document.encoded())
        let interaction = try #require(document.graph.node(peek.interaction))
        #expect(interaction.kind == PatchKind.interaction)
        #expect(interaction.layerID == card.id)
        #expect(interaction.origamiInteraction == true)
        #expect(interaction.observesDescendantTouches == true)
        #expect(document.graph.node(peek.output)?.kind == "origamiPeekPop")
        let force = PortRef(node: peek.interaction, port: "force")
        #expect(document.graph.connection(into: .init(node: peek.output, port: "force"))?.from == force)

        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        func step(_ event: InputEvent) {
            runtime.send(event)
            runtime.tick(dt: 1.0 / 60)
        }
        func output(_ port: String) -> Value? { runtime.outputValue(.init(node: peek.output, port: port)) }
        let outside = Point2(x: 220, y: 40), inside = Point2(x: 40, y: 40)
        runtime.send(.touchBegan(id: 2, outside))
        step(.touchForce(id: 2, 7))
        #expect(runtime.outputValue(.init(node: other, port: "down")) == .bool(true))
        #expect(runtime.outputValue(force) == .number(0))
        #expect(output("popped") == .bool(false))

        // Pressure changes without motion, independently of the harder press on the sibling.
        runtime.send(.touchBegan(id: 5, inside))
        step(.touchForce(id: 5, 2))
        #expect(runtime.outputValue(.init(node: button, port: "down")) == .bool(true))
        #expect(runtime.outputValue(force) == .number(2))
        #expect(output("peekProgress") == .number(0.5))
        step(.touchForce(id: 5, 4.825))
        #expect(output("peeking") == .bool(true))
        #expect(output("poppedProgress") == .number(0.5))
        #expect(output("popped") == .bool(false))
        step(.touchEnded(id: 2, outside))
        #expect(runtime.outputValue(force) == .number(4.825))
        step(.touchForce(id: 5, 7))
        #expect(output("poppedProgress") == .number(1))
        #expect(output("popped") == .bool(true))
        step(.touchEnded(id: 5, inside))
        #expect(runtime.outputValue(.init(node: button, port: "tap")) == .pulse(true))
        #expect(runtime.outputValue(force) == .number(0))
        #expect(output("peekProgress") == .number(0))
        #expect(output("poppedProgress") == .number(0))
        #expect(output("peeking") == .bool(false))
        #expect(output("popped") == .bool(true))
        document.graph.update(peek.output) { $0.inputs["reset"] = .bool(true) }
        runtime.update(document: document)
        runtime.tick(dt: 1.0 / 60)
        #expect(output("popped") == .bool(false))
    }

    @Test func agentCanEditBothRefsInTheBatchAndKeepStandaloneForceLiteral() throws {
        let card = view("Card")
        let store = store(with: [card])
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_patch", "kind": "origamiPeekPop", "view": "Card", "ref": "peek", "interaction_ref": "press",
             "inputs": ["peekForce": 2]],
            ["op": "set_inputs", "patch": "peek", "inputs": ["popForce": 4]],
            ["op": "set_inputs", "patch": "press", "inputs": ["enabled": false]],
            ["op": "add_patch", "kind": "origamiPeekPop", "name": "Standalone", "inputs": ["force": 7]],
        ] as [[String: Any]]])
        let reply = try #require(try JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
        #expect(reply["errors"] == nil, "\(result.text)")
        let refs = try #require(reply["created"] as? [String: String])
        let document = try PaperModel.Document.decode(from: store.document.encoded())
        let graph = document.graph
        let peek = try #require(graph.nodes.first { AssistantToolbox.short($0.id) == refs["peek"] })
        let press = try #require(graph.nodes.first { AssistantToolbox.short($0.id) == refs["press"] })
        #expect(press.layerID == card.id)
        #expect(press.inputs["enabled"] == .bool(false))
        #expect(peek.inputs["peekForce"] == .number(2))
        #expect(peek.inputs["popForce"] == .number(4))
        #expect(graph.connection(into: .init(node: peek.id, port: "force"))?.from == .init(node: press.id, port: "force"))
        let standalone = try #require(graph.nodes.first { $0.name == "Standalone" })
        #expect(!graph.connections.contains { $0.from.node == standalone.id || $0.to.node == standalone.id })
        #expect(graph.nodes.filter { $0.kind == PatchKind.interaction }.map(\.id) == [press.id])
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        runtime.send(.touchBegan(id: 1, Point2(x: 120, y: 40)))
        runtime.send(.touchForce(id: 1, 7))
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValue(.init(node: peek.id, port: "popped")) == .bool(false))
        #expect(runtime.outputValue(.init(node: standalone.id, port: "popped")) == .bool(true))
        runtime.send(.touchEnded(id: 1, Point2(x: 120, y: 40)))
        runtime.tick(dt: 1.0 / 60)
        store.setLiteral(.bool(true), node: press.id, port: "enabled")
        runtime.update(document: store.document)
        runtime.tick(dt: 1.0 / 60)
        runtime.send(.touchBegan(id: 2, Point2(x: 120, y: 40)))
        runtime.send(.touchForce(id: 2, 4.5))
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValue(.init(node: peek.id, port: "popped")) == .bool(true))
    }

    @Test(arguments: ["force", "Force"])
    func agentCannotOverrideTheWiredPressureWithALiteral(port: String) {
        let store = store(with: [view("Card")])
        let before = store.fullDocument
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_patch", "kind": "origamiPeekPop", "view": "Card", "ref": "peek", "interaction_ref": "press",
             "inputs": ["peekForce": 2, port: 7]],
        ] as [[String: Any]]])
        #expect(result.isError, "\(result.text)")
        #expect(store.fullDocument == before)
    }
}
