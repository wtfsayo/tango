import Foundation
import PaperModel

// Origami's Bluetooth Manager, Device, Send and Receive (builtins 11010–11013,
// `builtin.bluetooth.manager`, `.device`, `.send` and `.receive`), adapted from Meta
// Platforms’ bluetooth_patches, BluetoothDataChannel, DataChannelManager and
// DataChannelUtils (Apache 2.0, see LICENSE-Origami). They do no I/O of their own: after
// each frame the host takes what they ask for (`takeOrigamiBluetooth`) and reports back
// with `update(origamiBluetooth:)`. Whether the radio runs at all, and whether a write
// goes out, is the person's answer at the host (`PrototypeHardware`,
// `OrigamiBluetoothHost`): no port, value or file grants either.

public enum OrigamiBluetooth {
    public static let manager = "origamiBluetoothManager"
    public static let device = "origamiBluetoothDevice"
    public static let send = "origamiBluetoothSend"
    public static let sendRawData = "origamiBluetoothSendRawData"
    public static let receive = "origamiBluetoothReceive"
    public static let receiveRawData = "origamiBluetoothReceiveRawData"
    public static let kinds: Set<String> = [manager, device, send, sendRawData, receive, receiveRawData]

    /// BluetoothEnums.fbs BTServiceStatus, Status's options.
    public static let statusNames = ["UNKNOWN", "UNSUPPORTED", "UNAUTHORIZED", "DISABLED", "ENABLED"]
    public static let unauthorized = 2
    public static let enabled = 4

    /// BluetoothDataChannel.cpp BTErrorFromStatus: why a connect failed. UNAUTHORIZED names
    /// Tango, where Origami's names Origami.
    public static func error(forStatus status: Int) -> String {
        switch status {
        case 1: "This device does not support Bluetooth."
        case 2: "You need to grant Tango permission to access Bluetooth."
        case 3: "Bluetooth is turned off."
        case 4: ""
        default: "Unknown error."
        }
    }

    /// DataChannelManager::handleSendRequests and handleSubscribeRequest, and a disconnect
    /// with no channel (handleConnectionRequest).
    public static let closedConnection = OrigamiWebSocket.closedConnection
    public static let closedSubscription = "Subscribe to a closed connection."
    public static let alreadyDisconnected = OrigamiWebSocket.alreadyDisconnected

    // Tango's own limits and refusals. Each shows in the Device's Error without changing
    // Connected, as a WebSocket's `problem` does.
    /// The longest attribute value Bluetooth LE carries.
    public static let largestMessage = 512
    public static let tooLarge = "Message is larger than 512 bytes, so it was not sent."
    public static let notRawData = OrigamiWebSocket.notRawData
    public static let mostWrites = 16
    public static let tooMuch = "Too much to send in one frame: the rest was not sent."
    /// Devices with a channel at once; another Connect gets no channel, as an unsupported
    /// service does.
    public static let mostDevices = 16
    public static let tooMany = "Too many Bluetooth Devices are connecting: at most 16 can."
    /// The person said no to writing this characteristic of this device.
    public static let writeRefused = "Sending to this characteristic was not allowed."
    /// Discovered devices Devices lists at most.
    public static let mostListed = 128
    /// Device and characteristic identifiers longer than this name nothing a radio has.
    static let longestIdentifier = 64
    static let mostWaiting = 256
    static let mostWaitingBytes = 256 * 1024
    static let mostCommands = 256

    static func identifier(_ value: Value) -> String {
        let text = value.textValue
        return text.utf8.count <= longestIdentifier ? text : ""
    }
}

/// One discovered device, as BTPeripheralModel describes it.
public struct OrigamiBluetoothPeripheral: Sendable, Equatable {
    public var identifier: String
    public var name: String
    public var rssi: Double
    public var isConnected: Bool
    public var isConnectable: Bool
    public var txPower: Double
    /// Advertised service UUIDs.
    public var services: [String]

    public init(identifier: String, name: String, rssi: Double, isConnected: Bool, isConnectable: Bool,
                txPower: Double, services: [String]) {
        self.identifier = identifier
        self.name = name
        self.rssi = rssi
        self.isConnected = isConnected
        self.isConnectable = isConnectable
        self.txPower = txPower
        self.services = services
    }

    /// bluetooth_patches.cpp peripheralsToUnstructured.
    var json: Value {
        .object([
            "identifier": .text(identifier), "name": .text(name), "rssi": .number(rssi.clampedFinite),
            "isConnected": .bool(isConnected), "isConnectable": .bool(isConnectable),
            "txPower": .number(txPower.clampedFinite),
            "services": .array(services.map { .object(["identifier": .text($0)]) }),
        ])
    }
}

/// What the host says. `attempt` is the one the runtime handed it with the link, so a
/// report about a connection that was since closed and opened again is dropped.
public enum OrigamiBluetoothReport: Sendable, Equatable {
    case manager(status: Int, scanning: Bool, devices: [OrigamiBluetoothPeripheral])
    case connected(connection: String, attempt: Int)
    case disconnected(connection: String, attempt: Int, error: String)
    /// A Tango refusal (a write the person declined, one the device cannot take).
    case problem(connection: String, attempt: Int, message: String)
    case received(connection: String, attempt: Int, characteristic: String, data: Data)
}

/// What the patches asked for in the frame just run.
public struct OrigamiBluetoothSync: Sendable, Equatable {
    public struct Link: Sendable, Hashable {
        /// Device UUID, as Connect read it when it turned on.
        public var device: String
        public var attempt: Int

        public init(device: String, attempt: Int) {
            self.device = device
            self.attempt = attempt
        }
    }

    public enum Command: Sendable, Equatable {
        case subscribe(connection: String, attempt: Int, characteristic: String)
        case write(connection: String, attempt: Int, characteristic: String, data: Data)
    }

    /// A Manager had Scan on this frame.
    public var scan = false
    /// Channels by connection: Connect turned on and has not turned off.
    public var links: [String: Link] = [:]
    public var commands: [Command] = []

    public init(scan: Bool = false, links: [String: Link] = [:], commands: [Command] = []) {
        self.scan = scan
        self.links = links
        self.commands = commands
    }

    public var isIdle: Bool { !scan && links.isEmpty }
}

/// The runtime's side of the Bluetooth data channels.
struct OrigamiBluetoothBook {
    struct Link {
        var device: String
        var attempt: Int
        /// `BluetoothDataChannel::connected()`: the host said so, and not yet otherwise.
        var connected = false
    }

    struct Message {
        var frame: Int
        var characteristic: String
        var data: Data
    }

    /// One Device's connection, kept while the Device runs.
    struct Channel {
        /// The last frame its Device ran.
        var frame: Int
        var link: Link?
        /// CONNECTION responses and the frame from which its Device reads them.
        var incoming: [(frame: Int, response: OrigamiWebSocketResponse)] = []
        /// What its Device read on `heardFrame`, which its Receives read too.
        var heard: [OrigamiWebSocketResponse] = []
        var heardFrame = -1
        /// RECEIVE responses, for the Receives of one frame.
        var messages: [Message] = []
        var bytes = 0

        mutating func hear(_ response: OrigamiWebSocketResponse, from frame: Int) {
            if incoming.count >= OrigamiBluetooth.mostWaiting { incoming.removeFirst() }
            incoming.append((frame, response))
        }

        mutating func drop(before frame: Int) {
            while let first = messages.first, first.frame < frame {
                bytes -= messages.removeFirst().data.count
            }
        }
    }

    var channels: [String: Channel] = [:]
    var sweptFrame = -1
    var scanFrame = -1
    var status = 0
    var scanning = false
    var devices: Value = .array([])
    var commands: [OrigamiBluetoothSync.Command] = []
    var attempts = 0

    /// DataChannelManager::restart: every channel goes; what the host knows of the radio stays.
    mutating func restart() {
        channels = [:]
        sweptFrame = -1
        scanFrame = -1
        commands = []
    }

    mutating func command(_ command: OrigamiBluetoothSync.Command) {
        guard commands.count < OrigamiBluetooth.mostCommands else { return }
        commands.append(command)
    }
}

struct OrigamiBluetoothManagerState: Sendable {
    var scan: Bool?
}

struct OrigamiBluetoothDeviceState: Sendable {
    /// What Connection carries: the same for this patch until the prototype starts over.
    let id: String
    /// BTDevicePatchState's `inputConnectOn`.
    var connectOn = false
    /// Responses this patch's own requests made, read at its next turn.
    var pending: [OrigamiWebSocketResponse] = []
}

struct OrigamiBluetoothReceiveState: Sendable {
    var connection: String?
    var characteristic: String?
    /// BTReceivePatchState's `isDeviceConnected`.
    var connected = false
}

extension StandardPatches {
    static let origamiBluetooth: [PatchDefinition] = [
        PatchDefinition(
            kind: OrigamiBluetooth.manager, name: "Origami Bluetooth Manager", category: .data,
            summary: "Scans for nearby Bluetooth devices while Scan is on, and reports Bluetooth's status and what it found.",
            inputs: [PortSpec("scan", "Scan", .bool, .bool(false))],
            outputs: [
                PortSpec("scanning", "Scanning", .bool),
                PortSpec("status", "Status", .number, .number(0), options: OrigamiBluetooth.statusNames),
                PortSpec("devices", "Devices", .json, .array([])),
            ]
        ),
        PatchDefinition(
            kind: OrigamiBluetooth.device, name: "Origami Bluetooth Device", category: .data,
            summary: "Connects to a scanned Bluetooth device while Connect is on. Its Connection goes to Bluetooth Send and Receive patches.",
            inputs: [PortSpec("connect", "Connect", .bool, .bool(false)), PortSpec("device", "Device UUID", .text, .text(""))],
            outputs: [PortSpec("connection", "Connection", .text), PortSpec("connected", "Connected", .bool),
                      PortSpec("error", "Error", .text)]
        ),
        PatchDefinition(
            kind: OrigamiBluetooth.send, name: "Origami Bluetooth Send", category: .data,
            summary: "Writes Message's text to a characteristic of a connected Bluetooth Device each time Send pulses.",
            inputs: [PortSpec("connection", "Connection", .text), PortSpec("characteristic", "Characteristic", .text),
                     PortSpec("send", "Send", .pulse), PortSpec("message", "Message", .text)]
        ),
        PatchDefinition(
            kind: OrigamiBluetooth.sendRawData, name: "Origami Bluetooth Send Raw Data", category: .data,
            summary: "Writes Message's bytes, written as Base64, to a characteristic of a connected Bluetooth Device each time Send pulses.",
            inputs: [PortSpec("connection", "Connection", .text), PortSpec("characteristic", "Characteristic", .text),
                     PortSpec("send", "Send", .pulse), PortSpec("message", "Message", .text)]
        ),
        PatchDefinition(
            kind: OrigamiBluetooth.receive, name: "Origami Bluetooth Receive", category: .data,
            summary: "Outputs the values a characteristic of a connected Bluetooth Device sent since the last frame, as text.",
            inputs: [PortSpec("connection", "Connection", .text), PortSpec("characteristic", "Characteristic", .text)],
            outputs: [PortSpec("message", "Message", .text), PortSpec("received", "Received", .pulse)]
        ),
        PatchDefinition(
            kind: OrigamiBluetooth.receiveRawData, name: "Origami Bluetooth Receive Raw Data", category: .data,
            summary: "Outputs the values a characteristic of a connected Bluetooth Device sent since the last frame, as Base64.",
            inputs: [PortSpec("connection", "Connection", .text), PortSpec("characteristic", "Characteristic", .text)],
            outputs: [PortSpec("message", "Message", .text), PortSpec("received", "Received", .pulse)]
        ),
    ]
}

extension Runtime {
    /// Runs an Origami Bluetooth patch for a frame. Returns whether a later frame needs to
    /// see what changed.
    func evaluateOrigamiBluetooth(_ kind: String, _ loops: [[Value]], _ ports: NodePorts,
                                  rows: inout [[Value]], states: inout [(any Sendable)?]) -> Bool {
        switch kind {
        case OrigamiBluetooth.manager:
            evaluateBluetoothManager(loops, rows: &rows, states: &states)
        case OrigamiBluetooth.device:
            evaluateBluetoothDevice(loops, ports, rows: &rows, states: &states)
        case OrigamiBluetooth.send, OrigamiBluetooth.sendRawData:
            evaluateBluetoothSend(loops, raw: kind == OrigamiBluetooth.sendRawData)
        case OrigamiBluetooth.receive, OrigamiBluetooth.receiveRawData:
            evaluateBluetoothReceive(loops, ports, raw: kind == OrigamiBluetooth.receiveRawData, rows: &rows, states: &states)
        default:
            false
        }
    }

    /// What the host reported. It runs a frame when anything changed.
    public func update(origamiBluetooth report: OrigamiBluetoothReport) {
        let frame = frameCount + 1
        switch report {
        case let .manager(status, scanning, devices):
            let status = (0...4).contains(status) ? status : 0
            let list = Value.array(devices.prefix(OrigamiBluetooth.mostListed).map(\.json))
            guard status != origamiBluetooth.status || scanning != origamiBluetooth.scanning
                || list != origamiBluetooth.devices else { return }
            origamiBluetooth.status = status
            origamiBluetooth.scanning = scanning
            origamiBluetooth.devices = list
        case let .connected(connection, attempt):
            guard var channel = origamiBluetooth.channels[connection], channel.link?.attempt == attempt else { return }
            channel.link?.connected = true
            channel.hear(.connected, from: frame)
            origamiBluetooth.channels[connection] = channel
        case let .disconnected(connection, attempt, error):
            guard var channel = origamiBluetooth.channels[connection], channel.link?.attempt == attempt else { return }
            channel.link?.connected = false
            channel.hear(.disconnected(String(error.prefix(256))), from: frame)
            origamiBluetooth.channels[connection] = channel
        case let .problem(connection, attempt, message):
            guard var channel = origamiBluetooth.channels[connection], channel.link?.attempt == attempt else { return }
            channel.hear(.problem(String(message.prefix(256))), from: frame)
            origamiBluetooth.channels[connection] = channel
        case let .received(connection, attempt, characteristic, data):
            // BluetoothDataChannel::valueReadForCharacteristic: only while its device is its own.
            guard var channel = origamiBluetooth.channels[connection], let link = channel.link,
                  link.attempt == attempt, link.connected, data.count <= OrigamiBluetooth.largestMessage else { return }
            channel.drop(before: frame)
            channel.messages.append(.init(frame: frame, characteristic: characteristic, data: data))
            channel.bytes += data.count
            while channel.messages.count > 1, channel.messages.count > OrigamiBluetooth.mostWaiting
                    || channel.bytes > OrigamiBluetooth.mostWaitingBytes {
                channel.bytes -= channel.messages.removeFirst().data.count
            }
            origamiBluetooth.channels[connection] = channel
        }
        setNeedsFrame()
    }

    /// What the frame just run asks of the radio. The host calls it after every frame: a
    /// Device that did not run (deleted, started over) has no channel after it.
    public func takeOrigamiBluetooth() -> OrigamiBluetoothSync {
        let frame = frameCount
        origamiBluetooth.channels = origamiBluetooth.channels.filter { $0.value.frame == frame }
        var sync = OrigamiBluetoothSync(scan: frame > 0 && origamiBluetooth.scanFrame == frame, commands: origamiBluetooth.commands)
        origamiBluetooth.commands = []
        for (id, channel) in origamiBluetooth.channels {
            if let link = channel.link { sync.links[id] = .init(device: link.device, attempt: link.attempt) }
        }
        return sync
    }

    /// BTManagerPatch: the first Scan only. It asks for a scan in every frame Scan is on,
    /// and refreshes its outputs then, or when Scan changes.
    private func evaluateBluetoothManager(_ loops: [[Value]], rows: inout [[Value]], states: inout [(any Sendable)?]) -> Bool {
        guard !rows.isEmpty, rows[0].count >= 3 else { return false }
        var state = states.first as? OrigamiBluetoothManagerState ?? OrigamiBluetoothManagerState()
        let scan = loops.first?.first?.boolValue ?? false
        if scan { origamiBluetooth.scanFrame = frameCount }
        var changed = false
        if scan || state.scan != scan {
            let row: [Value] = [.bool(origamiBluetooth.scanning && scan), .number(Double(origamiBluetooth.status)),
                                origamiBluetooth.devices]
            changed = rows[0] != row
            rows = [row]
        }
        state.scan = scan
        states = [state]
        return scan || changed
    }

    /// BTDevicePatch: the first Connect and Device UUID only. The first frame is skipped
    /// and the second looks at Connect; afterwards only a change of Connect asks for
    /// anything, and Device UUID is read as it turns on.
    private func evaluateBluetoothDevice(_ loops: [[Value]], _ ports: NodePorts,
                                         rows: inout [[Value]], states: inout [(any Sendable)?]) -> Bool {
        // Inputs: connect, device. Outputs: connection, connected, error.
        guard loops.count >= 2, ports.inputs.count >= 2, !rows.isEmpty, rows[0].count >= 3 else { return false }
        let inputs = zip(loops, ports.inputs).map { $0.first ?? $1.defaultValue }
        let frame = frameCount
        var state = states.first as? OrigamiBluetoothDeviceState ?? OrigamiBluetoothDeviceState(id: UUID().uuidString)
        var row = rows[0]
        var changed = false
        func write(_ slot: Int, _ value: Value) {
            guard row[slot] != value else { return }
            row[slot] = value
            changed = true
        }
        write(0, .text(state.id))

        // Without a host taking them each frame, channels whose Device stopped running go here.
        if origamiBluetooth.sweptFrame != frame {
            origamiBluetooth.sweptFrame = frame
            origamiBluetooth.channels = origamiBluetooth.channels.filter { $0.value.frame >= frame - 1 }
        }
        var channel = origamiBluetooth.channels[state.id] ?? .init(frame: frame)
        channel.frame = frame
        channel.drop(before: frame)

        var responses = state.pending
        state.pending = []
        responses += channel.incoming.lazy.filter { $0.frame <= frame }.map(\.response)
        channel.incoming.removeAll { $0.frame <= frame }

        var waits = false
        if frame <= 1 {
            waits = true
        } else {
            let connect = inputs[0].boolValue
            if connect != state.connectOn {
                state.connectOn = connect
                if connect {
                    let open = origamiBluetooth.channels.values.lazy.filter { $0.link != nil }.count
                    if open >= OrigamiBluetooth.mostDevices {
                        state.pending.append(.disconnected(OrigamiBluetooth.tooMany))
                    } else {
                        origamiBluetooth.attempts += 1
                        channel.link = .init(device: OrigamiBluetooth.identifier(inputs[1]), attempt: origamiBluetooth.attempts)
                    }
                } else if channel.link != nil {
                    // BluetoothDataChannel::disconnect says so whether or not it was open.
                    channel.link = nil
                    channel.incoming = []
                    state.pending.append(.disconnected(""))
                } else {
                    state.pending.append(.disconnected(OrigamiBluetooth.alreadyDisconnected))
                }
            }
        }

        let info = OrigamiWebSocket.info(responses)
        if let connected = info.connected { write(1, .bool(connected)) }
        if let error = info.error { write(2, .text(error)) }
        channel.heard = responses
        channel.heardFrame = frame
        origamiBluetooth.channels[state.id] = channel
        rows = [row]
        states = [state]
        return changed || waits || !state.pending.isEmpty || !channel.incoming.isEmpty
    }

    /// BTSendPatch: the first Connection only, and every row of Characteristic, Send and
    /// Message, each row whose Send pulses writing its own Message, in order.
    private func evaluateBluetoothSend(_ loops: [[Value]], raw: Bool) -> Bool {
        // Inputs: connection, characteristic, send, message.
        guard loops.count >= 4 else { return false }
        let connection = loops[0].first?.textValue ?? ""
        guard !connection.isEmpty else { return false }
        let characteristics = loops[1], sends = loops[2], messages = loops[3]
        let count = characteristics.isEmpty || sends.isEmpty || messages.isEmpty ? 0
            : max(characteristics.count, sends.count, messages.count)
        var writes: [(String, Data)] = []
        var problems: [OrigamiWebSocketResponse] = []
        func refuse(_ words: String) {
            if !problems.contains(.problem(words)) { problems.append(.problem(words)) }
        }
        for index in 0..<count where sends[index % sends.count].pulseValue {
            guard writes.count < OrigamiBluetooth.mostWrites else {
                refuse(OrigamiBluetooth.tooMuch)
                break
            }
            let message = messages[index % messages.count].textValue
            let data: Data
            if raw {
                guard message.utf8.count <= (OrigamiBluetooth.largestMessage + 2) / 3 * 4 + 4 else {
                    refuse(OrigamiBluetooth.tooLarge)
                    continue
                }
                guard let bytes = message.isEmpty ? Data() : Data(base64Encoded: message) else {
                    refuse(OrigamiBluetooth.notRawData)
                    continue
                }
                data = bytes
            } else {
                data = Data(message.utf8)
            }
            guard data.count <= OrigamiBluetooth.largestMessage else {
                refuse(OrigamiBluetooth.tooLarge)
                continue
            }
            writes.append((OrigamiBluetooth.identifier(characteristics[index % characteristics.count]), data))
        }
        guard !writes.isEmpty || !problems.isEmpty, var channel = origamiBluetooth.channels[connection] else { return false }
        if !writes.isEmpty {
            if let link = channel.link, link.connected {
                for (characteristic, data) in writes {
                    origamiBluetooth.command(.write(connection: connection, attempt: link.attempt,
                                                    characteristic: characteristic, data: data))
                }
            } else {
                // One answer for the frame's sends to a closed connection.
                problems.insert(.error(OrigamiBluetooth.closedConnection), at: 0)
            }
        }
        for problem in problems { channel.hear(problem, from: frameCount + 1) }
        origamiBluetooth.channels[connection] = channel
        return !problems.isEmpty
    }

    /// BTReceivePatch: the first Connection and Characteristic only. It subscribes when its
    /// Device has just connected, or Connection or Characteristic changed while connected.
    /// Each frame values came, Message holds every one for its Characteristic, a row each,
    /// and Received pulses on each row; otherwise it keeps the last. An emptied Connection
    /// clears it.
    private func evaluateBluetoothReceive(_ loops: [[Value]], _ ports: NodePorts, raw: Bool,
                                          rows: inout [[Value]], states: inout [(any Sendable)?]) -> Bool {
        // Inputs: connection, characteristic. Outputs: message, received.
        guard loops.count >= 2, ports.outputs.count >= 2 else { return false }
        let connection = loops[0].first?.textValue ?? ""
        let characteristic = OrigamiBluetooth.identifier(loops[1].first ?? .text(""))
        var state = states.first as? OrigamiBluetoothReceiveState ?? OrigamiBluetoothReceiveState()
        let connectionChanged = state.connection != connection
        let characteristicChanged = state.characteristic != characteristic
        state.connection = connection
        state.characteristic = characteristic
        var changed = false
        if connectionChanged, connection.isEmpty {
            let empty = [ports.outputs.map(\.defaultValue)]
            if rows != empty {
                rows = empty
                changed = true
            }
        }
        defer { states = [state] }
        guard !connection.isEmpty, var channel = origamiBluetooth.channels[connection] else { return changed }

        let heard = channel.heardFrame == frameCount ? channel.heard : []
        var justConnected = false
        if let connected = OrigamiWebSocket.info(heard).connected {
            justConnected = !state.connected && connected
            state.connected = connected
        }
        if !characteristic.isEmpty, state.connected, characteristicChanged || connectionChanged || justConnected {
            if let link = channel.link, link.connected {
                origamiBluetooth.command(.subscribe(connection: connection, attempt: link.attempt, characteristic: characteristic))
            } else {
                channel.hear(.error(OrigamiBluetooth.closedSubscription), from: frameCount + 1)
                origamiBluetooth.channels[connection] = channel
                changed = true
            }
        }

        let arrived: [Value] = channel.messages.compactMap { message in
            guard message.frame == frameCount, message.characteristic == characteristic else { return nil }
            // Text is the bytes as text (RawData::toString); bytes that aren't UTF-8 show as U+FFFD.
            return .text(raw ? message.data.base64EncodedString() : String(decoding: message.data, as: UTF8.self))
        }
        guard !arrived.isEmpty else { return changed }
        rows = arrived.map { [$0, .pulse(true)] }
        return true
    }
}
