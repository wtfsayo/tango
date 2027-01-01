import CoreGraphics
import QuartzCore
import Testing
import PaperEngine
import PaperModel
@testable import PaperRender

/// Rounded Rectangle and Circle patches drawn through an imported Shape view, as Origami's
/// DRViewRenderer draws the paths ShapeRoundRect and ShapeCircle build.
@Suite struct OrigamiShapePrimitiveRenderingTests {
    /// The alpha of each pixel of `kind`'s path drawn white in a `width` × `height` view.
    private func coverage(_ kind: String, _ inputs: [String: Value], width: Int, height: Int) throws -> (Int, Int) -> UInt8 {
        var view = Layer(kind: .view, properties: [
            .size: .size(Size2(width: Double(width), height: Double(height))), .fill: .color(.white),
        ])
        view.origamiTransform = true
        var document = Document(screen: Layer(kind: .screen, properties: [
            .size: .size(Size2(width: Double(width), height: Double(height))),
        ], children: [view]))
        document.normalize()
        let shape = document.graph.add(PatchNode(kind: kind, position: .zero, inputs: inputs))
        let viewNode = document.graph.viewNode(layer: view.id)?.id ?? document.graph.add(.view(of: view.id))
        document.graph.connect(from: PortRef(node: shape, port: "shape"), to: PortRef(node: viewNode, port: LayerProperty.shapePath.rawValue))
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        let renderer = LayerRenderer()
        renderer.render(runtime.resolved)
        let layer = try #require(renderer.layer(for: view.id) as? CAShapeLayer)
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        layer.render(in: context)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let pixels = Array(UnsafeBufferPointer(start: bytes, count: height * width * 4))
        return { x, y in pixels[y * width * 4 + x * 4 + 3] }
    }

    // A 40 × 30 rectangle with 12-point corners: the corners are cut, the edges between
    // them and the middle are filled. The shape is symmetric, so the context's flip is moot.
    @Test func roundedRectangleCutsItsCorners() throws {
        let alpha = try coverage("origamiRoundRect", [
            "size": .point(Point2(x: 40, y: 30)), "radius": .number(12),
        ], width: 40, height: 30)
        for (x, y) in [(1, 1), (38, 1), (1, 28), (38, 28)] { #expect(alpha(x, y) == 0, "corner \(x), \(y)") }
        for (x, y) in [(20, 15), (20, 0), (20, 29), (0, 15), (39, 15)] { #expect(alpha(x, y) == 255, "inside \(x), \(y)") }
    }

    // A radius past half the shorter side leaves a circle, not a larger curve.
    @Test func circleAndClampedRectangleCoverTheSameDisc() throws {
        let circle = try coverage("origamiCircle", [
            "position": .point(Point2(x: 20, y: 20)), "radius": .number(15),
        ], width: 40, height: 40)
        let rect = try coverage("origamiRoundRect", [
            "position": .point(Point2(x: 5, y: 5)), "size": .point(Point2(x: 30, y: 30)), "radius": .number(100),
        ], width: 40, height: 40)
        for alpha in [circle, rect] {
            for (x, y) in [(20, 20), (20, 6), (6, 20), (33, 20)] { #expect(alpha(x, y) == 255, "inside \(x), \(y)") }
            for (x, y) in [(20, 2), (7, 7), (32, 32), (2, 20)] { #expect(alpha(x, y) == 0, "outside \(x), \(y)") }
        }
    }
}
