import Foundation
import Testing
import PaperEngine
import PaperHost
import PaperModel
@testable import PaperEditor

/// Device Buttons, builtin 5011 (DeviceButtonPatch.cpp): Back rises once per press, as
/// Origami's dirty-checked pulse inputs (CounterPatch.cpp) see a held flag.
@MainActor
@Suite struct OrigamiDeviceButtonsTests {
    private static let escape = "\u{1B}"

    @Test func reopenedImportCountsHeldEscapeOnceAndEachPressAgain() throws {
        let imported = try OrigamiImport.load(Self.fixture())
        #expect(!imported.warnings.contains { $0.contains("omitted") })
        let document = try DocumentPackage(fileWrapper: imported.package.fileWrapper()).document
        let buttons = try #require(document.graph.nodes.first { $0.kind == "origamiDeviceButtons" })
        let counter = try #require(document.graph.nodes.first { $0.kind == "counter" })
        let back = PortRef(node: buttons.id, port: "back"), count = PortRef(node: counter.id, port: "value")
        #expect(document.graph.connections.contains { $0.from == back && $0.to == PortRef(node: counter.id, port: "increase") })

        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(back) == .pulse(false))
        #expect(runtime.outputValue(count) == .number(0))

        runtime.send(.keyDown(Self.escape))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(back) == .pulse(true))
        #expect(runtime.outputValue(count) == .number(1))
        // Held: no pulse on later frames, and nothing asks for them.
        for _ in 0..<3 {
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValue(back) == .pulse(false))
            #expect(runtime.outputValue(count) == .number(1))
        }
        #expect(!runtime.needsAnotherFrame)
        runtime.send(.keyUp(Self.escape))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(back) == .pulse(false))
        #expect(runtime.outputValue(count) == .number(1))

        runtime.send(.keyDown(Self.escape))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(back) == .pulse(true))
        #expect(runtime.outputValue(count) == .number(2))
        runtime.send(.keyUp(Self.escape))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(count) == .number(2))

        // A press and release between two frames still reaches the graph, once.
        runtime.send(.keyDown(Self.escape))
        runtime.send(.keyUp(Self.escape))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(back) == .pulse(true))
        #expect(runtime.outputValue(count) == .number(3))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(back) == .pulse(false))
        #expect(runtime.outputValue(count) == .number(3))
    }

    @Test func hostTapsCombineWithEscapeAndKeyboardStillHearsIt() throws {
        var document = PaperModel.Document()
        let buttons = document.graph.add(PatchNode(kind: "origamiDeviceButtons"))
        let counter = document.graph.add(PatchNode(kind: "counter"))
        let keyboard = document.graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("escape")]))
        document.graph.connect(from: .init(node: buttons, port: "back"), to: .init(node: counter, port: "increase"))
        let package = try DocumentPackage(fileWrapper: DocumentPackage(document: document).fileWrapper())
        let host = PrototypeHost(package: package, sendsRequests: false, startsAtOnce: false)
        let runtime = host.runtime
        let back = PortRef(node: buttons, port: "back"), count = PortRef(node: counter, port: "value")
        let down = PortRef(node: keyboard, port: "down"), pressed = PortRef(node: keyboard, port: "pressed")
        host.start()
        #expect(runtime.outputValue(count) == .number(0))

        // Two viewers' taps and a key in one frame are one press, as ClientButtons ORs them.
        runtime.deviceEvent(OrigamiDeviceButtons.backEvent)
        runtime.deviceEvent(OrigamiDeviceButtons.backEvent)
        host.send(.keyDown(Self.escape))
        host.step(dt: 1 / 60)
        #expect(runtime.outputValue(back) == .pulse(true))
        #expect(runtime.outputValue(count) == .number(1))
        #expect(runtime.outputValue(down) == .bool(true))
        #expect(runtime.outputValue(pressed) == .pulse(true))
        host.step(dt: 1 / 60)
        #expect(runtime.outputValue(back) == .pulse(false))
        #expect(runtime.outputValue(count) == .number(1))
        #expect(runtime.outputValue(down) == .bool(true))
        #expect(runtime.outputValue(pressed) == .pulse(false))
        host.send(.keyUp(Self.escape))
        host.step(dt: 1 / 60)
        #expect(runtime.outputValue(down) == .bool(false))
        #expect(runtime.outputValue(count) == .number(1))

        // A tap from the host alone lasts one frame.
        runtime.deviceEvent(OrigamiDeviceButtons.backEvent)
        host.step(dt: 1 / 60)
        #expect(runtime.outputValue(back) == .pulse(true))
        #expect(runtime.outputValue(count) == .number(2))
        host.step(dt: 1 / 60)
        #expect(runtime.outputValue(back) == .pulse(false))
        #expect(runtime.outputValue(count) == .number(2))
        // Other keys are not Back.
        host.send(.keyDown("b"))
        host.step(dt: 1 / 60)
        #expect(runtime.outputValue(back) == .pulse(false))
        #expect(runtime.outputValue(count) == .number(2))
    }

    /// Device Buttons cabled into a Counter's Increase, as Origami saves them.
    private static func fixture() -> Data {
        var b = OrigamiFixture.Builder()
        let file = b.file()
        let root = b.table(11, [9, 10])
        b.link(b.slot(file, 4), root)
        let children = b.vector(2)
        b.link(b.slot(root, 9), children)
        let cables = b.vector(1)
        b.link(b.slot(root, 10), cables)
        typealias Port = (id: UInt64, tag: UInt64, type: UInt64, subtype: UInt64, name: String)
        func patch(_ id: UInt64, _ builtin: UInt64, _ inputs: [Port], _ outputs: [Port]) {
            let patch = b.table(7, [0, 1, 5, 6])
            b.link(children + Int(id) * 4, patch)
            b.number(b.slot(patch, 0), id, 8)
            b.number(b.slot(patch, 1), builtin, 2)
            for (slot, ports) in [(5, inputs), (6, outputs)] {
                let vector = b.vector(ports.count)
                b.link(b.slot(patch, slot), vector)
                for (index, port) in ports.enumerated() {
                    let table = b.table(5, [0, 1, 2, 3])
                    b.link(vector + 4 + index * 4, table)
                    b.number(b.slot(table, 0), port.id, 8)
                    b.number(b.slot(table, 1), port.tag, 8)
                    let name = b.string(port.name)
                    b.link(b.slot(table, 2), name)
                    let info = OrigamiFixture.typeInfo(&b, type: port.type, subtype: port.subtype)
                    b.link(b.slot(table, 3), info)
                }
            }
        }
        // BOOLEAN is 5 and Pulse its subtype 1 (types.fbs, SubtypeBool); INTEGER is 6.
        patch(1, 5011, [], [(11, 101, 5, 1, "Back")])
        patch(2, 4007, [(21, 11, 5, 1, "Increase")], [(22, 100, 6, 0, "")])
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (1, 11), to: (2, 21))
        return b.data
    }
}
