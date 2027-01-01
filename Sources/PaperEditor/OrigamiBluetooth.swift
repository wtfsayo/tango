import PaperModel
import PaperEngine

// Origami's Bluetooth Manager, Device, Send and Receive (builtins 11010–11013,
// `builtin.bluetooth.manager`, `.device`, `.send` and `.receive`) become the editable
// `origamiBluetooth…` patches. Ports are matched by the tags in bluetooth_patches.h, then by
// their names, then by their order in its prototypes for a document without either. Send
// and Receive take their type from Message (`is_bluetooth`): Text, the default, or Raw
// Data, which has a patch of its own. Nothing imported can allow anything: the radio runs
// only once the person allows device input in a visible Viewer, and each write asks again.
nonisolated extension OrigamiGraph {
    private static let bluetoothPrototypes: [UInt64: String] = [
        11010: "builtin.bluetooth.manager", 11011: "builtin.bluetooth.device",
        11012: "builtin.bluetooth.send", 11013: "builtin.bluetooth.receive",
    ]
    /// Ports by tag, with their names, in each prototype's order.
    private static let bluetoothInputs: [UInt64: [(tag: UInt64, name: String, port: String)]] = [
        11010: [(101, "Scan", "scan")],
        11011: [(101, "Connect", "connect"), (102, "Device UUID", "device")],
        11012: [(101, "Connection", "connection"), (102, "Characteristic", "characteristic"),
                (103, "Send", "send"), (104, "Message", "message")],
        11013: [(101, "Connection", "connection"), (102, "Characteristic", "characteristic")],
    ]
    private static let bluetoothOutputs: [UInt64: [(tag: UInt64, name: String, port: String)]] = [
        11010: [(201, "Scanning", "scanning"), (202, "Status", "status"), (203, "Devices", "devices")],
        11011: [(201, "Connection", "connection"), (203, "Connected", "connected"), (202, "Error", "error")],
        11012: [],
        11013: [(201, "Message", "message")],
    ]

    /// The Bluetooth builtin a patch is, saved by number or by prototype.
    private func bluetoothBuiltin(_ source: SourcePatch) -> UInt64? {
        if Self.bluetoothPrototypes[source.builtin] != nil { return source.builtin }
        guard source.builtin == 0 else { return nil }
        return Self.bluetoothPrototypes.first { $0.value == source.prototype }?.key
    }

    func handlesBluetooth(_ source: SourcePatch) -> Bool {
        bluetoothBuiltin(source) != nil
    }

    private static func bluetoothEntry(_ port: SourcePort, at index: Int,
                                       in entries: [(tag: UInt64, name: String, port: String)]) -> (tag: UInt64, name: String, port: String)? {
        if port.tag != 0 { return entries.first { $0.tag == port.tag } }
        if !port.name.isEmpty { return entries.first { $0.name == port.name } }
        return entries.indices.contains(index) ? entries[index] : nil
    }

    mutating func prepareBluetooth() throws {
        let registry = PatchRegistry.standard
        for id in patchOrder {
            guard let source = patches[id], let builtin = bluetoothBuiltin(source),
                  let inputs = Self.bluetoothInputs[builtin], let outputs = Self.bluetoothOutputs[builtin] else { continue }
            let role = ["Manager", "Device", "Send", "Receive"][Int(builtin - 11010)]
            let title = source.name.isEmpty ? "Bluetooth " + role : source.name

            var kind = builtin == 11010 ? OrigamiBluetooth.manager : OrigamiBluetooth.device
            var raw = false
            if builtin == 11012 || builtin == 11013 {
                let side = builtin == 11012 ? source.inputs : source.outputs
                let entries = builtin == 11012 ? inputs : outputs
                let message = side.enumerated().first { Self.bluetoothEntry($1, at: $0, in: entries)?.port == "message" }?.element
                switch message?.type {
                case nil, 11?: raw = false
                case 28?: raw = true
                default:
                    warnings.append("“\(title)” has a type Origami’s Bluetooth \(role) doesn’t support and was omitted.")
                    continue
                }
                kind = builtin == 11012 ? (raw ? OrigamiBluetooth.sendRawData : OrigamiBluetooth.send)
                    : (raw ? OrigamiBluetooth.receiveRawData : OrigamiBluetooth.receive)
            }
            var node = PatchNode(kind: kind, position: source.position ?? .zero, name: source.name.isEmpty ? nil : source.name)
            let native = registry.ports(for: node)

            var mapped: [UInt64: String] = [:]
            for (index, port) in source.inputs.enumerated() {
                guard let key = Self.bluetoothEntry(port, at: index, in: inputs)?.port, let type = native.input(key)?.type else { continue }
                mapped[port.id] = key
                let literal: Value?
                switch key {
                case "connection", "send":
                    // A Connection is what a Bluetooth Device's cable brings; a pulse is never stored.
                    continue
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
                if let key = Self.bluetoothEntry(port, at: index, in: outputs)?.port { mapped[port.id] = key }
            }
            nodes[id] = node
            ports[id] = mapped
        }
    }
}
