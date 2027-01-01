import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Bluetooth Manager, Device, Send and Receive (builtins 11010–11013) import as
/// the editable `origamiBluetooth…` patches with their stored inputs, types and tagged
/// cables, survive saving and reopening, and run against the host's reports.
@Suite struct OrigamiBluetoothImportTests {
    typealias Port = OrigamiStructureImportTests.SourcePort

    @Test func importedPatchesKeepTheirValuesAndCablesThroughReopeningAndRun() throws {
        let data = OrigamiStructureImportTests.file([
            .init(id: 1, builtin: 11010, name: "Radio", inputs: [Port(id: 11, tag: 101, type: 5, literal: .bool(true))],
                  outputs: [Port(id: 12, tag: 201, type: 5), Port(id: 13, tag: 202, type: 6, subtype: 2),
                            Port(id: 14, tag: 203, type: 13)]),
            .init(id: 2, builtin: 11011, name: "Strap", inputs: [
                Port(id: 21, tag: 101, type: 5, literal: .bool(true)), Port(id: 22, tag: 102, type: 11, literal: .text("DEV-1")),
            ], outputs: [Port(id: 23, tag: 201, type: 24, subtype: 1), Port(id: 24, tag: 203, type: 5), Port(id: 25, tag: 202, type: 11)]),
            .init(id: 3, builtin: 11012, name: "Say", inputs: [
                // Reordered: tags decide.
                Port(id: 34, tag: 104, type: 11, literal: .text("hi")), Port(id: 31, tag: 101, type: 24, subtype: 1),
                Port(id: 32, tag: 102, type: 11, literal: .text("2A37")), Port(id: 33, tag: 103, type: 5, subtype: 1),
            ], outputs: []),
            .init(id: 4, builtin: 11013, name: "Hear", inputs: [
                Port(id: 41, tag: 101, type: 24, subtype: 1), Port(id: 42, tag: 102, type: 11, literal: .text("2A37")),
            ], outputs: [Port(id: 43, tag: 201, type: 28)]),
            .init(id: 5, builtin: 11012, name: "Bytes", inputs: [
                Port(id: 51, tag: 101, type: 24, subtype: 1), Port(id: 54, tag: 104, type: 28),
            ], outputs: []),
            .init(id: 6, builtin: 11013, name: "Odd", inputs: [Port(id: 61, tag: 101, type: 24, subtype: 1)],
                  outputs: [Port(id: 63, tag: 201, type: 13)]),
        ], cables: [((2, 23), (3, 31)), ((2, 23), (4, 41)), ((2, 23), (5, 51)), ((2, 23), (6, 61))])
        let imported = try OrigamiImport.load(data)
        #expect(imported.warnings.contains("“Odd” has a type Origami’s Bluetooth Receive doesn’t support and was omitted."))
        #expect(!imported.warnings.contains { $0.contains("unsupported") }, "\(imported.warnings)")

        let document = try PaperModel.Document.decode(from: imported.package.document.encoded())
        let nodes = document.graph.nodes
        let manager = try #require(nodes.first { $0.name == "Radio" })
        let device = try #require(nodes.first { $0.name == "Strap" })
        let send = try #require(nodes.first { $0.name == "Say" })
        let hear = try #require(nodes.first { $0.name == "Hear" })
        let bytes = try #require(nodes.first { $0.name == "Bytes" })
        #expect(!nodes.contains { $0.name == "Odd" })
        #expect(manager.kind == OrigamiBluetooth.manager && manager.inputs["scan"] == .bool(true))
        #expect(device.kind == OrigamiBluetooth.device)
        #expect(device.inputs == ["connect": .bool(true), "device": .text("DEV-1")])
        #expect(send.kind == OrigamiBluetooth.send)
        #expect(send.inputs == ["characteristic": .text("2A37"), "message": .text("hi")])
        #expect(hear.kind == OrigamiBluetooth.receiveRawData)
        #expect(bytes.kind == OrigamiBluetooth.sendRawData)
        let connection = PortRef(node: device.id, port: "connection")
        for node in [send, hear, bytes] {
            #expect(document.graph.connection(into: PortRef(node: node.id, port: "connection"))?.from == connection)
        }

        // Reopened, it asks the host for a scan and, from the second frame, the device:
        // nothing in the file allows either, which is the host's to ask.
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.takeOrigamiBluetooth().scan)
        runtime.tick(dt: 1 / 60)
        let sync = runtime.takeOrigamiBluetooth()
        let id = try #require(runtime.outputValue(connection)?.textValue)
        #expect(sync.links == [id: .init(device: "DEV-1", attempt: 1)])
        runtime.update(origamiBluetooth: .connected(connection: id, attempt: 1))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(PortRef(node: device.id, port: "connected")) == .bool(true))
        #expect(runtime.takeOrigamiBluetooth().commands == [.subscribe(connection: id, attempt: 1, characteristic: "2A37")])
        runtime.update(origamiBluetooth: .received(connection: id, attempt: 1, characteristic: "2A37", data: Data([0xFF, 0])))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(PortRef(node: hear.id, port: "message")) == .text("/wA="))
    }
}
