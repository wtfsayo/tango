import CoreGraphics
import Foundation
import QuartzCore
import Testing
import PaperModel
import PaperEngine
@testable import PaperRender

@Suite struct OrigamiCornerRenderingTests {
    private func screen(_ child: Layer) -> Layer {
        var root = Layer(kind: .screen, properties: [.fill: .color(ColorValue(red: 0, green: 0, blue: 1))], children: [child])
        root.set(.size, .size(Size2(width: 80, height: 60)))
        return root
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) -> (red: UInt8, green: UInt8, blue: UInt8) {
        let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        // LayerRenderer.snapshot renders into an unflipped bitmap context.
        context.translateBy(x: CGFloat(-x), y: CGFloat(-y))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = context.data!.bindMemory(to: UInt8.self, capacity: 4)
        return (data[2], data[1], data[0])
    }

    @Test func partialCornerMaskRoundsOnlyItsCorners() throws {
        let card = Layer(name: "Card", kind: .view, properties: [
            .size: .size(Size2(width: 80, height: 60)),
            .fill: .color(ColorValue(white: 1)),
            .cornerRadius: .number(20),
            .cornerMask: .number(3),
        ])
        var imported = card
        imported.origamiTransform = true
        imported.smoothCorners = false
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        let root = screen(imported)
        renderer.render(ResolvedLayer(root))
        let image = try #require(renderer.snapshot(layer: root.id))
        // Top corners are rounded (background shows); the bottom corners stay square.
        #expect(pixel(image, x: 1, y: 1).blue > 200 && pixel(image, x: 1, y: 1).red < 40)
        #expect(pixel(image, x: 1, y: 58).red > 240 && pixel(image, x: 1, y: 58).green > 240)
        #expect(pixel(image, x: 78, y: 58).red > 240 && pixel(image, x: 78, y: 58).green > 240)
    }

    /// Loop_Rating's heart card: 55, 55, 55 and 20 on a 110-point square. Only the
    /// bottom-right corner is tighter; a single largest radius would draw a circle.
    @Test func eachCornerDrawsItsOwnRadius() throws {
        var card = Layer(name: "Card", kind: .view, properties: [
            .size: .size(Size2(width: 110, height: 110)),
            .fill: .color(ColorValue(white: 1)),
            .cornerRadius: .number(55),
            .cornerRadii: .array([55, 55, 55, 20].map(Value.number)),
        ])
        card.origamiTransform = true
        card.smoothCorners = false
        var root = Layer(kind: .screen, properties: [.fill: .color(ColorValue(red: 0, green: 0, blue: 1))], children: [card])
        root.set(.size, .size(Size2(width: 110, height: 110)))
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(ResolvedLayer(root))
        let image = try #require(renderer.snapshot(layer: root.id))
        // (100, 100) is 14 points from the 20-point corner's centre but 64 from the circle's.
        #expect(pixel(image, x: 100, y: 100).red > 240 && pixel(image, x: 100, y: 100).green > 240)
        for (x, y) in [(9, 9), (100, 9), (9, 100)] {
            #expect(pixel(image, x: x, y: y).blue > 200 && pixel(image, x: x, y: y).red < 40, "(\(x), \(y))")
        }
    }

    @Test func partialCornerMaskClipsImagesToo() throws {
        let image = Layer(name: "Picture", kind: .image, properties: [
            .image: .text("white.png"),
            .size: .size(Size2(width: 80, height: 60)),
            .cornerRadius: .number(20),
            .cornerMask: .number(3),
        ])
        var imported = image
        imported.origamiTransform = true
        imported.smoothCorners = false
        let renderer = LayerRenderer()
        let context = try #require(CGContext(
            data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        let white = try #require(context.makeImage())
        renderer.imageProvider = { $0 == "white.png" ? white : nil }
        renderer.contentsScale = 1
        let root = screen(imported)
        renderer.render(ResolvedLayer(root))
        let picture = try #require(renderer.snapshot(layer: root.id))
        #expect(pixel(picture, x: 1, y: 1).blue > 200 && pixel(picture, x: 1, y: 1).red < 40)
        #expect(pixel(picture, x: 1, y: 58).red > 200 && pixel(picture, x: 1, y: 58).green > 200)
    }

    @Test func ordinaryTangoCornersStayContinuousAndImportedOnesGoCircular() {
        let native = Layer(name: "Native", kind: .view, properties: [
            .size: .size(Size2(width: 80, height: 60)),
            .cornerRadius: .number(20),
        ])
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(screen(native)))
        let nativeLayer = renderer.layer(for: native.id)
        #expect(nativeLayer?.cornerRadius == 20)
        #expect(nativeLayer?.cornerCurve == .continuous)

        var imported = native
        imported.id = UUID()
        imported.smoothCorners = false
        renderer.render(ResolvedLayer(screen(imported)))
        let importedLayer = renderer.layer(for: imported.id)
        #expect(importedLayer?.cornerRadius == 20)
        #expect(importedLayer?.cornerCurve == .circular)
        renderer.render(ResolvedLayer(screen(imported), overrides: [imported.id: [.smoothing: .bool(true)]]))
        #expect(importedLayer?.cornerCurve == .continuous)
        renderer.render(ResolvedLayer(screen(imported)))
        #expect(importedLayer?.cornerCurve == .circular)
    }
}
