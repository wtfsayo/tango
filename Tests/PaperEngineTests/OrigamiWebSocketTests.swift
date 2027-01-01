import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Origami's WebSocket Connection, Send and Receive: what they ask the WebSocket handler
/// for, and how they show what the host reports, as web_socket_patches.h and the data
/// channel around it do.
@Suite struct OrigamiWebSocketTests {
    let frame = 1.0 / 60.0

    final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    struct Rig {
        let runtime: Runtime
        let sent: Box<[WebSocketRequest]>
        let connect: NodeID

        func out(_ node: NodeID, _ port: String) -> Value {
            runtime.outputValue(PortRef(node: node, port: port)) ?? .text("missing")
        }

        func rows(_ node: NodeID, _ port: String) -> [Value] {
            runtime.outputValues(PortRef(node: node, port: port))
        }

        var connected: Value { out(connect, "connected") }
        var error: Value { out(connect, "error") }

        /// The id of the socket the last connect opened.
        var socket: UUID? {
            sent.value.last { if case .connect = $0.action { true } else { false } }?.id
        }

        func tick(_ count: Int = 1) {
            for _ in 0..<count { runtime.tick(dt: 1.0 / 60.0) }
        }

        /// A tap on the card, whose Tap pulses every Send.
        func tap() {
            runtime.send(.touchDown(Point2(x: 50, y: 50)))
            tick()
            runtime.send(.touchUp(Point2(x: 50, y: 50)))
            tick()
        }

        /// Changes inputs of the Connection (or another patch) as an edit in the editor does.
        func set(_ node: NodeID, _ inputs: [String: Value]) {
            var document = runtime.document
            _ = document.graph.update(node) { $0.inputs.merge(inputs) { $1 } }
            runtime.update(document: document)
        }
    }

    /// A Connection to wss://chat.example/live with `others` cabled to its Connection, and a
    /// card whose tap pulses each Send among them. `extra` patches are added uncabled.
    func rig(connect inputs: [String: Value] = [:], _ others: [PatchNode] = [], extra: [PatchNode] = [],
             cables: [(PortRef, PortRef)] = []) -> Rig {
        let card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 0)), .size: .size(Size2(width: 300, height: 300)),
        ])
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [card]
        let touch = PatchNode(kind: PatchKind.interaction, layerID: card.id)
        var settings: [String: Value] = [
            "connect": .bool(true), "url": .text("wss://chat.example/live"), OrigamiWebSocket.consentPort: .bool(true),
        ]
        settings.merge(inputs) { $1 }
        let connection = PatchNode(kind: OrigamiWebSocket.connect, inputs: settings)
        var graph = Graph(nodes: [touch, connection] + extra + others)
        for node in others {
            graph.connect(from: PortRef(node: connection.id, port: "connection"), to: PortRef(node: node.id, port: "connection"))
            if node.kind == OrigamiWebSocket.send || node.kind == OrigamiWebSocket.sendRawData {
                graph.connect(from: PortRef(node: touch.id, port: "tap"), to: PortRef(node: node.id, port: "send"))
            }
        }
        for (from, to) in cables { graph.connect(from: from, to: to) }
        let runtime = Runtime(document: Document(screen: screen, graph: graph))
        let sent = Box<[WebSocketRequest]>([])
        runtime.webSocketHandler = { sent.value.append($0) }
        return Rig(runtime: runtime, sent: sent, connect: connection.id)
    }

    @Test func itConnectsOnTheSecondFrameSendsAndHandsEachReceiveItsMessages() throws {
        let send = PatchNode(kind: OrigamiWebSocket.send, inputs: ["message": .object(["say": .text("hi"), "n": .number(1)])], valueType: .json)
        let json = PatchNode(kind: OrigamiWebSocket.receive, valueType: .json)
        let text = PatchNode(kind: OrigamiWebSocket.receive, valueType: .text)
        let raw = PatchNode(kind: OrigamiWebSocket.receiveRawData)
        let rig = rig(connect: ["headers": .object(["Authorization": .text("Bearer t"), "X-Count": .number(5)])], [send, json, text, raw])

        // The first frame only gives out the Connection; the second connects.
        rig.tick()
        #expect(rig.sent.value.isEmpty)
        let connection = rig.out(rig.connect, "connection")
        #expect(!connection.textValue.isEmpty)
        #expect(rig.runtime.needsAnotherFrame)
        rig.tick()
        let id = try #require(rig.socket)
        #expect(rig.sent.value == [WebSocketRequest(id: id, action: .connect(
            url: "wss://chat.example/live", headers: ["Authorization": "Bearer t", "X-Count": "5"]))])
        #expect(rig.connected == .bool(false))
        #expect(rig.out(rig.connect, "connection") == connection)

        // A send while it is still connecting sends nothing, and Error says so a frame later.
        rig.tap()
        #expect(rig.sent.value.count == 1)
        rig.tick()
        #expect(rig.error == .text(OrigamiWebSocket.closedConnection))

        rig.runtime.update(webSocket: id, .connected)
        rig.tick()
        #expect(rig.connected == .bool(true))
        #expect(rig.error == .text(""))

        // Everything that came since the last frame arrives at once, a row each, at every
        // Receive of its type: braces make JSON, anything else is text, and binary goes only
        // to Raw Data, as Base64.
        rig.runtime.update(webSocket: id, .message(#"{"price": 3}"#))
        rig.runtime.update(webSocket: id, .message("plain"))
        rig.runtime.update(webSocket: id, .message("[1,2]"))
        rig.runtime.update(webSocket: id, .message("{broken}"))
        rig.runtime.update(webSocket: id, .data(Data("bin".utf8)))
        rig.tick()
        #expect(rig.rows(json.id, "message") == [.object(["price": .number(3)]), .object([:])])
        #expect(rig.rows(json.id, "received") == [.pulse(true), .pulse(true)])
        #expect(rig.rows(text.id, "message") == [.text("plain"), .text("[1,2]")])
        #expect(rig.rows(raw.id, "message") == [.text("Ymlu")])
        #expect(rig.out(raw.id, "received").pulseValue)
        // They stay until the next messages; the pulses last a frame.
        rig.tick()
        #expect(rig.rows(text.id, "message") == [.text("plain"), .text("[1,2]")])
        #expect(!rig.out(text.id, "received").pulseValue)
        rig.tick()
        #expect(!rig.runtime.needsAnotherFrame)

        // The same message again still pulses Received.
        rig.runtime.update(webSocket: id, .message("[1,2]"))
        rig.tick()
        #expect(rig.rows(text.id, "message") == [.text("[1,2]")])
        #expect(rig.out(text.id, "received").pulseValue)
        #expect(rig.rows(json.id, "message") == [.object(["price": .number(3)]), .object([:])])
        #expect(rig.rows(raw.id, "message") == [.text("Ymlu")])
        #expect(!rig.out(raw.id, "received").pulseValue)

        // Binary only: Raw Data gets every one, a row each; text and JSON keep theirs.
        rig.runtime.update(webSocket: id, .data(Data([0, 1, 2])))
        rig.runtime.update(webSocket: id, .data(Data()))
        rig.tick()
        #expect(rig.rows(raw.id, "message") == [.text("AAEC"), .text("")])
        #expect(rig.rows(raw.id, "received") == [.pulse(true), .pulse(true)])
        #expect(rig.rows(text.id, "message") == [.text("[1,2]")])
        #expect(!rig.out(text.id, "received").pulseValue)

        // A send goes as Unstructured::asString, keys in order.
        rig.tap()
        #expect(rig.sent.value.last == WebSocketRequest(id: id, action: .send(#"{"n":1,"say":"hi"}"#)))

        // The server closes: Connected turns off with no error, and a send is refused.
        rig.runtime.update(webSocket: id, .closed)
        rig.tick()
        #expect(rig.connected == .bool(false))
        #expect(rig.error == .text(""))
        #expect(rig.runtime.openWebSocketCount == 0)
        let before = rig.sent.value.count
        rig.tap()
        rig.tick()
        #expect(rig.sent.value.count == before)
        #expect(rig.error == .text(OrigamiWebSocket.closedConnection))

        // Connect off and on again opens a new socket; the old one's stragglers are ignored.
        rig.set(rig.connect, ["connect": .bool(false)])
        rig.tick(2)
        #expect(rig.sent.value.count == before)
        rig.set(rig.connect, ["connect": .bool(true)])
        rig.tick()
        let again = try #require(rig.socket)
        #expect(again != id)
        #expect(rig.sent.value.last == WebSocketRequest(id: again, action: .connect(
            url: "wss://chat.example/live", headers: ["Authorization": "Bearer t", "X-Count": "5"])))
        rig.tick()
        rig.runtime.update(webSocket: id, .message("late"))
        #expect(!rig.runtime.needsAnotherFrame)
        rig.runtime.update(webSocket: again, .connected)
        rig.tick()
        #expect(rig.connected == .bool(true))

        // Turning Connect off closes it, and the channel says it disconnected.
        rig.set(rig.connect, ["connect": .bool(false)])
        rig.tick()
        #expect(rig.sent.value.last == WebSocketRequest(id: again, action: .close))
        #expect(rig.connected == .bool(true))
        rig.tick()
        #expect(rig.connected == .bool(false))
        #expect(rig.error == .text(""))
        #expect(rig.runtime.openWebSocketCount == 0)
    }

    @Test func consentFailuresAndRefusalsShowInError() throws {
        let rig = rig(connect: [OrigamiWebSocket.consentPort: .bool(false)])
        rig.tick(2)
        #expect(rig.sent.value.isEmpty)
        #expect(rig.error == .text(OrigamiWebSocket.consentRefusal))
        #expect(rig.connected == .bool(false))

        // Consent connects at once and clears the reason.
        rig.set(rig.connect, [OrigamiWebSocket.consentPort: .bool(true)])
        rig.tick()
        let first = try #require(rig.socket)
        #expect(rig.error == .text(""))

        // A failure before opening with no reason of its own says "Connection Failed", and
        // the failed channel closes without a word.
        rig.runtime.update(webSocket: first, .failed(""))
        rig.tick()
        #expect(rig.error == .text(OrigamiWebSocket.connectionFailed))
        #expect(rig.connected == .bool(false))
        rig.set(rig.connect, ["connect": .bool(false)])
        rig.tick(2)
        #expect(rig.error == .text(OrigamiWebSocket.connectionFailed))
        #expect(rig.sent.value.count == 1)

        // Withdrawing consent closes an open connection and says why, with nothing after.
        rig.set(rig.connect, ["connect": .bool(true)])
        rig.tick()
        let second = try #require(rig.socket)
        rig.runtime.update(webSocket: second, .connected)
        rig.tick()
        #expect(rig.connected == .bool(true))
        rig.runtime.update(webSocket: second, .message("{}"))
        rig.set(rig.connect, [OrigamiWebSocket.consentPort: .bool(false)])
        rig.tick()
        #expect(rig.sent.value.last == WebSocketRequest(id: second, action: .close))
        #expect(rig.connected == .bool(false))
        #expect(rig.error == .text(OrigamiWebSocket.consentRefusal))
        rig.tick(2)
        #expect(rig.error == .text(OrigamiWebSocket.consentRefusal))
        #expect(rig.runtime.openWebSocketCount == 0)

        // With no way to open sockets no channel is made, so a disconnect finds none.
        rig.runtime.webSocketHandler = nil
        rig.set(rig.connect, [OrigamiWebSocket.consentPort: .bool(true)])
        rig.tick(2)
        #expect(rig.error == .text(WebSocketBook.noHandler))
        rig.set(rig.connect, ["connect": .bool(false)])
        rig.tick(2)
        #expect(rig.error == .text(OrigamiWebSocket.alreadyDisconnected))

        // An address the client cannot read fails without asking the host; its channel
        // stays, so a disconnect is quiet.
        let sent = rig.sent
        rig.runtime.webSocketHandler = { sent.value.append($0) }
        let count = rig.sent.value.count
        rig.set(rig.connect, ["url": .text(""), "connect": .bool(true)])
        rig.tick(2)
        #expect(rig.sent.value.count == count)
        #expect(rig.error == .text(OrigamiWebSocket.failedToConnect))
        rig.set(rig.connect, ["connect": .bool(false)])
        rig.tick(2)
        #expect(rig.error == .text(OrigamiWebSocket.failedToConnect))

        // A server that refuses once open says why, and Connected turns off.
        rig.set(rig.connect, ["url": .text("wss://chat.example/live"), "connect": .bool(true)])
        rig.tick()
        let third = try #require(rig.socket)
        rig.runtime.update(webSocket: third, .connected)
        rig.tick()
        rig.runtime.update(webSocket: third, .failed("bad token"))
        rig.tick()
        #expect(rig.connected == .bool(false))
        #expect(rig.error == .text("bad token"))
    }

    @Test func restartDeletionAndTheSocketLimitCloseAndRefuse() throws {
        let receive = PatchNode(kind: OrigamiWebSocket.receive, valueType: .text)
        let rig = rig([receive])
        rig.tick(2)
        let first = try #require(rig.socket)
        let connection = rig.out(rig.connect, "connection")
        rig.runtime.update(webSocket: first, .connected)
        rig.runtime.update(webSocket: first, .message("hi"))
        rig.tick()
        #expect(rig.rows(receive.id, "message") == [.text("hi")])

        // A restart closes it, forgets what came, and connects anew on the second frame.
        rig.runtime.restart()
        #expect(rig.sent.value.last == WebSocketRequest(id: first, action: .close))
        rig.tick()
        #expect(rig.rows(receive.id, "message") == [.text("")])
        #expect(rig.sent.value.count == 2)
        rig.tick()
        let second = try #require(rig.socket)
        #expect(second != first && rig.runtime.openWebSocketCount == 1)
        #expect(rig.out(rig.connect, "connection") != connection)

        // Deleting the Connection closes its socket; its Receive, now with no Connection, clears.
        rig.runtime.update(webSocket: second, .connected)
        rig.runtime.update(webSocket: second, .message("again"))
        rig.tick()
        #expect(rig.rows(receive.id, "message") == [.text("again")])
        var document = rig.runtime.document
        document.graph.remove(rig.connect)
        rig.runtime.update(document: document)
        #expect(rig.sent.value.last == WebSocketRequest(id: second, action: .close))
        #expect(rig.runtime.openWebSocketCount == 0)
        rig.tick()
        #expect(rig.rows(receive.id, "message") == [.text("")])

        // Seventeen connections: the last finds every socket taken.
        let more = (0..<16).map { _ in
            PatchNode(kind: OrigamiWebSocket.connect, inputs: [
                "connect": .bool(true), "url": .text("wss://chat.example/live"), OrigamiWebSocket.consentPort: .bool(true),
            ])
        }
        let crowded = self.rig(more)
        crowded.tick(3)
        #expect(crowded.sent.value.count == WebSocketBook.mostOpen)
        let errors = ([crowded.connect] + more.map(\.id)).map { crowded.out($0, "error") }
        #expect(errors.filter { $0 == .text(WebSocketBook.tooMany) }.count == 1)
    }

    @Test func sendSendsEveryRowAndRawDataAsBytes() throws {
        let words = PatchNode(kind: "loopBuilder", inputs: ["value0": .text("a"), "value1": .text("b"), "value2": .text("c")], valueType: .text)
        let send = PatchNode(kind: OrigamiWebSocket.send, valueType: .text)
        let bytes = PatchNode(kind: OrigamiWebSocket.sendRawData, inputs: ["message": .text("AAEC")])
        let rig = rig([send, bytes], extra: [words], cables: [(PortRef(node: words.id, port: "loop"), PortRef(node: send.id, port: "message"))])
        rig.tick(2)
        let id = try #require(rig.socket)
        rig.runtime.update(webSocket: id, .connected)
        rig.tick()

        rig.tap()
        #expect(Array(rig.sent.value.dropFirst()) == [
            WebSocketRequest(id: id, action: .send("a")),
            WebSocketRequest(id: id, action: .send("b")),
            WebSocketRequest(id: id, action: .send("c")),
            WebSocketRequest(id: id, action: .sendData(Data([0, 1, 2]))),
        ])

        // Text that is not Base64 is not sent, and the Connection says so while it stays
        // connected; the rest of the frame's sends go.
        rig.set(bytes.id, ["message": .text("not base64!")])
        let count = rig.sent.value.count
        rig.tap()
        #expect(rig.sent.value.count == count + 3)
        rig.tick()
        #expect(rig.error == .text(OrigamiWebSocket.notRawData))
        #expect(rig.connected == .bool(true))

        // Both patches' sends to a closed connection in one frame get one answer.
        rig.runtime.update(webSocket: id, .closed)
        rig.tick()
        rig.set(bytes.id, ["message": .text("AAEC")])
        rig.tap()
        #expect(rig.sent.value.count == count + 3)
        rig.tick()
        #expect(rig.error == .text(OrigamiWebSocket.closedConnection))
        // connectionResponseInfo: an error ends the batch and closes; a reasonless ERROR
        // only clears; Tango's own problem leaves the connection alone.
        let closing = OrigamiWebSocket.info([.error(OrigamiWebSocket.closedConnection), .connected])
        #expect(closing.connected == false && closing.error == OrigamiWebSocket.closedConnection)
        let problem = OrigamiWebSocket.info([.connected, .problem("x")])
        #expect(problem.connected == true && problem.error == "x")
        let clearing = OrigamiWebSocket.info([.error("")])
        #expect(clearing.connected == nil && clearing.error == "")
    }

    @Test func aSendIsBoundedAndRefusalsNeverPileUp() throws {
        // 300 rows: 256 go, the rest are refused in one answer.
        let rows = PatchNode(kind: "loop", inputs: ["count": .number(300)])
        let send = PatchNode(kind: OrigamiWebSocket.send, valueType: .text)
        let big = String(repeating: "A", count: (OrigamiWebSocket.largestMessage + 2) / 3 * 4 + 4)
        let bytes = PatchNode(kind: OrigamiWebSocket.sendRawData, inputs: ["message": .text("AAEC")])
        let rig = rig([send, bytes], extra: [rows], cables: [(PortRef(node: rows.id, port: "index"), PortRef(node: send.id, port: "message"))])
        rig.tick(2)
        let id = try #require(rig.socket)
        rig.runtime.update(webSocket: id, .connected)
        rig.tick()
        rig.tap()
        let sends = rig.sent.value.dropFirst()
        #expect(sends.count == WebSocketQueue.mostWaiting + 1)
        #expect(sends.first == WebSocketRequest(id: id, action: .send("0")))
        #expect(sends.contains(WebSocketRequest(id: id, action: .sendData(Data([0, 1, 2])))))
        rig.tick()
        #expect(rig.error == .text(OrigamiWebSocket.tooMuch))
        #expect(rig.connected == .bool(true))

        // A raw message over the host's 1 MB is refused before it is decoded.
        var document = rig.runtime.document
        document.graph.remove(rows.id)
        rig.runtime.update(document: document)
        rig.set(bytes.id, ["message": .text(big)])
        let count = rig.sent.value.count
        rig.tap()
        #expect(rig.sent.value.count == count + 1)
        rig.tick()
        #expect(rig.error == .text(OrigamiWebSocket.tooLarge))

        // A Send whose Connection names nothing leaves at most this frame's refusal behind,
        // however often what it names changes.
        let stray = PatchNode(kind: OrigamiWebSocket.send, inputs: ["message": .text("x")], valueType: .text)
        var strays = rig.runtime.document
        let touch = try #require(strays.graph.nodes.first { $0.kind == PatchKind.interaction })
        _ = strays.graph.add(stray)
        strays.graph.connect(from: PortRef(node: touch.id, port: "tap"), to: PortRef(node: stray.id, port: "send"))
        rig.runtime.update(document: strays)
        for index in 0..<5 {
            rig.set(stray.id, ["connection": .text("nowhere \(index)")])
            rig.tap()
            #expect(rig.runtime.webSockets.refusals.count <= 2)
        }
    }

    @Test func headersAreBoundedBeforeTheyAreMadeText() throws {
        // A value that shares one large string many times is refused before it is written out.
        let chunk = Value.text(String(repeating: "x", count: 1_000))
        let wide = Value.object(Dictionary(uniqueKeysWithValues: (0..<100).map { ("H\($0)", chunk) }))
        #expect(OrigamiWebSocket.headers(wide) == nil)
        #expect(OrigamiWebSocket.headers(.object(["A": .number(1)])) == ["A": "1"])
        #expect(OrigamiWebSocket.headers(.text("x")) == [:])

        let rig = rig(connect: ["headers": wide])
        rig.tick(3)
        #expect(rig.sent.value.isEmpty)
        #expect(rig.error == .text(OrigamiWebSocket.headersTooLarge))
        #expect(rig.connected == .bool(false))
        // No channel was made, so smaller headers connect after Connect turns off and on.
        rig.set(rig.connect, ["connect": .bool(false), "headers": .object(["A": .text("b")])])
        rig.tick(2)
        #expect(rig.error == .text(OrigamiWebSocket.alreadyDisconnected))
        rig.set(rig.connect, ["connect": .bool(true)])
        rig.tick()
        let id = try #require(rig.socket)
        #expect(rig.sent.value == [WebSocketRequest(id: id, action: .connect(url: "wss://chat.example/live", headers: ["A": "b"]))])
    }

    @Test func theWebSocketPatchStillReadsBinaryAsText() throws {
        let socket = PatchNode(kind: "webSocket", inputs: ["url": .text("wss://chat.example/live")])
        let runtime = Runtime(document: Document(screen: Layer(name: "Screen", kind: .screen), graph: Graph(nodes: [socket])))
        let sent = Box<[WebSocketRequest]>([])
        runtime.webSocketHandler = { sent.value.append($0) }
        runtime.tick(dt: frame)
        let id = try #require(sent.value.first?.id)
        runtime.update(webSocket: id, .connected)
        runtime.update(webSocket: id, .data(Data("hi".utf8)))
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(PortRef(node: socket.id, port: "text")) == .text("hi"))
    }
}
