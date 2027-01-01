import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// The outside agent's `logs`: what one document's running prototype said, read after a
/// cursor, and nothing of another document's, a replay's or the person's input.
@Suite struct PrototypeLogTests {
    static let failing = """
    inputs = {};
    outputs = { out: 0 };
    everyFrame = true;
    function evaluate(inputs, outputs) { throw new Error("boom from the patch"); }
    """

    private func server(_ stores: (String, DocumentStore)...) -> AgentServer {
        let documents = OpenDocuments()
        for (name, store) in stores { documents.open(store, name: name) }
        return AgentServer(documents: documents)
    }

    private func call(_ server: AgentServer, _ name: String, _ arguments: [String: Any] = [:]) throws -> (text: String, isError: Bool) {
        let message: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]]
        let answer = try #require(server.handle(try JSONSerialization.data(withJSONObject: message)))
        let reply = try #require(try JSONSerialization.jsonObject(with: answer) as? [String: Any])
        let result = try #require(reply["result"] as? [String: Any])
        let text = (result["content"] as? [[String: Any]])?.first { $0["type"] as? String == "text" }?["text"] as? String ?? ""
        return (text, result["isError"] as? Bool ?? false)
    }

    private func logs(_ server: AgentServer, _ arguments: [String: Any] = [:]) throws -> (text: String, fields: [String: Any]) {
        let result = try call(server, "logs", arguments)
        #expect(!result.isError, "\(result.text)")
        return (result.text, try #require(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any]))
    }

    private func entries(_ fields: [String: Any]) -> [[String: Any]] { fields["entries"] as? [[String: Any]] ?? [] }

    /// A store whose Viewer runs `runtime`, as a Viewer attached to it does. The store holds
    /// its runtime weakly: keep the one returned.
    private func running(_ nodes: [PatchNode] = []) -> (DocumentStore, Runtime) {
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(graph: Graph(nodes: nodes))))
        let runtime = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = runtime
        return (store, runtime)
    }

    @Test func logPatchIsBoundToItsViewerAndDoesNotReplayDisabledChanges() throws {
        let log = PatchNode(kind: "origamiLog", inputs: ["value": .bool(false)], valueType: .bool)
        let (store, runtime) = running([log])
        let otherLog = PatchNode(kind: "origamiLog", inputs: ["value": .text("other document")], valueType: .text)
        let (other, otherRuntime) = running([otherLog])
        let server = server(("Mine", store), ("Other", other))
        runtime.requestHandler = { _ in Issue.record("Log must not request anything") }
        func tick() {
            runtime.update(document: store.runtimeDocument)
            store.runningPrototype(runtime) { runtime.tick(dt: 0) }
        }
        tick()
        tick()
        other.runningPrototype(otherRuntime) { otherRuntime.tick(dt: 0) }
        let replay = Runtime(document: store.runtimeDocument)
        store.runningPrototype(replay) { replay.tick(dt: 0) }
        let first = try logs(server, ["document": "Mine"])
        let rows = entries(first.fields).filter { $0["kind"] as? String == "log" }
        #expect(rows.count == 1)
        let entry = try #require(rows.first)
        #expect(entry["message"] as? String == "false" && entry["valueType"] as? String == "BOOLEAN")
        #expect(entry["level"] as? String == "info" && entry["name"] as? String == "Log")
        #expect(entry["patches"] as? [String] == [AssistantToolbox.short(log.id)])
        #expect(entry["row"] as? Int == -1 && entry["count"] == nil)
        #expect(!first.text.contains("other document"))
        let theirs = try logs(server, ["document": "Other"])
        #expect(entries(theirs.fields).compactMap { $0["message"] as? String } == [PrototypeLog.restartMessage, "other document"])

        let cursor = try #require(first.fields["cursor"] as? Int)
        store.setLiteral(.bool(false), node: log.id, port: "enable")
        tick()
        store.setLiteral(.bool(true), node: log.id, port: "value")
        tick()
        store.setLiteral(.bool(true), node: log.id, port: "enable")
        tick()
        #expect(entries(try logs(server, ["document": "Mine", "since": cursor]).fields).isEmpty)
        store.setLiteral(.bool(false), node: log.id, port: "value")
        tick()
        store.setLiteral(.bool(true), node: log.id, port: "value")
        tick()
        let changed = entries(try logs(server, ["document": "Mine", "since": cursor]).fields)
        #expect(changed.compactMap { $0["message"] as? String } == ["false", "true"])
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func logPatchNamesTheDefinitionAndEachRunningCopy() throws {
        let log = PatchNode(kind: "origamiLog", inputs: ["value": .number(4)])
        let tile = ComponentDefinition(name: "Tile", root: Layer(name: "Tile", kind: .view), graph: Graph(nodes: [log]))
        let a = tile.instance(), b = tile.instance()
        var document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen, children: [a, b]))
        document.components = [tile]
        let store = DocumentStore(package: DocumentPackage(document: document))
        let runtime = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = runtime
        store.runningPrototype(runtime) { runtime.tick(dt: 0) }
        let rows = entries(try AgentServer.logs(store: store, input: [:])).filter { $0["name"] as? String == "Log" }
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0["component"] as? String == tile.id.uuidString && $0["patches"] as? [String] == [AssistantToolbox.short(log.id)] })
        #expect(Set(rows.compactMap { $0["running"] as? String }) == Set([a, b].map { ComponentExpansion.derive($0.id, log.id).uuidString }))
    }

    @Test func aJavaScriptPatchErrorReachesOnlyTheDocumentWhoseViewerRunsIt() throws {
        let patch = PatchNode(kind: PatchKind.javascript, script: Self.failing)
        let (store, runtime) = running([patch])
        let (other, otherRuntime) = running([PatchNode(kind: PatchKind.javascript, script: Self.failing)])
        let server = server(("Mine", store), ("Other", other))

        store.runningPrototype(runtime) { for _ in 0..<3 { runtime.tick(dt: 1.0 / 60) } }
        // The other document's runtime runs its frames outside its store's binding, as a
        // picture or replay does: nothing of it is kept anywhere.
        for _ in 0..<3 { otherRuntime.tick(dt: 1.0 / 60) }
        // A fresh run of this document, as a replay makes, adds nothing either.
        let replay = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runningPrototype(replay) { _ = replay.tick(dt: 1.0 / 60) }

        let mine = entries(try logs(server, ["document": "Mine"]).fields)
        #expect(mine.first?["kind"] as? String == "system" && mine.first?["message"] as? String == PrototypeLog.restartMessage)
        let errors = mine.filter { $0["level"] as? String == "error" }
        #expect(errors.count == 1)
        let error = try #require(errors.first)
        #expect((error["message"] as? String)?.contains("boom from the patch") == true)
        #expect(error["name"] as? String == "JavaScript" && error["extension"] == nil)
        #expect(error["patches"] as? [String] == [AssistantToolbox.short(patch.id)])
        #expect((error["frame"] as? Int ?? 0) >= 1)
        let said = mine.reduce(0) { $0 + ($1["count"] as? Int ?? 1) }
        #expect(said == 1 + 3, "the restart, then the error once a frame, kept as one entry")

        let (otherText, otherFields) = try logs(server, ["document": "Other"])
        #expect(entries(otherFields).isEmpty && otherFields["cursor"] as? Int == 0 && !otherText.contains("boom"))
    }

    @Test func identicalSourcesNameOnlyTheFailingCopyEvenAfterChangingScope() throws {
        let outer = PatchNode(kind: PatchKind.javascript, script: Self.failing)
        let inner = PatchNode(kind: PatchKind.javascript, script: Self.failing)
        let tile = ComponentDefinition(name: "Tile", root: Layer(name: "Tile", kind: .view), graph: Graph(nodes: [inner]))
        let a = tile.instance(), b = tile.instance()
        var document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen, children: [a, b]), graph: Graph(nodes: [outer]))
        document.components = [tile]
        let store = DocumentStore(package: DocumentPackage(document: document))
        let runtime = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = runtime
        store.runningPrototype(runtime) { _ = runtime.tick(dt: 1.0 / 60) }
        store.enterComponent(tile.id)
        let errors = entries(try AgentServer.logs(store: store, input: [:])).filter { $0["level"] as? String == "error" }
        #expect(errors.count == 3)
        let top = try #require(errors.first { $0["component"] == nil })
        #expect(top["patches"] as? [String] == [AssistantToolbox.short(outer.id)])
        let nested = errors.filter { $0["component"] as? String == tile.id.uuidString }
        #expect(Set(nested.compactMap { $0["running"] as? String }) == Set([a, b].map { ComponentExpansion.derive($0.id, inner.id).uuidString }))
        #expect(nested.allSatisfy { $0["patches"] as? [String] == [AssistantToolbox.short(inner.id)] })
    }

    @Test func extensionLinesGoToTheRunningDocumentOnlyAndVariationsKeepTheirOwn() throws {
        let extensionID = "com.example.logs-\(UUID().uuidString.prefix(8).lowercased())"
        defer { ExtensionLog.shared.clear(extensionID) }
        let (store, runtime) = running()
        let server = server(("Mine", store))
        let created = try call(server, "create_variation", ["title": "Var"])
        let variationID = try #require((try JSONSerialization.jsonObject(with: Data(created.text.utf8)) as? [String: Any])?["variation"] as? String)
        let variation = try server.variations.find(variationID).store
        let variationRuntime = Runtime(document: variation.runtimeDocument, registry: variation.runtimeRegistry)
        variation.runtime = variationRuntime

        store.runningPrototype(runtime) {
            runtime.tick(dt: 1.0 / 60)
            ExtensionLog.shared.note("parent line", from: "Probe", in: extensionID, isError: false)
        }
        variation.runningPrototype(variationRuntime) {
            variationRuntime.tick(dt: 1.0 / 60)
            ExtensionLog.shared.note("variation failed", from: "Probe", in: extensionID, isError: true)
        }
        // Said with no document running: the Extensions window keeps it, no document does.
        ExtensionLog.shared.note("unbound line", from: "Probe", in: extensionID, isError: false)

        let (parentText, parentFields) = try logs(server)
        let parentLine = try #require(entries(parentFields).first { $0["kind"] as? String == "log" })
        #expect(parentLine["message"] as? String == "parent line" && parentLine["level"] as? String == "info")
        #expect(parentLine["extension"] as? String == extensionID && parentLine["name"] as? String == "Probe")
        #expect(!parentText.contains("variation failed") && !parentText.contains("unbound line"))

        let (variationText, variationFields) = try logs(server, ["variation": variationID])
        #expect(entries(variationFields).contains { $0["message"] as? String == "variation failed" && $0["level"] as? String == "error" })
        #expect(!variationText.contains("parent line") && !variationText.contains("unbound line"))
        // The app-wide log still has all three for the Extensions window.
        #expect(ExtensionLog.shared.entries(for: extensionID).count == 3)
    }

    @Test func aCursorPagesWithALimitAndARestartClearsWhatCameBefore() throws {
        let extensionID = "com.example.logs-\(UUID().uuidString.prefix(8).lowercased())"
        defer { ExtensionLog.shared.clear(extensionID) }
        let (store, runtime) = running()
        let server = server(("Mine", store))
        store.runningPrototype(runtime) {
            runtime.tick(dt: 1.0 / 60)
            for index in 1...5 { ExtensionLog.shared.note("line \(index)", from: "Probe", in: extensionID, isError: false) }
        }
        // 1 is the restart, 2…6 the lines.
        let first = try logs(server, ["since": 2, "limit": 2]).fields
        #expect(entries(first).map { $0["seq"] as? Int } == [3, 4])
        #expect(first["cursor"] as? Int == 4 && first["more"] as? Bool == true && first["dropped"] == nil)
        let second = try logs(server, ["since": 4, "limit": 2]).fields
        #expect(entries(second).map { $0["seq"] as? Int } == [5, 6] && second["more"] == nil)
        let nothingNew = try logs(server, ["since": 6]).fields
        #expect(entries(nothingNew).isEmpty && nothingNew["cursor"] as? Int == 6 && nothingNew["reset"] == nil)

        // A cursor from before the document was opened starts over.
        let reopened = try logs(server, ["since": 500, "limit": 1]).fields
        #expect(reopened["reset"] as? Bool == true && entries(reopened).map { $0["seq"] as? Int } == [1])

        runtime.restart()
        store.runningPrototype(runtime) {
            runtime.tick(dt: 1.0 / 60)
            ExtensionLog.shared.note("after restart", from: "Probe", in: extensionID, isError: false)
        }
        let fromBefore = try logs(server, ["since": 3]).fields
        #expect(fromBefore["restarted"] as? Bool == true && fromBefore["dropped"] == nil)
        #expect(entries(fromBefore).map { $0["seq"] as? Int } == [7, 8])
        #expect(entries(fromBefore).first?["kind"] as? String == "system")
        let upToDate = try logs(server, ["since": 6]).fields
        #expect(upToDate["restarted"] == nil && entries(upToDate).map { $0["seq"] as? Int } == [7, 8])
    }

    @Test func repeatsAreKeptOnceLongMessagesAreCutAndTheOldestAreDropped() throws {
        let (store, _) = running()
        let log = store.prototypeLog
        log.restart(documentRevision: 0)
        let node = UUID()
        let repeated = ScriptLine(extensionID: nil, item: "JavaScript", message: "again", isError: true, node: node)
        for frame in 1...4 { log.record(repeated, documentRevision: 0, frame: frame, time: 0) }
        log.record(ScriptLine(extensionID: nil, item: "JavaScript", message: "again", isError: true, node: node, row: 1),
                   documentRevision: 0, frame: 5, time: 0)
        let all = entries(try AgentServer.logs(store: store, input: [:]))
        #expect(all.count == 3)
        #expect(all[1]["seq"] as? Int == 5 && all[1]["count"] as? Int == 4 && all[1]["firstSeq"] as? Int == 2 && all[1]["frame"] as? Int == 4)
        // A reader that saw the first two occurrences is told of the two since.
        let since = entries(try AgentServer.logs(store: store, input: ["since": 3]))
        #expect(since.first?["count"] as? Int == 2 && since.first?["firstSeq"] as? Int == 4)

        let long = String(repeating: "é", count: PrototypeLog.messageLimit + 100)
        log.record(ScriptLine(extensionID: "x", item: "Probe", message: long, isError: false), documentRevision: 0, frame: 6, time: 0)
        let cut = try #require(entries(try AgentServer.logs(store: store, input: ["since": 6])).first)
        #expect((cut["message"] as? String)?.count == PrototypeLog.messageLimit && cut["length"] as? Int == PrototypeLog.messageLimit + 100)

        for index in 0..<PrototypeLog.capacity {
            log.record(ScriptLine(extensionID: "x", item: "Probe", message: "tick \(index)", isError: false), documentRevision: 0, frame: 7, time: 0)
        }
        let oldest = try AgentServer.logs(store: store, input: ["since": 0, "limit": 1])
        // The seven occurrences before them (four entries: the repeats share one) were pushed out.
        #expect(oldest["dropped"] as? Int == 7)
        #expect(entries(oldest).first?["message"] as? String == "tick 0" && oldest["more"] as? Bool == true)
        #expect(entries(try AgentServer.logs(store: store, input: ["limit": PrototypeLog.capacity])).count == PrototypeLog.capacity)
    }

    @Test func readingChangesNothingRefusesBadArgumentsAndKeepsInputOut() throws {
        let patch = PatchNode(kind: PatchKind.javascript, script: Self.failing)
        let (store, runtime) = running([patch])
        let server = server(("Mine", store))
        store.runningPrototype(runtime) {
            runtime.send(.touchDown(Point2(x: 10, y: 10)))
            runtime.send(.text("hunter2 typed by the person"))
            runtime.tick(dt: 1.0 / 60)
        }
        let revision = store.documentRevision, token = store.restartToken, frame = runtime.frameCount
        let document = store.fullDocument

        let (text, fields) = try logs(server)
        #expect(!text.contains("hunter2") && !text.contains("10, 10"))
        #expect(fields["attached"] as? Bool == true && fields["documentRevision"] as? Int == revision)
        #expect(store.documentRevision == revision && store.restartToken == token && runtime.frameCount == frame)
        #expect(store.fullDocument == document)

        for bad: [String: Any] in [["since": -1], ["limit": 0], ["limit": AgentServer.logsLimit + 1], ["since": 1.5], ["limit": true], ["since": "3"]] {
            let refused = try call(server, "logs", bad)
            #expect(refused.isError && refused.text.contains("`since` must be 0 or more"), "\(bad)")
        }
        #expect(try call(server, "logs", ["level": "error"]).isError)
        #expect(try call(server, "logs", ["document": "Nowhere"]).isError)

        // A deleted patch is marked gone, not named by an id that no longer exists.
        store.apply("Remove") { $0.graph.nodes.removeAll { $0.id == patch.id } }
        let error = try #require(entries(try logs(server).fields).first { $0["level"] as? String == "error" })
        #expect(error["gone"] as? Bool == true && error["patches"] == nil)
    }

    @Test func theToolIsListedReadOnlyWithBoundedArguments() throws {
        let message: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/list"]
        let answer = try #require(server().handle(try JSONSerialization.data(withJSONObject: message)))
        let reply = try #require(try JSONSerialization.jsonObject(with: answer) as? [String: Any])
        let tools = try #require((reply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let tool = try #require(tools.first { $0["name"] as? String == "logs" })
        #expect((tool["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true)
        let schema = try #require(tool["inputSchema"] as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        #expect(Set(properties.keys) == ["document", "variation", "since", "limit"])
        #expect((properties["limit"] as? [String: Any])?["maximum"] as? Int == AgentServer.logsLimit)
        #expect(schema["additionalProperties"] as? Bool == false)
    }
}
