import CoreGraphics
import Foundation
import QuartzCore
import Testing
@testable import PaperEngine
import PaperModel
@testable import PaperRender

/// Scale X and Scale Y drawn, hit and touched along each of the view's own axes: Origami's
/// `transformFromRenderLayerProperties` scales X, Y and Z after rotating, and
/// `render_layer_utils.cpp` inverts the same matrix for a touch.
@Suite struct OrigamiNonuniformScaleTests {
    /// A 100 × 40 card whose top-left is at (100, 200), so its pivot is at (150, 220).
    private func card(_ extra: [LayerProperty: Value], imported: Bool) -> Layer {
        var properties: [LayerProperty: Value] = [
            .position: .point(Point2(x: 100, y: 200)), .size: .size(Size2(width: 100, height: 40)),
            .fill: .color(.black),
        ]
        properties.merge(extra) { _, new in new }
        var layer = Layer(name: "Card", kind: .view, properties: properties)
        if imported { layer.origamiTransform = true }
        return layer
    }

    private func screen(_ child: Layer) -> Layer {
        Layer(kind: .screen, properties: [.size: .size(Size2(width: 375, height: 667))], children: [child])
    }

    @Test(arguments: [false, true])
    func eachAxisIsDrawnAndHitAtItsOwnScale(imported: Bool) throws {
        let layer = card([.scale: .number(2), .scaleY: .number(0.5)], imported: imported)
        let root = screen(layer)
        let tree = ResolvedLayer(root)
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(tree)
        let drawn = try #require(renderer.layer(for: layer.id))
        #expect(drawn.transform.m11 == 2 && drawn.transform.m22 == 0.5)
        let image = try #require(renderer.snapshot(layer: root.id))
        // Past the unscaled right edge but inside the doubled width; above the halved height.
        #expect(pixel(image, x: 240, y: 220).red < 15)
        #expect(pixel(image, x: 150, y: 205).red > 240)
        #expect(tree.hitTest(Point2(x: 240, y: 220)).contains(layer.id))
        #expect(!tree.hitTest(Point2(x: 150, y: 205)).contains(layer.id))
        let hit = ResolvedLayer.Hit(layer: layer.id, instance: 0)
        // Interaction reads the touch from the card's center in its own, unscaled points.
        func touch(_ x: Double, _ y: Double) -> Point2 { OrigamiTouchLocation.location(of: Point2(x: x, y: y), at: hit, in: tree) }
        let right = touch(240, 220), low = touch(150, 228)
        #expect(abs(right.x - 45) < 1e-9 && abs(right.y) < 1e-9)
        #expect(abs(low.x) < 1e-9 && abs(low.y - 16) < 1e-9)
    }

    @Test func importedRotationTurnsTheScaledAxes() throws {
        let layer = card([.scale: .number(2), .scaleY: .number(0.5), .rotation: .number(90)], imported: true)
        let tree = ResolvedLayer(screen(layer))
        let renderer = LayerRenderer()
        renderer.render(tree)
        let drawn = try #require(renderer.layer(for: layer.id))
        let expected = CATransform3DScale(CATransform3DRotate(CATransform3DIdentity, (Double.pi / 180) * 90, 0, 0, 1), 2, 0.5, 2)
        #expect(CATransform3DEqualToTransform(drawn.transform, expected))
        // The doubled X now runs down the screen and the halved Y across it.
        #expect(tree.hitTest(Point2(x: 155, y: 300)).contains(layer.id))
        #expect(!tree.hitTest(Point2(x: 165, y: 220)).contains(layer.id))
    }

    @Test func importedAutoYFollowsXAsItChanges() throws {
        var layer = card([.scale: .number(1.5), .scaleY: .number(OrigamiLayerScale.auto)], imported: true)
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(screen(layer)))
        let before = try #require(renderer.layer(for: layer.id)).transform
        #expect(before.m11 == 1.5 && before.m22 == 1.5)
        layer.set(.scale, .number(3))
        let tree = ResolvedLayer(screen(layer))
        renderer.render(tree)
        let after = try #require(renderer.layer(for: layer.id)).transform
        #expect(after.m11 == 3 && after.m22 == 3)
        #expect(tree.find(layer.id)?.scaleAxes == SIMD3<Double>(3, 3, 3))
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) -> (red: UInt8, green: UInt8, blue: UInt8) {
        let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        // snapshot(layer:) renders into a bitmap without flipping the layer's Y axis.
        context.translateBy(x: CGFloat(-x), y: CGFloat(-y))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = context.data!.bindMemory(to: UInt8.self, capacity: 4)
        return (data[2], data[1], data[0])
    }
}
