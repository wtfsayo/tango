import CoreGraphics
import Foundation
import ImageIO
import PaperEngine
import PaperModel
import PaperRender
import QuartzCore
import Testing
import UniformTypeIdentifiers
@testable import PaperHost

/// A GIF of one solid frame per delay, each a different gray.
private func animatedGIF(delays: [Double], side: Int = 4) -> Data {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, delays.count, nil)!
    let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for (index, delay) in delays.enumerated() {
        let gray = CGFloat(index + 1) / CGFloat(delays.count)
        context.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary
        CGImageDestinationAddImage(destination, context.makeImage()!, properties)
    }
    CGImageDestinationFinalize(destination)
    return data as Data
}

@Suite struct AnimatedGIFHostTests {
    @Test func framesAreReadOnceAndAgainOnlyForOtherBytes() throws {
        let store = PictureStore()
        let gif = animatedGIF(delays: [0.1, 0.2])
        let first = try #require(store.animatedAsset(named: "a.gif", in: ["a.gif": gif]))
        #expect(first.frames.count == 2)
        // The same bytes, even copied, are the same frames: playing goes on.
        let copy = Data(Array(gif))
        #expect(store.animatedAsset(named: "a.gif", in: ["a.gif": copy]) === first)
        #expect(store.animationDecodes == 1)
        #expect(store.animationCost == first.cost)

        // Replaced bytes are other frames.
        let replaced = animatedGIF(delays: [0.1, 0.1, 0.1])
        let second = try #require(store.animatedAsset(named: "a.gif", in: ["a.gif": replaced]))
        #expect(second !== first && second.frames.count == 3)
        #expect(store.animationCost == second.cost)

        // A still picture is read once and stays still.
        let still = animatedGIF(delays: [0.1])
        let assets = ["a.gif": replaced, "b.gif": still]
        #expect(store.animatedAsset(named: "b.gif", in: assets) == nil)
        #expect(store.animatedAsset(named: "b.gif", in: assets) == nil)
        #expect(store.animationDecodes == 3)

        // Names that live with the host never reach the document's bytes.
        #expect(store.animatedAsset(named: "fetched:x", in: ["fetched:x": gif]) == nil)
        #expect(store.animationDecodes == 3)

        // An asset the document no longer has lets its frames go.
        #expect(store.animatedAsset(named: "c.gif", in: ["c.gif": gif]) != nil)
        #expect(store.animationCost == first.cost)
    }

    private func gifDocument() -> (PaperModel.Document, Layer) {
        var view = Layer(name: "GIF", kind: .image, properties: [
            .size: .size(Size2(width: 24, height: 24)), .image: .text("a.gif"), .contentMode: .text("Fill"),
        ])
        view.origamiTransform = true
        let screen = Layer(kind: .screen, properties: [.size: .size(Size2(width: 24, height: 24))], children: [view])
        return (PaperModel.Document(screen: screen), view)
    }

    @Test func theViewerPlaysTheDocumentsGIFAndKeepsPlayingAcrossFrames() throws {
        let (document, view) = gifDocument()
        let host = PrototypeHost(package: DocumentPackage(document: document, assets: ["a.gif": animatedGIF(delays: [0.5, 0.5])]),
                                 sendsRequests: false)
        defer { host.stop() }
        host.layout(in: CGRect(x: 0, y: 0, width: 24, height: 24), fills: true, backingScale: 1)
        let layer = try #require(host.renderer.layer(for: view.id))
        // A picture of the prototype is its still.
        #expect(layer.animation(forKey: "contents") == nil)
        #expect(layer.contents != nil)

        #expect(host.pictures.animationDecodes == 0)
        host.isOnScreen = true
        host.step(frames: 1, of: 1 / 60)
        let playing = try #require(layer.animation(forKey: "contents") as? CAKeyframeAnimation)
        #expect(playing.values?.count == 2)
        for _ in 0..<10 { host.step(frames: 1, of: 1 / 60) }
        #expect(layer.animation(forKey: "contents")?.beginTime == playing.beginTime)

        // The asset's bytes replaced under the same name: the new frames play from the first.
        host.update(document: document, assets: ["a.gif": animatedGIF(delays: [0.2, 0.2, 0.2])])
        host.step(frames: 1, of: 1 / 60)
        let replaced = try #require(layer.animation(forKey: "contents") as? CAKeyframeAnimation)
        #expect(replaced.values?.count == 3)
        #expect(replaced.beginTime > playing.beginTime)

        // Replay starts them over.
        host.restart()
        host.step(frames: 1, of: 1 / 60)
        #expect(try #require(layer.animation(forKey: "contents")).beginTime > replaced.beginTime)

        // Put away, it holds a frame and nothing plays.
        host.playsVideo = false
        host.step(frames: 1, of: 1 / 60)
        #expect(layer.animation(forKey: "contents") == nil)
        #expect(layer.contents != nil)
    }
}
