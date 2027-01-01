import CoreGraphics
import QuartzCore
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperRender

/// A Clone Layer draws the view it names again inside its own frame, and its stroke as a
/// plain border.
@Suite struct OrigamiCloneRenderingTests {
    static let red = ColorValue(red: 1, green: 0, blue: 0)

    static func scene(cloneProperties: [LayerProperty: Value] = [:], withSource: Bool = true) -> (screen: Layer, card: Layer, clone: Layer) {
        var card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Point2(x: 10, y: 10)), .size: .size(Size2(width: 20, height: 20)), .fill: .color(red),
        ])
        card.origamiTransform = true
        var clone = Layer(name: "Clone", kind: .view, properties: [
            .position: .point(Point2(x: 100, y: 100)), .size: .size(Size2(width: 40, height: 40)),
            .cloneLayer: .text(card.id.uuidString),
        ].merging(cloneProperties) { _, new in new })
        clone.origamiTransform = true
        clone.origamiClone = true
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(Size2(width: 200, height: 200))],
                           children: withSource ? [card, clone] : [clone])
        return (screen, card, clone)
    }

    /// The share of `image` that is opaque red, and of its right half that is anything.
    func coverage(_ image: CGImage) throws -> (red: Double, right: Double) {
        let width = image.width, height = image.height
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var red = 0, right = 0
        for row in 0..<height {
            for column in 0..<width {
                let offset = (row * width + column) * 4
                if pixels[offset] > 250, pixels[offset + 3] > 250 { red += 1 }
                if column >= width / 2, pixels[offset + 3] > 0 { right += 1 }
            }
        }
        return (Double(red) / Double(width * height), Double(right) / Double(width * height / 2))
    }

    @Test func theCloneDrawsItsSourceFromItsTopLeftCorner() throws {
        let (screen, card, clone) = Self.scene()
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(screen).laidOut())
        let mirrorID = OrigamiClone.mirrorID(of: card.id, in: .init(layer: clone.id, instance: 0))
        let mirror = try #require(renderer.layer(for: mirrorID))
        let cloneLayer = try #require(renderer.layer(for: clone.id))
        #expect(mirror.superlayer === cloneLayer)
        #expect(mirror.frame == CGRect(x: 0, y: 0, width: 20, height: 20))
        // The source keeps its own layer where it is.
        #expect(renderer.layer(for: card.id)?.frame == CGRect(x: 10, y: 10, width: 20, height: 20))
        // The 20-point card fills a quarter of the 40-point clone, at its own size.
        let picture = try #require(renderer.snapshot(layer: clone.id))
        let covered = try coverage(picture)
        #expect(abs(covered.red - 0.25) < 0.03)
        #expect(covered.right == 0)

        // Without its source the clone draws nothing, and the mirror's layer goes.
        renderer.render(ResolvedLayer(Self.scene(withSource: false).screen).laidOut())
        #expect(renderer.layer(for: mirrorID) == nil)
    }

    @Test func theStrokeIsAPlainBorderThatOnlyAnEmptyButtTrimHides() throws {
        func border(_ start: Double, _ end: Double, cap: Double) throws -> CGFloat {
            let (screen, _, clone) = Self.scene(cloneProperties: [
                .strokeWidth: .number(3), .strokeColor: .color(ColorValue(red: 0, green: 0, blue: 1)),
                .strokeStart: .number(start), .strokeEnd: .number(end), .lineCap: .number(cap),
            ])
            let renderer = LayerRenderer()
            renderer.render(ResolvedLayer(screen).laidOut())
            let layer = try #require(renderer.layer(for: clone.id))
            #expect((layer as? CAShapeLayer)?.path == nil)
            return layer.borderWidth
        }
        #expect(try border(0.5, 0.5, cap: 0) == 0)
        #expect(try border(0.5, 0.5, cap: 1) == 3)
        #expect(try border(0.2, 0.6, cap: 0) == 3)
    }
}
