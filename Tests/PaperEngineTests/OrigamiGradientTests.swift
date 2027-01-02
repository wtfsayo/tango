import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Origami's Gradient Builder (builtin 8015, GradientBuilderPatch.cpp and
/// gradient_color_utils.cpp) and the gradient its Gradient Fill layer (builtin 7006) paints.
@Suite struct OrigamiGradientTests {
    private func stop(_ color: String, _ progress: Double? = nil) -> Value {
        var fields: [String: Value] = ["color": .text(color)]
        if let progress { fields["progress"] = .number(progress) }
        return .object(fields)
    }

    private func gradient(_ runtime: Runtime, _ node: NodeID) throws -> LayerGradient {
        try #require(runtime.outputValue(.init(node: node, port: "gradient")).flatMap(LayerGradient.init))
    }

    @Test func colorPickerSelectsWholeLoopsOrIndividualRowsWithoutClipping() throws {
        let evaluate = try #require(PatchRegistry.standard.definition(LayerGradient.pickerKind)?.evaluateLoop)
        let extended = ColorValue(red: 1.2, green: -0.1, blue: 0.4)
        let radial = LayerGradient.origamiFill(type: 1, start: .zero, end: .init(x: 1, y: 0),
                                               startColor: extended, endColor: .white).value
        func rows(_ options: [Value]) -> [[Value]] {
            var context = LoopContext(inputs: [options, [.color(.white), radial], [], [.color(.clear)]],
                                      outputs: [], state: nil, dt: 0, time: 0, valueType: .json)
            evaluate(&context)
            return context.outputs
        }
        let whole = rows([])
        #expect(whole.map { $0[1] } == [.color(.white), .color(extended)])
        #expect(whole.last?.first == radial)
        #expect(rows([.number(1)]).isEmpty)
        let selected = rows([.number(1), .number(0), .number(99), .number(-1)])
        #expect(selected.map { $0[1] } == [.color(.black), .color(extended), .color(.clear), .color(extended)])
        #expect(selected.map { LayerGradient($0[0])?.firstColor } == [.black, extended, .clear, extended])
        #expect(selected.last?.first == radial)
    }

    @Test func delayedGradientsScheduleChangesBeyondTheFirstStopAndKeepThePreviousWidth() throws {
        let first = LayerGradient.origamiFill(type: 1, start: .zero, end: .init(x: 0.5, y: 0.5),
                                              startColor: .white, endColor: .black)
        var second = first
        second.ratio = 0.25
        second.stops[1].color = .clear
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([first.value, .color(.clear)])],
                                         valueType: .json))
        let delay = graph.add(PatchNode(kind: LayerGradient.delayKind))
        graph.connect(from: .init(node: source, port: "value"), to: .init(node: delay, port: "value"))
        var document = try Document.decode(from: Document(graph: graph).encoded())
        let runtime = Runtime(document: document)
        let gradients = PortRef(node: delay, port: "gradient")
        let colors = PortRef(node: delay, port: "color")
        #expect(runtime.tick(dt: 0))
        #expect(runtime.outputValues(colors) == [.color(.black), .color(.black)])
        document.graph.update(source) { $0.inputs["array"] = .array([second.value, .color(.clear)]) }
        runtime.update(document: document)
        #expect(runtime.tick(dt: 0))
        #expect(runtime.outputValues(gradients).first == first.value)
        #expect(runtime.outputValues(colors) == [.color(.white), .color(.clear)])
        document.graph.update(source) { $0.inputs["array"] = .array([]) }
        runtime.update(document: document)
        #expect(runtime.tick(dt: 0))
        #expect(runtime.outputValues(gradients).first == second.value)
        #expect(runtime.outputValues(colors) == [.color(.white), .color(.clear)])
        #expect(!runtime.tick(dt: 0))
        #expect(runtime.outputValues(gradients).isEmpty && runtime.outputValues(colors).isEmpty)
    }

    @Test func sampleKeepsEachGradientAndItsFirstColorTogetherAcrossResets() throws {
        let evaluate = try #require(PatchRegistry.standard.definition(LayerGradient.sampleKind)?.evaluateLoop)
        let wide = ColorValue(red: 1.1, green: -0.2, blue: 0.6)
        let radial = LayerGradient.origamiFill(type: 1, start: .zero, end: .init(x: 1, y: 0),
                                               startColor: wide, endColor: .clear).value
        var rows: [[Value]] = []
        func step(_ input: [Value], _ sample: [Bool], reset: [Bool] = []) {
            var ctx = LoopContext(inputs: [input, sample.map(Value.bool), reset.map(Value.pulse)],
                                  outputs: rows, state: nil, dt: 0, time: 0, valueType: .json)
            evaluate(&ctx)
            rows = ctx.outputs
        }
        step([radial, .color(.white)], [true], reset: [true])
        #expect(rows.map { $0[1] } == [.color(wide), .color(.white)])
        step([], [false, false], reset: [false, true])
        #expect(rows.first == [radial, .color(wide)])
        #expect(rows.map { LayerGradient($0[0])?.firstColor } == [wide, .black])
        step([.color(.clear)], [false])
        #expect(rows == [[radial, .color(wide)]])
        step([.color(.white)], [false, false], reset: [true, false])
        #expect(rows.map { $0[1] } == [.color(.black), .color(.black)])
        #expect(rows.map { LayerGradient($0[0])?.firstColor } == [.black, .black])
    }

    @Test func newStopsCopyTheLastDefault() {
        let ports = PatchRegistry.standard.ports(for: PatchNode(kind: LayerGradient.builderKind, inputCount: 3)).inputs
        #expect(ports.map(\.id) == ["type", "start", "end", "ratio", "colorSpace", "stop0", "stop1", "stop2"])
        #expect(ports[5].defaultValue == stop("#FFFFFF", 0))
        #expect(ports[6].defaultValue == stop("#000000", 1))
        #expect(ports[7].defaultValue == stop("#000000", 1))
        #expect(PatchRegistry.standard.variableInputCount(for: PatchNode(kind: LayerGradient.builderKind))?.range == 2...100)
    }

    /// The defaults: white at 0 to black at 1, diagonally across the view, linear.
    @Test func defaultsBuildTheDiagonalWhiteToBlack() throws {
        var graph = Graph()
        let builder = graph.add(PatchNode(kind: LayerGradient.builderKind))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(try gradient(runtime, builder) == LayerGradient(
            shape: .linear, stops: [.init(position: 0, color: .white), .init(position: 1, color: .black)],
            start: .zero, end: Point2(x: 1, y: 1)))
        #expect(runtime.outputValue(.init(node: builder, port: "color")) == .color(.white))
    }

    /// Every stop literal is kept, in port order and unsorted, read as parseGradientStop
    /// reads it: #RGB, #RRGGBB and #RRGGBBAA, black for anything else, 0 for a missing
    /// progress, no clamping. A JSON array is one black stop; a number adds none.
    @Test func everyStopIsParsedAsOrigamiDoes() throws {
        var graph = Graph()
        let builder = graph.add(PatchNode(kind: LayerGradient.builderKind, inputs: [
            "stop0": stop("#F00", 0.75),
            "stop1": stop("00FF0080", 0.25),
            "stop2": stop("red", 1.5),
            "stop3": stop("#0000FF"),
            "stop4": .array([stop("#FFF", 0.5)]),
            "stop5": .number(3),
            "stop6": .object(["color": .number(1), "progress": .text("0.5"), "other": .bool(true)]),
        ], inputCount: 7))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        let built = try gradient(runtime, builder)
        #expect(built.stops == [
            .init(position: 0.75, color: ColorValue(red: 1, green: 0, blue: 0)),
            .init(position: 0.25, color: ColorValue(red: 0, green: 1, blue: 0, alpha: 128.0 / 255)),
            .init(position: 1.5, color: .black),
            .init(position: 0, color: ColorValue(red: 0, green: 0, blue: 1)),
            .init(position: 0, color: .black),
            .init(position: 0, color: .black),
        ])
        #expect(runtime.outputValue(.init(node: builder, port: "color")) == .color(ColorValue(red: 1, green: 0, blue: 0)))
    }

    /// Each item of a loop on a stop port is its own stop; Type, Start, End and Ratio read
    /// only their first item. The output is one gradient, never a loop.
    @Test func aLoopOfStopsAddsOneStopPerItem() throws {
        var graph = Graph()
        let stops = graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": stop("#FF0000", 0), "value1": stop("#00FF00", 0.5), "value2": stop("#0000FF", 1),
        ], valueType: .json))
        let types = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .number(1), "value1": .number(0)]))
        let builder = graph.add(PatchNode(kind: LayerGradient.builderKind, inputs: ["ratio": .number(0.5)]))
        graph.connect(from: .init(node: stops, port: "loop"), to: .init(node: builder, port: "stop1"))
        graph.connect(from: .init(node: types, port: "loop"), to: .init(node: builder, port: "type"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: builder, port: "gradient")).count == 1)
        let built = try gradient(runtime, builder)
        #expect(built.shape == .radial)
        #expect(built.ratio == 0.5)
        #expect(built.stops.map(\.position) == [0, 0, 0.5, 1])
        #expect(built.stops.map(\.color) == [.white, ColorValue(red: 1, green: 0, blue: 0),
                                             ColorValue(red: 0, green: 1, blue: 0), ColorValue(red: 0, green: 0, blue: 1)])
    }

    /// Integer(type): 0 is Linear and any other whole number Radial. Ratio is 1 for Linear
    /// whatever is wired.
    @Test(arguments: [(0.0, false), (0.9, false), (-0.5, false), (1.0, true), (2.0, true), (-1.0, true)])
    func typeTruncatesAndLinearIgnoresRatio(type: Double, radial: Bool) throws {
        var graph = Graph()
        let builder = graph.add(PatchNode(kind: LayerGradient.builderKind, inputs: ["type": .number(type), "ratio": .number(3)]))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        let built = try gradient(runtime, builder)
        #expect(built.shape == (radial ? .radial : .linear))
        #expect(built.ratio == (radial ? 3 : 1))
    }

    /// No stops at all: an empty gradient whose first color is clear.
    @Test func withoutStopsTheFirstColorIsClear() throws {
        var graph = Graph()
        let builder = graph.add(PatchNode(kind: LayerGradient.builderKind, inputs: ["stop0": .text("x"), "stop1": .number(0)]))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(try gradient(runtime, builder).stops.isEmpty)
        #expect(runtime.outputValue(.init(node: builder, port: "color")) == .color(.clear))
    }

    /// In Display P3 the hex components are read in that space, as the Hex Color patch reads them.
    @Test func hexStopsAreReadInThePatchColorSpace() throws {
        var graph = Graph()
        let builder = graph.add(PatchNode(kind: LayerGradient.builderKind, inputs: [
            "colorSpace": .text("Display P3"), "stop0": stop("#FF0000", 0), "stop1": stop("#808080", 1),
        ]))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        let built = try gradient(runtime, builder)
        #expect(built.stops[0].color == OrigamiColorSpace.displayP3.color(fromSource: ColorValue(red: 1, green: 0, blue: 0)))
        #expect(built.stops[0].color != ColorValue(red: 1, green: 0, blue: 0))
        // Grays are the same in both spaces.
        #expect(built.stops[1].color == ColorValue(white: 128.0 / 255))
    }

    @Test func colorSplitterClampsAllStopsButNotTheirPositionsOrGeometry() throws {
        var gradient = LayerGradient(shape: .radial, stops: [
            .init(position: 1.3, color: .init(red: 1.5, green: -1, blue: 0.25, alpha: 2)),
            .init(position: -1, color: .init(white: 0.5, alpha: -1)),
        ], start: .init(x: 0.3, y: 0.25), end: .init(x: 2, y: 1), ratio: 0.45)
        let node = PatchNode(kind: LayerGradient.relayKind, inputs: ["value": gradient.value])
        let runtime = Runtime(document: Document(graph: Graph(nodes: [node])))
        runtime.tick(dt: 0)
        gradient.stops[0].color = .init(red: 1, green: 0, blue: 0.25)
        gradient.stops[1].color = .init(white: 0.5, alpha: 0)
        #expect(try self.gradient(runtime, node.id) == gradient)
        #expect(runtime.outputValue(.init(node: node.id, port: "color")) == .color(gradient.firstColor))
    }

    /// The Gradient Fill layer's two stops: its colors at 0 and 1. Only a type that
    /// truncates to 1 is radial.
    @Test(arguments: [(0.0, false), (1.0, true), (1.5, true), (2.0, false), (-1.0, false)])
    func gradientFillPaintsTwoStops(type: Double, radial: Bool) throws {
        var graph = Graph()
        let fill = graph.add(PatchNode(kind: LayerGradient.fillKind, inputs: [
            "type": .number(type), "start": .point(Point2(x: 0.5, y: 0.5)), "end": .point(Point2(x: 1, y: 0.5)),
            "startColor": .color(ColorValue(red: 1, green: 0, blue: 0)),
        ]))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(try gradient(runtime, fill) == LayerGradient(
            shape: radial ? .radial : .linear,
            stops: [.init(position: 0, color: ColorValue(red: 1, green: 0, blue: 0)), .init(position: 1, color: .white)],
            start: Point2(x: 0.5, y: 0.5), end: Point2(x: 1, y: 0.5)))
    }

    /// A view's Gradient comes through its cable, and a reopened document still has it.
    @Test func aCabledGradientReachesTheViewAndSurvivesSaving() throws {
        let view = Layer(kind: .view, properties: [.size: .size(Size2(width: 100, height: 40))])
        var graph = Graph()
        let builder = graph.add(PatchNode(kind: LayerGradient.builderKind, inputs: [
            "stop0": stop("#FF0000", 0), "stop1": stop("#00FF00", 0.5), "stop2": stop("#0000FF", 1),
        ], inputCount: 3))
        let patch = graph.add(PatchNode.view(of: view.id))
        graph.connect(from: .init(node: builder, port: "gradient"), to: .init(node: patch, port: LayerProperty.gradient.rawValue))
        let document = Document(screen: Layer(kind: .screen, children: [view]), graph: graph)
        let reopened = try JSONDecoder().decode(Document.self, from: JSONEncoder().encode(document))
        for document in [document, reopened] {
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let drawn = try #require(runtime.resolvedLayer(view.id))
            let painted = try #require(LayerGradient(drawn.value(.gradient)))
            #expect(painted.stops.map(\.color) == [ColorValue(red: 1, green: 0, blue: 0), ColorValue(red: 0, green: 1, blue: 0),
                                                   ColorValue(red: 0, green: 0, blue: 1)])
        }
    }

    /// A Gradient Fill layer loops the patch: each color of a loop paints its own copy of
    /// the view, as Origami makes one fill per loop index.
    @Test func aLoopedGradientFillRepeatsItsView() throws {
        let red = ColorValue(red: 1, green: 0, blue: 0), green = ColorValue(red: 0, green: 1, blue: 0)
        let view = Layer(kind: .view)
        var graph = Graph()
        let colors = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .color(red), "value1": .color(green)],
                                         valueType: .color, inputCount: 2))
        let fill = graph.add(PatchNode(kind: LayerGradient.fillKind))
        let patch = graph.add(PatchNode.view(of: view.id))
        graph.connect(from: .init(node: colors, port: "loop"), to: .init(node: fill, port: "startColor"))
        graph.connect(from: .init(node: fill, port: "gradient"), to: .init(node: patch, port: LayerProperty.gradient.rawValue))
        let runtime = Runtime(document: Document(screen: Layer(kind: .screen, children: [view]), graph: graph))
        runtime.tick(dt: 0)
        let copies = runtime.resolved.children.filter { $0.id == view.id }
        #expect(copies.map(\.instance) == [0, 1])
        let expected: [[ColorValue]?] = [[red, .white], [green, .white]]
        #expect(copies.map { LayerGradient($0.value(.gradient))?.stops.map(\.color) } == expected)
    }

    @Test func editableGradientsKeepExtendedColorsAndReadEarlierPointObjects() throws {
        let color = ColorValue(red: -0.125, green: 1.07, blue: 0.1234567890123456, alpha: 0.375)
        let gradient = LayerGradient(shape: .radial, stops: [.init(position: 0.8, color: color), .init(position: 0.1, color: .white)],
                                     start: .init(x: -0.5, y: 0.125), end: .init(x: 1.25, y: 0.875), ratio: 0.75)
        #expect(LayerGradient(gradient.editableValue) == gradient)
        #expect(LayerGradient.storedInput(LayerGradient.editableInput(.color(color))) == .color(color))
        let old = try #require(Value.parseJSON(##"{"start":{"x":-1,"y":0.25},"end":[1,2],"stops":[{"color":"#00FF0080"}]}"##))
        let decoded = try #require(LayerGradient(old))
        #expect(decoded.start == Point2(x: -1, y: 0.25))
        #expect(decoded.end == Point2(x: 1, y: 2))
        #expect(decoded.firstColor == ColorValue(red: 0, green: 1, blue: 0, alpha: 128.0 / 255))
    }

    /// The stored form reads back exactly, and hex text and [x, y] pairs are read too.
    @Test func theStoredFormRoundTrips() throws {
        let gradient = LayerGradient(shape: .radial, stops: [.init(position: 0.2, color: ColorValue(red: 0.1, green: 0.2, blue: 0.3, alpha: 0.4))],
                                     start: Point2(x: 0.25, y: 0.5), end: Point2(x: 2, y: -1), ratio: 0.5)
        #expect(LayerGradient(gradient.value) == gradient)
        let data = try JSONEncoder().encode(gradient.value)
        #expect(LayerGradient(try JSONDecoder().decode(Value.self, from: data)) == gradient)
        let written = LayerGradient(.object([
            "stops": .array([.object(["color": .text("#00FF00"), "position": .number(1)])]),
            "start": .array([.number(0), .number(1)]),
        ]))
        #expect(written == LayerGradient(shape: .linear, stops: [.init(position: 1, color: ColorValue(red: 0, green: 1, blue: 0))],
                                         start: Point2(x: 0, y: 1), end: Point2(x: 1, y: 1)))
        #expect(LayerGradient(.object([:])) == nil)
    }
}
