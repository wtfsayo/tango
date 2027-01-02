import CoreGraphics
import Foundation
import ImageIO
import QuartzCore
import Testing
import UniformTypeIdentifiers
import PaperEngine
import PaperModel
@testable import PaperRender

/// A GIF of one solid frame per delay, each a different gray (DRImageAnimatedGIFTests.mm).
private func animatedGIF(delays: [Double], width: Int = 2, height: Int = 2) -> Data {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, delays.count, nil)!
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for (index, delay) in delays.enumerated() {
        let gray = CGFloat(index + 1) / CGFloat(delays.count)
        context.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary
        CGImageDestinationAddImage(destination, context.makeImage()!, properties)
    }
    CGImageDestinationFinalize(destination)
    return data as Data
}

@Suite struct AnimatedGIFTests {
    // MARK: Frames

    @Test func framesKeepTheirDelaysAndShorterOnesAreRaised() throws {
        let image = try #require(AnimatedImage.decode(animatedGIF(delays: [0.5, 0.25, 0.01])))
        #expect(image.frames.count == 3)
        #expect(abs(image.duration - 0.766) < 1e-6)
        #expect(zip(image.endTimes, [0.5, 0.75, 0.766]).allSatisfy { abs($0 - $1) < 1e-6 })
        // Each frame shows for its own delay, the raised one included.
        #expect(image.frame(at: 0) == 0 && image.frame(at: 0.49) == 0)
        #expect(image.frame(at: 0.5) == 1 && image.frame(at: 0.74) == 1)
        #expect(image.frame(at: 0.76) == 2)
        #expect(abs(image.phase(after: 0.766 * 3 + 0.6) - 0.6) < 1e-6)

        let animation = image.animation(beginTime: 7)
        #expect(animation.keyPath == "contents")
        #expect(animation.values?.count == 3)
        #expect(abs(animation.duration - 0.766) < 1e-6)
        let keyTimes = try #require(animation.keyTimes).map(\.doubleValue)
        #expect(keyTimes.count == 4)
        #expect(zip(keyTimes, [0, 0.5 / 0.766, 0.75 / 0.766, 1]).allSatisfy { abs($0 - $1) < 1e-6 })
        #expect(animation.calculationMode == .discrete)
        #expect(animation.repeatCount == .infinity)
        #expect(!animation.isRemovedOnCompletion)
        #expect(animation.beginTime == 7)
    }

    @Test func aFrameWithoutADelayNeverGoesUnderTheMinimum() throws {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 2, nil))
        let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for gray in [0.2, 0.8] {
            context.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        }
        CGImageDestinationFinalize(destination)
        let image = try #require(AnimatedImage.decode(data as Data))
        // ImageIO may report its own default; whatever it reads, a frame never goes under the minimum.
        #expect(image.endTimes[0] >= AnimatedImage.minimumDelay)
        #expect(image.frames.count == 2)
    }

    @Test func onlyAGIFOfSeveralFramesWithinTheLimitsMoves() throws {
        #expect(AnimatedImage.decode(Data("not an image".utf8)) == nil)
        #expect(AnimatedImage.decode(animatedGIF(delays: [0.1])) == nil)
        // A PNG never reaches ImageIO's GIF reader.
        let png = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
        let frame = try #require(AnimatedImage.decode(animatedGIF(delays: [0.1, 0.1]))?.frames.first)
        CGImageDestinationAddImage(destination, frame, nil)
        CGImageDestinationFinalize(destination)
        #expect(AnimatedImage.decode(png as Data) == nil)
        // Too wide, or too many frames: the still shows instead.
        #expect(AnimatedImage.decode(animatedGIF(delays: [0.1, 0.1], width: AnimatedImage.mostSide + 1, height: 1)) == nil)
        #expect(AnimatedImage.decode(animatedGIF(delays: Array(repeating: 0.1, count: AnimatedImage.mostFrames + 1), width: 1, height: 1)) == nil)
    }

    // MARK: Playing in an imported Image view

    private struct Fixture {
        let renderer = LayerRenderer()
        let root: Layer
        let view: Layer
        let still: CGImage
        var frames: AnimatedImage

        init(mode: String = "Fill", imported: Bool = true, effects: Value? = nil) throws {
            let frames = try #require(AnimatedImage.decode(animatedGIF(delays: [0.5, 0.25, 0.25])))
            let still = frames.frames[0]
            self.frames = frames
            self.still = still
            var view = Layer(name: "GIF", kind: .image, properties: [
                .size: .size(Size2(width: 20, height: 20)), .image: .text("a.gif"), .contentMode: .text(mode),
            ])
            view.origamiTransform = imported
            if let effects { view.set(.effects, effects) }
            var root = Layer(kind: .screen, children: [view])
            root.set(.size, .size(Size2(width: 20, height: 20)))
            self.view = view
            self.root = root
            renderer.contentsScale = 1
            renderer.imageProvider = { $0 == "a.gif" ? still : nil }
            renderer.animatedImageProvider = { $0 == "a.gif" ? frames : nil }
        }

        var layer: ImageLayer { renderer.layer(for: view.id) as! ImageLayer }
        var playing: CAKeyframeAnimation? { layer.animation(forKey: ImageLayer.animationKey) as? CAKeyframeAnimation }

        func render() { renderer.render(ResolvedLayer(root)) }
    }

    @Test func aPictureOfTheViewIsItsStill() throws {
        let fixture = try Fixture()
        fixture.render()
        #expect(fixture.playing == nil)
        #expect(fixture.layer.contents as! CGImage === fixture.still)
        #expect(fixture.layer.animated == nil)
    }

    @Test func playsAcrossFramesWithoutStartingOver() throws {
        let fixture = try Fixture()
        fixture.render()
        var now: CFTimeInterval = 100
        fixture.layer.clock = { now }
        fixture.renderer.playsVideo = true
        fixture.render()
        let first = try #require(fixture.playing)
        #expect(first.beginTime == 100)
        #expect(first.values?.count == 3)
        // The model keeps the still; the animation moves over it.
        #expect(fixture.layer.contents as! CGImage === fixture.still)
        for _ in 0..<5 {
            now += 1 / 60
            fixture.render()
        }
        #expect(fixture.playing?.beginTime == 100)
    }

    @Test func heldPlayingAgainAndReplayed() throws {
        let fixture = try Fixture()
        fixture.render()
        var now: CFTimeInterval = 100
        fixture.layer.clock = { now }
        fixture.renderer.playsVideo = true
        fixture.render()

        // Put away 2.1 loops and 0.6 s in: the second frame holds.
        now = 100 + 2 + 0.6
        fixture.renderer.playsVideo = false
        #expect(fixture.playing == nil)
        #expect(fixture.layer.contents as! CGImage === fixture.frames.frames[1])
        now += 30
        fixture.render()
        #expect(fixture.layer.contents as! CGImage === fixture.frames.frames[1])

        // Shown again, it goes on from where it was.
        fixture.renderer.playsVideo = true
        fixture.render()
        let resumed = try #require(fixture.playing)
        #expect(abs(resumed.beginTime - (now - 0.6)) < 1e-6)

        // The prototype starts over: so do the frames.
        now += 0.3
        fixture.renderer.restartAnimatedImages()
        #expect(fixture.playing?.beginTime == now)
        fixture.render()
        #expect(fixture.playing?.beginTime == now)

        // Held, a replay shows the still again.
        now += 0.6
        fixture.renderer.playsVideo = false
        fixture.render()
        #expect(fixture.layer.contents as! CGImage === fixture.frames.frames[1])
        fixture.renderer.restartAnimatedImages()
        fixture.render()
        #expect(fixture.layer.contents as! CGImage === fixture.still)
    }

    @Test func otherBytesStartFromTheirFirstFrame() throws {
        var fixture = try Fixture()
        fixture.render()
        var now: CFTimeInterval = 100
        fixture.layer.clock = { now }
        fixture.renderer.playsVideo = true
        fixture.render()
        now += 0.4
        let replaced = try #require(AnimatedImage.decode(animatedGIF(delays: [0.2, 0.2])))
        fixture.frames = replaced
        fixture.renderer.animatedImageProvider = { $0 == "a.gif" ? replaced : nil }
        fixture.render()
        let playing = try #require(fixture.playing)
        #expect(playing.beginTime == now)
        #expect(playing.values?.count == 2)
        #expect(fixture.layer.animated === replaced)

        // A picture that does not move takes the frames off.
        fixture.renderer.animatedImageProvider = { _ in nil }
        fixture.render()
        #expect(fixture.playing == nil)
        #expect(fixture.layer.animated == nil)
    }

    @Test func tileNativeAndFilteredViewsDoNotPlay() throws {
        for fixture in [try Fixture(mode: "Tile"), try Fixture(imported: false)] {
            fixture.renderer.playsVideo = true
            fixture.render()
            #expect(fixture.playing == nil)
            #expect(fixture.layer.animated == nil)
        }
        // A filtered view is drawn from its contents: it holds the frame it is on.
        let filtered = try Fixture(effects: LayerEffect.stored([LayerEffect.Kind.invert.effect(0)]))
        filtered.renderer.playsVideo = true
        filtered.render()
        #expect(filtered.playing == nil)
        #expect(filtered.layer.animated === filtered.frames)
    }
}
