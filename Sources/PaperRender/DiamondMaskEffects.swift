import CoreImage
import Foundation
import PaperEngine
import PaperModel

extension LayerEffectsHost {
    /// Spec 8, layer effects. Diamond supplies a CGImage and parameters to private CA
    /// filters, not their sampling equations. Stretch the upright mask over the view.
    /// CI's positive y in this snapshot points down the view, unlike the mask's y.
    static func maskImage(_ picture: CGImage, bounds: CGRect) -> CIImage {
        guard !bounds.isEmpty, !bounds.isInfinite else { return .empty() }
        return CIImage(cgImage: picture, options: [.colorSpace: NSNull()])
            .clampedToExtent()
            .transformed(by: CGAffineTransform(a: bounds.width / CGFloat(picture.width), b: 0, c: 0,
                                               d: -bounds.height / CGFloat(picture.height), tx: bounds.minX, ty: bounds.maxY))
            .cropped(to: bounds)
    }

    /// Approximate DiamondChromaticAberrationMap with the same channel sampling as
    /// Chromatic Aberration. Only the mask inside the view can change pixels, so this
    /// effect needs no extra padding and must preserve any earlier filter’s extent.
    static func chromaticMap(_ image: CIImage, shift: CGVector, mask: CIImage, amount: Double) -> CIImage {
        guard !mask.extent.isEmpty else { return image }
        let split = DiamondChannels.split(image) { channel in
            switch channel {
            case 0: shift
            case 1: .zero
            default: CGVector(dx: -shift.dx, dy: -shift.dy)
            }
        }
        let coverage = amount == 1 ? mask : mask.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: amount),
        ])
        return split.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: coverage,
        ]).cropped(to: image.extent)
    }

    static func diamondMasked(_ effect: LayerEffect, _ image: CIImage, _ picture: CGImage,
                              bounds: CGRect, pixelsPerPoint: CGFloat) -> CIImage {
        let map = maskImage(picture, bounds: bounds)
        guard !map.extent.isEmpty else { return image }
        let pixels = effect.amount * Double(pixelsPerPoint)
        let zero = CIVector(x: 0, y: 0, z: 0, w: 0)
        if effect.filter == "DiamondVariableBlur" {
            guard pixels > 0 else { return image }
            // Core Image reads a grayscale mask. A black opaque CA mask must blur as
            // much as a white one. Keep transparent pixels black, not transparent white.
            let alpha = CIVector(x: 0, y: 0, z: 0, w: 1)
            let coverage = map.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": alpha, "inputGVector": alpha, "inputBVector": alpha,
                "inputAVector": zero, "inputBiasVector": alpha,
            ])
            let source = effect.parameters["inputNormalizeEdges"] == .bool(true) ? image.clampedToExtent() : image
            return source.applyingFilter("CIMaskedVariableBlur", parameters: [
                "inputMask": coverage, "inputRadius": min(pixels, 512),
            ]).cropped(to: image.extent)
        }

        // Origami stores a normalized center for each channel.
        var x = 0.5, y = 0.5
        switch effect.parameters["inputOffset"] {
        case let .object(fields):
            if case let .number(value) = fields["X"] { x = value }
            if case let .number(value) = fields["Y"] { y = value }
        case let .point(point): (x, y) = (point.x, point.y)
        default: break
        }
        guard x.isFinite, y.isFinite else { return image }
        // Bound sampling to the largest snapshot even for extreme wired values.
        let limit = Double(PerspectiveSnapshot.maxDimension)
        func bounded(_ value: Double) -> Double { min(max(value, -limit), limit) }
        let scale = bounded(pixels)
        let dx = bounded(scale * x), dy = bounded(scale * y)
        return (try? DiamondDisplacementKernel.apply(withExtent: image.extent, inputs: [image, map],
            arguments: ["scale": scale, "dx": dx, "dy": dy, "extent": CIVector(cgRect: image.extent)])) ?? image
    }
}

/// CIDisplacementDistortion leaves constant maps unchanged. Here red and green
/// are absolute offsets, even across a flat patch of the map.
private nonisolated final class DiamondDisplacementKernel: CIImageProcessorKernel {
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var outputFormat: CIFormat { .RGBAf }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        guard input == 0, let scale = arguments?["scale"] as? Double,
              let dx = arguments?["dx"] as? Double, let dy = arguments?["dy"] as? Double,
              let extent = arguments?["extent"] as? CIVector else { return outputRect }
        let x = ceil(max(abs(dx), abs(scale - dx)))
        let y = ceil(max(abs(dy), abs(scale - dy)))
        return outputRect.insetBy(dx: -x, dy: -y).intersection(extent.cgRectValue)
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?,
                                output: CIImageProcessorOutput) throws {
        guard let inputs, inputs.count == 2, let scale = arguments?["scale"] as? Double,
              let dx = arguments?["dx"] as? Double, let dy = arguments?["dy"] as? Double else {
            throw CocoaError(.coderInvalidValue)
        }
        let source = inputs[0], mask = inputs[1]
        let width = Int(source.region.width), height = Int(source.region.height)
        let pixels = source.baseAddress.assumingMemoryBound(to: SIMD4<Float>.self)
        let stride = source.bytesPerRow / MemoryLayout<SIMD4<Float>>.stride
        let left = Int(output.region.minX - source.region.minX), top = Int(source.region.maxY - output.region.maxY)
        let mx = Int(output.region.minX - mask.region.minX), my = Int(mask.region.maxY - output.region.maxY)
        let mw = Int(mask.region.width), mh = Int(mask.region.height)
        func pixel(_ x: Int, _ y: Int) -> SIMD4<Float> {
            guard x >= 0, x < width, y >= 0, y < height else { return .zero }
            return pixels[y * stride + x]
        }
        for row in 0..<Int(output.region.height) {
            let target = output.baseAddress.advanced(by: row * output.bytesPerRow).assumingMemoryBound(to: SIMD4<Float>.self)
            let v = row + my
            let line = v >= 0 && v < mh ? mask.baseAddress.advanced(by: v * mask.bytesPerRow).assumingMemoryBound(to: SIMD4<Float>.self) : nil
            for col in 0..<Int(output.region.width) {
                let u = col + mx
                guard let line, u >= 0, u < mw, line[u].w > 0 else {
                    target[col] = pixel(col + left, row + top)
                    continue
                }
                // Mask channels are already premultiplied. Buffer rows run opposite to CI's y.
                let m = line[u]
                let x = Double(col + left) + Double(m.x) * scale - Double(m.w) * dx
                let y = Double(row + top) - Double(m.y) * scale + Double(m.w) * dy
                guard x > -1, y > -1, x < Double(width), y < Double(height) else {
                    target[col] = .zero
                    continue
                }
                let i = Int(floor(x)), j = Int(floor(y))
                let fx = Float(x - Double(i)), fy = Float(y - Double(j))
                let a = pixel(i, j) * (1 - fx) + pixel(i + 1, j) * fx
                let b = pixel(i, j + 1) * (1 - fx) + pixel(i + 1, j + 1) * fx
                target[col] = a * (1 - fy) + b * fy
            }
        }
    }
}
