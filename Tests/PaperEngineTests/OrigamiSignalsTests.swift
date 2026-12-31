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
        func step(_ time: Double, down: Bool) -> Value {
            var context = EvalContext(inputs: [.bool(down), .number(0.25)], outputs: [.bool(false)],
                                      state: state, dt: 1 / 60, time: time, valueType: .number)
            hold.evaluate(&context)
            state = context.state
            return context.outputs[0]
        }
        #expect(step(0, down: true) == .bool(false))
        #expect(step(0.2, down: false) == .bool(false))
        #expect(step(0.5, down: true) == .bool(false))
        #expect(step(0.75, down: true) == .bool(true))
        #expect(step(0.8, down: false) == .bool(false))
    }

    @Test func sampleTracksUntilReleaseAndResetsWhileIdle() throws {
        let sample = try definition("origamiSample")
        var context = EvalContext(inputs: [.number(3), .bool(true), .pulse(false)], outputs: [.number(0)], state: nil, dt: 1 / 60, time: 0, valueType: .number)
        func step(_ value: Double, held: Bool, reset: Bool = false) -> Value {
            context = EvalContext(inputs: [.number(value), .bool(held), .pulse(reset)], outputs: context.outputs, state: nil, dt: 1 / 60, time: 0, valueType: .number)
            sample.evaluate(&context)
            return context.outputs[0]
        }
        #expect(step(3, held: true) == .number(3))
        #expect(step(7, held: true, reset: true) == .number(7))
        #expect(step(9, held: false) == .number(7))
        #expect(step(9, held: false, reset: true) == .number(0))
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
        #expect(runtime.outputValue(.init(node: touch.id, port: "location")) == .point(moved - center))
        #expect(runtime.outputValue(.init(node: touch.id, port: "down")) == .bool(false))
        #expect(runtime.outputValue(.init(node: mouse.id, port: "position")) == .point(Point2.zero))
        runtime.restart()
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: touch.id, port: "location")) == .point(.zero))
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
