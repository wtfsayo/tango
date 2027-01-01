import CoreImage
import PaperEngine
import PaperModel

extension LayerEffectsHost {
    /// Spec 8, layer effects. Diamond supplies the operands but not Apple's pixel math.
    /// CIColorMatrix works on straight colors in the chain's working color space.
    static func diamondColor(_ effect: LayerEffect, to image: CIImage, pixelsPerPoint: CGFloat) -> CIImage {
        if effect.filter == "DiamondLuminanceToAlpha" {
            // Fold coverage into RGB before the matrix unpremultiplies its input. The
            // resulting white mask has alpha = source alpha × linear Rec. 709 luminance.
            let zero = CIVector(x: 0, y: 0, z: 0, w: 0)
            return image.applyingFilter("CIColorClamp").premultiplyingAlpha().applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": zero, "inputGVector": zero, "inputBVector": zero,
                "inputAVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0),
            ])
        }

        // A missing or malformed color leaves the picture alone, like the neutral
        // defaults. Allow extended RGB but never send infinities to Core Image.
        guard case let .object(color) = effect.parameters["inputColor"],
              case let .number(r) = color["X"], case let .number(g) = color["Y"],
              case let .number(b) = color["Z"], case let .number(a) = color["W"],
              Float16(r).isFinite, Float16(g).isFinite, Float16(b).isFinite, a.isFinite else { return image }
        let alpha = min(max(a, 0), 1)
        if effect.filter == "DiamondMultiplyColor" {
            if r == 1, g == 1, b == 1, alpha == 1 { return image }
            return image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha),
            ])
        }

        // Add and Subtract use tint alpha as strength, not a change to the shape's
        // coverage. Even a fully opaque subtract color must not erase the layer.
        guard alpha > 0, r != 0 || g != 0 || b != 0 else { return image }
        let strength = effect.filter == "DiamondColorAdd" ? alpha : -alpha
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputBiasVector": CIVector(x: r * strength, y: g * strength, z: b * strength, w: 0),
        ])
    }
}
