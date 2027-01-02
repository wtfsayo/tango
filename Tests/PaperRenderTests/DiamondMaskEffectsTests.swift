import CoreImage
import Foundation
import simd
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

    /// Float intermediates, so a fraction of an 8-bit step survives to the bitmap.
    private static let precise = CIContext(options: [.workingColorSpace: NSNull(), .workingFormat: CIFormat.RGBAf])

    /// A 32-pixel square of premultiplied pixels, `pixel(x, y)` with y up as in Core Image.
    private func picture(_ pixel: (Int, Int) -> [Float]) -> CIImage {
        var rgba = [Float]()
        for row in 0..<32 { for x in 0..<32 { rgba += pixel(x, 31 - row) } }
        return CIImage(bitmapData: rgba.withUnsafeBytes { Data($0) }, bytesPerRow: 32 * 16,
                       size: CGSize(width: 32, height: 32), format: .RGBAf, colorSpace: nil)
    }

    private func blur(_ image: CIImage, mask: [UInt8], radius: Double, flags: [String]) throws -> [SIMD4<Float>] {
        let (_, map) = try rampAndMask(mask)
        var parameters: [String: Value] = ["inputMaskImage": .object(["type": .number(7), "id": .text("mask.png")])]
        for flag in flags { parameters[flag] = .bool(true) }
        let effect = LayerEffect(filter: "DiamondVariableBlur", input: "", amount: radius, parameters: parameters)
        let result = LayerEffectsHost.apply([effect], to: image, pixelsPerPoint: 1, maskProvider: { _ in map })
        #expect(result.extent == image.extent)
        var pixels = [Float](repeating: 0, count: 32 * 32 * 4)
        Self.precise.render(result, toBitmap: &pixels, rowBytes: 32 * 16, bounds: image.extent, format: .RGBAf, colorSpace: nil)
        // Bitmap rows run top down; index them by Core Image's x and y.
        return (0..<32 * 32).map { i in
            let x = i % 32, y = i / 32, p = ((31 - y) * 32 + x) * 4
            return SIMD4(pixels[p], pixels[p + 1], pixels[p + 2], pixels[p + 3])
        }
    }

    @Test func normalizeTransparentEdgesKeepsTheSilhouetteAndUndarkensColor() throws {
        // Red on the left, blue on the right, in an opaque square with a clear border.
        let square = picture { x, y in
            guard (8..<24).contains(x), (8..<24).contains(y) else { return [0, 0, 0, 0] }
            return x < 16 ? [1, 0, 0, 1] : [0, 0, 1, 1]
        }
        let plain = try blur(square, mask: [0, 0, 0, 255], radius: 3, flags: [])
        let normalized = try blur(square, mask: [0, 0, 0, 255], radius: 3, flags: ["inputNormalizeEdgesTransparent"])
        func at(_ p: [SIMD4<Float>], _ x: Int, _ y: Int) -> SIMD4<Float> { p[y * 32 + x] }
        // The plain blur spreads into the border and thins the edge.
        #expect(at(plain, 6, 16).w > 0.05 && at(plain, 8, 16).w < 0.9, "\(at(plain, 6, 16)) \(at(plain, 8, 16))")
        for y in 0..<32 {
            for x in 0..<32 {
                let pixel = at(normalized, x, y)
                if (8..<24).contains(x), (8..<24).contains(y) {
                    // Opaque, and its color fully bright: red and blue add to one.
                    #expect(abs(pixel.w - 1) < 1e-3 && abs(pixel.x + pixel.z - 1) < 0.01 && abs(pixel.y) < 1e-3, "\(x),\(y) \(pixel)")
                } else {
                    #expect(pixel == .zero, "\(x),\(y) \(pixel)")
                }
            }
        }
        // Colors still blur across the seam and stay pure away from it.
        let seam = at(normalized, 16, 16)
        #expect(seam.x > 0.2 && seam.z > 0.2, "\(seam)")
        #expect(at(normalized, 8, 8).x > 0.95, "\(at(normalized, 8, 8))")
    }

    @Test func bothSwitchesLeaveAClearMaskUnchanged() throws {
        let square = picture { x, y in
            (8..<24).contains(x) && (8..<24).contains(y) ? [0.25, 0.5, 0, 0.5] : [0, 0, 0, 0]
        }
        let plain = try blur(square, mask: [0, 0, 0, 0], radius: 6, flags: [])
        let switched = try blur(square, mask: [0, 0, 0, 0], radius: 6, flags: ["inputNormalizeEdgesTransparent", "inputDither"])
        for i in 0..<plain.count {
            #expect(simd_reduce_max(simd_abs(switched[i] - plain[i])) < 1e-5, "\(i % 32),\(i / 32) \(switched[i]) \(plain[i])")
        }
    }

    @Test func ditherIsAFixedSubStepPatternScaledByCoverage() throws {
        // Uniform gray whose edges carry on past the view, so the blur alone is flat.
        let gray = picture { _, _ in [0.5, 0.5, 0.5, 1] }
        let flat = try blur(gray, mask: [0, 0, 0, 255], radius: 8, flags: ["inputNormalizeEdges"])
        let full = try blur(gray, mask: [0, 0, 0, 255], radius: 8, flags: ["inputNormalizeEdges", "inputDither"])
        let again = try blur(gray, mask: [0, 0, 0, 255], radius: 8, flags: ["inputNormalizeEdges", "inputDither"])
        let half = try blur(gray, mask: [0, 0, 0, 128], radius: 8, flags: ["inputNormalizeEdges", "inputDither"])
        #expect(full == again)
        let step: Float = 1 / 255
        var offsets = [Float](), sum: Float = 0
        for i in 0..<flat.count {
            #expect(abs(flat[i].x - 0.5) < 1e-3 && abs(full[i].w - flat[i].w) < 1e-6 && abs(half[i].w - flat[i].w) < 1e-5)
            let offset = full[i].x - flat[i].x
            // Within half a step, the same on every channel, and halved at half coverage.
            #expect(abs(offset) <= step / 2 + 1e-5, "\(i) \(offset)")
            #expect(abs(full[i].y - flat[i].y - offset) < 1e-6 && abs(full[i].z - flat[i].z - offset) < 1e-6)
            #expect(abs((half[i].x - flat[i].x) - offset * Float(128) / 255) < 1e-5, "\(i)")
            offsets.append(offset)
            sum += offset
        }
        // Fine: 64 levels that average out, with neighbors far apart.
        #expect(Set(offsets.map { Int(($0 / step * 64 + 0.5).rounded()) }).count == 64)
        #expect(abs(sum / Float(offsets.count)) < 1e-5)
        #expect(abs(offsets[0] - offsets[1]) > step / 4 && abs(offsets[0] - offsets[32]) > step / 4)
        // The pattern repeats every 8 pixels, tied to position rather than to each render.
        #expect(offsets[3 * 32 + 5] == offsets[19 * 32 + 29])
    }

    @Test func ditherKeepsPremultipliedColorWithinAlpha() throws {
        let edge = picture { x, _ in x < 16 ? [0, 0, 0, 0] : [0.4, 0.001, 0.4, 0.4] }
        let dithered = try blur(edge, mask: [0, 0, 0, 255], radius: 0.001, flags: ["inputDither"])
        for y in 0..<32 {
            for x in 0..<32 {
                let pixel = dithered[y * 32 + x]
                #expect(pixel.x >= 0 && pixel.y >= 0 && pixel.z >= 0, "\(x),\(y) \(pixel)")
                #expect(pixel.x <= pixel.w + 1e-6 && pixel.z <= pixel.w + 1e-6, "\(x),\(y) \(pixel)")
                if x < 14 { #expect(pixel == .zero, "\(x),\(y) \(pixel)") }
            }
        }
    }
}
