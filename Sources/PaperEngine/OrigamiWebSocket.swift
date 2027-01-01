import Foundation
import PaperModel

// Origami's WebSocket Connection, Send and Receive (builtins 11007–11009,
// `builtin.webSocket.connect`, `.send` and `.receive`), adapted from Meta Platforms’
// web_socket_patches, DataChannelUtils, DataChannelManager and WebSocketDataChannel (Apache
// 2.0, see LICENSE-Origami). They do no I/O of their own: each socket goes through the
// WebSocket patch's `WebSocketBook` and `webSocketHandler`, so the host's rules (sockets
// off in pictures, a shared prototype's restrictions, refused addresses, the 16-socket
// limit) apply unchanged, and the host reports with `Runtime.update(webSocket:_:)`.

public enum OrigamiWebSocket {
    public static let connect = "origamiWebSocketConnect"
    public static let send = "origamiWebSocketSend"
    public static let sendRawData = "origamiWebSocketSendRawData"
    public static let receive = "origamiWebSocketReceive"
    public static let receiveRawData = "origamiWebSocketReceiveRawData"
    public static let kinds: Set<String> = [connect, send, sendRawData, receive, receiveRawData]

    /// The input that stands for the person's consent. Off, Connect opens nothing. An
    /// imported Connection always starts with it off, and no Origami port or cable reaches it.
    public static let consentPort = "allowConnections"
    /// What Error says while Connect is on and Allow Connections is off.
    public static let consentRefusal = "Connections are off. Turn on Allow Connections to connect."

    /// DataChannelManager::handleSendRequests: a send to a connection that is not open.
    public static let closedConnection = "Sent to a closed connection."
    /// DataChannelManager::handleConnectionRequest: a disconnect with no channel.
    public static let alreadyDisconnected = "Already disconnected."
    /// WebSocketDataChannel::connect: the client refused the address.
    public static let failedToConnect = "Failed to make connection."
    /// WebSocketDataChannel::connectionFailHandler with no reason.
    public static let connectionFailed = "Connection Failed"
    /// Raw Data travels on Tango's cables as Base64 text; text that is not is never sent.
    /// Tango's own, so it shows in Error without touching Connected.
    public static let notRawData = "Message is not Base64 raw data, so it was not sent."
    /// The largest message a Send sends, the host's largest (`PrototypeSockets.largestMessage`).
    public static let largestMessage = 1_000_000
    public static let tooLarge = "Message is larger than 1 MB, so it was not sent."
    /// What one Send sends in a frame at most: the WebSocket patch's waiting limits
    /// (`WebSocketQueue`), so a loop of large messages cannot queue without end.
    public static let tooMuch = "Too much to send in one frame: the rest was not sent."

    /// Whether a value's `Unstructured::asString` text fits in `remaining` bytes, counted
    /// before it is made: a short graph can build an exponentially large value by sharing.
    static func fits(_ value: Value, depth: Int = 0, remaining: inout Int) -> Bool {
        remaining -= 4
        guard depth <= 64, remaining >= 0 else { return false }
        switch OrigamiJSON.stored(value) {
        case let .object(fields):
            for (key, item) in fields {
                remaining -= key.utf8.count + 4
                guard fits(item, depth: depth + 1, remaining: &remaining) else { return false }
            }
        case let .array(items):
            for item in items where !fits(item, depth: depth + 1, remaining: &remaining) { return false }
        case let .text(text): remaining -= text.utf8.count
        default: remaining -= 24
        }
        return remaining >= 0
    }

    /// `connectionResponseInfo` (DataChannelUtils.cpp) over one frame's CONNECTION responses:
    /// the first with an error ends the batch and closes the connection; otherwise a
    /// connect or disconnect clears the error, and an ERROR without a reason only clears it.
    /// A Tango-only problem sets the error and leaves the connection as it is.
    static func info(_ responses: [OrigamiWebSocketResponse]) -> (connected: Bool?, error: String?) {
        var connected: Bool?
        var error: String?
        for response in responses {
            switch response {
            case let .disconnected(problem) where !problem.isEmpty:
                return (false, problem)
            case let .error(problem) where !problem.isEmpty:
                return (false, problem)
            case .connected:
                connected = true
                if error == nil { error = "" }
            case .disconnected:
                connected = false
                if error == nil { error = "" }
            case .error:
                error = ""
            case let .problem(problem):
                error = problem
            }
        }
        return (connected, error)
    }

    /// The most the handshake's headers may be as text, names and values together. Tango's
    /// own: a larger Headers value connects nothing.
    public static let largestHeaders = 64 * 1024
    public static let headersTooLarge = "Headers are larger than 64 KB, so nothing was connected."

    /// The handshake's headers: an object's values as `Unstructured::asString` gives them.
    /// Anything but an object sends none (AppleWebSocketClient reads `asMap()`). nil when
    /// they would be larger than `largestHeaders`, counted before any text is made.
    static func headers(_ value: Value) -> [String: String]? {
        guard case let .object(fields) = OrigamiJSON.stored(value) else { return [:] }
        var room = largestHeaders
        guard fits(value, remaining: &room) else { return nil }
        return fields.mapValues(OrigamiJSON.text)
    }

    /// WebSocketDataChannel::connectionMessageHandler: a text message that starts with `{`
    /// and ends with `}` is JSON (an empty map when it does not parse); any other is text.
    static func content(of text: String) -> OrigamiWebSocketLink.Content {
        guard text.hasPrefix("{"), text.hasSuffix("}") else { return .text(text) }
        return .json(Value.parseJSON(text) ?? .object([:]))
    }
}

/// A DataChannelResponse for the CONNECTION event.
enum OrigamiWebSocketResponse: Sendable, Hashable {
    case connected
    /// DISCONNECTED, with its reason (empty for a clean close).
    case disconnected(String)
    /// ERROR: something failed, with the connection as it was.
    case error(String)
    /// A message Tango could not send, with the connection as it is (`notRawData`).
    case problem(String)
}

/// One Origami connection's socket, kept by the runtime beside the WebSocket patches' own
/// (`WebSocketBook.links`) from the connect until the Connection closes it or goes away.
struct OrigamiWebSocketLink {
    enum Content {
        case text(String)
        case json(Value)
        /// A binary message: Tango's own, for Raw Data Receives only.
        case raw(Data)
    }

    struct Message {
        /// The frame whose Receive patches see it: the one after it came.
        var frame: Int
        var content: Content
        var size: Int
    }

    /// What the Connection's Connection output carries.
    let connection: String
    /// `IDataChannel::connected()`: the host said it opened, and not yet that it ended.
    var connected = false
    /// CONNECTION responses the Connection has not yet read.
    var responses: [OrigamiWebSocketResponse] = []
    /// RECEIVE responses, each for the Receive patches of one frame.
    var messages: [Message] = []
    private var bytes = 0

    init(connection: String) {
        self.connection = connection
    }

    /// Keeps a message for the next frame. A server faster than the frames, or a Viewer
    /// that is hidden, loses the oldest rather than filling memory, with the WebSocket
    /// patch's limits (`WebSocketQueue`).
    mutating func receive(_ content: Content, size: Int, frame: Int) {
        drop(before: frame)
        messages.append(Message(frame: frame, content: content, size: size))
        bytes += size
        while messages.count > 1, messages.count > WebSocketQueue.mostWaiting || bytes > WebSocketQueue.mostWaitingBytes {
            bytes -= messages.removeFirst().size
        }
    }

    /// Forgets messages every Receive has had its frame to read.
    mutating func drop(before frame: Int) {
        while let first = messages.first, first.frame < frame {
            bytes -= messages.removeFirst().size
        }
    }
}

/// What an Origami WebSocket Connection remembers, inside its `WebSocketState` (whose
/// `socket` is the open one, so deleting the patch or restarting closes it).
struct OrigamiWebSocketConnection: Sendable {
    /// What Connection carries: the same for this patch until the prototype starts over.
    let id: String
    /// WebSocketConnectPatchState's `inputConnectOn`: what was last asked of the channel.
    var connectOn = false
    /// DataChannelManager holds a channel for it: connected, connecting, or ended by the
    /// server or a failure, until Connect turns off.
    var channel = false
    /// Error shows the consent refusal.
    var refused = false
    /// Responses this patch's own requests made, read at its next turn as the host's are.
    var pending: [OrigamiWebSocketResponse] = []
}

/// What a Receive patch remembers: the connection it last read.
struct OrigamiWebSocketReceiveState: Sendable {
    var connection: String?
}

/// Sends to a connection that was not open, or that could not be sent, waiting for the
/// frame their Connection reads them.
struct OrigamiWebSocketRefusal {
    var frame: Int
    var responses: [OrigamiWebSocketResponse]
}

extension StandardPatches {
    static let origamiWebSocket: [PatchDefinition] = [
        PatchDefinition(
            kind: OrigamiWebSocket.connect,
            name: "Origami WebSocket Connection",
            category: .data,
            summary: "Connects to a ws or wss address while Connect and Allow Connections are on. Its Connection goes to WebSocket Send and Receive patches.",
            inputs: [
                PortSpec("connect", "Connect", .bool, .bool(false)),
                PortSpec("url", "URL", .text, .text("")),
                PortSpec("headers", "Headers", .json, .object([:])),
                PortSpec(OrigamiWebSocket.consentPort, "Allow Connections", .bool, .bool(false)),
            ],
            outputs: [
                PortSpec("connection", "Connection", .text),
                PortSpec("connected", "Connected", .bool),
                PortSpec("error", "Error", .text),
            ]
        ),
        PatchDefinition(
            kind: OrigamiWebSocket.send,
            name: "Origami WebSocket Send",
            category: .data,
            summary: "Sends Message on a WebSocket Connection each time Send pulses, as text or JSON.",
            inputs: [
                PortSpec("connection", "Connection", .text),
                PortSpec("send", "Send", .pulse),
                .generic("message", "Message", OrigamiJSON.undefined),
            ],
            genericTypes: [.json, .text]
        ),
        PatchDefinition(
            kind: OrigamiWebSocket.sendRawData,
            name: "Origami WebSocket Send Raw Data",
            category: .data,
            summary: "Sends Message's bytes, written as Base64, on a WebSocket Connection each time Send pulses.",
            inputs: [
                PortSpec("connection", "Connection", .text),
                PortSpec("send", "Send", .pulse),
                PortSpec("message", "Message", .text),
            ]
        ),
        PatchDefinition(
            kind: OrigamiWebSocket.receive,
            name: "Origami WebSocket Receive",
            category: .data,
            summary: "Outputs the messages a WebSocket Connection received since the last frame, as text or JSON.",
            inputs: [PortSpec("connection", "Connection", .text)],
            outputs: [.generic("message", "Message", OrigamiJSON.undefined), PortSpec("received", "Received", .pulse)],
            genericTypes: [.json, .text]
        ),
        PatchDefinition(
            kind: OrigamiWebSocket.receiveRawData,
            name: "Origami WebSocket Receive Raw Data",
            category: .data,
            summary: "Outputs the binary messages a WebSocket Connection received since the last frame, as Base64.",
            inputs: [PortSpec("connection", "Connection", .text)],
            outputs: [PortSpec("message", "Message", .text), PortSpec("received", "Received", .pulse)]
        ),
    ]
}

extension Runtime {
    /// Runs an Origami WebSocket patch for a frame. Returns whether a later frame needs to
    /// see what changed.
    func evaluateOrigamiWebSocket(_ kind: String, _ loops: [[Value]], _ ports: NodePorts,
                                  rows: inout [[Value]], states: inout [(any Sendable)?]) -> Bool {
        switch kind {
        case OrigamiWebSocket.connect:
            evaluateOrigamiConnection(loops, ports, rows: &rows, states: &states)
        case OrigamiWebSocket.send, OrigamiWebSocket.sendRawData:
            evaluateOrigamiSend(loops, ports, raw: kind == OrigamiWebSocket.sendRawData)
        case OrigamiWebSocket.receive, OrigamiWebSocket.receiveRawData:
            evaluateOrigamiReceive(loops, ports, raw: kind == OrigamiWebSocket.receiveRawData, rows: &rows, states: &states)
        default:
            false
        }
    }

    /// What the host reported about a socket an Origami Connection opened, as
    /// WebSocketDataChannel turns it into responses. Returns whether anything changed.
    func reportOrigami(webSocket id: UUID, _ event: WebSocketEvent) -> Bool {
        guard var link = webSockets.links[id] else { return false }
        switch event {
        case .connected:
            link.connected = true
            link.responses.append(.connected)
        case let .message(text):
            // Read by Receive patches in the frame after it came.
            link.receive(OrigamiWebSocket.content(of: text), size: text.utf8.count, frame: frameCount + 1)
        case let .data(bytes):
            // Origami's WebSocketDataChannel drops a binary message ("Unhandled binary
            // WebSocket message."). Tango hands it to Raw Data Receives only, as Base64, so
            // text and JSON Receives see exactly what Origami's would.
            link.receive(.raw(bytes), size: bytes.count, frame: frameCount + 1)
        case .closed:
            // connectionCloseHandler: a clean close says so only for an open connection.
            if link.connected { link.responses.append(.disconnected("")) }
            link.connected = false
        case let .failed(problem):
            // connectionCloseHandler once open; connectionFailHandler before, which has a
            // reason of its own for a failure without one.
            link.responses.append(.disconnected(link.connected || !problem.isEmpty ? problem : OrigamiWebSocket.connectionFailed))
            link.connected = false
        }
        webSockets.links[id] = link
        return true
    }

    /// WebSocketConnectPatch. Not lifted over loops: it reads the first value of each input
    /// and has one row. The first frame is skipped and the second looks at Connect, so a
    /// Connect held on at the start connects once the prototype is running.
    private func evaluateOrigamiConnection(_ loops: [[Value]], _ ports: NodePorts,
                                           rows: inout [[Value]], states: inout [(any Sendable)?]) -> Bool {
        // Inputs: connect, url, headers, allowConnections. Outputs: connection, connected, error.
        guard loops.count >= 4, ports.inputs.count >= 4, !rows.isEmpty, rows[0].count >= 3 else { return false }
        let inputs = zip(loops, ports.inputs).map { $0.first ?? $1.defaultValue }
        var state = states.first as? WebSocketState ?? WebSocketState()
        var connection = state.origami ?? OrigamiWebSocketConnection(id: UUID().uuidString)
        var row = rows[0]
        var changed = false
        func write(_ slot: Int, _ value: Value) {
            guard row[slot] != value else { return }
            row[slot] = value
            changed = true
        }
        write(0, .text(connection.id))

        // What came since this patch's last turn, read after its requests as Origami does.
        var responses = connection.pending
        connection.pending = []
        if let socket = state.socket, var link = webSockets.links[socket] {
            responses += link.responses
            link.responses = []
            link.drop(before: frameCount)
            webSockets.links[socket] = link
        }
        if let refusal = webSockets.refusals[connection.id], refusal.frame <= frameCount {
            webSockets.refusals[connection.id] = nil
            responses += refusal.responses
        }
        if !webSockets.refusals.isEmpty {
            // Refusals for a Connection that is gone are never read.
            webSockets.refusals = webSockets.refusals.filter { $0.value.frame >= frameCount }
        }

        var waits = false
        if frameCount <= 1 {
            waits = true
        } else {
            let connect = inputs[0].boolValue
            let allowed = inputs[3].boolValue
            let wanted = connect && allowed
            if wanted != connection.connectOn {
                connection.connectOn = wanted
                if wanted {
                    if let headers = OrigamiWebSocket.headers(inputs[2]) {
                        openOrigami(&connection, &state, url: inputs[1].textValue, headers: headers)
                    } else {
                        // Like a refused service: no channel, so a disconnect finds none.
                        connection.pending.append(.disconnected(OrigamiWebSocket.headersTooLarge))
                    }
                } else {
                    // Consent withdrawn closes without a word from the channel.
                    closeOrigami(&connection, &state, reporting: allowed)
                    if !allowed {
                        write(1, .bool(false))
                        responses = []
                        connection.pending = []
                    }
                }
            }
            let refused = connect && !allowed
            if refused {
                if !connection.refused {
                    write(1, .bool(false))
                    write(2, .text(OrigamiWebSocket.consentRefusal))
                }
                // Nothing the host said before consent was withdrawn replaces the reason.
                responses = []
                connection.pending = []
            } else if connection.refused, row[2] == .text(OrigamiWebSocket.consentRefusal) {
                write(2, .text(""))
            }
            connection.refused = refused
        }

        let info = OrigamiWebSocket.info(responses)
        if let connected = info.connected { write(1, .bool(connected)) }
        if let error = info.error { write(2, .text(error)) }

        rows = [row]
        state.origami = connection
        states = [state]
        return changed || waits || !connection.pending.isEmpty
    }

    /// DataChannelManager::handleConnectionRequest for CONNECT, then WebSocketDataChannel::connect.
    private func openOrigami(_ connection: inout OrigamiWebSocketConnection, _ state: inout WebSocketState,
                             url: String, headers: [String: String]) {
        // No way to open one, or too many open: no channel is made, as for a service
        // without a factory.
        guard let handler = webSockets.handler else {
            connection.pending.append(.disconnected(WebSocketBook.noHandler))
            return
        }
        guard webSockets.open.count < WebSocketBook.mostOpen else {
            connection.pending.append(.disconnected(WebSocketBook.tooMany))
            return
        }
        connection.channel = true
        // AppleWebSocketClient::connect refuses what NSURL cannot read; the channel stays.
        guard URL(string: url) != nil else {
            connection.pending.append(.disconnected(OrigamiWebSocket.failedToConnect))
            return
        }
        let id = UUID()
        state.socket = id
        webSockets.open.insert(id)
        webSockets.links[id] = OrigamiWebSocketLink(connection: connection.id)
        webSockets.connections[connection.id] = id
        handler(WebSocketRequest(id: id, action: .connect(url: url, headers: headers)))
    }

    /// DataChannelManager::handleConnectionRequest for DISCONNECT, then
    /// WebSocketDataChannel::disconnect, which reports only a connection that was open.
    private func closeOrigami(_ connection: inout OrigamiWebSocketConnection, _ state: inout WebSocketState, reporting: Bool) {
        guard connection.channel else {
            if reporting { connection.pending.append(.disconnected(OrigamiWebSocket.alreadyDisconnected)) }
            return
        }
        connection.channel = false
        guard let socket = state.socket else { return }
        let wasOpen = webSockets.links[socket]?.connected == true
        closeWebSocket(socket)
        state.socket = nil
        if reporting && wasOpen { connection.pending.append(.disconnected("")) }
    }

    /// WebSocketSendPatch: the first Connection only, and every row of Send and Message,
    /// each row whose Send pulses sending its own Message, in order. Returns whether a
    /// refusal waits for the Connection's next turn.
    private func evaluateOrigamiSend(_ loops: [[Value]], _ ports: NodePorts, raw: Bool) -> Bool {
        // Inputs: connection, send, message.
        guard loops.count >= 3, ports.inputs.count >= 3 else { return false }
        let connection = loops[0].first?.textValue ?? ""
        // No connection: nothing is sent, and there is nowhere to say so.
        guard !connection.isEmpty else { return false }
        let sends = loops[1], messages = loops[2]
        let count = sends.isEmpty || messages.isEmpty ? 0 : max(sends.count, messages.count)
        let json = ports.inputs[2].type == .json
        var actions: [WebSocketRequest.Action] = []
        var problems: [OrigamiWebSocketResponse] = []
        func refuse(_ words: String) {
            if !problems.contains(.problem(words)) { problems.append(.problem(words)) }
        }
        var budget = WebSocketQueue.mostWaitingBytes
        for index in 0..<count where sends[index % sends.count].pulseValue {
            guard actions.count < WebSocketQueue.mostWaiting else {
                refuse(OrigamiWebSocket.tooMuch)
                break
            }
            let message = messages[index % messages.count]
            let action: WebSocketRequest.Action
            let size: Int
            if raw {
                // Raw Data is Base64 text on a cable: its bytes go as one binary message.
                let text = message.textValue
                guard text.utf8.count <= (OrigamiWebSocket.largestMessage + 2) / 3 * 4 else {
                    refuse(OrigamiWebSocket.tooLarge)
                    continue
                }
                guard let bytes = text.isEmpty ? Data() : Data(base64Encoded: text) else {
                    refuse(OrigamiWebSocket.notRawData)
                    continue
                }
                guard bytes.count <= OrigamiWebSocket.largestMessage else {
                    refuse(OrigamiWebSocket.tooLarge)
                    continue
                }
                action = .sendData(bytes)
                size = bytes.count
            } else {
                // JSON goes as `Unstructured::asString`, a text message.
                var room = OrigamiWebSocket.largestMessage
                guard !json || OrigamiWebSocket.fits(message, remaining: &room) else {
                    refuse(OrigamiWebSocket.tooLarge)
                    continue
                }
                let text = json ? OrigamiJSON.text(message) : message.textValue
                guard text.utf8.count <= OrigamiWebSocket.largestMessage else {
                    refuse(OrigamiWebSocket.tooLarge)
                    continue
                }
                action = .send(text)
                size = text.utf8.count
            }
            guard size <= budget else {
                refuse(OrigamiWebSocket.tooMuch)
                break
            }
            budget -= size
            actions.append(action)
        }
        guard !actions.isEmpty || !problems.isEmpty else { return false }
        let closed = OrigamiWebSocketResponse.error(OrigamiWebSocket.closedConnection)
        if !actions.isEmpty {
            if let socket = webSockets.connections[connection], webSockets.open.contains(socket),
               webSockets.links[socket]?.connected == true, let handler = webSockets.handler {
                for action in actions { handler(WebSocketRequest(id: socket, action: action)) }
            } else {
                problems.insert(closed, at: 0)
            }
        }
        guard !problems.isEmpty else { return false }
        // Read by the Connection next frame, as the channel's answers are. The frame's sends
        // to a closed connection get one answer however many there were
        // (DataChannelManager::handleSendRequests).
        let frame = frameCount + 1
        // Only this frame's and the next's can still be read, so a Connection text that
        // changes every frame, or names no Connection, never piles up.
        if !webSockets.refusals.isEmpty {
            webSockets.refusals = webSockets.refusals.filter { $0.value.frame >= frameCount }
        }
        var refusal = webSockets.refusals[connection].flatMap { $0.frame == frame ? $0 : nil }
            ?? OrigamiWebSocketRefusal(frame: frame, responses: [])
        for problem in problems where !refusal.responses.contains(problem) {
            refusal.responses.append(problem)
        }
        webSockets.refusals[connection] = refusal
        return true
    }

    /// WebSocketReceivePatch: the first Connection only. Each frame a message came, Message
    /// holds every one that came, a row each, and Received pulses on each row; otherwise
    /// it keeps the last. An emptied Connection clears it.
    private func evaluateOrigamiReceive(_ loops: [[Value]], _ ports: NodePorts, raw: Bool,
                                        rows: inout [[Value]], states: inout [(any Sendable)?]) -> Bool {
        // Input: connection. Outputs: message, received.
        guard ports.outputs.count >= 2 else { return false }
        let connection = loops.first?.first?.textValue ?? ""
        var state = states.first as? OrigamiWebSocketReceiveState ?? OrigamiWebSocketReceiveState()
        var changed = false
        if state.connection != connection {
            state.connection = connection
            let empty = [ports.outputs.map(\.defaultValue)]
            if connection.isEmpty, rows != empty {
                rows = empty
                changed = true
            }
        }
        states = [state]
        guard !connection.isEmpty, let socket = webSockets.connections[connection],
              let link = webSockets.links[socket] else { return changed }
        let json = !raw && ports.outputs[0].type == .json
        var arrived: [Value] = []
        for message in link.messages where message.frame == frameCount {
            switch message.content {
            case let .text(text) where !raw && !json: arrived.append(.text(text))
            case let .json(value) where json: arrived.append(value)
            case let .raw(bytes) where raw: arrived.append(.text(bytes.base64EncodedString()))
            default: break
            }
        }
        guard !arrived.isEmpty else { return changed }
        rows = arrived.map { [$0, .pulse(true)] }
        return true
    }
}
