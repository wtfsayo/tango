import Foundation
import Testing
import PaperModel
import PaperEngine
import PaperHost
import PaperRender
@testable import PaperEditor

/// Origami's Network Request (builtin 11000, `builtin.network.request`) imports as the
/// editable `origamiNetworkRequest` with its stored inputs, its type and its cables. An
/// imported one never sends on its own, not even when a Pulse On Start fires its Request
/// after reopening: the person has to turn on Allow Requests, which no Origami port or
/// cable reaches. Then the pulse sends one request through the runtime's host callback, and
/// the answer flows on through Result's cable.
@Suite struct OrigamiNetworkRequestImportTests {
    @Test func importedRequestsWaitForConsentThenSendAndRouteTheAnswer() throws {
        let imported = try OrigamiImport.load(Self.fixture())
        #expect(!imported.warnings.contains { $0.contains("omitted") || $0.contains("unsupported") }, "\(imported.warnings)")
        #expect(imported.warnings.contains { $0.contains("“Legacy Photo” expects a streamed GraphQL response") })
        var document = imported.package.document
        let requests = document.graph.nodes.filter { $0.kind == OrigamiNetworkRequest.kind }
        let tagged = try #require(requests.first { $0.name == "Fetch People" })
        let legacy = try #require(requests.first { $0.name == "Legacy Photo" })
        let start = try #require(document.graph.nodes.first { $0.kind == "startPulse" })
        let path = try #require(document.graph.nodes.first { $0.kind == "origamiValueAtPath" })

        #expect(tagged.valueType == .json)
        #expect(tagged.inputs["url"] == .text(" https://api.example.com/people "))
        #expect(tagged.inputs["parameters"] == .object(["limit": .number(5)]))
        #expect(tagged.inputs["headers"] == .object(["Accept": .text("application/json")]))
        #expect(tagged.inputs["method"] == .text("POST"))
        #expect(tagged.inputs["contentType"] == .text("application/json"))
        #expect(tagged.inputs["disableTimeout"] == .bool(true))
        #expect(tagged.inputs["resultType"] == .text("JSON"))
        // Untagged and saved by prototype: ports in the prototype's order, an Image typed one.
        #expect(legacy.valueType == .text)
        #expect(legacy.inputs["url"] == .text("https://example.com/cat.png"))
        #expect(legacy.inputs["method"] == .text("GET"))
        #expect(legacy.inputs["resultType"] == .text("Image"))
        for node in requests {
            #expect(node.inputs[OrigamiNetworkRequest.consentPort] == .bool(false))
            #expect(document.graph.connection(into: PortRef(node: node.id, port: OrigamiNetworkRequest.consentPort)) == nil)
        }
        let request = PortRef(node: tagged.id, port: "request")
        let result = PortRef(node: tagged.id, port: "result")
        let value = PortRef(node: path.id, port: "value")
        #expect(document.graph.connection(into: request)?.from == PortRef(node: start.id, port: "pulse"))
        #expect(document.graph.connection(into: PortRef(node: path.id, port: "object"))?.from == result)

        // Reopened, the start pulse fires Request, and nothing is sent.
        document = try Self.reopen(document)
        let refused = Runtime(document: document)
        var sent: [NetworkRequest] = []
        refused.requestHandler = { sent.append($0) }
        refused.advance(seconds: 0.1)
        #expect(sent.isEmpty)
        #expect(refused.outputValue(PortRef(node: tagged.id, port: "hasError")) == .bool(true))
        #expect(refused.outputValue(PortRef(node: tagged.id, port: "error")) == .text(OrigamiNetworkRequest.consentRefusal))
        #expect(refused.outputValue(PortRef(node: tagged.id, port: "loading")) == .bool(false))

        // The person turns it on; it stays on through saving, and the same pulse now sends.
        #expect(document.graph.update(tagged.id) { $0.inputs[OrigamiNetworkRequest.consentPort] = .bool(true) })
        document = try Self.reopen(document)
        let runtime = Runtime(document: document)
        runtime.requestHandler = { sent.append($0) }
        runtime.tick(dt: 0)
        #expect(sent.count == 1)
        let asked = try #require(sent.first)
        #expect(asked.url == "https://api.example.com/people?limit=5")
        #expect(asked.method == "POST")
        #expect(asked.body == "{}")
        #expect(asked.headers == ["Content-Type": "application/json", "Accept": "application/json"])
        #expect(asked.origin == nil && asked.service == nil)
        #expect(runtime.outputValue(PortRef(node: tagged.id, port: "loading")) == .bool(true))
        // The host makes it as any prototype request, with Disable Timeout's longer wait.
        let outgoing = PrototypeNetwork.urlRequest(for: asked, url: try #require(URL(string: asked.url)))
        #expect(outgoing.timeoutInterval == 600)
        #expect(outgoing.httpMethod == "POST")
        #expect(outgoing.httpBody == Data("{}".utf8))

        runtime.complete(asked.id, with: NetworkResponse(status: 200, body: Data(#"{"name":"Ada"}"#.utf8),
                                                         headers: ["content-type": "application/json"]))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(PortRef(node: tagged.id, port: "loading")) == .bool(false))
        #expect(runtime.outputValue(result) == .object(["name": .text("Ada")]))
        #expect(runtime.outputValue(PortRef(node: tagged.id, port: "headers")) == .object(["content-type": .text("application/json")]))
        #expect(runtime.outputValue(PortRef(node: tagged.id, port: "hasError")) == .bool(false))
        #expect(runtime.outputValue(value) == .text("Ada"))
        // The legacy one, still off and never fired, sent nothing.
        #expect(sent.count == 1)
        #expect(runtime.outputValue(PortRef(node: legacy.id, port: "hasError")) == .bool(false))
    }

    private static func reopen(_ document: PaperModel.Document) throws -> PaperModel.Document {
        let package = try DocumentPackage(fileWrapper: DocumentPackage(document: document, assets: [:]).fileWrapper())
        return try PaperModel.Document.decode(from: package.document.encoded())
    }

    @Test @MainActor func modelResponseReopensOffAndDrivesTheSceneOnlyForThisRun() throws {
        try #require(LayerRenderer.drawsScenes)
        let imported = try OrigamiImport.load(Self.fixture(resultType: 29))
        let graph = imported.package.document.graph
        let request = try #require(graph.nodes.first { $0.name == "Fetch People" })
        #expect(request.valueType == .text)
        #expect(request.inputs["resultType"] == .text("3D Model"))
        #expect(!imported.warnings.contains { $0.contains("reads the response as") })

        let object = SceneObject(id: "mesh", shape: .model)
        var document = SceneViewTests.document([object])
        let view = try #require(document.screen.children.first)
        let node = try #require(document.graph.viewNode(layer: view.id))
        let pulse = try #require(graph.connection(into: .init(node: request.id, port: "request"))?.from)
        let start = try #require(graph.nodes.first { $0.id == pulse.node })
        _ = document.graph.add(start)
        _ = document.graph.add(request)
        document.graph.connect(from: pulse, to: .init(node: request.id, port: "request"))
        let result = PortRef(node: request.id, port: "result")
        document.graph.connect(from: result, to: .init(node: node.id, port: SceneUse.portID(object: object.id, "model")))
        let refused = Runtime(document: try Self.reopen(document))
        var sent: [NetworkRequest] = []
        refused.requestHandler = { sent.append($0) }
        refused.tick(dt: 0)
        #expect(sent.isEmpty)
        #expect(refused.outputValue(.init(node: request.id, port: "error")) == .text(OrigamiNetworkRequest.consentRefusal))

        #expect(document.graph.update(request.id) { $0.inputs[OrigamiNetworkRequest.consentPort] = .bool(true) })
        let package = DocumentPackage(document: try Self.reopen(document), assets: [:])
        let host = PrototypeHost(package: package, sendsRequests: false, startsAtOnce: false)
        defer { if !host.isStopped { host.stop() } }
        host.runtime.requestHandler = { sent.append($0) }
        let mesh = Data("v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n".utf8)
        for run in 1...2 {
            host.runtime.tick(dt: 0)
            #expect(sent.count == run)
            host.runtime.complete(try #require(sent.last).id, with: NetworkResponse(status: 200, body: mesh))
            host.runtime.tick(dt: 0)
            let name = try #require(host.runtime.outputValue(result)?.textValue)
            #expect(host.assets[name] == nil)
            #expect(host.renderer.videoURL?(name) == nil)
            let url = try #require(host.renderer.modelURL?(name))
            #expect(url.isFileURL && url.pathExtension == "obj")
            #expect(try Data(contentsOf: url) == mesh)
            host.renderCurrent()
            let loaded = try #require(host.renderer.sceneModels[name])
            #expect(loaded !== SceneSpace.Model.empty)
            #expect(host.renderer.modelURL?(name) == url)
            if run == 1 { host.runtime.restart() } else { host.stop() }
            #expect(host.renderer.modelURL?(name) == nil)
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    private static func fixture(resultType: UInt64 = 13) -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file()
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let patches = b.vector(4)
        b.link(b.slot(graph, 9), patches)

        enum Literal {
            case integer(Int64), text(String), bool(Bool), json([(String, String)])
        }
        func literal(_ value: Literal) -> Int {
            switch value {
            case let .integer(number):
                let table = b.table(8, [0, 7])
                b.number(b.slot(table, 0), 6, 1)
                b.number(b.slot(table, 7), UInt64(bitPattern: number), 8)
                return table
            case let .text(text):
                let table = b.table(9, [0, 8])
                b.number(b.slot(table, 0), 11, 1)
                let string = b.string(text)
                b.link(b.slot(table, 8), string)
                return table
            case let .bool(on):
                let table = b.table(8, [0, 6])
                b.number(b.slot(table, 0), 5, 1)
                b.number(b.slot(table, 6), on ? 1 : 0, 1)
                return table
            case let .json(entries):
                // An UNSTRUCTURED map: text values, and numbers written as digits.
                let table = b.table(11, [0, 10])
                b.number(b.slot(table, 0), 13, 1)
                let map = b.table(2, [0, 1])
                b.number(b.slot(map, 0), 1, 1)
                b.link(b.slot(table, 10), map)
                let list = b.vector(entries.count)
                b.link(b.slot(map, 1), list)
                for (index, (key, value)) in entries.enumerated() {
                    let entry = b.table(2, [0, 1])
                    b.link(list + 4 * (index + 1), entry)
                    let name = b.string(key)
                    b.link(b.slot(entry, 0), name)
                    let item: Int
                    if let number = Double(value) {
                        item = b.table(4, [0, 3])
                        b.number(b.slot(item, 0), 3, 1)
                        b.number(b.slot(item, 3), number.bitPattern, 8)
                    } else {
                        item = b.table(6, [0, 5])
                        b.number(b.slot(item, 0), 6, 1)
                        let string = b.string(value)
                        b.link(b.slot(item, 5), string)
                    }
                    b.link(b.slot(entry, 1), item)
                }
                return table
            }
        }
        typealias Spec = (id: UInt64, tag: UInt64, name: String, type: UInt64, subtype: UInt64, value: Literal?)
        func patch(_ id: UInt64, _ builtin: UInt64, prototype: String? = nil, _ name: String, _ inputs: [Spec], _ outputs: [Spec]) {
            let node = b.table(7, prototype == nil ? [0, 1, 4, 5, 6] : [0, 2, 4, 5, 6])
            b.link(patches + Int(id) * 4, node)
            b.number(b.slot(node, 0), id, 8)
            if let prototype {
                let text = b.string(prototype)
                b.link(b.slot(node, 2), text)
            } else {
                b.number(b.slot(node, 1), builtin, 2)
            }
            let label = b.string(name)
            b.link(b.slot(node, 4), label)
            for (side, ports) in [(5, inputs), (6, outputs)] {
                let list = b.vector(ports.count)
                b.link(b.slot(node, side), list)
                for (index, spec) in ports.enumerated() {
                    let port = b.table(5, spec.value == nil ? [0, 1, 2, 3] : [0, 1, 2, 3, 4])
                    b.link(list + 4 * (index + 1), port)
                    b.number(b.slot(port, 0), spec.id, 8)
                    b.number(b.slot(port, 1), spec.tag, 8)
                    let title = b.string(spec.name)
                    b.link(b.slot(port, 2), title)
                    let info = OrigamiFixture.typeInfo(&b, type: spec.type, subtype: spec.subtype)
                    b.link(b.slot(port, 3), info)
                    if let value = spec.value {
                        let stored = literal(value)
                        b.link(b.slot(port, 4), stored)
                    }
                }
            }
        }
        patch(1, 4021, "Start", [], [(11, 100, "", 5, 1, nil)])
        // Tagged ports, in the prototype's order, with the hidden variant input last.
        patch(2, 11000, "Fetch People", [
            (21, 1001, "URL", 11, 0, .text(" https://api.example.com/people ")),
            (22, 1003, "URL Parameters", 13, 0, .json([("limit", "5")])),
            (23, 1004, "Body", 13, 0, .json([])),
            (24, 1006, "Headers", 13, 0, .json([("Accept", "application/json")])),
            (25, 1005, "Method", 6, 2, .integer(1)),
            (26, 1008, "Content Type", 6, 2, .integer(1)),
            (27, 1007, "Disable Timeout", 5, 0, .bool(true)),
            (28, 1009, "Expect GraphQL Stream", 5, 0, .bool(false)),
            (29, 1002, "Request", 5, 1, nil),
            (30, UInt64.max, "", resultType, 0, nil),
        ], [
            (31, 1011, "Loading", 5, 0, nil), (32, 1012, "Result", resultType, 0, nil), (33, 1013, "Error", 5, 0, nil),
            (34, 1014, "Error", 13, 0, nil), (35, 1015, "Headers", 13, 0, nil),
        ])
        // Saved by prototype, without tags or names: the prototype's order, typed Image.
        patch(3, 0, prototype: "builtin.network.request", "Legacy Photo", [
            (41, 0, "", 11, 0, .text("https://example.com/cat.png")),
            (42, 0, "", 13, 0, nil), (43, 0, "", 13, 0, nil), (44, 0, "", 13, 0, nil),
            (45, 0, "", 6, 2, .integer(0)), (46, 0, "", 6, 2, .integer(0)),
            (47, 0, "", 5, 0, .bool(false)), (48, 0, "", 5, 0, .bool(true)), (49, 0, "", 5, 1, nil),
        ], [
            (51, 0, "", 5, 0, nil), (52, 0, "", 7, 0, nil), (53, 0, "", 5, 0, nil), (54, 0, "", 13, 0, nil), (55, 0, "", 13, 0, nil),
        ])
        patch(4, 9012, "Name", [(61, 1, "Object", 13, 0, nil), (62, 2, "Path", 11, 0, .text("name"))],
              [(63, 10, "Value", 11, 0, nil)])
        let cables = b.vector(2)
        b.link(b.slot(graph, 10), cables)
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (1, 11), to: (2, 29))
        OrigamiFixture.cable(&b, vector: cables, index: 1, from: (2, 32), to: (4, 61))
        return b.data
    }
}
