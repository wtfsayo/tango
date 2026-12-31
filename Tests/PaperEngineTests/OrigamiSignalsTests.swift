import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiSignalsTests {
    private func definition(_ kind: String) throws -> PatchDefinition {
        try #require(StandardPatches.origamiSignals.first { $0.kind == kind })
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
    }

    @Test func pointerAndTouchReachTheGraph() {
        let mouse = PatchNode(kind: "origamiMouse")
        let touch = PatchNode(kind: "origamiSingleTouch")
        let runtime = Runtime(document: Document(graph: Graph(nodes: [mouse, touch])))
        let point = Point2(x: 23, y: 45)
        runtime.send(.hover(point))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: mouse.id, port: "position")) == .point(point))
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: touch.id, port: "location")) == .point(point))
        #expect(runtime.outputValue(.init(node: touch.id, port: "down")) == .bool(true))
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
