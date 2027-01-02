import Foundation
import Testing
import PaperModel
@testable import PaperEditor

/// `set_component_inputs` given a patch: the same literals on every copy of one patch of an
/// imported Origami component, and nothing else.
@MainActor
@Suite struct OrigamiCopyInputsTests {
    private func copy(_ kind: String = "counter", definition: UUID?, local: [UInt64], path: [UInt64],
                      inputs: [String: Value] = ["step": .number(1)], valueType: PortType? = nil) -> PatchNode {
        var node = PatchNode(kind: kind, name: "Step", inputs: inputs, valueType: valueType)
        node.origamiOrigin = OrigamiOrigin(path: path, definition: definition, localPath: local)
        return node
    }

    private func makeStore(_ nodes: [PatchNode], connections: [Connection] = [], components: [ComponentDefinition] = []) -> DocumentStore {
        var document = PaperModel.Document(screen: Layer(kind: .screen, children: components.map { $0.instance() }),
                                           graph: Graph(nodes: nodes, connections: connections))
        document.components = components
        return DocumentStore(package: DocumentPackage(document: document))
    }

    private func edit(_ store: DocumentStore, _ operation: [String: Any]) throws -> (answer: [String: Any], isError: Bool) {
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [operation]])
        let answer = try #require(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any], "\(result.text)")
        return (answer, result.isError)
    }

    private func inputs(_ store: DocumentStore, _ node: PatchNode) -> [String: Value]? {
        store.fullDocument.graph.node(node.id)?.inputs
    }

    @Test func setsEveryCopyOfOneDefinitionInTheGraphAsOneUndoStep() throws {
        let definition = UUID(), other = UUID()
        let a = copy(definition: definition, local: [7], path: [1, 7])
        let b = copy(definition: definition, local: [7], path: [2, 7])
        let isolated = copy(definition: other, local: [7], path: [3, 7])
        let document = copy(definition: nil, local: [7], path: [7])
        let elsewhere = copy(definition: definition, local: [8], path: [1, 8])
        let inside = copy(definition: definition, local: [7], path: [4, 7])
        let card = ComponentDefinition(name: "Card", root: Layer(kind: .view), graph: Graph(nodes: [inside]))
        let store = makeStore([a, b, isolated, document, elsewhere], components: [card])
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let original = store.fullDocument

        undo.beginUndoGrouping()
        let (answer, isError) = try edit(store, ["op": "set_component_inputs", "patch": a.id.uuidString,
                                                 "inputs": ["step": 3, "Maximum": "10"]])
        undo.endUndoGrouping()
        #expect(!isError && answer["errors"] == nil, "\(answer)")
        let reported = try #require(answer["componentCopies"] as? [[String: Any]])
        #expect(reported.count == 1 && reported[0]["index"] as? Int == 0)
        #expect(reported[0]["patches"] as? [String] == [a.id.uuidString, b.id.uuidString])
        for changed in [a, b] {
            #expect(inputs(store, changed) == ["step": .number(3), "max": .number(10)])
        }
        for kept in [isolated, document, elsewhere] {
            #expect(inputs(store, kept) == ["step": .number(1)])
        }
        #expect(store.fullDocument.components == original.components)

        undo.undo()
        #expect(store.fullDocument == original)

        // An ordinary edit still changes the one patch it names.
        undo.beginUndoGrouping()
        let single = try edit(store, ["op": "set_inputs", "patch": a.id.uuidString, "inputs": ["step": 5]])
        undo.endUndoGrouping()
        #expect(!single.isError && single.answer["componentCopies"] == nil)
        #expect(inputs(store, a) == ["step": .number(5)])
        #expect(inputs(store, b) == ["step": .number(1)])
    }

    @Test func aViewSelectionBelongsToOneCopyEvenWhenBothStartEmpty() throws {
        let definition = UUID()
        for (kind, port) in [("origamiConvertPosition", "from"), ("origamiConvertPosition", "to"),
                             ("origamiLayerInfo", "layer"), ("origamiSnapshot", "layer"), ("origamiGesture", "layer"),
                             ("origamiHover", "layer"), ("origamiVideoInfo", "layer"), ("origamiQRDetection", "layer"),
                             ("scroll", "layer")] {
            let a = copy(kind, definition: definition, local: [7], path: [1, 7], inputs: [:])
            let b = copy(kind, definition: definition, local: [7], path: [2, 7], inputs: [:])
            let store = makeStore([a, b])
            let video = store.addView(.video, name: "Preview")
            let original = store.fullDocument
            let bulk = try edit(store, ["op": "set_component_inputs", "patch": a.id.uuidString,
                                        "inputs": [port: video.uuidString]])
            #expect(bulk.isError && store.fullDocument == original, "\(kind).\(port)")
            let one = try edit(store, ["op": "set_inputs", "patch": a.id.uuidString, "inputs": [port: "Preview"]])
            #expect(!one.isError, "\(one.answer)")
            #expect(inputs(store, a)?[port] == .text(video.uuidString))
            #expect(inputs(store, b)?[port] == nil)
        }
    }

    @Test func videoInfoResolvesBatchRefsAndRejectsNonVideoTargets() throws {
        let store = makeStore([])
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_view", "kind": "video", "ref": "clip"],
            ["op": "add_patch", "kind": "origamiVideoInfo", "inputs": ["layer": "clip"]],
        ]])
        #expect(!result.isError, "\(result.text)")
        let clip = try #require(store.fullDocument.screen.flattened.first { $0.kind == .video })
        let reader = try #require(store.fullDocument.graph.nodes.first { $0.kind == "origamiVideoInfo" })
        #expect(reader.inputs["layer"] == .text(clip.id.uuidString))
        for wrong in ["screen", "unresolved"] {
            let bad = try edit(store, ["op": "set_inputs", "patch": reader.id.uuidString, "inputs": ["layer": wrong]])
            #expect(bad.isError)
            #expect(inputs(store, reader)?["layer"] == .text(clip.id.uuidString))
        }
    }

    @Test func refusesAnyCopyThatDoesNotCorrespondAndChangesNothing() throws {
        let definition = UUID()
        typealias Case = (name: String, nodes: [PatchNode], connections: [Connection], operation: [String: Any])
        func setting(_ node: PatchNode, _ inputs: [String: Any] = ["step": 4]) -> [String: Any] {
            ["op": "set_component_inputs", "patch": node.id.uuidString, "inputs": inputs]
        }
        let a = copy(definition: definition, local: [7], path: [1, 7])
        var cases: [Case] = []

        let divergent = copy(definition: definition, local: [7], path: [2, 7], inputs: ["step": .number(2)])
        cases.append(("divergent values", [a, divergent], [], setting(a)))
        let unset = copy(definition: definition, local: [7], path: [2, 7], inputs: [:])
        cases.append(("override on one copy only", [a, unset], [], setting(a)))

        let cabled = copy(definition: definition, local: [7], path: [2, 7])
        let source = PatchNode(kind: "counter")
        let cable = Connection(from: PortRef(node: source.id, port: "value"), to: PortRef(node: cabled.id, port: "step"))
        cases.append(("cabled copy", [a, cabled, source], [cable], setting(a)))

        let number = copy("transition", definition: definition, local: [9], path: [1, 9], inputs: [:], valueType: .number)
        let color = copy("transition", definition: definition, local: [9], path: [2, 9], inputs: [:], valueType: .color)
        cases.append(("different types", [number, color], [], setting(number, ["progress": 0.5])))
        let toggle = copy("switch", definition: definition, local: [7], path: [2, 7], inputs: [:])
        cases.append(("different kind", [a, toggle], [], setting(a)))

        let b = copy(definition: definition, local: [7], path: [2, 7])
        cases.append(("missing input", [a, b], [], setting(a, ["nope": 1])))
        cases.append(("no inputs", [a, b], [], setting(a, [:])))
        cases.append(("one input named twice", [a, b], [], setting(a, ["step": 4, "Step": 4])))
        var reference = copy(definition: definition, local: [7], path: [2, 7])
        reference.origamiLayerInputs = ["step"]
        cases.append(("input that refers to its own copy", [a, reference], [], setting(a)))
        let twin = copy(definition: definition, local: [7], path: [1, 7])
        cases.append(("two copies from one place", [a, twin], [], setting(a)))

        let top = copy(definition: nil, local: [7], path: [7])
        cases.append(("document-level patch", [top, b], [], setting(top)))
        let root = copy(definition: definition, local: [], path: [1])
        cases.append(("definition root", [root, b], [], setting(root)))
        let plain = PatchNode(kind: "counter", name: "Step", inputs: ["step": .number(1)])
        cases.append(("not imported", [plain, b], [], setting(plain)))
        var both = setting(a)
        both["view"] = "screen"
        cases.append(("view and patch", [a, b], [], both))
        cases.append(("named by title", [a, b], [], setting(a).merging(["patch": "Step"]) { $1 }))

        for entry in cases {
            let store = makeStore(entry.nodes, connections: entry.connections)
            let original = store.fullDocument
            let revision = store.documentRevision
            let (answer, isError) = try edit(store, entry.operation)
            #expect(isError, "\(entry.name): \(answer)")
            #expect((answer["errors"] as? [Any])?.count == 1, "\(entry.name)")
            #expect(answer["componentCopies"] == nil, "\(entry.name)")
            #expect(store.fullDocument == original, "\(entry.name)")
            #expect(store.documentRevision == revision, "\(entry.name)")
        }
    }

    @Test func staysInTheGuardedScopeOfATransaction() throws {
        let definition = UUID()
        let outside = [copy(definition: definition, local: [7], path: [1, 7]), copy(definition: definition, local: [7], path: [2, 7])]
        let inside = [copy(definition: definition, local: [7], path: [3, 7]), copy(definition: definition, local: [7], path: [4, 7])]
        let card = ComponentDefinition(name: "Card", root: Layer(kind: .view), graph: Graph(nodes: inside))
        let store = makeStore(outside, components: [card])
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let toolbox = AssistantToolbox(store: store)
        let rootGuard = toolbox.scopeGuard
        store.showScope([card.id])
        let cardGuard = toolbox.scopeGuard
        let original = store.fullDocument
        let revision = store.documentRevision
        func transaction(_ token: String, _ patch: PatchNode) throws -> [String: Any] {
            try toolbox.editTransaction(["documentRevision": revision, "scopeGuard": token, "operations": [
                ["op": "set_component_inputs", "patch": patch.id.uuidString, "inputs": ["step": 6]],
            ]])
        }
        #expect(throws: AssistantToolbox.Problem.self) { try transaction(rootGuard, outside[0]) }
        // The root's copies are not in the component's graph.
        #expect(throws: AssistantToolbox.Problem.self) { try transaction(cardGuard, outside[0]) }
        #expect(store.fullDocument == original && store.documentRevision == revision && !undo.canUndo)

        undo.beginUndoGrouping()
        let answer = try transaction(cardGuard, inside[1])
        undo.endUndoGrouping()
        let reported = try #require(answer["componentCopies"] as? [[String: Any]])
        #expect(reported.first?["patches"] as? [String] == inside.map(\.id.uuidString))
        let graph = try #require(store.fullDocument.component(card.id)?.graph)
        #expect(inside.allSatisfy { graph.node($0.id)?.inputs == ["step": .number(6)] })
        #expect(outside.allSatisfy { store.fullDocument.graph.node($0.id)?.inputs == ["step": .number(1)] })
        undo.undo()
        #expect(store.fullDocument == original)
    }

    @Test func tellsApartLocalPathsBeyondTwoToThe53() throws {
        let definition = UUID()
        let big = UInt64(1) << 53
        let a = copy(definition: definition, local: [big + 1], path: [UInt64.max, big + 1])
        let b = copy(definition: definition, local: [big + 1], path: [UInt64.max - 1, big + 1])
        // The same as a's as a Double, and as a JSON number would read.
        let near = copy(definition: definition, local: [big], path: [UInt64.max, big])
        let store = makeStore([a, b, near])
        let (answer, isError) = try edit(store, ["op": "set_component_inputs", "patch": String(a.id.uuidString.prefix(8)),
                                                 "inputs": ["step": 2]])
        #expect(!isError, "\(answer)")
        #expect(inputs(store, a) == ["step": .number(2)] && inputs(store, b) == ["step": .number(2)])
        #expect(inputs(store, near) == ["step": .number(1)])
    }
}
