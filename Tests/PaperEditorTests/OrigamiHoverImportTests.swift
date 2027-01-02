import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiHoverImportTests {
    @Test func taggedReadersFollowLayerAndEnableAfterReopening() throws {
        let imported = try OrigamiImport.load(Self.fixture())
        var document = try PaperModel.Document.decode(from: imported.package.document.encoded())
        func node(_ name: String) throws -> NodeID {
            try #require(document.graph.nodes.first { $0.name == name }?.id)
        }
        let source = try node("Target"), live = try node("Live"), attached = try node("Attached")
        let missing = try node("Missing"), dependent = try node("Dependent"), position = try node("Position")
        let card = try #require(document.screen.children.first?.id)
        document.screen.update(card) {
            $0.set(.anchor, .point(.zero))
            $0.set(.position, .point(.zero))
            $0.set(.size, .size(.init(width: 80, height: 80)))
        }
        let runtime = Runtime(document: document)
        func hovering(_ id: NodeID) -> Value? { runtime.outputValue(.init(node: id, port: "hovering")) }
        func edit(_ id: NodeID, _ port: String, _ value: Value) {
            document.graph.update(id) { $0.inputs[port] = value }
            runtime.update(document: document)
            #expect(runtime.settle(within: 0.1))
        }
        #expect(runtime.settle(within: 0.1))
        let center = Point2(x: runtime.resolved.size.width / 2, y: runtime.resolved.size.height / 2)
        let point = Point2(x: 10, y: 5)
        runtime.send(.hover(point))
        #expect(runtime.settle(within: 0.1))
        #expect(hovering(attached) == .bool(true))
        #expect(hovering(live) == .bool(true))
        #expect(runtime.outputValue(.init(node: position, port: "value")) == .point(point - center))
        #expect(hovering(missing) == .bool(false))
        #expect(hovering(dependent) == .bool(false))
        edit(missing, "layer", .text(card.uuidString))
        #expect(hovering(dependent) == .bool(true))
        edit(source, "value", .text("missing"))
        #expect(hovering(live) == .bool(false))
        #expect(runtime.outputValue(.init(node: position, port: "value")) == .point(.zero))
        edit(source, "value", .text(""))
        #expect(hovering(live) == .bool(true))
        edit(attached, "enabled", .bool(false))
        #expect(hovering(live) == .bool(false))
        edit(attached, "enabled", .bool(true))
        #expect(hovering(live) == .bool(true))
        runtime.send(.hover(nil))
        #expect(runtime.settle(within: 0.1))
        #expect(hovering(live) == .bool(false))
    }

    // HoverPatch.h tags, deliberately reordered and renamed. A stored card on Live
    // must not override the incoming Value. Missing still gates Dependent.
    private static func fixture() -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file([3, 4]), graph = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), graph)
        let map = b.table(1, [0]), entries = b.vector(4)
        b.link(b.slot(root, 3), map)
        b.link(b.slot(map, 0), entries)
        let stored: [(UInt64, UInt64)] = [(10, 42), (20, 42), (30, 42), (40, 99)]
        for (index, pair) in stored.enumerated() {
            let entry = b.table(2, [0, 1]), value = b.table(11, [0, 10]), object = b.table(5, [0, 4])
            b.link(entries + 4 + 4 * index, entry)
            b.number(b.slot(entry, 0), pair.0, 8)
            b.link(b.slot(entry, 1), value)
            b.number(b.slot(value, 0), 13, 1)
            b.link(b.slot(value, 10), object)
            b.number(b.slot(object, 0), 4, 1)
            b.number(b.slot(object, 4), pair.1, 8)
        }
        let hierarchy = b.table(3, [1]), children = b.vector(1), card = b.table(3, [0])
        b.link(b.slot(graph, 3), hierarchy)
        b.link(b.slot(hierarchy, 1), children)
        b.link(children + 4, card)
        b.number(b.slot(card, 0), 42, 8)
        let patches = b.vector(7)
        b.link(b.slot(graph, 9), patches)
        typealias Port = (id: UInt64, tag: UInt64, type: UInt64)
        func patch(_ index: Int, _ id: UInt64, _ builtin: UInt64, _ name: String, _ inputs: [Port], _ outputs: [Port]) {
            let node = b.table(11, builtin == 0 ? [0, 1, 2, 4, 5, 6] : [0, 1, 4, 5, 6])
            b.link(patches + 4 + 4 * index, node)
            b.number(b.slot(node, 0), id, 8)
            b.number(b.slot(node, 1), builtin, 2)
            if builtin == 0 {
                let prototype = b.string("builtin.layer.hover")
                b.link(b.slot(node, 2), prototype)
            }
            let label = b.string(name)
            b.link(b.slot(node, 4), label)
            for (slot, ports) in [(5, inputs), (6, outputs)] {
                let list = b.vector(ports.count)
                b.link(b.slot(node, slot), list)
                for (offset, port) in ports.enumerated() {
                    let item = b.table(5, [0, 1, 2, 3])
                    b.link(list + 4 + 4 * offset, item)
                    b.number(b.slot(item, 0), port.id, 8)
                    b.number(b.slot(item, 1), port.tag, 8)
                    let title = b.string(builtin == 4001 ? "Value" : "Renamed")
                    b.link(b.slot(item, 2), title)
                    let info = OrigamiFixture.typeInfo(&b, type: port.type, subtype: port.type == 5 ? 0 : 1)
                    b.link(b.slot(item, 3), info)
                }
            }
        }
        patch(0, 42, 7000, "Card", [], [])
        patch(1, 1, 4001, "Target", [(10, 1, 13)], [(11, 2, 13)])
        for (index, name) in ["Attached", "Live", "Missing", "Dependent"].enumerated() {
            let id = UInt64(index + 2), base = 10 * id
            patch(index + 2, id, id == 3 ? 0 : 7501, name, [(base + 1, 1, 5), (base, 100, 13)],
                  [(base + 3, 1010, 1), (base + 2, 1001, 5)])
        }
        patch(6, 6, 4001, "Position", [(60, 1, 1)], [(61, 2, 1)])
        let cables = b.vector(4)
        b.link(b.slot(graph, 10), cables)
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (1, 11), to: (3, 30))
        OrigamiFixture.cable(&b, vector: cables, index: 1, from: (2, 22), to: (3, 31))
        OrigamiFixture.cable(&b, vector: cables, index: 2, from: (3, 33), to: (6, 60))
        OrigamiFixture.cable(&b, vector: cables, index: 3, from: (4, 42), to: (5, 51))
        return b.data
    }
}
