import Testing
import PaperModel
@testable import PaperEngine

@Suite struct MaterialTintTests {
    private static let absent = -10000.0

    private func evaluate(appearance: Double, fade: Double, material: Double, dark: Bool = false, frosted: Bool = true) throws -> [Value] {
        let definition = try #require(StandardPatches.origamiPresentation.first { $0.kind == "materialTint" })
        let ports = PatchRegistry.standard.ports(for: PatchNode(kind: "materialTint"))
        var context = EvalContext(
            inputs: [.number(appearance), .number(fade), .number(material), .bool(dark), .bool(frosted)],
            outputs: ports.outputs.map(\.defaultValue), state: nil, dt: 0, time: 0, valueType: .number
        )
        definition.evaluate(&context)
        return context.outputs
    }

    private func expectColor(_ value: Value, gray: Double, alpha: Double) {
        let color = value.colorValue
        #expect(abs(color.red - gray) < 1e-9 && abs(color.green - gray) < 1e-9 && abs(color.blue - gray) < 1e-9)
        #expect(abs(color.alpha - alpha) < 1e-9)
    }

    private func expectNumber(_ value: Value, _ expected: Double) {
        #expect(abs(value.numberValue - expected) < 1e-9)
    }

    @Test func patchesWithoutAMaterialInputKeepTheirWhiteOrBlackTint() throws {
        let light = try evaluate(appearance: 0, fade: 0.5, material: Self.absent)
        expectColor(light[0], gray: 1, alpha: 0.5)
        expectNumber(light[1], 25)
        let dark = try evaluate(appearance: 2, fade: 0.25, material: Self.absent)
        expectColor(dark[0], gray: 0, alpha: 0.25)
        expectNumber(dark[1], 12.5)
        let clamped = try evaluate(appearance: 1, fade: 2, material: Self.absent)
        expectColor(clamped[0], gray: 1, alpha: 1)
        expectNumber(clamped[1], 80)
    }

    @Test func tintAndBlurUseOrigamiMaterialTables() throws {
        let regularLight = try evaluate(appearance: 1, fade: 0.5, material: 2)
        expectColor(regularLight[0], gray: 237 / 255, alpha: 0.4)
        expectNumber(regularLight[1], 25)

        let regularDark = try evaluate(appearance: 2, fade: 0.5, material: 2)
        expectColor(regularDark[0], gray: 24 / 255, alpha: 0.35)
        expectNumber(regularDark[1], 25)

        let ultraThinLight = try evaluate(appearance: 0, fade: 1, material: 0)
        expectColor(ultraThinLight[0], gray: 227 / 255, alpha: 0.42)
        expectNumber(ultraThinLight[1], 30)

        let thinDefault = try evaluate(appearance: 0, fade: 0.25, material: 1)
        expectColor(thinDefault[0], gray: 227 / 255, alpha: 0.1625)
        expectNumber(thinDefault[1], 12.5)

        let thickDark = try evaluate(appearance: 2, fade: 1, material: 3)
        expectColor(thickDark[0], gray: 21 / 255, alpha: 0.85)
        expectNumber(thickDark[1], 20)

        let ultraThickLight = try evaluate(appearance: 1, fade: 1, material: 4)
        expectColor(ultraThickLight[0], gray: 249 / 255, alpha: 0.94)
        expectNumber(ultraThickLight[1], 50)

        let ultraThickDark = try evaluate(appearance: 2, fade: 1, material: 4)
        expectColor(ultraThickDark[0], gray: 29 / 255, alpha: 0.94)
        expectNumber(ultraThickDark[1], 20)
    }

    @Test func thinDarkMaterialsKeepSourceChannelsAtPartialFade() throws {
        let ultraThin = try evaluate(appearance: 2, fade: 0.5, material: 0)
        expectColor(ultraThin[0], gray: 42 / 255, alpha: 0.225)
        expectNumber(ultraThin[1], 15)

        let thin = try evaluate(appearance: 2, fade: 0.5, material: 1)
        expectColor(thin[0], gray: 17 / 255, alpha: 0.325)
        expectNumber(thin[1], 25)
    }

    @Test func fadeScalesTintAndBlurAndOptionsClamp() throws {
        let faded = try evaluate(appearance: 1, fade: 2, material: 2)
        expectColor(faded[0], gray: 237 / 255, alpha: 0.8)
        expectNumber(faded[1], 80)

        let negative = try evaluate(appearance: 1, fade: -1, material: 3)
        expectColor(negative[0], gray: 250 / 255, alpha: 0)
        expectNumber(negative[1], 0)

        let thin = try evaluate(appearance: 1, fade: 1, material: -3)
        expectColor(thin[0], gray: 227 / 255, alpha: 0.42)
        expectNumber(thin[1], 30)

        let ultraThick = try evaluate(appearance: 1, fade: 1, material: 9)
        expectColor(ultraThick[0], gray: 249 / 255, alpha: 0.94)
        expectNumber(ultraThick[1], 50)

        let dark = try evaluate(appearance: 5, fade: 1, material: 2)
        expectColor(dark[0], gray: 24 / 255, alpha: 0.70)
        expectNumber(dark[1], 50)

        let defaultLight = try evaluate(appearance: -2, fade: 1, material: 2)
        expectColor(defaultLight[0], gray: 237 / 255, alpha: 0.80)
        expectNumber(defaultLight[1], 50)
    }

    @Test func defaultFollowsDeviceAndFadeExtrapolatesSaturationFromNeutral() throws {
        let automatic = try evaluate(appearance: 0, fade: 0.5, material: 4, dark: true)
        expectColor(automatic[0], gray: 29 / 255, alpha: 0.47)
        expectNumber(automatic[1], 10)
        expectNumber(automatic[2], 1.15)

        let forcedLight = try evaluate(appearance: 1, fade: 0.5, material: 4, dark: true)
        expectColor(forcedLight[0], gray: 249 / 255, alpha: 0.47)
        expectNumber(forcedLight[1], 25)
        expectNumber(forcedLight[2], 1.5)
        expectNumber(try evaluate(appearance: 2, fade: 0, material: 1)[2], 1)
        expectNumber(try evaluate(appearance: 2, fade: -1, material: 1)[2], 0.5)
        expectNumber(try evaluate(appearance: 1, fade: 5, material: 4)[2], 4)
    }

    /// A saved patch has no Frosted Backdrop input; it stays frosted.
    @Test func frostedBackdropIsOnByDefault() throws {
        let ports = PatchRegistry.standard.ports(for: PatchNode(kind: "materialTint"))
        #expect(ports.inputs.map(\.id) == ["appearance", "fade", "material", "dark", "frosted"])
        #expect(ports.input("frosted")?.defaultValue == .bool(true))
        #expect(ports.outputs.map(\.id) == ["color", "blur", "saturation", "tint", "opacity"])
    }

    /// ios.VisualEffect's Color Fill takes the tint before Fade and Fade as its opacity, so
    /// the two composite as the folded Color does.
    @Test func tintAndOpacityAreTheColorFillsFillAndOpacity() throws {
        let dark = try evaluate(appearance: 2, fade: 0.5, material: 2)
        expectColor(dark[3], gray: 24 / 255, alpha: 0.70)
        expectNumber(dark[4], 0.5)
        let light = try evaluate(appearance: 0, fade: 2, material: 4)
        expectColor(light[3], gray: 249 / 255, alpha: 0.94)
        expectNumber(light[4], 1)
        expectNumber(try evaluate(appearance: 1, fade: -1, material: 1)[4], 0)
        // Saved without a material, the white or black tint is opaque.
        let legacy = try evaluate(appearance: 2, fade: 0.25, material: Self.absent)
        expectColor(legacy[3], gray: 0, alpha: 1)
        expectNumber(legacy[4], 0.25)
    }

    /// Without Frosted Backdrop what is behind is left as it is, as the open-source renderer
    /// draws Blur Effect; the tint is unchanged.
    @Test func withoutFrostedBackdropNothingBehindChanges() throws {
        for material in [0.0, 2, 4, Self.absent] {
            let frosted = try evaluate(appearance: 2, fade: 0.5, material: material)
            let plain = try evaluate(appearance: 2, fade: 0.5, material: material, frosted: false)
            #expect(plain[0] == frosted[0] && plain[3] == frosted[3] && plain[4] == frosted[4])
            expectNumber(plain[1], 0)
            expectNumber(plain[2], 1)
        }
    }

    @Test func changingInputsChangesTheTintAndBlur() throws {
        let first = try evaluate(appearance: 1, fade: 1, material: 2)
        expectColor(first[0], gray: 237 / 255, alpha: 0.80)
        expectNumber(first[1], 50)

        let faded = try evaluate(appearance: 1, fade: 0.25, material: 2)
        expectColor(faded[0], gray: 237 / 255, alpha: 0.20)
        expectNumber(faded[1], 12.5)

        let thickDark = try evaluate(appearance: 2, fade: 0.25, material: 4)
        expectColor(thickDark[0], gray: 29 / 255, alpha: 0.235)
        expectNumber(thickDark[1], 5)

        let ultraThin = try evaluate(appearance: 1, fade: 1, material: 0)
        expectColor(ultraThin[0], gray: 227 / 255, alpha: 0.42)
        expectNumber(ultraThin[1], 30)
    }
}
