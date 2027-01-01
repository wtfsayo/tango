import CoreImage
import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperRender

@Suite struct DiamondColorEffectsTests {
    private static let context = CIContext(options: [.workingColorSpace: NSNull()])

    private func effect(_ name: String, _ r: Double, _ g: Double, _ b: Double, _ a: Double) -> LayerEffect {
        LayerEffect(filter: name, input: "", amount: 0, parameters: [
            "inputColor": .object(["X": .number(r), "Y": .number(g), "Z": .number(b), "W": .number(a)]),
        ])
    }

    // Render a strip of premultiplied pixels without a display color conversion.
    private func check(_ effects: [LayerEffect], _ source: [Float], _ expected: [Float]) {
        let input = CIImage(bitmapData: source.withUnsafeBytes { Data($0) }, bytesPerRow: source.count * 4,
                            size: CGSize(width: source.count / 4, height: 1), format: .RGBAf, colorSpace: nil)
        let result = LayerEffectsHost.apply(effects, to: input, pixelsPerPoint: 2)
        #expect(result.extent == input.extent)
        var pixels = [Float](repeating: 0, count: source.count)
        Self.context.render(result, toBitmap: &pixels, rowBytes: source.count * 4, bounds: input.extent,
                            format: .RGBAf, colorSpace: nil)
        for i in expected.indices {
            #expect(abs(pixels[i] - expected[i]) < 0.002, "Channel \(i) of \(pixels), expected \(expected)")
        }
    }

    @Test func multiplyScalesStraightColorAndCoverage() {
        check([effect("DiamondMultiplyColor", 0.5, 0.25, 1, 0.5)],
              [0.5, 0.25, 0.125, 0.5, 0, 0, 0, 0],
              [0.125, 0.03125, 0.0625, 0.25, 0, 0, 0, 0])
        check([effect("DiamondMultiplyColor", 1, 1, 1, 0)], [1, 1, 1, 1], [0, 0, 0, 0])
    }

    @Test func addAndSubtractWeightTintWithoutPaintingClearPixels() {
        let edge: [Float] = [0.25, 0.25, 0.25, 0.5, 0, 0, 0, 0]
        check([effect("DiamondColorAdd", 0.5, 0, 1, 0.5)], edge, [0.375, 0.25, 0.5, 0.5, 0, 0, 0, 0])
        check([effect("DiamondColorSubtract", 0, 1, 0.5, 0.5)], edge, [0.25, 0, 0.125, 0.5, 0, 0, 0, 0])
        check([effect("DiamondColorSubtract", 1, 0, 0, 1)], [1, 1, 1, 1], [0, 1, 1, 1])
    }

    @Test func luminanceMakesAWhiteMaskWithinSourceCoverage() {
        let mask = LayerEffect(filter: "DiamondLuminanceToAlpha", input: "", amount: 0)
        check([mask], [0, 0, 0, 1, 1, 1, 1, 1, 0.5, 0.5, 0.5, 0.5, 0, 0, 0, 0],
              [0, 0, 0, 0, 1, 1, 1, 1, 0.5, 0.5, 0.5, 0.5, 0, 0, 0, 0])
        let green = effect("DiamondMultiplyColor", 0, 1, 0, 1)
        check([green, mask], [1, 1, 1, 1], [0.7152, 0.7152, 0.7152, 0.7152])
        check([mask, green], [1, 1, 1, 1], [0, 1, 0, 1])
    }

    @Test func defaultsAndMalformedColorsDoNotChangeThePicture() {
        let source: [Float] = [0.25, 0.375, 0.5, 0.5]
        check([effect("DiamondMultiplyColor", 1, 1, 1, 1), effect("DiamondColorAdd", 0, 0, 0, 0),
               effect("DiamondColorSubtract", 0, 0, 0, 0)], source, source)
        check([LayerEffect(filter: "DiamondMultiplyColor", input: "", amount: 0),
               LayerEffect(filter: "DiamondColorAdd", input: "", amount: 0, parameters: [
                   "inputColor": .object(["X": .number(1), "Y": .text("green"), "W": .number(1)]),
               ]), effect("DiamondColorSubtract", 1, .infinity, 1, 1),
               effect("DiamondMultiplyColor", 0, 1, 1, .nan)], source, source)
    }
}
