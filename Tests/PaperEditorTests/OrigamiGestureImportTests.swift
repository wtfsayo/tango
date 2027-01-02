import Foundation
import Testing
@testable import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Gesture (`builtin.layer.gesture`, builtin 7504; `GesturePatch.h`) imports as
/// `origamiGesture`: attached to the layer the file stores, following a touch anywhere with
/// no layer, observing nothing for a layer the file lacks, and following the layer a cable
/// names. Each keeps that through saving and reopening, and runs on the touches sent.
@MainActor
@Suite struct OrigamiGestureImportTests {
    let frame = 1.0 / 64
    private typealias Port = OrigamiGraph.SourcePort

    @Test func storedAbsentMissingAndCabledLayersFollowTouchesAfterReopening() throws {
        let result = try OrigamiImport.load(Self.graph())
        for dropped in ["not supported", "could not be represented", "names no view", "no supported target"] {
            #expect(!result.warnings.contains { $0.contains(dropped) }, "\(result.warnings)")
        }
        #expect(result.warnings.contains("“Missing” targets missing view 99. Its Gesture patch observes nothing and keeps its cables."))
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        func node(_ name: String) throws -> PatchNode { try #require(document.graph.nodes.first { $0.name == name }) }
        let card = try #require(document.screen.flattened.first { $0.name == "Card" })
        let stored = try node("Card Gesture"), anywhere = try node("Anywhere"), missing = try node("Missing")
        let received = try node("Received"), broadcaster = try node("Broadcaster"), receiver = try node("Receiver")
        for gesture in [stored, anywhere, missing, received] { #expect(gesture.kind == "origamiGesture") }
        #expect(stored.layerID == card.id && stored.inputs[OrigamiLayerTarget.port] == nil)
        #expect(anywhere.layerID == nil && anywhere.inputs[OrigamiLayerTarget.port] == nil)
        #expect(missing.layerID == nil && missing.inputs[OrigamiLayerTarget.port] == .text("missing"))
        #expect(received.layerID == nil)
        #expect(document.graph.connection(into: PortRef(node: received.id, port: OrigamiLayerTarget.port))?.from
            == PortRef(node: receiver.id, port: "value"))
        // Its Tap still feeds the Or as a pulse would.
        let merge = try node("Either")
        #expect(merge.kind == "mergePulses")
        #expect(document.graph.connections.contains { $0.from == PortRef(node: stored.id, port: "tap") && $0.to.node == merge.id })
        let press = try node("Press")
        #expect(document.graph.connections.contains { $0.from == PortRef(node: press.id, port: "tap") && $0.to.node == merge.id })

        document.screen.update(card.id) {
            $0.set(.anchor, .point(.zero))
            $0.set(.position, .point(.zero))
            $0.set(.size, .size(Size2(width: 100, height: 100)))
        }
        func run(_ document: PaperModel.Document) throws -> Runtime {
            let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
            runtime.tick(dt: frame)
            runtime.tick(dt: frame)
            return runtime
        }
        var runtime = try run(document)
        func out(_ patch: PatchNode, _ port: String) -> Value? { runtime.outputValue(PortRef(node: patch.id, port: port)) }
        let center = Point2(x: runtime.resolved.size.width / 2, y: runtime.resolved.size.height / 2)

        runtime.send(.touchDown(Point2(x: 30, y: 40)))
        runtime.tick(dt: frame)
        #expect(out(stored, "down") == .bool(true) && out(stored, "position") == .point(Point2(x: -20, y: -10)))
        #expect(out(received, "down") == .bool(true) && out(received, "position") == .point(Point2(x: -20, y: -10)))
        #expect(out(anywhere, "down") == .bool(true) && out(anywhere, "position") == .point(Point2(x: 30, y: 40) - center))
        #expect(out(missing, "down") == .bool(false))

        runtime.send(.touchMoved(Point2(x: 40, y: 40)))
        runtime.tick(dt: frame)
        #expect(out(stored, "translation") == .point(Point2(x: 10, y: 0)))
        #expect(out(stored, "velocity") == .point(Point2(x: 640, y: 0)))
        #expect(out(received, "translation") == .point(Point2(x: 10, y: 0)))

        runtime.send(.touchUp(Point2(x: 40, y: 40)))
        runtime.tick(dt: frame)
        for gesture in [stored, anywhere, received] {
            #expect(out(gesture, "down") == .bool(false) && out(gesture, "tap") == .pulse(false))
            #expect(out(gesture, "translation") == .point(.zero) && out(gesture, "velocity") == .point(.zero))
        }

        // Off the card, only the patch with no layer follows; a still press there taps.
        let away = Point2(x: 300, y: 600)
        runtime.send(.touchDown(away))
        runtime.tick(dt: frame)
        #expect(out(stored, "down") == .bool(false) && out(received, "down") == .bool(false))
        #expect(out(anywhere, "down") == .bool(true))
        runtime.send(.touchUp(away))
        runtime.tick(dt: frame)
        #expect(out(anywhere, "tap") == .pulse(true))
        #expect(out(merge, "pulse") == .pulse(true))
        runtime.tick(dt: frame)
        #expect(out(merge, "pulse") == .pulse(false))

        // The Broadcaster edited to hold no layer: the received Gesture follows a touch anywhere.
        let index = try #require(document.graph.nodes.firstIndex { $0.id == broadcaster.id })
        document.graph.nodes[index].inputs["value"] = .text("")
        runtime = try run(document)
        runtime.send(.touchDown(away))
        runtime.tick(dt: frame)
        #expect(out(received, "down") == .bool(true) && out(received, "position") == .point(away - center))
        #expect(out(stored, "down") == .bool(false))
    }

    /// A file without tags maps each port by name, and a Gesture saved with no builtin
    /// number is found by its prototype.
    @Test func untaggedPortsAndThePrototypeAloneAreEnough() {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [
            1: .init(builtin: 0, prototype: "builtin.layer.gesture", name: "", inputs: [
                Port(id: 10, name: "Layer"), Port(id: 11, name: "Enable", defaultValue: .bool(false)),
            ], outputs: [
                Port(id: 12, name: "Down"), Port(id: 13, name: "Tap"), Port(id: 14, name: "Position"),
                Port(id: 15, name: "Velocity"), Port(id: 16, name: "Translation"),
            ]),
            2: .init(builtin: 7500, prototype: "builtin.layer.interaction", name: "Interaction", inputs: [], outputs: []),
        ]
        graph.patchOrder = [1, 2]
        graph.prepareGesture()
        #expect(graph.nodes[1]?.kind == "origamiGesture")
        #expect(graph.nodes[1]?.inputs["enabled"] == .bool(false))
        #expect(graph.ports[1] == [10: OrigamiLayerTarget.port, 11: "enabled", 12: "down", 13: "tap", 14: "position",
                                    15: "velocity", 16: "translation"])
        #expect(graph.nodes[2] == nil)
        #expect(graph.hasDedicatedImporter(graph.patches[1]!) && !graph.hasDedicatedImporter(graph.patches[2]!))
    }

    /// Card; a Broadcaster holding Card for a Receiver. Four Gestures: “Card Gesture” stores
    /// Card, “Anywhere” stores nothing, “Missing” stores a layer the file lacks and
    /// “Received” has its Layer cabled from the Receiver. “Card Gesture”'s Tap and another
    /// pulse feed the Or “Either”.
    static func graph() -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file([3, 4])
        let patch = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), patch)

        let map = b.table(1, [0])
        b.link(b.slot(root, 3), map)
        let stored: [(port: UInt64, layer: UInt64)] = [(500, 42), (600, 42), (620, 99)]
        let entries = b.vector(stored.count)
        b.link(b.slot(map, 0), entries)
        for (index, value) in stored.enumerated() {
            let entry = b.table(2, [0, 1])
            b.link(entries + 4 + 4 * index, entry)
            b.number(b.slot(entry, 0), value.port, 8)
            let reference = b.table(11, [0, 10])
            b.link(b.slot(entry, 1), reference)
            b.number(b.slot(reference, 0), 13, 1)
            let object = b.table(5, [0, 4])
            b.link(b.slot(reference, 10), object)
            b.number(b.slot(object, 0), 4, 1)
            b.number(b.slot(object, 4), value.layer, 8)
        }

        let hierarchy = b.table(3, [1])
        b.link(b.slot(patch, 3), hierarchy)
        let children = b.vector(1)
        b.link(b.slot(hierarchy, 1), children)
        let card = b.table(3, [0])
        b.link(children + 4, card)
        b.number(b.slot(card, 0), 42, 8)

        typealias Port = (id: UInt64, name: String, type: UInt64, subtype: UInt64, tag: UInt64)
        let layerPort: (UInt64, String, UInt64) -> Port = { id, name, tag in (id, name, 13, 1, tag) }
        func gesture(_ base: UInt64) -> (inputs: [Port], outputs: [Port]) {
            ([layerPort(base, "Layer", 100), (base + 1, "Enable", 5, 0, 1)],
             [(base + 2, "Tap", 5, 0, 1001), (base + 3, "Down", 5, 1, 1002), (base + 4, "Position", 1, 1, 1010),
              (base + 5, "Velocity", 1, 2, 1004), (base + 6, "Translation", 1, 2, 1005)])
        }
        let patches: [(id: UInt64, builtin: UInt64, prototype: String?, name: String, inputs: [Port], outputs: [Port])] = [
            (42, 7000, nil, "Card", [], []),
            (50, 4001, "builtin.wirelessBroadcaster", "Broadcaster", [layerPort(500, "Value", 1)], [layerPort(501, "Value", 2)]),
            (51, 4001, "builtin.wirelessReceiver", "Receiver", [layerPort(510, "Value", 1)], [layerPort(511, "Value", 2)]),
            (60, 7504, nil, "Card Gesture", gesture(600).inputs, gesture(600).outputs),
            (61, 7504, nil, "Anywhere", gesture(610).inputs, gesture(610).outputs),
            (62, 7504, nil, "Missing", gesture(620).inputs, gesture(620).outputs),
            (63, 7504, nil, "Received", gesture(630).inputs, gesture(630).outputs),
            (64, 7500, nil, "Press", [(641, "Layer", 5, 0, 1), layerPort(640, "Enable", 100)],
             [(643, "", 5, 1, 1003), (642, "Tap", 5, 0, 1001)]),
            (70, 2000, nil, "Either", [(700, "", 5, 0, 0), (701, "", 5, 0, 0)], [(702, "", 5, 0, 0)]),
        ]
        let list = b.vector(patches.count)
        b.link(b.slot(patch, 9), list)
        for (index, source) in patches.enumerated() {
            let node = b.table(11, source.prototype == nil ? [0, 1, 4, 5, 6] : [0, 1, 2, 4, 5, 6])
            b.link(list + 4 + 4 * index, node)
            b.number(b.slot(node, 0), source.id, 8)
            b.number(b.slot(node, 1), source.builtin, 2)
            if let prototype = source.prototype {
                let text = b.string(prototype)
                b.link(b.slot(node, 2), text)
            }
            let label = b.string(source.name)
            b.link(b.slot(node, 4), label)
            for (slot, ports) in [(5, source.inputs), (6, source.outputs)] {
                let vector = b.vector(ports.count)
                b.link(b.slot(node, slot), vector)
                for (offset, port) in ports.enumerated() {
                    let table = b.table(5, [0, 1, 2, 3])
                    b.link(vector + 4 + 4 * offset, table)
                    b.number(b.slot(table, 0), port.id, 8)
                    b.number(b.slot(table, 1), port.tag, 8)
                    let name = b.string(port.name)
                    b.link(b.slot(table, 2), name)
                    let info = b.table(2, [0, 1])
                    b.number(b.slot(info, 0), port.type, 1)
                    b.number(b.slot(info, 1), port.subtype, 1)
                    b.link(b.slot(table, 3), info)
                }
            }
        }

        let cables: [(UInt64, UInt64, UInt64, UInt64)] = [
            (50, 501, 51, 510), (51, 511, 63, 630), (60, 603, 70, 700), (64, 643, 70, 701),
        ]
        let wires = b.vector(cables.count)
        b.link(b.slot(patch, 10), wires)
        for (index, cable) in cables.enumerated() {
            let table = b.table(4, [0, 1, 2, 3])
            b.link(wires + 4 + 4 * index, table)
            b.number(b.slot(table, 0), cable.0, 8)
            b.number(b.slot(table, 1), cable.1, 8)
            b.number(b.slot(table, 2), cable.2, 8)
            b.number(b.slot(table, 3), cable.3, 8)
        }
        return b.data
    }
}
