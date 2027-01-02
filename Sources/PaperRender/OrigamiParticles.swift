import Accelerate
import CoreGraphics
import Foundation
import QuartzCore
import PaperModel

/// Draws an imported Origami Particle System into one image layer, under the views inside
/// the emitter's view. The picture is a deterministic function of the settings and time, so
/// scrubbing, pausing and editing the controls redraws the same particles.
final class OrigamiParticleSurface {
    /// Placed in the emitter view's layer; its frame is the part of the emitter's local
    /// space the picture covers.
    let display = CALayer()
    private struct Key: Equatable {
        var settings: OrigamiParticleSettings
        var time: Double
        var rect: CGRect
        var scale: CGFloat
    }
    private var lastKey: Key?
    private var lastImage: CGImage?

    init() {
        display.anchorPoint = .zero
        display.contentsGravity = .resize
        display.masksToBounds = false
        display.isOpaque = false
        display.backgroundColor = nil
    }

    /// Draws every living particle at `time`. `visible` is the part of the emitter's local
    /// space on screen, when known; nil draws the particles' own extent (for headless use).
    func draw(settings: OrigamiParticleSettings, time: Double, visible: CGRect?, scale: CGFloat, image: CGImage?, imageName: String) {
        // An image that is named but not loaded yet gives the emitter no sprite, as in Origami.
        if !imageName.isEmpty, image == nil {
            clear()
            return
        }
        let particles = settings.particles(at: time)
        // DRViewRenderer's defaultParticleImage fills (0, 0, 20, 20) in a 40 × 40
        // Quartz bitmap. In the viewer's y-down space the dot is at bottom left.
        let sprite = image.map { CGRect(x: -Double($0.width) / 2, y: -Double($0.height) / 2,
                                        width: Double($0.width), height: Double($0.height)) }
            ?? CGRect(x: -20, y: 0, width: 20, height: 20)
        func frame(_ particle: OrigamiParticle) -> CGRect {
            let scale = particle.scale
            return CGRect(x: particle.position.x + sprite.minX * scale, y: particle.position.y + sprite.minY * scale,
                          width: sprite.width * scale, height: sprite.height * scale)
        }
        var minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity
        var drawn = false
        for particle in particles {
            guard particle.scale.isFinite, particle.scale > 0, particle.color.alpha.isFinite, particle.color.alpha > 0,
                  particle.position.x.isFinite, particle.position.y.isFinite else { continue }
            let bounds = frame(particle)
            minX = min(minX, bounds.minX)
            minY = min(minY, bounds.minY)
            maxX = max(maxX, bounds.maxX)
            maxY = max(maxY, bounds.maxY)
            drawn = true
        }
        guard drawn else {
            clear()
            return
        }
        var rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -1, dy: -1)
        if let visible {
            let screen = visible.standardized
            guard screen.width > 0, screen.height > 0 else {
                clear()
                return
            }
            rect = rect.intersection(screen)
        }
        guard !rect.isNull, rect.width > 0, rect.height > 0,
              rect.origin.x.isFinite, rect.origin.y.isFinite, rect.width.isFinite, rect.height.isFinite else {
            clear()
            return
        }
        let requested = scale.isFinite && scale > 0 ? scale : 1
        var pixelScale = min(max(requested, 0.25), 4)
        let longest = max(rect.width, rect.height)
        if longest > 0, longest * pixelScale > 4096 { pixelScale = 4096 / longest }
        let width = Int((rect.width * pixelScale).rounded(.up))
        let height = Int((rect.height * pixelScale).rounded(.up))
        guard width >= 1, height >= 1, width <= 4096, height <= 4096 else {
            clear()
            return
        }
        let key = Key(settings: settings, time: time, rect: rect, scale: pixelScale)
        if key == lastKey, image === lastImage, display.contents != nil { return }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            clear()
            return
        }
        // From here on y grows downward, as in the layer tree.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: pixelScale, y: -pixelScale)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        var tints: [UInt32: CGImage] = [:]
        for particle in particles {
            guard particle.scale.isFinite, particle.scale > 0, particle.position.x.isFinite, particle.position.y.isFinite else { continue }
            let color = Self.clamped(particle.color)
            guard color.alpha > 0 else { continue }
            let bounds = frame(particle)
            guard bounds.intersects(rect) else { continue }
            if let image {
                guard let tinted = Self.tinted(image, color: color, cache: &tints) else { continue }
                context.saveGState()
                context.setAlpha(color.alpha)
                context.translateBy(x: bounds.minX, y: bounds.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(tinted, in: CGRect(origin: .zero, size: bounds.size))
                context.restoreGState()
            } else {
                context.setFillColor(color.cgColor)
                context.fillEllipse(in: bounds)
            }
        }
        guard let picture = context.makeImage() else {
            clear()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        display.frame = rect
        display.contents = picture
        display.contentsScale = 1
        CATransaction.commit()
        lastKey = key
        lastImage = image
    }

    private func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        display.contents = nil
        display.frame = .zero
        CATransaction.commit()
        lastKey = nil
        lastImage = nil
    }

    private static func clamped(_ color: ColorValue) -> ColorValue {
        func component(_ value: Double, _ fallback: Double) -> Double {
            value.isFinite ? min(max(value, 0), 1) : fallback
        }
        return ColorValue(
            red: component(color.red, 0), green: component(color.green, 0), blue: component(color.blue, 0),
            alpha: component(color.alpha, 0)
        )
    }

    private static func tintKey(_ color: ColorValue) -> UInt32 {
        func byte(_ value: Double) -> UInt32 { UInt32((min(max(value, 0), 1) * 255).rounded()) }
        return byte(color.red) << 16 | byte(color.green) << 8 | byte(color.blue)
    }

    /// The sprite multiplied by a particle's tint, kept for the other particles of this frame.
    private static func tinted(_ image: CGImage, color: ColorValue, cache: inout [UInt32: CGImage]) -> CGImage? {
        let key = tintKey(color)
        if key == 0xffffff { return image }
        if let cached = cache[key] { return cached }
        let width = image.width, height = image.height
        guard width > 0, height > 0, width <= 4096, height <= 4096,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        let area = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(image, in: area)
        // CAEmitterCell.color modulates the sprite, not just its silhouette. Scale
        // premultiplied RGB in place; the draw carries the particle's own opacity.
        var source = vImage_Buffer(data: context.data, height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: context.bytesPerRow)
        var destination = source
        let matrix: [Int16] = [
            Int16(key >> 16), 0, 0, 0,
            0, Int16((key >> 8) & 255), 0, 0,
            0, 0, Int16(key & 255), 0,
            0, 0, 0, 255,
        ]
        guard vImageMatrixMultiply_ARGB8888(&source, &destination, matrix, 255, nil, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError,
              let result = context.makeImage() else { return nil }
        // A long colour ramp can otherwise retain thousands of full-size images.
        if (cache.count + 1) * context.bytesPerRow * height <= 16 * 1024 * 1024 { cache[key] = result }
        return result
    }
}
