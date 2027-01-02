import AppKit
import Foundation
import Testing
import PaperEngine
import PaperHost
import PaperModel
@testable import PaperRender
@testable import PaperEditor

/// A view's Effects drawn: the view's picture, the views in it included, goes through each
/// filter in order, the right way up, the same in a picture with no window as in the Viewer.
/// Switched off, cleared or not drawable, the view is drawn as it is.
@Suite struct LayerEffectsRenderingTests {
    static let red = ColorValue(red: 1, green: 0, blue: 0), blue = ColorValue(red: 0, green: 0, blue: 1)

    // Write exact table samples, independent of AppKit’s named-color conversion.
    static func colorMap(width: Int, height: Int, pixel: (Int, Int) -> SIMD3<UInt8>) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let bytes = try #require(bitmap.bitmapData)
        for y in 0..<height {
            for x in 0..<width {
                let rgb = pixel(x, y)
                let dest = bytes.advanced(by: y * bitmap.bytesPerRow + x * 4)
                dest[0] = rgb.x
                dest[1] = rgb.y
                dest[2] = rgb.z
                dest[3] = 255
            }
        }
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    /// A white 200 × 200 screen with a 100 × 100 Card at its top-left: red above, blue below.
    func document(_ chain: [LayerEffect]) -> (document: Document, card: Layer) {
        func half(_ name: String, _ y: Double, _ color: ColorValue) -> Layer {
            Layer(name: name, kind: .view, properties: [
                .position: .point(Point2(x: 0, y: y)), .size: .size(Size2(width: 100, height: 50)), .fill: .color(color),
            ])
        }
        var card = Layer(name: "Card", kind: .view, properties: [.size: .size(Size2(width: 100, height: 100))],
                         children: [half("Top", 0, Self.red), half("Bottom", 50, Self.blue)])
        if !chain.isEmpty { card.set(.effects, LayerEffect.stored(chain)) }
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .size: .size(Size2(width: 200, height: 200)), .fill: .color(.white),
        ], children: [card])
        return (Document(screen: screen), card)
    }

    /// The color at a point of the screen, y down, each part from 0 to 1.
    func color(_ document: Document, at point: Point2) -> (red: Double, green: Double, blue: Double) {
        let bitmap = ViewerSnapshot.bitmaps(of: document, steps: [.look]).first!
        let found = bitmap.sRGBColorAt(x: Int(point.x), y: Int(point.y))!
        return (found.redComponent, found.greenComponent, found.blueComponent)
    }

    @Test func inspectorCurvesAndACabledReplacementDrawAfterReopening() throws {
        var value = LayerEffectsEdit.addDiamond("DiamondCurves").applied(to: .array([]))
        let invert: Value = .array([.number(1), .number(0)])
        value = LayerEffectsEdit.parameter(0, "redValues", invert).applied(to: value)
        value = LayerEffectsEdit.parameter(0, "greenValues", .array([.number(1)])).applied(to: value)
        for bad in [Value.text("0"), .array([.number(0), .bool(true)]), .array([.number(.infinity)])] {
            #expect(LayerEffectsEdit.parameter(0, "redValues", bad).applied(to: value) == value)
        }
        let (original, card) = document(LayerEffect.chain(value))
        var made = try Document.decode(from: original.encoded())
        let point = Point2(x: 50, y: 25)
        let stored = color(made, at: point)
        #expect(stored.red < 0.1 && stored.green > 0.9 && stored.blue < 0.1, "\(stored)")

        let curves = made.graph.add(PatchNode(kind: "origamiCurvesEffect", inputs: ["blueValues": invert]))
        let view = try #require(made.graph.viewNode(layer: card.id)).id
        made.graph.connect(from: PortRef(node: curves, port: "effect"), to: PortRef(node: view, port: LayerProperty.effects.rawValue))
        let cabled = color(try Document.decode(from: made.encoded()), at: point)
        #expect(cabled.red > 0.9 && cabled.green < 0.1 && cabled.blue > 0.9, "\(cabled)")
    }

    @MainActor @Test func reopenedChromaticMapRespondsToAllThreeCables() throws {
        let files = ["42": try OrigamiLayerEffectsImportTests().splitMask(), "bad.png": Data([0])]
        var stored = LayerEffectsEdit.addDiamond("DiamondChromaticAberrationMap").applied(to: .array([]))
        stored = LayerEffectsEdit.parameter(0, "maskImage", .text("42")).applied(to: stored)
        stored = LayerEffectsEdit.parameter(0, "offset", .point(.init(x: 0, y: 12))).applied(to: stored)
        let fixture = document(LayerEffect.chain(stored))
        var made = fixture.document
        let view = try #require(made.graph.viewNode(layer: fixture.card.id)).id
        let map = made.graph.add(PatchNode(kind: "origamiChromaticAberrationMapEffect"))
        func cable(_ port: String, _ value: Value) -> NodeID {
            let source = made.graph.add(PatchNode(kind: "value", inputs: ["value": value], valueType: value.type))
            made.graph.connect(from: .init(node: source, port: "value"), to: .init(node: map, port: port))
            return source
        }
        let name = cable("maskImage", .text("42"))
        let amount = cable("amount", .number(1))
        let offset = cable("offset", .point(.init(x: 3, y: 12)))
        let input = PortRef(node: view, port: "effects")
        made.graph.connect(from: .init(node: map, port: "effect"), to: input)
        let reopened = try DocumentPackage(archive: DocumentPackage(document: made, assets: files).archived())
        made = reopened.document
        let host = PrototypeHost(package: reopened, sendsRequests: false)
        defer { host.stop() }
        host.layout(in: CGRect(origin: .zero, size: host.screenSize), fills: true, backingScale: 1)
        func pixel(_ x: Int = 25) throws -> NSColor {
            host.update(document: made)
            host.step(dt: 0)
            let image = try #require(host.picture())
            return try #require(NSBitmapImageRep(cgImage: image).sRGBColorAt(x: x, y: 55))
        }
        func expectBlue(_ x: Int = 25) throws {
            let color = try pixel(x)
            #expect(color.redComponent < 0.1 && color.blueComponent > 0.9)
        }
        let split = try pixel()
        #expect(split.redComponent > 0.9 && split.blueComponent > 0.9 && split.greenComponent < 0.1)
        try expectBlue(75)
        made.graph.update(amount) { $0.inputs["value"] = .number(0.5) }
        let mixed = try pixel()
        #expect(mixed.redComponent > 0.3 && mixed.redComponent < 0.85 && mixed.blueComponent > 0.9)
        made.graph.update(amount) { $0.inputs["value"] = .number(0) }
        try expectBlue()
        made.graph.update(amount) { $0.inputs["value"] = .number(1) }
        made.graph.update(offset) { $0.inputs["value"] = .point(.zero) }
        try expectBlue()
        made.graph.update(offset) { $0.inputs["value"] = .point(.init(x: -4, y: -12)) }
        let dark = try pixel()
        #expect(dark.redComponent < 0.1 && dark.blueComponent < 0.1 && dark.greenComponent < 0.1)
        for file in ["bad.png", "missing.png", ""] {
            made.graph.update(name) { $0.inputs["value"] = .text(file) }
            try expectBlue()
        }
        made.graph.disconnect(input: input)
        let restored = try pixel()
        #expect(restored.redComponent > 0.9 && restored.blueComponent > 0.9)
    }

    @MainActor @Test func reopenedLuminanceCablesRedrawOnTheSameHost() throws {
        let green: SIMD3<UInt8> = [0, 255, 0], blue: SIMD3<UInt8> = [0, 0, 255]
        let files = [
            "42": try Self.colorMap(width: 16, height: 3) { x, _ in x < 8 ? green : blue },
            "next.png": try Self.colorMap(width: 16, height: 3) { x, _ in x < 8 ? blue : green },
            "bad.png": Data([0]),
        ]
        let fixture = document([])
        var made = fixture.document
        made.screen.update(fixture.card.children[1].id) { $0.set(.fill, .color(.white)) }
        let view = try #require(made.graph.viewNode(layer: fixture.card.id)).id
        let amount = made.graph.add(PatchNode(kind: "value", inputs: ["value": .number(1)], valueType: .number))
        let name = made.graph.add(PatchNode(kind: "value", inputs: ["value": .text("42")], valueType: .text))
        let curve = made.graph.add(PatchNode(kind: "origamiJSONValue", inputs: ["value": .array([.number(1), .number(0)])]))
        let map = made.graph.add(PatchNode(kind: "origamiLuminanceMapEffect"))
        let gray = made.graph.add(PatchNode(kind: "origamiLuminanceCurveMapEffect"))
        for node in [map, gray] {
            made.graph.connect(from: .init(node: amount, port: "value"), to: .init(node: node, port: "amount"))
        }
        made.graph.connect(from: .init(node: name, port: "value"), to: .init(node: map, port: "colorMap"))
        made.graph.connect(from: .init(node: curve, port: "value"), to: .init(node: gray, port: "values"))
        let input = PortRef(node: view, port: "effects")
        made.graph.connect(from: .init(node: map, port: "effect"), to: input)
        let reopened = try DocumentPackage(archive: DocumentPackage(document: made, assets: files).archived())
        made = reopened.document
        let host = PrototypeHost(package: reopened, sendsRequests: false)
        defer { host.stop() }
        host.layout(in: CGRect(origin: .zero, size: host.screenSize), fills: true, backingScale: 1)
        func pixel(_ y: Int = 25) throws -> NSColor {
            host.update(document: made)
            host.step(dt: 0)
            let image = try #require(host.picture())
            return try #require(NSBitmapImageRep(cgImage: image).sRGBColorAt(x: 50, y: y))
        }
        func expectOriginal() throws {
            let red = try pixel()
            #expect(red.redComponent > 0.9 && red.greenComponent < 0.1 && red.blueComponent < 0.1)
        }
        #expect(try pixel().greenComponent > 0.9)
        let highlight = try pixel(75)
        #expect(highlight.blueComponent > 0.9 && highlight.greenComponent < 0.1)
        made.graph.update(name) { $0.inputs["value"] = .text("next.png") }
        #expect(try pixel().blueComponent > 0.9)
        made.graph.update(amount) { $0.inputs["value"] = .number(0.5) }
        let mixed = try pixel()
        #expect(mixed.redComponent > 0.3 && mixed.blueComponent > 0.3 && mixed.greenComponent < 0.1)
        made.graph.update(amount) { $0.inputs["value"] = .number(0) }
        try expectOriginal()
        made.graph.update(amount) { $0.inputs["value"] = .number(1) }
        for file in ["missing.png", "bad.png", ""] {
            made.graph.update(name) { $0.inputs["value"] = .text(file) }
            try expectOriginal()
        }

        made.graph.disconnect(input: input)
        made.graph.connect(from: .init(node: gray, port: "effect"), to: input)
        made = try PaperModel.Document.decode(from: made.encoded())
        let negative = try pixel(75)
        #expect(negative.redComponent < 0.1 && negative.greenComponent < 0.1 && negative.blueComponent < 0.1)
        made.graph.update(curve) { $0.inputs["value"] = .array([.number(1)]) }
        let white = try pixel()
        #expect(white.redComponent > 0.9 && white.greenComponent > 0.9 && white.blueComponent > 0.9)
        made.graph.update(amount) { $0.inputs["value"] = .number(0) }
        try expectOriginal()
        made.graph.update(amount) { $0.inputs["value"] = .number(1) }
        for samples in [Value.array([]), .array([.number(1), .text("0")])] {
            made.graph.update(curve) { $0.inputs["value"] = samples }
            try expectOriginal()
        }
    }

    @Test func invertFiltersTheViewAndItsChildrenTheRightWayUp() {
        let made = document([LayerEffect.Kind.invert.effect(0)]).document
        let top = color(made, at: Point2(x: 50, y: 25)), bottom = color(made, at: Point2(x: 50, y: 75))
        // Red is cyan and blue is yellow, each where it was.
        #expect(top.red < 0.1 && top.green > 0.9 && top.blue > 0.9, "\(top)")
        #expect(bottom.red > 0.9 && bottom.green > 0.9 && bottom.blue < 0.1, "\(bottom)")
        // Beside the Card the screen is white as it was.
        let beside = color(made, at: Point2(x: 150, y: 50))
        #expect(beside.red > 0.95 && beside.green > 0.95 && beside.blue > 0.95, "\(beside)")
    }

    /// Brightening then inverting is not inverting then brightening: the chain's order is
    /// the order the filters run in, and the Inspector's Move reorders them.
    @Test func theChainRunsInOrder() {
        let brighten = LayerEffect.Kind.brightness.effect(0.5), invert = LayerEffect.Kind.invert.effect(0)
        let first = color(document([brighten, invert]).document, at: Point2(x: 50, y: 25))
        #expect(first.red < 0.2 && first.green > 0.35, "\(first)")
        let moved = LayerEffectsEdit.move(1, by: -1).applied(to: LayerEffect.stored([brighten, invert]))
        #expect(LayerEffect.chain(moved) == [invert, brighten])
        let second = color(document(LayerEffect.chain(moved)).document, at: Point2(x: 50, y: 25))
        #expect(second.red > 0.4 && second.green > 0.9, "\(second)")
    }

    /// Switched off, cleared, or a filter Tango does not draw: the Card as it is.
    @Test func switchedOffClearedOrUndrawnEffectsLeaveTheView() {
        let invert = LayerEffect.Kind.invert.effect(0)
        let off = LayerEffect.chain(LayerEffectsEdit.enabled(0, false).applied(to: LayerEffect.stored([invert])))
        let cleared = LayerEffect.chain(LayerEffectsEdit.clear.applied(to: LayerEffect.stored([invert])))
        let meteor = LayerEffect(filter: "DiamondMeteor", input: "inputAmount", amount: 1)
        for chain in [off, cleared, [meteor]] {
            let top = color(document(chain).document, at: Point2(x: 50, y: 25))
            #expect(top.red > 0.9 && top.green < 0.1 && top.blue < 0.1, "\(chain): \(top)")
        }
    }

    @Test func shiftedChannelCanLeaveTheOriginalViewBounds() {
        let shift = LayerEffect(filter: "DiamondChromaticAberration", input: "", amount: 0,
                                parameters: ["inputRedOffset": .object(["X": .number(20), "Y": .number(0)])])
        let made = document([shift]).document
        let fringe = color(made, at: .init(x: 110, y: 25))
        #expect(fringe.red > 0.95 && fringe.green < 0.9 && fringe.blue < 0.9, "\(fringe)")
        let outside = color(made, at: .init(x: 125, y: 25))
        #expect(outside.green > 0.95 && outside.blue > 0.95)
    }

    @Test func saturationZeroIsGray() {
        let top = color(document([LayerEffect.Kind.saturation.effect(0)]).document, at: Point2(x: 50, y: 25))
        #expect(abs(top.red - top.green) < 0.04 && abs(top.red - top.blue) < 0.04 && top.red > 0.05, "\(top)")
    }

    /// A blur runs the halves into each other and, without Hard Edges, past the Card into
    /// the white around it; with Hard Edges the Card's edge stays where it was.
    @Test func blurSpreadsUnlessItsEdgesAreHard() {
        let soft = document([LayerEffect.Kind.blur.effect(8)]).document
        let seam = color(soft, at: Point2(x: 50, y: 50))
        #expect(seam.red > 0.15 && seam.blue > 0.15, "\(seam)")
        let softOutside = color(soft, at: Point2(x: 104, y: 25))
        #expect(softOutside.green < 0.9, "\(softOutside)")
        let softInside = color(soft, at: Point2(x: 97, y: 25))
        #expect(softInside.green > 0.15, "\(softInside)")

        let hard = document([LayerEffect.Kind.blur.effect(8, hardEdges: true)]).document
        let hardInside = color(hard, at: Point2(x: 97, y: 25))
        #expect(hardInside.red > 0.9 && hardInside.green < 0.1, "\(hardInside)")
        let hardOutside = color(hard, at: Point2(x: 104, y: 25))
        #expect(hardOutside.green > 0.95 && hardOutside.blue > 0.95, "\(hardOutside)")
    }

    /// A cabled chain draws like a stored one, and the renderer stands a wrapper in the
    /// view's place only while there are effects to draw.
    @Test func aCabledChainIsDrawnAndRemovingItRestoresTheView() throws {
        let plainCard = document([])
        var made = plainCard.document
        let card = plainCard.card
        let invert = made.graph.add(PatchNode(kind: LayerEffect.Kind.invert.patchKind))
        let patch = try #require(made.graph.viewNode(layer: card.id)).id
        made.graph.connect(from: PortRef(node: invert, port: "effect"), to: PortRef(node: patch, port: LayerProperty.effects.rawValue))
        made = try Document.decode(from: made.encoded())
        let cabled = color(made, at: Point2(x: 50, y: 25))
        #expect(cabled.red < 0.1 && cabled.green > 0.9, "\(cabled)")

        let runtime = Runtime(document: made)
        runtime.tick(dt: 0)
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(runtime.resolved)
        let content = try #require(renderer.layer(for: card.id))
        #expect(content.isHidden && content.superlayer?.name == "Card")
        made.graph.disconnect(input: PortRef(node: patch, port: LayerProperty.effects.rawValue))
        let plain = Runtime(document: made)
        plain.tick(dt: 0)
        renderer.render(plain.resolved)
        #expect(!content.isHidden && content.superlayer?.name != "Card")
    }
}

/// The Inspector's changes to a chain: add at the default, set a value as the patch holds it,
/// switch off, move, remove and clear; an index past the chain changes nothing.
@Suite struct LayerEffectsEditTests {
    @Test func storedDiamondEditsKeepDisabledStateAndUneditedInputs() throws {
        var value = LayerEffectsEdit.addDiamond("DiamondAlphaThreshold").applied(to: .array([]))
        value = LayerEffectsEdit.enabled(0, false).applied(to: value)
        value = LayerEffectsEdit.parameter(0, "amount", .number(0.75)).applied(to: value)
        value = LayerEffectsEdit.parameter(0, "color", .color(.white)).applied(to: value)
        value = LayerEffectsEdit.addDiamond("DiamondChromaticAberration").applied(to: value)
        value = LayerEffectsEdit.parameter(1, "redOffset", .point(.init(x: -2, y: 3))).applied(to: value)
        let saved = try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(value))
        let chain = LayerEffect.chain(saved)
        try #require(chain.count == 2)
        #expect(!chain[0].enabled && chain[0].amount == 0.75)
        #expect(chain[0].parameters["inputColor"] == .object(["X": .number(1), "Y": .number(1), "Z": .number(1), "W": .number(1)]))
        #expect(chain[1].parameters["inputRedOffset"] == .object(["X": .number(-2), "Y": .number(3)]))
        #expect(chain[1].parameters["inputBlueOffset"] == .object(["X": .number(0), "Y": .number(0)]))
        #expect(LayerEffect.drawn(saved, on: .view) == [chain[1]])
    }

    @Test func editsKeepEveryOtherEntry() {
        var value = LayerEffectsEdit.add(.blur).applied(to: .array([]))
        value = LayerEffectsEdit.add(.hueRotate).applied(to: value)
        #expect(LayerEffect.chain(value) == [LayerEffect.Kind.blur.effect(10), LayerEffect.Kind.hueRotate.effect(0)])
        value = LayerEffectsEdit.setting(0, 500).applied(to: value)
        value = LayerEffectsEdit.setting(1, 90).applied(to: value)
        value = LayerEffectsEdit.hardEdges(0, true).applied(to: value)
        var chain = LayerEffect.chain(value)
        #expect(chain[0].amount == 100 && chain[0].hardEdges)
        #expect(abs(chain[1].amount - .pi / 2) < 1e-12)
        value = LayerEffectsEdit.enabled(0, false).applied(to: value)
        value = LayerEffectsEdit.move(0, by: 1).applied(to: value)
        chain = LayerEffect.chain(value)
        #expect(chain.map(\.kind) == [.hueRotate, .blur] && chain[1].enabled == false && chain[1].hardEdges)
        #expect(LayerEffectsEdit.move(1, by: 1).applied(to: value) == value)
        #expect(LayerEffectsEdit.remove(7).applied(to: value) == value)
        #expect(LayerEffect.chain(LayerEffectsEdit.remove(0).applied(to: value)).map(\.kind) == [.blur])
        #expect(LayerEffectsEdit.clear.applied(to: value) == .array([]))
    }
}
