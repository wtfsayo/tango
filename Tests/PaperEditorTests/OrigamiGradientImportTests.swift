import CoreGraphics
import Foundation
import Testing
import PaperModel
import PaperEngine
import PaperRender
@testable import PaperEditor

/// Origami's Gradient Builder (builtin 8015) and Gradient Fill layer (builtin 7006) import as
/// editable patches and views: every literal stop, their tags, their cables, and the
/// gradient a view draws, before and after saving.
@Suite struct OrigamiGradientImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    private static let red = ColorValue(red: 1, green: 0, blue: 0)
    private static let green = ColorValue(red: 0, green: 1, blue: 0)
    private static let blue = ColorValue(red: 0, green: 0, blue: 1)
    private static let yellow = ColorValue(red: 1, green: 1, blue: 0)

    /// A stop port with no value is one black stop at 0; untagged ports follow the
    /// prototype's order, and each port after the first four is a stop.
    @Test func untaggedPortsFollowDeclarationOrderAndEmptyStopsAreBlack() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:], sourceProfile: .sRGB)
        graph.patches = [1: .init(builtin: 0, prototype: "builtin.gradient.builder", name: "", inputs: [
            Port(id: 11, name: "Type", defaultValue: .number(1), type: 6, subtype: 2),
            Port(id: 12, name: "Start", defaultValue: .point(Point2(x: 0.5, y: 0.5)), type: 1, subtype: 5),
            Port(id: 13, name: "End", defaultValue: .point(Point2(x: 1, y: 0.5)), type: 1, subtype: 5),
            Port(id: 14, name: "Ratio", defaultValue: .number(0.25), type: 0),
            Port(id: 15, name: "", type: 13), Port(id: 16, name: "", type: 13), Port(id: 17, name: "", type: 13),
        ], outputs: [Port(id: 18, name: "Color", type: 30)])]
        graph.patchOrder = [1]
        try graph.createNodes()
        try graph.prepareGradient()
        #expect(!graph.warnings.contains { $0.contains("not supported") })
        let node = try #require(graph.nodes[1])
        #expect(node.kind == LayerGradient.builderKind)
        #expect(node.inputCount == 3)
        #expect(graph.ports[1] == [11: "type", 12: "start", 13: "end", 14: "ratio", 15: "stop0", 16: "stop1", 17: "stop2", 18: "color"])
        #expect(node.inputs["type"] == .number(1) && node.inputs["ratio"] == .number(0.25))
        #expect(node.inputs["stop0"] == .object([:]) && node.inputs["stop2"] == .object([:]))

        let runtime = Runtime(document: Document(graph: Graph(nodes: [node])))
        runtime.tick(dt: 0)
        let built = try #require(runtime.outputValue(.init(node: node.id, port: "gradient")).flatMap(LayerGradient.init))
        #expect(built == LayerGradient(shape: .radial, stops: Array(repeating: .init(position: 0, color: .black), count: 3),
                                       start: Point2(x: 0.5, y: 0.5), end: Point2(x: 1, y: 0.5), ratio: 0.25))
    }

    @Test func colorFillClipsIndependentlyOfItsRoundedParent() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:], sourceProfile: .sRGB)
        graph.patches[1] = .init(builtin: 7004, prototype: "builtin.layer.fill", name: "Tint", inputs: [
            Port(id: 11, name: "Color", defaultValue: .color(Self.blue), type: 30),
        ], outputs: [])
        graph.patchOrder = [1]
        try graph.createNodes()
        let fill = try #require(graph.layers[1])
        var parent = Layer(kind: .view, properties: [
            .size: .size(.init(width: 100, height: 24)), .scale: .number(0.6),
            .cornerRadius: .number(12), .clips: .bool(true),
        ], children: [fill])
        parent.origamiTransform = true
        let runtime = Runtime(document: Document(screen: Layer(kind: .screen, children: [parent])))
        runtime.tick(dt: 0)
        let resolved = try #require(runtime.resolvedLayer(fill.id))
        #expect(resolved.clips)
        #expect(resolved.size == Size2(width: 100, height: 24))
    }

    /// A whole file: the builder's three literal stops reach a rectangle's fill as a
    /// gradient, its first color reaches a Gradient Fill's End Color, and the Gradient Fill
    /// layer paints its own radial gradient over its parent, the same after reopening.
    @Test func serializedFileImportsEditableAndDrawsTheSameAfterReopening() throws {
        let (package, warnings) = try OrigamiImport.load(GradientFixture.graph(), sourceProfile: .sRGB)
        for word in ["not supported", "omitted", "approximated", "could not be represented", "not imported", "first color"] {
            #expect(!warnings.contains { $0.contains(word) }, "\(word): \(warnings)")
        }
        let document = package.document
        let nodes = document.graph.nodes
        let builder = try #require(nodes.first { $0.kind == LayerGradient.builderKind })
        #expect(builder.name == "Sky")
        #expect(builder.inputCount == 3)
        #expect(builder.inputs["colorSpace"] == nil)
        #expect(builder.inputs["type"] == .number(0))
        #expect(builder.inputs["start"] == .point(Point2(x: 0, y: 0.5)))
        #expect(builder.inputs["end"] == .point(Point2(x: 1, y: 0.5)))
        #expect(builder.inputs["ratio"] == .number(1))
        #expect(builder.inputs["stop0"] == .object(["color": .text("#FF0000"), "progress": .number(0)]))
        #expect(builder.inputs["stop1"] == .object(["color": .text("#00FF00"), "progress": .number(0.5)]))
        // An INTEGER progress is a number too.
        #expect(builder.inputs["stop2"] == .object(["color": .text("#0000FF"), "progress": .number(1)]))

        let rectangle = try #require(document.screen.children.first { $0.name == "Card" })
        let backdrop = try #require(document.screen.children.first { $0.name == "Backdrop" })
        #expect(document.screen.children.map(\.name) == ["Backdrop", "Card"])
        #expect(backdrop.value(.absolute) == .bool(true))
        #expect(backdrop.value(.clips) == .bool(true))
        #expect(backdrop.value(.widthMode) == .text("Grow") && backdrop.value(.heightMode) == .text("Grow"))
        // The view holds the layer's own gradient as a literal, yellow to blue.
        #expect(LayerGradient(backdrop.value(.gradient)) == LayerGradient.origamiFill(
            type: 1, start: Point2(x: 0.5, y: 0.5), end: Point2(x: 1, y: 0.5), startColor: Self.yellow, endColor: Self.blue))
        let rectangleView = try #require(document.graph.viewNode(layer: rectangle.id))
        let backdropView = try #require(document.graph.viewNode(layer: backdrop.id))
        let fill = try #require(nodes.first { $0.kind == LayerGradient.fillKind })
        #expect(fill.inputs["type"] == .number(1))
        #expect(fill.inputs["start"] == .point(Point2(x: 0.5, y: 0.5)) && fill.inputs["end"] == .point(Point2(x: 1, y: 0.5)))
        #expect(fill.inputs["startColor"] == .color(Self.yellow) && fill.inputs["endColor"] == .color(Self.blue))
        let cables = Set(document.graph.connections)
        #expect(cables.contains(Connection(from: .init(node: builder.id, port: "gradient"), to: .init(node: rectangleView.id, port: "gradient"))))
        #expect(cables.contains(Connection(from: .init(node: builder.id, port: "color"), to: .init(node: fill.id, port: "endColor"))))
        #expect(cables.contains(Connection(from: .init(node: fill.id, port: "gradient"), to: .init(node: backdropView.id, port: "gradient"))))
        #expect(!cables.contains { $0.to.node == rectangleView.id && $0.to.port == "fill" })

        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        for document in [document, reopened] {
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let card = try #require(runtime.resolvedLayer(rectangle.id).flatMap { LayerGradient($0.value(.gradient)) })
            #expect(card == LayerGradient(shape: .linear, stops: [.init(position: 0, color: Self.red), .init(position: 0.5, color: Self.green),
                                                                   .init(position: 1, color: Self.blue)],
                                          start: Point2(x: 0, y: 0.5), end: Point2(x: 1, y: 0.5)))
            // The builder's first color, red, replaces the End Color literal.
            let painted = try #require(runtime.resolvedLayer(backdrop.id).flatMap { LayerGradient($0.value(.gradient)) })
            #expect(painted == LayerGradient.origamiFill(type: 1, start: Point2(x: 0.5, y: 0.5), end: Point2(x: 1, y: 0.5),
                                                         startColor: Self.yellow, endColor: Self.red))

            let renderer = LayerRenderer()
            renderer.contentsScale = 1
            renderer.render(runtime.resolved)
            let image = try #require(renderer.snapshot(layer: document.screen.id))
            func pixel(_ x: Int, _ y: Int) -> (red: Int, green: Int, blue: Int) { Self.pixel(image, x, y) }
            // The card's three stops across its 100 points.
            let left = pixel(2, 50), middle = pixel(50, 50), right = pixel(97, 50)
            #expect(left.red > 220 && left.green < 40 && left.blue < 40, "\(left)")
            #expect(middle.green > 220 && middle.red < 40 && middle.blue < 40, "\(middle)")
            #expect(right.blue > 220 && right.red < 40 && right.green < 40, "\(right)")
            // The backdrop: yellow at the screen's centre, red past its 195-point radius.
            let centre = pixel(Int(document.screen.value(.size).sizeValue.width / 2), Int(document.screen.value(.size).sizeValue.height / 2))
            #expect(centre.red > 220 && centre.green > 220 && centre.blue < 40, "\(centre)")
            let outside = pixel(Int(document.screen.value(.size).sizeValue.width) - 4, Int(document.screen.value(.size).sizeValue.height) - 4)
            #expect(outside.red > 220 && outside.green < 40 && outside.blue < 40, "\(outside)")
        }
    }

    private static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (red: Int, green: Int, blue: Int) {
        let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.translateBy(x: CGFloat(-x), y: CGFloat(-y))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = context.data!.bindMemory(to: UInt8.self, capacity: 4)
        return (Int(data[2]), Int(data[1]), Int(data[0]))
    }

    @Test func linearColorDefaultKeepsStopOrderAlphaAndOmittedGeometry() throws {
        let (package, _) = try OrigamiImport.load(GradientFixture.literalGraph(.linear), sourceProfile: .sRGB)
        let card = try #require(package.document.screen.children.first { $0.name == "Card" })
        let gradient = try #require(LayerGradient(card.value(.gradient)))
        #expect(gradient.shape == .linear && gradient.ratio == 1)
        #expect(gradient.start == .zero && gradient.end == Point2(x: 1, y: 1))
        #expect(gradient.stops.map(\.position) == [0, 1.25, 0.75])
        #expect(gradient.stops.map(\.color) == [Self.red, ColorValue(red: 0, green: 1, blue: 0, alpha: 0.25), Self.blue])
    }

    @Test func storedGradientAndColorValueDefaultPaintAfterReopening() throws {
        for route in [GradientFixture.Route.direct, .relayed, .solid] {
            let (package, warnings) = try OrigamiImport.load(GradientFixture.literalGraph(route), sourceProfile: .displayP3)
            #expect(!warnings.contains { $0.contains("first color") || $0.contains("omitted") }, "\(warnings)")
            let document = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(package.document))
            let card = try #require(document.screen.children.first { $0.name == "Card" })
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let resolved = try #require(runtime.resolvedLayer(card.id))
            let renderer = LayerRenderer()
            renderer.contentsScale = 1
            renderer.render(runtime.resolved)
            let image = try #require(renderer.snapshot(layer: document.screen.id))
            let center = Self.pixel(image, 25, 50), along = Self.pixel(image, 50, 50), across = Self.pixel(image, 25, 80)
            if route == .solid {
                #expect(LayerGradient(resolved.value(.gradient)) == nil)
                for sample in [center, along, across] {
                    #expect(sample.red > 220 && sample.green > 220 && sample.blue < 40, "\(sample)")
                }
                continue
            }
            let gradient = try #require(LayerGradient(resolved.value(.gradient)))
            let space = OrigamiColorSpace.displayP3
            #expect(gradient.shape == .radial && gradient.ratio == 0.5)
            #expect(gradient.start == .init(x: 0.25, y: 0.5) && gradient.end == .init(x: 0.75, y: 0.5))
            #expect(gradient.stops.map(\.position) == [0, 0.5, 1])
            #expect(gradient.stops.map { space.sourceComponents(of: $0.color) } == [Self.red, Self.green, Self.blue])
            #expect(gradient.stops.map(\.color) == [Self.red, Self.green, Self.blue].map { space.color(fromSource: $0) })
            #expect(center.red > 220 && center.green < 40 && center.blue < 40, "\(center)")
            #expect(along.green > 220 && along.red < 40 && along.blue < 40, "\(along)")
            #expect(across.blue > 220 && across.red < 40 && across.green < 40, "\(across)")
            if route == .relayed {
                let backdrop = try #require(document.screen.children.first { $0.name == "Backdrop" })
                let fill = try #require(runtime.resolvedLayer(backdrop.id).flatMap { LayerGradient($0.value(.gradient)) })
                #expect(fill.stops.last?.color == gradient.firstColor)
            }
        }
    }

    @Test func reopenedStrokeKeepsItsOwnStopsAndRespondsToColorEdits() throws {
        for stroke in GradientFixture.Stroke.allCases {
            let (package, warnings) = try OrigamiImport.load(GradientFixture.strokeGraph(stroke), sourceProfile: .sRGB)
            #expect(!warnings.contains { $0.contains("first color") || $0.contains("omitted") || $0.contains("not imported") }, "\(warnings)")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).tango")
            defer { try? FileManager.default.removeItem(at: url) }
            try package.write(to: url)
            var document = try DocumentPackage(contentsOf: url).document
            let card = try #require(document.screen.children.first { $0.name == "Card" })
            let expectedKind: LayerKind = stroke == .solid || stroke == .ellipse ? .ellipse : .view
            #expect(card.kind == expectedKind)
            let fill = try #require(LayerGradient(card.value(.gradient)))
            #expect(fill.stops.map(\.position) == [0, 1.25, 0.75])
            func check(_ expected: LayerGradient?, solid: ColorValue? = nil) throws {
                let runtime = Runtime(document: document)
                runtime.tick(dt: 0)
                let painted = try #require(runtime.resolvedLayer(card.id))
                #expect(LayerGradient(painted.value(.gradient)) == fill)
                #expect(painted.value(.strokeWidth) == .number(4))
                #expect(LayerGradient(painted.value(.strokeGradient)) == expected)
                if let solid { #expect(painted.value(.strokeColor) == .color(solid)) }
            }
            switch stroke {
            case .stored:
                try check(LayerGradient(shape: .radial, stops: [
                    .init(position: 0, color: Self.red), .init(position: 0.5, color: Self.green), .init(position: 1, color: Self.blue),
                ], start: .init(x: 0.25, y: 0.5), end: .init(x: 0.75, y: 0.5), ratio: 0.5), solid: Self.red)
            case .solid:
                try check(nil, solid: Self.yellow)
                let tint = try #require(document.graph.nodes.first { $0.name == "Tint" })
                document.graph.update(tint.id) { $0.inputs["value"] = .color(Self.blue) }
                try check(nil, solid: Self.blue)
            case .builder, .relayed, .ellipse:
                let builder = try #require(document.graph.nodes.first { $0.kind == LayerGradient.builderKind })
                func gradient(_ middle: ColorValue) -> LayerGradient {
                    LayerGradient(shape: .linear, stops: [
                        .init(position: 0, color: Self.red), .init(position: 0.5, color: middle), .init(position: 1, color: Self.blue),
                    ], start: .init(x: 0, y: 0.5), end: .init(x: 1, y: 0.5))
                }
                try check(gradient(Self.green))
                document.graph.update(builder.id) {
                    $0.inputs["stop1"] = .object(["color": .text("#FFFFFF"), "progress": .number(0.5)])
                }
                try check(gradient(.white))
            }
        }
    }

    @Test func colorValuesRelayBothOutputsAndRemainEditableAfterSaving() throws {
        let (package, warnings) = try OrigamiImport.load(GradientFixture.graph(relays: true), sourceProfile: .sRGB)
        #expect(!warnings.contains { $0.contains("first color") || $0.contains("omitted") })
        var document = package.document
        let builder = try #require(document.graph.nodes.first { $0.kind == LayerGradient.builderKind })
        let value = try #require(document.graph.nodes.first { $0.name == "Tint" })
        let output = try #require(document.graph.nodes.first { $0.name == "Published" })
        let card = try #require(document.screen.children.first { $0.name == "Card" })
        let backdrop = try #require(document.screen.children.first { $0.name == "Backdrop" })
        let view = try #require(document.graph.viewNode(layer: card.id))
        let fill = try #require(document.graph.nodes.first { $0.kind == LayerGradient.fillKind })
        let cables = Set(document.graph.connections)
        #expect(cables.contains(Connection(from: .init(node: builder.id, port: "gradient"), to: .init(node: value.id, port: "value"))))
        #expect(cables.contains(Connection(from: .init(node: value.id, port: "gradient"), to: .init(node: output.id, port: "value"))))
        #expect(cables.contains(Connection(from: .init(node: output.id, port: "gradient"), to: .init(node: view.id, port: "gradient"))))
        #expect(cables.contains(Connection(from: .init(node: output.id, port: "color"), to: .init(node: fill.id, port: "endColor"))))

        func check(_ document: PaperModel.Document, colors: [ColorValue]) throws {
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let gradient = try #require(runtime.resolvedLayer(card.id).flatMap { LayerGradient($0.value(.gradient)) })
            #expect(gradient.stops.map(\.color) == colors)
            let painted = try #require(runtime.resolvedLayer(backdrop.id).flatMap { LayerGradient($0.value(.gradient)) })
            #expect(painted.stops.last?.color == colors.first)
        }
        try check(document, colors: [Self.red, Self.green, Self.blue])
        document.graph.update(builder.id) { $0.inputs["stop0"] = .object(["color": .text("#FFFFFF")]) }
        try check(document, colors: [.white, Self.green, Self.blue])
        document.graph.disconnect(input: .init(node: value.id, port: "value"))
        try check(document, colors: [Self.yellow])
        document.graph.update(value.id) { $0.inputs["value"] = LayerGradient.origamiFill(
            type: 1, start: .zero, end: .init(x: 1, y: 1), startColor: Self.blue, endColor: Self.red).value }
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        #expect(reopened.graph.node(value.id)?.origamiOrigin?.path == [4])
        #expect(reopened.graph.node(output.id)?.origamiOrigin?.path == [5])
        try check(reopened, colors: [Self.blue, Self.red])
    }

    @Test func reopenedColorPickersSwitchWholeGradientsAndTheirFirstColorsOnPress() throws {
        let (package, warnings) = try OrigamiImport.load(GradientFixture.literalGraph(.picker), sourceProfile: .sRGB)
        #expect(!warnings.contains { $0.contains("omitted") || $0.contains("first color") }, "\(warnings)")
        var document = package.document
        let card = try #require(document.screen.children.first { $0.name == "Card" })
        let backdrop = try #require(document.screen.children.first { $0.name == "Backdrop" })
        let builder = try #require(document.graph.nodes.first { $0.name == "Sky" })
        let picker = try #require(document.graph.nodes.first { $0.name == "Palette" })
        document.graph.update(builder.id) { $0.inputs["stop0"] = .object(["color": .text("#FFFFFF")]) }
        let touch = document.graph.add(PatchNode(kind: PatchKind.interaction, layerID: card.id))
        let option = PortRef(node: picker.id, port: "option")
        document.graph.connect(from: .init(node: touch, port: "down"), to: option)
        func reopen(_ document: PaperModel.Document) throws -> Runtime {
            let saved = try JSONEncoder().encode(document)
            let runtime = Runtime(document: try JSONDecoder().decode(PaperModel.Document.self, from: saved))
            runtime.tick(dt: 0)
            return runtime
        }
        func check(_ runtime: Runtime, shape: LayerGradient.Shape, colors: [ColorValue]) throws {
            let selected = try #require(runtime.resolvedLayer(card.id).flatMap { LayerGradient($0.value(.gradient)) })
            #expect(selected.shape == shape)
            #expect(selected.stops.map(\.color) == colors)
            if shape == .radial {
                #expect(selected.start == .init(x: 0.25, y: 0.5) && selected.end == .init(x: 0.75, y: 0.5))
                #expect(selected.ratio == 0.5 && selected.stops.map(\.position) == [0, 0.5, 1])
            }
            let scalar = try #require(runtime.resolvedLayer(backdrop.id).flatMap { LayerGradient($0.value(.gradient)) })
            #expect(scalar.stops.last?.color == colors.first)
        }

        let runtime = try reopen(document)
        try check(runtime, shape: .linear, colors: [.white, Self.green, Self.blue])
        let point = try #require(runtime.resolvedLayer(card.id)).origin + Point2(x: 50, y: 50)
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        try check(runtime, shape: .radial, colors: [Self.red, Self.green, Self.blue])
        runtime.send(.touchUp(point))
        runtime.tick(dt: 1 / 60)
        try check(runtime, shape: .linear, colors: [.white, Self.green, Self.blue])

        document.graph.disconnect(input: option)
        document.graph.update(picker.id) { $0.inputs["option"] = .number(2) }
        try check(reopen(document), shape: .linear, colors: [Self.yellow])
    }

    @Test func colorPickerLiteralsPromoteOnlyMultiStopChoices() throws {
        for route in [GradientFixture.Route.literalPicker, .solidPicker] {
            let (package, _) = try OrigamiImport.load(GradientFixture.literalGraph(route), sourceProfile: .sRGB)
            let document = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(package.document))
            let card = try #require(document.screen.children.first { $0.name == "Card" })
            let picker = try #require(document.graph.nodes.first { $0.name == "Palette" })
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let layer = try #require(runtime.resolvedLayer(card.id))
            if route == .solidPicker {
                #expect(picker.kind == "origamiOptionPicker" && picker.valueType == .color)
                #expect(layer.value(.fill) == .color(Self.yellow))
                #expect(LayerGradient(layer.value(.gradient)) == nil)
            } else {
                let gradient = try #require(LayerGradient(layer.value(.gradient)))
                #expect(gradient.shape == .radial && gradient.ratio == 0.5)
                #expect(gradient.stops.map(\.color) == [Self.red, Self.green, Self.blue])
            }
        }
    }

    @Test func reopenedGradientFeedbackDelaysThenRetainsBothOutputs() throws {
        let (package, warnings) = try OrigamiImport.load(GradientFixture.literalGraph(.feedback), sourceProfile: .displayP3)
        #expect(!warnings.contains { $0.contains("omitted") || $0.contains("first color") }, "\(warnings)")
        var document = package.document
        let card = try #require(document.screen.children.first { $0.name == "Card" })
        let backdrop = try #require(document.screen.children.first { $0.name == "Backdrop" })
        let picker = try #require(document.graph.nodes.first { $0.name == "Palette" })
        let touch = document.graph.add(PatchNode(kind: PatchKind.interaction, layerID: card.id))
        document.graph.connect(from: .init(node: touch, port: "down"), to: .init(node: picker.id, port: "option"))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        func check(_ colors: [ColorValue]) throws {
            let gradient = try #require(runtime.resolvedLayer(card.id).flatMap { LayerGradient($0.value(.gradient)) })
            #expect(gradient.stops.map(\.color) == colors)
            let scalar = try #require(runtime.resolvedLayer(backdrop.id).flatMap { LayerGradient($0.value(.gradient)) })
            #expect(scalar.stops.last?.color == colors.first)
        }
        runtime.tick(dt: 0)
        try check([.black])
        let point = try #require(runtime.resolvedLayer(card.id)).origin + Point2(x: 50, y: 50)
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        try check([.black])
        let colors = [Self.red, Self.green, Self.blue].map { OrigamiColorSpace.displayP3.color(fromSource: $0) }
        runtime.tick(dt: 1 / 60)
        try check(colors)
        runtime.send(.touchUp(point))
        for _ in 0..<4 { runtime.tick(dt: 1 / 60) }
        try check(colors)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func reopenedGradientStateUsesSavedValueUntilReset() throws {
        let (package, _) = try OrigamiImport.load(GradientFixture.literalGraph(.savedState), sourceProfile: .sRGB)
        var document = package.document
        let card = try #require(document.screen.children.first { $0.name == "Card" })
        let sample = try #require(document.graph.nodes.first { $0.name == "Held" })
        let delay = try #require(document.graph.nodes.first { $0.name == "Previous" })
        let touch = document.graph.add(PatchNode(kind: PatchKind.interaction, layerID: card.id))
        document.graph.connect(from: .init(node: touch, port: "down"), to: .init(node: sample.id, port: "sample"))
        document.graph.connect(from: .init(node: touch, port: "tap"), to: .init(node: sample.id, port: "reset"))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        func painted() throws -> LayerGradient {
            try #require(runtime.resolvedLayer(card.id).flatMap { LayerGradient($0.value(.gradient)) })
        }
        runtime.tick(dt: 0)
        #expect(try painted().stops.map(\.color) == [.black])
        runtime.tick(dt: 1 / 60)
        let previous = try #require(runtime.outputValue(.init(node: delay.id, port: "gradient")).flatMap(LayerGradient.init))
        #expect(previous.shape == .radial && previous.ratio == 0.5)
        #expect(previous.stops.map(\.color) == [Self.red, Self.green, Self.blue])
        #expect(try painted().stops.map(\.color) == [.black])
        let point = try #require(runtime.resolvedLayer(card.id)).origin + Point2(x: 50, y: 50)
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        #expect(try painted() == previous)
        runtime.send(.touchUp(point))
        runtime.tick(dt: 1 / 60)
        #expect(try painted().stops.map(\.color) == [.black])
        #expect(runtime.outputValue(.init(node: sample.id, port: "color")) == .color(.black))

        // Disconnecting after import reveals Sample’s own saved port default.
        document.graph.disconnect(input: .init(node: sample.id, port: "value"))
        document.graph.disconnect(input: .init(node: sample.id, port: "reset"))
        let held = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        held.tick(dt: 0)
        held.send(.touchDown(point))
        held.tick(dt: 1 / 60)
        let literal = try #require(held.resolvedLayer(card.id).flatMap { LayerGradient($0.value(.gradient)) })
        #expect(literal.stops.map(\.position) == [0, 1.25, 0.75])
        #expect(literal.stops.dropFirst().first?.color.alpha == 0.25)
        held.send(.touchUp(point))
        held.tick(dt: 1 / 60)
        document.graph.update(sample.id) { $0.inputs["value"] = previous.value }
        held.update(document: document)
        held.tick(dt: 1 / 60)
        #expect(held.resolvedLayer(card.id)?.value(.gradient) == literal.value)
        held.send(.touchDown(point))
        held.tick(dt: 1 / 60)
        #expect(held.resolvedLayer(card.id)?.value(.gradient) == previous.value)
    }

    @Test func solidStateRemainsOrdinaryColorAfterReopening() throws {
        let (package, _) = try OrigamiImport.load(GradientFixture.literalGraph(.solidState), sourceProfile: .sRGB)
        let document = try PaperModel.Document.decode(from: package.document.encoded())
        let card = try #require(document.screen.children.first { $0.name == "Card" })
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.resolvedLayer(card.id)?.value(.fill) == .color(.black))
        runtime.tick(dt: 1 / 60)
        let layer = try #require(runtime.resolvedLayer(card.id))
        #expect(layer.value(.fill) == .color(Self.yellow))
        #expect(LayerGradient(layer.value(.gradient)) == nil)
    }

    @Test func reopenedTransitionsKeepCabledAndStoredStopsAndFanOutInDisplayP3() throws {
        let (package, warnings) = try OrigamiImport.load(GradientFixture.literalGraph(.transition), sourceProfile: .displayP3)
        #expect(!warnings.contains { $0.contains("omitted") || $0.contains("first color") }, "\(warnings)")
        var document = package.document
        let card = try #require(document.screen.children.first { $0.name == "Card" })
        let backdrop = try #require(document.screen.children.first { $0.name == "Backdrop" })
        let sky = try #require(document.graph.nodes.first { $0.name == "Sky" })
        let blend = try #require(document.graph.nodes.first { $0.name == "Blend" })
        document.graph.update(sky.id) { $0.inputs["stop0"] = .object(["color": .text("#0000FF")]) }
        let space = OrigamiColorSpace.displayP3
        for progress in [0.25, 0.75] {
            document.graph.update(blend.id) { $0.inputs["progress"] = .number(progress) }
            let saved = try JSONEncoder().encode(document)
            let runtime = Runtime(document: try JSONDecoder().decode(PaperModel.Document.self, from: saved))
            runtime.tick(dt: 0)
            let gradient = try #require(runtime.resolvedLayer(card.id).flatMap { LayerGradient($0.value(.gradient)) })
            #expect(gradient.shape == .linear)
            #expect(gradient.start == Point2(x: 0, y: 0.5 - progress * 0.5))
            #expect(gradient.end == Point2(x: 1, y: 0.5 + progress * 0.5))
            #expect(gradient.stops.map(\.position) == [0, 0.5 + progress * 0.75, 1 - progress * 0.25])
            let first = ColorValue(red: progress, green: 0, blue: 1 - progress)
            #expect(gradient.stops.map { space.sourceComponents(of: $0.color) } ==
                [first, ColorValue(red: 0, green: 1, blue: 0, alpha: 1 - progress * 0.75), Self.blue])
            let scalar = try #require(runtime.resolvedLayer(backdrop.id).flatMap { LayerGradient($0.value(.gradient)) })
            #expect(scalar.stops.last?.color == space.color(fromSource: first))
        }
    }

    @Test func storedTransitionPromotesOnlyGradientEndpoints() throws {
        for route in [GradientFixture.Route.literalTransition, .solidTransition] {
            let (package, _) = try OrigamiImport.load(GradientFixture.literalGraph(route), sourceProfile: .sRGB)
            let document = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(package.document))
            let card = try #require(document.screen.children.first { $0.name == "Card" })
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let layer = try #require(runtime.resolvedLayer(card.id))
            if route == .solidTransition {
                #expect(layer.value(.fill) == .color(.init(red: 0.5, green: 0.5, blue: 0.5)))
                #expect(LayerGradient(layer.value(.gradient)) == nil)
            } else {
                let gradient = try #require(LayerGradient(layer.value(.gradient)))
                #expect(gradient.shape == .radial && gradient.ratio == 0.5)
                #expect(gradient.stops.map(\.color) == [Self.red, Self.green, Self.blue])
            }
        }
    }

    @Test func reopenedCombinersLoopSetAndOffsetIntoBothFillsInDisplayP3() throws {
        let (package, warnings) = try OrigamiImport.load(GradientFixture.literalGraph(.combiner), sourceProfile: .displayP3)
        #expect(!warnings.contains { $0.contains("omitted") || $0.contains("first color") }, "\(warnings)")
        var document = package.document
        let card = try #require(document.screen.children.first { $0.name == "Card" })
        let backdrop = try #require(document.screen.children.first { $0.name == "Backdrop" })
        let sky = try #require(document.graph.nodes.first { $0.name == "Sky" })
        let blend = try #require(document.graph.nodes.first { $0.name == "Blend" })
        document.graph.update(sky.id) { $0.inputs["stop0"] = .object(["color": .text("#0000FF")]) }
        let modes = document.graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .number(0), "value1": .number(1)],
                                                 valueType: .number, inputCount: 2))
        document.graph.connect(from: .init(node: modes, port: "loop"), to: .init(node: blend.id, port: "type"))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        let space = OrigamiColorSpace.displayP3
        let cards = runtime.resolved.children.filter { $0.id == card.id }
        let fills = runtime.resolved.children.filter { $0.id == backdrop.id }
        #expect(cards.map(\.instance) == [0, 1])
        #expect(fills.map(\.instance) == [0, 1])
        for (index, pair) in zip(cards, fills).enumerated() {
            let gradient = try #require(LayerGradient(pair.0.value(.gradient)))
            let scalar = try #require(LayerGradient(pair.1.value(.gradient)))
            let offset = index == 1
            #expect(gradient.start == Point2(x: 0, y: offset ? 0 : 0.25))
            #expect(gradient.end == Point2(x: 1, y: offset ? 1 : 0.75))
            #expect(gradient.stops.map(\.position) == (offset ? [0, 1.25, 0.75] : [0, 0.875, 0.875]))
            let first = ColorValue(red: offset ? 1 : 0.5, green: 0, blue: 0.5, alpha: offset ? 1.5 : 1)
            let second = ColorValue(red: 0, green: offset ? 1.5 : 1, blue: 0, alpha: offset ? 0.75 : 0.625)
            let last = ColorValue(red: 0, green: 0, blue: offset ? 1.5 : 1, alpha: offset ? 1.5 : 1)
            #expect(gradient.stops.map { space.sourceComponents(of: $0.color) } == [first, second, last])
            #expect(scalar.stops.last?.color == space.color(fromSource: first))
        }
    }

    @Test func reopenedCombinerUsesSavedTargetWithoutPromotingSolidOnlyBlends() throws {
        for route in [GradientFixture.Route.savedCombiner, .solidCombiner] {
            let (package, _) = try OrigamiImport.load(GradientFixture.literalGraph(route), sourceProfile: .sRGB)
            let document = try PaperModel.Document.decode(from: package.document.encoded())
            let card = try #require(document.screen.children.first { $0.name == "Card" })
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let layer = try #require(runtime.resolvedLayer(card.id))
            if route == .solidCombiner {
                #expect(layer.value(.fill) == .color(.init(red: 0.5, green: 0.5, blue: 0.5)))
                #expect(LayerGradient(layer.value(.gradient)) == nil)
            } else {
                let gradient = try #require(LayerGradient(layer.value(.gradient)))
                #expect(gradient.shape == .radial && gradient.ratio == 0.5)
                #expect(gradient.stops.map(\.color) == [Self.red, Self.green, Self.blue])
            }
        }
    }

    @Test func publishedInputSelectsTheGradientBeforeSplittingItsOutputs() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:], sourceProfile: .sRGB)
        graph.patches = [
            1: .init(builtin: 8015, prototype: "builtin.gradient.builder", name: "Sky", inputs: [],
                     outputs: [Port(id: 18, name: "Color", type: 30, tag: 10)]),
            2: .init(builtin: 4001, prototype: "builtin.group.input", name: "Tint",
                     inputs: [Port(id: 21, name: "", defaultValue: .color(Self.blue), type: 30, tag: 1)],
                     outputs: [Port(id: 22, name: "", type: 30, tag: 2)], componentRoot: 3,
                     repeatsComponent: true, bodies: [UUID()], loopBoundary: true),
            3: .init(builtin: 7014, prototype: "builtin.layer.rectangle", name: "Card",
                     inputs: [Port(id: 31, name: "Color", defaultValue: .color(.black), type: 30)], outputs: []),
        ]
        graph.patchOrder = [1, 2, 3]
        graph.connections = [(2, 22, 3, 31), (1, 18, 2, 21)]
        try graph.createNodes()
        try graph.prepareGradient()
        let layer = try #require(graph.layers[3])
        let screen = OrigamiGraph.importedScreen(children: [layer])
        var cables: [Connection] = []
        graph.attachInputs(to: screen, cables: &cables)
        graph.connectGradient(cables: &cables)
        for (a, x, b, y) in graph.connections {
            let route = try #require(graph.gradientCable(a, x, b, y))
            cables.append(.init(from: route.output, to: route.target))
        }
        let input = try #require(graph.nodes[2])
        #expect(input.kind == PatchKind.componentInput && input.layerID == layer.id)
        #expect(input.inputs["loops"] == .text(PatchKind.repeatComponent))
        let document = PaperModel.Document(screen: screen, graph: Graph(nodes: graph.patchOrder.compactMap { graph.nodes[$0] } + graph.generated,
                                                                       connections: cables))
        var reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        let boundary = try #require(reopened.graph.node(input.id))
        #expect(PatchRegistry.standard.ports(for: boundary).input("value")?.type == .json)
        let expected: [[ColorValue]] = [[.white, .black], [Self.blue]]
        for colors in expected {
            let runtime = Runtime(document: reopened)
            runtime.tick(dt: 0)
            let gradient = try #require(runtime.resolvedLayer(layer.id).flatMap { LayerGradient($0.value(.gradient)) })
            #expect(gradient.stops.map(\.color) == colors)
            reopened.graph.disconnect(input: .init(node: input.id, port: "value"))
        }
    }

    /// In Display P3 the builder reads its hex stops in that space.
    @Test func displayP3SetsTheBuilderColorSpace() throws {
        let (package, _) = try OrigamiImport.load(GradientFixture.graph(), sourceProfile: .displayP3)
        let builder = try #require(package.document.graph.nodes.first { $0.kind == LayerGradient.builderKind })
        #expect(builder.inputs["colorSpace"] == .text("Display P3"))
    }

    /// A color input that draws one color takes the builder's first color, and the import says so.
    @Test func aTextColorTakesTheFirstColorWithAWarning() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:], sourceProfile: .sRGB)
        graph.patches = [
            1: .init(builtin: 8015, prototype: "builtin.gradient.builder", name: "Sky", inputs: [],
                     outputs: [Port(id: 18, name: "Color", type: 30, tag: 10)]),
            2: .init(builtin: 7002, prototype: "builtin.layer.text", name: "Title",
                     inputs: [Port(id: 21, name: "Color", defaultValue: .color(.black), type: 30)], outputs: []),
        ]
        graph.patchOrder = [1, 2]
        graph.connections = [(1, 18, 2, 21)]
        try graph.createNodes()
        try graph.prepareGradient()
        #expect(graph.gradientCable(1, 18, 2, 21) == nil)
        var cables: [Connection] = []
        graph.connectGradient(cables: &cables)
        #expect(graph.warnings.contains { $0.contains("“Sky” gives “Title” only its first color") })
    }
}

/// A small ORGM file: a Gradient Builder with three literal stops, a Rectangle whose Color
/// it drives, and a Gradient Fill layer whose End Color it drives.
private enum GradientFixture {
    enum Literal {
        case number(Double), integer(Int64), bool(Bool), point(Double, Double), color(Double, Double, Double, Double)
        case stop(String, Double, integer: Bool)
        case linear, radial, solid
    }

    struct Spec {
        let id: UInt64, tag: UInt64, name: String, type: UInt64
        var subtype: UInt64 = 0
        var literal: Literal? = nil
    }

    enum Route {
        case linear, direct, relayed, solid, picker, literalPicker, solidPicker
        case feedback, savedState, solidState, transition, literalTransition, solidTransition
        case combiner, savedCombiner, solidCombiner
    }

    static func graph(relays: Bool = false) -> Data {
        file(route: nil, relays: relays)
    }

    static func literalGraph(_ route: Route) -> Data {
        file(route: route, relays: route == .relayed || route == .solid)
    }

    enum Stroke: CaseIterable { case stored, builder, relayed, ellipse, solid }

    static func strokeGraph(_ stroke: Stroke) -> Data {
        let route: Route? = stroke == .solid ? .solid : stroke == .stored ? .direct : nil
        return file(route: route, relays: stroke == .solid || stroke == .relayed, stroke: stroke)
    }

    private static func file(route: Route?, relays: Bool, stroke: Stroke? = nil) -> Data {
        var b = OrigamiFixture.Builder()
        let savedState = route == .savedState
        let state = savedState || route == .solidState || route == .feedback
        let savedColor = route == .direct || route == .solid || savedState || route == .savedCombiner
        let cardColor: UInt64 = stroke == nil ? 21 : 22
        let root = b.file(savedColor ? [3, 4] : [4])
        let graph = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), graph)
        if savedColor {
            // A saved color overrides the port default, but not a live cable.
            let map = b.table(1, [0]), entries = b.vector(1), entry = b.table(2, [0, 1])
            b.link(b.slot(root, 3), map)
            b.link(b.slot(map, 0), entries)
            b.link(entries + 4, entry)
            b.number(b.slot(entry, 0), savedState ? 81 : route == .savedCombiner ? 83 : cardColor, 8)
            b.link(b.slot(entry, 1), value(&b, .radial))
        }
        // The Backdrop is behind the Card.
        let hierarchy = b.table(3, [1])
        b.link(b.slot(graph, 3), hierarchy)
        let order: [UInt64] = [3, 2]
        let children = b.vector(order.count)
        b.link(b.slot(hierarchy, 1), children)
        for (index, id) in order.enumerated() {
            let entry = b.table(3, [0])
            b.link(children + 4 + index * 4, entry)
            b.number(b.slot(entry, 0), id, 8)
        }

        var patches: [(UInt64, UInt64, String, String, [Spec], [Spec])] = [
            (1, 8015, "builtin.gradient.builder", "Sky", [
                Spec(id: 11, tag: 1, name: "Type", type: 6, subtype: 2, literal: .integer(0)),
                Spec(id: 12, tag: 2, name: "Start", type: 1, subtype: 5, literal: .point(0, 0.5)),
                Spec(id: 13, tag: 3, name: "End", type: 1, subtype: 5, literal: .point(1, 0.5)),
                Spec(id: 14, tag: 5, name: "Ratio", type: 0, literal: .number(1)),
                Spec(id: 15, tag: 4, name: "", type: 13, literal: .stop("#FF0000", 0, integer: false)),
                Spec(id: 16, tag: 4, name: "", type: 13, literal: .stop("#00FF00", 0.5, integer: false)),
                Spec(id: 17, tag: 4, name: "", type: 13, literal: .stop("#0000FF", 1, integer: true)),
            ], [Spec(id: 18, tag: 10, name: "Color", type: 30)]),
            (2, 7014, "builtin.layer.rectangle", "Card", [
                Spec(id: 21, tag: 0, name: "Color", type: 30, literal: route == .linear ? .linear : .color(1, 1, 1, 1)),
            ], []),
            (3, 7006, "builtin.layer.gradient", "Backdrop", [
                Spec(id: 31, tag: 1, name: "Enable", type: 5, literal: .bool(true)),
                Spec(id: 32, tag: 125, name: "Type", type: 6, subtype: 2, literal: .integer(1)),
                Spec(id: 33, tag: 123, name: "Start Position", type: 1, subtype: 5, literal: .point(0.5, 0.5)),
                Spec(id: 34, tag: 124, name: "End Position", type: 1, subtype: 5, literal: .point(1, 0.5)),
                Spec(id: 35, tag: 121, name: "Start Color", type: 30, literal: .color(1, 1, 0, 1)),
                Spec(id: 36, tag: 122, name: "End Color", type: 30, literal: .color(0, 0, 1, 1)),
                Spec(id: 37, tag: 7, name: "Opacity", type: 0, subtype: 6, literal: .number(1)),
            ], []),
        ]
        if let stroke {
            let shape = stroke == .stored || stroke == .relayed
            let ellipse = stroke == .solid || stroke == .ellipse
            let builtin: UInt64 = shape ? 7001 : ellipse ? 7015 : 7014
            let prototype = shape ? "builtin.layer.shape" : ellipse ? "builtin.layer.ellipse" : "builtin.layer.rectangle"
            var inputs = [
                Spec(id: 21, tag: 0, name: "Color", type: 30, literal: .linear),
                Spec(id: 22, tag: ellipse ? 18 : 0, name: ellipse ? "Fill" : shape ? "Color" : "Stroke Color", type: 30, literal: .solid),
                Spec(id: 23, tag: ellipse ? 20 : 0, name: ellipse ? "" : shape ? "Width" : "Stroke Width", type: 0, literal: .number(4)),
            ]
            if shape {
                inputs.append(Spec(id: 24, tag: 0, name: "Start", type: 0, literal: .number(0)))
                inputs.append(Spec(id: 25, tag: 0, name: "End", type: 0, literal: .number(1)))
            }
            patches[1] = (2, builtin, prototype, "Card", inputs, [])
        }
        if route != nil && route != .picker && route != .feedback && route != .transition && route != .combiner { patches.removeFirst() }
        if state {
            patches.append((8, 4002, "builtin.delay1", "Previous", [
                Spec(id: 81, tag: 1, name: "", type: 30, literal: .solid),
            ], [Spec(id: 82, tag: 2, name: "", type: 30)]))
            patches.append((9, 4006, "builtin.sample", "Held", [
                Spec(id: 91, tag: 1, name: "Value", type: 30, literal: savedState ? .linear : .solid),
                Spec(id: 92, tag: 2, name: "Sample", type: 5, literal: .bool(true)),
                Spec(id: 93, tag: 3, name: "Reset", type: 5, subtype: 1),
            ], [Spec(id: 94, tag: 100, name: "", type: 30)]))
            if route == .feedback {
                patches.append((6, 4000, "builtin.multiplexer", "Palette", [
                    Spec(id: 61, tag: 1, name: "Option", type: 6, literal: .integer(0)),
                    Spec(id: 62, tag: 2, name: "", type: 30, literal: .solid),
                    Spec(id: 63, tag: 2, name: "", type: 30, literal: .solid),
                ], [Spec(id: 65, tag: 2, name: "", type: 30)]))
            }
        }
        let combiner = route == .combiner || route == .savedCombiner || route == .solidCombiner
        if combiner {
            func combine(_ id: UInt64, _ name: String, _ progress: Double, _ start: Literal) {
                patches.append((id, 4018, "builtin.combiner", name, [
                    Spec(id: id * 10 + 1, tag: 1, name: "Progress", type: 0, subtype: 6, literal: .number(progress)),
                    Spec(id: id * 10 + 3, tag: 3, name: "Background", type: 30, literal: .color(1, 1, 0, 1)),
                    Spec(id: id * 10 + 4, tag: 4, name: "Type", type: 6, subtype: 2, literal: .integer(0)),
                    Spec(id: id * 10 + 2, tag: 2, name: "Start Value", type: 30, literal: start),
                ], [Spec(id: id * 10 + 5, tag: 100, name: "", type: 30)]))
            }
            combine(8, "Blend", 0.5, route == .combiner ? .linear : .color(0, 0, 1, 1))
            if route == .combiner { combine(9, "Source", 0, .color(0, 0, 0, 1)) }
        }
        let transition = route == .transition || route == .literalTransition || route == .solidTransition
        if transition {
            func blend(_ id: UInt64, _ name: String, _ progress: Double, _ end: Literal) {
                patches.append((id, 1007, "builtin.transition", name, [
                    Spec(id: id * 10 + 1, tag: 1, name: "Progress", type: 0, literal: .number(progress)),
                    Spec(id: id * 10 + 2, tag: 2, name: "Start", type: 30, literal: .color(0, 0, 1, 1)),
                    Spec(id: id * 10 + 3, tag: 3, name: "End", type: 30, literal: end),
                ], [Spec(id: id * 10 + 4, tag: 100, name: "", type: 30)]))
            }
            blend(8, "Blend", 0.5, route == .transition ? .linear : route == .literalTransition ? .radial : .color(1, 1, 0, 1))
            // This transition has no gradient literals; only the cable promotes it.
            if route == .transition { blend(9, "Source", 1, .color(1, 1, 1, 1)) }
        }
        let picker = route == .picker || route == .literalPicker || route == .solidPicker
        if picker {
            let choices = [
                Spec(id: 61, tag: 1, name: "Option", type: 6, literal: .integer(route == .picker ? 0 : 1)),
                Spec(id: 62, tag: 2, name: "", type: 30, literal: .color(0, 0, 1, 1)),
                Spec(id: 63, tag: 2, name: "", type: 30, literal: route == .solidPicker ? .solid : .radial),
                Spec(id: 64, tag: 2, name: "", type: 30, literal: .solid),
            ]
            patches.append((6, 4000, "builtin.multiplexer", "Palette", choices, [Spec(id: 65, tag: 2, name: "", type: 30)]))
            if route == .picker {
                // No gradient literals here: only the builder cable promotes this picker.
                patches.append((7, 4000, "builtin.multiplexer", "Base", [
                    Spec(id: 71, tag: 1, name: "Option", type: 6, literal: .integer(1)),
                    Spec(id: 72, tag: 2, name: "", type: 30, literal: .solid),
                    Spec(id: 73, tag: 2, name: "", type: 30, literal: .solid),
                ], [Spec(id: 74, tag: 2, name: "", type: 30)]))
            }
        }
        if relays {
            let tint: Literal = route == .relayed ? .radial : route == .solid ? .solid : .color(1, 1, 0, 1)
            patches.append((4, 4001, "builtin.value", "Tint",
                            [Spec(id: 41, tag: 1, name: "", type: 30, literal: tint)],
                            [Spec(id: 42, tag: 2, name: "", type: 30)]))
            patches.append((5, 4001, "builtin.group.output", "Published",
                            [Spec(id: 51, tag: 1, name: "", type: 30)], [Spec(id: 52, tag: 2, name: "", type: 30)]))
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
            let label = b.string(name)
            b.link(b.slot(patch, 4), label)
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
                    b.number(b.slot(info, 1), spec.subtype, 1)
                    if let literal = spec.literal {
                        b.link(b.slot(port, 4), value(&b, literal))
                    }
                }
            }
        }
        var cables: [((UInt64, UInt64), (UInt64, UInt64))] = []
        if state {
            cables = [((9, 94), (2, 21)), ((9, 94), (3, 36)), ((8, 82), (9, 91))]
            if route == .feedback {
                cables += [((9, 94), (6, 62)), ((1, 18), (6, 63)), ((6, 65), (8, 81))]
            }
        } else if combiner {
            cables = [((8, 85), (2, 21)), ((8, 85), (3, 36))]
            if route == .combiner { cables += [((9, 95), (8, 83)), ((1, 18), (9, 92))] }
        } else if transition {
            cables = [((8, 84), (2, 21)), ((8, 84), (3, 36))]
            if route == .transition { cables += [((9, 94), (8, 82)), ((1, 18), (9, 93))] }
        } else if picker {
            cables = [((6, 65), (2, 21)), ((6, 65), (3, 36))]
            if route == .picker { cables += [((7, 74), (6, 62)), ((1, 18), (7, 73))] }
        } else if relays {
            cables = [((5, 52), (2, cardColor)), ((5, 52), (3, 36)), ((4, 42), (5, 51))]
            if route == nil { cables.append(((1, 18), (4, 41))) }
        } else if route == nil {
            cables = [((1, 18), (2, cardColor)), ((1, 18), (3, 36))]
        }
        let cableList = b.vector(cables.count)
        b.link(b.slot(graph, 10), cableList)
        for (index, (from, to)) in cables.enumerated() {
            OrigamiFixture.cable(&b, vector: cableList, index: index, from: from, to: to)
        }
        return b.data
    }

    /// A ValueF: type 0, floatVal 1, float2Val 2, float4Val 4, boolVal 6, intVal 7,
    /// unstructuredVal 10.
    private static func value(_ b: inout OrigamiFixture.Builder, _ literal: Literal) -> Int {
        switch literal {
        case let .number(number):
            let table = b.table(2, [0, 1])
            b.number(b.slot(table, 1), number.bitPattern, 8)
            return table
        case let .integer(integer):
            let table = b.table(8, [0, 7])
            b.number(b.slot(table, 0), 6, 1)
            b.number(b.slot(table, 7), UInt64(bitPattern: integer), 8)
            return table
        case let .bool(flag):
            let table = b.table(7, [0, 6])
            b.number(b.slot(table, 0), 5, 1)
            b.number(b.slot(table, 6), flag ? 1 : 0, 1)
            return table
        case let .point(x, y):
            let table = b.table(4, [0, 2])
            b.number(b.slot(table, 0), 1, 1)
            b.number(b.slot(table, 2), x.bitPattern, 8)
            b.number(b.slot(table, 2) + 8, y.bitPattern, 8)
            return table
        case let .color(r, g, bl, a):
            let table = b.table(8, [0, 4])
            b.number(b.slot(table, 0), 30, 1)
            for (offset, component) in [r, g, bl, a].enumerated() {
                b.number(b.slot(table, 4) + offset * 8, component.bitPattern, 8)
            }
            return table
        case .linear, .radial, .solid:
            let table = b.table(21, [0, 20])
            b.number(b.slot(table, 0), 30, 1)
            let gradient: Int
            let colors: [[Double]]
            let positions: [Double]
            if case .linear = literal {
                gradient = b.table(2, [0, 1])
                b.number(b.slot(gradient, 1), 1, 1)
                colors = [[1, 0, 0, 1], [0, 1, 0, 0.25], [0, 0, 1, 1]]
                positions = [0, 1.25, 0.75]
            } else {
                gradient = b.table(7, [0, 1, 2, 3, 4])
                // Two inline FloatVec2F structs each take two of the fixture's 8-byte slots.
                let vtable = gradient - (4 + 7 * 2)
                b.number(vtable + 4 + 3 * 2, 40, 2)
                b.number(vtable + 4 + 4 * 2, 56, 2)
                b.number(b.slot(gradient, 1), 2, 1)
                for (index, component) in [0.25, 0.5, 0.75, 0.5].enumerated() {
                    b.number(b.slot(gradient, 2 + index), component.bitPattern, 8)
                }
                b.number(b.slot(gradient, 6), UInt64(Float(0.5).bitPattern), 4)
                if case .solid = literal { colors = [[1, 1, 0, 1]] }
                else { colors = [[1, 0, 0, 1], [0, 1, 0, 1], [0, 0, 1, 1]] }
                positions = [0, 0.5, 1]
            }
            b.link(b.slot(table, 20), gradient)
            let stops = b.vector(colors.count)
            b.link(b.slot(gradient, 0), stops)
            for (index, channels) in colors.enumerated() {
                let stop = b.table(5, index == 0 ? [1] : [0, 1])
                b.link(stops + 4 + index * 4, stop)
                b.number(b.slot(stop, 0), positions[index].bitPattern, 8)
                for (channel, component) in channels.enumerated() {
                    b.number(b.slot(stop, 1 + channel), component.bitPattern, 8)
                }
            }
            return table
        case let .stop(hex, progress, integer):
            // UnstructuredF: type 0, mapVal 1, floatVal 3, intVal 4, strVal 5.
            let table = b.table(11, [0, 10])
            b.number(b.slot(table, 0), 13, 1)
            let map = b.table(2, [0, 1])
            b.link(b.slot(table, 10), map)
            b.number(b.slot(map, 0), 1, 1)
            let entries = b.vector(2)
            b.link(b.slot(map, 1), entries)
            // FlatBuffer offsets point forward, including each map entry's value.
            let colorEntry = b.table(2, [0, 1]), progressEntry = b.table(2, [0, 1])
            b.link(entries + 4, colorEntry)
            b.link(entries + 8, progressEntry)
            let colorKey = b.string("color"), progressKey = b.string("progress")
            b.link(b.slot(colorEntry, 0), colorKey)
            b.link(b.slot(progressEntry, 0), progressKey)
            let color = b.table(6, [0, 5])
            b.number(b.slot(color, 0), 6, 1)
            let text = b.string(hex)
            b.link(b.slot(color, 5), text)
            let amount = integer ? b.table(5, [0, 4]) : b.table(4, [0, 3])
            b.number(b.slot(amount, 0), integer ? 4 : 3, 1)
            if integer {
                b.number(b.slot(amount, 4), UInt64(bitPattern: Int64(progress)), 8)
            } else {
                b.number(b.slot(amount, 3), progress.bitPattern, 8)
            }
            b.link(b.slot(colorEntry, 1), color)
            b.link(b.slot(progressEntry, 1), amount)
            return table
        }
    }
}
