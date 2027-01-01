import Foundation
import Lottie
import PaperEngine
import QuartzCore

/// The prototype owns time. Lottie draws the requested frame without starting a second clock.
package final class LottieSurface {
    private let animation: LottieAnimation
    private let layer: LottieAnimationLayer
    let data: Data
    var duration: Double { animation.duration }

    private static func decode(_ data: Data) -> LottieAnimation? {
        guard data.count <= OrigamiLottie.byteLimit,
              let animation = try? LottieAnimation.from(data: data),
              animation.duration.isFinite, animation.duration > 0, animation.framerate > 0,
              (1...16384).contains(animation.bounds.width), (1...16384).contains(animation.bounds.height)
        else { return nil }
        return animation
    }

    package static func canPlay(_ data: Data) -> Bool { decode(data) != nil }

    init?(_ data: Data, in parent: CALayer) {
        guard let animation = Self.decode(data) else { return nil }
        self.data = data
        self.animation = animation
        layer = LottieAnimationLayer(animation: animation, configuration: LottieConfiguration(renderingEngine: .mainThread))
        // Without LottieAnimationView, the root composition is centred at (0, 0).
        layer.animationLayer?.frame = animation.bounds
        parent.addSublayer(layer)
    }

    func show(time: Double, resourceDuration: Double?, bounds: CGRect, gravity: CALayerContentsGravity, scale: CGFloat) {
        let x = bounds.width / animation.bounds.width, y = bounds.height / animation.bounds.height
        let zoom = gravity == .resizeAspect ? min(x, y) : max(x, y)
        layer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        layer.setAffineTransform(gravity == .resize ? CGAffineTransform(scaleX: x, y: y) : CGAffineTransform(scaleX: zoom, y: zoom))
        layer.screenScale = scale
        layer.currentProgress = min(1, max(0, time / (resourceDuration ?? duration)))
        layer.forceDisplayUpdate()
    }

    func remove() { layer.removeFromSuperlayer() }
}
