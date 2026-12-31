import CoreGraphics
import Foundation
import PaperEngine
import PaperHost
import PaperModel
import QuartzCore
import Testing

@Suite struct PerspectivePictureTests {
    private func pixel(_ image: CGImage, x: Int, y: Int) -> (red: UInt8, green: UInt8, blue: UInt8) {
        let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        context.translateBy(x: CGFloat(-x), y: CGFloat(-(image.height - 1 - y)))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = context.data!.bindMemory(to: UInt8.self, capacity: 4)
        return (data[2], data[1], data[0])
    }

    @Test func pictureProjectsImportedPerspectiveAndRestoresTheLiveTree() throws {
        var card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(.zero),
            .anchor: .point(Point2(x: 0.5, y: 0.5)),
            .size: .size(Size2(width: 100, height: 100)),
            .rotationY: .number(55),
            .fill: .color(ColorValue(red: 1, green: 0, blue: 0, alpha: 1)),
        ])
        card.origamiTransform = true
        let screen = Layer(kind: .screen, properties: [
            .size: .size(Size2(width: 200, height: 200)),
            .fill: .color(ColorValue(red: 0, green: 0, blue: 1, alpha: 1)),
        ], children: [card])
        let host = PrototypeHost(package: DocumentPackage(document: Document(screen: screen)), sendsRequests: false)
        host.layout(in: CGRect(x: 0, y: 0, width: 200, height: 200), fills: true, backingScale: 1)
        let resolvedCard = try #require(host.runtime.resolved.find(card.id))
        #expect(resolvedCard.origin == Point2(x: 50, y: 50))
        let cardLayer = try #require(host.renderer.layer(for: card.id))
        let screenLayer = try #require(host.renderer.layer(for: screen.id))
        let beforeTransform = cardLayer.transform
        let beforePosition = cardLayer.position
        let beforeAnchor = cardLayer.anchorPoint
        let beforeSublayers = screenLayer.sublayers ?? []

        let image = try #require(host.picture(scale: 1))
        #expect(image.width == 200 && image.height == 200)
        let center = pixel(image, x: 100, y: 100)
        #expect(center.red > 180 && center.blue < 80, "expected the projected card at center, got \(center)")
        // Flat rendering would fill the original 50..150 square; rotation Y narrows the
        // projected card, so its original top corners show the blue screen.
        let topLeft = pixel(image, x: 52, y: 52)
        let topRight = pixel(image, x: 148, y: 52)
        #expect(topLeft.blue > 180 && topLeft.red < 80, "expected projected card to leave top-left background, got \(topLeft)")
        #expect(topRight.blue > 180 && topRight.red < 80, "expected projected card to leave top-right background, got \(topRight)")

        #expect(CATransform3DEqualToTransform(cardLayer.transform, beforeTransform))
        #expect(cardLayer.position == beforePosition)
        #expect(cardLayer.anchorPoint == beforeAnchor)
        #expect(cardLayer.superlayer === screenLayer)
        #expect(screenLayer.sublayers?.count == beforeSublayers.count)
        #expect(screenLayer.sublayers?.first === cardLayer)
    }
}
