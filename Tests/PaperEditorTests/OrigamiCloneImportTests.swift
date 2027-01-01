import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperEditor

/// Origami's Clone Layer (builtin 7026) comes in as a view that mirrors the view its Layer
/// names: stored, through a cable, or missing. Its choice is editable and saved.
@MainActor
@Suite struct OrigamiCloneImportTests {
    let frame = 1.0 / 60.0

    @Test func copyingCloneBeforeSourceRelinksOnlyWhenBothTravel() throws {
        let package = try OrigamiImport.load(Self.graph()).package
        let store = DocumentStore(package: package)
        let screen = package.document.screen
        let card = try #require(screen.flattened.first { $0.name == "Card" })
        let clone = try #require(screen.flattened.first { $0.name == "Stored" })
        var fragment = DocumentFragment()
        fragment.layers = [clone, card]
        let both = try #require(store.insertCopy(fragment, into: screen.id, home: nil, actionName: "Duplicate"))
        fragment.layers = [clone]
        let alone = try #require(store.insertCopy(fragment, into: screen.id, home: nil, actionName: "Duplicate"))
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(reopened.screen.find(both.layers[0])?.cloneSource == both.layers[1])
        #expect(reopened.screen.find(alone.layers[0])?.cloneSource == card.id)
    }

    @Test func clonesKeepTheirSourcesCablesAndEditableChoice() throws {
        let result = try OrigamiImport.load(Self.graph())
        #expect(!result.warnings.contains { $0.contains("approximated as a plain view") }, "\(result.warnings)")
        #expect(!result.warnings.contains { $0.contains("“Layer”") }, "\(result.warnings)")
        #expect(result.warnings.contains { $0.contains("Clone Layer “Missing” names missing view 99") })
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        func layer(_ name: String) throws -> Layer { try #require(document.screen.flattened.first { $0.name == name }) }
        let card = try layer("Card"), stored = try layer("Stored"), cabled = try layer("Cabled"), missing = try layer("Missing")

        for clone in [stored, cabled, missing] {
            #expect(clone.isClone && clone.origamiTransform == true, "\(clone.name)")
            #expect(clone.applicable.contains(.cloneLayer) && !clone.applicable.contains(.fill), "\(clone.name)")
        }
        #expect(!card.isClone)
        #expect(stored.cloneSource == card.id)
        #expect(cabled.cloneSource == nil)
        #expect(missing.value(.cloneLayer) == .text("missing") && missing.cloneSource == nil)
        let receiver = try #require(document.graph.nodes.first { $0.name == "Receiver" })
        let cabledView = try #require(document.graph.viewNode(layer: cabled.id))
        #expect(document.graph.connection(into: PortRef(node: cabledView.id, port: LayerProperty.cloneLayer.rawValue))?.from
            == PortRef(node: receiver.id, port: "value"))

        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        var linked = runtime.resolved.linkingClones()
        func mirror(_ clone: Layer) -> ResolvedLayer? {
            linked.find(clone.id)?.cloneMirror.first
        }
        #expect(mirror(stored)?.id == OrigamiClone.mirrorID(of: card.id, in: .init(layer: stored.id, instance: 0)))
        #expect(mirror(cabled)?.id == OrigamiClone.mirrorID(of: card.id, in: .init(layer: cabled.id, instance: 0)))
        #expect(mirror(missing) == nil)

        // Picking the card in the Inspector's Layer menu links the third clone too, and stays.
        let store = DocumentStore(package: DocumentPackage(document: document))
        store.setProperty(.cloneLayer, of: missing.id, to: .text(card.id.uuidString))
        let edited = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(edited.screen.find(missing.id)?.cloneSource == card.id)
        runtime.update(document: edited)
        runtime.tick(dt: frame)
        linked = runtime.resolved.linkingClones()
        #expect(mirror(missing)?.id == OrigamiClone.mirrorID(of: card.id, in: .init(layer: missing.id, instance: 0)))
    }

    /// Card; a Clone Layer storing Card; one whose Layer a Receiver feeds from a Broadcaster
    /// holding Card; one storing a layer that is not in the file.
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
        let layerIDs: [UInt64] = [42, 60, 61, 62]
        let children = b.vector(layerIDs.count)
        b.link(b.slot(hierarchy, 1), children)
        for (index, id) in layerIDs.enumerated() {
            let child = b.table(3, [0])
            b.link(children + 4 + 4 * index, child)
            b.number(b.slot(child, 0), id, 8)
        }

        typealias Port = (id: UInt64, name: String, type: UInt64, subtype: UInt64, tag: UInt64)
        let layerPort: (UInt64, String, UInt64) -> Port = { id, name, tag in (id, name, 13, 1, tag) }
        let patches: [(id: UInt64, builtin: UInt64, prototype: String?, name: String, inputs: [Port], outputs: [Port])] = [
            (42, 7000, nil, "Card", [], []),
            (60, 7026, "builtin.layer.clone", "Stored", [layerPort(600, "Layer", 175)], []),
            (61, 7026, "builtin.layer.clone", "Cabled", [layerPort(610, "Layer", 175)], []),
            (62, 7026, "builtin.layer.clone", "Missing", [layerPort(620, "Layer", 175)], []),
            (50, 4001, "builtin.wirelessBroadcaster", "Broadcaster", [layerPort(500, "Value", 1)], [layerPort(501, "Value", 2)]),
            (51, 4001, "builtin.wirelessReceiver", "Receiver", [layerPort(510, "Value", 1)], [layerPort(511, "Value", 2)]),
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

        let cables: [(UInt64, UInt64, UInt64, UInt64)] = [(50, 501, 51, 510), (51, 511, 61, 610)]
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
