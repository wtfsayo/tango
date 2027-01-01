import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's WebSocket Connection, Send and Receive (builtins 11007–11009) import as the
/// editable `origamiWebSocket…` patches with their stored inputs, types and tagged cables.
/// An imported Connection never connects on its own, even with Connect stored on: Allow
/// Connections, which no Origami port or cable reaches, is off until the person turns it on.
@Suite struct OrigamiWebSocketImportTests {
    @Test func importedSocketsWaitForConsentThenConnectSendAndReceive() throws {
        let imported = try OrigamiImport.load(Self.fixture())
        #expect(!imported.warnings.contains { $0.contains("omitted") || $0.contains("unsupported") }, "\(imported.warnings)")
        var document = imported.package.document
        let nodes = document.graph.nodes
        let connect = try #require(nodes.first { $0.kind == OrigamiWebSocket.connect })
        let send = try #require(nodes.first { $0.kind == OrigamiWebSocket.send })
        let bytes = try #require(nodes.first { $0.kind == OrigamiWebSocket.sendRawData })
        let receive = try #require(nodes.first { $0.kind == OrigamiWebSocket.receive })
        let start = try #require(nodes.first { $0.kind == "startPulse" })

        #expect(connect.name == "Live")
        #expect(connect.inputs["connect"] == .bool(true))
        #expect(connect.inputs["url"] == .text("wss://chat.example/live"))
        #expect(connect.inputs["headers"] == .object(["Authorization": .text("Bearer t")]))
        #expect(connect.inputs[OrigamiWebSocket.consentPort] == .bool(false))
        #expect(document.graph.connection(into: PortRef(node: connect.id, port: OrigamiWebSocket.consentPort)) == nil)
        #expect(send.valueType == .json)
        #expect(send.inputs["message"] == .object(["say": .text("hi")]))
        // Saved by prototype without tags or names, typed Text.
        #expect(receive.valueType == .text)
        let connection = PortRef(node: connect.id, port: "connection")
        for node in [send, bytes, receive] {
            #expect(document.graph.connection(into: PortRef(node: node.id, port: "connection"))?.from == connection)
        }
        #expect(document.graph.connection(into: PortRef(node: send.id, port: "send"))?.from == PortRef(node: start.id, port: "pulse"))

        // Reopened, Connect is on but nothing connects.
        document = try Self.reopen(document)
        let refused = Runtime(document: document)
        var asked: [WebSocketRequest] = []
        refused.webSocketHandler = { asked.append($0) }
        refused.advance(seconds: 0.1)
        #expect(asked.isEmpty)
        #expect(refused.outputValue(PortRef(node: connect.id, port: "error")) == .text(OrigamiWebSocket.consentRefusal))

        // The person turns it on; it stays on through saving and reopening.
        #expect(document.graph.update(connect.id) { $0.inputs[OrigamiWebSocket.consentPort] = .bool(true) })
        document = try Self.reopen(document)
        let runtime = Runtime(document: document)
        runtime.webSocketHandler = { asked.append($0) }
        // The start pulse finds nothing open yet; the second frame connects and says so.
        runtime.tick(dt: 1 / 60)
        #expect(asked.isEmpty)
        runtime.tick(dt: 1 / 60)
        let id = try #require(asked.first?.id)
        #expect(asked == [WebSocketRequest(id: id, action: .connect(url: "wss://chat.example/live", headers: ["Authorization": "Bearer t"]))])
        #expect(runtime.outputValue(PortRef(node: connect.id, port: "error")) == .text(OrigamiWebSocket.closedConnection))

        runtime.update(webSocket: id, .connected)
        runtime.update(webSocket: id, .message("one"))
        runtime.update(webSocket: id, .message(#"{"skip":true}"#))
        runtime.update(webSocket: id, .message("two"))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(PortRef(node: connect.id, port: "connected")) == .bool(true))
        #expect(runtime.outputValues(PortRef(node: receive.id, port: "message")) == [.text("one"), .text("two")])
    }

    private static func reopen(_ document: PaperModel.Document) throws -> PaperModel.Document {
        let package = try DocumentPackage(fileWrapper: DocumentPackage(document: document, assets: [:]).fileWrapper())
        return try PaperModel.Document.decode(from: package.document.encoded())
    }

    private static func fixture() -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file()
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let patches = b.vector(5)
        b.link(b.slot(graph, 9), patches)

        enum Literal {
            case text(String), bool(Bool), json([(String, String)])
        }
        func literal(_ value: Literal) -> Int {
            switch value {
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
                // An UNSTRUCTURED map of text values.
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
                    let item = b.table(6, [0, 5])
                    b.number(b.slot(item, 0), 6, 1)
                    let string = b.string(value)
                    b.link(b.slot(item, 5), string)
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
        // Tagged, in the prototype's order: Connection, Connected, Error.
        patch(2, 11007, "Live", [
            (21, 101, "Connect", 5, 0, .bool(true)),
            (22, 102, "URL", 11, 0, .text("wss://chat.example/live")),
            (23, 103, "Headers", 13, 0, .json([("Authorization", "Bearer t")])),
        ], [(24, 201, "Connection", 24, 1, nil), (25, 203, "Connected", 5, 0, nil), (26, 202, "Error", 11, 0, nil)])
        patch(3, 11008, "", [
            (31, 101, "Connection", 24, 1, nil), (32, 102, "Send", 5, 1, nil), (33, 103, "Message", 13, 0, .json([("say", "hi")])),
        ], [])
        // Saved by prototype, without tags or names: the prototype's order, typed Text.
        patch(4, 0, prototype: "builtin.webSocket.receive", "", [(41, 0, "", 24, 1, nil)], [(42, 0, "", 11, 0, nil)])
        patch(5, 11008, "", [(51, 101, "Connection", 24, 1, nil), (52, 102, "Send", 5, 1, nil), (53, 103, "Message", 28, 0, nil)], [])
        let cables = b.vector(4)
        b.link(b.slot(graph, 10), cables)
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (1, 11), to: (3, 32))
        OrigamiFixture.cable(&b, vector: cables, index: 1, from: (2, 24), to: (3, 31))
        OrigamiFixture.cable(&b, vector: cables, index: 2, from: (2, 24), to: (4, 41))
        OrigamiFixture.cable(&b, vector: cables, index: 3, from: (2, 24), to: (5, 51))
        return b.data
    }
}
