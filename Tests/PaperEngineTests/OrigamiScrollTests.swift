import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiScrollTests {
    @Test func dragRetainsMovementAndUsesDynamicBounds() throws {
        let definition = try #require(StandardPatches.origamiScroll.first { $0.kind == "origamiDragPosition" })
        let settings: Value = .object(["Clip": .number(1), "Min X": .number(-10), "Min Y": .number(0),
                                       "Max X": .number(10), "Max Y": .number(0)])
        var context = EvalContext(inputs: [.bool(true), .point(.zero), .pulse(false), settings, .bool(true),
                                           .point(.zero), .point(.zero)],
                                  outputs: [.point(.zero), .bool(false)], state: nil, dt: 1.0 / 60, time: 0, valueType: .number)
        definition.evaluate(&context)
        var next = EvalContext(inputs: [.bool(true), .point(.zero), .pulse(false), settings, .bool(true),
                                        .point(.init(x: 30, y: 4)), .point(.zero)],
                               outputs: context.outputs, state: context.state, dt: 1.0 / 60, time: 0, valueType: .number)
        definition.evaluate(&next)
        #expect(next.outputs[0] == .point(.init(x: 10, y: 0)))
        var reset = EvalContext(inputs: [.bool(true), .point(.init(x: 4, y: 0)), .pulse(true), settings, .bool(false),
                                         .point(.zero), .point(.zero)],
                                outputs: next.outputs, state: next.state, dt: 1.0 / 60, time: 0, valueType: .number)
        definition.evaluate(&reset)
        #expect(reset.outputs[0] == .point(.init(x: 4, y: 0)))
    }

    @Test func scrollawayReversesWithinBounds() throws {
        let definition = try #require(StandardPatches.origamiScroll.first { $0.kind == "origamiScrollaway" })
        var state: (any Sendable)?
        func progress(_ position: Double) -> Double {
            var ctx = EvalContext(inputs: [.number(position), .number(50), .number(0), .number(500)],
                                  outputs: [.number(0)], state: state, dt: 1.0 / 60, time: 0, valueType: .number)
            definition.evaluate(&ctx)
            state = ctx.state
            return ctx.outputs[0].numberValue
        }
        #expect(progress(0) == 1)
        #expect(progress(100) == 0)
        #expect(abs(progress(80) - 0.2) < 1e-9)
        #expect(progress(600) == 0)
    }
}
