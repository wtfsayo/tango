import AppKit
import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperRender
@testable import PaperEditor

/// Origami's Blur Effect layer (builtin 7009, private.layer.blur), the backdrop inside
/// origami.BackgroundEffect and ios.Material: it fills its parent, its Blur Radius,
/// Saturation and Blur Scale become the view's own backdrop held to Origami's ranges, its
/// cables stay live through editable Clamps, and what Tango cannot draw is named.
@Suite struct OrigamiBackdropBlurTests {
    private typealias Port = OrigamiGraph.SourcePort

    /// A Blur Effect's ports as BlurLayerPatch declares them, with ids 11…17.
    private static func blurPatch(name: String = "Blur Effect") -> OrigamiGraph.SourcePatch {
        .init(builtin: 7009, prototype: "private.layer.blur", name: name, inputs: [
            Port(id: 11, name: "Enable", defaultValue: .bool(true), type: 5, tag: 1),
            Port(id: 12, name: "Blur Radius", defaultValue: .number(20), type: 0, tag: 171),
            Port(id: 13, name: "Blur Scale", defaultValue: .number(1), type: 0, subtype: 6, tag: 173),
            Port(id: 14, name: "Saturation", defaultValue: .number(1.8), type: 0, subtype: 6, tag: 172),
            Port(id: 15, name: "Opacity", defaultValue: .number(1), type: 0, subtype: 6, tag: 7),
            Port(id: 16, name: "Blend Mode", defaultValue: .number(0), type: 6, subtype: 2, tag: 38),
            Port(id: 17, name: "Effects", type: nil, tag: 39),
        ], outputs: [])
    }

    private func imported(_ patches: [UInt64: OrigamiGraph.SourcePatch], values: [UInt64: Value] = [:],
                          connections: [(UInt64, UInt64, UInt64, UInt64)] = []) throws -> (OrigamiGraph, [Connection]) {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = patches
        graph.patchOrder = patches.keys.sorted()
        graph.values = values
        graph.connections = connections
        try graph.createNodes()
        var cables: [Connection] = []
        graph.connectBackdropBlur(cables: &cables)
        return (graph, cables)
    }

    @Test func fillsItsParentWithItsInputsHeldToOrigamisRanges() throws {
        let (graph, cables) = try imported([1: Self.blurPatch()],
                                           values: [11: .bool(false), 12: .number(120), 13: .number(0.25), 14: .number(6), 15: .number(0.5)])
        let layer = try #require(graph.layers[1])
        #expect(layer.kind == .view)
        #expect(layer.value(.absolute) == .bool(true))
        #expect(layer.value(.position) == .point(.zero))
        #expect(layer.value(.anchor) == .point(.zero))
        #expect(layer.value(.widthMode) == .text("Grow"))
        #expect(layer.value(.heightMode) == .text("Grow"))
        #expect(layer.value(.fill) == .color(.clear))
        // Blur Radius 120 acts as 80, Saturation 6 as 4; Blur Scale keeps its 0.25.
        #expect(layer.value(.backgroundBlur) == .number(80))
        #expect(layer.value(.backgroundSaturation) == .number(4))
        #expect(layer.value(.backgroundBlurScale) == .number(0.25))
        #expect(layer.value(.opacity) == .number(0.5))
        #expect(layer.value(.visible) == .bool(false))
        #expect(cables.isEmpty && graph.generated.isEmpty)
        #expect(!graph.warnings.contains { $0.contains("approximated") || $0.contains("was not imported") || $0.contains("Blend Mode") || $0.contains("Effects") },
                "\(graph.warnings)")
    }

    @Test func aRadiusOfAHundredthOrLessIsNoBlurAndANegativeSaturationIsGray() throws {
        // origami.BackgroundEffect's own backdrop: radius 0 and saturation 1 change nothing.
        var (graph, _) = try imported([1: Self.blurPatch()], values: [12: .number(0), 14: .number(1)])
        #expect(graph.layers[1]?.value(.backgroundBlur) == .number(0))
        #expect(graph.layers[1]?.value(.backgroundSaturation) == .number(1))
        (graph, _) = try imported([1: Self.blurPatch()], values: [12: .number(0.01), 14: .number(-2)])
        #expect(graph.layers[1]?.value(.backgroundBlur) == .number(0))
        #expect(graph.layers[1]?.value(.backgroundSaturation) == .number(0))
        // The prototype's defaults, for a file that stores no values.
        (graph, _) = try imported([1: Self.blurPatch()])
        #expect(graph.layers[1]?.value(.backgroundBlur) == .number(20))
        #expect(graph.layers[1]?.value(.backgroundSaturation) == .number(1.8))
        #expect(graph.layers[1]?.value(.backgroundBlurScale) == .number(1))
    }

    @Test func clampsBackdropInputsAndKeepsBlendAndEffectsLive() throws {
        let (graph, cables) = try imported([
            1: Self.blurPatch(name: "Frost"),
            2: .init(builtin: 4001, prototype: "builtin.value", name: "Radius",
                     inputs: [Port(id: 21, name: "Value", defaultValue: .number(120), type: 0)],
                     outputs: [Port(id: 22, name: "Value", type: 0)]),
            3: .init(builtin: 4029, prototype: "builtin.blurLayerEffect", name: "Blur Effect",
                     inputs: [Port(id: 32, name: "Radius", defaultValue: .number(6), type: 0, tag: 1103)],
                     outputs: [Port(id: 31, name: "Layer Effect", type: 26, tag: 1200)]),
            // A component's published Blend Mode, relayed into its body with the instance's value.
            4: .init(builtin: 4001, prototype: "builtin.layer.binding", name: "Blend Mode",
                     inputs: [Port(id: 41, name: "", defaultValue: .number(258), type: 6)],
                     outputs: [Port(id: 42, name: "", type: 6)]),
        ], values: [16: .number(0)], connections: [(2, 22, 1, 12), (2, 22, 1, 14), (3, 31, 1, 17), (4, 42, 1, 16)])
        let view = try #require(graph.nodes[1])
        let clamps = graph.generated.filter { $0.kind == "clamp" }
        #expect(clamps.count == 2)
        let radius = try #require(clamps.first { $0.name == "Blur Radius" })
        let saturation = try #require(clamps.first { $0.name == "Saturation" })
        #expect(radius.inputs["min"] == .number(0) && radius.inputs["max"] == .number(80))
        #expect(saturation.inputs["min"] == .number(0) && saturation.inputs["max"] == .number(4))
        #expect(graph.routedInputs[1]?[12] == PortRef(node: radius.id, port: "value"))
        #expect(graph.routedInputs[1]?[14] == PortRef(node: saturation.id, port: "value"))
        #expect(cables.contains(Connection(from: PortRef(node: radius.id, port: "result"), to: PortRef(node: view.id, port: "backgroundBlur"))))
        #expect(cables.contains(Connection(from: PortRef(node: saturation.id, port: "result"), to: PortRef(node: view.id, port: "backgroundSaturation"))))
        #expect(graph.ports[1]?[16] == "blendMode")
        #expect(!graph.warnings.contains { $0.contains("Blend Mode") })
        #expect(!graph.warnings.contains { $0.contains("Effects") }, "\(graph.warnings)")
        #expect(graph.ports[1]?[17] == LayerProperty.effects.rawValue)
        #expect(graph.nodes[3]?.kind == LayerEffect.Kind.blur.patchKind && graph.ports[3] == [32: "radius", 31: "effect"])
        #expect(graph.connections.filter { $0.2 == 1 }.map { $0.3 }.sorted() == [12, 14, 16, 17])
    }

    /// origami.BackgroundEffect relays its default Blend Mode and empty Effects into its
    /// backdrop: nothing Tango leaves out, so nothing to warn about.
    @Test func relayedDefaultsNeedNoWarning() throws {
        let (graph, _) = try imported([
            1: Self.blurPatch(),
            2: .init(builtin: 4001, prototype: "builtin.layer.binding", name: "Binding 1",
                     inputs: [Port(id: 21, name: "", defaultValue: .number(0), type: 6)], outputs: [Port(id: 22, name: "", type: 6)]),
            3: .init(builtin: 4001, prototype: "builtin.layer.binding", name: "Binding 2",
                     inputs: [Port(id: 31, name: "", type: nil)], outputs: [Port(id: 32, name: "", type: nil)]),
        ], values: [12: .number(0), 14: .number(1)], connections: [(2, 22, 1, 16), (3, 32, 1, 17)])
        #expect(!graph.warnings.contains { $0.hasPrefix("“Blur Effect”") }, "\(graph.warnings)")
        #expect(graph.connections.filter { $0.2 == 1 }.map { $0.3 }.sorted() == [16, 17])
    }

    // MARK: A whole file

    /// Red and green halves of a 200-point square, a clear Bar over the middle and a Blur
    /// Effect in the Bar: imported, drawn, saved and reopened.
    private func file(saturation: BackdropFixture.Saturation) throws -> (package: DocumentPackage, warnings: [String]) {
        try OrigamiImport.load(BackdropFixture.graph(saturation: saturation), sourceProfile: .sRGB)
    }

    private func named(_ name: String, in layer: ResolvedLayer) -> ResolvedLayer? {
        if layer.name == name { return layer }
        for child in layer.children {
            if let found = named(name, in: child) { return found }
        }
        return nil
    }

    @Test func storedGroupAndCabledPrivateBlurBlendAfterReopening() throws {
        let data = BackdropFixture.graph(saturation: .stored(1), blend: 258)
        let (package, warnings) = try OrigamiImport.load(data, sourceProfile: .sRGB)
        #expect(!warnings.contains { $0.contains("Blend Mode") || $0.contains("could not be represented") }, "\(warnings)")
        var document = try PaperModel.Document.decode(from: package.document.encoded())
        let bar = try #require(document.screen.flattened.first { $0.name == "Bar" })
        let blur = try #require(document.screen.flattened.first { $0.name == "Blur Effect" })
        #expect(bar.value(.blendMode) == .number(8))
        #expect(bar.applicable.contains(.blendMode) && blur.applicable.contains(.blendMode))
        let value = try #require(document.graph.nodes.firstIndex { $0.name == "Blend Value" })
        let renderer = LayerRenderer()
        for (number, filter) in [(258.0, "multiplyBlendMode" as String?), (5, "screenBlendMode"), (0, nil)] {
            document.graph.nodes[value].inputs["value"] = .number(number)
            let runtime = Runtime(document: document)
            runtime.advance(seconds: 0.1)
            #expect(runtime.resolved.find(blur.id)?.value(.blendMode) == .number(number))
            renderer.render(runtime.resolved)
            let backdrop = try #require(renderer.layer(for: blur.id))
            #expect(backdrop.compositingFilter as? String == filter)
            #expect(renderer.layer(for: bar.id)?.compositingFilter as? String == "softLightBlendMode")
        }
    }

    @Test func aCabledSaturationStaysLiveAndEditableAfterReopening() throws {
        let (package, warnings) = try file(saturation: .cabled(9))
        #expect(!warnings.contains { $0.contains("approximated") || $0.contains("could not be represented") || $0.contains("was not imported") },
                "\(warnings)")
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(package.document))
        for document in [package.document, reopened] {
            let clamp = try #require(document.graph.nodes.first { $0.kind == "clamp" })
            let value = try #require(document.graph.nodes.first { $0.kind == "value" })
            let blur = try #require(document.screen.flattened.first { $0.name == "Blur Effect" })
            let view = try #require(document.graph.nodes.first { $0.layerID == blur.id && $0.kind == PatchKind.view })
            #expect(document.graph.connections.contains(Connection(from: PortRef(node: value.id, port: "value"), to: PortRef(node: clamp.id, port: "value"))))
            #expect(document.graph.connections.contains(Connection(from: PortRef(node: clamp.id, port: "result"), to: PortRef(node: view.id, port: "backgroundSaturation"))))

            let runtime = Runtime(document: document)
            runtime.advance(seconds: 0.1)
            let bar = try #require(named("Bar", in: runtime.resolved))
            let backdrop = try #require(named("Blur Effect", in: runtime.resolved))
            #expect(bar.size == Size2(width: 160, height: 120))
            #expect(backdrop.origin == Point2(x: 0, y: 0))
            #expect(backdrop.size == bar.size)
            #expect(backdrop.value(.backgroundBlur) == .number(8))
            // 9 is held to Origami's 4.
            #expect(backdrop.value(.backgroundSaturation) == .number(4))
        }

        // Editing the cabled value after reopening drives the backdrop through the clamp.
        var edited = reopened
        let index = try #require(edited.graph.nodes.firstIndex { $0.kind == "value" })
        edited.graph.nodes[index].inputs["value"] = .number(0.5)
        let runtime = Runtime(document: edited)
        runtime.advance(seconds: 0.1)
        #expect(named("Blur Effect", in: runtime.resolved)?.value(.backgroundSaturation) == .number(0.5))
    }

    /// The color at a point of the screen, y down, each part from 0 to 1.
    private func color(_ document: PaperModel.Document, at point: Point2) -> (red: Double, green: Double, blue: Double) {
        let bitmap = ViewerSnapshot.bitmaps(of: document, steps: [.look]).first!
        let found = bitmap.sRGBColorAt(x: Int(point.x), y: Int(point.y))!
        return (found.redComponent, found.greenComponent, found.blueComponent)
    }

    @Test func neutralBackdropFiltersLivePixelsAfterReopening() throws {
        let data = BackdropFixture.graph(saturation: .stored(1), radius: 0, effectSaturation: 0)
        let (package, warnings) = try OrigamiImport.load(data, sourceProfile: .sRGB)
        #expect(!warnings.contains { $0.contains("Effects") }, "\(warnings)")
        var document = try PaperModel.Document.decode(from: package.document.encoded())
        let blur = try #require(document.screen.flattened.first { $0.name == "Blur Effect" })
        let patch = try #require(document.graph.nodes.firstIndex { $0.kind == LayerEffect.Kind.saturation.patchKind })
        document.screen.update(blur.id) { $0.name = "Renamed" }
        let runtime = Runtime(document: document)
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.rootLayer.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        func draw() throws -> NSColor {
            runtime.update(document: document)
            runtime.advance(seconds: 0.1)
            renderer.render(runtime.resolved)
            let image = try #require(renderer.snapshot(layer: blur.id))
            return try #require(NSBitmapImageRep(cgImage: image).sRGBColorAt(x: 30, y: 60))
        }
        let gray = try draw()
        #expect(gray.alphaComponent > 0.95 && gray.redComponent > 0.1)
        #expect(abs(gray.redComponent - gray.greenComponent) < 0.04 && abs(gray.redComponent - gray.blueComponent) < 0.04)
        let outside = color(document, at: Point2(x: 50, y: 20))
        #expect(outside.red > 0.9 && outside.green < 0.1)
        document.graph.nodes[patch].inputs["saturation"] = .number(1)
        let red = try draw()
        #expect(red.alphaComponent > 0.95 && red.redComponent > 0.9 && red.greenComponent < 0.1)

        // Disconnect, then switch the stored filter off and on in the same renderer.
        let node = try #require(document.graph.nodes.first { $0.layerID == blur.id })
        document.graph.disconnect(input: .init(node: node.id, port: LayerProperty.effects.rawValue))
        for enabled in [false, true] {
            document.screen.update(blur.id) {
                $0.set(.effects, LayerEffect.stored([LayerEffect.Kind.invert.effect(0, enabled: enabled)]))
            }
            let pixel = try draw()
            #expect(renderer.hasBackdropEntry(for: blur.id) == enabled)
            if enabled {
                #expect(pixel.greenComponent > 0.9 && pixel.blueComponent > 0.9 && pixel.redComponent < 0.1)
            } else {
                #expect(pixel.alphaComponent < 0.05)
            }
        }
        document.screen.update(blur.id) { $0.set(.effects, .array([])) }
        let clear = try draw()
        #expect(clear.alphaComponent < 0.05 && !renderer.hasBackdropEntry(for: blur.id))
    }

    @Test func ordinaryViewEffectsDoNotSampleBehind() throws {
        var document = native(blur: 0, saturation: 1)
        let glass = try #require(document.screen.children.last)
        document.screen.update(glass.id) {
            $0.name = "Blur Effect"
            $0.set(.effects, LayerEffect.stored([LayerEffect.Kind.invert.effect(0)]))
        }
        let left = color(document, at: Point2(x: 50, y: 100))
        #expect(left.red > 0.9 && left.green < 0.1 && left.blue < 0.1)
    }

    @Test func theImportedBackdropIsBlurredAndSaturatedOnlyInsideItsParent() throws {
        let original = try file(saturation: .stored(0)).package.document
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(original))
        for document in [original, reopened] {
            // Saturation 0: well inside each half, the backdrop is that half's gray.
            let left = color(document, at: Point2(x: 50, y: 100)), right = color(document, at: Point2(x: 150, y: 100))
            #expect(abs(left.red - left.green) < 0.04 && abs(left.red - left.blue) < 0.04, "\(left)")
            #expect(abs(right.red - right.green) < 0.04 && abs(right.red - right.blue) < 0.04, "\(right)")
            #expect(left.red > 0.1 && left.red < 0.75, "\(left)")
            #expect(right.red > left.red + 0.15, "\(left) \(right)")
            // Blur Radius 8 runs the two grays into each other where the halves meet.
            let seam = color(document, at: Point2(x: 100, y: 100))
            #expect(seam.red > left.red + 0.03 && seam.red < right.red - 0.03, "\(left) \(seam) \(right)")
            // Above the Bar the halves are as sharp and as red and green as they were.
            let above = color(document, at: Point2(x: 98, y: 20)), beside = color(document, at: Point2(x: 102, y: 20))
            #expect(above.red > 0.9 && above.green < 0.1, "\(above)")
            #expect(beside.green > 0.9 && beside.red < 0.1, "\(beside)")
        }
    }

    // MARK: Tango's own views

    /// Red and green halves of a 200 × 200 screen with a view over the middle of them.
    private func native(blur: Double, saturation: Double) -> PaperModel.Document {
        func half(_ name: String, _ x: Double, _ color: ColorValue) -> Layer {
            Layer(name: name, kind: .view, properties: [
                .position: .point(Point2(x: x, y: 0)), .size: .size(Size2(width: 100, height: 200)), .fill: .color(color),
            ])
        }
        let glass = Layer(name: "Glass", kind: .view, properties: [
            .position: .point(Point2(x: 20, y: 40)), .size: .size(Size2(width: 160, height: 120)),
            .backgroundBlur: .number(blur), .backgroundSaturation: .number(saturation),
        ])
        return PaperModel.Document(screen: Layer(name: "Screen", kind: .screen, properties: [.size: .size(Size2(width: 200, height: 200))], children: [
            half("Left", 0, ColorValue(hex: "#FF0000")!), half("Right", 100, ColorValue(hex: "#00FF00")!), glass,
        ]))
    }

    @Test func saturationWithoutBlurStillReadsBehindAndOneLeavesItAsItIs() {
        // Origami keeps the saturation step with the blur off: gray, and still sharp.
        let gray = color(native(blur: 0, saturation: 0), at: Point2(x: 98, y: 100))
        #expect(abs(gray.red - gray.green) < 0.04 && abs(gray.red - gray.blue) < 0.04 && gray.red < 0.75, "\(gray)")
        let sharp = color(native(blur: 0, saturation: 0), at: Point2(x: 102, y: 100))
        #expect(sharp.red > gray.red + 0.15, "\(gray) \(sharp)")
        // Saturation 1 with no blur changes nothing: the view draws no backdrop.
        let plain = color(native(blur: 0, saturation: 1), at: Point2(x: 98, y: 100))
        #expect(plain.red > 0.9 && plain.green < 0.1 && plain.blue < 0.1, "\(plain)")
        // Above 1 the blurred colors are richer, never grayer.
        let rich = color(native(blur: 6, saturation: 2), at: Point2(x: 50, y: 100))
        #expect(rich.red > 0.9 && rich.green < 0.1 && rich.blue < 0.1, "\(rich)")
    }

    @Test func theBackdropFilterHoldsItsInputsToWhatItCanDraw() {
        let held = LayerRenderer.BackdropFilter(radius: 400, saturation: -1, sampling: 3)
        #expect(held.radius == 100 && held.saturation == 0 && held.sampling == 1)
        let broken = LayerRenderer.BackdropFilter(radius: .nan, saturation: .infinity, sampling: .nan)
        #expect(broken == LayerRenderer.BackdropFilter(radius: 0, saturation: 1, sampling: 1))
        #expect(!broken.readsBehind)
        #expect(LayerRenderer.BackdropFilter(radius: 0, saturation: 1, sampling: 0.5).readsBehind)
    }
}

/// A small ORGM graph: two colored halves, a Bar and the Blur Effect inside it, and for a
/// cabled Saturation a Value patch.
private enum BackdropFixture {
    enum Saturation { case stored(Double), cabled(Double) }

    struct Builder {
        var data = Data([0, 0, 0, 0, 79, 82, 71, 77])

        mutating func number(_ offset: Int, _ value: UInt64, _ size: Int) {
            for index in 0..<size { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
        }
        mutating func table(_ fields: Int, _ present: [Int]) -> Int {
            let vtable = data.count
            data.append(Data(count: 4 + fields * 2))
            let object = data.count
            data.append(Data(count: 8 + fields * 8))
            number(vtable, UInt64(4 + fields * 2), 2)
            number(vtable + 2, UInt64(8 + fields * 8), 2)
            number(object, UInt64(object - vtable), 4)
            for index in present { number(vtable + 4 + index * 2, UInt64(8 + index * 8), 2) }
            return object
        }
        func slot(_ object: Int, _ index: Int) -> Int { object + 8 + index * 8 }
        mutating func link(_ location: Int, _ target: Int) { number(location, UInt64(target - location), 4) }
        mutating func vector(_ count: Int) -> Int {
            let start = data.count
            data.append(Data(count: 4 + count * 4))
            number(start, UInt64(count), 4)
            return start
        }
        mutating func string(_ text: String) -> Int {
            let start = data.count, bytes = Array(text.utf8)
            data.append(Data(count: 4))
            number(start, UInt64(bytes.count), 4)
            data.append(contentsOf: bytes)
            data.append(0)
            return start
        }
    }

    enum Literal { case number(Double), pair(Double, Double), color(Double, Double, Double, Double) }

    struct PortSpec {
        let id: UInt64, tag: UInt64, name: String, type: UInt64
        var literal: Literal? = nil
    }

    struct Node { let id: UInt64; var children: [Node] = [] }

    static func graph(saturation: Saturation, blend: Double? = nil, radius: Double = 8, effectSaturation: Double? = nil) -> Data {
        var b = Builder()
        let root = b.table(5, [1, 4])
        b.number(0, UInt64(root), 4)
        b.number(b.slot(root, 1), 132, 4)
        let graph = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), graph)
        func frame(_ x: Double, _ y: Double, _ width: Double, _ height: Double, base: UInt64) -> [PortSpec] {
            [PortSpec(id: base, tag: 2, name: "Position", type: 1, literal: .pair(x, y)),
             PortSpec(id: base + 1, tag: 3, name: "Size", type: 1, literal: .pair(width, height))]
        }
        var saturationPort = PortSpec(id: 24, tag: 172, name: "Saturation", type: 0)
        if case let .stored(value) = saturation { saturationPort.literal = .number(value) }
        var bar = frame(20, 40, 160, 120, base: 11)
        if blend != nil {
            bar.append(PortSpec(id: 13, tag: 38, name: "Localized", type: 6, literal: .number(8)))
        }
        var patches: [(UInt64, UInt64, String, String, [PortSpec], [PortSpec])] = [
            (3, 7000, "builtin.layer.layer", "Left", frame(0, 0, 100, 200, base: 31) + [PortSpec(id: 33, tag: 6, name: "Color", type: 30, literal: .color(1, 0, 0, 1))], []),
            (4, 7000, "builtin.layer.layer", "Right", frame(100, 0, 100, 200, base: 41) + [PortSpec(id: 43, tag: 6, name: "Color", type: 30, literal: .color(0, 1, 0, 1))], []),
            (1, 7000, "builtin.layer.layer", "Bar", bar, []),
            (2, 7009, "private.layer.blur", "Blur Effect", [
                PortSpec(id: 21, tag: 1, name: "Enable", type: 5),
                PortSpec(id: 22, tag: 171, name: "Blur Radius", type: 0, literal: .number(radius)),
                PortSpec(id: 23, tag: 173, name: "Blur Scale", type: 0, literal: .number(1)),
                saturationPort,
                PortSpec(id: 25, tag: 7, name: "Opacity", type: 0, literal: .number(1)),
                PortSpec(id: 26, tag: 38, name: "Blend Mode", type: 6, literal: .number(0)),
                PortSpec(id: 27, tag: 39, name: "Effects", type: 26),
            ], []),
        ]
        var cables: [((UInt64, UInt64), (UInt64, UInt64))] = []
        if let effectSaturation {
            patches.append((7, 4032, "builtin.saturationLayerEffect", "Saturation Effect",
                            [PortSpec(id: 71, tag: 1103, name: "Saturation", type: 0, literal: .number(effectSaturation))],
                            [PortSpec(id: 72, tag: 1200, name: "Layer Effect", type: 26)]))
            cables.append(((7, 72), (2, 27)))
        }
        if let blend {
            patches.append((6, 4001, "builtin.value", "Blend Value",
                            [PortSpec(id: 61, tag: 1, name: "Value", type: 6, literal: .number(blend))],
                            [PortSpec(id: 62, tag: 11, name: "Value", type: 6)]))
            cables.append(((6, 62), (2, 26)))
        }
        if case let .cabled(value) = saturation {
            patches.append((5, 4001, "builtin.value", "Saturation Value",
                            [PortSpec(id: 51, tag: 1, name: "Value", type: 0, literal: .number(value))],
                            [PortSpec(id: 52, tag: 11, name: "Value", type: 0)]))
            cables.append(((5, 52), (2, 24)))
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
                    b.number(b.slot(info, 1), spec.type == 0 ? 6 : 0, 1)
                    switch spec.literal {
                    case let .number(value)?:
                        let table = b.table(2, [0, 1])
                        b.link(b.slot(port, 4), table)
                        b.number(b.slot(table, 1), value.bitPattern, 8)
                    case let .pair(x, y)?:
                        // A VEC2 spanning slots 2–3 of a four-slot value table.
                        let table = b.table(4, [0, 2])
                        b.link(b.slot(port, 4), table)
                        b.number(b.slot(table, 0), 1, 1)
                        b.number(b.slot(table, 2), x.bitPattern, 8)
                        b.number(b.slot(table, 2) + 8, y.bitPattern, 8)
                    case let .color(r, g, bl, a)?:
                        // A VEC4 spanning slots 4–7 of an eight-slot value table.
                        let table = b.table(8, [0, 4])
                        b.link(b.slot(port, 4), table)
                        b.number(b.slot(table, 0), 30, 1)
                        for (offset, component) in [r, g, bl, a].enumerated() {
                            b.number(b.slot(table, 4) + offset * 8, component.bitPattern, 8)
                        }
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
        // The layer hierarchy, back to front: the halves, then the Bar holding the Blur Effect.
        func hierarchy(_ nodes: [Node]) -> Int {
            let vector = b.vector(nodes.count)
            for (index, node) in nodes.enumerated() {
                let entry = b.table(2, node.children.isEmpty ? [0] : [0, 1])
                b.link(vector + 4 + index * 4, entry)
                b.number(b.slot(entry, 0), node.id, 8)
                if !node.children.isEmpty {
                    let children = hierarchy(node.children)
                    b.link(b.slot(entry, 1), children)
                }
            }
            return vector
        }
        let top = b.table(2, [1])
        b.link(b.slot(graph, 3), top)
        let entries = hierarchy([Node(id: 3), Node(id: 4), Node(id: 1, children: [Node(id: 2)])])
        b.link(b.slot(top, 1), entries)
        return b.data
    }
}
