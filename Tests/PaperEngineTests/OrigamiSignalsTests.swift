import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiSignalsTests {
    private func definition(_ kind: String) throws -> PatchDefinition {
        try #require(StandardPatches.origamiSignals.first { $0.kind == kind })
    }

    @Test func tapClassificationWaitsForTheFinalFallingEdge() throws {
        let taps = try definition("origamiDoubleTap")
        var state: (any Sendable)?
        func step(_ time: Double, tap: Bool = false) -> [Value] {
            var context = EvalContext(inputs: [.pulse(tap), .number(0.25)], outputs: [.pulse(false), .pulse(false)],
                                      state: state, dt: 1 / 60, time: time, valueType: .number)
            taps.evaluate(&context)
            state = context.state
            return context.outputs
        }
        let quiet: [Value] = [.pulse(false), .pulse(false)]
        #expect(step(0, tap: true) == quiet)
        #expect(step(0.025) == quiet)
        #expect(step(0.125, tap: true) == quiet)
        #expect(step(0.15) == quiet)
        #expect(step(0.39) == quiet)
        #expect(step(0.4) == [.pulse(true), .pulse(false)])
        #expect(step(0.5, tap: true) == quiet)
        #expect(step(0.55) == quiet)
        #expect(step(0.8) == [.pulse(false), .pulse(true)])
        #expect(step(0.9) == quiet)
    }

    @Test func earlyReleaseCancelsThePendingHold() throws {
        let hold = try definition("origamiLongPress")
        var state: (any Sendable)?
        var held = Value.bool(false)
        func step(_ time: Double, down: Bool, delay: Double = 0.25) -> Value {
            var context = EvalContext(inputs: [.bool(down), .number(delay)], outputs: [held],
                                      state: state, dt: 1 / 60, time: time, valueType: .number)
            hold.evaluate(&context)
            state = context.state
            held = context.outputs[0]
            return held
        }
        #expect(step(0, down: true) == .bool(false))
        #expect(step(0.2, down: false) == .bool(false))
        #expect(step(0.5, down: true) == .bool(false))
        #expect(step(0.75, down: true) == .bool(true))
        #expect(step(0.78, down: true, delay: 1) == .bool(true))
        #expect(step(0.8, down: false) == .bool(false))
        #expect(step(0.85, down: true, delay: 1) == .bool(false))
        #expect(step(1, down: true, delay: 0.125) == .bool(true))
    }

    @Test func sampleTracksUntilReleaseAndResetsWhileIdle() throws {
        let sample = try definition("origamiSample")
        let evaluate = try #require(sample.evaluateLoop)
        var rows: [[Value]] = []
        func step(_ values: [Double], _ held: [Bool], reset: [Bool] = []) -> [Value] {
            var context = LoopContext(inputs: [values.map(Value.number), held.map(Value.bool), reset.map(Value.pulse)],
                                      outputs: rows, state: nil, dt: 1 / 60, time: 0, valueType: .number)
            evaluate(&context)
            rows = context.outputs
            return rows.map { $0[0] }
        }
        #expect(step([], []) == [.number(0)])
        #expect(step([3], [true]) == [.number(3)])
        #expect(step([7], [true], reset: [true]) == [.number(7)])
        #expect(step([9], [false]) == [.number(7)])
        #expect(step([], []) == [.number(7)])
        #expect(step([9], [false], reset: [true]) == [.number(0)])

        #expect(step([4, 6], [true, false, true]) == [.number(4), .number(0), .number(4)])
        #expect(step([], [false, false, false], reset: [false, false, true]) == [.number(4), .number(0), .number(0)])
        #expect(step([1, 2, 3], [true]) == [.number(1), .number(2), .number(3)])
        #expect(step([], [false]) == [.number(1)])
        #expect(step([], [false, false]) == [.number(1), .number(0)])
        #expect(step([], [true]) == [.number(0)])
    }

    @Test func velocityUsesFrameDifferencesNotSeconds() throws {
        let delta = try definition("origamiDelta")
        var state: (any Sendable)?
        func step(_ value: Double) -> Value {
            var context = EvalContext(inputs: [.number(value)], outputs: [.number(0)], state: state, dt: 1 / 60, time: 0, valueType: .number)
            delta.evaluate(&context)
            state = context.state
            return context.outputs[0]
        }
        #expect(step(12) == .number(0))
        #expect(step(7) == .number(-5))
        #expect(step(7) == .number(0))
    }

    @Test func decimalPlacesAndCursorUseTheIntegerPortGrid() throws {
        var round = EvalContext(inputs: [.number(12.345), .number(1.9)], outputs: [.number(0), .number(0), .number(0)],
                                state: nil, dt: 0, time: 0, valueType: .number)
        try definition("origamiRound").evaluate(&round)
        #expect(round.outputs == [.number(12.3), .number(12.3), .number(12.4)])
        let cursor = try definition("origamiMouseCursor")
        let size = Size2(width: 16, height: 16)
        for (value, expected) in [(2.9, 2), (2.999999, 3), (19.9, 19), (20, nil), (-1, nil)] as [(Double, Int?)] {
            var context = EvalContext(inputs: [.number(value), .text(""), .pulse(true), .size(size)],
                                      outputs: [], state: nil, dt: 0, time: 0, valueType: .number)
            cursor.evaluate(&context)
            #expect(context.effects == (expected.map { [.mouseCursor(index: $0, image: "", size: size)] } ?? []))
        }
    }

    @Test func roundAndCurvePreserveOrigamiSemantics() throws {
        var round = EvalContext(inputs: [.number(-1.234), .number(2)], outputs: [.number(0), .number(0), .number(0)], state: nil, dt: 0, time: 0, valueType: .number)
        try definition("origamiRound").evaluate(&round)
        #expect(round.outputs == [.number(-1.23), .number(-1.24), .number(-1.23)])
        var curve = EvalContext(inputs: [.number(0.25), .number(1)], outputs: [.number(0)], state: nil, dt: 0, time: 0, valueType: .number)
        try definition("origamiCurve").evaluate(&curve)
        #expect(curve.outputs[0] == .number(0.0625))
        // Origami truncates the curve number toward zero before clamping it.
        var truncated = EvalContext(inputs: [.number(0.25), .number(1.9)], outputs: [.number(0)], state: nil, dt: 0, time: 0, valueType: .number)
        try definition("origamiCurve").evaluate(&truncated)
        #expect(truncated.outputs[0] == .number(0.0625))
    }

    @Test func importedHoverWakesForOneLayoutChangeUnderAStillPointer() throws {
        let card = Layer(name: "Card", kind: .view, properties: [.size: .size(.init(width: 80, height: 80))])
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [card]
        var document = Document(screen: screen)
        let view = try #require(document.graph.viewNode(layer: card.id))
        let hover = document.graph.add(PatchNode(kind: "origamiHover", layerID: card.id))
        let place = document.graph.add(PatchNode(kind: "makePoint"))
        document.graph.connect(from: .init(node: place, port: "point"), to: .init(node: view.id, port: "position"))
        let runtime = Runtime(document: document)
        let hovering = PortRef(node: hover, port: "hovering")
        runtime.send(.hover(.init(x: 150, y: 40)))
        runtime.advance(seconds: 0.1)
        #expect(runtime.outputValue(hovering) == .bool(false))
        #expect(!runtime.needsAnotherFrame)

        func move(to x: Double) {
            document.graph.update(place) { $0.inputs["x"] = .number(x) }
            runtime.update(document: document)
            runtime.tick(dt: 1 / 60)
        }
        move(to: 120)
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(hovering) == .bool(true))
        #expect(!runtime.needsAnotherFrame)
        move(to: 0)
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(hovering) == .bool(false))
        #expect(!runtime.needsAnotherFrame)

        document.graph.update(hover) { $0.inputs["enabled"] = .bool(false) }
        move(to: 120)
        #expect(!runtime.needsAnotherFrame)
        #expect(runtime.outputValue(hovering) == .bool(false))
    }

    @Test func importedHoverObservesOverlappingCopiesAndClearsEachRow() throws {
        let size = Value.size(Size2(width: 100, height: 100))
        let card = Layer(name: "Card", kind: .view, properties: [.size: size])
        let cover = Layer(name: "Cover", kind: .view, properties: [.size: size])
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [card, cover]
        var document = Document(screen: screen)
        let view = try #require(document.graph.viewNode(layer: card.id))
        let hover = document.graph.add(PatchNode(kind: "origamiHover", layerID: card.id))
        let top = document.graph.add(PatchNode(kind: "origamiHover", layerID: cover.id))
        let native = document.graph.add(PatchNode(kind: "hover", layerID: card.id))
        let visible = document.graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .bool(true), "value1": .bool(true), "value2": .bool(false), "value3": .bool(true),
        ], valueType: .bool, inputCount: 4))
        let enabled = document.graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .bool(true), "value1": .bool(false), "value2": .bool(true), "value3": .bool(true),
        ], valueType: .bool, inputCount: 4))
        document.graph.connect(from: .init(node: visible, port: "loop"), to: .init(node: view.id, port: "visible"))
        document.graph.connect(from: .init(node: enabled, port: "loop"), to: .init(node: hover, port: "enabled"))
        let runtime = Runtime(document: try Document.decode(from: document.encoded()))
        runtime.advance(seconds: 0.1)
        let point = Point2(x: 23, y: 45)
        let offset = point - Point2(x: runtime.resolved.size.width / 2, y: runtime.resolved.size.height / 2)
        let position = PortRef(node: hover, port: "position")
        let hovering = PortRef(node: hover, port: "hovering")
        runtime.send(.hover(point))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(hovering) == [.bool(true), .bool(false), .bool(false), .bool(true)])
        #expect(runtime.outputValues(position) == [.point(offset), .point(.zero), .point(.zero), .point(offset)])
        #expect(runtime.outputValue(.init(node: top, port: "position")) == .point(offset))
        #expect(runtime.outputValues(.init(node: native, port: "position")).contains(.point(point)))
        document.graph.update(enabled) { $0.inputs["value0"] = .bool(false) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(position) == [.point(.zero), .point(.zero), .point(.zero), .point(offset)])
        runtime.send(.hover(nil))
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(hovering) == Array(repeating: .bool(false), count: 4))
        #expect(runtime.outputValues(position) == Array(repeating: .point(.zero), count: 4))
        #expect(runtime.outputValues(.init(node: native, port: "position")).contains(.point(point)))
    }

    @Test(arguments: ["origamiHover", "origamiGesture"])
    func layerOverrideSurvivesEditsReopenAndDisconnect(kind: String) throws {
        let size = Value.size(Size2(width: 100, height: 100))
        let left = Layer(name: "Left", kind: .view, properties: [.size: size])
        let right = Layer(name: "Right", kind: .view, properties: [.size: size, .position: .point(.init(x: 200, y: 0))])
        var document = Document(screen: Layer(name: "Screen", kind: .screen, children: [left, right]))
        let reader = document.graph.add(PatchNode(kind: kind, layerID: left.id))
        let source = document.graph.add(PatchNode(kind: "value", inputs: ["value": .text(left.id.uuidString)], valueType: .text))
        let input = PortRef(node: reader, port: "layer")
        let output = PortRef(node: reader, port: kind == "origamiHover" ? "hovering" : "down")
        var runtime = Runtime(document: document)
        let here = Point2(x: 230, y: 40)
        func check(_ expected: Bool, at point: Point2) {
            runtime.update(document: document)
            #expect(runtime.settle(within: 0.1))
            if kind == "origamiGesture" {
                runtime.send(.touchDown(point))
                runtime.tick(dt: 1 / 60)
                #expect(runtime.outputValue(output) == .bool(expected))
                runtime.send(.touchUp(point))
                runtime.tick(dt: 1 / 60)
            } else {
                runtime.send(.hover(point))
                #expect(runtime.settle(within: 0.1))
                #expect(runtime.outputValue(output) == .bool(expected))
            }
        }
        check(false, at: here)
        document.graph.update(reader) { $0.inputs["layer"] = .text(right.id.uuidString) }
        check(true, at: here)
        document.graph.connect(from: .init(node: source, port: "value"), to: input)
        check(false, at: here)
        document = try Document.decode(from: document.encoded())
        runtime = Runtime(document: document)
        check(false, at: here)
        document.graph.disconnect(input: input)
        check(true, at: here)
        let outside = Point2(x: 150, y: 200)
        check(false, at: outside)
        document.graph.update(reader) { $0.inputs["layer"] = .text("") }
        check(true, at: outside)
        document = try Document.decode(from: document.encoded())
        runtime = Runtime(document: document)
        check(true, at: outside)
        document.graph.update(reader) { $0.inputs["layer"] = nil }
        check(false, at: outside)
        check(true, at: Point2(x: 30, y: 40))
    }

    @Test func cabledHoverTracksEachCopyUnderAStationaryPointer() throws {
        let size = Value.size(Size2(width: 100, height: 100))
        let card = Layer(name: "Card", kind: .view, properties: [.size: size])
        let cover = Layer(name: "Cover", kind: .view, properties: [.size: size])
        var document = Document(screen: Layer(name: "Screen", kind: .screen, children: [card, cover]))
        let view = try #require(document.graph.viewNode(layer: card.id))
        let visible = document.graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .bool(true), "value1": .bool(false), "value2": .bool(true),
        ], valueType: .bool, inputCount: 3))
        let enable = document.graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .bool(true), "value1": .bool(true), "value2": .bool(false),
        ], valueType: .bool, inputCount: 3))
        let target = document.graph.add(PatchNode(kind: "value", inputs: ["value": .text(card.id.uuidString)], valueType: .text))
        let reader = document.graph.add(PatchNode(kind: "origamiHover"))
        let native = document.graph.add(PatchNode(kind: "hover", layerID: cover.id))
        document.graph.connect(from: .init(node: visible, port: "loop"), to: .init(node: view.id, port: "visible"))
        document.graph.connect(from: .init(node: enable, port: "loop"), to: .init(node: reader, port: "enabled"))
        document.graph.connect(from: .init(node: target, port: "value"), to: .init(node: reader, port: "layer"))
        let runtime = Runtime(document: try Document.decode(from: document.encoded()))
        let hovering = PortRef(node: reader, port: "hovering")
        let point = Point2(x: 23, y: 45)
        #expect(runtime.settle(within: 0.1))
        runtime.send(.hover(point))
        #expect(runtime.settle(within: 0.1))
        #expect(runtime.outputValues(hovering) == [.bool(true), .bool(false), .bool(false)])
        #expect(runtime.outputValue(.init(node: native, port: "position")) == .point(point))
        document.graph.update(visible) { $0.inputs["value1"] = .bool(true) }
        document.graph.update(enable) { $0.inputs["value2"] = .bool(true) }
        runtime.update(document: document)
        #expect(runtime.settle(within: 0.1))
        #expect(runtime.outputValues(hovering) == [.bool(true), .bool(true), .bool(true)])
        document.graph.update(target) { $0.inputs["value"] = .text(cover.id.uuidString) }
        runtime.update(document: document)
        #expect(runtime.settle(within: 0.1))
        #expect(runtime.outputValues(hovering) == [.bool(true)])
        runtime.send(.hover(nil))
        #expect(runtime.settle(within: 0.1))
        #expect(runtime.outputValues(.init(node: reader, port: "position")) == [.point(.zero)])
    }

    @Test func pointerAndTouchReachTheGraph() {
        let mouse = PatchNode(kind: "origamiMouse")
        let touch = PatchNode(kind: "origamiSingleTouch")
        let runtime = Runtime(document: Document(graph: Graph(nodes: [mouse, touch])))
        let center = Point2(x: runtime.resolved.size.width / 2, y: runtime.resolved.size.height / 2)
        let point = Point2(x: 23, y: 45)
        let moved = Point2(x: 40, y: 20)
        runtime.send(.hover(point))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: mouse.id, port: "position")) == .point(point - center))
        #expect(runtime.outputValue(.init(node: touch.id, port: "location")) == .point(Point2.zero))
        runtime.send(.hover(nil))
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: touch.id, port: "location")) == .point(point - center))
        #expect(runtime.outputValue(.init(node: touch.id, port: "down")) == .bool(true))
        #expect(runtime.outputValue(.init(node: mouse.id, port: "position")) == .point(point - center))
        runtime.send(.touchMoved(moved))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: touch.id, port: "location")) == .point(moved - center))
        runtime.send(.touchUp(moved))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: touch.id, port: "location")) == .point(.zero))
        #expect(runtime.outputValue(.init(node: touch.id, port: "down")) == .bool(false))
        #expect(runtime.outputValue(.init(node: mouse.id, port: "position")) == .point(Point2.zero))
        runtime.restart()
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: touch.id, port: "location")) == .point(.zero))
    }

    @Test func mouseButtonsAndScrollReachOnlyTheMousePatchAndLetGo() throws {
        let mouse = PatchNode(kind: "origamiMouse")
        let runtime = Runtime(document: try Document.decode(from: Document(graph: Graph(nodes: [mouse])).encoded()))
        #expect(runtime.usesMouse && !Runtime(document: Document()).usesMouse)
        let center = Point2(x: runtime.resolved.size.width / 2, y: runtime.resolved.size.height / 2)
        func value(_ port: String) -> Value? { runtime.outputValue(.init(node: mouse.id, port: port)) }
        func buttons() -> [Value?] { [value("left"), value("right"), value("middle")] }
        let none: [Value?] = [.bool(false), .bool(false), .bool(false)]
        func tick() { runtime.tick(dt: 1 / 60) }
        tick()
        #expect(buttons() == none && value("scrollVelocity") == .point(.zero))

        // A finger presses no button, though Position follows it.
        let finger = Point2(x: 10, y: 20)
        runtime.send(.touchDown(finger))
        tick()
        #expect(buttons() == none && value("position") == .point(finger - center))
        runtime.send(.touchUp(finger))
        tick()

        // The right button held touches nothing, and Position follows it.
        let press = Point2(x: 60, y: 90)
        let drag = Point2(x: 75, y: 120)
        runtime.send(.mouseButtons(.right, press))
        tick()
        #expect(buttons() == [.bool(false), .bool(true), .bool(false)] && value("position") == .point(press - center))
        runtime.send(.mouseButtons(.right, drag))
        tick()
        #expect(value("position") == .point(drag - center))
        // One button at a time: Left over Right, Right over Middle.
        runtime.send(.touchDown(drag))
        runtime.send(.mouseButtons([.left, .right], drag))
        tick()
        #expect(buttons() == [.bool(true), .bool(false), .bool(false)])
        runtime.send(.touchUp(drag))
        runtime.send(.mouseButtons([.right, .middle], drag))
        tick()
        #expect(buttons() == [.bool(false), .bool(true), .bool(false)])
        runtime.send(.mouseButtons(.middle, drag))
        tick()
        #expect(buttons() == [.bool(false), .bool(false), .bool(true)])
        // Released, Position goes back to the resting pointer: none here.
        runtime.send(.mouseButtons([], drag))
        tick()
        #expect(buttons() == none && value("position") == .point(.zero))

        // A click within one frame is still seen, for one frame.
        runtime.send(.mouseButtons(.right, press))
        runtime.send(.mouseButtons([], press))
        tick()
        #expect(value("right") == .bool(true))
        tick()
        #expect(value("right") == .bool(false))

        // The last scroll of a frame, not their sum, and zero in the frame after, which it asks for.
        runtime.send(.scrollWheel(dx: 3, dy: -4))
        runtime.send(.scrollWheel(dx: -1.5, dy: 12))
        tick()
        #expect(value("scrollVelocity") == .point(Point2(x: -1.5, y: 12)) && runtime.needsAnotherFrame)
        tick()
        #expect(value("scrollVelocity") == .point(.zero) && !runtime.needsAnotherFrame)

        // Starting over lets go of a held button.
        runtime.send(.mouseButtons(.middle, press))
        tick()
        #expect(value("middle") == .bool(true))
        runtime.restart()
        tick()
        #expect(buttons() == none && value("position") == .point(.zero))
    }

    private func pickerRows(_ picker: PatchDefinition, option: [Value], values: [[Value]], type: PortType = .number) throws -> [Value] {
        let evaluate = try #require(picker.evaluateLoop)
        var context = LoopContext(inputs: [option] + values, outputs: [], state: nil, dt: 0, time: 0, valueType: type)
        evaluate(&context)
        return context.outputs.map { $0[0] }
    }

    @Test func optionPickerKeepsOnlyTheSelectedLoopAndClampsItsOption() throws {
        let picker = try definition("origamiOptionPicker")
        let values: [[Value]] = [[.number(10), .number(11), .number(12)], [.number(20)]]
        // A scalar option returns exactly the selected input's rows.
        #expect(try pickerRows(picker, option: [.number(1)], values: values) == [.number(20)])
        #expect(try pickerRows(picker, option: [.number(0)], values: values) == [.number(10), .number(11), .number(12)])
        // An empty option reads as zero and returns the first input.
        #expect(try pickerRows(picker, option: [], values: values) == [.number(10), .number(11), .number(12)])
        // Out-of-range options clamp to the nearest input, and selection truncates toward zero.
        #expect(try pickerRows(picker, option: [.number(8)], values: values) == [.number(20)])
        #expect(try pickerRows(picker, option: [.number(-2)], values: values) == [.number(10), .number(11), .number(12)])
        #expect(try pickerRows(picker, option: [.number(1.9)], values: values) == [.number(20)])
        #expect(try pickerRows(picker, option: [.number(0.999999)], values: values) == [.number(20)])
        #expect(try pickerRows(picker, option: [.number(0.999), .number(0.999999)], values: values) == [.number(10), .number(20)])
        // A scalar option selecting an empty loop writes no rows.
        #expect(try pickerRows(picker, option: [.number(1)], values: [[.number(10)], []]) == [])
    }

    @Test func optionPickerMapsOptionLoopsByRowModuloEachSelectedInput() throws {
        let picker = try definition("origamiOptionPicker")
        let values: [[Value]] = [[.number(10), .number(11)], [.number(20), .number(21), .number(22)]]
        let options: [Value] = [.number(0), .number(1), .number(0), .number(1)]
        #expect(try pickerRows(picker, option: options, values: values) == [.number(10), .number(21), .number(10), .number(20)])
        #expect(try pickerRows(picker, option: [.number(2), .number(-1)], values: values) == [.number(20), .number(11)])
        // An empty selected input in a multi-row option uses the typed default.
        #expect(try pickerRows(picker, option: [.number(0), .number(1)], values: [[], [.number(5)]]) == [.number(0), .number(5)])
        #expect(try pickerRows(picker, option: [.number(0), .number(1)], values: [[], [.text("a")]], type: .text) == [.text(""), .text("a")])
    }

    @Test func optionPickerSupportsDynamicInputsAndLiteralsInTheRuntime() throws {
        let ports = PatchRegistry.standard.ports(for: PatchNode(kind: "origamiOptionPicker", valueType: .text, inputCount: 3))
        #expect(ports.inputs.map(\.id) == ["option", "value0", "value1", "value2"])
        #expect(ports.inputs.dropFirst().map(\.defaultValue) == [.text(""), .text(""), .text("")])

        var graph = Graph()
        let loop = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(3)]))
        let picker = graph.add(PatchNode(kind: "origamiOptionPicker", inputs: [
            "value0": .number(10), "value1": .number(20), "value2": .number(30),
        ], valueType: .number, inputCount: 3))
        graph.connect(from: .init(node: loop, port: "index"), to: .init(node: picker, port: "option"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(.init(node: picker, port: "value")) == [.number(10), .number(20), .number(30)])
        var edited = runtime.document
        edited.graph.update(loop) { $0.inputs["count"] = .number(1) }
        runtime.update(document: edited)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(.init(node: picker, port: "value")) == [.number(10)])
    }

    @Test func repeatingPulseUsesOrigamiToleranceAndRetainsLastPulseWhileOff() throws {
        let pulse = try definition("origamiRepeatingPulse")
        var state: (any Sendable)?
        func step(_ time: Double, interval: Double) -> Bool {
            var context = EvalContext(inputs: [.number(interval)], outputs: [.pulse(false)], state: state, dt: 1 / 60, time: time, valueType: .number)
            pulse.evaluate(&context)
            state = context.state
            return context.outputs[0].pulseValue
        }
        #expect(step(0.5, interval: 1))
        #expect(!step(1.5 - 2e-5, interval: 1))
        #expect(step(1.5 - 5e-6, interval: 1))
        // Turning it off keeps the previous pulse time instead of starting over.
        #expect(!step(1.6, interval: 0))
        #expect(!step(2.0, interval: 1))
        #expect(step(2.5, interval: 1))
    }

    @Test func origamiPulseEmitsOnFirstTrueAndTracksEdges() throws {
        let pulse = try definition("origamiPulse")
        var state: (any Sendable)?
        func step(_ value: Bool) -> [Value] {
            var context = EvalContext(inputs: [.bool(value)], outputs: [.pulse(false), .pulse(false)], state: state, dt: 1 / 60, time: 0, valueType: .bool)
            pulse.evaluate(&context)
            state = context.state
            return context.outputs
        }
        let quiet: [Value] = [.pulse(false), .pulse(false)]
        // Origami starts each row's previous value at false, so a first true is a rising edge.
        #expect(step(true) == [.pulse(true), .pulse(false)])
        #expect(step(true) == quiet)
        #expect(step(false) == [.pulse(false), .pulse(true)])
        #expect(step(false) == quiet)
        #expect(step(true) == [.pulse(true), .pulse(false)])

        var offState: (any Sendable)?
        func stepFromOff(_ value: Bool) -> [Value] {
            var context = EvalContext(inputs: [.bool(value)], outputs: [.pulse(false), .pulse(false)], state: offState, dt: 1 / 60, time: 0, valueType: .bool)
            pulse.evaluate(&context)
            offState = context.state
            return context.outputs
        }
        #expect(stepFromOff(false) == quiet)
        #expect(stepFromOff(true) == [.pulse(true), .pulse(false)])
    }

    @Test func origamiPulseStartsEachLoopRowFromOff() throws {
        var graph = Graph()
        let values = graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .bool(true), "value1": .bool(false), "value2": .bool(true),
        ], valueType: .bool, inputCount: 3))
        let pulse = graph.add(PatchNode(kind: "origamiPulse"))
        graph.connect(from: .init(node: values, port: "loop"), to: .init(node: pulse, port: "value"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(.init(node: pulse, port: "turnedOn")) == [.pulse(true), .pulse(false), .pulse(true)])
        #expect(runtime.outputValues(.init(node: pulse, port: "turnedOff")) == [.pulse(false), .pulse(false), .pulse(false)])
        // Tango clears the one-frame pulses without evaluating the patch again.
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(.init(node: pulse, port: "turnedOn")) == [.pulse(false), .pulse(false), .pulse(false)])
        // Each row keeps its own previous value.
        var edited = runtime.document
        edited.graph.update(values) { $0.inputs["value1"] = .bool(true) }
        runtime.update(document: edited)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(.init(node: pulse, port: "turnedOn")) == [.pulse(false), .pulse(true), .pulse(false)])
        edited = runtime.document
        edited.graph.update(values) { $0.inputs["value0"] = .bool(false) }
        runtime.update(document: edited)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(.init(node: pulse, port: "turnedOff")) == [.pulse(true), .pulse(false), .pulse(false)])
    }

    @Test func randomHoldsUntilPulsedAndChangeSkipsInitialValue() throws {
        let random = try definition("origamiRandom")
        var context = EvalContext(inputs: [.pulse(false), .number(7), .number(7)], outputs: [.number(2)], state: nil, dt: 0, time: 0, valueType: .number)
        random.evaluate(&context)
        #expect(context.outputs[0] == .number(2))
        context = EvalContext(inputs: [.pulse(true), .number(7), .number(7)], outputs: context.outputs, state: nil, dt: 0, time: 0, valueType: .number)
        random.evaluate(&context)
        #expect(context.outputs[0] == .number(7))
        let change = try definition("origamiPulseOnChange")
        var first = EvalContext(inputs: [.number(3)], outputs: [.pulse(false)], state: nil, dt: 0, time: 0, valueType: .number)
        change.evaluate(&first)
        #expect(first.outputs[0] == .pulse(false))
        var next = EvalContext(inputs: [.number(4)], outputs: [.pulse(false)], state: first.state, dt: 0, time: 0, valueType: .number)
        change.evaluate(&next)
        #expect(next.outputs[0] == .pulse(true))
    }
}
