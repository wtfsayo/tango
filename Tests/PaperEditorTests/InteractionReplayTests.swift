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
        #expect(motion.first?["axis"] == nil)
    }

    @Test func dragPositionAndTranslationMeasureEachAxisAcrossAnEdit() throws {
        let card = Layer(name: "Card", kind: .view, properties: [.size: .size(Size2(width: 300, height: 300))])
        let screen = Layer(name: "Screen", kind: .screen, children: [card])
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(screen: screen)))
        let drag = try #require(store.addDrag(for: card.id))
        let node = drag.position.uuidString
        let input: [String: Any] = [
            "ports": [["node": node, "port": "position"], ["node": node, "port": "translation"]],
            "steps": [["do": "drag", "view": "Card", "by": ["x": 60, "y": -30], "seconds": 0.1]],
            "frames": 2,
        ]
        let trace = try InteractionReplay.run("motion_trace", input: input, store: store, other: nil)
        let samples = try #require(trace["samples"] as? [[String: Any]])
        let metrics = try #require(trace["motion"] as? [[String: Any]])
        #expect(metrics.compactMap { $0["axis"] as? String } == ["x", "y", "width", "height"])
        #expect(metrics.compactMap { $0["port"] as? String } == ["position", "position", "translation", "translation"])
        #expect(metrics.allSatisfy { $0["node"] as? String == node && $0["direction"] as? String == "output" })
        #expect(metrics.allSatisfy { $0["row"] == nil && $0["instance"] == nil })
        // Position holds on release. Translation returns to zero, so its whole excursion is overshoot.
        #expect(metrics.compactMap { $0["overshoot"] as? Double } == [0, 0, 60, 30])
        for (metric, speed) in zip(metrics, [600.0, -300, 600, -300]) {
            let velocity = try #require(metric["velocity"] as? [Double])
            let acceleration = try #require(metric["acceleration"] as? [Double])
            #expect(velocity.count == samples.count - 1)
            #expect(acceleration.count == samples.count - 2)
            #expect(velocity.contains { abs($0 - speed) < 1e-6 })
            #expect(acceleration.contains { abs($0) > 1 })
        }
        let times = metrics.compactMap { $0["settlingTime"] as? Double }
        try #require(times.count == 4)
        #expect(times[0] == times[1] && times[2] == times[3])
        #expect(abs(times[2] - times[0] - ViewerSnapshot.frameLength) < 1e-9)

        let other = DocumentStore(package: DocumentPackage(document: store.document))
        let edit = AssistantToolbox(store: other).call("edit_document", input: ["operations": [
            ["op": "set_inputs", "patch": node, "inputs": ["enabled": false]],
        ]])
        try #require(!edit.isError, "\(edit.text)")
        let comparison = try InteractionReplay.run("compare_motion", input: input, store: store, other: other)
        let first = try #require((comparison["first"] as? [String: Any])?["motion"] as? [[String: Any]])
        let second = try #require((comparison["second"] as? [String: Any])?["motion"] as? [[String: Any]])
        #expect(try JSONSerialization.data(withJSONObject: first, options: .sortedKeys) ==
                JSONSerialization.data(withJSONObject: metrics, options: .sortedKeys))
        #expect(second.compactMap { $0["axis"] as? String } == ["x", "y", "width", "height"])
        for metric in second {
            let velocity = try #require(metric["velocity"] as? [Double])
            #expect(velocity == Array(repeating: 0.0, count: samples.count - 1))
            #expect(metric["overshoot"] as? Double == 0)
        }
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

    /// Two Cards on the screen whose ids share the prefix `abcdef01`, each holding an instance
    /// of Badge ("Inner"); Badge has a touch patch on its root and a 100-row loop.
    private struct Nested {
        let store: DocumentStore
        let card: ComponentDefinition
        let first: Layer, second: Layer, inner: Layer
        let touch: UUID, loop: UUID
    }

    private func nestedFixture() -> Nested {
        let badgeRoot = Layer(name: "Badge", kind: .view, properties: [.size: .size(Size2(width: 150, height: 150))])
        let touch = PatchNode(kind: PatchKind.interaction, layerID: badgeRoot.id)
        let loop = PatchNode(kind: "loop", inputs: ["count": .number(100)])
        let badge = ComponentDefinition(name: "Badge", root: badgeRoot, graph: Graph(nodes: [touch, loop]))
        let inner = badge.instance(name: "Inner")
        let card = ComponentDefinition(name: "Card", root: Layer(
            name: "Card", kind: .view, properties: [.size: .size(Size2(width: 150, height: 150))], children: [inner]
        ))
        var first = card.instance(name: "First", at: Point2(x: 0, y: 0))
        first.id = UUID(uuidString: "ABCDEF01-0000-4000-8000-000000000001")!
        var second = card.instance(name: "Second", at: Point2(x: 200, y: 300))
        second.id = UUID(uuidString: "ABCDEF01-0000-4000-8000-000000000002")!
        var document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen, children: [first, second]))
        document.components = [badge, card]
        return Nested(store: DocumentStore(package: DocumentPackage(document: document)), card: card,
                      first: first, second: second, inner: inner, touch: touch.id, loop: loop.id)
    }

    private func firstValue(_ report: [String: Any]) -> Any? {
        (report["values"] as? [[String: Any]])?.first?["value"]
    }

    /// A patch nested in the second of two instances reads on its own, by full ids or prefixes,
    /// from the live Viewer without entering the component or advancing it.
    @Test func nestedInstanceWatchReadsOneUseOfAComponent() throws {
        let nested = nestedFixture()
        let store = nested.store
        let live = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = live
        live.tick(dt: 1.0 / 60)
        // Pressed: the badge inside the second card only.
        let badge = try #require(live.resolved.find(nested.second.id)?.children.first)
        let center = try #require(ViewerSnapshot.center(of: badge.id, in: live.resolved))
        live.send(.touchDown(center))
        live.tick(dt: 1.0 / 60)
        let frame = live.frameCount, time = live.time

        let inner = String(nested.inner.id.uuidString.prefix(8)).lowercased()
        let touch = String(nested.touch.uuidString.prefix(8))
        let result = try InteractionReplay.runtimeValues(input: ["ports": [
            ["instance": [nested.first.id.uuidString, inner], "node": touch, "port": "down"],
            ["instance": [nested.second.id.uuidString.lowercased(), nested.inner.id.uuidString], "node": touch, "port": "down"],
            ["node": touch, "port": "down", "instance": [nested.second.id.uuidString, inner], "row": 0],
        ]], store: store)
        let ports = try #require(result["ports"] as? [[String: Any]])
        #expect(ports.count == 3)
        #expect(firstValue(ports[0]) as? Bool == false)
        #expect(firstValue(ports[1]) as? Bool == true)
        #expect(firstValue(ports[2]) as? Bool == true)
        // The identity comes back in full ids, whatever prefixes and case were asked with.
        #expect(ports[1]["node"] as? String == nested.touch.uuidString)
        #expect(ports[1]["instance"] as? [String] == [nested.second.id.uuidString, nested.inner.id.uuidString])
        #expect(ports[1]["port"] as? String == "down" && ports[1]["direction"] as? String == "output")
        #expect(ports[1]["row"] == nil && ports[2]["row"] as? Int == 0)
        // Nothing entered, restarted or advanced.
        #expect(store.scope == nil)
        #expect(store.runtime === live && live.frameCount == frame && live.time == time)
    }

    /// One row of a loop that runs past 64 rows, live and in every frame of a replay, with the
    /// row in each report and motion row.
    @Test func singleLoopRowWatch() throws {
        let nested = nestedFixture()
        let store = nested.store
        let live = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = live
        live.tick(dt: 1.0 / 60)
        let watched: [String: Any] = [
            "instance": [nested.second.id.uuidString, nested.inner.id.uuidString],
            "node": nested.loop.uuidString, "port": "index", "row": 70,
        ]
        let current = try InteractionReplay.runtimeValues(input: ["ports": [watched]], store: store)
        let row = try #require((current["ports"] as? [[String: Any]])?.first)
        #expect((row["values"] as? [Any])?.count == 1)
        #expect(firstValue(row) as? Double == 70)
        #expect(row["row"] as? Int == 70)

        // Every row of it is more than a report takes, and row 100 is past the last.
        var all = watched
        all["row"] = nil
        #expect(throws: (any Error).self) { try InteractionReplay.runtimeValues(input: ["ports": [all]], store: store) }
        var past = watched
        past["row"] = 100
        #expect(throws: (any Error).self) { try InteractionReplay.runtimeValues(input: ["ports": [past]], store: store) }
        #expect(throws: (any Error).self) {
            try InteractionReplay.run("watch_values", input: ["ports": [past], "frames": 2], store: store, other: nil)
        }

        let replayed = try InteractionReplay.run("motion_trace", input: ["ports": [watched], "frames": 3], store: store, other: nil)
        let samples = try #require(replayed["samples"] as? [[String: Any]])
        #expect(samples.count == 3)
        for sample in samples {
            let report = try #require((sample["ports"] as? [[String: Any]])?.first)
            #expect(firstValue(report) as? Double == 70 && report["row"] as? Int == 70)
        }
        let motion = try #require((replayed["motion"] as? [[String: Any]])?.first)
        #expect(motion["row"] as? Int == 70)
        #expect(motion["instance"] as? [String] == [nested.second.id.uuidString, nested.inner.id.uuidString])
    }

    @Test func nestedPointLoopRequiresARepetitionOnlyForMotion() throws {
        var graph = Graph()
        let loop = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(3)]))
        let clock = graph.add(PatchNode(kind: "time"))
        let point = graph.add(PatchNode(kind: "makePoint"))
        graph.connect(from: PortRef(node: loop, port: "index"), to: PortRef(node: point, port: "x"))
        graph.connect(from: PortRef(node: clock, port: "time"), to: PortRef(node: point, port: "y"))
        let badge = ComponentDefinition(name: "Badge", root: Layer(name: "Badge", kind: .view), graph: graph)
        let inner = badge.instance()
        let card = ComponentDefinition(name: "Card", root: Layer(name: "Card", kind: .view, children: [inner]))
        let outer = card.instance()
        var document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen, children: [outer]))
        document.components = [badge, card]
        let store = DocumentStore(package: DocumentPackage(document: document))
        let path = [outer.id.uuidString, inner.id.uuidString]
        var port: [String: Any] = ["node": point.uuidString, "port": "point", "instance": path]
        let all: [String: Any] = ["ports": [port], "frames": 3]
        let watched = try InteractionReplay.run("watch_values", input: all, store: store, other: nil)
        let sample = try #require((watched["samples"] as? [[String: Any]])?.first)
        let report = try #require((sample["ports"] as? [[String: Any]])?.first)
        #expect((report["values"] as? [Any])?.count == 3)
        #expect((watched["motion"] as? [[String: Any]])?.isEmpty == true)
        let indices: [String: Any] = ["node": loop.uuidString, "port": "index", "instance": path]
        for watch in [port, indices] {
            for name in ["motion_trace", "compare_motion"] {
                do {
                    _ = try InteractionReplay.run(name, input: ["ports": [watch], "frames": 1], store: store, other: store)
                    Issue.record("Expected \(name) to ask for a loop row.")
                } catch let error as AssistantToolbox.Problem {
                    #expect(error.message.contains("3 rows") && error.message.contains("Set row"))
                }
            }
        }

        port["row"] = 2
        let trace = try InteractionReplay.run("motion_trace", input: ["ports": [port], "frames": 3], store: store, other: nil)
        let frame = try #require((trace["samples"] as? [[String: Any]])?.first)
        let selected = try #require((frame["ports"] as? [[String: Any]])?.first)
        #expect((firstValue(selected) as? [String: Any])?["x"] as? Double == 2)
        let metrics = try #require(trace["motion"] as? [[String: Any]])
        #expect(metrics.compactMap { $0["axis"] as? String } == ["x", "y"])
        for metric in metrics {
            #expect(metric["row"] as? Int == 2 && metric["instance"] as? [String] == path)
            #expect(metric["node"] as? String == point.uuidString && metric["port"] as? String == "point")
            let velocity = try #require(metric["velocity"] as? [Double])
            let expected = metric["axis"] as? String == "x" ? 0.0 : 1.0
            #expect(velocity.count == 2 && velocity.allSatisfy { abs($0 - expected) < 1e-9 })
        }
    }

    @Test func nestedWatchRejectsBadPathsIdsAndRows() throws {
        let nested = nestedFixture()
        let store = nested.store
        let live = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = live
        live.tick(dt: 1.0 / 60)
        let second = nested.second.id.uuidString, inner = nested.inner.id.uuidString
        let touch = nested.touch.uuidString
        let bad: [[String: Any]] = [
            ["instance": second, "node": touch, "port": "down"],                          // not an array
            ["instance": [String](), "node": touch, "port": "down"],                      // empty path
            ["instance": Array(repeating: second, count: 9), "node": touch, "port": "down"],
            ["instance": ["zzzzzzzz", inner], "node": touch, "port": "down"],             // malformed
            ["instance": ["abcdef0", inner], "node": touch, "port": "down"],              // too short
            ["instance": [42, inner] as [Any], "node": touch, "port": "down"],             // not a string
            ["instance": [UUID().uuidString, inner], "node": touch, "port": "down"],      // unknown
            ["instance": ["abcdef01", inner], "node": touch, "port": "down"],             // two cards share it
            ["instance": [store.document.screen.id.uuidString], "node": touch, "port": "down"], // not an instance
            ["instance": [inner], "node": touch, "port": "down"],                         // not at this level
            ["instance": [second, second], "node": touch, "port": "down"],                // not inside Card
            ["instance": [second], "node": touch, "port": "down"],                        // patch is Badge's, not Card's
            ["node": touch, "port": "down"],                                              // not at this level either
            ["instance": [second, inner], "node": "zzzzzzzz", "port": "down"],
            ["instance": [second, inner], "node": touch, "port": "missing"],
            ["instance": [second, inner], "node": touch, "port": "down", "row": -1],
            ["instance": [second, inner], "node": touch, "port": "down", "row": 1.5],
            ["instance": [second, inner], "node": touch, "port": "down", "row": true],
            ["instance": [second, inner], "node": touch, "port": "down", "row": "0"],
            ["instance": [second, inner], "node": touch, "port": "down", "row": 1],       // one row only
        ]
        for port in bad {
            #expect(throws: (any Error).self, "\(port)") { try InteractionReplay.runtimeValues(input: ["ports": [port]], store: store) }
        }
        #expect(throws: (any Error).self) {
            try InteractionReplay.run("watch_values", input: ["ports": [bad[7]], "frames": 1], store: store, other: nil)
        }
        #expect(store.scope == nil && store.runtime === live)
    }

    /// Inside a component being edited, a path starts at its own level and reads the stand-in
    /// the Viewer runs; bare watches there still read its own patches. A variation with the
    /// same document compares through the same path.
    @Test func nestedWatchStartsAtTheEditingLevelAndCompares() throws {
        let nested = nestedFixture()
        let store = nested.store
        let other = DocumentStore(package: DocumentPackage(document: store.document))
        let watched: [[String: Any]] = [[
            "instance": [nested.second.id.uuidString, nested.inner.id.uuidString],
            "node": nested.loop.uuidString, "port": "index", "row": 3,
        ]]
        let comparison = try InteractionReplay.run("compare_motion", input: ["ports": watched, "frames": 2], store: store, other: other)
        let a = try #require((comparison["first"] as? [String: Any])?["samples"] as? [[String: Any]])
        let b = try #require((comparison["second"] as? [String: Any])?["samples"] as? [[String: Any]])
        #expect(a.count == 2)
        #expect(try JSONSerialization.data(withJSONObject: a, options: .sortedKeys) == JSONSerialization.data(withJSONObject: b, options: .sortedKeys))

        store.enterComponent(nested.card.id)
        let live = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = live
        live.tick(dt: 1.0 / 60)
        let map = try #require(store.runtimeInspectionMap)
        let center = try #require(ViewerSnapshot.center(of: map(nested.inner.id), in: live.resolved))
        live.send(.touchDown(center))
        live.tick(dt: 1.0 / 60)
        let result = try InteractionReplay.runtimeValues(input: ["ports": [
            ["instance": [String(nested.inner.id.uuidString.prefix(8))], "node": nested.touch.uuidString, "port": "down"],
        ]], store: store)
        let report = try #require((result["ports"] as? [[String: Any]])?.first)
        #expect(firstValue(report) as? Bool == true)
        #expect(report["instance"] as? [String] == [nested.inner.id.uuidString])
        // The top level's instances are not at this level.
        #expect(throws: (any Error).self) {
            try InteractionReplay.runtimeValues(input: ["ports": watched], store: store)
        }
        #expect(store.scope == nested.card.id)
    }

    /// A bare watch reports as it always has: no instance or row in its identity.
    @Test func bareWatchIdentityIsUnchanged() throws {
        let (store, id) = fixture()
        let live = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = live
        live.tick(dt: 1.0 / 60)
        let result = try InteractionReplay.runtimeValues(input: ["ports": [["node": String(id.uuidString.prefix(8)), "port": "down"]]], store: store)
        let report = try #require((result["ports"] as? [[String: Any]])?.first)
        #expect(Set(report.keys) == ["node", "port", "direction", "values"])
        #expect(report["node"] as? String == id.uuidString)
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
