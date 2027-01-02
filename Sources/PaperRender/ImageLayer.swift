import CoreGraphics
import QuartzCore

/// Keep the tiled bitmap in ordinary layer contents, so snapshots, masks and offscreen
/// rendering see the same pattern as the Viewer. A moving view needn't redraw the pattern.
/// An imported Image view's animated GIF plays here, over its still picture.
nonisolated final class ImageLayer: CALayer {
    private var source: CGImage?
    private var sourceScale: CGFloat = 0
    private var size: CGSize = .zero
    private var density: CGFloat = 0

    func clearTile() { source = nil }

    func tile(_ image: CGImage, scale: CGFloat, displayScale: CGFloat) {
        // Origami plays a picture's frames only outside Tile (DRViewRenderer.mm:1131).
        stopAnimating()
        guard image !== source || scale != sourceScale || size != bounds.size || density != displayScale else { return }
        source = image
        sourceScale = scale
        size = bounds.size
        density = displayScale
        contentsGravity = .resize
        contents = nil
        guard size.width > 0, size.height > 0 else { return }

        // The asset scale sets the repeat period. Draw the pattern at display density
        // so a snapshot doesn't resample the whole bitmap across tile boundaries.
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

    // MARK: Animated GIF

    /// The key Origami plays a picture's frames under (DRViewRenderer.mm:1131).
    static let animationKey = "contents"
    /// The frames shown over the still picture, if any.
    private(set) var animated: AnimatedImage?
    /// The layer time at which the loop playing now began, or would have, had it played
    /// from its first frame.
    private var origin: CFTimeInterval = 0
    /// How far into the loop it is, while held still; nil while Core Animation plays it.
    private(set) var heldPhase: Double?
    /// Reads the time the frames play by; tests give their own.
    package var clock: () -> CFTimeInterval = { CACurrentMediaTime() }

    private var now: CFTimeInterval { convertTime(clock(), from: nil) }

    /// Puts `image`'s frames over the still picture the renderer has just given `contents`.
    /// Playing, Core Animation runs them, added once: later frames of the prototype leave
    /// the loop where it is, as Origami adds the animation only in its cacheable path so it
    /// is not reset to frame 0 each frame. Held, the frame the loop had reached is shown as
    /// the contents (the still, on the first frame), and playing again goes on from there.
    /// Other frames, other bytes or another picture start from the first frame.
    func animate(_ image: AnimatedImage?, playing: Bool) {
        guard let image else { return stopAnimating() }
        if image !== animated {
            removeAnimation(forKey: Self.animationKey)
            animated = image
            heldPhase = 0
        }
        if playing {
            if let phase = heldPhase {
                origin = now - phase
                heldPhase = nil
                add(image.animation(beginTime: origin), forKey: Self.animationKey)
            } else if animation(forKey: Self.animationKey) == nil {
                // Taken off by someone else: it goes on where the loop is now.
                add(image.animation(beginTime: origin), forKey: Self.animationKey)
            }
        } else {
            if heldPhase == nil {
                heldPhase = image.phase(after: now - origin)
                removeAnimation(forKey: Self.animationKey)
            }
            let frame = image.frame(at: heldPhase ?? 0)
            if frame > 0 { contents = image.frames[frame] }
        }
    }

    /// Takes the frames off and leaves the still picture.
    func stopAnimating() {
        guard animated != nil else { return }
        removeAnimation(forKey: Self.animationKey)
        animated = nil
        heldPhase = nil
    }

    /// The prototype started over: the frames do too, from the first, playing or held.
    func restartAnimation() {
        guard let image = animated else { return }
        if heldPhase != nil {
            heldPhase = 0
            contents = image.frames[0]
        } else {
            origin = now
            removeAnimation(forKey: Self.animationKey)
            add(image.animation(beginTime: origin), forKey: Self.animationKey)
        }
    }
}
