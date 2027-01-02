import CoreImage
import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperRender

@Suite struct DiamondMaskEffectsTests {
    private static let context = CIContext(options: [.workingColorSpace: NSNull()])

    /// A ramp whose red and green encode the source pixel's x and y coordinates.
    /// Read the sampled position back in pixels, including at fractional offsets.
    private func rampAndMask(_ mask: [UInt8]) throws -> (CIImage, CGImage) {
        let side = 32
        var rgba = [Float]()
        for row in 0..<side {
            for x in 0..<side {
                let y = Float(side - row - 1) / 32
                rgba += [Float(x) / 32, y, y, 1]
            }
        }
        let ramp = CIImage(bitmapData: rgba.withUnsafeBytes { Data($0) }, bytesPerRow: side * 16,
                           size: CGSize(width: side, height: side), format: .RGBAf, colorSpace: nil)
        let provider = try #require(CGDataProvider(data: Data(mask) as CFData))
        let map = try #require(CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent))
        return (ramp, map)
    }

    @Test func chromaticMapScalesBothAxesAndBlendsWithinViewBounds() throws {
        let (ramp, map) = try rampAndMask([0, 0, 0, 128])
        let effect = LayerEffect(filter: "DiamondChromaticAberrationMap", input: "", amount: 0.5, parameters: [
            "inputMaskImage": .object(["type": .number(7), "id": .text("mask.png")]),
            "inputOffset": .object(["X": .number(-2.25), "Y": .number(3.25)]),
        ])
        let result = LayerEffectsHost.apply([effect], to: ramp, pixelsPerPoint: 2,
            maskBounds: CGRect(x: 12, y: 12, width: 8, height: 8), maskProvider: { _ in map })
        #expect(result.extent == ramp.extent)
        func sample(_ x: Int) -> [Float] {
            var pixel = [Float](repeating: 0, count: 4)
            Self.context.render(result, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: x, y: 16, width: 1, height: 1),
                                format: .RGBAf, colorSpace: nil)
            return pixel.map { $0 * 32 }
        }
        // Red samples 4.5 pixels right, blue 6.5 down, each blended at about 25%.
        let inside = sample(16)
        #expect(abs(inside[0] - 17.125) < 0.08 && abs(inside[2] - 17.625) < 0.08, "\(inside)")
        #expect(abs(inside[1] - 16) < 0.05 && abs(inside[3] - 32) < 0.05)
        let outside = sample(9)
        #expect(abs(outside[0] - 9) < 0.05 && abs(outside[2] - 16) < 0.05)
    }

    private func sample(mask: [UInt8], amount: Double, scale: CGFloat, offset: Point2) throws -> CGPoint {
        let (ramp, map) = try rampAndMask(mask)
        let effect = LayerEffect(filter: "DiamondDisplacementMap", input: "", amount: amount, parameters: [
            "inputMaskImage": .object(["type": .number(7), "id": .text("map.png")]),
            "inputOffset": .object(["X": .number(offset.x), "Y": .number(offset.y)]),
        ])
        let result = LayerEffectsHost.apply([effect], to: ramp, pixelsPerPoint: scale, maskProvider: { _ in map })
        var pixel = [Float](repeating: 0, count: 4)
        Self.context.render(result, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 16, y: 16, width: 1, height: 1),
                            format: .RGBAf, colorSpace: nil)
        return CGPoint(x: CGFloat(pixel[0]) * 32, y: CGFloat(pixel[1]) * 32)
    }

    @Test func displacementUsesRawRedGreenAlphaAndPointScale() throws {
        let offset = Point2(x: 0.5, y: 0.25)
        let red = try sample(mask: [255, 0, 255, 255], amount: 4, scale: 2, offset: offset)
        #expect(abs(red.x - 20) < 0.1 && abs(red.y - 14) < 0.1, "\(red)")
        let half = try sample(mask: [128, 0, 0, 128], amount: 4, scale: 2, offset: offset)
        #expect(abs(half.x - 18) < 0.1 && abs(half.y - 15) < 0.1, "\(half)")
        let reversed = try sample(mask: [255, 0, 0, 255], amount: -4, scale: 1, offset: offset)
        #expect(abs(reversed.x - 14) < 0.1 && abs(reversed.y - 17) < 0.1, "\(reversed)")
        let neutral = try sample(mask: [128, 64, 255, 255], amount: 8, scale: 1, offset: offset)
        #expect(abs(neutral.x - 16) < 0.1 && abs(neutral.y - 16) < 0.1, "\(neutral)")
    }
}
