import CoreGraphics
import QuartzCore
import Testing
import PaperEngine
import PaperModel
@testable import PaperRender

@Suite struct OrigamiShapeRenderingTests {
    @Test func ovalEdgesAtFractionalOffsets() throws {
        var oval = Layer(kind: .ellipse, properties: [
            .size: .size(.init(width: 40, height: 20)), .fill: .color(.white),
        ])
        let renderer = LayerRenderer()
        func pixels(_ layer: CALayer) throws -> [UInt8] {
            let context = try #require(CGContext(
                data: nil, width: 42, height: 22, bitsPerComponent: 8, bytesPerRow: 42 * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.translateBy(x: 0.5, y: 0.25)
            layer.render(in: context)
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            return Array(UnsafeBufferPointer(start: bytes, count: context.height * context.bytesPerRow))
        }

        let reference = CAShapeLayer()
        reference.bounds = CGRect(x: 0, y: 0, width: 40, height: 20)
        reference.fillColor = CGColor(gray: 1, alpha: 1)
        reference.contentsScale = renderer.contentsScale
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 40, y: 10))
        path.addCurve(to: CGPoint(x: 20, y: 20), control1: CGPoint(x: 40, y: 15.52284749), control2: CGPoint(x: 31.04569498, y: 20))
        path.addCurve(to: CGPoint(x: 0, y: 10), control1: CGPoint(x: 8.95430502, y: 20), control2: CGPoint(x: 0, y: 15.52284749))
        path.addCurve(to: CGPoint(x: 20, y: 0), control1: CGPoint(x: 0, y: 4.47715251), control2: CGPoint(x: 8.95430502, y: 0))
        path.addCurve(to: CGPoint(x: 40, y: 10), control1: CGPoint(x: 31.04569498, y: 0), control2: CGPoint(x: 40, y: 4.47715251))
        path.closeSubpath()
        for imported in [true, false] {
            oval.origamiTransform = imported
            renderer.render(ResolvedLayer(Layer(kind: .screen, children: [oval])))
            let actual = try #require(renderer.layer(for: oval.id))
            reference.path = imported ? path : CGPath(ellipseIn: reference.bounds, transform: nil)
            let expected = try pixels(reference)
            #expect(try pixels(actual) == expected)
        }
    }

    @Test func alphaMaskClipsItsSiblingsWithoutPaintingItself() throws {
        let mask = Layer(kind: .ellipse)
        let fill = Layer(kind: .view, properties: [.fill: .color(.white)])
        var group = Layer(kind: .view, children: [mask, fill])
        group.maskGroup = true
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [group])))
        let host = try #require(renderer.layer(for: group.id))
        #expect(host.mask === renderer.layer(for: mask.id))
        #expect(host.sublayers?.count == 1)
        #expect(host.sublayers?.first === renderer.layer(for: fill.id))
        group.maskGroup = nil
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [group])))
        #expect(host.mask == nil)
        #expect(host.sublayers?.count == 2)
    }

    @Test func depthAlsoOrdersOffscreenDrawing() throws {
        let front = Layer(kind: .ellipse, properties: [.positionZ: .number(30)])
        let back = Layer(kind: .view)
        let screen = Layer(kind: .screen, children: [front, back])
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(screen))
        let siblings = try #require(renderer.layer(for: screen.id)?.sublayers)
        #expect(siblings.last === renderer.layer(for: front.id))
    }

    @Test func onlyImportedShapesCutOutSameWindingOverlaps() throws {
        func triangle(_ x: Double) -> Value {
            .object(["op": .text("triangle"), "first": .point(.init(x: x, y: 0)),
                     "second": .point(.init(x: x, y: 40)), "third": .point(.init(x: x + 30, y: 20))])
        }
        var view = Layer(kind: .view, properties: [
            .size: .size(.init(width: 40, height: 40)), .fill: .color(.white),
            .shapePath: .array([triangle(0), triangle(10)]),
        ])
        let renderer = LayerRenderer()
        for imported in [true, false] {
            view.origamiTransform = imported
            renderer.render(ResolvedLayer(Layer(kind: .screen, children: [view])))
            let shape = try #require(renderer.layer(for: view.id) as? CAShapeLayer)
            let context = try #require(CGContext(
                data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            shape.render(in: context)
            let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            func alpha(_ x: Int) -> UInt8 { pixels[20 * context.bytesPerRow + x * 4 + 3] }
            #expect(alpha(5) == 255)
            #expect(alpha(20) == (imported ? 0 : 255))
            #expect(alpha(35) == 255)
        }
    }

    @Test func unmeasurableContoursClearOnlyAutomaticDimensions() {
        let start = Value.object(["op": .text("move"), "position": .point(.zero)])
        let end = Value.point(Point2(x: 40, y: 20))
        let line = Value.object(["op": .text("line"), "position": end])
        let flat = Value.object(["op": .text("line"), "position": .point(.init(x: 40, y: 0))])
        let quad = Value.object(["op": .text("quad"), "first": end, "position": .point(.zero)])
        let arc = Value.object(["op": .text("arc"), "first": .point(.zero), "second": end,
                                "angles": .point(.init(x: 0, y: 90))])
        func measured(_ commands: [Value], widthMode: String = "Auto") -> Size2 {
            let view = Layer(kind: .view, properties: [
                .shapePath: .array(commands), .fitShape: .bool(true), .heightMode: .text("Auto"),
                .widthMode: .text(widthMode), .size: .size(.init(width: 80, height: 70)),
            ])
            return ResolvedLayer(Layer(kind: .screen, children: [view])).laidOut().children[0].size
        }
        #expect(measured([start, line]) == Size2(width: 40, height: 20))
        for commands in [[start, flat], [start, line, quad], [start, line, arc]] {
            #expect(measured(commands) == Size2(width: 0, height: 0))
            #expect(measured(commands, widthMode: "Fixed") == Size2(width: 80, height: 0))
        }
    }

    @Test func fittedPathSharesIntrinsicBoundsWithLayout() throws {
        let commands: [Value] = [
            .object(["op": .text("ellipse"), "position": .point(.init(x: 40, y: 50)), "size": .point(.init(x: 30, y: 60))]),
        ]
        let view = Layer(kind: .view, properties: [
            .shapePath: .array(commands), .fitShape: .bool(true), .heightMode: .text("Auto"),
            .size: .size(.init(width: 120, height: 0)),
        ])
        let tree = ResolvedLayer(Layer(kind: .screen, children: [view])).laidOut()
        #expect(tree.children[0].size.height == 60)
        let renderer = LayerRenderer()
        renderer.render(tree)
        let shape = try #require(renderer.layer(for: view.id) as? CAShapeLayer)
        #expect(shape.path?.boundingBoxOfPath == CGRect(x: 0, y: 0, width: 120, height: 60))
    }

    // A legacy Shape layer has no size: its stroke is drawn around its origin, unclipped.
    @Test func unsizedPathStrokesAroundItsOrigin() throws {
        var drawing = Layer(kind: .view, properties: [
            .size: .size(.init(width: 0, height: 0)), .anchor: .point(Point2(x: 0.5, y: 0.5)),
            .strokeColor: .color(ColorValue(red: 1, green: 0, blue: 0)), .strokeWidth: .number(4),
            .shapePath: .array([
                .object(["op": .text("move"), "position": .point(Point2(x: -10, y: 0))]),
                .object(["op": .text("line"), "position": .point(Point2(x: 10, y: 0))]),
            ]),
        ])
        drawing.origamiTransform = true
        let screen = Layer(kind: .screen, properties: [.size: .size(.init(width: 40, height: 40))], children: [drawing])
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(screen).laidOut())
        let root = try #require(renderer.layer(for: screen.id))
        let context = try #require(CGContext(
            data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        root.render(in: context)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        func green(_ x: Int, _ y: Int) -> UInt8 { pixels[y * context.bytesPerRow + x * 4 + 1] }
        #expect(green(12, 20) < 64 && green(28, 20) < 64)
        #expect(green(34, 20) > 192 && green(20, 8) > 192)
    }

    @Test func strokeStylesUpdateInPlaceAndUseOrigamisByteEnums() throws {
        let path = Layer(kind: .view, properties: [
            .shapePath: .array([
                .object(["op": .text("move"), "position": .point(Point2(x: 4, y: 16))]),
                .object(["op": .text("line"), "position": .point(Point2(x: 20, y: 4))]),
                .object(["op": .text("line"), "position": .point(Point2(x: 36, y: 16))]),
            ]),
            .strokeWidth: .number(4), .strokeColor: .color(.black),
        ])
        let renderer = LayerRenderer()
        let screen = Layer(kind: .screen, children: [path])
        renderer.render(ResolvedLayer(screen))
        let shape = try #require(renderer.layer(for: path.id) as? CAShapeLayer)
        #expect(shape.lineCap == .round && shape.lineJoin == .miter)
        func draw(_ cap: Double, _ join: Double) {
            renderer.render(ResolvedLayer(screen, overrides: [path.id: [.lineCap: .number(cap), .lineJoin: .number(join)]]))
        }
        draw(2, 1)
        #expect(shape.lineCap == .square && shape.lineJoin == .round)
        draw(1, 2)
        #expect(shape.lineCap == .round && shape.lineJoin == .bevel)
        draw(-1, 99)
        #expect(shape.lineCap == .butt && shape.lineJoin == .miter)
        draw(258, -255)
        #expect(shape.lineCap == .square && shape.lineJoin == .round)
        draw(0, 0)
        #expect(shape.lineCap == .butt && shape.lineJoin == .miter)
    }

    @Test func insideBordersForceMiterAndOnlyButtSuppressesAnEmptyTrim() throws {
        var card = Layer(kind: .view, properties: [
            .size: .size(Size2(width: 50, height: 30)), .strokeWidth: .number(4), .strokeColor: .color(.black),
            .lineCap: .number(2), .lineJoin: .number(2), .strokeStart: .number(0.5), .strokeEnd: .number(0.5),
        ])
        card.origamiBorderPosition = .inside
        let renderer = LayerRenderer()
        func border() -> CAShapeLayer? {
            renderer.render(ResolvedLayer(Layer(kind: .screen, children: [card])))
            return renderer.layer(for: card.id)?.sublayers?.compactMap { $0 as? CAShapeLayer }.first
        }
        let inside = try #require(border())
        #expect(inside.lineCap == .square && inside.lineJoin == .miter)
        card.origamiBorderPosition = .outside
        #expect(border()?.lineJoin == .bevel)
        card.set(.lineCap, .number(0))
        #expect(border() == nil)
    }

    @Test func pathAndTrimReachTheRenderedLayer() {
        let commands: [Value] = [
            .object(["op": .text("move"), "position": .point(Point2(x: 10, y: 20))]),
            .object(["op": .text("line"), "position": .point(Point2(x: 40, y: 60))]),
        ]
        let view = Layer(kind: .view, properties: [
            .shapePath: .array(commands), .strokeWidth: .number(4),
            .strokeStart: .number(0.2), .strokeEnd: .number(0.7),
        ])
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [view])))
        let shape = renderer.layer(for: view.id) as? CAShapeLayer
        #expect(shape?.path?.boundingBox == CGRect(x: 10, y: 20, width: 30, height: 40))
        #expect(shape?.strokeStart == 0.2)
        #expect(shape?.strokeEnd == 0.7)
        #expect(shape?.lineWidth == 4)
    }
}
