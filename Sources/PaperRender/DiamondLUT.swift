import CoreImage
import Foundation
import PaperEngine
import PaperModel

/// Spec 8. Builtin 4059 publishes the parameters, not the private CA sampling
/// rules. Use an sRGB cube in .cube order (red fastest), or an opaque atlas
/// of its blue slices. Never crop, resize or infer a partial last slice.
enum DiamondLUT {
    private static let dimensions = 2...64
    private struct Cube {
        let size: Int
        let data: Data
    }

    // A video can use the same atlas every frame. Reuse just the last cube
    // by immutable picture identity, never by filename across replacements.
    private static var last: (map: CGImage, gain: Float, cube: Cube)?

    static func apply(_ effect: LayerEffect, to image: CIImage, provider: ((String) -> CGImage?)?) -> CIImage {
        guard case let .number(scale) = effect.parameters["inputScale"] ?? .number(1),
              scale.isFinite, scale > 0 else { return image }
        let gain = Float(min(max(scale, 1), 10))
        let cube: Cube
        if effect.parameters["inputColorMap"] != nil {
            guard let file = effect.imageAsset, let map = provider?(file), let atlas = table(map, gain: gain) else { return image }
            cube = atlas
        } else {
            guard case let .array(values) = effect.parameters["inputValues"],
                  let size = dimensions.first(where: { $0 * $0 * $0 * 3 == values.count }),
                  let numbers = table(size: size, gain: gain, sample: { index in
                      let i = index * 3
                      guard case let .number(r) = values[i], case let .number(g) = values[i + 1],
                            case let .number(b) = values[i + 2], (0...1).contains(r),
                            (0...1).contains(g), (0...1).contains(b) else { return nil }
                      return SIMD4(Float(r), Float(g), Float(b), 1)
                  }) else { return image }
            cube = numbers
        }

        // Look up straight RGB, then restore source coverage once, even for
        // a cube that maps black to white. Scale mixes in sRGB, not alpha.
        let source = image.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ]).applyingFilter("CILinearToSRGBToneCurve")
        var mapped = source.applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": cube.size, "inputCubeData": cube.data,
        ])
        if scale < 1 {
            mapped = source.applyingFilter("CIDissolveTransition", parameters: [
                "inputTargetImage": mapped, "inputTime": scale,
            ])
        } else if gain > 1 {
            mapped = mapped.applyingFilter("CIColorClamp")
        }
        return mapped.applyingFilter("CISRGBToneCurveToLinear")
            .applyingFilter("CISourceInCompositing", parameters: ["inputBackgroundImage": image])
    }

    private static func table(_ map: CGImage, gain: Float) -> Cube? {
        if let last, last.map === map, last.gain == gain { return last.cube }
        let width = map.width, height = map.height
        guard width <= 4096, height <= 512,
              let size = dimensions.first(where: { $0 * $0 * $0 == width * height }),
              (width == height || height == size), width.isMultiple(of: size),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: width * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.setBlendMode(.copy)
        context.draw(map, in: CGRect(x: 0, y: 0, width: width, height: height))
        let columns = width / size
        defer { withExtendedLifetime(context) {} }
        let cube = table(size: size, gain: gain) { index in
            let slice = index / (size * size)
            let x = slice % columns * size + index % size
            let y = slice / columns * size + index / size % size
            let i = (y * width + x) * 4
            guard bytes[i + 3] == 255 else { return nil }
            return SIMD4(Float(bytes[i]), Float(bytes[i + 1]), Float(bytes[i + 2]), 255) / 255
        }
        if let cube { last = (map, gain, cube) }
        return cube
    }

    private static func table(size: Int, gain: Float, sample: (Int) -> SIMD4<Float>?) -> Cube? {
        var data = Data(count: size * size * size * MemoryLayout<SIMD4<Float>>.stride)
        let valid = data.withUnsafeMutableBytes { bytes in
            let colors = bytes.bindMemory(to: SIMD4<Float>.self)
            for index in colors.indices {
                guard let color = sample(index) else { return false }
                if gain == 1 {
                    colors[index] = color
                } else {
                    // Extrapolate from the identity cube. Clip only *after*
                    // interpolation so intermediate colors remain continuous.
                    let r = index % size, g = index / size % size, b = index / (size * size)
                    let identity = SIMD4(Float(r), Float(g), Float(b), Float(size - 1)) / Float(size - 1)
                    colors[index] = identity + (color - identity) * gain
                }
            }
            return true
        }
        return valid ? Cube(size: size, data: data) : nil
    }
}
