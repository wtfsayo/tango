import AppKit
import Testing
import PaperEngine
import PaperGallery
import PaperFixtures
import PaperModel
@testable import PaperEditor

@Suite struct AgentServerTests {
    @Test func sceneShotsAndInspectionThroughMCP() throws {
        let store = DocumentStore()
        let server = server(("Studio", store))
        let stage: [String: Any] = ["op":"add_view","kind":"scene","name":"Stage","lighting":"studio","frame":"Rig",
            "objects":[["shape":"group","name":"Rig","x":4,"rotationY":35],
                       ["shape":"roundedBox","name":"Case","parent":"Rig","x":2,"scaleX":3]] as [[String: Any]]]
        let shots: [[String: Any]] = [[:], ["yaw":85]]
        let preview: [String: Any] = ["scene":"Stage","shots":shots]
        let edit = try call(server, "edit_document", ["operations":[stage],"preview":preview])
        #expect(!edit.isError && edit.images == 2)
        let original = store.document
        let scene = try #require(original.screen.children.first?.scene)
        #expect(scene.number("cameraTargetX") > 5)
        let detail = try call(server, "get_document", ["scene":"Stage","object":"Case"])
        #expect(detail.text.contains("pivot") && !detail.text.contains("patches"))
        let object = try #require(JSONSerialization.jsonObject(with: Data(detail.text.utf8)) as? [String: Any])
        let token = try #require(object["scopeGuard"] as? String)
        let revision = try #require(object["documentRevision"] as? Int)
        let guarded = try call(server, "edit_transaction", [
            "scopeGuard": token, "documentRevision": revision, "operations": [["op": "restart_prototype"]],
        ])
        #expect(!guarded.isError, "\(guarded.text)")
        #expect(try call(server, "view_prototype", preview).images == 2)
        #expect(try call(server, "view_prototype", ["scene":"Stage","shots":[["seconds":1e300]]]).isError)
        #expect(store.document == original)
    }

    private func ask(_ server: AgentServer, _ method: String, _ params: [String: Any] = [:], id: Any? = 1) throws -> [String: Any] {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { message["id"] = id }
        let answer = try #require(server.handle(try JSONSerialization.data(withJSONObject: message)))
        return try #require(try JSONSerialization.jsonObject(with: answer) as? [String: Any])
    }

    /// The text and images a tool call came back with.
    func call(_ server: AgentServer, _ name: String, _ arguments: [String: Any] = [:]) throws -> (text: String, images: Int, isError: Bool) {
        let answer = try ask(server, "tools/call", ["name": name, "arguments": arguments])
        let result = try #require(answer["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        return (
            content.first { $0["type"] as? String == "text" }?["text"] as? String ?? "",
            content.count { $0["type"] as? String == "image" },
            result["isError"] as? Bool ?? false
        )
    }

    func server(_ stores: (String, DocumentStore)...) -> AgentServer {
        let documents = OpenDocuments()
        for (name, store) in stores { documents.open(store, name: name) }
        return AgentServer(documents: documents)
    }

    func report(_ server: AgentServer, _ name: String, _ arguments: [String: Any] = [:]) throws -> [String: Any] {
        let reply = try call(server, name, arguments)
        try #require(!reply.isError, "\(name): \(reply.text)")
        return try #require(JSONSerialization.jsonObject(with: Data(reply.text.utf8)) as? [String: Any])
    }

    // OpenDocuments keeps weak references, as the editor window normally owns the store.
    struct Authored {
        let store: DocumentStore
        let server: AgentServer
    }

    func authored(_ operations: [[String: Any]]) throws -> Authored {
        let store = DocumentStore()
        let mcp = server(("Blank", store))
        let blank = try report(mcp, "get_document")
        _ = try report(mcp, "edit_transaction", [
            "documentRevision": try #require(blank["documentRevision"]), "scopeGuard": try #require(blank["scopeGuard"]),
            "operations": operations,
        ])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tango")
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.package.write(to: folder)
        let reopened = try DocumentStore(package: DocumentPackage(contentsOf: folder))
        #expect(reopened.fullDocument == store.fullDocument)
        return Authored(store: reopened, server: server(("Reopened", reopened)))
    }

    func readings(_ fixture: Authored, patch: String, port: String, steps: [[String: Any]], frames: Int = 0) throws -> [Any] {
        defer { withExtendedLifetime(fixture.store) {} }
        let document = try report(fixture.server, "get_document")
        let patches = try #require(document["patches"] as? [[String: Any]])
        let id = try #require(patches.first { $0["title"] as? String == patch }?["id"] as? String, "\(patch)")
        let trace = try report(fixture.server, "watch_values", [
            "steps": steps, "frames": frames, "ports": [["node": id, "port": port]],
        ])
        let samples = try #require(trace["samples"] as? [[String: Any]])
        return try samples.map { sample in
            let report = try #require((sample["ports"] as? [[String: Any]])?.first)
            return try #require((report["values"] as? [[String: Any]])?.first?["value"])
        }
    }

    @Test func origamiListenersStayOnTheirOwnViewAfterReopening() throws {
        let mcp = try authored([
            ["op": "add_view", "kind": "view", "name": "Card", "ref": "card",
             "properties": ["x": 20, "y": 20, "width": 100, "height": 100]],
            ["op": "add_view", "kind": "view", "name": "Other", "ref": "other",
             "properties": ["x": 20, "y": 240, "width": 100, "height": 100]],
            ["op": "add_patch", "kind": "origamiGesture", "view": "card", "name": "Local"],
            ["op": "add_patch", "kind": "origamiGesture", "name": "Anywhere"],
            ["op": "add_patch", "kind": "origamiHover", "view": "card", "name": "Pointer"],
        ])
        for target in ["Card", "Other"] {
            let press = [["do": "down", "view": target]]
            let hover = [["do": "hover", "view": target]]
            let down = try readings(mcp, patch: "Local", port: "down", steps: press)
            let anywhere = try readings(mcp, patch: "Anywhere", port: "down", steps: press)
            let over = try readings(mcp, patch: "Pointer", port: "hovering", steps: hover, frames: 1)
            #expect(down.last as? Bool == (target == "Card"))
            #expect(anywhere.last as? Bool == true)
            #expect(over.last as? Bool == (target == "Card"))
        }
        let steps: [[String: Any]] = [
            ["do": "down", "view": "Card"], ["do": "down", "view": "Card", "finger": 2],
            ["do": "up"], ["do": "wait", "seconds": 0.05], ["do": "up", "finger": 2],
        ]
        let trace = try report(mcp.server, "gesture_trace", ["steps": steps])
        let events = try #require(trace["gestures"] as? [[String: Any]])
        let local = events.filter { $0["observer"] != nil && $0["layer"] != nil }
        let global = events.filter { $0["observer"] != nil && $0["layer"] == nil }
        #expect(local.compactMap { $0["action"] as? String } == ["following", "stoppedFollowing", "following", "stoppedFollowing"])
        let contacts = local.compactMap { $0["contact"] as? Int }
        #expect(contacts == global.compactMap { $0["contact"] as? Int })
        #expect(Set(contacts).count == 2)
        #expect(local.allSatisfy { $0["owner"] == nil && $0["row"] as? Int == 0 })
        let before = mcp.store.fullDocument
        for kind in ["origamiGesture", "origamiHover"] {
            let conflict: [String: Any] = ["op": "add_patch", "kind": kind, "view": "Card", "inputs": ["Layer": "Other"]]
            let result = try call(mcp.server, "edit_transaction", [
                "documentRevision": mcp.store.documentRevision, "operations": [conflict],
            ])
            #expect(result.isError)
            #expect(mcp.store.fullDocument == before)
        }
    }

    @Test func desktopChordAndButtonReleaseRemainIndependent() throws {
        let mcp = try authored([
            ["op": "add_patch", "kind": "origamiMouse", "name": "Buttons"],
            ["op": "add_patch", "kind": "origamiKeyboard", "name": "Shortcut", "ref": "key"],
            ["op": "set_inputs", "patch": "key", "inputs": ["key": "A"]],
        ])
        let steps: [[String: Any]] = [
            ["do": "keyDown", "key": "A"],
            ["do": "mouseButtons", "buttons": ["right"], "at": ["x": 80, "y": 75]],
            ["do": "keyUp", "key": "A"],
            ["do": "mouseButtons", "buttons": [String](), "at": ["x": 80, "y": 75]],
        ]
        let keyboard = try readings(mcp, patch: "Shortcut", port: "down", steps: steps)
        let mouse = try readings(mcp, patch: "Buttons", port: "right", steps: steps)
        #expect((keyboard as? [Bool])?.prefix(4) == [true, true, false, false])
        #expect((mouse as? [Bool])?.prefix(4) == [false, true, true, false])
        #expect(keyboard.last as? Bool == false && mouse.last as? Bool == false)
    }

    @Test func buildRetargetCompareApplyAndReopenPressureDrivenCard() throws {
        let store = DocumentStore()
        let mcp = server(("Card", store))
        let blank = try report(mcp, "get_document")
        let build: [[String: Any]] = [
            ["op": "add_view", "kind": "view", "name": "Pad", "ref": "pad",
             "properties": ["x": 30, "y": 40, "width": 100, "height": 100]],
            ["op": "add_view", "kind": "view", "name": "Card", "ref": "card",
             "properties": ["x": 30, "y": 240, "width": 100, "height": 100]],
            ["op": "add_patch", "kind": "interaction", "behavior": "origami", "ref": "touch", "view": "card"],
            ["op": "add_patch", "kind": "multiply", "ref": "gain", "inputs": ["b": 10]],
            ["op": "connect", "from": "touch", "output": "force", "to": "gain", "input": "a"],
            ["op": "connect", "from": "gain", "output": "result", "to": "card", "input": "x"],
            ["op": "retarget_gesture", "patch": "touch", "view": "pad"],
        ]
        _ = try report(mcp, "edit_transaction", [
            "documentRevision": try #require(blank["documentRevision"]), "scopeGuard": try #require(blank["scopeGuard"]),
            "operations": build,
        ])
        let graph = try report(mcp, "get_document")
        let patches = try #require(graph["patches"] as? [[String: Any]])
        let touch = try #require(patches.first { $0["behavior"] as? String == "origami" })
        #expect((touch["out"] as? [String])?.contains { $0.hasPrefix("force ") } == true)
        let gain = try #require(patches.first { $0["kind"] as? String == "multiply" }?["id"] as? String)
        let before = store.fullDocument
        let variant = try report(mcp, "create_variation", ["title": "Firmer"])
        let id = try #require(variant["variation"] as? String)
        let edit: [[String: Any]] = [["op": "set_inputs", "patch": gain, "inputs": ["b": 25]]]
        let updated = try report(mcp, "edit_document", ["variation": id, "operations": edit])
        #expect(updated["errors"] == nil)
        let steps: [[String: Any]] = [["do": "down", "view": "Pad"], ["do": "force", "value": 2], ["do": "cancel"]]
        let ports = [["node": gain, "port": "result"]]
        let comparison = try report(mcp, "compare_motion", ["steps": steps, "ports": ports, "other": id])
        func peak(_ trace: [String: Any]) throws -> Double {
            let samples = try #require(trace["samples"] as? [[String: Any]])
            let readings = try samples.map { sample -> Double in
                let port = try #require((sample["ports"] as? [[String: Any]])?.first)
                return try #require((port["values"] as? [[String: Any]])?.first?["value"] as? Double)
            }
            #expect(readings.last == 0)
            return try #require(readings.max())
        }
        #expect(try peak(#require(comparison["first"] as? [String: Any])) == 20)
        #expect(try peak(#require(comparison["second"] as? [String: Any])) == 50)
        #expect(store.fullDocument == before)
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        let applied = try call(mcp, "apply_variation", ["variation": id])
        undo.endUndoGrouping()
        try #require(!applied.isError)
        let after = store.fullDocument
        #expect(after.graph.connections == before.graph.connections)
        #expect(after != before)
        #expect(try !call(mcp, "undo").isError)
        #expect(store.fullDocument == before)
        #expect(try !call(mcp, "redo").isError)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tango")
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.package.write(to: folder)
        let reopened = try DocumentStore(package: DocumentPackage(contentsOf: folder))
        #expect(reopened.fullDocument == after)
        let replay = try report(server(("Reopened", reopened)), "watch_values", ["steps": steps, "ports": ports])
        #expect(try peak(replay) == 50)
    }

    @Test func repairImportedGestureWithoutOverwritingAWiredLayer() throws {
        let store = try DocumentStore(package: OrigamiImport.load(OrigamiGestureImportTests.graph()).package)
        let mcp = server(("Imported", store))
        let original = store.document
        let read = try report(mcp, "get_document")
        let repair = ["op": "retarget_gesture", "patch": "Missing", "view": "Card"]
        let wired = ["op": "retarget_gesture", "patch": "Received", "view": "Card"]
        let revision = try #require(read["documentRevision"] as? Int)
        let denied = try call(mcp, "edit_transaction", ["documentRevision": revision, "operations": [repair, wired]])
        #expect(denied.isError && denied.text.contains("cable"))
        #expect(store.document == original)
        _ = try report(mcp, "edit_transaction", ["documentRevision": revision, "operations": [repair]])
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        let gesture = try #require(reopened.graph.nodes.first { $0.name == "Missing" })
        #expect(gesture.layerID == reopened.screen.flattened.first { $0.name == "Card" }?.id)
        #expect(gesture.inputs["layer"] == nil)
        #expect(reopened.graph.connections == original.graph.connections)
    }

    @Test func aimAtRepeatedViewsAndCancelTheOwningPan() throws {
        let store = DocumentStore()
        let mcp = server(("Tiles", store))
        let operations: [[String: Any]] = [
            ["op": "add_view", "name": "Tile", "kind": "view", "ref": "tile",
             "properties": ["y": 100, "width": 60, "height": 60]],
            ["op": "add_patch", "kind": "loop", "ref": "copies", "inputs": ["count": 3]],
            ["op": "add_patch", "kind": "multiply", "ref": "gap", "inputs": ["b": 100]],
            ["op": "connect", "from": "copies", "output": "index", "to": "gap", "input": "a"],
            ["op": "connect", "from": "gap", "output": "result", "to": "tile", "input": "x"],
            ["op": "add_patch", "kind": "pan", "view": "tile"],
        ]
        _ = try report(mcp, "edit_transaction", ["documentRevision": store.documentRevision, "operations": operations])
        let pan = try #require(store.document.graph.nodes.first { $0.kind == "pan" })
        let steps: [[String: Any]] = [
            ["do": "down", "view": "Tile", "row": 2, "finger": 3],
            ["do": "move", "view": "Tile", "row": 1, "finger": 3, "seconds": 0.1],
            ["do": "cancel", "finger": 3],
        ]
        let trace = try report(mcp, "gesture_trace", ["steps": steps])
        let events = try #require(trace["gestures"] as? [[String: Any]])
        let owned = events.filter { $0["owner"] as? String == pan.id.uuidString && $0["instance"] as? Int == 2 }
        #expect(owned.compactMap { $0["action"] as? String } == ["began", "cancelled"])
        let boxes = try #require(trace["tree"] as? [[String: Any]])
        #expect(boxes.compactMap { $0["row"] as? Int } == [0, 1, 2])
        let drag: [String: Any] = ["do": "drag", "from_view": "Tile", "row": 1, "to_view": "Tile", "to_row": 2, "seconds": 0.2]
        let watch: [String: Any] = ["node": pan.id.uuidString, "port": "translation", "row": 1]
        let motion = try report(mcp, "motion_trace", ["steps": [drag], "ports": [watch]])
        let axes = try #require(motion["motion"] as? [[String: Any]])
        let x = try #require(axes.first { $0["axis"] as? String == "x" })
        #expect((x["velocity"] as? [Double])?.contains { $0 > 0 } == true)
        #expect(try call(mcp, "view_prototype", ["view": "Tile", "row": 1]).images == 1)
        for step: [String: Any] in [
            ["do": "tap", "view": "Tile", "row": 3], ["do": "tap", "view": "Tile", "row": true],
            ["do": "tap", "at": ["x": 30, "y": 130], "row": 0], ["do": "cancel"],
            ["do": "hover", "view": "Tile", "to_row": 2],
        ] {
            #expect(try call(mcp, "gesture_trace", ["steps": [step]]).isError)
        }
    }

    @Test func firstTouchLiftsOnlyTheSelectedCopyAfterReopening() throws {
        let fixture = try authored([
            ["op": "add_view", "name": "Tile", "kind": "view", "ref": "tile",
             "properties": ["y": 140, "width": 84, "height": 84]],
            ["op": "add_patch", "kind": "loop", "ref": "copies", "inputs": ["count": 3]],
            ["op": "add_patch", "kind": "multiply", "ref": "gap", "inputs": ["b": 110]],
            ["op": "connect", "from": "copies", "output": "index", "to": "gap", "input": "a"],
            ["op": "connect", "from": "gap", "output": "result", "to": "tile", "input": "x"],
            ["op": "add_patch", "kind": "origamiGesture", "view": "tile", "ref": "press"],
            ["op": "add_patch", "kind": "if", "type": "number", "ref": "lift", "inputs": ["then": 100, "else": 140]],
            ["op": "connect", "from": "press", "output": "down", "to": "lift", "input": "condition"],
            ["op": "connect", "from": "lift", "output": "value", "to": "tile", "input": "y"],
        ])
        defer { withExtendedLifetime(fixture.store) {} }
        let press: [String: Any] = ["do": "down", "view": "Tile", "row": 1]
        let trace = try report(fixture.server, "gesture_trace", ["steps": [press], "frames": 2])
        let events = try #require(trace["gestures"] as? [[String: Any]])
        let event = try #require(events.first)
        #expect(event["action"] as? String == "following")
        #expect(event["frame"] as? Int == 0 && event["instance"] as? Int == 1 && event["row"] as? Int == 1)
        let tree = try #require(trace["tree"] as? [[String: Any]])
        #expect(tree.compactMap { $0["y"] as? Int } == [140, 100, 140])
    }

    @Test func tracesStartOnTheSameDetailScreenAfterAVariationRenamesIt() throws {
        let fixture = try authored([
            ["op": "add_view", "kind": "screen", "name": "Feed"],
            ["op": "add_view", "kind": "screen", "name": "Detail", "ref": "detail"],
            ["op": "add_view", "kind": "view", "parent": "detail", "name": "Handle", "ref": "handle",
             "properties": ["x": 20, "y": 120, "width": 80, "height": 80]],
            ["op": "add_patch", "kind": "pan", "view": "handle"],
        ])
        defer { withExtendedLifetime(fixture.store) {} }
        let mcp = fixture.server
        let graph = try report(mcp, "get_document")
        let patches = try #require(graph["patches"] as? [[String: Any]])
        let pan = try #require(patches.first { $0["kind"] as? String == "pan" }?["id"] as? String)
        let steps: [[String: Any]] = [["do": "drag", "view": "Handle", "by": ["x": 80, "y": 0], "seconds": 0.2]]
        #expect(try call(mcp, "gesture_trace", ["steps": steps]).isError)
        #expect(try call(mcp, "gesture_trace", ["steps": steps, "screen": "Handle"]).isError)
        let variant = try report(mcp, "create_variation", ["title": "Renamed"])
        let id = try #require(variant["variation"] as? String)
        let rename = ["op": "rename_view", "view": "Detail", "name": "Product"]
        let edited = try report(mcp, "edit_document", ["variation": id, "operations": [rename]])
        try #require(edited["errors"] == nil)
        let args: [String: Any] = ["screen": "Detail", "steps": steps, "other": id,
                                   "ports": [["node": pan, "port": "translation"]]]
        let comparison = try report(mcp, "compare_motion", args)
        for side in ["first", "second"] {
            let report = try #require(comparison[side] as? [String: Any])
            let axes = try #require(report["motion"] as? [[String: Any]])
            let x = try #require(axes.first { $0["axis"] as? String == "x" })
            #expect((x["velocity"] as? [Double])?.contains { $0 > 0 } == true)
        }
        let deleted = try report(mcp, "edit_document", ["variation": id, "operations": [["op": "delete_view", "view": "Product"]]])
        try #require(deleted["errors"] == nil)
        let missing = try call(mcp, "compare_motion", args)
        #expect(missing.isError && missing.text.contains("screen"))
    }

    @Test func simulatedInputsFollowTheSameClockInBothVariations() throws {
        let fixture = try authored([
            ["op": "add_patch", "kind": "gameController", "inputs": ["enabled": true]],
        ])
        defer { withExtendedLifetime(fixture.store) {} }
        let mcp = fixture.server
        let graph = try report(mcp, "get_document")
        let patches = try #require(graph["patches"] as? [[String: Any]])
        let pad = try #require(patches.first { $0["kind"] as? String == "gameController" }?["id"] as? String)
        let ports = [["node": pad, "port": "leftX"]]
        let variant = try report(mcp, "create_variation", ["title": "Other"])
        let stimulus: [String: Any] = ["frame": 1, "controller": ["leftX": 0.75]]
        let both = try report(mcp, "compare_motion", ["ports": ports, "frames": 3, "stimuli": [stimulus],
                                                      "other": try #require(variant["variation"])])
        for key in ["first", "second"] {
            let result = try #require(both[key] as? [String: Any])
            let metric = try #require((result["motion"] as? [[String: Any]])?.first)
            #expect((metric["velocity"] as? [Double]) == [45, 0])
        }
        for invalid: [String: Any] in [stimulus, ["frame": false, "device": ["orientation": 0]],
                                       ["frame": 0, "device": [:], "controller": [:]], ["frame": 0, "unknown": [:]]] {
            #expect(try call(mcp, "watch_values", ["ports": ports, "frames": 1, "stimuli": [invalid]]).isError)
        }
    }

    @Test func sceneEditorAndMCPReadAndWriteTheSameObject() throws {
        let store = DocumentStore()
        let view = store.addView(.scene, name: "Stage")
        let ball = try #require(store.addSceneObject(.sphere, named: "Ball", to: view))
        let server = server(("Studio", store))
        let operations: [[String: Any]] = [
            ["op": "set_scene", "view": "Stage", "inputs": ["cameraDistance": 4], "objects": [
                ["name": "Rig", "shape": "group"],
                ["name": "Gold", "shape": "material", "metalness": 0.95],
                ["id": ball, "name": "Orb", "parent": "Rig", "material": "Gold", "x": 0.3, "visible": false],
            ]],
            ["op": "add_patch", "kind": "drag3D", "view": "Stage", "ref": "drag", "inputs": ["target": ball]],
            ["op": "connect", "from": "drag", "output": "y", "to": "Stage", "input": "Orb Y"],
        ]
        let result = try call(server, "edit_document", ["operations": operations])
        #expect(!result.isError, "\(result.text)")
        let scene = try #require(store.document.layer(view)?.scene)
        let orb = try #require(scene.applyingMaterials().object(ball))
        #expect(scene.number("cameraDistance") == 4)
        #expect(orb.name == "Orb" && orb.number("x") == 0.3 && !orb.value("visible").boolValue)
        #expect(orb.number("metalness") == 0.95)
        #expect(orb.parentID == scene.object(named: "Rig")?.id)
        #expect(store.document.graph.connections.contains { $0.to.port == SceneUse.portID(object: ball, "y") })
        store.renameSceneObject(ball, to: "Studio Orb", in: view)
        let read = try call(server, "get_document")
        #expect(read.text.contains("Studio Orb") && read.text.contains(ball))
    }

    @Test func aClientCanShakeHandsAndListTheTools() throws {
        let server = server()
        let hello = try ask(server, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:]], id: "a")
        #expect(hello["id"] as? String == "a")
        let result = try #require(hello["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-06-18")
        #expect((result["capabilities"] as? [String: Any])?["tools"] != nil)
        #expect((result["instructions"] as? String)?.contains("get_reference") == true)

        // A version we do not know is answered with one we do.
        let future = try ask(server, "initialize", ["protocolVersion": "2099-01-01"])
        #expect((future["result"] as? [String: Any])?["protocolVersion"] as? String == AgentServer.protocolVersions[0])

        let list = try ask(server, "tools/list")
        let tools = try #require((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == [
            "get_reference", "list_documents", "new_document", "open_document", "save_copy", "get_document", "edit_document",
            "view_prototype", "interact_prototype",
            "profile_scene", "capture_debug_view", "inspect_material", "compare_render_quality",
            "create_variation", "apply_variation", "clear_variations",
            "set_window", "set_paused", "undo", "redo",
            "mark_baseline", "get_changes", "compare_prototype",
            "edit_transaction", "changes_since", "search_document", "asset_usage",
            "runtime_values", "render_tree", "runtime_diagnostics", "logs", "record_interaction",
            "replay_interaction", "watch_values", "gesture_trace", "motion_trace", "compare_motion",
        ])
        for tool in tools { #expect((tool["inputSchema"] as? [String: Any])?["type"] as? String == "object") }
        // The revision-checked path is what the server tells a client to use.
        let instructions = try #require(result["instructions"] as? String)
        #expect(instructions.contains("edit_transaction") && instructions.contains("documentRevision") && instructions.contains("changes_since"))
        let readOnly = Dictionary(uniqueKeysWithValues: tools.compactMap { tool -> (String, Bool)? in
            guard let name = tool["name"] as? String else { return nil }
            return (name, (tool["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool ?? false)
        })
        #expect(readOnly["runtime_diagnostics"] == true && readOnly["edit_transaction"] == false)
        let pause = try #require(tools.first { $0["name"] as? String == "set_paused" })
        let schema = try #require(pause["inputSchema"] as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: [String: Any]])
        #expect(readOnly["set_paused"] == false)
        #expect(schema["required"] as? [String] == ["document", "paused"])
        #expect(properties["paused"]?["type"] as? String == "boolean")
        #expect(readOnly["search_document"] == true && readOnly["asset_usage"] == true)
    }

    /// An actual window gives the Viewer its display link, without bringing a window
    /// on screen, asking for device access or waiting for the run loop in a test.
    private func withLiveViewer(_ body: (DocumentStore, ViewerView, NSWindow, AgentServer, String) throws -> Void) throws {
        let store = DocumentStore()
        let server = server(("Live", store))
        let id = try #require(server.documents.front?.entry.id)
        let viewer = ViewerView(store: store, sendsRequests: false, usesMicrophone: false)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = viewer
        defer {
            window.contentView = nil
            viewer.stop()
        }
        try body(store, viewer, window, server, id)
    }

    @Test func setPausedHoldsTheLiveFrameAndResumesWithoutCatchingUp() throws {
        try withLiveViewer { store, viewer, _, server, id in
            let revision = store.documentRevision
            let interval = 1.0 / 60
            viewer.displayFrame(at: 1, duration: interval)
            let frame = viewer.runtime.frameCount
            let time = viewer.runtime.time
            @MainActor func state(_ paused: Bool) throws -> [String: Any] {
                let reply = try call(server, "set_paused", ["document": id, "paused": paused])
                #expect(!reply.isError, "\(reply.text)")
                return try #require(JSONSerialization.jsonObject(with: Data(reply.text.utf8)) as? [String: Any])
            }
            @MainActor func diagnostics() throws -> [String: Any] {
                let reply = try call(server, "runtime_diagnostics", ["document": id])
                let report = try #require(JSONSerialization.jsonObject(with: Data(reply.text.utf8)) as? [String: Any])
                return try #require(report["viewer"] as? [String: Any])
            }
            for _ in 0..<2 {
                let result = try state(true)
                #expect(result["document"] as? String == id)
                #expect(result["paused"] as? Bool == true && result["pausedBy"] as? String == "agent")
            }
            let paused = try diagnostics()
            #expect(paused["paused"] as? Bool == true && paused["pausedBy"] as? String == "agent")
            #expect(paused["playing"] as? Int == 0 && !viewer.inspectionFrozen)
            viewer.update(document: store.runtimeDocument, restartToken: store.restartToken)
            viewer.host.onWake?()
            viewer.displayFrame(at: 10, duration: interval)
            viewer.advance(by: 1)
            viewer.resolveNow()
            viewer.replay([.tap(.zero)])
            #expect(!viewer.isPlaying && !viewer.hasDisplayLink)
            #expect(viewer.runtime.frameCount == frame && viewer.runtime.time == time)
            #expect(try !call(server, "render_tree", ["document": id]).isError)
            #expect(try call(server, "record_interaction", ["document": id, "action": "start"]).isError)
            for _ in 0..<2 {
                let result = try state(false)
                #expect(result["paused"] as? Bool == false && result["pausedBy"] == nil)
            }
            let running = try diagnostics()
            #expect(running["paused"] as? Bool == false && running["pausedBy"] == nil)
            #expect(running["playing"] as? Int == 1 && viewer.hasDisplayLink)
            viewer.displayFrame(at: 61, duration: interval)
            #expect(viewer.runtime.frameCount == frame + 1)
            #expect(abs(viewer.runtime.time - time - interval) < 1e-9)
            #expect(store.documentRevision == revision)
        }
    }

    @Test func setPausedRejectsUnsafeTargetsAndNonBooleans() throws {
        try withLiveViewer { store, viewer, window, server, id in
            for value in [0, 1, -1, "true", "false", NSNull()] as [Any] {
                let reply = try call(server, "set_paused", ["document": id, "paused": value])
                #expect(reply.isError && reply.text.contains("true or false"))
            }
            let invalid: [[String: Any]] = [
                ["document": id], ["paused": true], ["document": "Live", "paused": true],
                ["document": "missing", "paused": false], ["document": id, "paused": true, "variation": "v1"],
                ["document": id, "paused": true, "other": 0],
            ]
            for args in invalid {
                #expect(try call(server, "set_paused", args).isError)
            }
            #expect(viewer.isPlaying)
            let args: [String: Any] = ["document": id, "paused": true]
            viewer.setActive(false)
            #expect(try call(server, "set_paused", args).isError)
            viewer.setActive(true)
            window.contentView = nil
            #expect(try call(server, "set_paused", args).isError)
            viewer.stop()
            #expect(store.runtime == nil)
            #expect(try call(server, "set_paused", args).isError)
        }
    }

    @Test func setPausedDoesNotOverrideRecordingOrDebugger() throws {
        try withLiveViewer { store, viewer, _, server, id in
            let args: [String: Any] = ["document": id, "paused": true]
            store.isRecording = true
            #expect(try call(server, "set_paused", args).isError)
            store.isRecording = false
            let start = try call(server, "record_interaction", ["document": id, "action": "start"])
            #expect(!start.isError)
            #expect(try call(server, "set_paused", args).isError)
            let stop = try call(server, "record_interaction", ["document": id, "action": "stop"])
            #expect(!stop.isError)
            viewer.freezeInspection(true)
            #expect(try call(server, "set_paused", args).isError)
            #expect(try call(server, "set_paused", ["document": id, "paused": false]).isError)
            #expect(viewer.inspectionFrozen && !viewer.pausedByAgent)
            viewer.freezeInspection(false)
            #expect(viewer.isPlaying)

            let pause = try call(server, "set_paused", args)
            #expect(!pause.isError && viewer.pausedByAgent)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("pause-\(UUID()).mov")
            // User-initiated recording takes precedence. Viewer.stop() discards the movie.
            viewer.layoutSubtreeIfNeeded()
            try viewer.startRecording(to: url, wallClock: false)
            #expect(viewer.isPlaying && viewer.isRecording)
            #expect(try call(server, "set_paused", args).isError)
        }
    }

    @Test func setPausedYieldsToUserInputEditsRestartAndDetachment() throws {
        try withLiveViewer { store, viewer, window, server, id in
            @MainActor func pause() throws {
                let reply = try call(server, "set_paused", ["document": id, "paused": true])
                #expect(!reply.isError && viewer.pausedByAgent)
            }
            try pause()
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a",
                isARepeat: false, keyCode: 0))
            viewer.keyDown(with: key)
            #expect(viewer.isPlaying)
            try pause()
            store.addView(.view, name: "After pause")
            viewer.update(document: store.runtimeDocument, restartToken: store.restartToken)
            viewer.advance(by: 0.2)
            #expect(viewer.isPlaying && viewer.runtime.time > 0)
            try pause()
            store.restartPrototype()
            viewer.update(document: store.runtimeDocument, restartToken: store.restartToken)
            #expect(viewer.isPlaying && viewer.runtime.time == 0)
            try pause()
            viewer.setActive(false)
            viewer.setActive(true)
            #expect(viewer.isPlaying)
            try pause()
            window.contentView = nil
            window.contentView = viewer
            #expect(viewer.isPlaying && viewer.hasDisplayLink)
        }
    }

    /// What the app knows of the running prototype, as states and counts: never an
    /// extension's message text, nor what another extension reported.
    @Test func runtimeDiagnosticsReportsStatesAndCountsWithoutMessageText() throws {
        let extensionID = "com.example.diagnostics-\(UUID().uuidString.prefix(8).lowercased())"
        let unused = extensionID + "-unused"
        defer {
            ExtensionLog.shared.clear(extensionID)
            ExtensionLog.shared.clear(unused)
        }
        let probe = PatchNode(kind: ExtensionKind.make(extensionID, "probe"))
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(graph: Graph(nodes: [probe]))))
        let server = server(("Diagnose", store))
        func report() throws -> (text: String, fields: [String: Any]) {
            let result = try call(server, "runtime_diagnostics")
            #expect(!result.isError, "\(result.text)")
            return (result.text, try #require(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any]))
        }

        var viewer = try #require(try report().fields["viewer"] as? [String: Any])
        #expect(viewer["attached"] as? Bool == false && viewer["runtime"] == nil)

        ExtensionLog.shared.note("token sk-secret the person typed", from: "Probe", in: extensionID, isError: true)
        ExtensionLog.shared.note("token sk-secret the person typed", from: "Probe", in: extensionID, isError: true)
        ExtensionLog.shared.note("console line with private text", from: "Probe", in: extensionID, isError: false)
        ExtensionLog.shared.note("another extension failed", from: "Elsewhere", in: unused, isError: true)
        let runtime = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = runtime
        runtime.tick(dt: 1.0 / 60)
        runtime.tick(dt: 1.0 / 60)

        let (text, fields) = try report()
        #expect(!text.contains("secret") && !text.contains("private") && !text.contains("Elsewhere") && !text.contains(unused))
        viewer = try #require(fields["viewer"] as? [String: Any])
        #expect(viewer["attached"] as? Bool == true)
        #expect(viewer["recordingInteraction"] as? Bool == false)
        #expect((viewer["runtime"] as? [String: Any])?["frame"] as? Int == runtime.frameCount)
        let extensions = try #require(fields["extensions"] as? [[String: Any]])
        #expect(extensions.count == 1)
        #expect(extensions.first?["id"] as? String == extensionID)
        #expect(extensions.first?["errors"] as? Int == 2 && extensions.first?["logs"] as? Int == 1)
        #expect(extensions.first?["failingItems"] as? [String] == ["Probe"])
        #expect(fields["extensionCountsAreAppWide"] as? Bool == true)

        // Nothing to page or filter: an argument is refused, as for every tool.
        #expect(try call(server, "runtime_diagnostics", ["limit": 5]).isError)
    }

    /// edit_transaction over the live listener prepares scene files as edit_document does,
    /// and the revision is checked after the preparation, against the document as it is then.
    @Test func liveTransactionsPrepareScenesAndCheckTheRevisionAfterward() async throws {
        let documents = OpenDocuments()
        let store = DocumentStore()
        documents.open(store, name: "Scene")
        let server = AgentServer(documents: documents)
        let recipe = try JSONSerialization.jsonObject(with: Data(AssistantPrompt.sceneRecipe.utf8))
        func request(_ name: String, _ arguments: [String: Any]) throws -> Data {
            let params: [String: Any] = ["name": name, "arguments": arguments]
            return try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": params] as [String: Any])
        }
        func outcome(_ data: Data?) throws -> (text: String, isError: Bool) {
            let data = try #require(data)
            let reply = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let result = try #require(reply["result"] as? [String: Any])
            let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
            return (text, result["isError"] as? Bool ?? false)
        }

        let first = ComponentDefinition(name: "First", root: Layer(kind: .view))
        let second = ComponentDefinition(name: "Second", root: Layer(kind: .view))
        store.apply("Add components") { $0.components = [first, second] }
        let initial = store.fullDocument
        let initialRevision = store.documentRevision
        for destination in [first.id, second.id] {
            let read = try call(server, "get_document")
            let metadata = try #require(JSONSerialization.jsonObject(with: Data(read.text.utf8)) as? [String: Any])
            let token = try #require(metadata["scopeGuard"] as? String)
            store.showScope([destination])
            let refused = try outcome(await server.handleLive(try request("edit_transaction", [
                "documentRevision": initialRevision, "scopeGuard": token, "operations": [recipe],
            ])))
            #expect(refused.isError && refused.text.contains("scopeGuard"))
            #expect(store.scope == destination && store.documentRevision == initialRevision)
            #expect(store.fullDocument == initial && store.assets.isEmpty)
        }
        store.showScope([])

        // The person edits while the scene's files are prepared: the stale batch changes nothing.
        let person = try request("edit_document", ["operations": [["op": "add_view", "name": "Newer", "kind": "view"]]])
        var events: [String] = []
        server.onActivity = { name in
            events.append(name ?? "idle")
            if events.count == 1 { _ = server.handle(person) }
        }
        let stale = try outcome(await server.handleLive(try request("edit_transaction", [
            "documentRevision": store.documentRevision, "operations": [recipe],
        ])))
        #expect(stale.isError && stale.text.contains("revision mismatch"))
        #expect(events.first == "edit_transaction")
        #expect(store.document.screen.children.map(\.name) == ["Newer"])
        #expect(store.assets.isEmpty)

        server.onActivity = nil
        let revision = store.documentRevision
        let read = try call(server, "get_document")
        let metadata = try #require(JSONSerialization.jsonObject(with: Data(read.text.utf8)) as? [String: Any])
        let token = try #require(metadata["scopeGuard"] as? String)
        let level = try #require(store.document.screen.children.first?.id)
        let before = store.fullDocument
        let undo = UndoManager()
        store.undoManager = undo
        let batch = try request("edit_transaction", [
            "documentRevision": revision, "scopeGuard": token, "operations": [recipe],
        ])
        server.onActivity = { name in
            if name == "edit_transaction" { store.open(level) }
        }
        let moved = try outcome(await server.handleLive(batch))
        #expect(moved.isError && moved.text.contains("scopeGuard"))
        #expect(store.openView == level)
        server.onActivity = nil
        let alreadyMoved = try outcome(await server.handleLive(batch))
        #expect(alreadyMoved.isError && alreadyMoved.text.contains("scopeGuard"))
        #expect(store.fullDocument == before && store.documentRevision == revision)
        #expect(store.assets.isEmpty && !undo.canUndo)
        store.undoManager = nil
        store.open(nil)
        let saved = try outcome(await server.handleLive(try request("edit_transaction", [
            "documentRevision": revision, "scopeGuard": token, "operations": [recipe],
        ])))
        #expect(!saved.isError, "\(saved.text)")
        #expect(saved.text.contains("\"documentRevision\":\(revision + 1)"))
        #expect(store.assets.count == 2)
    }

    @Test func inspectionReadsTheLiveFrameAndChecksRevision() throws {
        let store = DocumentStore()
        let server = server(("Inspect", store))
        #expect(try call(server, "render_tree").isError)
        let revision = store.documentRevision
        let operations = [["op": "add_view", "kind": "ellipse", "name": "Dot"]]
        let batch: [String: Any] = ["documentRevision": revision, "operations": operations]
        let saved = try call(server, "edit_transaction", batch)
        #expect(!saved.isError, "\(saved.text)")
        #expect(try call(server, "edit_transaction", batch).isError)
        #expect(store.document.screen.children.map(\.name) == ["Dot"])
        let runtime = Runtime(document: store.runtimeDocument)
        store.runtime = runtime
        runtime.tick(dt: 0)
        let result = try call(server, "render_tree")
        let tree = try #require(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
        let views = try #require(tree["views"] as? [[String: Any]])
        let dot = try #require(views.first { $0["name"] as? String == "Dot" })
        #expect(dot["parent"] as? Int == 0)
        #expect(dot["visible"] as? Bool == true)
        #expect(try call(server, "render_tree", ["offset": -1]).isError)
        #expect(try call(server, "changes_since", ["documentRevision": revision]).isError == false)
    }

    @Test func setWindowSwitchesModesOpensThePaneAndMovesTheViewer() throws {
        let store = DocumentStore()
        let server = server(("Card", store))
        // The Canvas is shown in this window only: what new windows open with stays as it was.
        let defaults = UserDefaults.standard
        let savedCanvas = defaults.object(forKey: DocumentStore.showsCanvasKey)
        defer {
            if let savedCanvas { defaults.set(savedCanvas, forKey: DocumentStore.showsCanvasKey) }
            else { defaults.removeObject(forKey: DocumentStore.showsCanvasKey) }
        }
        store.setShowsCanvasForThisWindow(false)

        // With no arguments it only reports.
        var answer = try call(server, "set_window")
        #expect(!answer.isError)
        #expect(answer.text.contains("\"mode\" : \"ide\"") || answer.text.contains("\"mode\":\"ide\""))
        #expect(store.viewMode == .design)

        // Into Agents mode with the Patches pane open beside the chat.
        answer = try call(server, "set_window", ["mode": "agents", "pane": "patches"])
        #expect(!answer.isError)
        #expect(store.viewMode == .agent)
        #expect(store.agentPane?.surface == .patches)

        answer = try call(server, "set_window", ["pane": "closed", "viewer_placement": "floating", "viewer": false])
        #expect(!answer.isError)
        #expect(store.agentPane == nil)
        #expect(store.agentViewerPlacement == .floating)
        #expect(!store.showsViewer)

        // Back to IDE mode with the Canvas above the graph; Agents mode kept its own placement.
        answer = try call(server, "set_window", ["mode": "ide", "canvas": true, "viewer": true])
        #expect(!answer.isError)
        #expect(store.viewMode == .design)
        #expect(store.showsCanvas)
        #expect(store.showsViewer)
        #expect(store.agentViewerPlacement == .floating)
        #expect(defaults.object(forKey: DocumentStore.showsCanvasKey) as? Bool == savedCanvas as? Bool)

        // The graph can be hidden in IDE mode too, for this window only, and is reported.
        let savedPatches = defaults.object(forKey: DocumentStore.showsPatchesKey)
        answer = try call(server, "set_window", ["patches": false])
        #expect(!answer.isError)
        #expect(!store.showsPatches && store.showsCanvas)
        #expect(answer.text.contains("\"patches\" : false") || answer.text.contains("\"patches\":false"))
        #expect(defaults.object(forKey: DocumentStore.showsPatchesKey) as? Bool == savedPatches as? Bool)
        answer = try call(server, "set_window", ["patches": true])
        #expect(store.showsPatches)

        // What does not apply to the mode, or is not known, is refused and said.
        answer = try call(server, "set_window", ["pane": "patches"])
        #expect(answer.isError)
        #expect(store.agentPane == nil)
        answer = try call(server, "set_window", ["mode": "fullscreen"])
        #expect(answer.isError)
        #expect(store.viewMode == .design)
    }

    @Test func setWindowSaysWhenARecordingHoldsTheModeStill() throws {
        let store = DocumentStore()
        let server = server(("Card", store))
        store.isRecording = true
        defer { store.isRecording = false }
        // Only the refusal is said: the pane is not blamed on a mode that was asked for.
        let answer = try call(server, "set_window", ["mode": "agents", "pane": "patches"])
        #expect(answer.isError)
        #expect(answer.text.contains("records"))
        #expect(!answer.text.contains("pass mode"))
        #expect(store.viewMode == .design)
    }

    @Test func setWindowMovesAHiddenViewerWithoutShowingIt() throws {
        let store = DocumentStore()
        let server = server(("Card", store))
        _ = try call(server, "set_window", ["mode": "agents", "pane": "patches"])
        store.showAgentInspector()
        store.setViewerVisible(false)
        let sidebar = (store.showsAgentInspector, store.agentSidebarTab)

        let answer = try call(server, "set_window", ["viewer_placement": "floating"])
        #expect(!answer.isError)
        #expect(store.agentViewerPlacement == .floating)
        #expect(!store.showsViewer)
        #expect(store.showsAgentInspector == sidebar.0)
        #expect(store.agentSidebarTab == sidebar.1)

        // Asked to show it as well, it shows.
        _ = try call(server, "set_window", ["viewer_placement": "docked", "viewer": true])
        #expect(store.isViewerVisible)
    }

    @Test func setWindowReportsWhetherTheViewerIsOnScreen() throws {
        let store = DocumentStore()
        let server = server(("Card", store))
        _ = try call(server, "set_window", ["mode": "agents", "viewer_placement": "docked", "viewer": true])
        // Docked behind the Inspector tab, it is open but not on screen, as the toolbar shows.
        store.showAgentInspector()
        #expect(store.showsViewer)
        let answer = try call(server, "set_window")
        #expect(answer.text.contains("\"viewer\":false") || answer.text.contains("\"viewer\" : false"))
    }

    @Test func setWindowRefusesWhatItCannotRead() throws {
        let store = DocumentStore()
        let server = server(("Card", store))
        // Quoted, as a number, or misspelled: said, not read as left out.
        var answer = try call(server, "set_window", ["viewer": "false"])
        #expect(answer.isError)
        #expect(store.showsViewer)
        answer = try call(server, "set_window", ["tools": 0])
        #expect(answer.isError)
        #expect(store.showsTools)
        answer = try call(server, "set_window", ["mode": 1])
        #expect(answer.isError)
        answer = try call(server, "set_window", ["placement": "floating", "mode": "agents"])
        #expect(answer.isError)
        #expect(answer.text.contains("placement"))
        #expect(store.viewMode == .design)
        #expect(store.viewerPlacement == .docked)

        // A variation has no window: it is refused, and the front document is left alone.
        answer = try call(server, "set_window", ["variation": "v1", "mode": "agents"])
        #expect(answer.isError)
        #expect(store.viewMode == .design)
    }

    @Test func notificationsAreNotAnsweredAndUnknownMethodsAreRefused() throws {
        let server = server()
        let note = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "notifications/initialized"])
        #expect(server.handle(note) == nil)
        let unknown = try ask(server, "bogus/method")
        #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32601)
        let garbage = try #require(server.handle(Data("not json".utf8)))
        #expect(String(decoding: garbage, as: UTF8.self).contains("-32700"))
        let noTool = try ask(server, "tools/call", ["name": "format_disk"])
        #expect((noTool["error"] as? [String: Any])?["code"] as? Int == -32602)
        #expect(try ask(server, "ping")["result"] != nil)
    }

    @Test func anEditLandsInTheOpenDocumentAsOneUndoStep() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let server = server(("Untitled", store))
        let empty = store.document

        undo.beginUndoGrouping()
        let edit = try call(server, "edit_document", ["operations": AssistantToolboxTests.cardBatch])
        undo.endUndoGrouping()
        #expect(!edit.isError)
        #expect(store.document.screen.children.first?.name == "Card")
        #expect(undo.undoActionName == "Agent Edit")

        let read = try call(server, "get_document")
        #expect(read.text.contains("Card"))

        let undone = try call(server, "undo")
        #expect(undone.text == "Undid Agent Edit.")
        #expect(store.document == empty)
        let redone = try call(server, "redo")
        #expect(!redone.isError)
        #expect(store.document.screen.children.count == 1)
        #expect(try call(server, "redo").isError)
    }

    @Test func aCallNamesItsDocumentOrGetsTheFrontOne() throws {
        let first = DocumentStore()
        let second = DocumentStore()
        let documents = OpenDocuments()
        documents.open(first, name: "Checkout")
        documents.open(second, name: "Onboarding")
        documents.bringToFront(first)
        let server = AgentServer(documents: documents)
        let layer: [[String: Any]] = [["op": "add_view", "kind": "view", "name": "Box"]]

        _ = try call(server, "edit_document", ["operations": layer])
        #expect(first.document.screen.children.count == 1)
        #expect(second.document.screen.children.isEmpty)

        _ = try call(server, "edit_document", ["operations": layer, "document": "onboarding"])
        #expect(second.document.screen.children.count == 1)
        _ = try call(server, "edit_document", ["operations": layer, "document": "doc2"])
        #expect(second.document.screen.children.count == 2)

        let list = try call(server, "list_documents").text
        #expect(list.contains("Checkout") && list.contains("Onboarding") && list.contains("doc1"))

        let missing = try call(server, "get_document", ["document": "Nope"])
        #expect(missing.isError && missing.text.contains("Checkout"))

        documents.close(first)
        documents.close(second)
        let none = try call(server, "get_document")
        #expect(none.isError && none.text.contains("No document is open"))
    }

    @Test func aWindowThatWentAwayIsForgotten() throws {
        let documents = OpenDocuments()
        do {
            let store = DocumentStore()
            documents.open(store, name: "Gone")
            #expect(documents.all.count == 1)
        }
        #expect(documents.all.isEmpty)
    }

    @Test func theReferenceTeachesTheOperationsAndPatches() throws {
        // Default get_reference returns the pacing guide, core reference, and topic index.
        let core = try call(server(), "get_reference").text
        #expect(core.contains("# edit_document operations"))
        #expect(core.hasPrefix(AgentServer.pacingGuide + "\n\n"))
        #expect(core.contains("# More Reference Topics"))
        #expect(!core.contains("You are the assistant"))

        // Requesting ["all"] returns the full reference plus the sketch guide.
        let reference = try call(server(), "get_reference", ["topics": ["all"]]).text
        #expect(reference.contains("# edit_document operations"))
        #expect(reference.contains("`spring`"))
        #expect(!reference.contains("You are the assistant"))
        #expect(reference.hasPrefix(AgentServer.pacingGuide + "\n\n"))
        #expect(reference.hasSuffix("\n\n" + AgentServer.sketchGuide))
        let shared = String(reference
            .dropFirst((AgentServer.pacingGuide + "\n\n").count)
            .dropLast(("\n\n" + AgentServer.sketchGuide).count))
        // The same reference, but for the advice on `record_prototype`, a tool only the chat has.
        let chat = AssistantPrompt.system(registry: .standard, components: [])
        #expect(chat.contains(AssistantPrompt.recordingAdvice + "\n"))
        #expect(chat.replacingOccurrences(of: AssistantPrompt.recordingAdvice + "\n", with: "").hasSuffix(shared))
    }

    @Test func touchesInARowGiveAPictureAtEachLook() throws {
        let store = DocumentStore(package: DocumentPackage(document: Fixtures.scrollingList().document))
        let server = server(("List", store))
        let result = try call(server, "interact_prototype", ["steps": [
            ["do": "look"],
            ["do": "drag", "from": ["x": 195, "y": 600], "to": ["x": 195, "y": 300], "seconds": 0.3],
            ["do": "wait", "seconds": 1],
        ]])
        #expect(!result.isError)
        #expect(result.images == 2)
        #expect(result.text.contains("dragged from 195, 600 to 195, 300"))
        #expect(store.runtime == nil)

        let bad = try call(server, "interact_prototype", ["steps": [["do": "pinch"]]])
        #expect(bad.isError)
    }

    @Test func anAgentUsesTwoFingers() throws {
        let example = SampleDocuments.pinchZoom()
        let store = DocumentStore(package: DocumentPackage(document: example.document))
        let server = server(("Pinch", store))
        // Two fingers of its own, looked at while both are down, and a pinch that also travels.
        let result = try call(server, "interact_prototype", ["steps": [
            ["do": "down", "at": ["x": 150, "y": 400]],
            ["do": "down", "finger": 2, "at": ["x": 250, "y": 400]],
            ["do": "move", "finger": 2, "to": ["x": 330, "y": 400], "seconds": 0.3],
            ["do": "look"],
            ["do": "up", "finger": 2], ["do": "up"], ["do": "wait", "seconds": 1],
            ["do": "pinch", "at": ["x": 195, "y": 400], "scale": 1.6, "rotation": 30, "pan": ["x": 30, "y": 40]],
        ]])
        #expect(!result.isError)
        #expect(result.images == 2)
        #expect(result.text.contains("second finger down at 250, 400"))
        #expect(result.text.contains("moved the second finger to 330, 400"))
        #expect(result.text.contains("spread to 1.6 times as far apart, turned 30°, carried 30, 40"))

        // What the first picture shows: the photo pinched larger with both fingers down.
        let held = ViewerSnapshot.bitmaps(of: example.document, steps: [
            .look, .down(Point2(x: 150, y: 400)), .down(Point2(x: 250, y: 400), finger: 2),
            .move(to: Point2(x: 330, y: 400), seconds: 0.3, finger: 2), .look,
        ]).compactMap { $0.representation(using: .png, properties: [:]) }
        #expect(held.count == 2 && held[0] != held[1])

        for steps in [
            [["do": "down", "finger": 0, "at": ["x": 1, "y": 1]]],
            [["do": "down", "finger": 11, "at": ["x": 1, "y": 1]]],
            [["do": "down", "finger": 1.5, "at": ["x": 1, "y": 1]]],
            [["do": "down", "finger": 1e100, "at": ["x": 1, "y": 1]]],
            [["do": "down", "finger": 10, "at": ["x": 1, "y": 1]], ["do": "up", "finger": 3]],
            [["do": "down", "at": ["x": 1, "y": 1]], ["do": "move", "finger": 2, "to": ["x": 9, "y": 9]]],
            [["do": "pinch", "at": ["x": 1, "y": 1], "pan": "left"]],
        ] as [[[String: Any]]] {
            #expect(try call(server, "interact_prototype", ["steps": steps]).isError)
        }
        // The tool says what a step may hold.
        let tools = try #require(try ask(server, "tools/list")["result"] as? [String: Any])
        #expect(String(describing: tools).contains("finger"))
    }

    @Test func aDragMovesWhatItTouches() throws {
        let document = Fixtures.scrollingList().document
        // A wait longer than what is left of the limit is cut to it, not refused. A small
        // limit says so as well as the default 30 seconds, which takes ten to run.
        let pictures = ViewerSnapshot.bitmaps(of: document, steps: [
            .look,
            .drag(from: Point2(x: 195, y: 600), to: Point2(x: 195, y: 300), seconds: 0.3),
            .wait(1), .look,
            .wait(100), .look,
        ], limit: 3)
        #expect(pictures.count == 3)
        let data = pictures.compactMap { $0.representation(using: .png, properties: [:]) }
        #expect(data[0] != data[1])
        // The one-tap picture is the same code path.
        #expect(ViewerSnapshot.bitmap(of: document)?.representation(using: .png, properties: [:]) == data[0])
    }

    /// An outside agent builds screens, a tab bar over all of them, and every kind of flow,
    /// reads them back, and looks at a screen in the middle of the flow.
    @Test func anAgentBuildsScreensAndFlowsOverMCP() throws {
        let store = DocumentStore()
        let server = server(("Flows", store))
        let reference = try call(server, "get_reference").text
        for word in ["add_flow", "kind `screen`", "Morph", "parent: \"device\"", "`screen`: the run starts there"] {
            #expect(reference.contains(word), "\(word)")
        }
        let tools = try ask(server, "tools/list")
        let list = try #require((tools["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        for name in ["view_prototype", "interact_prototype", "replay_interaction", "gesture_trace",
                     "watch_values", "motion_trace", "compare_motion"] {
            let schema = try #require(list.first { $0["name"] as? String == name }?["inputSchema"] as? [String: Any])
            #expect((schema["properties"] as? [String: Any])?["screen"] != nil, "\(name)")
        }

        let batch: [[String: Any]] = [
            ["op": "add_view", "kind": "screen", "name": "Feed", "ref": "feed"],
            ["op": "add_view", "kind": "view", "name": "Card", "ref": "card", "parent": "feed",
             "properties": ["x": 16, "y": 120, "width": 358, "height": 200, "fill": "#5E5CE6"]],
            ["op": "add_view", "kind": "screen", "name": "Detail", "ref": "detail"],
            ["op": "add_view", "kind": "view", "name": "Card", "parent": "detail",
             "properties": ["x": 0, "y": 0, "width": 390, "height": 400, "fill": "#5E5CE6"]],
            ["op": "add_view", "kind": "view", "name": "Close", "ref": "close", "parent": "detail",
             "properties": ["x": 16, "y": 500, "width": 100, "height": 44]],
            ["op": "add_view", "kind": "view", "name": "Tab Bar", "parent": "device",
             "properties": ["x": 0, "y": 760, "width": 390, "height": 84, "fill": "#FFFFFF"]],
            ["op": "add_view", "kind": "view", "name": "Loose"],
            ["op": "add_flow", "from": "card", "to": "detail", "style": "Morph"],
            ["op": "add_flow", "from": "close", "back": true],
        ]
        let edit = try call(server, "edit_document", ["operations": batch])
        #expect(!edit.isError, "\(edit.text)")
        #expect(!edit.text.contains("\"error\""), "\(edit.text)")
        #expect(store.screens.map(\.name) == ["Feed", "Detail"])
        // A view with no parent goes on a screen; the tab bar floats over both.
        #expect(store.screen(holding: try #require(store.document.screen.flattened.first { $0.name == "Loose" }).id) != nil)
        #expect(store.document.screen.children.map(\.name) == ["Feed", "Detail", "Tab Bar"])
        #expect(store.flows.map(\.style) == [.morph, .push])

        let document = try call(server, "get_document").text
        let read = try #require(try JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any])
        #expect((read["flows"] as? [[String: Any]])?.first?["style"] as? String == "Morph")
        let tree = try #require((read["views"] as? [String: Any])?["children"] as? [[String: Any]])
        #expect(tree.filter { $0["screen"] as? Bool == true }.count == 2)

        // A look that starts on the detail, and a run from there that goes back.
        let look = try call(server, "view_prototype", ["screen": "Detail"])
        #expect(!look.isError && look.images == 1 && look.text.contains("on the screen Detail"))
        let run = try call(server, "interact_prototype", ["screen": "Detail", "steps": [["do": "tap", "at": ["x": 60, "y": 520]], ["do": "wait", "seconds": 1]]])
        #expect(!run.isError && run.images == 1)
        #expect(try call(server, "view_prototype", ["screen": "Card"]).isError)
    }

    @Test func addFlowNotesSourceOnNavigateWithoutOverwritingTap() throws {
        let store = DocumentStore()
        let server = server(("Flows", store))
        let batch: [[String: Any]] = [
            ["op": "add_view", "kind": "screen", "name": "Feed", "ref": "feed"],
            ["op": "add_view", "kind": "view", "name": "Card", "ref": "card", "parent": "feed"],
            ["op": "add_view", "kind": "screen", "name": "Detail", "ref": "detail"],
            ["op": "add_view", "kind": "view", "name": "Close", "ref": "close", "parent": "detail"],
            ["op": "add_patch", "kind": "tap", "view": "card", "ref": "cardTap", "source": "Feed.swift:18 onTapGesture"],
            ["op": "add_flow", "from": "card", "to": "detail", "style": "Push", "source": "Feed.swift:24 NavigationLink"],
            ["op": "add_flow", "from": "close", "back": true, "source": "Detail.swift:12 dismiss"],
        ]
        let edit = try call(server, "edit_document", ["operations": batch])
        #expect(!edit.isError && !edit.text.contains("\"error\""), "\(edit.text)")

        let cardID = try #require(store.document.screen.flattened.first { $0.name == "Card" }?.id)
        let closeID = try #require(store.document.screen.flattened.first { $0.name == "Close" }?.id)
        let tapsOnCard = store.document.graph.nodes.filter { $0.kind == PatchKind.tap && $0.layerID == cardID }
        #expect(tapsOnCard.count == 1)
        #expect(tapsOnCard.first?.source == "Feed.swift:18 onTapGesture")
        let tapOnClose = try #require(store.document.graph.nodes.first { $0.kind == PatchKind.tap && $0.layerID == closeID })
        #expect(tapOnClose.source == nil)

        let navigate = try #require(store.document.graph.nodes.first { $0.kind == PatchKind.navigate })
        #expect(navigate.source == "Feed.swift:24 NavigationLink")
        let navigateBack = try #require(store.document.graph.nodes.first { $0.kind == PatchKind.navigateBack })
        #expect(navigateBack.source == "Detail.swift:12 dismiss")
    }

    @Test func toolsRefuseUnknownArgumentsAndBadReferenceRequests() throws {
        let store = DocumentStore()
        let openServer = server(("Sketch", store))

        let misspelled = try call(server(), "get_reference", ["topic": "sketch"])
        #expect(misspelled.isError && misspelled.text.contains("topic") && misspelled.text.contains("topics"))

        let scalarTopics = try call(server(), "get_reference", ["topics": "sketch"])
        #expect(scalarTopics.isError && scalarTopics.text.contains("\"topics\""))

        let mixedTopics = try call(server(), "get_reference", ["topics": ["sketch", "nope"]])
        #expect(mixedTopics.isError && mixedTopics.text.contains("nope") && mixedTopics.text.contains("sketch"))

        let allWithUnknown = try call(server(), "get_reference", ["topics": ["all", "nope"]])
        #expect(allWithUnknown.isError && allWithUnknown.text.contains("nope"))

        let sketchRef = try call(server(), "get_reference", ["topics": ["sketch"]])
        #expect(!sketchRef.isError && sketchRef.text.contains("CSS"))
        #expect(try call(server(), "get_reference", ["document": "Sketch"]).isError)
        #expect(try call(openServer, "get_reference", ["document": "Nope"]).isError)
        #expect(try call(openServer, "get_reference", ["document": 42]).isError)
        #expect(!(try call(openServer, "get_reference", ["document": "Sketch", "topics": ["sketch"]])).isError)

        let badChanges = try call(openServer, "get_changes", ["images": true])
        #expect(badChanges.isError && badChanges.text.contains("images") && badChanges.text.contains("pictures"))

        let badBaseline = try call(openServer, "mark_baseline", ["file": "Foo.swift"])
        #expect(badBaseline.isError && badBaseline.text.contains("file") && badBaseline.text.contains("source"))

        let badList = try call(openServer, "list_documents", ["front": true])
        #expect(badList.isError && badList.text.contains("no arguments"))

        let badUndo = try call(openServer, "undo", ["steps": 2])
        #expect(badUndo.isError && badUndo.text.contains("steps"))
    }

    @Test func variationTargetingWorksAcrossBaselineChangesUndoAndRedo() throws {
        let store = DocumentStore()
        let openServer = server(("Sketch", store))
        let created = try call(openServer, "create_variation", ["title": "Var"])
        let createdJSON = try #require(JSONSerialization.jsonObject(with: Data(created.text.utf8)) as? [String: Any])
        let varID = try #require(createdJSON["variation"] as? String)
        let undo = UndoManager()
        undo.groupsByEvent = false
        let variation = try openServer.variations.find(varID).store
        variation.undoManager = undo

        undo.beginUndoGrouping()
        let baselined = try call(openServer, "mark_baseline", ["variation": varID, "source": "Card.swift"])
        undo.endUndoGrouping()
        #expect(!baselined.isError)
        undo.beginUndoGrouping()
        let edited = try call(openServer, "edit_document", [
            "variation": varID,
            "operations": [["op": "add_view", "kind": "view", "name": "Chip"]],
        ])
        undo.endUndoGrouping()
        #expect(!edited.isError)

        let changes = try call(openServer, "get_changes", ["variation": varID])
        #expect(!changes.isError && changes.text.contains("Chip"))
        #expect(!(try call(openServer, "undo", ["variation": varID])).isError)
        #expect(!variation.document.screen.children.contains { $0.name == "Chip" })
        #expect(!(try call(openServer, "redo", ["variation": varID])).isError)
        #expect(variation.document.screen.children.contains { $0.name == "Chip" })
        #expect(store.document.screen.children.isEmpty)
    }

    @Test func mcpToolsListDeclaresStrictAdditionalPropertiesAndVariationSupport() throws {
        let tools = try #require((try ask(server(), "tools/list")["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let withVariation: Set<String> = [
            "get_document", "edit_document", "view_prototype", "interact_prototype",
            "profile_scene", "capture_debug_view", "inspect_material", "compare_render_quality",
            "apply_variation", "undo", "redo", "mark_baseline", "get_changes", "compare_prototype",
            "edit_transaction", "changes_since", "search_document", "asset_usage",
            "runtime_values", "render_tree", "runtime_diagnostics", "logs", "record_interaction",
            "replay_interaction", "watch_values", "gesture_trace", "motion_trace", "compare_motion",
        ]
        for tool in tools {
            let name = try #require(tool["name"] as? String)
            let schema = try #require(tool["inputSchema"] as? [String: Any])
            let props = try #require(schema["properties"] as? [String: Any])
            #expect(schema["additionalProperties"] as? Bool == false, "\(name)")
            #expect((props["variation"] != nil) == withVariation.contains(name), "\(name)")
        }
    }
}
