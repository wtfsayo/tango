import Foundation
import Testing
@testable import PaperModel
import PaperEngine
@testable import PaperEditor

/// An Origami Scroll whose Content Layer arrives through a cable (a wireless Receiver here,
/// as stock components pass a layer) imports with that cable into its Content Layer, and
/// scrolls whichever layer it names, measured from that layer and its parent rather than
/// from the layer the file happens to store on the port (ScrollPatch.cpp
/// `layerPatchIndexPathFromLoop`, `getLayerMustCheckIfValid(layerInfo.parentLayerPath)`).
@MainActor
@Suite struct OrigamiCabledScrollImportTests {
    let frame = 1.0 / 60.0

    @Test func aCabledContentLayerKeepsItsCableAndScrollsTheLayerItNamesAfterReopening() throws {
        let result = try OrigamiImport.load(Self.graph())
        for dropped in ["could not be represented", "no supported", "omitted", "unbound", "missing view"] {
            #expect(!result.warnings.contains { $0.contains(dropped) }, "\(result.warnings)")
        }
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        func node(_ name: String) throws -> PatchNode { try #require(document.graph.nodes.first { $0.name == name }) }
        func layer(_ name: String) throws -> Layer { try #require(document.screen.flattened.first { $0.name == name }) }
        let a = try layer("A"), b = try layer("B"), viewportA = try layer("Viewport A"), viewportB = try layer("Viewport B")
        let scroll = try node("Scroll"), broadcaster = try node("Broadcaster"), receiver = try node("Receiver")

        #expect(scroll.kind == "scroll")
        #expect(scroll.inputs["modeX"] == .number(0) && scroll.inputs["modeY"] == .number(1))
        #expect(broadcaster.inputs["value"] == .text(a.id.uuidString))
        // The layer the file stores on the port stays attached for editing; the cable decides.
        #expect(scroll.layerID == b.id)
        #expect(scroll.inputs[OrigamiLayerTarget.port] == .text(b.id.uuidString))
        let cable = PortRef(node: scroll.id, port: OrigamiLayerTarget.port)
        #expect(document.graph.connection(into: cable)?.from == PortRef(node: receiver.id, port: "value"))
        // Nothing binds the stored layer's or its parent's size: they come from what the cable names.
        for port in ["viewportWidth", "viewportHeight", "contentWidth", "contentHeight", "min", "page"] {
            #expect(document.graph.connection(into: PortRef(node: scroll.id, port: port)) == nil, "\(port)")
        }
        #expect(!document.graph.nodes.contains { $0.name == "Scroll limit" })

        // Lay the views out: two clipping viewports side by side, A 1000 tall, B 600 tall.
        document.screen.set(.size, .size(Size2(width: 400, height: 400)))
        let placed: [(LayerID, Point2, Size2, Bool)] = [
            (viewportA.id, .zero, Size2(width: 200, height: 300), true),
            (a.id, .zero, Size2(width: 200, height: 1000), false),
            (viewportB.id, Point2(x: 200, y: 0), Size2(width: 200, height: 300), true),
            (b.id, .zero, Size2(width: 200, height: 600), false),
        ]
        for (id, position, size, clips) in placed {
            document.screen.update(id) {
                $0.set(.anchor, .point(.zero))
                $0.set(.position, .point(position))
                $0.set(.size, .size(size))
                if clips { $0.set(.clips, .bool(true)) }
            }
        }
        let connections = document.graph.connections.count
        let reopened = try PaperModel.Document.decode(from: document.encoded())
        #expect(reopened.graph.connections.count == connections)
        #expect(reopened.graph.connection(into: cable)?.from == PortRef(node: receiver.id, port: "value"))

        func offset(_ runtime: Runtime) -> Double {
            runtime.outputValue(PortRef(node: scroll.id, port: "offsetY"))?.numberValue ?? .nan
        }
        func fling(_ runtime: Runtime, x: Double) {
            var point = Point2(x: x, y: 290)
            runtime.send(.touchDown(point))
            runtime.tick(dt: frame)
            for _ in 0..<8 {
                point.y -= 30
                runtime.send(.touchMoved(point))
                runtime.tick(dt: frame)
            }
            runtime.send(.touchUp(point))
            runtime.tick(dt: frame)
            runtime.advance(seconds: 4)
        }

        // The Broadcaster names A: a hard flick there rests at A's end, and B does not scroll.
        var runtime = Runtime(document: reopened)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        fling(runtime, x: 300)
        #expect(offset(runtime) == 0)
        fling(runtime, x: 100)
        #expect(abs(offset(runtime) + 700) <= 0.5)

        var disconnected = reopened
        disconnected.graph.disconnect(input: cable)
        runtime = Runtime(document: try PaperModel.Document.decode(from: disconnected.encoded()))
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        fling(runtime, x: 300)
        #expect(abs(offset(runtime) + 300) <= 0.5)
        disconnected.graph.update(scroll.id) { $0.inputs["layer"] = .text(a.id.uuidString) }
        runtime.update(document: disconnected)
        runtime.tick(dt: frame)
        fling(runtime, x: 100)
        #expect(abs(offset(runtime) + 700) <= 0.5)

        // Naming B on the Broadcaster, saved and reopened, moves the Scroll to B and its bounds.
        var edited = reopened
        edited.graph.update(broadcaster.id) { $0.inputs["value"] = .text(b.id.uuidString) }
        let again = try PaperModel.Document.decode(from: edited.encoded())
        #expect(again.graph.connections.count == connections)
        #expect(again.graph.connection(into: cable)?.from == PortRef(node: receiver.id, port: "value"))
        runtime = Runtime(document: again)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        fling(runtime, x: 100)
        #expect(offset(runtime) == 0)
        fling(runtime, x: 300)
        #expect(abs(offset(runtime) + 300) <= 0.5)
    }

    /// Viewport A holding A, and Viewport B holding B. A Broadcaster holds A for a Receiver
    /// cabled into the Scroll's Content Layer, which stores B as a component's port would.
    /// Scroll X is Off and Scroll Y Free.
    static func graph() -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file([3, 4])
        let patch = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), patch)

        // The layers on the Broadcaster's Value and the Scroll's Content Layer, and the Scroll's axes.
        let map = b.table(1, [0])
        b.link(b.slot(root, 3), map)
        enum Stored { case layer(UInt64), number(Double) }
        let stored: [(port: UInt64, value: Stored)] = [(500, .layer(46)), (520, .layer(48)), (522, .number(0)), (523, .number(1))]
        let entries = b.vector(stored.count)
        b.link(b.slot(map, 0), entries)
        for (index, entry) in stored.enumerated() {
            let table = b.table(2, [0, 1])
            b.link(entries + 4 + 4 * index, table)
            b.number(b.slot(table, 0), entry.port, 8)
            switch entry.value {
            case let .layer(layer):
                let reference = b.table(11, [0, 10])
                b.link(b.slot(table, 1), reference)
                b.number(b.slot(reference, 0), 13, 1)
                let object = b.table(5, [0, 4])
                b.link(b.slot(reference, 10), object)
                b.number(b.slot(object, 0), 4, 1)
                b.number(b.slot(object, 4), layer, 8)
            case let .number(number):
                let value = OrigamiFixture.numberValue(&b, number)
                b.link(b.slot(table, 1), value)
            }
        }

        let hierarchy = b.table(3, [1])
        b.link(b.slot(patch, 3), hierarchy)
        let viewports: [(UInt64, UInt64)] = [(45, 46), (47, 48)]
        let children = b.vector(viewports.count)
        b.link(b.slot(hierarchy, 1), children)
        for (index, (viewport, content)) in viewports.enumerated() {
            let parent = b.table(3, [0, 1])
            b.link(children + 4 + 4 * index, parent)
            b.number(b.slot(parent, 0), viewport, 8)
            let nested = b.vector(1)
            b.link(b.slot(parent, 1), nested)
            let child = b.table(3, [0])
            b.link(nested + 4, child)
            b.number(b.slot(child, 0), content, 8)
        }

        typealias Port = (id: UInt64, name: String, type: UInt64, subtype: UInt64, tag: UInt64)
        let layerPort: (UInt64, String, UInt64) -> Port = { id, name, tag in (id, name, 13, 1, tag) }
        // ScrollPatch.h's Ports: Enable 1, LayerID 100, X 1000, Y 1001, Scroll X 1010,
        // Scroll Y 1011, Page X 1020, Page Y 1021, Settings 1050.
        let patches: [(id: UInt64, builtin: UInt64, prototype: String?, name: String, inputs: [Port], outputs: [Port])] = [
            (45, 7000, nil, "Viewport A", [], []),
            (46, 7000, nil, "A", [], []),
            (47, 7000, nil, "Viewport B", [], []),
            (48, 7000, nil, "B", [], []),
            (50, 4001, "builtin.wirelessBroadcaster", "Broadcaster", [layerPort(500, "Value", 1)], [layerPort(501, "Value", 2)]),
            (51, 4001, "builtin.wirelessReceiver", "Receiver", [layerPort(510, "Value", 1)], [layerPort(511, "Value", 2)]),
            (52, 7502, nil, "Scroll",
             [layerPort(520, "Content Layer", 100), (521, "Enable", 5, 0, 1), (522, "Scroll X", 6, 0, 1010),
              (523, "Scroll Y", 6, 0, 1011), (524, "Settings", 13, 0, 1050)],
             [(525, "X", 0, 0, 1000), (526, "Y", 0, 0, 1001), (527, "Page X", 6, 0, 1020), (528, "Page Y", 6, 0, 1021)]),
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
                    let name = b.string(source.builtin == 7502 ? "" : port.name)
                    b.link(b.slot(table, 2), name)
                    let info = b.table(2, [0, 1])
                    b.number(b.slot(info, 0), port.type, 1)
                    b.number(b.slot(info, 1), port.subtype, 1)
                    b.link(b.slot(table, 3), info)
                }
            }
        }

        let cables: [(UInt64, UInt64, UInt64, UInt64)] = [(50, 501, 51, 510), (51, 511, 52, 520)]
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
