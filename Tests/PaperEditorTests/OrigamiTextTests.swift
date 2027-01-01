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

    @Test func rawInputTextIsNotAPlaceholder() throws {
        let field = try decode(7010, [(12, "Text", .text("Initial value"))])
        #expect(field.value(.text) == .text("Initial value"))
        #expect(field.value(.placeholder) == .text(""))
    }
}
