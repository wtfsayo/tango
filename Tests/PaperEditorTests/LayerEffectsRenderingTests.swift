import AppKit
import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperRender
@testable import PaperEditor

/// A view's Effects drawn: the view's picture, the views in it included, goes through each
/// filter in order, the right way up, the same in a picture with no window as in the Viewer.
/// Switched off, cleared or not drawable, the view is drawn as it is.
@Suite struct LayerEffectsRenderingTests {
    static let red = ColorValue(red: 1, green: 0, blue: 0), blue = ColorValue(red: 0, green: 0, blue: 1)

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
