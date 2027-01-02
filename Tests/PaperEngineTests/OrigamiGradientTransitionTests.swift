import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiGradientTransitionTests {
    private func blend(_ start: LayerGradient, _ end: LayerGradient, _ progress: Double) throws -> LayerGradient {
        let definition = try #require(PatchRegistry.standard.definition(LayerGradient.transitionKind))
        var context = EvalContext(inputs: [.number(progress), start.value, end.value, .text("sRGB")],
                                  outputs: [.object([:]), .color(.clear)], state: nil, dt: 0, time: 0, valueType: .json)
        definition.evaluate(&context)
        let result = try #require(LayerGradient(context.outputs[0]))
        #expect(context.outputs[1] == .color(result.firstColor))
        return result
    }

    @Test func endpointsBypassClampingButOvershootExtrapolatesClampedStopsAndGeometry() throws {
        let extended = ColorValue(red: 2, green: -1, blue: 0.5, alpha: -1)
        let a = LayerGradient(shape: .radial, stops: [.init(position: -1, color: extended), .init(position: 1, color: .white)],
                              start: .zero, end: .init(x: 1, y: 1), ratio: 0.5)
        let b = LayerGradient(shape: .radial, stops: [.init(position: 1, color: .white), .init(position: 0, color: extended)],
                              start: .init(x: 1, y: 0.5), end: .zero, ratio: 2)
        #expect(try blend(a, b, Double.ulpOfOne / 2) == a)
        #expect(try blend(a, b, 1 + Double.ulpOfOne) == b)
        let result = try blend(a, b, 1.5)
        #expect(result.shape == .radial && result.ratio == 2.75)
        #expect(result.start == .init(x: 1.5, y: 0.75) && result.end == .init(x: -0.5, y: -0.5))
        #expect(result.stops == [.init(position: 2, color: .init(red: 1, green: 1.5, blue: 1.25, alpha: 1.5)),
                                 .init(position: -0.5, color: .init(red: 1, green: -0.5, blue: 0.25, alpha: -0.5))])
    }

    @Test func mismatchesSwitchAtHalfAndEmptyInputsYieldToNonemptyOnes() throws {
        let a = LayerGradient.origamiFill(type: 0, start: .zero, end: .init(x: 1, y: 0), startColor: .white, endColor: .black)
        var radial = a
        radial.shape = .radial
        radial.stops[1].color = .init(red: -1, green: 2, blue: 1)
        var clipped = radial
        clipped.stops[1].color = .init(red: 0, green: 1, blue: 1)
        #expect(try blend(a, radial, 0.5.nextDown) == a)
        #expect(try blend(a, radial, 0.5) == clipped)
        var three = a
        three.stops.append(.init(position: 2, color: .clear))
        #expect(try blend(a, three, 0.5.nextDown) == a)
        #expect(try blend(a, three, 0.5) == three)
        var empty = a
        empty.stops = []
        #expect(try blend(empty, radial, 0.25) == clipped)
        #expect(try blend(radial, empty, 0.75) == clipped)
        #expect(try blend(empty, radial, 0) == empty)
    }
}
