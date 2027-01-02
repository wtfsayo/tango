import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct OrigamiDragAuthoringTests {
    private let card = Layer(name: "Card", kind: .view, properties: [
        .position: .point(Point2(x: 20, y: 30)), .size: .size(Size2(width: 80, height: 80)),
    ])

    private func store(with children: [Layer]) -> DocumentStore {
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .size: .size(Size2(width: 375, height: 667)),
        ], children: children)
        return DocumentStore(package: DocumentPackage(document: PaperModel.Document(screen: screen)))
    }

    private func step(_ runtime: Runtime, _ event: InputEvent) {
        runtime.send(event)
        runtime.tick(dt: 1.0 / 60)
    }

    @Test func undoAndReopenKeepAnEditableDragThatAccumulatesAcrossTouches() throws {
        let store = store(with: [card])
        store.selectedLayers = [card.id]
        let before = store.fullDocument
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        let added = store.addDrag(for: card.id)
        undo.endUndoGrouping()
        let drag = try #require(added)
        #expect(drag.warning == nil)
        #expect(store.selectedLayers == [card.id])
        #expect(store.selectedNodes.contains(drag.position))
        undo.undo()
        #expect(store.fullDocument == before)
        #expect(store.selectedLayers == [card.id])
        undo.redo()
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        #expect(runtime.resolved.find(card.id)?.position == Point2(x: 20, y: 30))
        step(runtime, .touchBegan(id: 1, Point2(x: 40, y: 50)))
        step(runtime, .touchChanged(id: 1, Point2(x: 60, y: 60)))
        #expect(runtime.resolved.find(card.id)?.position == Point2(x: 40, y: 40))
        #expect(runtime.outputValue(.init(node: drag.position, port: "translation")) == .size(Size2(width: 20, height: 10)))
        step(runtime, .touchEnded(id: 1, Point2(x: 60, y: 60)))
        step(runtime, .touchBegan(id: 2, Point2(x: 60, y: 60)))
        step(runtime, .touchChanged(id: 2, Point2(x: 55, y: 75)))
        #expect(runtime.resolved.find(card.id)?.position == Point2(x: 35, y: 55))
    }

    @Test func sharedEnableReclaimsAHeldDescendantTouchWithoutJumping() throws {
        var parent = card
        let child = Layer(name: "Button", kind: .view, properties: [.size: .size(Size2(width: 80, height: 80))])
        parent.children = [child]
        let store = store(with: [parent])
        let button = store.addInteraction(for: child.id)
        let drag = try #require(store.addDrag(for: parent.id))
        let key = PatchNode(kind: "keyboard", inputs: ["key": .text("a")])
        store.apply("Gate Drag") { document in
            document.graph.add(key)
            for id in [drag.interaction, drag.position] {
                document.graph.connect(from: .init(node: key.id, port: "down"), to: .init(node: id, port: "enabled"))
            }
        }
        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 0)
        step(runtime, .keyDown("a"))
        step(runtime, .touchBegan(id: 1, Point2(x: 40, y: 50)))
        #expect(runtime.outputValue(.init(node: button, port: "down")) == .bool(true))
        step(runtime, .touchChanged(id: 1, Point2(x: 50, y: 60)))
        #expect(runtime.resolved.find(card.id)?.position == Point2(x: 30, y: 40))
        step(runtime, .keyUp("a"))
        step(runtime, .touchChanged(id: 1, Point2(x: 60, y: 70)))
        step(runtime, .keyDown("a"))
        #expect(runtime.resolved.find(card.id)?.position == Point2(x: 30, y: 40))
        step(runtime, .touchChanged(id: 1, Point2(x: 65, y: 75)))
        #expect(runtime.resolved.find(card.id)?.position == Point2(x: 35, y: 45))
    }

    @Test(arguments: ["position", "x", "y"])
    func existingPlacementWinsButDragStillReportsMovement(_ port: String) throws {
        let store = store(with: [card])
        let view = try #require(store.viewNode(for: card.id))
        let source = PatchNode(kind: "value", inputs: ["value": port == "position" ? .point(.init(x: 10, y: 10)) : .number(10)],
                               valueType: port == "position" ? .point : .number)
        let input = PortRef(node: view.id, port: port)
        store.apply("Position Card") {
            $0.graph.add(source)
            $0.graph.connect(from: .init(node: source.id, port: "value"), to: input)
        }
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_patch", "kind": "origamiDragPosition", "view": "Card", "ref": "drag"],
        ]])
        #expect(!result.isError)
        #expect(result.text.contains("warnings"))
        let drag = try #require(store.document.graph.nodes.first { $0.kind == "origamiDragPosition" })
        #expect(store.document.graph.connection(into: input)?.from.node == source.id)
        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 0)
        let initial = runtime.resolved.find(card.id)?.position
        step(runtime, .touchBegan(id: 1, Point2(x: 40, y: 50)))
        step(runtime, .touchChanged(id: 1, Point2(x: 50, y: 60)))
        #expect(runtime.resolved.find(card.id)?.position == initial)
        #expect(runtime.outputValue(.init(node: drag.id, port: "position")) == .point(Point2(x: 30, y: 40)))
    }

    @Test func agentRefConfiguresDragPositionAndDisabledDragLeavesTheFingerToTheViewBehind() throws {
        let back = Layer(name: "Behind", kind: .view, properties: [.size: .size(Size2(width: 375, height: 667))])
        let store = store(with: [back, card])
        let behind = store.addInteraction(for: back.id)
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_patch", "kind": "origamiDragPosition", "view": "Card", "ref": "drag", "inputs": ["enabled": false]],
            ["op": "set_inputs", "patch": "drag", "inputs": ["start": ["x": 30, "y": 40]]],
            ["op": "add_patch", "kind": "origamiDragPosition", "name": "Standalone"],
        ] as [[String: Any]]])
        #expect(!result.text.contains("errors"))
        let graph = store.document.graph
        let standalone = try #require(graph.nodes.first { $0.name == "Standalone" })
        #expect(!graph.connections.contains { $0.from.node == standalone.id || $0.to.node == standalone.id })
        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 0)
        step(runtime, .touchBegan(id: 1, Point2(x: 40, y: 50)))
        step(runtime, .touchChanged(id: 1, Point2(x: 50, y: 60)))
        #expect(runtime.outputValue(.init(node: behind, port: "down")) == .bool(true))
        #expect(runtime.resolved.find(card.id)?.position == Point2(x: 30, y: 40))
        store.deleteSelectedPatches()
        #expect(store.document.layer(card.id) != nil)
        #expect(!store.document.graph.nodes.contains { $0.kind == "origamiDragPosition" })
    }

    @Test func failedAgentConfigurationLeavesNeitherPatchNorCable() {
        let store = store(with: [card])
        let before = store.fullDocument
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_patch", "kind": "origamiDragPosition", "view": "Card", "inputs": ["missing": true]],
        ] as [[String: Any]]])
        #expect(result.isError)
        #expect(store.fullDocument == before)
    }

    @Test func parentLayoutKeepsPlacementUnlessTheChildIsAbsolute() throws {
        var stack = Layer.new(.stack)
        stack.children = [card]
        let store = store(with: [stack])
        let first = try #require(store.addDrag(for: card.id))
        let position = PortRef(node: first.view, port: "position")
        #expect(first.warning != nil)
        #expect(store.document.graph.connection(into: position) == nil)
        store.setProperty(.absolute, of: card.id, to: .bool(true))
        let second = try #require(store.addDrag(for: card.id))
        #expect(second.warning == nil)
        #expect(store.document.graph.connection(into: position)?.from.node == second.position)
    }

    @Test func publishedPlacementAndNestedComponentScopeArePreserved() throws {
        let holder = Layer(name: "Group", kind: .view, children: [card])
        let component = ComponentDefinition(name: "Tile", root: Layer(name: "Tile", kind: .view, children: [holder]))
        let store = DocumentStore()
        store.insertComponent(component)
        let outside = store.document.graph
        store.enterComponent(component.id)
        let view = try #require(store.viewNode(for: card.id))
        let x = PortRef(node: view.id, port: "x")
        let published = try #require(store.publish(x, output: false))
        let drag = try #require(store.addDrag(for: card.id))
        #expect(drag.warning != nil)
        #expect(store.openView == holder.id)
        #expect(store.levelGraph.node(drag.position) != nil)
        #expect(store.levelGraph.node(drag.interaction)?.layerID == card.id)
        #expect(store.document.graph.connection(into: .init(node: view.id, port: "position")) == nil)
        #expect(store.publication(of: x, output: false)?.port.id == published)
        store.exitComponent()
        #expect(store.document.graph == outside)
        #expect(store.fullDocument.component(component.id)?.graph.node(drag.position)?.home == holder.id)
    }
}
