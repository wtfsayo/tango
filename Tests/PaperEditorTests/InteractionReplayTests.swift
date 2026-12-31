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
