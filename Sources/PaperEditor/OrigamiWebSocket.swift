import PaperModel
import PaperEngine

// Origami's WebSocket Connection, Send and Receive (builtins 11007–11009,
// `builtin.webSocket.connect`, `.send` and `.receive`) become the editable
// `origamiWebSocket…` patches (spec 7.6). Ports are matched by the tags in
// web_socket_patches.h, then by their names, then by their order in its prototypes for a
// document without either. Send and Receive take their type from Message: JSON (the
// default), Text, or Raw Data, which has a patch of its own. Allow Connections is not an
// Origami port: it is always written off, so opening an imported document never connects
// until the person turns it on.
nonisolated extension OrigamiGraph {
    private static let webSocketPrototypes: [UInt64: String] = [
        11007: "builtin.webSocket.connect", 11008: "builtin.webSocket.send", 11009: "builtin.webSocket.receive",
    ]
    /// Ports by tag, with their names, in each prototype's order.
    private static let webSocketInputs: [UInt64: [(tag: UInt64, name: String, port: String)]] = [
        11007: [(101, "Connect", "connect"), (102, "URL", "url"), (103, "Headers", "headers")],
        11008: [(101, "Connection", "connection"), (102, "Send", "send"), (103, "Message", "message")],
        11009: [(101, "Connection", "connection")],
    ]
    private static let webSocketOutputs: [UInt64: [(tag: UInt64, name: String, port: String)]] = [
        11007: [(201, "Connection", "connection"), (203, "Connected", "connected"), (202, "Error", "error")],
        11008: [],
        11009: [(201, "Message", "message")],
    ]

    /// The WebSocket builtin a patch is, saved by number or by prototype.
    private func webSocketBuiltin(_ source: SourcePatch) -> UInt64? {
        if Self.webSocketPrototypes[source.builtin] != nil { return source.builtin }
        guard source.builtin == 0 else { return nil }
        return Self.webSocketPrototypes.first { $0.value == source.prototype }?.key
    }

    func handlesWebSocket(_ source: SourcePatch) -> Bool {
        webSocketBuiltin(source) != nil
    }

    /// The port an entry stands for: by tag, else by name, else by position for a port
    /// with neither.
    private static func webSocketEntry(_ port: SourcePort, at index: Int,
                                       in entries: [(tag: UInt64, name: String, port: String)]) -> (tag: UInt64, name: String, port: String)? {
        if port.tag != 0 { return entries.first { $0.tag == port.tag } }
        if !port.name.isEmpty { return entries.first { $0.name == port.name } }
        return entries.indices.contains(index) ? entries[index] : nil
    }

    mutating func prepareWebSocket() throws {
        let registry = PatchRegistry.standard
        for id in patchOrder {
            guard let source = patches[id], let builtin = webSocketBuiltin(source),
                  let inputs = Self.webSocketInputs[builtin], let outputs = Self.webSocketOutputs[builtin] else { continue }
            let role = builtin == 11007 ? "Connection" : builtin == 11008 ? "Send" : "Receive"
            let title = source.name.isEmpty ? "WebSocket " + role : source.name

            // Send's Message input or Receive's Message output carries the patch's type
            // (`is_websocket`): JSON, Text or Raw Data.
            var kind = OrigamiWebSocket.connect
            var valueType: PortType?
            var raw = false
            if builtin != 11007 {
                let side = builtin == 11008 ? source.inputs : source.outputs
                let entries = builtin == 11008 ? inputs : outputs
                let message = side.enumerated().first { Self.webSocketEntry($1, at: $0, in: entries)?.port == "message" }?.element
                switch message?.type {
                case nil, 13?: valueType = .json
                case 11?: valueType = .text
                case 28?: raw = true
                default:
                    warnings.append("“\(title)” has a type Origami’s WebSocket \(role) doesn’t support and was omitted.")
                    continue
                }
                kind = builtin == 11008 ? (raw ? OrigamiWebSocket.sendRawData : OrigamiWebSocket.send)
                    : (raw ? OrigamiWebSocket.receiveRawData : OrigamiWebSocket.receive)
            }
            var node = PatchNode(kind: kind, position: source.position ?? .zero, name: source.name.isEmpty ? nil : source.name)
            if let valueType { node.valueType = valueType }
            let native = registry.ports(for: node)

            var mapped: [UInt64: String] = [:]
            for (index, port) in source.inputs.enumerated() {
                guard let key = Self.webSocketEntry(port, at: index, in: inputs)?.port, let type = native.input(key)?.type else { continue }
                mapped[port.id] = key
                let literal: Value?
                switch key {
                case "connection", "send":
                    // A Connection is whatever a WebSocket Connection's cable brings, and a
                    // pulse is never stored.
                    continue
                case "headers":
                    literal = try jsonLiteral(port)
                case "message" where valueType == .json:
                    literal = try jsonLiteral(port)
                case "message" where raw:
                    if let stored = valueTables[port.id] ?? port.defaultTable, try buffer.scalar(stored, 0, 1) == 28,
                       let data = try buffer.table(stored, 19), let bytes = try buffer.table(data, 0),
                       try buffer.uint(bytes, 4) > UInt64(OrigamiBase64Type.byteLimit) {
                        warnings.append("“\(title)” holds raw data over 4 MiB. Its Message was left empty.")
                        continue
                    }
                    literal = try scalarLiteral(port, builtin: builtin)?.coerced(to: .text)
                default:
                    literal = (values[port.id] ?? port.defaultValue)?.coerced(to: type)
                }
                if let literal {
                    node.inputs[key] = literal
                } else if values[port.id] != nil || valueTables[port.id] != nil {
                    warnings.append("“\(title)” has an unsupported \(port.name.isEmpty ? key : port.name) value. Tango’s default was used.")
                }
            }
            for (index, port) in source.outputs.enumerated() {
                if let key = Self.webSocketEntry(port, at: index, in: outputs)?.port { mapped[port.id] = key }
            }
            if builtin == 11007 {
                // Consent stays with the person: nothing imported switches it on.
                node.inputs[OrigamiWebSocket.consentPort] = .bool(false)
            }
            nodes[id] = node
            ports[id] = mapped
        }
    }
}
