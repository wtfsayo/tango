import Foundation
import Testing
@testable import PaperModel
import PaperEngine
@testable import PaperEditor

/// Layers reach an Interaction's and a Layer Info's Layer through cables, as stock
/// components wire them: a wireless Broadcaster holding a layer feeds Receivers, and a
/// Layer Info's Parent feeds another Layer Info. The cables stay, editable, and the
/// patches follow the layer they carry instead of standing for the whole screen.
@MainActor
@Suite struct OrigamiLayerTargetImportTests {
    let frame = 1.0 / 60.0

    @Test func receiversAndParentsKeepTheirCablesAndPickTheirViews() throws {
        let result = try OrigamiImport.load(Self.graph())
        for dropped in ["could not be represented", "no supported target", "unbound", "missing view"] {
            #expect(!result.warnings.contains { $0.contains(dropped) }, "\(result.warnings)")
        }
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        func node(_ name: String) throws -> PatchNode { try #require(document.graph.nodes.first { $0.name == name }) }
        func layer(_ name: String) throws -> Layer { try #require(document.screen.flattened.first { $0.name == name }) }
        let card = try layer("Card"), container = try layer("Container"), child = try layer("Child")
        let broadcaster = try node("Broadcaster"), receiver = try node("Receiver")
        let interaction = try node("Interaction")
        let own = try node("Child Info"), parent = try node("Parent Info"), received = try node("Card Info")

        #expect(broadcaster.inputs["value"] == .text(card.id.uuidString))
        #expect(document.graph.connection(into: PortRef(node: receiver.id, port: "value"))?.from
            == PortRef(node: broadcaster.id, port: "value"))
        // No view stands in for the one the cable names, the screen least of all.
        #expect(interaction.origamiInteraction == true && interaction.layerID == nil)
        #expect(parent.layerID == nil && received.layerID == nil)
        #expect(own.layerID == child.id)
        #expect(document.graph.connection(into: PortRef(node: interaction.id, port: "layer"))?.from
            == PortRef(node: receiver.id, port: "value"))
        #expect(document.graph.connection(into: PortRef(node: received.id, port: "layer"))?.from
            == PortRef(node: receiver.id, port: "value"))
        #expect(document.graph.connection(into: PortRef(node: parent.id, port: "layer"))?.from
            == PortRef(node: own.id, port: "parent"))

        let placed: [(LayerID, Point2, Size2)] = [
            (card.id, .zero, Size2(width: 100, height: 100)),
            (container.id, Point2(x: 0, y: 200), Size2(width: 200, height: 100)),
            (child.id, .zero, Size2(width: 50, height: 50)),
        ]
        for (id, position, size) in placed {
            document.screen.update(id) {
                $0.set(.anchor, .point(.zero))
                $0.set(.position, .point(position))
                $0.set(.size, .size(size))
            }
        }
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        func out(_ patch: PatchNode, _ port: String) -> Value? { runtime.outputValue(PortRef(node: patch.id, port: port)) }
        #expect(out(received, "enabled") == .bool(true))
        #expect(out(received, "size") == .size(Size2(width: 100, height: 100)))
        #expect(out(own, "parent") == .text(container.id.uuidString))
        #expect(out(parent, "enabled") == .bool(true))
        #expect(out(parent, "size") == .size(Size2(width: 200, height: 100)))

        func press(_ point: Point2) -> Value? {
            runtime.send(.touchDown(point))
            runtime.tick(dt: frame)
            let down = out(interaction, "down")
            runtime.send(.touchUp(point))
            runtime.tick(dt: frame)
            return down
        }
        #expect(press(Point2(x: 50, y: 50)) == .bool(true))
        #expect(press(Point2(x: 50, y: 250)) == .bool(false))
    }

    /// Card, and Container holding Child. A Broadcaster holds Card for a Receiver, which
    /// feeds an Interaction and “Card Info”; “Child Info” reads Child, and its Parent feeds
    /// “Parent Info”.
    static func graph() -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file([3, 4])
        let patch = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), patch)

        // The layers stored on the Broadcaster's Value and on Child Info's Layer.
        let map = b.table(1, [0])
        b.link(b.slot(root, 3), map)
        let stored: [(port: UInt64, layer: UInt64)] = [(500, 42), (530, 46)]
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
        let children = b.vector(2)
        b.link(b.slot(hierarchy, 1), children)
        let card = b.table(3, [0])
        b.link(children + 4, card)
        b.number(b.slot(card, 0), 42, 8)
        let container = b.table(3, [0, 1])
        b.link(children + 8, container)
        b.number(b.slot(container, 0), 45, 8)
        let nested = b.vector(1)
        b.link(b.slot(container, 1), nested)
        let child = b.table(3, [0])
        b.link(nested + 4, child)
        b.number(b.slot(child, 0), 46, 8)

        typealias Port = (id: UInt64, name: String, type: UInt64, subtype: UInt64, tag: UInt64)
        let layerPort: (UInt64, String, UInt64) -> Port = { id, name, tag in (id, name, 13, 1, tag) }
        let patches: [(id: UInt64, builtin: UInt64, prototype: String?, name: String, inputs: [Port], outputs: [Port])] = [
            (42, 7000, nil, "Card", [], []),
            (45, 7000, nil, "Container", [], []),
            (46, 7000, nil, "Child", [], []),
            (50, 4001, "builtin.wirelessBroadcaster", "Broadcaster", [layerPort(500, "Value", 1)], [layerPort(501, "Value", 2)]),
            (51, 4001, "builtin.wirelessReceiver", "Receiver", [layerPort(510, "Value", 1)], [layerPort(511, "Value", 2)]),
            (52, 7500, nil, "Interaction", [layerPort(520, "Layer", 100), (521, "Enable", 5, 0, 1)],
             [(522, "Down", 5, 0, 1001), (523, "Tap", 5, 1, 1003)]),
            (53, 7100, nil, "Child Info", [layerPort(530, "Layer", 100)], [layerPort(534, "Parent", 1004)]),
            (54, 7100, nil, "Parent Info", [layerPort(540, "Layer", 100)],
             [(541, "Enabled", 5, 0, 1000), (542, "Size", 1, 2, 1002)]),
            (55, 7100, nil, "Card Info", [layerPort(550, "Layer", 100)],
             [(551, "Enabled", 5, 0, 1000), (552, "Size", 1, 2, 1002)]),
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
            (50, 501, 51, 510), (51, 511, 52, 520), (51, 511, 55, 550), (53, 534, 54, 540),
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
