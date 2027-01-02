import CoreGraphics
import Foundation
import QuartzCore
import Testing
import PaperModel
import PaperEngine
@testable import PaperRender

/// A view's Gradient, drawn as Origami's DRGradientLayer and DRRadialGradientLayer draw a
/// gradient color: every stop, Start and End as fractions of the view with y down, a radial
/// radius in points with Ratio across the Start–End line, and the view's shape kept.
@Suite struct OrigamiGradientRenderingTests {
    private static let red = ColorValue(red: 1, green: 0, blue: 0)
    private static let green = ColorValue(red: 0, green: 1, blue: 0)
    private static let blue = ColorValue(red: 0, green: 0, blue: 1)

    private func stops(_ colors: [ColorValue], at positions: [Double]) -> [LayerGradient.Stop] {
        zip(positions, colors).map { LayerGradient.Stop(position: $0, color: $1) }
    }

    private func view(_ kind: LayerKind = .view, width: Double, height: Double, gradient: LayerGradient?,
                      extra: [LayerProperty: Value] = [:]) -> Layer {
        var properties: [LayerProperty: Value] = [.size: .size(Size2(width: width, height: height)), .fill: .color(Self.red)]
        if let gradient { properties[.gradient] = gradient.value }
        properties.merge(extra) { _, new in new }
        return Layer(kind: kind, properties: properties)
    }

    /// Renders `child` on a blue screen of its size and returns the picture.
    private func picture(_ child: Layer, renderer: LayerRenderer = LayerRenderer()) throws -> CGImage {
        let size = child.value(.size).sizeValue
        var root = Layer(kind: .screen, properties: [.fill: .color(Self.blue)], children: [child])
        root.set(.size, .size(size))
        renderer.contentsScale = 1
        renderer.render(ResolvedLayer(root))
        return try #require(renderer.snapshot(layer: root.id))
    }

    /// The pixel at (x, y) from the top-left, as OrigamiCornerRenderingTests reads one.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (red: Int, green: Int, blue: Int) {
        let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        context.translateBy(x: CGFloat(-x), y: CGFloat(-y))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = context.data!.bindMemory(to: UInt8.self, capacity: 4)
        return (Int(data[2]), Int(data[1]), Int(data[0]))
    }

    /// Three stops: the middle one, not just the first, is drawn where it is.
    @Test func linearDrawsEveryStopAlongStartToEnd() throws {
        let gradient = LayerGradient(shape: .linear, stops: stops([Self.red, Self.green, Self.blue], at: [0, 0.5, 1]),
                                     start: Point2(x: 0, y: 0.5), end: Point2(x: 1, y: 0.5))
        let image = try picture(view(width: 100, height: 20, gradient: gradient))
        let left = pixel(image, 1, 10), middle = pixel(image, 50, 10), right = pixel(image, 98, 10)
        #expect(left.red > 220 && left.green < 40 && left.blue < 40, "\(left)")
        #expect(middle.green > 220 && middle.red < 40 && middle.blue < 40, "\(middle)")
        #expect(right.blue > 220 && right.red < 40 && right.green < 40, "\(right)")
        // A quarter of the way, halfway from red to green.
        let quarter = pixel(image, 25, 10)
        #expect((90...170).contains(quarter.red) && (90...170).contains(quarter.green) && quarter.blue < 40, "\(quarter)")
    }

    /// Start (0.5, 0) to End (0.5, 1), the Gradient Fill layer's default: black at the top.
    @Test func positionsRunDownTheView() throws {
        let gradient = LayerGradient.origamiFill(type: 0, start: Point2(x: 0.5, y: 0), end: Point2(x: 0.5, y: 1),
                                                 startColor: .black, endColor: .white)
        let image = try picture(view(width: 60, height: 100, gradient: gradient))
        let top = pixel(image, 30, 1), bottom = pixel(image, 30, 98)
        #expect(top.red < 20 && top.green < 20 && top.blue < 20, "\(top)")
        #expect(bottom.red > 235 && bottom.green > 235 && bottom.blue > 235, "\(bottom)")
        // Past either end the end colors continue flat, as CAGradientLayer's do.
        let short = LayerGradient.origamiFill(type: 0, start: Point2(x: 0, y: 0.25), end: Point2(x: 0, y: 0.75),
                                              startColor: Self.red, endColor: Self.green)
        let flat = try picture(view(width: 60, height: 100, gradient: short))
        #expect(pixel(flat, 30, 10).red > 220 && pixel(flat, 30, 10).green < 40)
        #expect(pixel(flat, 30, 90).green > 220 && pixel(flat, 30, 90).red < 40)
    }

    /// The radius is the distance from Start to End in points; Ratio 0.5 halves the extent
    /// across that line and keeps it along the line. Past the radius is the last color.
    @Test(arguments: [1.0, 0.5])
    func radialRadiusAndRatio(ratio: Double) throws {
        let gradient = LayerGradient(shape: .radial, stops: stops([.white, .black], at: [0, 1]),
                                     start: Point2(x: 0.5, y: 0.5), end: Point2(x: 1, y: 0.5), ratio: ratio)
        let image = try picture(view(width: 100, height: 100, gradient: gradient))
        let centre = pixel(image, 50, 50)
        #expect(centre.red > 235 && centre.green > 235 && centre.blue > 235, "\(centre)")
        // 35.5 points along the line: 71% of the way, whatever the ratio.
        let along = pixel(image, 85, 50)
        #expect((40...110).contains(along.red) && abs(along.red - along.blue) <= 3, "\(along)")
        // 35.5 points across it: the same grey for a circle, beyond the squashed edge otherwise.
        let across = pixel(image, 50, 85)
        if ratio == 1 {
            #expect(abs(across.red - along.red) <= 2, "\(across) \(along)")
        } else {
            #expect(across.red < 10 && across.green < 10 && across.blue < 10, "\(across)")
        }
        // The corners are past the radius.
        let corner = pixel(image, 2, 2)
        #expect(corner.red < 10 && corner.blue < 10, "\(corner)")
    }

    /// With Start and End equal nothing is in between; the view is the last color, not clear.
    @Test func radialWithEqualEndsIsItsLastColor() throws {
        let gradient = LayerGradient(shape: .radial, stops: stops([Self.red, Self.green], at: [0, 1]),
                                     start: Point2(x: 0.5, y: 0.5), end: Point2(x: 0.5, y: 0.5))
        let image = try picture(view(width: 40, height: 40, gradient: gradient))
        for (x, y) in [(20, 20), (1, 1), (38, 38)] {
            let color = pixel(image, x, y)
            #expect(color.green > 220 && color.red < 40 && color.blue < 40, "(\(x), \(y)) \(color)")
        }
    }

    /// One stop paints its color and none paints nothing, as Origami's renderer does with
    /// fewer than two; the view's own fill is not drawn either way.
    @Test func fewerThanTwoStopsPaintOneColor() throws {
        let one = LayerGradient(shape: .linear, stops: stops([Self.green], at: [0.3]), start: .zero, end: Point2(x: 1, y: 1))
        let solid = pixel(try picture(view(width: 20, height: 20, gradient: one)), 10, 10)
        #expect(solid.green > 220 && solid.red < 40 && solid.blue < 40, "\(solid)")
        let none = LayerGradient(shape: .linear, stops: [], start: .zero, end: Point2(x: 1, y: 1))
        let clear = pixel(try picture(view(width: 20, height: 20, gradient: none)), 10, 10)
        #expect(clear.blue > 220 && clear.red < 40 && clear.green < 40, "\(clear)")
    }

    /// The gradient fills the view's shape: round corners, an imported rectangle's path and
    /// an ellipse leave the screen showing outside them.
    @Test func theGradientKeepsTheViewShape() throws {
        let gradient = LayerGradient(shape: .linear, stops: stops([Self.red, Self.red], at: [0, 1]),
                                     start: .zero, end: Point2(x: 1, y: 1))
        var rectangle = view(width: 80, height: 60, gradient: gradient, extra: [.cornerRadius: .number(20)])
        rectangle.origamiRectangle = true
        rectangle.origamiTransform = true
        let shapes = [view(width: 80, height: 60, gradient: gradient, extra: [.cornerRadius: .number(20)]),
                      rectangle, view(.ellipse, width: 80, height: 60, gradient: gradient)]
        for shape in shapes {
            let image = try picture(shape)
            let corner = pixel(image, 1, 1), middle = pixel(image, 40, 30)
            #expect(corner.blue > 220 && corner.red < 40, "\(shape.kind) corner \(corner)")
            #expect(middle.red > 220 && middle.blue < 40, "\(shape.kind) middle \(middle)")
        }
    }

    @Test(arguments: [LayerKind.view, .ellipse])
    func strokeOverGradientFillSurvivesTransparentFirstStopAndReturnsToSolid(_ kind: LayerKind) throws {
        let fill = LayerGradient(shape: .linear, stops: stops([Self.red, Self.blue], at: [0, 1]),
                                 start: .zero, end: Point2(x: 1, y: 0))
        var stroke = LayerGradient(shape: .linear, stops: stops([.clear, Self.green], at: [0.25, 0.75]),
                                   start: .zero, end: Point2(x: 1, y: 0))
        var child = view(kind, width: 100, height: 60, gradient: fill, extra: [
            .strokeColor: .color(.white), .strokeWidth: .number(12), .strokeGradient: stroke.value,
        ])
        child.origamiBorderPosition = .center
        let renderer = LayerRenderer()
        let image = try picture(child, renderer: renderer)
        let left = pixel(image, 2, 30), right = pixel(image, 97, 30), middle = pixel(image, 50, 30)
        #expect(left.red > 220 && left.green < 30 && left.blue < 30)
        #expect(right.green > 220 && right.red < 30 && right.blue < 30)
        #expect(middle.red > 90 && middle.blue > 90 && middle.green < 30)

        let layer = try #require(renderer.layer(for: child.id))
        let border = try #require(layer.sublayers?.last as? CAShapeLayer)
        let paint = try #require(border.sublayers?.first as? OrigamiGradientLayer)
        let mask = try #require(paint.mask as? CAShapeLayer)
        #expect(paint.frame == CGRect(x: -18, y: -18, width: 136, height: 96))
        #expect(mask.path?.boundingBoxOfPath == CGRect(x: 18, y: 18, width: 100, height: 60))
        stroke.shape = .radial
        stroke.start = Point2(x: 0.5, y: 0.5)
        stroke.end = Point2(x: 0.7, y: 0.5)
        child.set(.strokeGradient, stroke.value)
        child.set(.lineJoin, .number(1))
        let radial = try picture(child, renderer: renderer)
        #expect(pixel(radial, 2, 30).green > 220)
        #expect(paint.superlayer === border && paint.mask === mask)
        #expect(paint.frame == CGRect(x: -6, y: -6, width: 112, height: 72))

        stroke.stops = stops([Self.red], at: [0])
        child.set(.strokeGradient, stroke.value)
        let one = try picture(child, renderer: renderer)
        #expect(pixel(one, 97, 30).red > 220)
        #expect(paint.superlayer == nil)
        stroke.stops = []
        child.set(.strokeGradient, stroke.value)
        let empty = try picture(child, renderer: renderer)
        #expect(pixel(empty, 97, 30).blue > 220 && pixel(empty, 97, 30).red < 30)
        child.set(.strokeGradient, .object([:]))
        let solid = try picture(child, renderer: renderer)
        let edge = pixel(solid, 97, 30)
        #expect(edge.red > 220 && edge.green > 220 && edge.blue > 220)
        child.set(.strokeWidth, .number(0))
        let cleared = try picture(child, renderer: renderer)
        #expect(pixel(cleared, 97, 30).red < 30)
        #expect(layer.sublayers?.count == 1 && layer.sublayers?.first is OrigamiGradientLayer)
    }

    @Test func nativeBorderReturnsWhenGradientIsRemoved() throws {
        let renderer = LayerRenderer()
        let gradient = LayerGradient(shape: .linear, stops: stops([Self.green, Self.blue], at: [0.2, 0.8]),
                                     start: .zero, end: Point2(x: 1, y: 0))
        var card = view(width: 80, height: 50, gradient: nil, extra: [
            .strokeWidth: .number(8), .strokeColor: .color(.black), .strokeGradient: gradient.value,
        ])
        let painted = try picture(card, renderer: renderer)
        #expect(pixel(painted, 6, 25).green > 220)
        #expect(pixel(painted, 73, 25).blue > 220)
        #expect(pixel(painted, 10, 25).red > 220)
        let layer = try #require(renderer.layer(for: card.id))
        #expect(layer.borderWidth == 0)
        card.properties[.strokeGradient] = nil
        let restored = try picture(card, renderer: renderer)
        #expect(layer.borderWidth == 8 && layer.sublayers?.isEmpty != false)
        let edge = pixel(restored, 6, 25)
        #expect(edge.red < 30 && edge.green < 30 && edge.blue < 30)
    }

    @Test func customStrokeFollowsTrimAndMovesAboveTheFill() throws {
        let gradient = LayerGradient(shape: .linear, stops: stops([Self.green, Self.blue], at: [0, 1]),
                                     start: .zero, end: Point2(x: 1, y: 0))
        var shape = view(width: 100, height: 60, gradient: nil, extra: [
            .shapePath: .array([
                .object(["op": .text("move"), "position": .point(Point2(x: 10, y: 15))]),
                .object(["op": .text("line"), "position": .point(Point2(x: 90, y: 15))]),
                .object(["op": .text("line"), "position": .point(Point2(x: 90, y: 45))]),
                .object(["op": .text("line"), "position": .point(Point2(x: 10, y: 45))]),
                .object(["op": .text("close")]),
            ]),
            .fitShape: .bool(false), .strokeGradient: gradient.value, .strokeWidth: .number(8),
            .lineCap: .number(2), .lineJoin: .number(2), .strokeStart: .number(0.1), .strokeEnd: .number(0.25),
        ])
        let renderer = LayerRenderer()
        let trimmed = try picture(shape, renderer: renderer)
        #expect(pixel(trimmed, 44, 16).green > 100)
        #expect(pixel(trimmed, 78, 16).red > 220)
        let main = try #require(renderer.layer(for: shape.id) as? CAShapeLayer)
        let paint = try #require(main.sublayers?.last as? OrigamiGradientLayer)
        let mask = try #require(paint.mask as? CAShapeLayer)
        #expect(mask.lineCap == .square && mask.lineJoin == .bevel)
        #expect(mask.strokeStart == 0.1 && mask.strokeEnd == 0.25)
        #expect(mask.path?.boundingBoxOfPath == CGRect(x: 14, y: 19, width: 80, height: 30))

        shape.set(.gradient, LayerGradient(shape: .linear, stops: stops([.white, Self.red], at: [0, 1]),
                                           start: .zero, end: Point2(x: 1, y: 0)).value)
        shape.set(.strokeEnd, .number(1))
        let filled = try picture(shape, renderer: renderer)
        #expect(pixel(filled, 78, 16).blue > 150 && pixel(filled, 78, 16).red < 30)
        #expect(paint.superlayer?.superlayer === main)
        #expect(mask.strokeEnd == 1)
        renderer.render(ResolvedLayer(Layer(kind: .screen)))
        #expect(paint.superlayer == nil)
    }

    @Test func clippedContentLeavesRoomForOutsideStrokeAndInsideWidthIsLimited() throws {
        let gradient = LayerGradient(shape: .linear, stops: stops([Self.green, Self.red], at: [0.3, 0.7]),
                                     start: .zero, end: Point2(x: 1, y: 0))
        var card = view(width: 60, height: 40, gradient: nil, extra: [
            .position: .point(Point2(x: 20, y: 20)), .clips: .bool(true),
            .lineJoin: .number(2), .strokeWidth: .number(8), .strokeGradient: gradient.value,
        ])
        card.origamiBorderPosition = .outside
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        func draw() throws -> CGImage {
            var screen = view(.screen, width: 100, height: 80, gradient: nil, extra: [.fill: .color(Self.blue)])
            screen.children = [card]
            renderer.render(ResolvedLayer(screen))
            return try #require(renderer.snapshot(layer: screen.id))
        }
        let outside = try draw()
        #expect(pixel(outside, 11, 40).blue > 220)
        #expect(pixel(outside, 14, 40).green > 220)
        #expect(pixel(outside, 21, 40).red > 220)
        let layer = try #require(renderer.layer(for: card.id))
        let paint = try #require(layer.sublayers?.last?.sublayers?.first as? OrigamiGradientLayer)
        #expect(paint.frame == CGRect(x: -8, y: -8, width: 76, height: 56))
        card.origamiBorderPosition = .inside
        card.set(.strokeWidth, .number(32))
        let inside = try draw()
        #expect(pixel(inside, 14, 40).blue > 220)
        #expect(pixel(inside, 21, 40).green > 220)
        let mask = try #require(paint.mask as? CAShapeLayer)
        #expect(mask.lineJoin == .miter && mask.lineWidth == 20)
        #expect(paint.frame == CGRect(x: -20, y: -20, width: 100, height: 80))
        #expect(mask.path?.boundingBoxOfPath == CGRect(x: 30, y: 30, width: 40, height: 20))
    }

    /// A view without a gradient draws its fill exactly as before, and dropping a gradient
    /// gives the fill back.
    @Test func withoutAGradientTheFillIsUnchanged() throws {
        let renderer = LayerRenderer()
        let gradient = LayerGradient(shape: .linear, stops: stops([Self.green, Self.blue], at: [0, 1]), start: .zero, end: Point2(x: 1, y: 0))
        var shape = view(width: 50, height: 50, gradient: gradient)
        _ = try picture(shape, renderer: renderer)
        let layer = try #require(renderer.layer(for: shape.id))
        #expect(layer.sublayers?.contains { $0 is OrigamiGradientLayer } == true)
        #expect(layer.backgroundColor == ColorValue.clear.cgColor)

        shape.properties[.gradient] = nil
        let image = try picture(shape, renderer: renderer)
        #expect(layer.sublayers?.contains { $0 is OrigamiGradientLayer } != true)
        #expect(layer.backgroundColor == Self.red.cgColor)
        let fill = pixel(image, 25, 25)
        #expect(fill.red > 220 && fill.green < 40 && fill.blue < 40, "\(fill)")
    }
}
