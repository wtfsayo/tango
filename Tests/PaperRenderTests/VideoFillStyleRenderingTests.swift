import CoreGraphics
import Foundation
import QuartzCore
import Testing
import PaperModel
import PaperEngine
@testable import PaperRender

/// A camera frame in an imported Viewfinder drawn by its Content Mode, as Origami's
/// `DRContentModeToVideoGravity` draws Fill Style: Fill crops, Fit letterboxes, Stretch distorts.
@Suite struct VideoFillStyleRenderingTests {
    /// A 40 × 40 frame: a red band along one edge, green elsewhere.
    private func frame() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 30, width: 40, height: 10))
        return try #require(context.makeImage())
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) -> (red: UInt8, green: UInt8, blue: UInt8) {
        let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        context.translateBy(x: CGFloat(-x), y: CGFloat(-y))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = context.data!.bindMemory(to: UInt8.self, capacity: 4)
        return (data[2], data[1], data[0])
    }

    private func render(_ mode: String) throws -> CGImage {
        var video = Layer(name: "stream", kind: .video, properties: [
            .size: .size(Size2(width: 80, height: 40)),
            .video: .text("capture:stream:1"),
            .contentMode: .text(mode),
        ])
        video.origamiTransform = true
        var root = Layer(kind: .screen, properties: [.fill: .color(ColorValue(red: 0, green: 0, blue: 1))], children: [video])
        root.set(.size, .size(Size2(width: 80, height: 40)))
        let picture = try frame()
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.imageProvider = { $0 == "capture:stream:1" ? picture : nil }
        renderer.render(ResolvedLayer(root))
        return try #require(renderer.snapshot(layer: root.id))
    }

    private func isRed(_ p: (red: UInt8, green: UInt8, blue: UInt8)) -> Bool { p.red > 200 && p.green < 60 && p.blue < 60 }
    private func isGreen(_ p: (red: UInt8, green: UInt8, blue: UInt8)) -> Bool { p.green > 200 && p.red < 60 && p.blue < 60 }
    private func isBlue(_ p: (red: UInt8, green: UInt8, blue: UInt8)) -> Bool { p.blue > 200 && p.red < 60 && p.green < 60 }

    @Test func changingPlaybackModeClearsThePreviousImportedFrame() throws {
        let source = "capture:stream:1"
        var video = Layer(kind: .video, properties: [
            .size: .size(Size2(width: 80, height: 40)), .video: .text(source),
        ])
        video.origamiTransform = true
        let picture = try frame()
        let renderer = LayerRenderer()
        func draw(_ live: Bool, _ frame: CGImage?) {
            renderer.playsVideo = live
            renderer.imageProvider = { _ in frame }
            renderer.render(ResolvedLayer(Layer(kind: .screen, children: [video])))
        }
        draw(false, picture)
        #expect(renderer.videoFrame(layer: video.id, source: source) === picture)
        draw(true, nil)
        #expect(renderer.videoFrame(layer: video.id, source: source) == nil)
        let layer = try #require(renderer.layer(for: video.id))
        #expect(layer.contents == nil)
        draw(true, picture)
        #expect(renderer.videoFrame(layer: video.id, source: source) === picture)
        draw(false, nil)
        #expect(renderer.videoFrame(layer: video.id, source: source) == nil)
        #expect(layer.sublayers?.allSatisfy { $0.isHidden } == true)
    }

    @Test func fillStyleDecidesHowTheFrameCoversTheView() throws {
        // Fill scales the square to 80 × 80 and crops its middle: the band is cut away.
        let fill = try render("Fill")
        for (x, y) in [(2, 2), (40, 2), (78, 20), (40, 37)] {
            #expect(isGreen(pixel(fill, x: x, y: y)), "Fill (\(x), \(y))")
        }
        // Fit shows the whole square in the middle 40 points, with the screen at its sides.
        let fit = try render("Fit")
        #expect(isBlue(pixel(fit, x: 5, y: 20)) && isBlue(pixel(fit, x: 75, y: 20)))
        #expect(isGreen(pixel(fit, x: 40, y: 20)))
        #expect(isRed(pixel(fit, x: 40, y: 2)) != isRed(pixel(fit, x: 40, y: 37)))
        #expect(!isRed(pixel(fit, x: 5, y: 2)) && !isRed(pixel(fit, x: 5, y: 37)))
        // Stretch distorts it to the whole view: the band runs edge to edge along one side.
        let stretch = try render("Stretch")
        let top = [2, 40, 77].map { isRed(pixel(stretch, x: $0, y: 2)) }
        let bottom = [2, 40, 77].map { isRed(pixel(stretch, x: $0, y: 37)) }
        #expect(top == [true, true, true] || bottom == [true, true, true])
        #expect(top != bottom)
        #expect(isGreen(pixel(stretch, x: 40, y: 20)))
    }
}
