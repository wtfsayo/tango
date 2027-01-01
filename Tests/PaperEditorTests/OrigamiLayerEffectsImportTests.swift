import AppKit
import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperRender
@testable import PaperEditor

/// Origami's Effects: a layer's stored LayerEffects (port 39), the effect patches and the
/// Layer Effect Combiner (Engine/builtins/layer_effect_patches.cpp) import as editable
/// patches and stored chains, in order, live after reopening.
@Suite struct OrigamiLayerEffectsImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    /// A stored LAYER_EFFECTS ValueF (type 26, LayerEffectsF in field 18) written into `b`.
    static func effectsValue(_ b: inout OrigamiFixture.Builder, _ effects: [LayerEffect]) -> Int {
        let value = b.table(19, [0, 18])
        b.number(b.slot(value, 0), 26, 1)
        let stack = b.table(1, [0])
        b.link(b.slot(value, 18), stack)
        let list = b.vector(effects.count)
        b.link(b.slot(stack, 0), list)
        for (index, effect) in effects.enumerated() {
            let entry = b.table(4, effect.parameters.isEmpty ? [0, 1, 2] : [0, 1, 2, 3])
            b.link(list + 4 + index * 4, entry)
            let filter = b.string(effect.filter)
            b.link(b.slot(entry, 0), filter)
            let input = b.string(effect.input)
            b.link(b.slot(entry, 1), input)
            b.number(b.slot(entry, 2), effect.amount.bitPattern, 8)
            guard !effect.parameters.isEmpty else { continue }
            let map = b.table(2, [0, 1])
            b.link(b.slot(entry, 3), map)
            b.number(b.slot(map, 0), 1, 1)
            let entries = b.vector(effect.parameters.count)
            b.link(b.slot(map, 1), entries)
            for (i, name) in effect.parameters.keys.sorted().enumerated() {
                let pair = b.table(2, [0, 1])
                b.link(entries + 4 + 4 * i, pair)
                let key = b.string(name)
                b.link(b.slot(pair, 0), key)
                switch effect.parameters[name] {
                case let .bool(value)?:
                    let flag = b.table(8, [0, 7])
                    b.link(b.slot(pair, 1), flag)
                    b.number(b.slot(flag, 0), 8, 1)
                    b.number(b.slot(flag, 7), value ? 1 : 0, 1)
                case let .object(reference)?:
                    let image = b.table(7, [0, 6])
                    b.link(b.slot(pair, 1), image)
                    b.number(b.slot(image, 0), 7, 1)
                    let resource = b.table(2, [1]) // ResourceReferenceF defaults to IMAGE.
                    b.link(b.slot(image, 6), resource)
                    b.number(b.slot(resource, 1), UInt64(reference["id"]!.textValue)!, 8)
                default: preconditionFailure("Unsupported effect fixture parameter")
                }
            }
        }
        return value
    }

    static let invert = LayerEffect.Kind.invert.effect(0)
    static let meteor = LayerEffect(filter: "DiamondMeteor", input: "inputAmount", amount: 2)
    static let hardBlur = LayerEffect.Kind.blur.effect(4, hardEdges: true)
    static let sepia = LayerEffect.Kind.sepia.effect(0.5)

    @Test func patchesAndStoredChainsImportAsTangoDrawsThem() throws {
        var b = OrigamiFixture.Builder()
        let card = Self.effectsValue(&b, [Self.invert, Self.meteor, Self.hardBlur])
        let third = Self.effectsValue(&b, [Self.sepia])
        let effects = { (id: UInt64, table: Int?) in Port(id: id, name: "Effects", defaultTable: table, type: 26, tag: 39) }
        var graph = OrigamiGraph(data: b.data, assets: [:], sourceProfile: .sRGB)
        graph.patches = [
            1: .init(builtin: 7000, prototype: "builtin.layer.layer", name: "Card", inputs: [effects(17, card)], outputs: []),
            2: .init(builtin: 7000, prototype: "builtin.layer.layer", name: "Tile", inputs: [effects(27, nil)], outputs: []),
            3: .init(builtin: 4029, prototype: "builtin.blurLayerEffect", name: "", inputs: [
                Port(id: 31, name: "Radius", defaultValue: .number(140), type: 0, tag: 1103),
                Port(id: 32, name: "Hard Edges", defaultValue: .bool(true), type: 5, tag: 1105),
            ], outputs: [Port(id: 33, name: "Layer Effect", type: 26, tag: 1200)]),
            4: .init(builtin: 4034, prototype: "builtin.invertLayerEffect", name: "Flip", inputs: [],
                     outputs: [Port(id: 41, name: "Layer Effect", type: 26, tag: 1200)]),
            5: .init(builtin: 4036, prototype: "builtin.layerEffectCombiner", name: "", inputs: [
                Port(id: 51, name: "", type: 26), Port(id: 52, name: "", type: 26),
                Port(id: 53, name: "", defaultTable: third, type: 26),
            ], outputs: [Port(id: 54, name: "Layer Effects", type: 26, tag: 1200)]),
            6: .init(builtin: 4039, prototype: "builtin.meteorLayerEffect", name: "", inputs: [],
                     outputs: [Port(id: 61, name: "Layer Effect", type: 26, tag: 1200)]),
        ]
        graph.patchOrder = [1, 2, 3, 4, 5, 6]
        graph.connections = [(3, 33, 5, 51), (4, 41, 5, 52), (5, 54, 2, 27)]
        try graph.createNodes()

        let cardValue = try #require(graph.layers[1]).value(.effects)
        #expect(LayerEffect.chain(cardValue) == [Self.invert, Self.meteor, Self.hardBlur])
        #expect(LayerEffect.drawn(cardValue, on: .view) == [Self.invert, Self.hardBlur])
        #expect(graph.warnings.contains { $0.contains("Card") && $0.contains("DiamondMeteor") && $0.contains("does not draw") })
        // The cabled Tile stores none: its cable is mapped to its Effects.
        #expect(graph.layers[2]?.properties[.effects] == nil)
        #expect(graph.ports[2]?[27] == LayerProperty.effects.rawValue)

        let blur = try #require(graph.nodes[3])
        #expect(blur.kind == LayerEffect.Kind.blur.patchKind && blur.name == nil)
        #expect(blur.inputs == ["radius": .number(140), "hardEdges": .bool(true)])
        #expect(graph.ports[3] == [31: "radius", 32: "hardEdges", 33: "effect"])
        #expect(graph.nodes[4]?.kind == LayerEffect.Kind.invert.patchKind && graph.nodes[4]?.name == "Flip")
        let combiner = try #require(graph.nodes[5])
        #expect(combiner.kind == LayerEffect.combinerKind && combiner.inputCount == 3)
        #expect(graph.ports[5] == [51: "effects0", 52: "effects1", 53: "effects2", 54: "effects"])
        #expect(combiner.inputs == ["effects2": LayerEffect.stored([Self.sepia])])
        #expect(graph.nodes[6]?.kind == "origamiMeteorEffect")
        #expect(graph.ports[6]?[61] == "effect")
        #expect(graph.warnings.contains { $0.contains("Meteor Effect") && $0.contains("does not draw") })
    }

    @Test func supportedDiamondSettingsAndCablesDrawAfterReopening() throws {
        let mask = LayerEffect(filter: "DiamondVariableBlur", input: "", amount: 9, parameters: [
            "inputDither": .bool(true),
            "inputMaskImage": .object(["type": .number(7), "id": .text("18446744073709551610")]),
        ])
        let (package, warnings) = try OrigamiImport.load(EffectsFixture.graph(extra: mask), sourceProfile: .sRGB)
        #expect(warnings.contains { $0.contains("DiamondVariableBlur") && $0.contains("does not draw") })
        #expect(!warnings.contains { $0.contains("DiamondAlphaSmoothThreshold") })
        var document = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(package.document))
        let card = try #require(document.screen.flattened.first { $0.name == "Card" })
        #expect(LayerEffect.chain(card.value(.effects)) == [Self.invert, mask])
        let tile = try #require(document.screen.flattened.first { $0.name == "Tile" })
        let control = try #require(document.graph.nodes.first { $0.name == "Threshold" })
        let threshold = try #require(document.graph.nodes.first { $0.kind == "origamiAlphaSmoothThresholdEffect" })
        #expect(document.graph.connections.contains(Connection(from: PortRef(node: control.id, port: "value"),
                                                                to: PortRef(node: threshold.id, port: "amount"))))
        for amount in [0.75, 0.25] {
            if amount == 0.25 { document.graph.update(control.id) { $0.inputs["value"] = .number(amount) } }
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let chain = try #require(runtime.resolvedLayer(tile.id)).value(.effects)
            let expected = LayerEffect(filter: "DiamondAlphaSmoothThreshold", input: "", amount: amount, parameters: [
                "inputStart": .number(0.125), "inputEnd": .number(0.875),
                "inputColor": .object(["X": .number(1), "Y": .number(0), "Z": .number(0.5), "W": .number(0.5)]),
            ])
            #expect(LayerEffect.chain(chain) == [LayerEffect.Kind.brightness.effect(0.5), expected, Self.invert])
            #expect(LayerEffect.drawn(chain, on: .view) == [LayerEffect.Kind.brightness.effect(0.5), expected, Self.invert])
        }
        document.graph.update(threshold.id) { $0.inputs["start"] = .number(0.4) }
        let edited = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        let runtime = Runtime(document: edited)
        runtime.tick(dt: 0)
        let chain = LayerEffect.chain(try #require(runtime.resolvedLayer(tile.id)).value(.effects))
        #expect(chain.first { $0.filter == "DiamondAlphaSmoothThreshold" }?.parameters["inputStart"] == .number(0.4))
        let tinted = color(edited, at: Point2(x: 150, y: 50))
        #expect(tinted.green > tinted.red && tinted.green > tinted.blue, "\(tinted)")
    }

    /// Video, HLS and Lottie layers keep a stored chain and take a cabled one, as Origami's
    /// renderer wraps any content layer with effects (`DRCARenderLayerHostPlan`), and none of
    /// them is named. A kind Tango cannot filter keeps none and is named; an empty stored
    /// chain says nothing.
    @Test func mediaLayersKeepTheirEffectsAndOnlyAKindTangoCannotFilterIsNamed() throws {
        var b = OrigamiFixture.Builder()
        let chain = Self.effectsValue(&b, [Self.invert])
        let sepia = Self.effectsValue(&b, [Self.sepia, Self.meteor])
        let empty = Self.effectsValue(&b, [])
        let effects = { (id: UInt64, table: Int?) in Port(id: id, name: "Effects", defaultTable: table, type: 26, tag: 39) }
        var graph = OrigamiGraph(data: b.data, assets: [:], sourceProfile: .sRGB)
        graph.patches = [
            1: .init(builtin: 7007, prototype: "builtin.layer.video", name: "Clip", inputs: [effects(11, chain)], outputs: []),
            2: .init(builtin: 7000, prototype: "builtin.layer.layer", name: "Plain", inputs: [effects(21, empty)], outputs: []),
            3: .init(builtin: 7021, prototype: "builtin.layer.lottie", name: "Spinner", inputs: [effects(31, sepia)], outputs: []),
            4: .init(builtin: 7012, prototype: "builtin.layer.hls", name: "Broadcast", inputs: [effects(41, chain)], outputs: []),
            5: .init(builtin: 4034, prototype: "builtin.invertLayerEffect", name: "Flip", inputs: [],
                     outputs: [Port(id: 51, name: "Layer Effect", type: 26, tag: 1200)]),
        ]
        graph.patchOrder = [1, 2, 3, 4, 5]
        graph.connections = [(5, 51, 4, 41)]
        try graph.createNodes()
        let clip = try #require(graph.layers[1])
        #expect(clip.kind == .video && LayerEffect.chain(clip.value(.effects)) == [Self.invert])
        #expect(LayerEffect.drawn(clip.value(.effects), on: .video) == [Self.invert])
        let spinner = try #require(graph.layers[3])
        #expect(spinner.kind == .lottie && LayerEffect.chain(spinner.value(.effects)) == [Self.sepia, Self.meteor])
        #expect(LayerEffect.drawn(spinner.value(.effects), on: .lottie) == [Self.sepia])
        // A filter Tango does not draw is still named, on a Lottie layer as on any other.
        #expect(graph.warnings.contains { $0.contains("Spinner") && $0.contains("DiamondMeteor") && $0.contains("does not draw") })
        // The cabled stream stores none: its cable is mapped to its Effects.
        let broadcast = try #require(graph.layers[4])
        #expect(broadcast.kind == .video && broadcast.properties[.effects] == nil)
        #expect(graph.ports[4]?[41] == LayerProperty.effects.rawValue)
        #expect(!graph.warnings.contains { $0.contains("filters its picture with Effects") }, "\(graph.warnings)")
        #expect(graph.layers[2]?.properties[.effects] == nil)
        #expect(!graph.warnings.contains { $0.contains("Plain") }, "\(graph.warnings)")

        // A live camera's picture cannot be filtered: it keeps no chain, and is named.
        var camera = Layer(name: "Lens", kind: .camera)
        try graph.applyLayerEffects(effects(61, chain), to: &camera, connected: false)
        #expect(camera.properties[.effects] == nil)
        #expect(graph.warnings.contains { $0 == "“Lens” filters its picture with Effects, which Tango does not apply to a camera; it is drawn without them." },
                "\(graph.warnings)")
    }

    // MARK: A whole file

    private func color(_ document: PaperModel.Document, at point: Point2) -> (red: Double, green: Double, blue: Double) {
        let bitmap = ViewerSnapshot.bitmaps(of: document, steps: [.look]).first!
        let found = bitmap.sRGBColorAt(x: Int(point.x), y: Int(point.y))!
        return (found.redComponent, found.greenComponent, found.blueComponent)
    }

    /// A red Card with a stored Invert and a green Tile whose Effects a combiner of a
    /// Brightness and an Invert Effect drives: imported, drawn, reopened, reordered and
    /// switched off, drawn again each time.
    @Test func cabledAndStoredChainsStayLiveAfterReopening() throws {
        let (package, warnings) = try OrigamiImport.load(EffectsFixture.graph(), sourceProfile: .sRGB)
        #expect(!warnings.contains { $0.contains("could not be represented") || $0.contains("is not supported")
            || $0.contains("was not imported") || $0.contains("Effects") || $0.contains("does not draw") }, "\(warnings)")
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(package.document))
        for document in [package.document, reopened] {
            let card = try #require(document.screen.flattened.first { $0.name == "Card" })
            #expect(LayerEffect.chain(card.value(.effects)) == [Self.invert])
            let tile = try #require(document.screen.flattened.first { $0.name == "Tile" })
            let view = try #require(document.graph.nodes.first { $0.layerID == tile.id && $0.kind == PatchKind.view })
            let combiner = try #require(document.graph.nodes.first { $0.kind == LayerEffect.combinerKind })
            #expect(document.graph.connections.contains(Connection(from: PortRef(node: combiner.id, port: "effects"),
                                                                   to: PortRef(node: view.id, port: LayerProperty.effects.rawValue))))
            let runtime = Runtime(document: document)
            for _ in 0..<3 { runtime.tick(dt: 1.0 / 60) }
            let drawn = try #require(runtime.resolvedLayer(tile.id))
            #expect(LayerEffect.chain(drawn.value(.effects)).map(\.kind) == [.brightness, .invert])

            // Red inverted is cyan.
            let cyan = color(document, at: Point2(x: 50, y: 50))
            #expect(cyan.red < 0.1 && cyan.green > 0.9 && cyan.blue > 0.9, "\(cyan)")
            // Brightened and then inverted, the green has no green left.
            let tinted = color(document, at: Point2(x: 150, y: 50))
            #expect(tinted.green < 0.2 && tinted.red > 0.35 && tinted.blue > 0.35, "\(tinted)")
        }

        // Reordered after reopening: inverted first and then brightened, the green comes back.
        var edited = reopened
        let combiner = try #require(edited.graph.nodes.first { $0.kind == LayerEffect.combinerKind })
        let brightness = try #require(edited.graph.nodes.first { $0.kind == LayerEffect.Kind.brightness.patchKind })
        let invert = try #require(edited.graph.nodes.first { $0.kind == LayerEffect.Kind.invert.patchKind })
        edited.graph.connect(from: PortRef(node: invert.id, port: "effect"), to: PortRef(node: combiner.id, port: "effects0"))
        edited.graph.connect(from: PortRef(node: brightness.id, port: "effect"), to: PortRef(node: combiner.id, port: "effects1"))
        let reordered = color(edited, at: Point2(x: 150, y: 50))
        #expect(reordered.green > 0.4 && reordered.red > 0.9 && reordered.blue > 0.9, "\(reordered)")

        // The Card's Invert switched off in the Inspector: red again, and saved that way.
        let cardID = try #require(edited.screen.flattened.first { $0.name == "Card" }).id
        edited.screen.update(cardID) { $0.set(.effects, LayerEffectsEdit.enabled(0, false).applied(to: $0.value(.effects))) }
        let saved = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(edited))
        let off = color(saved, at: Point2(x: 50, y: 50))
        #expect(off.red > 0.9 && off.green < 0.1 && off.blue < 0.1, "\(off)")
        #expect(LayerEffect.chain(try #require(saved.screen.flattened.first { $0.name == "Card" }).value(.effects)).first?.enabled == false)
    }
}

/// A small ORGM graph: a red Card storing an Invert, and a green Tile whose Effects come from
/// a Layer Effect Combiner of a Brightness Effect (0.5) and an Invert Effect.
private enum EffectsFixture {
    enum Literal { case number(Double), pair(Double, Double), color(Double, Double, Double, Double), effects([LayerEffect]) }

    struct PortSpec {
        let id: UInt64, tag: UInt64, name: String, type: UInt64
        var literal: Literal? = nil
    }

    static func graph(extra: LayerEffect? = nil) -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.table(5, [1, 4])
        b.number(0, UInt64(root), 4)
        b.number(b.slot(root, 1), 132, 4)
        let graph = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), graph)
        func layer(_ x: Double, color: (Double, Double, Double), base: UInt64, effects: [LayerEffect]?) -> [PortSpec] {
            [PortSpec(id: base, tag: 2, name: "Position", type: 1, literal: .pair(x, 0)),
             PortSpec(id: base + 1, tag: 3, name: "Size", type: 1, literal: .pair(100, 100)),
             PortSpec(id: base + 2, tag: 6, name: "Color", type: 30, literal: .color(color.0, color.1, color.2, 1)),
             PortSpec(id: base + 3, tag: 39, name: "Effects", type: 26, literal: effects.map(Literal.effects))]
        }
        var card = [LayerEffect.Kind.invert.effect(0)]
        if let extra { card.append(extra) }
        var patches: [(UInt64, UInt64, String, String, [PortSpec], [PortSpec])] = [
            (1, 7000, "builtin.layer.layer", "Card", layer(0, color: (1, 0, 0), base: 11, effects: card), []),
            (2, 7000, "builtin.layer.layer", "Tile", layer(100, color: (0, 1, 0), base: 21, effects: nil), []),
            (3, 4030, "builtin.brightnessLayerEffect", "Brightness Effect",
             [PortSpec(id: 31, tag: 1103, name: "Brightness", type: 0, literal: .number(0.5))],
             [PortSpec(id: 32, tag: 1200, name: "Layer Effect", type: 26)]),
            (4, 4034, "builtin.invertLayerEffect", "Invert Effect", [], [PortSpec(id: 41, tag: 1200, name: "Layer Effect", type: 26)]),
            (5, 4036, "builtin.layerEffectCombiner", "Layer Effect Combiner",
             [PortSpec(id: 51, tag: 0, name: "", type: 26), PortSpec(id: 52, tag: 0, name: "", type: 26)],
             [PortSpec(id: 53, tag: 1200, name: "Layer Effects", type: 26)]),
        ]
        var cables: [((UInt64, UInt64), (UInt64, UInt64))] = [((3, 32), (5, 51)), ((4, 41), (5, 52)), ((5, 53), (2, 24))]
        if extra != nil {
            patches[4].4.insert(PortSpec(id: 54, tag: 0, name: "", type: 26), at: 1)
            patches.append((6, 4061, "builtin.alphaSmoothThresholdLayerEffect", "Smooth", [
                PortSpec(id: 61, tag: 1132, name: "Start", type: 0, literal: .number(0.125)),
                PortSpec(id: 62, tag: 1133, name: "End", type: 0, literal: .number(0.875)),
                PortSpec(id: 63, tag: 1103, name: "Amount", type: 0),
                PortSpec(id: 64, tag: 1106, name: "Color", type: 30, literal: .color(1, 0, 0.5, 0.5)),
            ], [PortSpec(id: 65, tag: 1200, name: "Layer Effect", type: 26)]))
            patches.append((7, 4001, "builtin.value", "Threshold",
                            [PortSpec(id: 71, tag: 1, name: "Value", type: 0, literal: .number(0.75))],
                            [PortSpec(id: 72, tag: 11, name: "Value", type: 0)]))
            cables.append(((7, 72), (6, 63)))
            cables.append(((6, 65), (5, 54)))
        }
        let list = b.vector(patches.count)
        b.link(b.slot(graph, 9), list)
        for (index, (id, builtin, prototype, name, inputs, outputs)) in patches.enumerated() {
            let patch = b.table(7, [0, 1, 2, 4, 5, 6])
            b.link(list + 4 + index * 4, patch)
            b.number(b.slot(patch, 0), id, 8)
            b.number(b.slot(patch, 1), builtin, 2)
            let prototypeName = b.string(prototype)
            b.link(b.slot(patch, 2), prototypeName)
            let title = b.string(name)
            b.link(b.slot(patch, 4), title)
            for (side, ports) in [(5, inputs), (6, outputs)] {
                let vector = b.vector(ports.count)
                b.link(b.slot(patch, side), vector)
                for (position, spec) in ports.enumerated() {
                    let port = b.table(5, spec.literal == nil ? [0, 1, 2, 3] : [0, 1, 2, 3, 4])
                    b.link(vector + 4 + position * 4, port)
                    b.number(b.slot(port, 0), spec.id, 8)
                    b.number(b.slot(port, 1), spec.tag, 8)
                    let portName = b.string(spec.name)
                    b.link(b.slot(port, 2), portName)
                    let info = b.table(2, [0, 1])
                    b.link(b.slot(port, 3), info)
                    b.number(b.slot(info, 0), spec.type, 1)
                    switch spec.literal {
                    case let .number(value)?:
                        let table = b.table(2, [0, 1])
                        b.link(b.slot(port, 4), table)
                        b.number(b.slot(table, 1), value.bitPattern, 8)
                    case let .pair(x, y)?:
                        let table = b.table(4, [0, 2])
                        b.link(b.slot(port, 4), table)
                        b.number(b.slot(table, 0), 1, 1)
                        b.number(b.slot(table, 2), x.bitPattern, 8)
                        b.number(b.slot(table, 2) + 8, y.bitPattern, 8)
                    case let .color(r, g, bl, a)?:
                        let table = b.table(8, [0, 4])
                        b.link(b.slot(port, 4), table)
                        b.number(b.slot(table, 0), 30, 1)
                        for (offset, component) in [r, g, bl, a].enumerated() {
                            b.number(b.slot(table, 4) + offset * 8, component.bitPattern, 8)
                        }
                    case let .effects(chain)?:
                        let table = OrigamiLayerEffectsImportTests.effectsValue(&b, chain)
                        b.link(b.slot(port, 4), table)
                    case nil: break
                    }
                }
            }
        }
        let cableList = b.vector(cables.count)
        b.link(b.slot(graph, 10), cableList)
        for (index, (from, to)) in cables.enumerated() {
            let cable = b.table(4, [0, 1, 2, 3])
            b.link(cableList + 4 + index * 4, cable)
            b.number(b.slot(cable, 0), from.0, 8)
            b.number(b.slot(cable, 1), from.1, 8)
            b.number(b.slot(cable, 2), to.0, 8)
            b.number(b.slot(cable, 3), to.1, 8)
        }
        let top = b.table(2, [1])
        b.link(b.slot(graph, 3), top)
        let entries = b.vector(2)
        b.link(b.slot(top, 1), entries)
        for (index, id) in [UInt64(1), 2].enumerated() {
            let entry = b.table(2, [0])
            b.link(entries + 4 + index * 4, entry)
            b.number(b.slot(entry, 0), id, 8)
        }
        return b.data
    }
}
