import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct AssistantReplacePatchTests {
    private func replace(_ patch: String, _ kind: String) -> [String: Any] {
        ["op": "replace_patch", "patch": patch, "kind": kind]
    }

    @Test func typedFanOutSurvivesUndoAndReopen() throws {
        let box = Layer(name: "Box", kind: .view)
        let feed = PatchNode(kind: "value", inputs: ["value": .point(.init(x: 8, y: 6))], valueType: .point)
        var math = PatchNode(kind: "add", position: .init(x: 360, y: -48), name: "Offset",
                             inputs: ["a": .point(.zero), "b": .point(.init(x: 3, y: 2))], valueType: .point)
        math.home = box.id
        math.source = "Card.swift:8"
        let first = PatchNode(kind: "splitPoint"), second = PatchNode(kind: "splitPoint")
        var graph = Graph(nodes: [feed, math, first, second])
        graph.connect(from: .init(node: feed.id, port: "value"), to: .init(node: math.id, port: "a"))
        for sink in [first, second] {
            graph.connect(from: .init(node: math.id, port: "result"), to: .init(node: sink.id, port: "point"))
        }
        let document = PaperModel.Document(screen: Layer(kind: .screen, children: [box]), graph: graph)
        let store = DocumentStore(package: DocumentPackage(document: document))
        let toolbox = AssistantToolbox(store: store)
        let before = store.fullDocument
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        let result = toolbox.call("edit_document", input: ["operations": [replace("Offset", "subtract")]])
        undo.endUndoGrouping()
        #expect(!result.isError)
        var expected = before
        expected.graph.update(math.id) { $0.kind = "subtract" }
        #expect(store.fullDocument == expected)
        undo.undo()
        #expect(store.fullDocument == before)
        undo.redo()
        #expect(store.fullDocument == expected)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).tango")
        defer { try? FileManager.default.removeItem(at: url) }
        try store.package.write(to: url)
        let reopened = try DocumentPackage(contentsOf: url).document
        #expect(reopened.graph == expected.graph)
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 1.0 / 60)
        for sink in [first, second] {
            #expect(runtime.outputValues(.init(node: sink.id, port: "x")) == [.number(5)])
            #expect(runtime.outputValues(.init(node: sink.id, port: "y")) == [.number(4)])
        }
    }

    @Test func componentBatchUsesTheCurrentPatchAndRetainsDefaults() throws {
        let component = ComponentDefinition(name: "Card", root: Layer(kind: .view))
        var document = PaperModel.Document(screen: Layer(kind: .screen, children: [component.instance()]))
        document.components = [component]
        let store = DocumentStore(package: DocumentPackage(document: document))
        let toolbox = AssistantToolbox(store: store)
        store.enterComponent(component.id)
        let before = store.fullDocument
        let revision = store.documentRevision
        let operations: [[String: Any]] = [
            ["op": "add_patch", "ref": "scale", "kind": "multiply", "inputs": ["a": 7]],
            replace("scale", "subtract"), replace("scale", "add"),
            ["op": "add_patch", "kind": "abs", "ref": "sink"],
            ["op": "connect", "from": "scale.result", "to": "sink.value"],
        ]
        _ = try toolbox.editTransaction(["documentRevision": revision, "scopeGuard": toolbox.scopeGuard, "operations": operations])
        #expect(store.documentRevision == revision + 1)
        #expect(store.fullDocument.graph == before.graph)
        let id = try #require(store.agentRefs.nodes["scale"])
        let node = try #require(store.document.graph.node(id))
        #expect(node.kind == "add")
        #expect(node.inputs == ["a": .number(7), "b": .number(1)])
        #expect(store.document.graph.connections.first?.from == PortRef(node: id, port: "result"))
    }

    @Test func refusalProtectsLiteralsDirectionsTypesAndPublishedPorts() throws {
        let store = DocumentStore()
        let toolbox = AssistantToolbox(store: store)
        let setup: [[String: Any]] = [
            ["op": "add_view", "kind": "view", "name": "Box", "ref": "box"],
            ["op": "add_patch", "kind": "add", "ref": "math", "inside": "box"],
            ["op": "publish_port", "patch": "math", "input": "a"],
            ["op": "add_patch", "kind": "value", "ref": "number"],
            ["op": "add_patch", "kind": "abs", "ref": "magnitude"],
            ["op": "connect", "from": "number.value", "to": "magnitude.value"],
            ["op": "add_patch", "kind": "greater", "ref": "compare"],
            ["op": "connect", "from": "compare.result", "to": "box.opacity"],
            ["op": "add_patch", "kind": "clamp", "ref": "limit", "inputs": ["min": 4]],
            ["op": "add_patch", "kind": "tap", "view": "box", "ref": "touch"],
            ["op": "add_patch", "kind": "round", "ref": "plain"],
            ["op": "add_patch", "kind": "value", "type": "color", "ref": "tint"],
        ]
        let result = toolbox.call("edit_document", input: ["operations": setup])
        let answer = try #require(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
        try #require(answer["applied"] as? Int == setup.count)
        let before = store.fullDocument
        let revision = store.documentRevision
        let invalid = [
            replace("math", "value"), // Published input A would disappear.
            replace("number", "abs"), // Value exists only as an input on Abs.
            replace("magnitude", "makePoint"), // No Value input for the existing feed.
            replace("compare", "add"), // Result changes type even though both can feed opacity.
            replace("limit", "round"), // Min is stored but not wired.
            replace("tint", "add"), // The generic type can’t silently change.
            replace("touch", "add"), replace("box", "add"),
        ] + ["view", "tap", "navigate", "component.input", "javascript", "control.slider", "camera",
             "networkRequest", "origamiBluetoothSend", "unknown"].map { replace("plain", $0) }
        for operation in invalid {
            let refusal = toolbox.call("edit_document", input: ["operations": [operation]])
            #expect(refusal.isError)
            #expect(store.fullDocument == before)
            #expect(store.documentRevision == revision)
        }
        #expect(throws: AssistantToolbox.Problem.self) {
            try toolbox.editTransaction(["documentRevision": revision, "scopeGuard": toolbox.scopeGuard, "operations": [
                replace("math", "multiply"), replace("math", "value"),
            ]])
        }
        #expect(store.fullDocument == before)
        #expect(store.documentRevision == revision)
    }
}
