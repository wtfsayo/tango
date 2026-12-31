import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@Suite struct InteractionReplayTests {
    private func fixture() -> (DocumentStore, UUID) {
        let button = Layer(name: "Button", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 0)), .size: .size(Size2(width: 300, height: 300)),
        ])
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [button]
        let touch = PatchNode(kind: PatchKind.interaction, layerID: button.id)
        let document = PaperModel.Document(screen: screen, graph: Graph(nodes: [touch]))
        return (DocumentStore(package: DocumentPackage(document: document)), touch.id)
    }

    @Test func recordingPreservesInputAndFrameDeltas() throws {
        let (store, id) = fixture()
        let live = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        live.tick(dt: 1.0 / 60)
        store.runtime = live
        _ = try InteractionReplay.run("record_interaction", input: ["action": "start"], store: store, other: nil)
        live.send(.touchDown(Point2(x: 100, y: 100)))
        live.tick(dt: 0.02)
        live.send(.touchUp(Point2(x: 100, y: 100)))
        live.tick(dt: 0.03)
        let stopped = try InteractionReplay.run("record_interaction", input: ["action": "stop"], store: store, other: nil)
        let recording = try #require(stopped["recording"] as? String)
        let result = try InteractionReplay.run("replay_interaction", input: ["recording": recording, "ports": [["node": String(id.uuidString.prefix(8)), "port": "down"]]], store: store, other: nil)
        let samples = try #require(result["samples"] as? [[String: Any]])
        #expect(samples.count == 2)
        #expect(samples[0]["dt"] as? Double == 0.02)
        #expect(samples[1]["dt"] as? Double == 0.03)
        let firstPorts = try #require(samples[0]["ports"] as? [[String: Any]])
        let rows = try #require(firstPorts[0]["values"] as? [[String: Any]])
        #expect(rows.first?["value"] as? Bool == true)
        let lastPorts = try #require(samples[1]["ports"] as? [[String: Any]])
        let lastRows = try #require(lastPorts[0]["values"] as? [[String: Any]])
        #expect(lastRows.first?["value"] as? Bool == false)
    }

    @Test func liveValuesAndScriptedComparison() throws {
        let (store, id) = fixture()
        let live = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = live
        live.tick(dt: 1.0 / 60)
        live.send(.touchDown(Point2(x: 100, y: 100)))
        live.tick(dt: 1.0 / 60)
        let ports: [[String: Any]] = [["node": id.uuidString, "port": "down"]]
        let result = try InteractionReplay.runtimeValues(input: ["ports": ports], store: store)
        let watched = try #require(result["ports"] as? [[String: Any]])
        let rows = try #require(watched[0]["values"] as? [[String: Any]])
        #expect(rows.first?["value"] as? Bool == true)
        let other = DocumentStore(package: DocumentPackage(document: store.runtimeDocument))
        let comparison = try InteractionReplay.run("compare_motion", input: ["ports": ports, "steps": [["do": "tap", "view": "Button"]], "frames": 2], store: store, other: other)
        let first = try #require(comparison["first"] as? [String: Any])
        let second = try #require(comparison["second"] as? [String: Any])
        let a = try #require(first["samples"] as? [[String: Any]])
        let b = try #require(second["samples"] as? [[String: Any]])
        #expect(a.count == b.count && a.count > 2)
        #expect(try JSONSerialization.data(withJSONObject: a, options: .sortedKeys) == JSONSerialization.data(withJSONObject: b, options: .sortedKeys))
    }

    @Test func motionTraceReportsChangingSpring() throws {
        var graph = Graph()
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("a")]))
        let spring = graph.add(PatchNode(kind: "spring", inputs: [
            "useReleaseVelocity": .bool(true), "releaseVelocity": .number(100),
        ]))
        graph.connect(from: PortRef(node: key, port: "down"), to: PortRef(node: spring, port: "hold"))
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(graph: graph)))
        let live = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        live.tick(dt: 0)
        store.runtime = live
        _ = try InteractionReplay.run("record_interaction", input: ["action": "start"], store: store, other: nil)
        live.send(.keyDown("a"))
        live.tick(dt: 0.01)
        live.send(.keyUp("a"))
        live.tick(dt: 0.01)
        let stop = try InteractionReplay.run("record_interaction", input: ["action": "stop"], store: store, other: nil)
        let id = try #require(stop["recording"] as? String)
        let result = try InteractionReplay.run("motion_trace", input: [
            "recording": id, "frames": 20, "ports": [["node": spring.uuidString, "port": "value"]],
        ], store: store, other: nil)
        let motion = try #require(result["motion"] as? [[String: Any]])
        let velocity = try #require(motion.first?["velocity"] as? [Double])
        #expect(velocity.contains { abs($0) > 1 })
        #expect(motion.first?["overshoot"] is Double)
    }

    /// Inside a component being edited, the Viewer runs a stand-in instance under other ids:
    /// live values, a fresh replay and the render tree still answer to get_document's ids.
    @Test func componentInspectionReadsLiveAndFreshValuesByEditorIDs() throws {
        let root = Layer(name: "Tile", kind: .view, properties: [.size: .size(Size2(width: 300, height: 300))])
        let touch = PatchNode(kind: PatchKind.interaction, layerID: root.id)
        let pan = PatchNode(kind: PatchKind.pan, layerID: root.id)
        let tile = ComponentDefinition(name: "Tile", root: root, graph: Graph(nodes: [touch, pan]))
        var document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen, children: [tile.instance()]))
        document.components = [tile]
        let store = DocumentStore(package: DocumentPackage(document: document))
        store.enterComponent(tile.id)
        #expect(store.document.graph.node(touch.id) != nil)
        let live = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = live
        live.tick(dt: 1.0 / 60)
        let map = try #require(store.runtimeInspectionMap)
        let center = try #require(ViewerSnapshot.center(of: map(root.id), in: live.resolved))
        live.send(.touchDown(center))
        live.tick(dt: 1.0 / 60)

        let ports: [[String: Any]] = [["node": String(touch.id.uuidString.prefix(8)), "port": "down"]]
        let current = try InteractionReplay.runtimeValues(input: ["ports": ports], store: store)
        let watched = try #require(current["ports"] as? [[String: Any]])
        let rows = try #require(watched.first?["values"] as? [[String: Any]])
        #expect(rows.first?["value"] as? Bool == true)

        let fresh = try InteractionReplay.run("watch_values", input: [
            "ports": ports, "steps": [["do": "down", "view": "Tile"]], "frames": 2,
        ], store: store, other: nil)
        let samples = try #require(fresh["samples"] as? [[String: Any]])
        let downs = samples.compactMap { sample -> Bool? in
            let ports = sample["ports"] as? [[String: Any]]
            let values = ports?.first?["values"] as? [[String: Any]]
            return values?.first?["value"] as? Bool
        }
        #expect(downs.count == samples.count && downs.last == true)

        let tree = try AgentServer.renderTree(store: store, input: [:])
        let views = try #require(tree["views"] as? [[String: Any]])
        #expect(views.contains { $0["id"] as? String == root.id.uuidString && $0["runningOnly"] == nil })
        // The stand-in's screen is not in get_document: it keeps its running id, and says so.
        #expect(views.first?["runningOnly"] as? [String] == ["id"])

        // A gesture is owned by the patch and view get_document names.
        let traced = try InteractionReplay.run("gesture_trace", input: [
            "steps": [["do": "drag", "view": "Tile", "by": ["x": 80, "y": 0], "seconds": 0.2]],
        ], store: store, other: nil)
        let gestures = try #require(traced["gestures"] as? [[String: Any]])
        let began = gestures.filter { $0["action"] as? String == "began" }
        #expect(began.compactMap { $0["owner"] as? String } == [touch.id.uuidString, pan.id.uuidString])
        #expect(began.allSatisfy { $0["layer"] as? String == root.id.uuidString && $0["runningOnly"] == nil })
        let frames = try #require(traced["tree"] as? [[String: Any]])
        #expect(frames.contains { $0["id"] as? String == AssistantToolbox.short(root.id) && $0["runningOnly"] == nil })

        // The tools a person's agent looks with find the view the same way.
        let toolbox = AssistantToolbox(store: store)
        let looked = toolbox.call("view_prototype", input: ["view": "Tile", "frames": true])
        #expect(!looked.isError, "\(looked.text)")
        #expect(looked.text.contains("tapped \"Tile\"") && looked.text.contains(AssistantToolbox.short(root.id)))
        let used = toolbox.call("interact_prototype", input: ["steps": [["do": "tap", "view": "Tile"]], "frames": true])
        #expect(!used.isError, "\(used.text)")
        #expect(!used.text.contains("could not find") && used.text.contains(AssistantToolbox.short(root.id)))
    }

    /// Outside a component, what runs inside an instance has no id in get_document: it keeps
    /// its running id, listed in `runningOnly`, never another view's.
    @Test func viewsInsideAnInstanceAreMarkedRunningOnly() throws {
        let label = Layer(name: "Label", kind: .view, properties: [.size: .size(Size2(width: 100, height: 40))])
        let root = Layer(name: "Badge", kind: .view, properties: [.size: .size(Size2(width: 200, height: 200))], children: [label])
        let badge = ComponentDefinition(name: "Badge", root: root)
        let instance = badge.instance()
        var document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen, children: [instance]))
        document.components = [badge]
        let store = DocumentStore(package: DocumentPackage(document: document))
        let live = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = live
        live.tick(dt: 1.0 / 60)
        let tree = try AgentServer.renderTree(store: store, input: [:])
        let views = try #require(tree["views"] as? [[String: Any]])
        let placed = try #require(views.first { $0["id"] as? String == instance.id.uuidString })
        #expect(placed["runningOnly"] == nil)
        let inner = try #require(views.first { $0["name"] as? String == "Label" })
        #expect(inner["runningOnly"] as? [String] == ["id"])
        #expect(inner["id"] as? String != label.id.uuidString)
    }

    @Test func limitsAndGestureOnlyTrace() throws {
        let (store, _) = fixture()
        #expect(throws: (any Error).self) {
            try InteractionReplay.run("watch_values", input: ["frames": 3601], store: store, other: nil)
        }
        #expect(throws: (any Error).self) {
            try InteractionReplay.run("watch_values", input: ["ports": [["node": "missing!", "port": "down"]]], store: store, other: nil)
        }
        let result = try InteractionReplay.run("gesture_trace", input: ["steps": [["do": "tap", "view": "Button"]]], store: store, other: nil)
        let samples = try #require(result["samples"] as? [[String: Any]])
        #expect(!samples.isEmpty)
        #expect(result["gestures"] is [[String: Any]])
    }
}
