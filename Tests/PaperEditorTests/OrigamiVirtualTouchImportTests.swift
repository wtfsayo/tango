import Foundation
import Testing
@testable import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Virtual Touch (`builtin.virtualTouch`, builtin 5017; `VirtualTouchPatch.h`)
/// imports as `origamiVirtualTouch` with its stored Down, Position and Force and its cables,
/// stays editable through saving and reopening, and presses the imported prototype's own
/// Interactions and Touches a frame after it is told to, beside a real finger.
@MainActor
@Suite struct OrigamiVirtualTouchImportTests {
    let frame = 1.0 / 60.0

    /// Card, with an Interaction, is pressed by “Virtual Touch” (Position (50, 50), Force
    /// 0.5) while a finger holds Button, whose Interaction's Down is cabled into the Virtual
    /// Touch's. “Old Virtual Touch”, saved by prototype with untagged ports, holds a touch at
    /// (300, 600), where there is no layer. Touches lists them all.
    static func graph() -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file([3, 4])
        let patch = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), patch)

        enum Stored { case layer(UInt64), bool(Bool), point(Double, Double), number(Double) }
        let stored: [(port: UInt64, value: Stored)] = [
            (520, .layer(42)), (530, .layer(43)),
            (702, .point(50, 50)), (703, .number(0.5)),
            (801, .bool(true)), (802, .point(300, 600)),
        ]
        let map = b.table(1, [0])
        b.link(b.slot(root, 3), map)
        let entries = b.vector(stored.count)
        b.link(b.slot(map, 0), entries)
        for (index, value) in stored.enumerated() {
            let entry = b.table(2, [0, 1])
            b.link(entries + 4 + 4 * index, entry)
            b.number(b.slot(entry, 0), value.port, 8)
            let table: Int
            switch value.value {
            case let .layer(layer):
                table = b.table(11, [0, 10])
                b.number(b.slot(table, 0), 13, 1)
                let object = b.table(5, [0, 4])
                b.link(b.slot(table, 10), object)
                b.number(b.slot(object, 0), 4, 1)
                b.number(b.slot(object, 4), layer, 8)
            case let .bool(on):
                table = b.table(8, [0, 6])
                b.number(b.slot(table, 0), 5, 1)
                b.number(b.slot(table, 6), on ? 1 : 0, 1)
            case let .point(x, y):
                // FloatVec2F is a 16-byte struct in slot 2; slot 3 is left free for it.
                table = b.table(4, [0, 2])
                b.number(b.slot(table, 0), 1, 1)
                b.number(b.slot(table, 2), x.bitPattern, 8)
                b.number(b.slot(table, 2) + 8, y.bitPattern, 8)
            case let .number(number):
                table = OrigamiFixture.numberValue(&b, number)
            }
            b.link(b.slot(entry, 1), table)
        }

        let hierarchy = b.table(3, [1])
        b.link(b.slot(patch, 3), hierarchy)
        let children = b.vector(2)
        b.link(b.slot(hierarchy, 1), children)
        for (index, layer) in [UInt64(42), 43].enumerated() {
            let child = b.table(3, [0])
            b.link(children + 4 + 4 * index, child)
            b.number(b.slot(child, 0), layer, 8)
        }

        typealias Port = (id: UInt64, name: String, type: UInt64, subtype: UInt64, tag: UInt64)
        let patches: [(id: UInt64, builtin: UInt64, prototype: String?, name: String, inputs: [Port], outputs: [Port])] = [
            (42, 7000, nil, "Card", [], []),
            (43, 7000, nil, "Button", [], []),
            (52, 7500, nil, "Card Interaction", [(520, "Layer", 13, 1, 100), (521, "Enable", 5, 0, 1)],
             [(522, "Down", 5, 0, 1001), (523, "Tap", 5, 1, 1003)]),
            (53, 7500, nil, "Button Interaction", [(530, "Layer", 13, 1, 100), (531, "Enable", 5, 0, 1)],
             [(532, "Down", 5, 0, 1001), (533, "Tap", 5, 1, 1003)]),
            (60, 5005, nil, "Touches", [], [(601, "Touches", 13, 0, 1000)]),
            (70, 5017, "builtin.virtualTouch", "Virtual Touch",
             [(701, "Down", 5, 0, 1), (702, "Position", 1, 1, 2), (703, "Force", 0, 0, 3)], []),
            (80, 0, "builtin.virtualTouch", "Old Virtual Touch",
             [(801, "Down", 5, 0, 0), (802, "Position", 1, 1, 0), (803, "Force", 0, 0, 0)], []),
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

        let cables: [(UInt64, UInt64, UInt64, UInt64)] = [(53, 532, 70, 701)]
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

    /// Imported, with Card at the top-left and Button below it, both 100 points square.
    private func imported() throws -> PaperModel.Document {
        let result = try OrigamiImport.load(Self.graph())
        for dropped in ["could not be represented", "not supported", "was omitted", "unbound", "missing view"] {
            #expect(!result.warnings.contains { $0.contains(dropped) }, "\(result.warnings)")
        }
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        for (name, y) in [("Card", 0.0), ("Button", 200.0)] {
            let layer = try #require(document.screen.flattened.first { $0.name == name })
            document.screen.update(layer.id) {
                $0.set(.anchor, .point(.zero))
                $0.set(.position, .point(Point2(x: 0, y: y)))
                $0.set(.size, .size(Size2(width: 100, height: 100)))
            }
        }
        return try PaperModel.Document.decode(from: document.encoded())
    }

    private func node(_ document: PaperModel.Document, _ name: String) throws -> PatchNode {
        try #require(document.graph.nodes.first { $0.name == name })
    }

    private func listed(_ runtime: Runtime, _ touches: PatchNode) -> [[String: Value]] {
        runtime.outputValue(PortRef(node: touches.id, port: "touches"))?.arrayValue.map { entry in
            if case let .object(fields) = entry { fields } else { [:] }
        } ?? []
    }

    private func point(_ fields: [String: Value]) -> Point2? {
        guard case let .object(xy)? = fields["point"] else { return nil }
        return Point2(x: xy["x"]?.numberValue ?? .nan, y: xy["y"]?.numberValue ?? .nan)
    }

    @Test func storedValuesAndCablesImportAndSurviveReopening() throws {
        let document = try imported()
        let virtual = try node(document, "Virtual Touch"), old = try node(document, "Old Virtual Touch")
        let button = try node(document, "Button Interaction")
        #expect(virtual.kind == "origamiVirtualTouch" && old.kind == "origamiVirtualTouch")
        #expect(virtual.inputs["position"] == .point(Point2(x: 50, y: 50)))
        #expect(virtual.inputs["force"] == .number(0.5))
        #expect(old.inputs["down"] == .bool(true) && old.inputs["position"] == .point(Point2(x: 300, y: 600)))
        #expect(document.graph.connection(into: PortRef(node: virtual.id, port: "down"))?.from
            == PortRef(node: button.id, port: "down"))
    }

    @Test func libraryInsertionStartsWithoutATouch() throws {
        let store = DocumentStore()
        let items = LibraryItem.views + store.registry.library.map(LibraryItem.patch)
        let item = try #require(LibraryItem.search("simulated touch", in: items).first)
        let kind = try #require(item.kind)
        #expect(kind == "origamiVirtualTouch")
        #expect(item.guide != nil)
        let id = store.addPatch(kind)
        let touches = store.addPatch("origamiTouches")
        let document = try PaperModel.Document.decode(from: store.document.encoded())
        let patch = try #require(document.graph.node(id))
        #expect(patch.layerID == nil)
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(.init(node: touches, port: "touches")) == .array([]))
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func agentAuthoredTouchPressesAndReleasesWithoutHostInputAfterReopening() throws {
        let card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Point2(x: 20, y: 30)), .size: .size(Size2(width: 80, height: 80)),
        ])
        let screen = Layer(name: "Screen", kind: .screen, children: [card])
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(screen: screen)))
        let interaction = store.addInteraction(for: card.id)
        let touches = store.addPatch("origamiTouches")
        // A synthetic tap must not count as the Viewer input needed to review a link.
        store.apply("Connect Tap") { document in
            let link = document.graph.add(PatchNode(kind: OrigamiOpenURL.kind, inputs: ["url": .text("https://example.org")]))
            document.graph.connect(from: .init(node: interaction, port: "tap"), to: .init(node: link, port: "open"))
        }
        let reference = AssistantPrompt.reference(registry: store.registry, components: [])
        #expect(reference.contains("`origamiVirtualTouch` Virtual Touch"))
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_patch", "kind": "origamiVirtualTouch", "name": "Finger", "ref": "finger"],
            ["op": "set_inputs", "patch": "finger", "inputs": [
                "Down": true, "Position": ["x": 50, "y": 60], "Force": 0.75,
            ]],
        ]])
        try #require(!result.isError, "\(result.text)")
        let document = try PaperModel.Document.decode(from: store.document.encoded())
        let finger = try node(document, "Finger")
        #expect(finger.inputs["down"] == .bool(true))
        #expect(finger.inputs["position"] == .point(Point2(x: 50, y: 60)))
        #expect(finger.inputs["force"] == .number(0.75))
        let reader = try #require(document.graph.node(touches))
        let runtime = Runtime(document: document)
        var recordedInput = false
        runtime.interactionRecording = { event, _ in
            if event != nil { recordedInput = true }
        }
        let down = PortRef(node: interaction, port: "down")
        let tap = PortRef(node: interaction, port: "tap")
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(down) == .bool(false))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(down) == .bool(true))
        let held = listed(runtime, reader)
        #expect(held.count == 1)
        #expect(held.first.flatMap(point) == Point2(x: 50, y: 60))
        #expect(held.first?["force"] == .number(0.75))

        let reopened = DocumentStore(package: DocumentPackage(document: document))
        let release = AssistantToolbox(store: reopened).call("edit_document", input: ["operations": [
            ["op": "set_inputs", "patch": "Finger", "inputs": ["down": false]],
        ]])
        try #require(!release.isError, "\(release.text)")
        runtime.update(document: reopened.document)
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(down) == .bool(true))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(down) == .bool(false))
        #expect(runtime.outputValue(tap) == .pulse(true))
        #expect(listed(runtime, reader).isEmpty)
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(tap) == .pulse(false))
        #expect(runtime.openURLs.review == nil)
        #expect(runtime.takeEffects().isEmpty)
        #expect(!recordedInput)
    }

    @Test func aFingerOnButtonMakesTheVirtualTouchPressCardAFrameLater() throws {
        let document = try imported()
        let card = try node(document, "Card Interaction"), button = try node(document, "Button Interaction")
        let touches = try node(document, "Touches")
        let runtime = Runtime(document: document)
        let center = Point2(x: runtime.resolved.size.width / 2, y: runtime.resolved.size.height / 2)
        func out(_ patch: PatchNode, _ port: String) -> Value? { runtime.outputValue(PortRef(node: patch.id, port: port)) }

        // The old patch's touch lands on the second frame, on no layer, listed as given.
        runtime.tick(dt: frame)
        #expect(listed(runtime, touches).isEmpty)
        runtime.tick(dt: frame)
        let resting = listed(runtime, touches)
        #expect(resting.count == 1)
        #expect(resting.first.flatMap(point) == Point2(x: 300, y: 600))
        #expect(resting.first?["button"] == .text("None") && resting.first?["force"] == .number(0))
        #expect(out(card, "down") == .bool(false))

        // A finger on Button turns the Virtual Touch's Down on; Card is pressed the frame after.
        let finger = Point2(x: 50, y: 250)
        runtime.send(.touchBegan(id: 0, finger))
        runtime.tick(dt: frame)
        #expect(out(button, "down") == .bool(true))
        #expect(out(card, "down") == .bool(false))
        runtime.tick(dt: frame)
        #expect(out(card, "down") == .bool(true))
        let pressed = listed(runtime, touches)
        #expect(pressed.count == 3)
        #expect(pressed.first.flatMap(point) == finger - center && pressed.first?["button"] == .text("Left"))
        let cardTouch = try #require(pressed.first { point($0) == Point2(x: 50, y: 50) })
        #expect(cardTouch["force"] == .number(0.5) && cardTouch["button"] == .text("None"))

        // The finger lifts: Button taps now, and Card a frame later.
        runtime.send(.touchEnded(id: 0, finger))
        runtime.tick(dt: frame)
        #expect(out(button, "tap") == .pulse(true))
        #expect(out(card, "down") == .bool(true))
        runtime.tick(dt: frame)
        #expect(out(card, "down") == .bool(false))
        #expect(out(card, "tap") == .pulse(true))
        #expect(listed(runtime, touches).map(point) == [Point2(x: 300, y: 600)])
    }

    /// Edited, saved and reopened, the patches run as edited: the old one lets go, and the
    /// other, moved onto Card and held on, presses it.
    @Test func editsToTheImportedPatchesRunAfterReopening() throws {
        var document = try imported()
        let virtual = try node(document, "Virtual Touch"), old = try node(document, "Old Virtual Touch")
        let card = try node(document, "Card Interaction"), touches = try node(document, "Touches")
        document.graph.update(old.id) { $0.inputs["down"] = .bool(false) }
        document.graph.disconnect(input: PortRef(node: virtual.id, port: "down"))
        document.graph.update(virtual.id) {
            $0.inputs["down"] = .bool(true)
            $0.inputs["position"] = .point(Point2(x: 20, y: 80))
        }
        document = try PaperModel.Document.decode(from: document.encoded())

        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(PortRef(node: card.id, port: "down")) == .bool(true))
        #expect(listed(runtime, touches).map(point) == [Point2(x: 20, y: 80)])
    }
}
