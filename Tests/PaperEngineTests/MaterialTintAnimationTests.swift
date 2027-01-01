import Testing
import PaperModel
@testable import PaperEngine

@Suite struct MaterialTintAnimationTests {
    @Test func fadeIsImmediateAndRetargetingTheTintDoesNotRestartTheRadius() throws {
        let patch = try #require(StandardPatches.origamiPresentation.first { $0.kind == "materialTint" })
        var state: (any Sendable)?
        func frame(_ time: Double, material: Double, appearance: Double = 1, fade: Double = 1) -> EvalContext {
            var context = EvalContext(
                inputs: [.number(appearance), .number(fade), .number(material), .bool(false), .bool(true)],
                outputs: [.color(.clear), .number(0), .number(1), .color(.clear), .number(1)], state: state, dt: 1.0 / 60, time: time, valueType: .number
            )
            patch.evaluate(&context)
            state = context.state
            return context
        }

        let first = frame(0, material: 2)
        #expect(!first.wantsNextFrame)
        let change = frame(1, material: 3)
        #expect(change.outputs == first.outputs)
        #expect(change.wantsNextFrame)

        // Halfway through normalized Exponential Out, (1 − 2⁻⁵) / (1 − 2⁻¹⁰) = 32/33.
        let halfway = frame(1.25, material: 3, fade: 0.5)
        let tint = halfway.outputs[0].colorValue
        let interpolatedByte = 237.0 + 13.0 * 32 / 33
        #expect(abs(tint.red * 255 - interpolatedByte) < 1e-9)
        #expect(abs(tint.alpha - (0.80 + 0.13 * 32 / 33) * 0.5) < 1e-9)
        #expect(abs(halfway.outputs[1].numberValue - (50.0 - 30.0 * 32 / 33) * 0.5) < 1e-9)

        let saturation = 1.4 + 0.1 * 32 / 33
        #expect(abs(halfway.outputs[2].numberValue - (1 + saturation) / 2) < 1e-9)
        let dark = frame(1.375, material: 3, appearance: 2)
        #expect(dark.outputs[0].colorValue.red == tint.red)
        #expect(dark.outputs[0].colorValue.alpha == tint.alpha * 2)
        #expect(abs(dark.outputs[2].numberValue - saturation) < 1e-9)
        let radiusSettled = frame(1.5, material: 3, appearance: 2)
        #expect(radiusSettled.outputs[1] == .number(20))
        #expect(radiusSettled.wantsNextFrame)
        let settled = frame(1.875, material: 3, appearance: 2)
        #expect(settled.outputs[0].colorValue.red == 21.0 / 255)
        #expect(settled.outputs[0].colorValue.alpha == 0.85)
        #expect(settled.outputs[2] == .number(1.7))
        #expect(!settled.wantsNextFrame)
    }
}
