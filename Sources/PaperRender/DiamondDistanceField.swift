import CoreImage
import Foundation
import PaperEngine
import PaperModel

/// 4048: Origami supplies the settings, not the pixel math of the private Core Animation
/// filter. Approximate its contour at half alpha, in picture pixels. Positive distance is
/// inside. The host already budgets padding and caps the picture at maxDimension.
struct DiamondDistanceField {
    private let inverted: Bool
    private let strokeOnly: Bool
    private let offset: Double
    private let halfWidth: Double
    private let sharpness: Double
    private let color: Value

    init(_ effect: LayerEffect, scale: CGFloat) {
        let parameters = effect.parameters
        func number(_ key: String, _ fallback: Double) -> Double {
            guard case let .number(value)? = parameters[key], value.isFinite else { return fallback }
            return value
        }
        // Bound geometry at draw time only. In particular a cable can still carry a width
        // beyond the patch's suggested 0…100 range. Never size work by a search radius.
        let limit = Double(PerspectiveSnapshot.maxDimension)
        let pixels = scale.isFinite && scale > 0 ? Double(scale) : 1
        let mode = number("renderMode", 0)
        strokeOnly = mode == 1
        inverted = parameters["invertsShape"] == .bool(true)
        offset = min(limit, max(-limit, number("offset", 0) * pixels))
        halfWidth = mode == 1 || mode == 2 ? min(limit, max(0, number("lineWidth", 1) * pixels / 2)) : 0
        sharpness = min(10, max(1.0 / 32, number("sharpness", 1)))
        color = parameters["foregroundColor"] ?? .color(.white)
    }

    /// Only non-inverted contours may expand beyond the view. The inverted background
    /// stops at the view's bounds, not the incidental padding for other filters.
    var reach: Double {
        inverted ? 0 : max(0, offset + halfWidth + max(0, 0.5 / sharpness - 0.5))
    }

    func apply(to image: CIImage, bounds: CGRect, context: CIContext) -> CIImage {
        let area = image.extent.integral
        guard !area.isEmpty, !area.isInfinite, area.width <= CGFloat(PerspectiveSnapshot.maxDimension),
              area.height <= CGFloat(PerspectiveSnapshot.maxDimension) else { return image }
        let paint = CIImage(color: CIColor(cgColor: DiamondChannels.color(color))).cropped(to: inverted ? bounds : area)
        if strokeOnly && halfWidth == 0 { return CIImage(color: .clear).cropped(to: area) }
        let mask: CIImage
        if !strokeOnly && offset == 0 && halfWidth == 0 && sharpness == 1 {
            // Ordinary fill needs neither a readback nor a threshold: preserve source AA.
            mask = inverted ? image.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: -1),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ]) : image
        } else {
            let width = Int(area.width), height = Int(area.height)
            // One transparent pixel around the source gives an opaque, edge-to-edge view
            // a contour too. Reuse the alpha bytes for coverage after the forward pass.
            let stride = width + 2
            var bytes = Data(count: stride * (height + 2))
            bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                let alpha = buffer.bindMemory(to: UInt8.self)
                context.render(image, toBitmap: alpha.baseAddress!, rowBytes: stride,
                               bounds: area.insetBy(dx: -1, dy: -1), format: .A8, colorSpace: nil)
                transform(alpha, width: width, height: height, stride: stride)
            }
            mask = CIImage(bitmapData: bytes, bytesPerRow: stride, size: CGSize(width: stride, height: height + 2),
                           format: .A8, colorSpace: nil)
                .transformed(by: CGAffineTransform(translationX: area.minX - 1, y: area.minY - 1)).cropped(to: area)
        }
        return paint.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: mask]).cropped(to: area)
    }

    /// Two chamfer sweeps, O(pixels) regardless of offset or line width. Axial steps cost
    /// one pixel, diagonals √2. Seed both sides of a crossing with subpixel alpha coverage.
    private func transform(_ alpha: UnsafeMutableBufferPointer<UInt8>, width: Int, height: Int, stride: Int) {
        let diagonal = Float(2).squareRoot()
        let shift = Float(offset), radius = Float(halfWidth), slope = Float(sharpness)
        var field = [Float](repeating: .infinity, count: alpha.count)
        for y in 1...height {
            for x in 1...width {
                let i = y * stride + x
                let inside = alpha[i] >= 128
                if (alpha[i - 1] >= 128) != inside || (alpha[i + 1] >= 128) != inside ||
                   (alpha[i - stride] >= 128) != inside || (alpha[i + stride] >= 128) != inside {
                    field[i] = abs(Float(alpha[i]) / 255 - 0.5)
                } else {
                    field[i] = min(min(field[i - 1], field[i - stride]) + 1,
                                   min(field[i - stride - 1], field[i - stride + 1]) + diagonal)
                }
            }
        }
        for y in (1...height).reversed() {
            for x in (1...width).reversed() {
                let i = y * stride + x
                let distance = min(field[i], min(field[i + 1], field[i + stride]) + 1,
                                   min(field[i + stride - 1], field[i + stride + 1]) + diagonal)
                field[i] = distance
                let d = ((alpha[i] >= 128) != inverted ? distance : -distance) + shift
                let outer = min(1, max(0, (d + radius) * slope + 0.5))
                let inner = strokeOnly ? min(1, max(0, (d - radius) * slope + 0.5)) : 0
                alpha[i] = UInt8(((outer - inner) * 255).rounded())
            }
        }
    }
}
