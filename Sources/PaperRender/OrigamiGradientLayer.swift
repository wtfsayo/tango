import CoreGraphics
import Foundation
import PaperEngine
import PaperModel
import QuartzCore

/// A view's gradient, drawn where its fill would be, as Origami's DRGradientLayer draws a
/// gradient color (adapted from Meta Platforms’ DRGradientLayer and DRRadialGradientLayer,
/// Apache 2.0). It draws in the view's own coordinates, so Start and End are fractions of
/// its size with y down, as the view's children are placed.
nonisolated final class OrigamiGradientLayer: CALayer {
    private(set) var gradient: LayerGradient?

    override init() {
        super.init()
        needsDisplayOnBoundsChange = true
        // A new picture replaces the old one at once: a fade would show both.
        actions = ["contents": NSNull()]
    }

    override init(layer: Any) {
        super.init(layer: layer)
        gradient = (layer as? OrigamiGradientLayer)?.gradient
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    /// Draws it again only when the gradient has changed.
    func show(_ gradient: LayerGradient) {
        guard gradient != self.gradient else { return }
        self.gradient = gradient
        setNeedsDisplay()
    }

    override func draw(in ctx: CGContext) {
        guard let gradient, gradient.isGradient, bounds.width > 0, bounds.height > 0 else { return }
        func finite(_ value: Double, or fallback: Double = 0) -> CGFloat { CGFloat(value.isFinite ? value : fallback) }
        // The stops as they come, unsorted and unclamped, as CAGradientLayer takes them.
        let locations = gradient.stops.map { finite($0.position) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let colors = CGGradient(colorsSpace: space, colors: gradient.stops.map(\.color.cgColor) as CFArray, locations: locations)
        else { return }
        func place(_ point: Point2) -> CGPoint {
            CGPoint(x: bounds.minX + bounds.width * finite(point.x), y: bounds.minY + bounds.height * finite(point.y))
        }
        let start = place(gradient.start), end = place(gradient.end)
        // With no distance between the ends nothing would be drawn. DRRadialGradientLayer
        // fills with the last color instead, so a shrinking gradient never vanishes.
        guard start != end else {
            ctx.setFillColor(gradient.stops[gradient.stops.count - 1].color.cgColor)
            ctx.fill(bounds)
            return
        }
        switch gradient.shape {
        case .linear:
            // CAGradientLayer's axial gradient: both end colors continue flat past the ends.
            ctx.drawLinearGradient(colors, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        case .radial:
            ctx.saveGState()
            let ratio = finite(gradient.ratio, or: 1)
            if ratio != 1 {
                // The radius along Start→End stays; the extent across it is scaled by Ratio.
                let angle = atan2(end.y - start.y, end.x - start.x)
                ctx.translateBy(x: start.x, y: start.y)
                ctx.rotate(by: angle)
                ctx.scaleBy(x: 1, y: ratio)
                ctx.rotate(by: -angle)
                ctx.translateBy(x: -start.x, y: -start.y)
            }
            ctx.drawRadialGradient(colors, startCenter: start, startRadius: 0, endCenter: start,
                                   endRadius: hypot(end.x - start.x, end.y - start.y), options: [.drawsAfterEndLocation])
            ctx.restoreGState()
        }
    }
}

extension ResolvedLayer {
    /// The gradient a view paints in place of its fill: on a view, an ellipse or a screen,
    /// not on a shader's view, whose fill goes into its picture.
    var fillGradient: LayerGradient? {
        guard kind == .view || kind == .ellipse || kind == .screen, shader == nil, hasValue(.gradient) else { return nil }
        return LayerGradient(value(.gradient))
    }

    /// The color a view's fill is drawn with: the fill, or with a gradient what it leaves of
    /// one: clear under a gradient of two stops or more, otherwise its first color (Origami's
    /// `getFirstColor`, clear with no stops).
    var paintedFill: ColorValue {
        guard let gradient = fillGradient else { return value(.fill).colorValue }
        return gradient.isGradient ? .clear : gradient.firstColor
    }
}
