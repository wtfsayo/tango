import AppKit
import AVFoundation
import CoreVideo
import Foundation
import Testing
import PaperEngine
import PaperHost
import PaperModel
@testable import PaperRender
@testable import PaperEditor

/// Effects on Video and Lottie views: the frame at the playhead goes through the chain,
/// stored or cabled, in pictures of the prototype and in a renderer that keeps drawing; a
/// new frame is filtered as it comes, and cleared Effects show the frame as it is.
@MainActor @Suite struct MediaLayerEffectsTests {
    typealias RGB = (red: CGFloat, green: CGFloat, blue: CGFloat)
    static let invert = LayerEffect.Kind.invert.effect(0)

    /// A BGRA frame of one color, backed by an IOSurface as a player's frames are.
    nonisolated static func frame(_ color: RGB, side: Int = 64) -> sending CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()] as CFDictionary, &made)
        guard let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: side, height: side, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        context?.setFillColor(CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1))
        context?.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return buffer
    }

    /// A movie of a tenth of a second per color, one solid color each, every frame a keyframe.
    static func movie(_ colors: [RGB]) async throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("effects-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 1, AVVideoAllowFrameReorderingKey: false],
        ])
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        for (index, color) in colors.enumerated() {
            guard let buffer = frame(color) else { throw CocoaError(.fileWriteUnknown) }
            try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: buffer),
                                      with: CMTime(value: CMTimeValue(index), timescale: 10))
        }
        receiver.finish()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(colors.count), timescale: 10))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return try Data(contentsOf: url)
    }

    /// Half a second red, then half a second blue.
    static func redThenBlue() async throws -> Data {
        let red: RGB = (1, 0, 0), blue: RGB = (0, 0, 1)
        return try await movie(Array(repeating: red, count: 5) + Array(repeating: blue, count: 5))
    }

    /// A 100 × 100 animation of one second: a red half on the left for its first half second,
    /// on the right after.
    static let halves = Data("""
    {"v":"5.7.4","fr":30,"ip":0,"op":30,"w":100,"h":100,"layers":[
      {"ty":1,"ind":1,"nm":"Half","sw":50,"sh":100,"sc":"#ff0000","ip":0,"op":30,"st":0,
       "ks":{"a":{"a":0,"k":[0,0,0]},"s":{"a":0,"k":[100,100,100]},"r":{"a":0,"k":0},
             "o":{"a":0,"k":100},"p":{"a":1,"k":[
                {"t":0,"s":[0,0,0],"h":1},{"t":15,"s":[50,0,0],"h":1}]}}}]}
    """.utf8)

    /// A white 200 × 200 screen with a 100 × 100 media view at its top-left, stretched, on white.
    static func document(_ kind: LayerKind, source: String, time: Double, playing: Bool = false,
                         effects: [LayerEffect] = []) -> (document: PaperModel.Document, media: Layer) {
        var media = Layer(name: "Media", kind: kind, properties: [
            .size: .size(Size2(width: 100, height: 100)), .fill: .color(.white), .video: .text(source),
            .contentMode: .text("Stretch"), .time: .number(time), .playing: .bool(playing), .loops: .bool(false),
        ])
        if !effects.isEmpty { media.set(.effects, LayerEffect.stored(effects)) }
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .size: .size(Size2(width: 200, height: 200)), .fill: .color(.white),
        ], children: [media])
        return (PaperModel.Document(screen: screen), media)
    }

    static func rgb(_ color: NSColor?) -> RGB {
        (color?.redComponent ?? .nan, color?.greenComponent ?? .nan, color?.blueComponent ?? .nan)
    }

    /// The colors at points of the screen, y down, in each picture the steps take.
    static func colors(_ document: PaperModel.Document, assets: [String: Data], steps: [ViewerSnapshot.Step] = [.look],
                       at points: [Point2]) -> [[RGB]] {
        ViewerSnapshot.bitmaps(of: document, assets: assets, steps: steps).map { bitmap in
            points.map { rgb(bitmap.sRGBColorAt(x: Int($0.x), y: Int($0.y))) }
        }
    }

    /// The color at a point of the renderer's picture of one view, drawn through its Effects.
    static func color(of renderer: LayerRenderer, layer: LayerID, x: Int, y: Int) throws -> RGB {
        let picture = try #require(renderer.snapshot(layer: layer))
        return rgb(NSBitmapImageRep(cgImage: picture).sRGBColorAt(x: x, y: y))
    }

    static func isCyan(_ c: RGB) -> Bool { c.red < 0.25 && c.green > 0.75 && c.blue > 0.75 }
    static func isYellow(_ c: RGB) -> Bool { c.red > 0.75 && c.green > 0.75 && c.blue < 0.25 }
    static func isRed(_ c: RGB) -> Bool { c.red > 0.75 && c.green < 0.25 && c.blue < 0.25 }
    static func isBlue(_ c: RGB) -> Bool { c.red < 0.25 && c.green < 0.25 && c.blue > 0.75 }
    static func isWhite(_ c: RGB) -> Bool { c.red > 0.95 && c.green > 0.95 && c.blue > 0.95 }
    static func isBlack(_ c: RGB) -> Bool { c.red < 0.1 && c.green < 0.1 && c.blue < 0.1 }

    /// In a picture of the prototype, a stored Invert turns the red frame at 0.2 s cyan and the
    /// blue one at 0.7 s yellow, where the video stands; beside it the screen is untouched.
    @Test func aStoredChainFiltersTheVideoFrameAtThePlayhead() async throws {
        let assets = ["Clip.mov": try await Self.redThenBlue()]
        let points = [Point2(x: 50, y: 50), Point2(x: 150, y: 50)]
        let early = Self.colors(Self.document(.video, source: "Clip.mov", time: 0.2, effects: [Self.invert]).document,
                                assets: assets, at: points)[0]
        #expect(Self.isCyan(early[0]), "\(early)")
        #expect(Self.isWhite(early[1]), "\(early)")
        let late = Self.colors(Self.document(.video, source: "Clip.mov", time: 0.7, effects: [Self.invert]).document,
                               assets: assets, at: points)[0]
        #expect(Self.isYellow(late[0]), "\(late)")
        // Without Effects the frame is as the movie has it.
        let plain = Self.colors(Self.document(.video, source: "Clip.mov", time: 0.7).document, assets: assets, at: points)[0]
        #expect(Self.isBlue(plain[0]), "\(plain)")
    }

    /// One renderer, drawing on: the filtered picture follows a new playhead time, and clearing
    /// the Effects in the Inspector shows the frame itself again, in its own place. A video
    /// from the web with Effects is neither played nor fetched.
    @Test func aRendererFiltersEachNewFrameAndClearingShowsTheFrame() async throws {
        let assets = ["Clip.mov": try await Self.redThenBlue()]
        let made = Self.document(.video, source: "Clip.mov", time: 0.2, effects: [Self.invert])
        var document = made.document
        let clip = made.media
        var web = Layer(name: "Web", kind: .video, properties: [
            .position: .point(Point2(x: 100, y: 100)), .size: .size(Size2(width: 100, height: 100)),
            .video: .text("https://example.com/clip.mp4"), .playing: .bool(false),
        ])
        web.set(.effects, LayerEffect.stored([Self.invert]))
        document.screen.children.append(web)
        document = PaperModel.Document(screen: document.screen)
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.videoURL = { VideoFiles.url(for: $0, assets: assets) }
        var failures: [String] = []
        renderer.onVideoFailure = { failures.append($0) }
        let runtime = Runtime(document: document)
        func render(time: Double? = nil, effects: Value? = nil) {
            var edited = runtime.document
            edited.screen.update(clip.id) { layer in
                if let time { layer.set(.time, .number(time)) }
                if let effects { layer.set(.effects, effects) }
            }
            runtime.update(document: edited)
            runtime.tick(dt: 0)
            renderer.render(runtime.resolved)
        }
        render()
        #expect(Self.isCyan(try Self.color(of: renderer, layer: clip.id, x: 50, y: 50)))
        let content = try #require(renderer.layer(for: clip.id))
        #expect(content.isHidden && content.superlayer?.name == "Media")
        #expect(renderer.videoPlayer(for: web.id) == nil)

        render(time: 0.7)
        #expect(Self.isYellow(try Self.color(of: renderer, layer: clip.id, x: 50, y: 50)))

        render(effects: LayerEffectsEdit.clear.applied(to: LayerEffect.stored([Self.invert])))
        #expect(!content.isHidden && content.superlayer?.name != "Media")
        #expect(Self.isBlue(try Self.color(of: renderer, layer: clip.id, x: 50, y: 50)))
        #expect(renderer.videoPlayer(for: web.id) == nil)
        // The local movie played; the web one is left alone in a picture, not reported broken.
        #expect(failures.isEmpty, "\(failures)")
    }

    /// An Origami Video layer's stored Invert comes through the import without a warning and
    /// filters the frame the imported view shows.
    @Test func anImportedVideoLayersStoredEffectsAreDrawn() async throws {
        let assets = ["Clip.mov": try await Self.redThenBlue()]
        var b = OrigamiFixture.Builder()
        let chain = OrigamiLayerEffectsImportTests.effectsValue(&b, [Self.invert])
        var graph = OrigamiGraph(data: b.data, assets: [:], sourceProfile: .sRGB)
        graph.patches = [
            1: .init(builtin: 7007, prototype: "builtin.layer.video", name: "Clip", inputs: [
                OrigamiGraph.SourcePort(id: 11, name: "Effects", defaultTable: chain, type: 26, tag: 39),
            ], outputs: []),
        ]
        graph.patchOrder = [1]
        try graph.createNodes()
        #expect(!graph.warnings.contains { $0.contains("Effects") }, "\(graph.warnings)")
        var clip = try #require(graph.layers[1])
        clip.set(.video, .text("Clip.mov"))
        clip.set(.size, .size(Size2(width: 100, height: 100)))
        clip.set(.contentMode, .text("Stretch"))
        clip.set(.time, .number(0.2))
        clip.set(.playing, .bool(false))
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(Size2(width: 200, height: 200))], children: [clip])
        let document = try PaperModel.Document.decode(from: PaperModel.Document(screen: screen).encoded())
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.videoURL = { VideoFiles.url(for: $0, assets: assets) }
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        renderer.render(runtime.resolved)
        let center = try Self.color(of: renderer, layer: clip.id, x: 50, y: 50)
        #expect(Self.isCyan(center), "\(center)")
    }

    /// A Lottie animation playing on the prototype's clock, through a cabled Invert: the red
    /// half is cyan and the white fill black, on the left at first and on the right once the
    /// animation moves it. Cable removed, the animation shows as it is.
    @Test func aCabledChainFiltersAPlayingLottieFrameByFrame() throws {
        let assets = ["Halves.json": Self.halves]
        let made = Self.document(.lottie, source: "Halves.json", time: 0, playing: true)
        var document = made.document
        let lottie = made.media
        let invert = document.graph.add(PatchNode(kind: LayerEffect.Kind.invert.patchKind))
        let patch = try #require(document.graph.viewNode(layer: lottie.id)).id
        document.graph.connect(from: PortRef(node: invert, port: "effect"), to: PortRef(node: patch, port: LayerProperty.effects.rawValue))
        document = try PaperModel.Document.decode(from: document.encoded())
        let points = [Point2(x: 25, y: 50), Point2(x: 75, y: 50), Point2(x: 150, y: 50)]
        let pictures = Self.colors(document, assets: assets, steps: [.look, .wait(0.6), .look], at: points)
        try #require(pictures.count == 2)
        #expect(Self.isCyan(pictures[0][0]) && Self.isBlack(pictures[0][1]), "\(pictures[0])")
        #expect(Self.isBlack(pictures[1][0]) && Self.isCyan(pictures[1][1]), "\(pictures[1])")
        #expect(Self.isWhite(pictures[0][2]) && Self.isWhite(pictures[1][2]), "\(pictures)")

        document.graph.disconnect(input: PortRef(node: patch, port: LayerProperty.effects.rawValue))
        let plain = Self.colors(document, assets: assets, at: points)[0]
        #expect(Self.isRed(plain[0]) && Self.isWhite(plain[1]), "\(plain)")
    }

    /// A Lottie view's stored chain in one renderer: a new playhead time is filtered, and a
    /// chain switched off in the Inspector leaves the frame as it is.
    @Test func aStoredLottieChainFollowsThePlayheadAndSwitchesOff() throws {
        let (document, lottie) = Self.document(.lottie, source: "Halves.json", time: 0.2, effects: [Self.invert])
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.animationData = { $0 == "Halves.json" ? Self.halves : nil }
        let runtime = Runtime(document: document)
        func render(_ change: (inout Layer) -> Void) {
            var edited = runtime.document
            edited.screen.update(lottie.id, change)
            runtime.update(document: edited)
            runtime.tick(dt: 0)
            renderer.render(runtime.resolved)
        }
        render { _ in }
        #expect(Self.isCyan(try Self.color(of: renderer, layer: lottie.id, x: 25, y: 50)))
        #expect(Self.isBlack(try Self.color(of: renderer, layer: lottie.id, x: 75, y: 50)))
        render { $0.set(.time, .number(0.7)) }
        #expect(Self.isBlack(try Self.color(of: renderer, layer: lottie.id, x: 25, y: 50)))
        #expect(Self.isCyan(try Self.color(of: renderer, layer: lottie.id, x: 75, y: 50)))
        render { $0.set(.effects, LayerEffectsEdit.enabled(0, false).applied(to: $0.value(.effects))) }
        #expect(try #require(renderer.layer(for: lottie.id)).isHidden == false)
        #expect(Self.isWhite(try Self.color(of: renderer, layer: lottie.id, x: 25, y: 50)))
        #expect(Self.isRed(try Self.color(of: renderer, layer: lottie.id, x: 75, y: 50)))
    }

    /// A playing video's frames are IOSurfaces, which an offscreen picture leaves out: the
    /// frame showing stands in while the filtered picture is made, and the surface is put back.
    /// A frame a player shows between renders is filtered too.
    @Test func aPlayersFrameIsFilteredAndSoIsOneThatArrivesBetweenRenders() throws {
        let content = CALayer()
        content.bounds = CGRect(x: 0, y: 0, width: 40, height: 40)
        content.position = CGPoint(x: 20, y: 20)
        let picture = CALayer()
        picture.frame = content.bounds
        content.addSublayer(picture)
        var showing = try #require(Self.frame((1, 0, 0)))
        let surface = { (buffer: CVPixelBuffer) in CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() }
        picture.contents = surface(showing)
        let host = LayerEffectsHost()
        host.liveFrame = (picture: picture, buffer: { showing })
        host.host(content, name: "Clip")
        host.draw([Self.invert], scale: 1)

        func filtered() throws -> RGB {
            let contents = try #require(host.output.contents)
            #expect(CFGetTypeID(contents as CFTypeRef) == CGImage.typeID)
            return Self.rgb(NSBitmapImageRep(cgImage: contents as! CGImage).sRGBColorAt(x: 20, y: 20))
        }
        #expect(Self.isCyan(try filtered()))
        #expect(content.isHidden)
        let shown = try #require(picture.contents)
        #expect(CFGetTypeID(shown as CFTypeRef) != CGImage.typeID)

        showing = try #require(Self.frame((0, 0, 1)))
        picture.contents = surface(showing)
        host.redraw()
        #expect(Self.isYellow(try filtered()))
        #expect(content.isHidden)
    }
}
