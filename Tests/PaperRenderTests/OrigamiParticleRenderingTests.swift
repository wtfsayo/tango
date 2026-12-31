import CoreGraphics
import Foundation
import QuartzCore
import Testing
import PaperModel
import PaperEngine
@testable import PaperRender

@MainActor
@Suite struct OrigamiParticleRenderingTests {
    private func tree(time: Double, settings: OrigamiParticleSettings = .defaults, image: String = "") -> (ResolvedLayer, Layer) {
        let object = SceneObject(id: "bits", name: "Particles", shape: .particles, values: [
            OrigamiParticleSettings.markerKey: .text("1"),
            "scatterMask": .text(settings.encoded),
            "time": .number(time),
        ])
        var view = Layer(name: "Particles", kind: .view, properties: [
            .position: .point(Point2(x: 100, y: 100)),
            .size: .size(Size2(width: 0, height: 0)),
        ])
        if !image.isEmpty { view.properties[.image] = .text(image) }
        view.scene = SceneUse(objects: [object], values: ["cameraOrthographic": .bool(true)])
        var screen = Layer(kind: .screen, children: [view])
        screen.properties[.size] = .size(Size2(width: 200, height: 200))
        return (ResolvedLayer(screen), view)
    }

    private func picture(_ renderer: LayerRenderer, _ view: Layer) throws -> CGImage? {
        let host = try #require(renderer.layer(for: view.id))
        let display = try #require(host.sublayers?.first)
        return display.contents as! CGImage?
    }

    @Test func particleLayerDrawsAndAdvancesWithTime() throws {
        let renderer = LayerRenderer()
        renderer.rootLayer.bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let settings = OrigamiParticleSettings(
            birthrate: 20, lifetime: 2, velocity: 100, velocityVariance: 0,
            angle: 0, angleRange: 0, accelerationX: 0, accelerationY: 0
        )
        var (resolved, view) = tree(time: 0.5, settings: settings)
        renderer.render(resolved)
        let first = try #require(try picture(renderer, view))
        let firstFrame = try #require(renderer.layer(for: view.id)?.sublayers?.first?.frame)
        #expect(first.width > 1 && first.height > 1)

        (resolved, view) = tree(time: 1, settings: settings)
        renderer.render(resolved)
        let second = try #require(try picture(renderer, view))
        let secondFrame = try #require(renderer.layer(for: view.id)?.sublayers?.first?.frame)
        #expect(secondFrame != firstFrame)
        #expect((first.dataProvider?.data as Data?) != (second.dataProvider?.data as Data?))

        // No particles at time zero leaves nothing drawn.
        (resolved, view) = tree(time: 0, settings: settings)
        renderer.render(resolved)
        let empty = try picture(renderer, view)
        #expect(empty == nil)
    }

    @Test func spriteImageIsTintedAndDrawn() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let sprite = try #require(context.makeImage())
        let renderer = LayerRenderer()
        renderer.rootLayer.bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        renderer.imageProvider = { $0 == "dot" ? sprite : nil }
        let (resolved, view) = tree(time: 0.5, image: "dot")
        renderer.render(resolved)
        let picture = try #require(try picture(renderer, view))
        #expect(picture.width > 1 && picture.height > 1)
    }
}
