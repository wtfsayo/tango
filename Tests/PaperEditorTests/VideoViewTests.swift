import AppKit
import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperFixtures
import PaperHost
import PaperModel
import PaperRender
@testable import PaperEditor

/// Video views in the editor, in pictures and for agents (spec 7.7).
@Suite struct VideoViewTests {
    private func call(_ store: DocumentStore, _ name: String, _ input: [String: Any]) -> AssistantToolResult {
        AssistantToolbox(store: store).call(name, input: input)
    }

    private func png(_ bitmap: NSBitmapImageRep?) -> Data? { bitmap?.representation(using: .png, properties: [:]) }

    @Test func aVideoIsAddedWithItsPatchAndAVideoTimeAttachesOnlyToOne() throws {
        let store = DocumentStore()
        let id = store.addView(.video)
        let video = try #require(store.document.layer(id))
        #expect(video.type == .video)
        #expect(store.document.graph.viewNode(layer: id) != nil)
        let shown = try #require(store.document.graph.viewNode(layer: id)).shownPorts ?? ViewType.video.preset
        #expect(shown.contains("playing"))
        #expect(LibraryItem.views.contains(.view(.video)))
        #expect(DocumentStore.touchPatchKinds.contains(PatchKind.videoTime))
        #expect(DocumentStore.viewKind(for: PatchKind.videoTime) == .video)
        store.addTouchPatch(PatchKind.videoTime, for: id)
        #expect(store.document.graph.nodes.contains { $0.kind == PatchKind.videoTime && $0.layerID == id })
    }

    @Test func anAgentCanAddAVideoAndFollowIt() throws {
        let store = DocumentStore()
        let built = call(store, "edit_document", ["operations": [
            ["op": "add_view", "kind": "video", "name": "Clip", "ref": "clip", "properties": [
                "video": "Sunset.mov", "playing": false, "time": 1.5, "contentMode": "Fit",
            ]],
            ["op": "add_view", "kind": "text", "name": "Label", "ref": "label"],
            ["op": "add_patch", "kind": "videoTime", "view": "clip", "ref": "time"],
            // A Video Time only fits a video.
            ["op": "add_patch", "kind": "videoTime", "view": "label"],
        ] as [[String: Any]]])
        #expect(built.text.contains("attaches to a view of kind video"))
        let clip = try #require(store.document.screen.children.first)
        #expect(clip.kind == .video)
        #expect(clip.value(.time).numberValue == 1.5)
        #expect(clip.value(.contentMode).textValue == "Fit")
        #expect(!clip.value(.playing).boolValue)
        #expect(store.document.graph.nodes.count { $0.kind == PatchKind.videoTime } == 1)

        let reference = AssistantPrompt.reference(registry: .standard, components: [])
        for word in ["`video`", "`videoTime`", "playbackRate", "jump there"] {
            #expect(reference.contains(word), "\(word)")
        }
    }

    @Test func anAgentCanMeterAMovieButNotALottieAnimation() throws {
        let store = DocumentStore()
        let built = call(store, "edit_document", ["operations": [
            ["op": "add_view", "kind": "video", "ref": "clip"],
            ["op": "add_view", "kind": "lottie", "ref": "animation"],
            ["op": "add_patch", "kind": "origamiVideoMetering", "view": "clip", "ref": "source"],
            ["op": "add_patch", "kind": "origamiAudioMeter", "ref": "levels"],
            ["op": "connect", "from": "source", "output": "metering", "to": "levels", "input": "metering"],
            ["op": "add_patch", "kind": "origamiVideoMetering", "view": "animation"],
            ["op": "add_patch", "kind": "origamiVideoMetering"],
        ] as [[String: Any]]])
        #expect(built.text.contains("attaches to a view of kind video"))
        #expect(built.text.contains("needs a"))
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        let clip = try #require(reopened.screen.children.first { $0.kind == .video })
        let meters = reopened.graph.nodes.filter { $0.kind == "origamiVideoMetering" }
        #expect(meters.map(\.layerID) == [clip.id])
        let source = try #require(meters.first)
        let levels = try #require(reopened.graph.nodes.first { $0.kind == "origamiAudioMeter" })
        #expect(reopened.graph.connections.contains {
            $0.from == PortRef(node: source.id, port: "metering") && $0.to == PortRef(node: levels.id, port: "metering")
        })
    }

    @Test func lottieUsesThePrototypeClockAndRendersDistinctFrames() throws {
        let data = Data("""
        {"v":"5.7.4","fr":30,"ip":0,"op":30,"w":100,"h":100,"layers":[
          {"ty":1,"ind":1,"nm":"Tile","sw":30,"sh":30,"sc":"#ff0000","ip":0,"op":30,"st":0,
           "ks":{"a":{"a":0,"k":[0,0,0]},"s":{"a":0,"k":[100,100,100]},"r":{"a":0,"k":0},
                 "o":{"a":0,"k":100},"p":{"a":1,"k":[
                    {"t":0,"s":[0,20,0],"h":1},{"t":12,"s":[60,20,0],"h":1}]}}}]}
        """.utf8)
        #expect(!LottieSurface.canPlay(Data("{}".utf8)))
        #expect(LottieSurface.canPlay(data))
        let store = DocumentStore()
        let name = store.addAsset(data, named: "Tile.json")
        let id = store.addView(.lottie)
        store.setProperty(.video, of: id, to: .text(name))
        store.setProperty(.playing, of: id, to: .bool(true))
        store.addTouchPatch(PatchKind.videoTime, for: id)
        #expect(store.document.graph.nodes.contains { $0.kind == PatchKind.videoTime && $0.layerID == id })
        let steps: [ViewerSnapshot.Step] = [.look, .wait(0.6), .look]
        let pictures = try ViewerSnapshot.bitmaps(of: store.document, assets: store.assets, steps: steps).map { try #require(png($0)) }
        try #require(pictures.count == 2)
        #expect(pictures[0] != pictures[1])
        let view = ViewerView(store: store, sendsRequests: false)
        view.advance(by: 1.0 / 60)
        #expect(view.runtime.videoDuration(of: name) == 1)
    }

    @Test func picturesShowTheFrameAtThePlayheadEveryTime() throws {
        let item = try #require(Gallery.item("video"))
        let package = item.package()
        #expect(package.assets[SampleDocuments.VideoScrubbing.clipName] != nil)
        // The clip ships small.
        #expect((package.assets.values.first?.count ?? .max) < 1_000_000)

        let steps: [ViewerSnapshot.Step] = [.wait(0.5), .look, .wait(1.5), .look]
        let first = ViewerSnapshot.bitmaps(of: package.document, assets: package.assets, steps: steps).map(png)
        let again = ViewerSnapshot.bitmaps(of: package.document, assets: package.assets, steps: steps).map(png)
        #expect(first.count == 2)
        #expect(first[0] != first[1])
        #expect(first == again)

        // The renderer was told how long the clip is, so the knob follows it.
        let store = DocumentStore(package: package)
        let view = ViewerView(store: store, sendsRequests: false)
        view.advance(by: 1.0 / 60)
        #expect(view.runtime.videoDuration(of: SampleDocuments.VideoScrubbing.clipName).map { abs($0 - 4) < 0.05 } == true)
        #expect(view.runtime.videoSize(of: SampleDocuments.VideoScrubbing.clipName) == Size2(width: 480, height: 270))
    }

    @Test func aVideoWithNothingToPlayOrFromTheWebShowsAPlaceholderInPictures() {
        var screen = Layer(kind: .screen)
        var missing = Layer.new(.video, name: "Missing")
        missing.set(.video, .text("nowhere.mov"))
        var web = Layer.new(.video, name: "Web")
        web.set(.video, .text("https://example.com/clip.mp4"))
        web.set(.position, .point(Point2(x: 0, y: 200)))
        screen.children = [Layer.new(.video), missing, web]
        // Nothing is fetched, and nothing goes wrong.
        let picture = ViewerSnapshot.bitmap(of: PaperModel.Document(screen: screen))
        #expect(picture != nil)
        #expect(VideoFiles.url(for: "https://example.com/clip.mp4", assets: [:])?.host == "example.com")
        #expect(VideoFiles.url(for: "nowhere.mov", assets: [:]) == nil)
        #expect(VideoFiles.url(for: "file:///etc/hosts", assets: [:]) == nil)
    }

    @Test func theRendererOnlyPlaysInAViewerOnScreen() throws {
        let package = try #require(Gallery.item("video")).package()
        let renderer = LayerRenderer()
        #expect(!renderer.playsVideo)
        var durations: [String: Double] = [:]
        var sizes: [String: Size2] = [:]
        renderer.videoURL = { VideoFiles.url(for: $0, assets: package.assets) }
        renderer.onVideoDuration = { durations[$0] = $1 }
        renderer.onVideoSize = { sizes[$0] = $1 }
        let runtime = Runtime(document: package.document)
        runtime.tick(dt: 1.0 / 60)
        renderer.render(runtime.resolved)
        let clip = SampleDocuments.videoScrubbing().clip
        let layer = try #require(renderer.layer(for: package.document.screen.children.first { $0.kind == .video }?.id ?? clip))
        #expect(layer.sublayers?.first?.contents != nil)
        let id = try #require(package.document.screen.children.first { $0.kind == .video }?.id)
        let frame = try #require(renderer.videoFrame(layer: id, source: SampleDocuments.VideoScrubbing.clipName))
        #expect(frame.width == 480 && frame.height == 270)
        #expect(renderer.videoFrame(layer: id, source: "replacement.mov") == nil)
        #expect(durations[SampleDocuments.VideoScrubbing.clipName] != nil)
        #expect(sizes[SampleDocuments.VideoScrubbing.clipName] == Size2(width: 480, height: 270))
        let url = try #require(VideoFiles.url(for: SampleDocuments.VideoScrubbing.clipName, assets: package.assets))
        #expect(VideoStills.shared.naturalSize(of: url) == Size2(width: 480, height: 270))
    }
}
