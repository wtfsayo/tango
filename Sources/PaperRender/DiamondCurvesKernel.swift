import CoreImage
import Foundation
import PaperEngine
import PaperModel

/// Spec 8, layer effects. Origami's Curves patch (4060) passes four numeric arrays
/// through; its open-source Skia renderer skips the filter and Core Animation's
/// sampling isn't published. Tango linearly interpolates equally spaced samples
/// in the chain's working space, on straight RGB and alpha independently.
nonisolated final class DiamondCurvesKernel: CIImageProcessorKernel {
    private nonisolated struct Curve {
        let samples: [Float]

        init(_ value: Value?) {
            // Keep the document's numbers intact. Clamp before narrowing to Float,
            // including for very large finite JSON numbers.
            samples = LayerEffect.Diamond.curveValues(value)?.map { Float(min(max($0.numberValue, 0), 1)) } ?? []
        }

        func map(_ x: Float) -> Float {
            guard !samples.isEmpty else { return x }
            guard x > 0 else { return samples[0] }
            let last = samples.count - 1
            guard x < 1, last > 0 else { return samples[last] }
            let position = Double(x) * Double(last)
            let lower = Int(position)
            return samples[lower] + Float(position - Double(lower)) * (samples[lower + 1] - samples[lower])
        }
    }

    /// Use the same linear interpolation as Curves, resampled to a bounded
    /// working-space grayscale ramp for CIColorMap, regardless of JSON length.
    static func gradient(_ value: Value?) -> CIImage? {
        let curve = Curve(value)
        guard !curve.samples.isEmpty else { return nil }
        let width = 256
        var data = Data(count: width * MemoryLayout<SIMD4<Float>>.stride)
        data.withUnsafeMutableBytes { bytes in
            let row = bytes.bindMemory(to: SIMD4<Float>.self)
            for index in 0..<width {
                let gray = curve.map(Float(index) / Float(width - 1))
                row[index] = SIMD4(gray, gray, gray, 1)
            }
        }
        return CIImage(bitmapData: data, bytesPerRow: data.count, size: CGSize(width: width, height: 1),
                       format: .RGBAf, colorSpace: nil)
    }

    // Core Image may evaluate many tiles. Prepare the tables once, not per tile.
    private nonisolated final class Tables: NSObject, NSCopying {
        let red, green, blue, alpha: Curve

        init(_ effect: LayerEffect) {
            red = Curve(effect.parameters["inputRedValues"])
            green = Curve(effect.parameters["inputGreenValues"])
            blue = Curve(effect.parameters["inputBlueValues"])
            alpha = Curve(effect.parameters["inputAlphaValues"])
        }

        func copy(with zone: NSZone? = nil) -> Any { self }
    }

    static func map(_ effect: LayerEffect, _ image: CIImage) -> CIImage {
        let tables = Tables(effect)
        guard !tables.red.samples.isEmpty || !tables.green.samples.isEmpty ||
              !tables.blue.samples.isEmpty || !tables.alpha.samples.isEmpty else { return image }
        return (try? apply(withExtent: image.extent, inputs: [image], arguments: ["tables": tables])) ?? image
    }

    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var outputFormat: CIFormat { .RGBAf }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first, let tables = arguments?["tables"] as? Tables else { return }
        let columns = Int(output.region.width.rounded()), rows = Int(output.region.height.rounded())
        let left = Int((output.region.minX - input.region.minX).rounded())
        let top = Int((input.region.maxY - output.region.maxY).rounded())
        // The default region of interest is the output tile. Never address a
        // partial input as though it covered the whole tile.
        guard left >= 0, top >= 0, left + columns <= Int(input.region.width.rounded()),
              top + rows <= Int(input.region.height.rounded()) else { throw CocoaError(.coderInvalidValue) }
        for row in 0..<rows {
            let source = input.baseAddress.advanced(by: (row + top) * input.bytesPerRow).assumingMemoryBound(to: Float.self)
            let target = output.baseAddress.advanced(by: row * output.bytesPerRow).assumingMemoryBound(to: Float.self)
            for column in 0..<columns {
                let i = (column + left) * 4, j = column * 4
                let a = source[i + 3]
                let alpha = tables.alpha.map(a)
                // A clear pixel has no recoverable straight color. Treat it as black
                // if the alpha curve makes it visible, then apply the RGB curves.
                let scale: Float = a > 0 ? 1 / a : 0
                target[j] = tables.red.map(source[i] * scale) * alpha
                target[j + 1] = tables.green.map(source[i + 1] * scale) * alpha
                target[j + 2] = tables.blue.map(source[i + 2] * scale) * alpha
                target[j + 3] = alpha
            }
        }
    }
}
