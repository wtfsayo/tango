import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Origami's Bluetooth Manager, Device, Send and Receive: what they ask the host for after
/// each frame, and how they show what the host reports, as bluetooth_patches and the data
/// channel around them do.
@Suite struct OrigamiBluetoothTests {
    struct Rig {
        let runtime: Runtime
        let manager: NodeID, device: NodeID, send: NodeID, sendRaw: NodeID, receive: NodeID, receiveRaw: NodeID
        /// Everything the host was asked for, frame by frame.
        final class Taken: @unchecked Sendable { var value: [OrigamiBluetoothSync] = [] }
        let taken = Taken()

        func out(_ node: NodeID, _ port: String) -> Value {
            runtime.outputValue(PortRef(node: node, port: port)) ?? .text("missing")
        }

        func rows(_ node: NodeID, _ port: String) -> [Value] {
            runtime.outputValues(PortRef(node: node, port: port))
        }

        var connection: String { out(device, "connection").textValue }
        var last: OrigamiBluetoothSync { taken.value.last ?? OrigamiBluetoothSync() }
        var commands: [OrigamiBluetoothSync.Command] { taken.value.flatMap(\.commands) }

        /// A frame, then what the host takes after it, as PrototypeHost does.
        func tick(_ count: Int = 1) {
            for _ in 0..<count {
                runtime.tick(dt: 1.0 / 60.0)
                taken.value.append(runtime.takeOrigamiBluetooth())
            }
        }

        /// A tap on the card, whose Tap pulses both Sends.
        func tap() {
            runtime.send(.touchDown(Point2(x: 50, y: 50)))
            tick()
            runtime.send(.touchUp(Point2(x: 50, y: 50)))
            tick()
        }

        func set(_ node: NodeID, _ inputs: [String: Value]) {
            var document = runtime.document
            _ = document.graph.update(node) { $0.inputs.merge(inputs) { $1 } }
            runtime.update(document: document)
        }
    }

    func rig(scan: Bool = true) -> Rig {
        let card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 0)), .size: .size(Size2(width: 300, height: 300)),
        ])
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [card]
        let touch = PatchNode(kind: PatchKind.interaction, layerID: card.id)
        let manager = PatchNode(kind: OrigamiBluetooth.manager, inputs: ["scan": .bool(scan)])
        let device = PatchNode(kind: OrigamiBluetooth.device, inputs: ["connect": .bool(true), "device": .text("DEV-1")])
        let send = PatchNode(kind: OrigamiBluetooth.send, inputs: ["characteristic": .text("2A37"), "message": .text("hi")])
        let sendRaw = PatchNode(kind: OrigamiBluetooth.sendRawData, inputs: ["characteristic": .text("2A38"), "message": .text("AAE=")])
        let receive = PatchNode(kind: OrigamiBluetooth.receive, inputs: ["characteristic": .text("2A37")])
        let receiveRaw = PatchNode(kind: OrigamiBluetooth.receiveRawData, inputs: ["characteristic": .text("2A37")])
        var graph = Graph(nodes: [touch, manager, device, send, sendRaw, receive, receiveRaw])
        for node in [send, sendRaw, receive, receiveRaw] {
            graph.connect(from: PortRef(node: device.id, port: "connection"), to: PortRef(node: node.id, port: "connection"))
        }
        for node in [send, sendRaw] {
            graph.connect(from: PortRef(node: touch.id, port: "tap"), to: PortRef(node: node.id, port: "send"))
        }
        let runtime = Runtime(document: Document(screen: screen, graph: graph))
        return Rig(runtime: runtime, manager: manager.id, device: device.id, send: send.id, sendRaw: sendRaw.id,
                   receive: receive.id, receiveRaw: receiveRaw.id)
    }

    @Test func itScansConnectsWritesAndHandsEachReceiveItsValues() throws {
        let rig = rig()
        // The first frame asks for a scan and gives out the Connection; the second connects.
        rig.tick()
        #expect(rig.last.scan)
        #expect(rig.last.links.isEmpty)
        #expect(!rig.connection.isEmpty)
        #expect(rig.out(rig.manager, "status") == .number(0))
        rig.tick()
        let connection = rig.connection
        #expect(rig.last.links == [connection: .init(device: "DEV-1", attempt: 1)])

        let found = OrigamiBluetoothPeripheral(identifier: "DEV-1", name: "Strap", rssi: -60, isConnected: false,
                                               isConnectable: true, txPower: 4, services: ["180D"])
        rig.runtime.update(origamiBluetooth: .manager(status: 4, scanning: true, devices: [found]))
        rig.tick()
        #expect(rig.out(rig.manager, "scanning") == .bool(true))
        #expect(rig.out(rig.manager, "status") == .number(4))
        #expect(rig.out(rig.manager, "devices") == .array([.object([
            "identifier": .text("DEV-1"), "name": .text("Strap"), "rssi": .number(-60), "isConnected": .bool(false),
            "isConnectable": .bool(true), "txPower": .number(4), "services": .array([.object(["identifier": .text("180D")])]),
        ])]))

        // A write before the device connected writes nothing, and Error says so a frame later.
        rig.tap()
        #expect(rig.commands.isEmpty)
        rig.tick()
        #expect(rig.out(rig.device, "error") == .text(OrigamiBluetooth.closedConnection))
        #expect(rig.out(rig.device, "connected") == .bool(false))

        rig.runtime.update(origamiBluetooth: .connected(connection: connection, attempt: 1))
        rig.tick()
        #expect(rig.out(rig.device, "connected") == .bool(true))
        #expect(rig.out(rig.device, "error") == .text(""))
        // Each Receive subscribes as its Device connects.
        #expect(rig.last.commands == [
            .subscribe(connection: connection, attempt: 1, characteristic: "2A37"),
            .subscribe(connection: connection, attempt: 1, characteristic: "2A37"),
        ])

        rig.tap()
        let writes = rig.commands.filter { if case .write = $0 { true } else { false } }
        #expect(writes.count == 2)
        #expect(writes.contains(.write(connection: connection, attempt: 1, characteristic: "2A37", data: Data("hi".utf8))))
        #expect(writes.contains(.write(connection: connection, attempt: 1, characteristic: "2A38", data: Data([0, 1]))))

        // Everything since the last frame comes at once, a row each, for the Characteristic.
        rig.runtime.update(origamiBluetooth: .received(connection: connection, attempt: 1, characteristic: "2A37", data: Data("ok".utf8)))
        rig.runtime.update(origamiBluetooth: .received(connection: connection, attempt: 1, characteristic: "2A99", data: Data("no".utf8)))
        rig.runtime.update(origamiBluetooth: .received(connection: connection, attempt: 1, characteristic: "2A37", data: Data("ok".utf8)))
        rig.tick()
        #expect(rig.rows(rig.receive, "message") == [.text("ok"), .text("ok")])
        #expect(rig.rows(rig.receive, "received") == [.pulse(true), .pulse(true)])
        #expect(rig.rows(rig.receiveRaw, "message") == [.text("b2s="), .text("b2s=")])
        rig.tick()
        #expect(rig.rows(rig.receive, "message") == [.text("ok"), .text("ok")])
        #expect(rig.rows(rig.receive, "received") == [.pulse(false), .pulse(false)])

        // A report for another attempt is dropped; a refusal shows without disconnecting.
        rig.runtime.update(origamiBluetooth: .problem(connection: connection, attempt: 7, message: "stale"))
        rig.tick()
        #expect(rig.out(rig.device, "error") == .text(""))
        rig.runtime.update(origamiBluetooth: .problem(connection: connection, attempt: 1, message: OrigamiBluetooth.writeRefused))
        rig.tick()
        #expect(rig.out(rig.device, "error") == .text(OrigamiBluetooth.writeRefused))
        #expect(rig.out(rig.device, "connected") == .bool(true))
    }

    @Test func connectOffClosesTheLinkAndAReconnectIsANewAttempt() throws {
        let rig = rig()
        rig.tick(2)
        let connection = rig.connection
        rig.runtime.update(origamiBluetooth: .connected(connection: connection, attempt: 1))
        rig.tick()
        #expect(rig.out(rig.device, "connected") == .bool(true))

        rig.set(rig.device, ["connect": .bool(false)])
        rig.tick()
        #expect(rig.last.links.isEmpty)
        rig.tick()
        #expect(rig.out(rig.device, "connected") == .bool(false))
        #expect(rig.out(rig.device, "error") == .text(""))
        // What the old attempt's device says after it was closed changes nothing.
        rig.runtime.update(origamiBluetooth: .connected(connection: connection, attempt: 1))
        rig.tick()
        #expect(rig.out(rig.device, "connected") == .bool(false))

        rig.set(rig.device, ["connect": .bool(true), "device": .text("DEV-2")])
        rig.tick()
        #expect(rig.last.links == [connection: .init(device: "DEV-2", attempt: 2)])
        rig.runtime.update(origamiBluetooth: .connected(connection: connection, attempt: 1))
        rig.tick()
        #expect(rig.out(rig.device, "connected") == .bool(false))
        rig.runtime.update(origamiBluetooth: .disconnected(connection: connection, attempt: 2, error: "Bluetooth is turned off."))
        rig.tick()
        #expect(rig.out(rig.device, "error") == .text("Bluetooth is turned off."))
        // A device that disconnected stays so: no new attempt until Connect turns off and on.
        rig.tick()
        #expect(rig.last.links == [connection: .init(device: "DEV-2", attempt: 2)])
    }

    @Test func aDeletedDeviceOrARestartLeavesNothingForTheHost() throws {
        let rig = rig()
        rig.tick(2)
        let old = rig.connection
        #expect(rig.last.links.count == 1)

        rig.runtime.restart()
        #expect(rig.runtime.takeOrigamiBluetooth().isIdle)
        rig.tick(2)
        #expect(rig.connection != old)
        #expect(rig.last.links.keys.sorted() == [rig.connection])
        // The old connection's reports go nowhere.
        rig.runtime.update(origamiBluetooth: .connected(connection: old, attempt: 1))
        rig.tick()
        #expect(rig.out(rig.device, "connected") == .bool(false))

        var document = rig.runtime.document
        document.graph.remove(rig.device)
        document.graph.remove(rig.manager)
        rig.runtime.update(document: document)
        rig.tick()
        #expect(rig.last.isIdle)
    }

    @Test func theManagerHoldsItsOutputsWhileScanIsOff() {
        let rig = rig(scan: false)
        rig.tick()
        #expect(!rig.last.scan)
        rig.runtime.update(origamiBluetooth: .manager(status: 3, scanning: false, devices: []))
        rig.tick()
        // Origami refreshes them only while scanning or when Scan changes.
        #expect(rig.out(rig.manager, "status") == .number(0))
        rig.set(rig.manager, ["scan": .bool(true)])
        rig.tick()
        #expect(rig.last.scan)
        #expect(rig.out(rig.manager, "status") == .number(3))
        #expect(rig.out(rig.manager, "scanning") == .bool(false))
    }

    @Test func sendsAreBoundedAndBadRawDataIsRefused() {
        let rig = rig()
        rig.tick(2)
        rig.runtime.update(origamiBluetooth: .connected(connection: rig.connection, attempt: 1))
        rig.set(rig.sendRaw, ["message": .text("not base64!")])
        rig.set(rig.send, ["message": .text(String(repeating: "x", count: OrigamiBluetooth.largestMessage + 1))])
        rig.tick()
        rig.tap()
        #expect(!rig.commands.contains { if case .write = $0 { true } else { false } })
        rig.tick()
        // The last refusal of the frame shows.
        #expect([Value.text(OrigamiBluetooth.notRawData), .text(OrigamiBluetooth.tooLarge)].contains(rig.out(rig.device, "error")))
        #expect(rig.out(rig.device, "connected") == .bool(true))
    }
}
