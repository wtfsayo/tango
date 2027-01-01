import CoreGraphics
import CoreImage
import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperRender

/// Chromatic Aberration, Alpha Threshold and Alpha Smooth Threshold drawn as Core Animation
/// draws them. The expected pixels were read from Core Animation's own filters, rendered by
/// `CARenderer` on this Mac, at the same alphas and offsets.
@Suite struct DiamondChannelEffectsTests {
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// Premultiplied RGBA8 pixels, read in the picture's coordinates: y runs down the view,
    /// as `LayerEffectsHost.draw` makes its picture, which is the image's y.
    private struct Pixels {
        let area: CGRect
        let bytes: [UInt8]

        subscript(x: Int, y: Int) -> [UInt8] {
            let column = x - Int(area.minX), row = Int(area.maxY) - 1 - y
            let start = (row * Int(area.width) + column) * 4
            return Array(bytes[start..<start + 4])
        }
    }

    /// A picture `width` by `height` pixels from premultiplied sRGB RGBA8 pixels.
    private func picture(width: Int, height: Int, _ pixel: (_ x: Int, _ y: Int) -> [UInt8]) -> CIImage {
        var bytes: [UInt8] = []
        for row in 0..<height {
            for x in 0..<width { bytes += pixel(x, height - 1 - row) }
        }
        return CIImage(
            bitmapData: Data(bytes), bytesPerRow: width * 4, size: CGSize(width: width, height: height),
            format: .RGBA8, colorSpace: Self.sRGB
        )
    }

    private func render(_ image: CIImage, in area: CGRect? = nil) -> Pixels {
        let area = area ?? image.extent
        var bytes = [UInt8](repeating: 0, count: Int(area.width) * Int(area.height) * 4)
        Self.context.render(image, toBitmap: &bytes, rowBytes: Int(area.width) * 4, bounds: area, format: .RGBA8, colorSpace: Self.sRGB)
        return Pixels(area: area, bytes: bytes)
    }

    private func apply(_ filter: String, amount: Double = 0, _ parameters: [String: Value], to image: CIImage, pixelsPerPoint: CGFloat = 1) -> CIImage {
        let effect = LayerEffect(filter: filter, input: "", amount: amount, parameters: parameters)
        return LayerEffectsHost.diamondChannels(effect, to: image, pixelsPerPoint: pixelsPerPoint)
    }

    private static func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double) -> Value {
        .object(["X": .number(r), "Y": .number(g), "Z": .number(b), "W": .number(a)])
    }

    private static func vector(_ x: Double, _ y: Double) -> Value { .object(["X": .number(x), "Y": .number(y)]) }

    private func near(_ pixel: [UInt8], _ expected: [UInt8], within tolerance: Int = 2) -> Bool {
        zip(pixel, expected).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }
    }

    // MARK: - Chromatic Aberration

    /// An opaque white, half white or yellow box 16 × 8, in a clear picture 64 × 16.
    private func box(_ rgba: [UInt8]) -> CIImage {
        picture(width: 64, height: 16) { x, y in (24..<40).contains(x) && (4..<12).contains(y) ? rgba : [0, 0, 0, 0] }
    }

    @Test func chromaticAberrationKeepsEachChannelUnpremultipliedUnderTheMeanAlpha() {
        // Core Animation, red (6, 0) and blue (−6, 0): where one copy lies a third is
        // covered, where two lie two thirds, each in its own channel at full strength.
        let parameters = [
            "inputRedOffset": Self.vector(6, 0), "inputGreenOffset": Self.vector(0, 0), "inputBlueOffset": Self.vector(-6, 0),
        ]
        let cases: [([UInt8], [[UInt8]])] = [
            ([255, 255, 255, 255], [[0, 0, 85, 85], [0, 170, 170, 170], [255, 255, 255, 255], [170, 170, 0, 170], [85, 0, 0, 85]]),
            ([128, 128, 128, 128], [[0, 0, 43, 43], [0, 85, 85, 85], [128, 128, 128, 128], [85, 85, 0, 85], [43, 0, 0, 43]]),
            ([255, 255, 0, 255], [[0, 0, 0, 85], [0, 170, 0, 170], [255, 255, 0, 255], [170, 170, 0, 170], [85, 0, 0, 85]]),
        ]
        for (fill, expected) in cases {
            let out = apply(DiamondChannels.chromaticAberration, parameters, to: box(fill))
            #expect(out.extent == CGRect(x: -6, y: 0, width: 76, height: 16))
            let pixels = render(out, in: CGRect(x: 0, y: 0, width: 64, height: 16))
            for (x, pixel) in zip([20, 26, 32, 36, 42], expected) {
                #expect(near(pixels[x, 8], pixel), "x \(x): \(pixels[x, 8]) for \(pixel)")
            }
            #expect(pixels[16, 8] == [0, 0, 0, 0] && pixels[48, 8] == [0, 0, 0, 0])
            #expect(pixels[32, 2] == [0, 0, 0, 0])
        }
    }

    @Test func chromaticAberrationOffsetsArePointsAndPositiveYMovesDownTheView() {
        // Green (0, 1.5) points at 2 pixels a point moves it 3 pixels down the view.
        let out = apply(DiamondChannels.chromaticAberration, ["inputGreenOffset": Self.vector(0, 1.5)],
                        to: box([255, 255, 255, 255]), pixelsPerPoint: 2)
        #expect(out.extent == CGRect(x: 0, y: 0, width: 64, height: 19))
        let pixels = render(out, in: CGRect(x: 0, y: 0, width: 64, height: 19))
        // Rows 4…6 lost green; 7…11 keep it all; 12…14 are green alone.
        for y in 4...6 { #expect(near(pixels[30, y], [170, 0, 170, 170])) }
        for y in 7...11 { #expect(pixels[30, y] == [255, 255, 255, 255]) }
        for y in 12...14 { #expect(near(pixels[30, y], [0, 85, 0, 85])) }
        #expect(pixels[30, 15] == [0, 0, 0, 0] && pixels[30, 3] == [0, 0, 0, 0])
    }

    @Test func chromaticAberrationWithoutOffsetsLeavesTranslucentPixelsAsTheyWere() {
        let image = picture(width: 8, height: 2) { x, _ in
            let alpha = UInt8(x * 36)
            return [alpha, UInt8(Int(alpha) / 2), UInt8(Int(alpha) / 4), alpha]
        }
        let before = render(image)
        let after = render(apply(DiamondChannels.chromaticAberration, [:], to: image))
        for x in 0..<8 { #expect(near(after[x, 0], before[x, 0], within: 1), "x \(x)") }
    }

    @Test func malformedOrUnboundedOffsetsStayFinite() {
        let white = box([255, 255, 255, 255])
        // Not a number, text, or no Y: 0 in that component.
        let still = apply(DiamondChannels.chromaticAberration, [
            "inputRedOffset": .object(["X": .number(.nan), "Y": .text("3")]),
            "inputGreenOffset": .text("(4, 4)"),
            "inputBlueOffset": .object(["X": .number(2)]),
        ], to: white)
        #expect(still.extent == CGRect(x: 0, y: 0, width: 66, height: 16))
        let near0 = render(still, in: CGRect(x: 0, y: 0, width: 64, height: 16))
        #expect(near0[30, 8] == [255, 255, 255, 255])
        #expect(near(near0[24, 8], [170, 170, 0, 170]) && near(near0[40, 8], [0, 0, 85, 85]))
        // An infinite offset takes red off every picture, yet the extent stays finite.
        let gone = apply(DiamondChannels.chromaticAberration, ["inputRedOffset": Self.vector(.infinity, 0)], to: white)
        #expect(!gone.extent.isInfinite && gone.extent.maxX == 4096 + 64)
        let pixels = render(gone, in: CGRect(x: 0, y: 0, width: 64, height: 16))
        #expect(near(pixels[30, 8], [0, 170, 170, 170]))
        #expect(LayerEffectsHost.diamondChannelsReach(LayerEffect(
            filter: DiamondChannels.chromaticAberration, input: "", amount: 0,
            parameters: ["inputRedOffset": Self.vector(-3, 1), "inputBlueOffset": Self.vector(2, .infinity)]
        )) == 4096)
        #expect(LayerEffectsHost.diamondChannelsReach(LayerEffect(
            filter: DiamondChannels.chromaticAberration, input: "", amount: 0,
            parameters: ["inputRedOffset": Self.vector(-3, 1), "inputGreenOffset": Self.vector(0.5, -2.5)]
        )) == 3)
        #expect(LayerEffectsHost.diamondChannelsReach(LayerEffect(filter: DiamondChannels.alphaThreshold, input: "", amount: 0.5)) == 0)
    }

    // MARK: - Alpha Threshold

    /// Orange fading in from clear at x 0 to opaque at x 63.
    private func ramp(height: Int = 3) -> CIImage {
        picture(width: 64, height: height) { x, _ in
            let alpha = UInt8((Double(x) * 255 / 63).rounded())
            return [alpha, UInt8(Int(alpha) / 2), 0, alpha]
        }
    }

    @Test func alphaThresholdPaintsItsColorWhereTheAlphaIsAboveTheAmount() {
        for (amount, below, above) in [(0.25, 14, 18), (0.5, 30, 34), (0.75, 45, 49)] {
            let pixels = render(apply(DiamondChannels.alphaThreshold, amount: amount, ["inputColor": Self.color(0, 0, 1, 1)], to: ramp()))
            for x in 0...below { #expect(pixels[x, 1] == [0, 0, 0, 0], "amount \(amount), x \(x)") }
            for x in above..<64 { #expect(pixels[x, 1] == [0, 0, 255, 255], "amount \(amount), x \(x)") }
            // The step between is antialiased over the alpha's change across a pixel.
            var last = 0
            for x in below...above {
                let pixel = pixels[x, 1]
                #expect(pixel[0] == 0 && pixel[1] == 0 && pixel[2] == pixel[3] && Int(pixel[3]) >= last)
                last = Int(pixel[3])
            }
        }
        // Alphas 125, 130 and 134 of 255 at x 31…33 against 0.505: x 32 lies 0.0048 above it,
        // and the alpha changes by at least 4 / 255 on either side, so it is covered by
        // 0.0048 ÷ (4 / 255) + 0.5 of a pixel.
        let edge = render(apply(DiamondChannels.alphaThreshold, amount: 0.505, ["inputColor": Self.color(0, 0, 1, 1)], to: ramp()))
        #expect(edge[31, 1] == [0, 0, 0, 0] && edge[33, 1] == [0, 0, 255, 255])
        #expect(near(edge[32, 1], [0, 0, 206, 206]), "\(edge[32, 1])")
    }

    @Test func alphaThresholdPaintsOnlyItsColorWithItsAlpha() {
        // Core Animation: (1, 0.5, 0.25) over half the ramp is exactly that color, and a
        // half-clear blue is premultiplied.
        let solid = render(apply(DiamondChannels.alphaThreshold, amount: 0.5, ["inputColor": Self.color(1, 0.5, 0.25, 1)], to: ramp()))
        #expect(solid[40, 1] == [255, 128, 64, 255] && solid[63, 0] == [255, 128, 64, 255])
        let half = render(apply(DiamondChannels.alphaThreshold, amount: 0.5, ["inputColor": Self.color(0, 0, 1, 0.5)], to: ramp()))
        #expect(near(half[40, 1], [0, 0, 128, 128], within: 1) && half[20, 1] == [0, 0, 0, 0])
        // The default color, and the one painted for a missing or malformed color: opaque black.
        for color in [nil, Value.text("blue"), .array([.number(1)])] {
            let pixels = render(apply(DiamondChannels.alphaThreshold, amount: 0.5, color.map { ["inputColor": $0] } ?? [:], to: ramp()))
            #expect(pixels[50, 1] == [0, 0, 0, 255] && pixels[10, 1] == [0, 0, 0, 0])
        }
        // Components are held to 0…1, a missing alpha is 1, and a plain color is read too.
        let held = render(apply(DiamondChannels.alphaThreshold, amount: 0.5, ["inputColor": .object([
            "X": .number(2), "Y": .number(-1), "Z": .number(0.25),
        ])], to: ramp()))
        #expect(held[50, 1] == [255, 0, 64, 255])
        let plain = render(apply(DiamondChannels.alphaThreshold, amount: 0.5, ["inputColor": .color(ColorValue(red: 0, green: 1, blue: 0))], to: ramp()))
        #expect(plain[50, 1] == [0, 255, 0, 255])
    }

    /// Clear at x 0…7, half clear at 8…15 and opaque at 16…23, red.
    private func steps() -> CIImage {
        picture(width: 24, height: 5) { x, _ in x < 8 ? [0, 0, 0, 0] : x < 16 ? [128, 0, 0, 128] : [255, 0, 0, 255] }
    }

    @Test func alphaThresholdIsStrictAndLeavesHardEdgesInPlace() {
        let green = ["inputColor": Self.color(0, 1, 0, 1)]
        // Amount 0 paints every alpha above 0 but never a clear pixel; amount 1 paints none.
        let zero = render(apply(DiamondChannels.alphaThreshold, amount: 0, green, to: steps()))
        for x in 0..<8 { #expect(zero[x, 2] == [0, 0, 0, 0]) }
        for x in 8..<24 { #expect(zero[x, 2] == [0, 255, 0, 255]) }
        let one = render(apply(DiamondChannels.alphaThreshold, amount: 1, green, to: steps()))
        for x in 0..<24 { #expect(one[x, 2] == [0, 0, 0, 0]) }
        // Half clear (128 of 255) is above a half. Hard edges are not softened or moved:
        // every pixel is painted or left clear whole, the picture's edges included.
        let half = render(apply(DiamondChannels.alphaThreshold, amount: 0.5, green, to: steps()))
        for y in 0..<5 {
            for x in 0..<8 { #expect(half[x, y] == [0, 0, 0, 0]) }
            for x in 8..<24 { #expect(half[x, y] == [0, 255, 0, 255]) }
        }
        // Below every alpha, clear pixels are painted too.
        let below = render(apply(DiamondChannels.alphaThreshold, amount: -1, green, to: steps()))
        for x in 0..<24 { #expect(below[x, 2] == [0, 255, 0, 255]) }
        // Not a number paints nothing, as in Core Animation.
        let nothing = render(apply(DiamondChannels.alphaThreshold, amount: .nan, green, to: steps()))
        for x in 0..<24 { #expect(nothing[x, 2] == [0, 0, 0, 0]) }
    }

    @Test func alphaThresholdKeepsThePicturesExtent() {
        let image = steps().transformed(by: CGAffineTransform(translationX: -3, y: 7))
        let out = apply(DiamondChannels.alphaThreshold, amount: 0.5, [:], to: image)
        #expect(out.extent == image.extent)
        let pixels = render(out)
        #expect(pixels[-3, 7] == [0, 0, 0, 0] && pixels[20, 11] == [0, 0, 0, 255])
    }

    // MARK: - Alpha Smooth Threshold

    /// The alphas Core Animation's filter was measured at, one a pixel, premultiplied orange.
    private static let alphas: [UInt8] = [0, 65, 98, 129, 162, 177, 192, 255]

    private func smooth(start: Double, end: Double, amount: Double, color: Value = color(0, 0, 1, 1)) -> [UInt8] {
        let image = picture(width: Self.alphas.count, height: 1) { x, _ in
            let alpha = Self.alphas[x]
            return [alpha, UInt8(Int(alpha) / 2), 0, alpha]
        }
        let effect = apply(DiamondChannels.alphaSmoothThreshold, amount: amount, [
            "inputStart": .number(start), "inputEnd": .number(end), "inputColor": color,
        ], to: image)
        let pixels = render(effect)
        return (0..<Self.alphas.count).map { pixels[$0, 0][3] }
    }

    @Test func alphaSmoothThresholdFollowsCoreAnimationsCurve() {
        // Start 0.25, End 0.75, the coverage Core Animation drew at each alpha.
        let measured: [(Double, [UInt8])] = [
            (0, [0, 0, 0, 255, 255, 255, 255, 255]),
            (0.1, [0, 0, 15, 150, 244, 251, 255, 255]),
            (0.25, [0, 1, 36, 136, 227, 244, 255, 255]),
            (0.5, [0, 3, 68, 130, 196, 227, 255, 255]),
            (0.75, [0, 7, 99, 128, 163, 196, 255, 255]),
            (0.99, [0, 84, 126, 128, 129, 132, 255, 255]),
            // At 1 the curve is a flat half, and 0 / 0 at both ends of the range.
            (1, [0, 128, 128, 128, 128, 128, 0, 0]),
        ]
        for (amount, coverage) in measured {
            let drawn = smooth(start: 0.25, end: 0.75, amount: amount)
            for (index, (got, want)) in zip(drawn, coverage).enumerated() {
                #expect(abs(Int(got) - Int(want)) <= 2, "amount \(amount), alpha \(Self.alphas[index]): \(got) for \(want)")
            }
        }
        // The amount is held to 0…1.
        #expect(smooth(start: 0.25, end: 0.75, amount: -0.5) == smooth(start: 0.25, end: 0.75, amount: 0))
        #expect(smooth(start: 0.25, end: 0.75, amount: 1.5) == smooth(start: 0.25, end: 0.75, amount: 1))
    }

    @Test func alphaSmoothThresholdRangeCanBeReversedButNotEmpty() {
        // Start above End turns it around; Start equal to End covers nothing.
        #expect(smooth(start: 0.75, end: 0.25, amount: 0) == [255, 255, 255, 0, 0, 0, 0, 0])
        #expect(smooth(start: 0.5, end: 0.5, amount: 0) == [0, 0, 0, 0, 0, 0, 0, 0])
        #expect(smooth(start: 0.5, end: 0.5, amount: 0.5) == [0, 0, 0, 0, 0, 0, 0, 0])
        // A range below 0 covers clear pixels too: the defaults are linear over the alpha.
        let linear = smooth(start: -0.5, end: 0.5, amount: 0.5)
        #expect(abs(Int(linear[0]) - 128) <= 1 && linear[3] == 255)
        let standard = smooth(start: 0, end: 1, amount: 0.5)
        for (got, alpha) in zip(standard, Self.alphas) { #expect(abs(Int(got) - Int(alpha)) <= 1) }
    }

    @Test func alphaSmoothThresholdPaintsItsColorPremultiplied() {
        let image = picture(width: 4, height: 1) { _, _ in [64, 64, 64, 128] }
        let pixels = render(apply(DiamondChannels.alphaSmoothThreshold, amount: 0.5, [
            "inputStart": .number(0), "inputEnd": .number(1), "inputColor": Self.color(1, 0.5, 0, 0.5),
        ], to: image))
        // Coverage 128 / 255 of a half-clear (1, 0.5, 0).
        #expect(near(pixels[1, 0], [64, 32, 0, 64], within: 1))
        // Missing Start and End are the patch's 0 and 1.
        let defaults = render(apply(DiamondChannels.alphaSmoothThreshold, amount: 0.5, ["inputColor": Self.color(1, 1, 1, 1)], to: image))
        #expect(near(defaults[2, 0], [128, 128, 128, 128], within: 1))
    }
}
