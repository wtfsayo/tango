import CoreGraphics
import Foundation
import ImageIO
import PaperEngine
import PaperHost
import PaperModel
import QuartzCore
import Testing
import UniformTypeIdentifiers

@Suite struct ImageFillStyleRenderingTests {
    // A 24 px square with red top and bottom bands, a yellow left edge and a green middle.
    private func picture() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 24, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 6, width: 24, height: 12))
        context.setFillColor(red: 1, green: 1, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 6, height: 24))
        let data = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(output))
        return data as Data
    }

    private enum Color { case red, yellow, green, blue, other }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> Color {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
        let bytes = context.data!.bindMemory(to: UInt8.self, capacity: 4)
        switch (bytes[0], bytes[1], bytes[2]) {
        case (200..., 200..., ...60): return .yellow
        case (200..., ...60, ...60): return .red
        case (...60, 200..., ...60): return .green
        case (...60, ...60, 200...): return .blue
        default: return .other
        }
    }

    private func image(width: Double, name: String, mode: String) -> Layer {
        var layer = Layer(kind: .image, properties: [.size: .size(Size2(width: width, height: 24)),
                                                      .image: .text(name), .contentMode: .text(mode)])
        layer.origamiTransform = true
        return layer
    }

    @Test func assetScaleAndLiveModeChangesSurviveSnapshots() throws {
        let pattern = image(width: 72, name: "42.png", mode: "Tile")
        var screen = Layer(kind: .screen, properties: [.size: .size(Size2(width: 72, height: 24)),
                                                       .fill: .color(ColorValue(red: 0, green: 0, blue: 1))], children: [pattern])
        screen.origamiImageScales = ["42.png": 2, "43.png": 3]
        var document = try PaperModel.Document.decode(from: PaperModel.Document(screen: screen).encoded())
        let data = try picture()
        let host = PrototypeHost(package: DocumentPackage(document: document, assets: ["42.png": data, "43.png": data]), sendsRequests: false)
        host.layout(in: CGRect(x: 0, y: 0, width: 72, height: 24), fills: true, backingScale: 1)
        let original = try #require(host.renderer.layer(for: pattern.id))
        let tile = try #require(host.picture())
        for x in [1, 13, 25, 61] { #expect(pixel(tile, x, 6) == .yellow) }
        for y in [1, 13, 22] { #expect(pixel(tile, 7, y) == .red) }
        for y in [6, 18] { #expect(pixel(tile, 7, y) == .green) }

        func render(_ mode: String, name: String = "42.png") throws -> CGImage {
            document.screen.children[0].set(.contentMode, .text(mode))
            document.screen.children[0].set(.image, .text(name))
            host.update(document: document)
            host.step(frames: 1, of: 0)
            #expect(host.renderer.layer(for: pattern.id) === original)
            return try #require(host.renderer.snapshot(layer: screen.id))
        }
        let fit = try render("Fit")
        #expect(pixel(fit, 7, 12) == .blue && pixel(fit, 36, 12) == .green)
        let fill = try render("Fill")
        #expect(pixel(fill, 7, 12) == .yellow && pixel(fill, 36, 1) == .green)
        let stretch = try render("Stretch")
        #expect(pixel(stretch, 36, 1) == .red && pixel(stretch, 36, 12) == .green)
        let smaller = try render("Tile", name: "43.png")
        #expect(pixel(smaller, 8, 4) == .yellow && pixel(smaller, 13, 4) == .green)
        let restored = try render("Tile")
        #expect(pixel(restored, 13, 6) == .yellow && pixel(restored, 8, 6) == .green)
        let empty = try render("Tile", name: "")
        #expect(pixel(empty, 8, 4) == .blue)
    }

    @Test func snapshotKeepsItsPointPeriodWhenDisplayScaleChanges() throws {
        let source = image(width: 24, name: "42.png", mode: "Stretch")
        let tiled = image(width: 72, name: "", mode: "Tile")
        let screen = Layer(kind: .screen, properties: [.size: .size(Size2(width: 72, height: 24))], children: [source, tiled])
        var document = PaperModel.Document(screen: screen)
        let view = try #require(document.graph.viewNode(layer: tiled.id))
        let start = document.graph.add(PatchNode(kind: "startPulse"))
        let snapshot = document.graph.add(PatchNode(kind: "origamiSnapshot", inputs: ["layer": .text(source.id.uuidString), "identity": .text("tile")]))
        document.graph.connect(from: .init(node: start, port: "pulse"), to: .init(node: snapshot, port: "sample"))
        document.graph.connect(from: .init(node: snapshot, port: "image"), to: .init(node: view.id, port: "image"))
        let host = PrototypeHost(package: DocumentPackage(document: document, assets: ["42.png": try picture()]), sendsRequests: false, startsAtOnce: false)
        let frame = CGRect(x: 0, y: 0, width: 72, height: 24)
        host.layout(in: frame, fills: true, backingScale: 2)
        host.step(frames: 1, of: 0)
        // The capture reaches Image once the host has completed it, a frame later.
        host.step(frames: 1, of: 0)
        host.layout(in: frame, fills: true, backingScale: 1)
        let result = try #require(host.renderer.snapshot(layer: tiled.id))
        #expect(pixel(result, 26, 12) == .yellow && pixel(result, 36, 12) == .green)
        #expect(pixel(result, 50, 12) == .yellow && pixel(result, 60, 12) == .green)
    }
}
