import CoreText
import PaperEngine
import QuartzCore
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Imported text, drawn as Origami's DRTextLayer draws it (adapted from Meta Platforms’
/// DRTextLayer, Apache 2.0). The layer is the whole view, and the text sits where
/// DTTextBuilder's frame and the vertical alignment put it (`OrigamiTextLayout`), not
/// where CATextLayer would put its first line.
nonisolated final class OrigamiTextLayer: CALayer {
    enum Vertical { case top, middle, bottom }

    /// Origami's own strikethrough attribute. Core Text leaves it alone, and the layer
    /// draws the line itself.
    static let strikethrough = NSAttributedString.Key("DEStrikethroughStyleAttribute")

    private(set) var layout: OrigamiTextLayout?
    private(set) var alignment = NSTextAlignment.left
    private(set) var vertical = Vertical.top
    private var inputs: AnyHashable?

    override init() {
        super.init()
        needsDisplayOnBoundsChange = true
        // A new picture replaces the old one at once: a fade would show both.
        actions = ["contents": NSNull()]
    }

    override init(layer: Any) {
        super.init(layer: layer)
        guard let source = layer as? OrigamiTextLayer else { return }
        self.layout = source.layout
        self.alignment = source.alignment
        self.vertical = source.vertical
        self.inputs = source.inputs
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    /// Sets the text again, and draws it again, only when what it is made from has changed.
    func show(_ inputs: AnyHashable, alignment: NSTextAlignment, vertical: Vertical, layout: () -> OrigamiTextLayout) {
        guard inputs != self.inputs else { return }
        self.inputs = inputs
        self.alignment = alignment
        self.vertical = vertical
        self.layout = layout()
        setNeedsDisplay()
    }

    override func draw(in ctx: CGContext) {
        guard let layout else { return }
        let bounds = self.bounds
        let sizing = layout.layout(width: bounds.width, height: bounds.height)

        ctx.saveGState()
        ctx.setShouldSmoothFonts(false)
        ctx.textMatrix = .identity
        // DRTextLayer turns its y-down context (flipped contents, as Tango's and Origami's
        // roots are on the Mac, or iOS) over for Core Text. A y-up context already is.
        if ctx.ctm.d < 0 {
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
        }

        // `yOffsetForTextRendering`, and the part of the frame below the view.
        let multiplier: CGFloat = vertical == .middle ? 0.5 : vertical == .bottom ? 1 : 0
        let y = -(bounds.height - sizing.boundingRect.height) * multiplier - sizing.boundingRect.origin.y
        ctx.translateBy(x: 0, y: y - (sizing.sizingRect.height - bounds.height))

        ctx.saveGState()
        let x = switch alignment {
        case .right: bounds.maxX - sizing.sizingRect.maxX
        case .center: bounds.midX - sizing.sizingRect.midX
        default: bounds.minX - sizing.sizingRect.minX
        }
        ctx.translateBy(x: x, y: -sizing.sizingRect.origin.y)
        CTFrameDraw(sizing.frame, ctx)
        ctx.restoreGState()

        drawStrikethrough(sizing.frame, in: ctx)
        ctx.restoreGState()
    }

    /// DRTextLayer's `_drawStrikeThrough`, where the frame stands before it is moved to
    /// its alignment, as Origami draws it.
    private func drawStrikethrough(_ frame: CTFrame, in ctx: CGContext) {
        ctx.textPosition = .zero
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        let single = NSUnderlineStyle.single.rawValue, double = NSUnderlineStyle.double.rawValue

        for (index, line) in lines.enumerated() {
            // The typographic "ascent" here runs from the cap height to the descender.
            var ascent: CGFloat = 0, descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let lineOrigin = origins[index]
            let lineHeight = ascent - descent
            var offset: CGFloat = 0

            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil))
                let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
                let style = attributes[Self.strikethrough] as? Int ?? 0
                if style == single || style == double {
                    var box = CGRect(x: lineOrigin.x + offset, y: lineOrigin.y - descent, width: width, height: ascent)
                    // Image bounds are tighter than typographic ones; only their width is used.
                    var image = CTRunGetImageBounds(run, ctx, CFRange(location: 0, length: 0))
                    image.origin.x += lineOrigin.x
                    image.origin.y += lineOrigin.y
                    let leadingExtra = image.minX - box.minX
                    box.size.width = image.size.width + 2 * leadingExtra

                    guard let color = Self.color(attributes[.foregroundColor]) else { continue }
                    ctx.setStrokeColor(color)
                    var position = (box.size.height / 2 + box.minY).rounded()
                    // The line's width follows the font's size, not its weight.
                    let thickness = (lineHeight / 16).rounded()
                    position -= thickness / 2
                    if style == single {
                        ctx.move(to: CGPoint(x: box.origin.x, y: position))
                        ctx.addLine(to: CGPoint(x: box.origin.x + box.size.width, y: position))
                    } else {
                        ctx.move(to: CGPoint(x: box.origin.x, y: position - thickness))
                        ctx.addLine(to: CGPoint(x: box.origin.x + box.size.width, y: position - thickness))
                        ctx.move(to: CGPoint(x: box.origin.x, y: position + thickness))
                        ctx.addLine(to: CGPoint(x: box.origin.x + box.size.width, y: position + thickness))
                    }
                    ctx.setLineWidth(thickness)
                    ctx.strokePath()
                }
                offset += width
            }
        }
    }

    private static func color(_ value: Any?) -> CGColor? {
        #if canImport(AppKit)
        (value as? NSColor)?.cgColor
        #else
        (value as? UIColor)?.cgColor
        #endif
    }
}
