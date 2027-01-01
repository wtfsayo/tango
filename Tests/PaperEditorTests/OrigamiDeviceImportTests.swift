import Foundation
import Testing
import PaperEngine
import PaperHost
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct OrigamiDeviceImportTests {
    @Test func editedClockDrivesStatusBarAcrossDaylightSavingChange() throws {
        let imported = try OrigamiImport.load(Self.fixture())
        var document = imported.package.document
        let time = try #require(document.graph.nodes.first { $0.kind == "origamiDeviceTime" })
        let formatter = try #require(document.graph.nodes.first { $0.kind == "origamiDateTimeFormatter" })
        let root = try #require(document.graph.nodes.first { $0.kind == "origamiSquareRoot" })
        #expect(time.inputs["enabled"] == .bool(false))
        document.graph.update(time.id) { $0.inputs["enabled"] = .bool(true) }
        let package = try DocumentPackage(fileWrapper: DocumentPackage(document: document).fileWrapper())
        let host = PrototypeHost(package: package, sendsRequests: false, startsAtOnce: false)
        let runtime = host.runtime
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        var now = Date(timeIntervalSince1970: 1_710_053_999.2509)
        var samples = 0
        runtime.origamiDeviceTime = {
            samples += 1
            return OrigamiDeviceTime(now, in: zone)
        }
        host.start()
        #expect(runtime.needsAnotherFrame)
        #expect(runtime.outputValue(.init(node: time.id, port: "seconds")) == .number(1_710_035_999))
        #expect(runtime.outputValue(.init(node: formatter.id, port: "text")) == .text("1:59 AM"))
        #expect(runtime.outputValue(.init(node: root.id, port: "result")) == .number(0.5))
        now = Date(timeIntervalSince1970: 1_710_054_000.875)
        host.step(dt: 0)
        #expect(runtime.outputValue(.init(node: time.id, port: "milliseconds")) == .number(0.875))
        #expect(runtime.outputValue(.init(node: formatter.id, port: "text")) == .text("3:00 AM"))
        host.update(document: imported.package.document)
        host.step(dt: 1 / 60)
        #expect(samples == 2)
        #expect(runtime.outputValue(.init(node: time.id, port: "seconds")) == .number(0))
        #expect(runtime.outputValue(.init(node: time.id, port: "milliseconds")) == .number(0))
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func previewTracksTemplateAndHonorsHostModelWithoutUsingDeviceName() throws {
        let imported = try OrigamiImport.load(Self.fixture())
        let package = try DocumentPackage(fileWrapper: imported.package.fileWrapper())
        var document = package.document
        let model = try #require(document.graph.nodes.first { $0.kind == "origamiDeviceIdentifier" })
        let length = try #require(document.graph.nodes.first { $0.kind == "textLength" })
        let runtime = Runtime(document: document)
        let identifier = PortRef(node: model.id, port: "identifier")
        runtime.setDevice("device.name", .text("Office Mac"))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(identifier) == .text(""))
        document.screen.set(.size, .size(DeviceTemplate.iPhone18Pro.size))
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(identifier) == .text("iPhone19,2"))
        #expect(runtime.outputValue(.init(node: length.id, port: "length")) == .number(10))
        document.resizable = true
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(identifier) == .text(""))
        #expect(!runtime.needsAnotherFrame)
        runtime.setDevice("device.identifier", .text("iPhone16,1"))
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(identifier) == .text("iPhone16,1"))
        runtime.setDevice("device.identifier", .text(""))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: length.id, port: "empty")) == .bool(true))
    }

    @Test func legacyClockAndMixedEnableLoopShareOneReading() throws {
        let imported = try OrigamiImport.load(Self.fixture(legacy: true))
        var document = imported.package.document
        let legacy = try #require(document.graph.nodes.first { $0.kind == "origamiDeviceTime" })
        let loop = document.graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .bool(false), "value1": .bool(true)],
                                               valueType: .bool, inputCount: 2))
        let other = document.graph.add(PatchNode(kind: "origamiDeviceTime"))
        document.graph.connect(from: .init(node: loop, port: "loop"), to: .init(node: other, port: "enabled"))
        let runtime = Runtime(document: document)
        var samples = 0
        runtime.origamiDeviceTime = {
            samples += 1
            return OrigamiDeviceTime(Date(timeIntervalSince1970: 100.125), in: .gmt)
        }
        runtime.tick(dt: 0)
        #expect(samples == 1)
        for id in [legacy.id, other] {
            #expect(runtime.outputValues(.init(node: id, port: "seconds")) == [.number(100)])
        }
        document.graph.update(loop) { $0.inputs["value1"] = .bool(false) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: other, port: "seconds")) == [.number(0)])
        #expect(runtime.outputValue(.init(node: legacy.id, port: "milliseconds")) == .number(0.125))
    }

    @Test func reopenedDeviceCablesFollowPhysicalRotationAndInterfaceInsetsSeparately() throws {
        let imported = try OrigamiImport.load(Self.fixture(deviceKey: "iphone13PRO"))
        #expect(!imported.warnings.contains { $0.contains("omitted") })
        var document = try DocumentPackage(fileWrapper: imported.package.fileWrapper()).document
        func patch(_ kind: String) throws -> PatchNode {
            try #require(document.graph.nodes.first { $0.kind == kind })
        }
        let info = try patch("origamiDeviceInfo"), top = try patch("value")
        let compare = try patch("origamiEqualsExactly"), edges = try patch("origamiGetEdges")
        let runtime = Runtime(document: document)
        func output(_ node: PatchNode, _ port: String) -> Value? {
            runtime.outputValue(.init(node: node.id, port: port))
        }
        runtime.tick(dt: 0)
        #expect(output(top, "value") == .number(47))
        #expect(output(edges, "b") == .number(34))
        #expect(output(compare, "result") == .bool(true))
        runtime.setDevice("device.orientation", .number(90))
        runtime.tick(dt: 0)
        #expect(output(info, "orientation") == .number(90))
        #expect(output(compare, "result") == .bool(false))
        #expect(output(top, "value") == .number(47))

        document.screen.set(.size, .size(.init(width: 844, height: 390)))
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(output(info, "size") == .size(.init(width: 844, height: 390)))
        #expect(output(top, "value") == .number(0))
        #expect(output(edges, "b") == .number(21))
        #expect(output(info, "orientation") == .number(90))
        runtime.setDevice("device.safeArea", .array([11, 22, 33, 44].map(Value.number)))
        runtime.tick(dt: 0)
        #expect(output(top, "value") == .number(11))
        // A raw Edges splitter labels the second component R even though Device Info sends left there.
        #expect(output(edges, "r") == .number(22))
        #expect(output(edges, "l") == .number(44))

        document.graph.update(info.id) {
            $0.inputs["profile"] = .text("iPad")
            $0.inputs["rotation"] = .text("Portrait")
        }
        let edited = try DocumentPackage(fileWrapper: DocumentPackage(document: document).fileWrapper())
        runtime.update(document: edited.document)
        runtime.setDevice("device.orientation", .number(270))
        runtime.tick(dt: 0)
        #expect(output(info, "orientation") == .number(90))
        #expect(output(top, "value") == .number(11))
        document.graph.update(info.id) { $0.inputs["rotation"] = .text("Automatic") }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(output(compare, "result") == .bool(true))
        runtime.setDevice("device.orientation", .number(-1))
        runtime.tick(dt: 0)
        #expect(output(info, "orientation") == .number(0))
    }

    @Test func nativeTimeAndDeviceInputsRemainIndependent() {
        let elapsed = PatchNode(kind: "time")
        let clock = PatchNode(kind: "dateTime")
        let info = PatchNode(kind: "deviceInfo")
        let runtime = Runtime(document: PaperModel.Document(graph: Graph(nodes: [elapsed, clock, info])))
        var samples = 0
        runtime.origamiDeviceTime = {
            samples += 1
            return OrigamiDeviceTime(Date(timeIntervalSince1970: 100), in: .gmt)
        }
        runtime.setDevice("clock.seconds", .number(37))
        runtime.setDevice("device.name", .text("Office Mac"))
        runtime.tick(dt: 0.125)
        #expect(runtime.outputValue(.init(node: elapsed.id, port: "time")) == .number(0.125))
        #expect(runtime.outputValue(.init(node: clock.id, port: "seconds")) == .number(37))
        #expect(runtime.outputValue(.init(node: info.id, port: "name")) == .text("Office Mac"))
        #expect(!runtime.usesOrigamiDeviceInfo)
        #expect(runtime.outputValue(.init(node: info.id, port: "orientation")) == nil)
        #expect(samples == 0)
    }

    private static func fixture(legacy: Bool = false, deviceKey: String? = nil) -> Data {
        var b = OrigamiFixture.Builder()
        let file = b.file()
        let root = b.table(11, deviceKey == nil ? [9, 10] : [8, 9, 10])
        b.link(b.slot(file, 4), root)
        if let deviceKey {
            let editor = OrigamiStructureImportTests.write(&b, .map([("selectedDevice", .string(deviceKey))]))
            b.link(b.slot(root, 8), editor)
        }
        let children = b.vector(deviceKey == nil ? 5 : 4)
        b.link(b.slot(root, 9), children)
        let cables = b.vector(3)
        b.link(b.slot(root, 10), cables)
        typealias Port = (id: UInt64, tag: UInt64, type: UInt64, name: String)
        func patch(_ id: UInt64, _ builtin: UInt64, _ inputs: [Port], _ outputs: [Port]) {
            let patch = b.table(7, [0, 1, 5, 6])
            b.link(children + Int(id) * 4, patch)
            b.number(b.slot(patch, 0), id, 8)
            b.number(b.slot(patch, 1), builtin, 2)
            for (slot, ports) in [(5, inputs), (6, outputs)] {
                let vector = b.vector(ports.count)
                b.link(b.slot(patch, slot), vector)
                for (index, port) in ports.enumerated() {
                    let table = b.table(5, port.type == 5 ? [0, 1, 2, 3, 4] : [0, 1, 2, 3])
                    b.link(vector + 4 + index * 4, table)
                    b.number(b.slot(table, 0), port.id, 8)
                    b.number(b.slot(table, 1), port.tag, 8)
                    let name = b.string(port.name)
                    b.link(b.slot(table, 2), name)
                    let subtype: UInt64 = port.type == 3 ? 12 : port.tag == 115 ? 3 : 0
                    let info = OrigamiFixture.typeInfo(&b, type: port.type, subtype: subtype)
                    b.link(b.slot(table, 3), info)
                    if port.type == 5 {
                        let off = b.table(7, [0, 6])
                        b.number(b.slot(off, 0), 5, 1)
                        b.link(b.slot(table, 4), off)
                    }
                }
            }
        }
        if deviceKey != nil {
            patch(1, 5002, [], [(11, 128, 3, "Insets"), (12, 115, 0, "Degrees")])
            patch(2, 4001, [(21, 1, 0, "")], [(22, 2, 0, "")])
            patch(3, 3000, [(31, 0, 0, ""), (32, 0, 0, "")], [(33, 1, 5, "")])
            patch(4, 8005, [(41, 1, 3, "")], [(42, 202, 0, ""), (43, 203, 0, ""), (44, 204, 0, "")])
            OrigamiFixture.cable(&b, vector: cables, index: 0, from: (1, 11), to: (2, 21))
            OrigamiFixture.cable(&b, vector: cables, index: 1, from: (1, 12), to: (3, 31))
            OrigamiFixture.cable(&b, vector: cables, index: 2, from: (1, 11), to: (4, 41))
            return b.data
        }
        // Reversed and renamed to exercise mapping by tag rather than position.
        patch(1, 5010, legacy ? [] : [(11, 3, 5, "Run")], [(12, 2, 0, "Fraction"), (13, 1, 6, "Local")])
        patch(2, 5009, [(21, 1, 0, "Time"), (22, 2, 6, "Format"), (23, 3, 11, "Custom Format")], [(24, 1001, 11, "")])
        patch(3, 5016, [], [(31, 101, 11, "")])
        patch(4, 7201, [(41, 11, 11, "Text")], [(42, 12, 6, "Length")])
        patch(5, 1016, [(51, 0, 0, "")], [(52, 1, 0, "")])
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (1, 13), to: (2, 21))
        OrigamiFixture.cable(&b, vector: cables, index: 1, from: (3, 31), to: (4, 41))
        OrigamiFixture.cable(&b, vector: cables, index: 2, from: (1, 12), to: (5, 51))
        return b.data
    }
}
