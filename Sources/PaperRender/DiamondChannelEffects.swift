import CoreGraphics
import CoreImage
import Foundation
import PaperEngine
import PaperModel

/// Origami's channel and alpha filters, drawn with public Core Image: Chromatic Aberration
/// (4045, `DiamondChromaticAberration`), Alpha Threshold (4043, `DiamondAlphaThreshold`) and
/// Alpha Smooth Threshold (4061, `DiamondAlphaSmoothThreshold`). Their patches only describe
/// the filter (`layer_effect_patches.cpp`); Origami's renderer hands them to Core Animation's
/// filters of the same names, whose pixel math is not in its source. What follows is that
/// math as Core Animation draws it, measured pixel by pixel.
extension LayerEffectsHost {
    /// The filters `diamondChannels` draws.
    static let diamondChannelsFilters: Set<String> = [
        DiamondChannels.chromaticAberration, DiamondChannels.alphaThreshold, DiamondChannels.alphaSmoothThreshold,
    ]

    /// `image` through one of `diamondChannelsFilters`; any other filter leaves it as it is.
    /// `image` is a view's picture as `draw` makes it, `pixelsPerPoint` of its pixels to a
    /// point, with y pointing down the view.
    ///
    /// - Chromatic Aberration moves the red, green and blue channels by their offsets, in
    ///   points (positive x right, positive y down). Each pixel keeps the unpremultiplied
    ///   channel it samples from its own offset and the mean of the three alphas sampled, so
    ///   where the copies part each covers a third. The picture grows by the offsets.
    /// - Alpha Threshold paints Color, its alpha included, where the picture's alpha is above
    ///   the amount and leaves the rest clear. Where the alpha slopes (a blurred edge), the
    ///   step is antialiased over the alpha's change across a pixel, as Core Animation's is;
    ///   a hard edge stays where it is.
    /// - Alpha Smooth Threshold paints Color with coverage g(t): t is where the alpha lies
    ///   from Start to End, held to 0…1, and g is Schlick's gain with the amount, held to
    ///   0…1, as its bias: 0 a step at the middle, 0.5 linear, 1 a flat half.
    static func diamondChannels(_ effect: LayerEffect, to image: CIImage, pixelsPerPoint: CGFloat) -> CIImage {
        switch effect.filter {
        case DiamondChannels.chromaticAberration:
            let scale = pixelsPerPoint.isFinite && pixelsPerPoint > 0 ? pixelsPerPoint : 1
            return DiamondChannels.split(image) { channel in
                DiamondChannels.offset(effect.parameters[DiamondChannels.offsetKeys[channel]], scale: scale)
            }
        case DiamondChannels.alphaThreshold:
            return DiamondChannels.threshold(effect, image, smooth: false)
        case DiamondChannels.alphaSmoothThreshold:
            return DiamondChannels.threshold(effect, image, smooth: true)
        default:
            return image
        }
    }

    /// How far, in points, `effect` can move the picture past its edges: the largest offset
    /// of a Chromatic Aberration, 0 for the other filters.
    static func diamondChannelsReach(_ effect: LayerEffect) -> CGFloat {
        guard effect.filter == DiamondChannels.chromaticAberration else { return 0 }
        return DiamondChannels.offsetKeys.reduce(0) { reach, key in
            let offset = DiamondChannels.offset(effect.parameters[key], scale: 1)
            return max(reach, abs(offset.dx), abs(offset.dy))
        }
    }
}

nonisolated enum DiamondChannels {
    static let chromaticAberration = "DiamondChromaticAberration"
    static let alphaThreshold = "DiamondAlphaThreshold"
    static let alphaSmoothThreshold = "DiamondAlphaSmoothThreshold"
    /// Red, green and blue, in channel order.
    static let offsetKeys = ["inputRedOffset", "inputGreenOffset", "inputBlueOffset"]

    /// No offset moves a channel further, in pixels: no picture is larger
    /// (`PerspectiveSnapshot.maxDimension`), so a channel moved that far is off it already.
    static let farthest = 4096.0

    /// An offset in pixels. Diamond stores a vector as a map, `{"X": x, "Y": y}`; a missing or
    /// malformed offset, or a component that is not a number, is 0, and an infinite one
    /// goes as far as `farthest`.
    static func offset(_ value: Value?, scale: CGFloat) -> CGVector {
        var x = 0.0, y = 0.0
        switch value {
        case let .object(fields)?:
            if case let .number(number)? = fields["X"] { x = number }
            if case let .number(number)? = fields["Y"] { y = number }
        case let .point(point)?:
            (x, y) = (point.x, point.y)
        default:
            break
        }
        func pixels(_ points: Double) -> CGFloat {
            guard !points.isNaN else { return 0 }
            return CGFloat(min(max(points * Double(scale), -farthest), farthest))
        }
        return CGVector(dx: pixels(x), dy: pixels(y))
    }

    /// The threshold's color: `{"X": r, "Y": g, "Z": b, "W": a}` in sRGB, as Diamond stores a
    /// color, each held to 0…1. Core Animation paints opaque black with no color, so a missing
    /// or malformed color is opaque black, a missing red, green or blue 0 and a missing
    /// alpha 1.
    static func color(_ value: Value?) -> CGColor {
        switch value {
        case let .object(fields)?:
            func component(_ key: String) -> Double {
                if case let .number(number)? = fields[key] { number } else { .nan }
            }
            return ColorValue(red: component("X"), green: component("Y"), blue: component("Z"), alpha: component("W")).cgColor
        case let .color(color)?:
            return color.cgColor
        default:
            return ColorValue.black.cgColor
        }
    }

    static func split(_ image: CIImage, shiftForChannel: (Int) -> CGVector) -> CIImage {
        guard !image.extent.isEmpty else { return image }
        let zero = CIVector(x: 0, y: 0, z: 0, w: 0)
        var colors: CIImage?
        var alpha: CIImage?
        var area = CGRect.null
        for channel in offsetKeys.indices {
            let shift = shiftForChannel(channel)
            let moved = image.transformed(by: CGAffineTransform(translationX: shift.dx, y: shift.dy))
            area = area.union(moved.extent)
            // The channel unpremultiplied, opaque wherever this copy lies: the copies cover
            // the whole area between them, so their maximum holds each channel at once.
            let pick = moved.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": channel == 0 ? CIVector(x: 1, y: 0, z: 0, w: 0) : zero,
                "inputGVector": channel == 1 ? CIVector(x: 0, y: 1, z: 0, w: 0) : zero,
                "inputBVector": channel == 2 ? CIVector(x: 0, y: 0, z: 1, w: 0) : zero,
                "inputAVector": zero,
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
            // A third of this copy's alpha; the three add up to their mean.
            let share = moved.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": zero, "inputGVector": zero, "inputBVector": zero,
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1.0 / 3),
                "inputBiasVector": zero,
            ])
            colors = colors.map { pick.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? pick
            alpha = alpha.map { share.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? share
        }
        guard let colors, let alpha else { return image }
        return colors.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: alpha]).cropped(to: area)
    }

    static func threshold(_ effect: LayerEffect, _ image: CIImage, smooth: Bool) -> CIImage {
        let extent = image.extent
        guard !extent.isEmpty else { return image }
        var arguments: [String: Any] = [DiamondAlphaKernel.amountKey: effect.amount, DiamondAlphaKernel.smoothKey: smooth]
        if smooth {
            // The patch always sets both; its defaults stand in for a missing or malformed one.
            if case let .number(start)? = effect.parameters["inputStart"] { arguments[DiamondAlphaKernel.startKey] = start }
            if case let .number(end)? = effect.parameters["inputEnd"] { arguments[DiamondAlphaKernel.endKey] = end }
        }
        let coverage: CIImage
        do {
            coverage = try DiamondAlphaKernel.apply(withExtent: extent, inputs: [image], arguments: arguments)
        } catch {
            return CIImage.empty()
        }
        let paint = CIImage(color: CIColor(cgColor: color(effect.parameters["inputColor"]))).cropped(to: extent)
        return paint.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: coverage])
    }
}

/// The coverage of Alpha Threshold and Alpha Smooth Threshold, from the picture's alpha
/// alone: premultiplied white, its alpha the coverage. Alpha is the same premultiplied or
/// not and is never color managed, so the measured thresholds hold in any working space.
nonisolated final class DiamondAlphaKernel: CIImageProcessorKernel {
    static let amountKey = "amount"
    static let smoothKey = "smooth"
    static let startKey = "start"
    static let endKey = "end"

    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }

    override class var outputFormat: CIFormat { .RGBAf }

    /// The step reads the pixels beside each one for its edge; the smooth curve reads none.
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        (arguments?[smoothKey] as? Bool) == true ? outputRect : outputRect.insetBy(dx: -1, dy: -1)
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first else { return }
        let amount = Float((arguments?[amountKey] as? Double) ?? .nan)
        let smooth = (arguments?[smoothKey] as? Bool) == true
        let curve = Gain(
            start: Float((arguments?[startKey] as? Double) ?? 0),
            end: Float((arguments?[endKey] as? Double) ?? 1),
            amount: amount
        )
        let source = input.baseAddress.assumingMemoryBound(to: Float.self)
        let target = output.baseAddress.assumingMemoryBound(to: Float.self)
        let sourceRow = input.bytesPerRow / MemoryLayout<Float>.stride
        let targetRow = output.bytesPerRow / MemoryLayout<Float>.stride
        let width = Int(input.region.width.rounded()), height = Int(input.region.height.rounded())
        let columns = Int(output.region.width.rounded()), rows = Int(output.region.height.rounded())
        // Rows run top down, in both buffers.
        let left = Int((output.region.minX - input.region.minX).rounded())
        let top = Int((input.region.maxY - output.region.maxY).rounded())
        func alpha(_ x: Int, _ y: Int) -> Float? {
            guard x >= 0, y >= 0, x < width, y < height else { return nil }
            return source[y * sourceRow + x * 4 + 3]
        }
        for row in 0..<rows {
            for column in 0..<columns {
                let x = column + left, y = row + top
                var coverage: Float = 0
                if let a = alpha(x, y) {
                    if smooth {
                        coverage = curve.coverage(a)
                    } else {
                        // How much the alpha changes across this pixel, as a GPU's fwidth, on
                        // the side it changes less: a slope (a blurred edge) is antialiased
                        // over it, while a hard edge, whose other side is flat, stays in place.
                        func slope(_ before: Float?, _ after: Float?) -> Float {
                            min(abs(a - (before ?? a)), abs((after ?? a) - a))
                        }
                        let change = slope(alpha(x - 1, y), alpha(x + 1, y)) + slope(alpha(x, y + 1), alpha(x, y - 1))
                        if change > 0 {
                            let edge = (a - amount) / change + 0.5
                            coverage = edge > 0 ? min(edge, 1) : 0
                        } else {
                            coverage = a > amount ? 1 : 0
                        }
                    }
                }
                let pixel = row * targetRow + column * 4
                target[pixel] = coverage
                target[pixel + 1] = coverage
                target[pixel + 2] = coverage
                target[pixel + 3] = coverage
            }
        }
    }

    /// Alpha Smooth Threshold's curve, as Core Animation computes it: t = alpha × scale +
    /// offset, with scale 1 / (End − Start) and offset −Start × scale, so Start above End turns
    /// it around and Start equal to End (an infinite scale) covers nothing; t held to 0…1;
    /// then Schlick's gain with the amount, held to 0…1, as its bias. An undefined result
    /// (0 / 0 at either end of t when the amount is 1) covers nothing.
    nonisolated struct Gain {
        let scale: Float
        let offset: Float
        let bias: Float

        init(start: Float, end: Float, amount: Float) {
            scale = 1 / (end - start)
            offset = -start * scale
            bias = amount.isNaN ? 0 : min(max(amount, 0), 1)
        }

        func coverage(_ alpha: Float) -> Float {
            var t = alpha * scale + offset
            guard !t.isNaN else { return 0 }
            t = min(max(t, 0), 1)
            let factor = 1 / bias - 2
            func lean(_ x: Float) -> Float { x / (factor * (1 - x) + 1) }
            let gain = t < 0.5 ? lean(2 * t) / 2 : 1 - lean(2 - 2 * t) / 2
            guard !gain.isNaN else { return 0 }
            return min(max(gain, 0), 1)
        }
    }
}
