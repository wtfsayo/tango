import CoreGraphics
import QuartzCore

/// Keep the tiled bitmap in ordinary layer contents, so snapshots, masks and offscreen
/// rendering see the same pattern as the Viewer. A moving view needn't redraw the pattern.
nonisolated final class ImageLayer: CALayer {
    private var source: CGImage?
    private var sourceScale: CGFloat = 0
    private var size: CGSize = .zero
    private var density: CGFloat = 0

    func clearTile() { source = nil }

    func tile(_ image: CGImage, scale: CGFloat) {
        guard image !== source || scale != sourceScale || size != bounds.size || density != contentsScale else { return }
        source = image
        sourceScale = scale
        size = bounds.size
        density = contentsScale
        contentsGravity = .resize
        contents = nil
        guard size.width > 0, size.height > 0 else { return }

        // DRViewRenderer divides pixel dimensions by the picture's scale, not the
        // display's. Bound the backing bitmap independently of that point-space period.
        let tile = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let rasterScale = min(density, 4096 / max(size.width, size.height))
        let width = (size.width * rasterScale).rounded(.up), height = (size.height * rasterScale).rounded(.up)
        guard tile.width.isFinite, tile.height.isFinite, width >= 1, height >= 1, width <= 4096, height <= 4096,
              let context = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.scaleBy(x: width / size.width, y: height / size.height)
        // A bitmap context is y-up. Leave any partial row at the bottom of the view.
        context.draw(image, in: CGRect(x: 0, y: size.height - tile.height, width: tile.width, height: tile.height), byTiling: true)
        contents = context.makeImage()
    }
}
