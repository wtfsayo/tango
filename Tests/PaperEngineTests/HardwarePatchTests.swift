import Foundation
import Testing
import PaperModel
@testable import PaperEngine

@Suite struct HardwarePatchTests {
    @Test func subscriptionsRequireOptInAndValidIdentifiers() {
        var graph = Graph()
        let disabled = graph.add(PatchNode(kind: "bluetoothAdvertisement", inputs: ["service": .text("180D")]))
        let scan = graph.add(PatchNode(kind: "bluetoothAdvertisement", inputs: ["enabled": .bool(true), "service": .text(" 180d ")]))
        let invalid = graph.add(PatchNode(kind: "bluetoothCharacteristic", inputs: [
            "enabled": .bool(true), "peripheral": .text("not-a-device"), "service": .text("180D"), "characteristic": .text("2A37"),
        ]))
        let pad = graph.add(PatchNode(kind: "gameController", inputs: ["enabled": .bool(true), "index": .number(1)]))
        let tooLarge = graph.add(PatchNode(kind: "gameController", inputs: ["enabled": .bool(true), "index": .number(1e300)]))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.capabilities == [.bluetooth, .gameController])
        #expect(runtime.hardwareRequests[scan] == .advertisement(service: "180D"))
        #expect(runtime.hardwareRequests[pad] == .controller(index: 1))
        #expect(runtime.hardwareRequests[disabled] == nil)
        #expect(runtime.hardwareRequests[invalid] == nil)
        #expect(runtime.hardwareRequests[tooLarge] == nil)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func deviceReadingsAreScopedAndDisabledPatchesClear() {
        var graph = Graph()
        let first = graph.add(PatchNode(kind: "gameController", inputs: ["enabled": .bool(true)]))
        let second = graph.add(PatchNode(kind: "gameController", inputs: ["enabled": .bool(true), "index": .number(1)]))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        runtime.setDevice(HardwareRequest.key(first, "leftX"), .number(0.75))
        runtime.setDevice(HardwareRequest.key(first, "connected"), .bool(true))
        runtime.setDevice(HardwareRequest.key(second, "leftX"), .number(-0.5))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(PortRef(node: first, port: "leftX")) == .number(0.75))
        #expect(runtime.outputValue(PortRef(node: second, port: "leftX")) == .number(-0.5))
        #expect(runtime.outputValue(PortRef(node: first, port: "connected")) == .bool(true))
        #expect(!runtime.needsAnotherFrame)
        graph.nodes[graph.nodes.firstIndex { $0.id == first }!].inputs["enabled"] = .bool(false)
        runtime.update(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.hardwareRequests[first] == nil)
        #expect(runtime.outputValue(PortRef(node: first, port: "connected")) == .bool(false))
        #expect(runtime.outputValue(PortRef(node: first, port: "leftX")) == .number(0))
        #expect(runtime.outputValue(PortRef(node: second, port: "leftX")) == .number(-0.5))
    }

    @Test func controllerMotionUsesOneThreeAxisValueAndClearsWhenDisabled() {
        var graph = Graph()
        let id = graph.add(PatchNode(kind: "gameController", inputs: ["enabled": .bool(true)]))
        let runtime = Runtime(document: Document(graph: graph))
        let zero: Value = .array([.number(0), .number(0), .number(0)])
        let acceleration = PortRef(node: id, port: "acceleration")
        let rotation = PortRef(node: id, port: "rotationRate")
        let shoulder = PortRef(node: id, port: "leftShoulder")
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(acceleration) == [zero])
        #expect(runtime.outputValues(rotation) == [zero])
        #expect(runtime.outputValue(shoulder) == .bool(false))

        let reading: Value = .array([.number(-2.5), .number(0), .number(1.25)])
        runtime.setDevice(HardwareRequest.key(id, acceleration.port), reading)
        runtime.setDevice(HardwareRequest.key(id, shoulder.port), .bool(true))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(acceleration) == [reading])
        #expect(runtime.outputValues(rotation) == [zero])
        #expect(runtime.outputValue(shoulder) == .bool(true))

        graph.nodes[0].inputs["enabled"] = .bool(false)
        runtime.update(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(acceleration) == [zero])
        #expect(runtime.outputValue(shoulder) == .bool(false))
    }

    @Test func characteristicUsesSelectedPeripheralAndUUIDs() {
        let device = UUID()
        var graph = Graph()
        let node = graph.add(PatchNode(kind: "bluetoothCharacteristic", inputs: [
            "enabled": .bool(true), "peripheral": .text(device.uuidString),
            "service": .text("180f"), "characteristic": .text("2a19"),
        ]))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.hardwareRequests[node] == .characteristic(peripheral: device, service: "180F", characteristic: "2A19"))
        runtime.setDevice(HardwareRequest.key(node, "value"), .text("64"))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(PortRef(node: node, port: "value")) == .text("64"))
        runtime.setDevice(HardwareRequest.key(node, "value"), .text("65"))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(PortRef(node: node, port: "value")) == .text("65"))
        runtime.tick(dt: 0)
        #expect(!runtime.needsAnotherFrame)
    }
}
