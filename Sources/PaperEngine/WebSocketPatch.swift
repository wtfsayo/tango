import Foundation
import PaperModel

// The WebSocket patch (spec 7.6). Like Network Request, the runtime does no I/O: the patch
// asks its host to connect, send and close with `Runtime.webSocketHandler`, and the host
// reports what happened with `Runtime.update(webSocket:_:)`.

/// What a WebSocket patch wants done with its socket.
public struct WebSocketRequest: Sendable, Hashable {
    public enum Action: Sendable, Hashable {
        /// Open a socket to `url`, a ws or wss address, with `headers` on the handshake.
        case connect(url: String, headers: [String: String])
        /// Send a text message on it.
        case send(String)
        /// Send a binary message on it.
        case sendData(Data)
        /// Close it. Nothing more is reported for it.
        case close
    }

    /// The socket: the same for everything done with it, new for each connect.
    public let id: UUID
    public let action: Action

    public init(id: UUID, action: Action) {
        self.id = id
        self.action = action
    }
}

/// What the host reports about a socket.
public enum WebSocketEvent: Sendable, Hashable {
    case connected
    /// A text message came.
    case message(String)
    /// A binary message came. The WebSocket patch reads its bytes as UTF-8; of the Origami
    /// WebSocket Receives, only Raw Data ones see it, as Base64.
    case data(Data)
    /// The server closed the socket.
    case closed
    /// It could not connect, or it broke.
    case failed(String)
}

/// The sockets WebSocket patches have asked for, kept by the runtime.
struct WebSocketBook {
    var handler: ((WebSocketRequest) -> Void)?
    /// Sockets the host has not said are closed. Reports about any other are ignored.
    var open: Set<UUID> = []
    /// What the host reported, by socket, handed to the patch at its next turns.
    var events: [UUID: WebSocketQueue] = [:]
    /// Origami WebSocket Connections' sockets (`OrigamiWebSocket`), by socket, from the
    /// connect until their Connection closes them. What the host reports for these goes
    /// here rather than to `events`.
    var links: [UUID: OrigamiWebSocketLink] = [:]
    /// The socket of each Origami connection, by the text its Connection output carries.
    var connections: [String: UUID] = [:]
    /// What Origami WebSocket Sends could not send, by connection, for its Connection.
    var refusals: [String: OrigamiWebSocketRefusal] = [:]

    /// Sockets a document may have open or opening at once, so components or many patches
    /// connecting on start cannot open without end.
    static let mostOpen = 16
    static let tooMany = "Only \(mostOpen) WebSockets can be open at once."
    /// What a socket asked of a runtime with no `webSocketHandler` reports.
    static let noHandler = "This player cannot open WebSockets."
}

/// What the host reported about one socket, waiting for its patch to take it a frame at a
/// time. A server faster than the frames, or a Viewer that is hidden, loses the oldest
/// messages rather than filling memory; the newest event, which is the close or failure
/// when there is one, is always kept.
struct WebSocketQueue {
    private(set) var events: [WebSocketEvent] = []
    private var bytes = 0

    static let mostWaiting = 256
    static let mostWaitingBytes = 4_000_000

    var isEmpty: Bool { events.isEmpty }

    mutating func append(_ event: WebSocketEvent) {
        events.append(event)
        bytes += Self.size(of: event)
        while events.count > 1, events.count > Self.mostWaiting || bytes > Self.mostWaitingBytes {
            bytes -= Self.size(of: events.removeFirst())
        }
    }

    mutating func next() -> WebSocketEvent? {
        guard !events.isEmpty else { return nil }
        let event = events.removeFirst()
        bytes -= Self.size(of: event)
        return event
    }

    private static func size(of event: WebSocketEvent) -> Int {
        switch event {
        case let .message(text): text.utf8.count
        case let .data(bytes): bytes.count
        case .connected, .closed, .failed: 0
        }
    }
}

/// What a WebSocket patch remembers between frames.
struct WebSocketState: Sendable {
    var socket: UUID?
    var started = false
    /// An Origami WebSocket Connection's own state; nil for a WebSocket patch.
    var origami: OrigamiWebSocketConnection?
}

extension StandardPatches {
    static let webSocket = PatchDefinition(
        kind: "webSocket",
        name: "WebSocket",
        category: .data,
        summary: "Keeps a connection open to a ws or wss address, sends Message when Send pulses, and outputs each message that comes, as JSON when it is JSON. Connected and Error show how the connection is.",
        inputs: [
            PortSpec("url", "URL", .text),
            PortSpec("message", "Message", .text),
            PortSpec("send", "Send", .pulse),
            PortSpec("connect", "Connect", .pulse),
            PortSpec("auto", "Connect on Start", .bool, .bool(true)),
            PortSpec("close", "Close", .pulse),
            PortSpec("headers", "Headers", .text),
        ],
        outputs: [
            PortSpec("connecting", "Connecting", .bool),
            PortSpec("connected", "Connected", .bool),
            PortSpec("lastMessage", "Last Message", .json),
            PortSpec("text", "Text", .text),
            PortSpec("received", "Received", .pulse),
            PortSpec("failed", "Failed", .pulse),
            PortSpec("error", "Error", .text),
        ]
    )
}

extension Runtime {
    /// Opens, sends on and closes WebSocket patches' sockets. Without one, they fail.
    public var webSocketHandler: ((WebSocketRequest) -> Void)? {
        get { webSockets.handler }
        set { webSockets.handler = newValue }
    }

    /// Reports what happened to a socket passed to `webSocketHandler`. The host should then
    /// tick the runtime again.
    public func update(webSocket id: UUID, _ event: WebSocketEvent) {
        guard webSockets.open.contains(id) else { return }
        switch event {
        case .closed, .failed: webSockets.open.remove(id)
        case .connected, .message, .data: break
        }
        if webSockets.links[id] != nil {
            if reportOrigami(webSocket: id, event) { setNeedsFrame() }
            return
        }
        webSockets.events[id, default: WebSocketQueue()].append(event)
        setNeedsFrame()
    }

    /// Sockets still open: for tests.
    var openWebSocketCount: Int { webSockets.open.count }

    /// Closes a socket and forgets what came for it.
    func closeWebSocket(_ id: UUID) {
        let handler = webSockets.handler
        if webSockets.open.remove(id) != nil { handler?(WebSocketRequest(id: id, action: .close)) }
        webSockets.events[id] = nil
        if let link = webSockets.links.removeValue(forKey: id), webSockets.connections[link.connection] == id {
            webSockets.connections[link.connection] = nil
        }
    }

    /// Closes every socket, as `restart()` does.
    func closeWebSockets() {
        for id in webSockets.open { closeWebSocket(id) }
        webSockets.events = [:]
        webSockets.links = [:]
        webSockets.connections = [:]
        webSockets.refusals = [:]
    }

    /// Runs a WebSocket patch for a frame. Like Network Request it is not lifted over loops:
    /// it reads the first value of each input and has one row. A message is handed over a
    /// frame at a time, so a Received cabled to a counter or a list sees every one. What the
    /// host reported is taken before Send is looked at, so one frame never shows both an open
    /// socket and "not open". Returns whether a later frame needs to see what changed.
    func evaluateWebSocket(_ loops: [[Value]], _ ports: [Port], rows: inout [[Value]], states: inout [(any Sendable)?]) -> Bool {
        // Inputs: url, message, send, connect, auto, close, headers.
        // Outputs: connecting, connected, lastMessage, text, received, failed, error.
        let inputs = zip(loops, ports).map { $0.first ?? $1.defaultValue }
        guard !rows.isEmpty, inputs.count >= 7 else { return false }
        var state = states.first as? WebSocketState ?? WebSocketState()
        var row = rows[0]
        var changed = false
        func fail(_ problem: String) {
            row[0] = .bool(false)
            row[1] = .bool(false)
            row[5] = .pulse(true)
            row[6] = .text(problem)
            changed = true
        }
        func receive(_ text: String) {
            row[0] = .bool(false)
            row[1] = .bool(true)
            row[2] = Value.parseJSON(text) ?? .text(text)
            row[3] = .text(text)
            row[4] = .pulse(true)
        }

        if inputs[5].pulseValue, let socket = state.socket {
            closeWebSocket(socket)
            state.socket = nil
            row[0] = .bool(false)
            row[1] = .bool(false)
            changed = true
        }
        let url = inputs[0].textValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // Connect on Start waits until it is on and has a URL; a manual Connect counts as
        // started too so toggling Connect on Start on later does not replace an open socket.
        if inputs[3].pulseValue || (!state.started && inputs[4].boolValue), !url.isEmpty {
            state.started = true
            if let socket = state.socket { closeWebSocket(socket) }
            let id = UUID()
            state.socket = id
            row[0] = .bool(true)
            row[1] = .bool(false)
            row[6] = .text("")
            changed = true
            if let handler = webSockets.handler, webSockets.open.count < WebSocketBook.mostOpen {
                webSockets.open.insert(id)
                var headers: [String: String] = [:]
                for field in NetworkRequest.fields(inputs[6].textValue, separator: ":", splitsOnAmpersand: false) {
                    headers[field.name] = field.value
                }
                handler(WebSocketRequest(id: id, action: .connect(url: url, headers: headers)))
            } else {
                state.socket = nil
                fail(webSockets.handler == nil ? WebSocketBook.noHandler : WebSocketBook.tooMany)
            }
        }

        if let socket = state.socket, var waiting = webSockets.events.removeValue(forKey: socket) {
            taking: while let event = waiting.next() {
                switch event {
                case .connected:
                    row[0] = .bool(false)
                    row[1] = .bool(true)
                case let .message(text):
                    receive(text)
                    break taking
                case let .data(bytes):
                    receive(String(decoding: bytes, as: UTF8.self))
                    break taking
                case .closed:
                    state.socket = nil
                    row[0] = .bool(false)
                    row[1] = .bool(false)
                    break taking
                case let .failed(problem):
                    state.socket = nil
                    fail(problem)
                    break taking
                }
            }
            if !waiting.isEmpty, state.socket != nil { webSockets.events[socket] = waiting }
            changed = true
        }

        // An empty Message is never sent. A socket the host has closed while what it reported
        // still waits takes nothing: that close or failure shows in a later frame.
        let message = inputs[1].textValue
        if inputs[2].pulseValue, !message.isEmpty {
            if let socket = state.socket {
                if webSockets.open.contains(socket) { webSockets.handler?(WebSocketRequest(id: socket, action: .send(message))) }
            } else {
                fail("The WebSocket is not open.")
            }
        }
        rows[0] = row
        states = [state]
        return changed
    }
}
