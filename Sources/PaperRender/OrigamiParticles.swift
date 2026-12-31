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
        var imageName: String
    }
    private var lastKey: Key?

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
        let sprite = image.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 20, height: 20)
        let radius = max(sprite.width, sprite.height) * 0.5
        var minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity
        var drawn = false
        for particle in particles {
            guard particle.scale.isFinite, particle.scale > 0, particle.color.alpha.isFinite, particle.color.alpha > 0,
                  particle.position.x.isFinite, particle.position.y.isFinite else { continue }
            let reach = Double(radius) * particle.scale
            minX = min(minX, particle.position.x - reach)
            minY = min(minY, particle.position.y - reach)
            maxX = max(maxX, particle.position.x + reach)
            maxY = max(maxY, particle.position.y + reach)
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
        let key = Key(settings: settings, time: time, rect: rect, scale: pixelScale, imageName: imageName)
        if key == lastKey, display.contents != nil { return }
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
            let center = CGPoint(x: particle.position.x, y: particle.position.y)
            if let image {
                guard let tinted = Self.tinted(image, color: color, cache: &tints) else { continue }
                let w = CGFloat(image.width) * CGFloat(particle.scale)
                let h = CGFloat(image.height) * CGFloat(particle.scale)
                guard w > 0, h > 0, w.isFinite, h.isFinite else { continue }
                context.saveGState()
                context.translateBy(x: center.x, y: center.y + h / 2)
                context.scaleBy(x: 1, y: -1)
                context.draw(tinted, in: CGRect(x: -w / 2, y: 0, width: w, height: h))
                context.restoreGState()
            } else {
                let diameter = 20 * CGFloat(particle.scale)
                guard diameter > 0, diameter.isFinite else { continue }
                context.setFillColor(color.cgColor)
                context.fillEllipse(in: CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter))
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
    }

    private func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        display.contents = nil
        display.frame = .zero
        CATransaction.commit()
        lastKey = nil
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
        return byte(color.red) << 24 | byte(color.green) << 16 | byte(color.blue) << 8 | byte(color.alpha)
    }

    /// The sprite multiplied by a particle's tint, kept for the other particles of this frame.
    private static func tinted(_ image: CGImage, color: ColorValue, cache: inout [UInt32: CGImage]) -> CGImage? {
        let key = tintKey(color)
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
        context.setBlendMode(.sourceIn)
        context.setFillColor(color.cgColor)
        context.fill(area)
        guard let result = context.makeImage() else { return nil }
        cache[key] = result
        return result
    }
}
