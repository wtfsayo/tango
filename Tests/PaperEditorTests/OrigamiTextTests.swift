import AppKit
import CoreText
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiTextTests {
    private func decode(_ builtin: UInt64, _ inputs: [(UInt64, String, Value)]) throws -> Layer {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1]
        let ports = inputs.map { tag, name, value in
            OrigamiGraph.SourcePort(id: tag, name: name, defaultValue: value, defaultTable: nil, tag: tag)
        }
        graph.patches[1] = .init(builtin: builtin, prototype: builtin == 7000 ? "ios.TextField" : "",
                                 name: "Label", inputs: ports, outputs: [], position: nil)
        try graph.createNodes()
        return try #require(graph.layers[1])
    }

    @Test func namedFacesUseTheSystemFallbackOnlyWhenUnavailable() throws {
        for (name, weight) in [("SFProRounded-Bold", 700.0), ("SFProRounded-Semibold", 600.0)] {
            let layer = try decode(7002, [(16, "Font Name", .text(name)), (17, "Font Size", .number(80))])
            let family = layer.value(.fontFamily).textValue
            #expect(layer.value(.fontWeight) == .number(weight))
            if NSFont(name: name, size: 80) == nil {
                let font = FontBook.font(family: family, size: 80, weight: weight)
                let system = FontBook.font(family: "", size: 80, weight: weight)
                #expect(CTFontCopyPostScriptName(font) as String == CTFontCopyPostScriptName(system) as String)
            } else {
                #expect(family == "SF Pro Rounded")
            }
        }
    }

    @Test func counterLabelsUseTheirOwnWeightAndBothAlignments() throws {
        let layer = try decode(7002, [
            (12, "Text", .text("RESET")), (16, "Font Name", .text("SFProRounded-Semibold")),
            (17, "Font Size", .number(80)), (11, "Color", .color(.white)), (6, "Background", .color(.clear)),
            (183, "Alignment", .number(1)), (184, "Vertical Alignment", .number(1)), (18, "Color", .color(.black)),
        ])
        #expect(layer.value(.fontWeight) == .number(600))
        #expect(layer.value(.textAlignment) == .text("Center"))
        #expect(layer.value(.textVerticalAlignment) == .text("Middle"))
        #expect(layer.value(.textColor) == .color(.white))
    }

    @Test func fallbackMetricsSurviveReopeningWithoutFreezingTheTextStyle() throws {
        var label = try decode(7002, [
            (12, "Text", .text("SAMPLE")), (16, "Font Name", .text("SFProRounded-Semibold")),
            (17, "Font Size", .number(80)),
        ])
        label.set(.heightMode, .text("Auto"))
        label.set(.size, .size(Size2(width: 375, height: 0)))
        let document = Document(screen: Layer(kind: .screen, children: [label]))
        var reopened = try Document.decode(from: document.encoded()).screen
        #expect(ResolvedLayer(reopened).laidOut().children[0].size.height == 100)
        reopened.children[0].set(.fontSize, .number(40))
        #expect(ResolvedLayer(reopened).laidOut().children[0].size.height == 50)
    }

    @Test func repeatedFieldPortNamesAreDisambiguatedByTag() throws {
        let placeholder = ColorValue(white: 1, alpha: 0.4)
        let field = try decode(7000, [
            (12, "Text", .text("")), (15042, "Text", .text("Enter text here")),
            (15037, "Color", .color(placeholder)), (11, "Color", .color(.white)),
            (15071, "Cursor Color", .color(.black)),
            (16, "Font Name", .text("System-Regular")), (17, "Font Size", .number(40)),
        ])
        #expect(field.value(.placeholder) == .text("Enter text here"))
        #expect(field.value(.text) == .text(""))
        #expect(field.value(.placeholderColor) == .color(placeholder))
        #expect(field.value(.textColor) == .color(.white))
        #expect(field.value(.cursorColor) == .color(.black))
        #expect(field.value(.padding) == .number(0))
    }

    @Test func returnPulsesWithoutDismissingUnlessWiredToEndEditingAfterReopen() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1, 2]
        for id in graph.patchOrder {
            let base = id * 10
            graph.patches[id] = .init(
                builtin: id == 1 ? 7000 : 7010, prototype: id == 1 ? "ios.TextField" : "builtin.layer.textInput",
                name: "Field \(id)", inputs: [
                    .init(id: base + 1, name: "End Editing", type: 5, subtype: 1),
                ], outputs: [
                    .init(id: base + 2, name: "Text"),
                    .init(id: base + 3, name: "Editing", type: 5),
                    .init(id: base + 4, name: "Enter Pressed", type: 5, subtype: 1),
                ])
        }
        try graph.createNodes()
        var cables: [Connection] = []
        graph.connectPresentation(cables: &cables)
        let text = try #require(graph.routedOutputs[1]?[12])
        let editing = try #require(graph.routedOutputs[1]?[13])
        let enter = try #require(graph.routedOutputs[1]?[14])
        let secondEditing = try #require(graph.routedOutputs[2]?[23])
        let secondEnter = try #require(graph.routedOutputs[2]?[24])
        let dismiss = try #require(graph.routedInputs[2]?[21])
        cables.append(Connection(from: secondEnter, to: dismiss))

        var screen = Layer(name: "Screen", kind: .screen)
        for id in graph.patchOrder {
            var field = try #require(graph.layers[id])
            field.set(.anchor, .point(.zero))
            field.set(.position, .point(Point2(x: 20, y: Double(id) * 100)))
            field.set(.size, .size(Size2(width: 200, height: 44)))
            screen.children.append(field)
        }
        let document = PaperModel.Document(screen: screen, graph: Graph(nodes: graph.generated, connections: cables))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        func tick() { runtime.tick(dt: 1 / 60) }
        func tap(_ y: Double) {
            let point = Point2(x: 80, y: y)
            runtime.send(.touchDown(point))
            tick()
            runtime.send(.touchUp(point))
            tick()
        }
        tick()
        tap(120)
        runtime.send(.text("A"))
        tick()
        runtime.send(.submit)
        tick()
        #expect(runtime.outputValue(enter) == .pulse(true))
        #expect(runtime.outputValue(editing) == .bool(true))
        #expect(runtime.outputValue(text) == .text("A"))
        tick()
        #expect(runtime.outputValue(enter) == .pulse(false))
        tap(320)
        runtime.send(.text("B"))
        tick()
        #expect(runtime.outputValue(text) == .text("AB"))

        tap(220)
        #expect(runtime.outputValue(editing) == .bool(false))
        #expect(runtime.outputValue(secondEditing) == .bool(true))
        runtime.send(.submit)
        tick()
        #expect(runtime.outputValue(secondEnter) == .pulse(true))
        #expect(runtime.isEditingText)
        // The field reads its own Enter Pressed on the next tick.
        tick()
        #expect(runtime.outputValue(secondEditing) == .bool(false))
        #expect(!runtime.isEditingText)
    }

    @Test func keyboardInfoAndFieldShareLiveKeyboardStateAfterReopening() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1, 2]
        graph.patches[1] = .init(builtin: 7120, prototype: "builtin.keyboard.info", name: "Keyboard Info",
                                 inputs: [], outputs: [
                                    .init(id: 11, name: "Type"), .init(id: 12, name: "Appearence"),
                                    .init(id: 13, name: "Height"), .init(id: 14, name: "Progress"),
                                    .init(id: 15, name: "Tap", type: 5, subtype: 1),
                                 ])
        graph.patches[2] = .init(builtin: 7000, prototype: "ios.TextField", name: "Email", inputs: [
            .init(id: 21, name: "Keyboard Type", defaultValue: .number(7)),
            .init(id: 22, name: "Appearance", defaultValue: .number(2)),
            .init(id: 23, name: "End Editing", type: 5, subtype: 1),
        ], outputs: [.init(id: 24, name: "Keyboard Height")])
        try graph.createNodes()
        var cables: [Connection] = []
        graph.connectPresentation(cables: &cables)
        let info = try #require(graph.nodes[1])
        func output(_ id: UInt64) throws -> PortRef {
            let port = try #require(graph.ports[1]?[id])
            return PortRef(node: info.id, port: port)
        }
        let type = try output(11), appearance = try output(12), height = try output(13)
        let progress = try output(14), tap = try output(15)
        let fieldHeight = try #require(graph.routedOutputs[2]?[24])
        let dismiss = try #require(graph.routedInputs[2]?[23])
        cables.append(Connection(from: tap, to: dismiss))
        var field = try #require(graph.layers[2])
        field.set(.anchor, .point(.zero))
        field.set(.position, .point(Point2(x: 20, y: 100)))
        field.set(.size, .size(Size2(width: 200, height: 44)))
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [field]
        let document = PaperModel.Document(screen: screen, graph: Graph(nodes: [info] + graph.generated, connections: cables))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        func tick() { runtime.tick(dt: 1 / 60) }
        tick()
        let point = Point2(x: 80, y: 120)
        runtime.send(.touchDown(point))
        tick()
        runtime.send(.touchUp(point))
        tick()
        tick()
        #expect(runtime.outputValue(type) == .number(7))
        #expect(runtime.outputValue(appearance) == .number(2))
        #expect(runtime.outputValue(tap) == .pulse(false))
        #expect(runtime.outputValue(progress) == .number(0))

        runtime.setDevice("keyboard.height", .number(122.5))
        runtime.setDevice("keyboard.progress", .number(0.375))
        runtime.deviceEvent("keyboard.tap")
        tick()
        #expect(runtime.outputValue(tap) == .pulse(true))
        #expect(!runtime.isEditingText)
        tick()
        #expect(runtime.outputValue(tap) == .pulse(false))
        #expect(runtime.outputValue(type) == .number(0))
        #expect(runtime.outputValue(appearance) == .number(0))
        #expect(runtime.outputValue(height) == .number(122.5))
        #expect(runtime.outputValue(fieldHeight) == .number(122.5))
        #expect(runtime.outputValue(progress) == .number(0.375))

        runtime.setDevice("keyboard.type", .number(4))
        runtime.setDevice("keyboard.appearance", .number(1))
        tick()
        #expect(runtime.outputValue(type) == .number(4))
        #expect(runtime.outputValue(appearance) == .number(1))
        runtime.deviceEvent("keyboard.tap")
        runtime.restart()
        tick()
        #expect(runtime.outputValue(tap) == .pulse(false))
        for port in [type, appearance, height, fieldHeight, progress] {
            #expect(runtime.outputValue(port) == .number(0))
        }
    }

    /// Clear Button (tag 28600) keeps its choice, by number, and the component's default
    /// While Editing when the document stores none. Only a field holding it lists it.
    @Test func textFieldClearButtonImportsItsChoiceAndSurvivesReopening() throws {
        for (number, mode) in [(0.0, "Never"), (1, "While Editing"), (2, "Unless Editing"), (3, "Always")] {
            let field = try decode(7000, [(28600, "Clear Button", .number(number))])
            #expect(field.value(.clearButton) == .text(mode))
            let reopened = try Document.decode(from: Document(screen: Layer(kind: .screen, children: [field])).encoded())
            #expect(reopened.screen.children[0].value(.clearButton) == .text(mode))
            #expect(reopened.screen.children[0].applicable.contains(.clearButton))
        }
        let component = try decode(7000, [])
        #expect(component.value(.clearButton) == .text("While Editing"))
        let cursor = ColorValue(red: 10 / 255, green: 132 / 255, blue: 1)
        #expect(component.value(.cursorColor) == .color(OrigamiImport.SourceProfile.displayP3.sRGBColor(cursor)))
        let input = try decode(7010, [])
        #expect(input.properties[.cursorColor] == nil)
        #expect(input.properties[.clearButton] == nil && !input.applicable.contains(.clearButton))
        #expect(!Layer(kind: .textField).applicable.contains(.clearButton))
    }

    @Test func clearButtonCableUsesIntegerPrecisionWithoutChangingTheStoredChoice() throws {
        var source = OrigamiGraph(data: Data(), assets: [:], sourceProfile: .sRGB)
        source.patchOrder = [1]
        source.patches[1] = .init(builtin: 7000, prototype: "ios.TextField", name: "Field", inputs: [
            .init(id: 11, name: "Clear Button", defaultValue: .number(0), type: 6, subtype: 2, tag: 28600),
        ], outputs: [])
        try source.createNodes()
        let field = try #require(source.layers[1])
        let view = try #require(source.nodes[1])
        let port = try #require(source.ports[1]?[11])
        #expect(field.value(.cursorColor).colorValue.hex == "#0A84FF")
        let screen = Layer(kind: .screen, children: [field])
        for (number, visible) in [(1.999, false), (1.999999, true)] {
            var graph = Graph(nodes: [view])
            let driver = graph.add(PatchNode(kind: "value", inputs: ["value": .number(number)]))
            graph.connect(from: .init(node: driver, port: "value"), to: .init(node: view.id, port: port))
            let document = PaperModel.Document(screen: screen, graph: graph)
            let reopened = try PaperModel.Document.decode(from: document.encoded())
            let runtime = Runtime(document: reopened)
            runtime.tick(dt: 0)
            let shown = try #require(runtime.resolved.find(field.id))
            #expect(shown.showsClearButton == visible)
            #expect(shown.value(.clearButton) == .text(visible ? "Unless Editing" : "While Editing"))
            #expect(reopened.screen.children[0].value(.clearButton) == .text("Never"))
        }
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(screen: screen)))
        store.setProperty(.clearButton, of: field.id, to: .text("Always"))
        let edited = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(ResolvedLayer(edited.screen.children[0]).showsClearButton)
    }

    /// Component_Text Input with a clear tap, as Origami played it: the glyph is pressed from
    /// the frame the finger comes down to the last one it is held, a tap empties the field
    /// on the frame after it lifts, and a finger dragged away (or cancelled) clears nothing.
    @Test func clearButtonPressesOnDownAndEmptiesTheFieldTheFrameAfterItsTap() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 7000, prototype: "ios.TextField", name: "Text Field", inputs: [
            .init(id: 11, name: "Clear Button", defaultValue: .number(1), tag: 28600),
        ], outputs: [.init(id: 13, name: "Text"), .init(id: 14, name: "Editing", type: 5)])
        try graph.createNodes()
        var cables: [Connection] = []
        graph.connectPresentation(cables: &cables)
        let text = try #require(graph.routedOutputs[1]?[13])
        let editing = try #require(graph.routedOutputs[1]?[14])
        var field = try #require(graph.layers[1])
        field.set(.anchor, .point(.zero))
        field.set(.position, .point(Point2(x: 20, y: 100)))
        field.set(.size, .size(Size2(width: 257, height: 120)))
        let document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen, children: [field]),
                                           graph: Graph(nodes: graph.generated, connections: cables))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        func tick() { runtime.tick(dt: 1 / 60) }
        func shown() throws -> ResolvedLayer { try #require(runtime.resolved.find(field.id)) }
        let clear = Point2(x: 260, y: 160)

        tick()
        // Not editing, the field shows no clear button: a tap there only begins editing.
        runtime.send(.touchBegan(id: 1, clear))
        tick()
        #expect(try !shown().isClearPressed)
        runtime.send(.touchEnded(id: 1, clear))
        tick()
        #expect(runtime.outputValue(editing) == .bool(true))
        runtime.send(.text("Hello"))
        tick()
        #expect(try shown().showsClearButton)
        #expect(try shown().caretOpacity != nil)

        runtime.send(.touchBegan(id: 2, clear))
        tick()
        #expect(try shown().isClearPressed)
        tick()
        #expect(try shown().isClearPressed)
        runtime.send(.touchEnded(id: 2, clear))
        tick()
        #expect(try !shown().isClearPressed)
        #expect(runtime.outputValue(text) == .text("Hello"))
        #expect(try shown().value(.text) == .text("Hello"))
        tick()
        #expect(runtime.outputValue(text) == .text(""))
        #expect(runtime.outputValue(editing) == .bool(true))
        #expect(try !shown().showsClearButton)

        runtime.send(.text("Again"))
        tick()
        runtime.send(.touchBegan(id: 3, clear))
        tick()
        runtime.send(.touchChanged(id: 3, Point2(x: 140, y: 170)))
        tick()
        // The Interaction's Down holds while the finger is away from the button.
        #expect(try shown().isClearPressed)
        runtime.send(.touchEnded(id: 3, Point2(x: 140, y: 170)))
        tick()
        tick()
        #expect(try !shown().isClearPressed)
        #expect(runtime.outputValue(text) == .text("Again"))

        runtime.send(.touchBegan(id: 4, clear))
        tick()
        runtime.send(.touchCancelled(id: 4))
        tick()
        tick()
        #expect(try !shown().isClearPressed)
        #expect(runtime.outputValue(text) == .text("Again"))

        // GesturePatch latches movement beyond four points, even after returning to the start.
        for (id, distance) in [(5, 4.01), (6, 4.0)] {
            runtime.send(.touchBegan(id: id, clear))
            tick()
            runtime.send(.touchChanged(id: id, Point2(x: clear.x + distance, y: clear.y)))
            tick()
            runtime.send(.touchChanged(id: id, clear))
            tick()
            #expect(try shown().isClearPressed)
            runtime.send(.touchEnded(id: id, clear))
            tick()
            #expect(runtime.outputValue(text) == .text("Again"))
            tick()
            #expect(runtime.outputValue(text) == .text(distance > 4 ? "Again" : ""))
        }
    }

    /// Unless Editing shows the button on a field that is not being edited: its tap begins
    /// editing on the frame of the tap, and the field empties on the next.
    @Test func clearButtonTapBeginsEditingOnItsFrame() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 7000, prototype: "ios.TextField", name: "Text Field", inputs: [
            .init(id: 11, name: "Clear Button", defaultValue: .number(2), tag: 28600),
            .init(id: 12, name: "Cursor Color", defaultValue: .color(.black), tag: 15071),
            .init(id: 15, name: "End Editing", type: 5, subtype: 1),
        ], outputs: [.init(id: 13, name: "Text"), .init(id: 14, name: "Editing", type: 5)])
        try graph.createNodes()
        var cables: [Connection] = []
        graph.connectPresentation(cables: &cables)
        let text = try #require(graph.routedOutputs[1]?[13])
        let editing = try #require(graph.routedOutputs[1]?[14])
        var field = try #require(graph.layers[1])
        field.set(.anchor, .point(.zero))
        field.set(.position, .point(Point2(x: 20, y: 100)))
        field.set(.size, .size(Size2(width: 257, height: 120)))
        field.set(.text, .text("Draft"))
        let document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen, children: [field]),
                                           graph: Graph(nodes: graph.generated, connections: cables))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        func tick() { runtime.tick(dt: 1 / 60) }
        let clear = Point2(x: 260, y: 160)

        tick()
        #expect(runtime.resolved.find(field.id)?.showsClearButton == true)
        runtime.send(.touchBegan(id: 1, clear))
        tick()
        #expect(runtime.resolved.find(field.id)?.isClearPressed == true)
        #expect(runtime.outputValue(editing) == .bool(false))
        runtime.send(.touchEnded(id: 1, clear))
        tick()
        #expect(runtime.outputValue(editing) == .bool(true))
        #expect(runtime.outputValue(text) == .text("Draft"))
        tick()
        #expect(runtime.outputValue(text) == .text(""))
    }

    @Test func rawInputTextIsNotAPlaceholder() throws {
        let field = try decode(7010, [(12, "Text", .text("Initial value"))])
        #expect(field.value(.text) == .text("Initial value"))
        #expect(field.value(.placeholder) == .text(""))
    }
}
