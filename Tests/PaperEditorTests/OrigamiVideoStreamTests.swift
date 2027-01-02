import Foundation
import Testing
import PaperModel
import PaperEngine
import PaperHost
@testable import PaperRender
@testable import PaperEditor

@MainActor @Suite struct OrigamiVideoStreamTests {
    private let url = "https://media.example.org/show/index.m3u8?track=1"
    private typealias Port = OrigamiGraph.SourcePort

    private func imported() throws -> (OrigamiGraph, PaperModel.Document) {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 7012, prototype: "builtin.layer.hls", name: "Broadcast", inputs: [
            // None of the saved labels identify the control. An unrelated "Video"
            // must not become the view's source, even after disconnecting the adapter.
            Port(id: 1, name: "Play", defaultValue: .bool(true), type: 5, tag: 1),
            Port(id: 2, name: "Video", defaultValue: .text(""), type: 11, tag: 148),
            Port(id: 3, name: "Scrub", defaultValue: .bool(true), type: 5, tag: 141),
            Port(id: 4, name: "Volume", defaultValue: .number(1.5), type: 3, tag: 144),
            Port(id: 5, name: "Enable", defaultValue: .bool(false), type: 5, tag: 145),
            Port(id: 6, name: "Play", defaultValue: .bool(false), type: 5, tag: 142),
            Port(id: 7, name: "Rate", defaultValue: .number(5), type: 3, tag: 143),
            Port(id: 8, name: "", defaultValue: .number(0.3), type: 3, tag: 146),
            Port(id: 9, name: "Loop", defaultValue: .number(1), type: 6, subtype: 2, tag: 26),
            Port(id: 10, name: "Video", defaultValue: .text("unrelated.mov"), type: 11, tag: 999),
        ], outputs: [
            Port(id: 11, name: "Duration", type: 3, tag: 1001),
            Port(id: 12, name: "Current Time", type: 3, tag: 1002),
            Port(id: 13, name: "", type: 2, subtype: 2, tag: 1004),
        ])
        graph.values[2] = .text(url)
        try graph.createNodes()
        let layer = try #require(graph.layers[1])
        #expect(layer.value(.video) == .text(""))
        #expect(graph.ports[1]?[10] == nil)
        let screen = Layer(kind: .screen, children: [layer])
        var cables: [Connection] = []
        try graph.connectMedia(screen: screen, cables: &cables)
        let document = PaperModel.Document(screen: screen, graph: Graph(nodes: Array(graph.nodes.values) + graph.generated, connections: cables))
        return (graph, try PaperModel.Document.decode(from: document.encoded()))
    }

    @Test func streamUsesPlayerReadbackRatherThanPrototypeTimeOrScrubTarget() throws {
        let (graph, saved) = try imported()
        var document = saved
        let id = try #require(graph.layers[1]?.id)
        let time = try #require(graph.routedOutputs[1]?[11])
        let duration = try #require(graph.routedOutputs[1]?[12])
        let size = try #require(graph.routedOutputs[1]?[13])
        let runtime = Runtime(document: document)
        for _ in 0..<4 { runtime.tick(dt: 0.1) }
        let view = try #require(runtime.resolved.find(id))
        #expect(view.kind == .video)
        #expect(view.value(.contentMode) == .text("Fit"))
        #expect(view.value(.playbackRate) == .number(1.5))
        #expect(view.value(.loops) == .bool(false))
        #expect(view.value(.volume) == .number(0.3))
        #expect(VideoStream.address(view.value(.video).textValue) == url)
        #expect(runtime.outputValue(time) == .number(0))
        #expect(runtime.outputValue(duration) == .number(0))
        #expect(runtime.outputValue(size) == .size(.zero))
        #expect(!runtime.needsAnotherFrame)

        let dimensions = Size2(width: 1280, height: 720)
        runtime.videoStreamReading = { _ in .init(time: 2, duration: 30, size: dimensions) }
        runtime.setNeedsFrame()
        runtime.tick(dt: 0.1)
        runtime.tick(dt: 0.1)
        #expect(runtime.resolved.find(id)?.playhead == Playhead(time: 2, isPlaying: true))
        #expect(runtime.outputValue(duration) == .number(30))
        #expect(runtime.outputValue(size) == .size(dimensions))

        let scrub = try #require(graph.routedInputs[1]?[6])
        let control = document.graph.add(PatchNode(kind: "value", inputs: ["value": .bool(true)], valueType: .bool))
        document.graph.connect(from: .init(node: control, port: "value"), to: scrub)
        runtime.update(document: document)
        runtime.tick(dt: 0.1)
        runtime.tick(dt: 0.1)
        #expect(runtime.resolved.find(id)?.value(.time) == .number(5))
        #expect(runtime.resolved.find(id)?.playhead == Playhead(time: 2, isPlaying: false))
        #expect(runtime.outputValue(time) == .number(2))
        // DRAVPlayerLayer._updateLength reports zero for indefinite duration;
        // currentTime is bounded by that length even for a moving live stream.
        runtime.videoStreamReading = { _ in .init(time: 42, duration: .nan, size: dimensions) }
        runtime.setNeedsFrame()
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(time) == .number(0))
        #expect(runtime.outputValue(duration) == .number(0))
        #expect(runtime.outputValue(size) == .size(dimensions))
        document.screen.children[0].set(.visible, .bool(false))
        runtime.update(document: document)
        runtime.tick(dt: 0)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(duration) == .number(0))
        #expect(runtime.outputValue(size) == .size(.zero))
    }

    @Test func playRateLoopAndVolumeCanBeDrivenWithoutApprovingPlayback() throws {
        let (graph, saved) = try imported()
        var document = saved
        let view = try #require(graph.nodes[1])
        let layer = try #require(view.layerID)
        let controls: [(UInt64, Value)] = [(3, .bool(false)), (4, .number(0.5)), (5, .bool(true)), (8, .number(0.8))]
        for (id, value) in controls {
            let port = try #require(graph.ports[1]?[id])
            let control = document.graph.add(PatchNode(kind: "value", inputs: ["value": value], valueType: value.type))
            document.graph.connect(from: .init(node: control, port: "value"), to: .init(node: view.id, port: port))
        }
        let host = PrototypeHost(package: DocumentPackage(document: document, assets: [:]), startsAtOnce: false)
        host.playsVideo = true
        host.start()
        let resolved = try #require(host.runtime.resolved.find(layer))
        #expect(resolved.value(.playing) == .bool(false))
        #expect(resolved.value(.playbackRate) == .number(0.5))
        #expect(resolved.value(.loops) == .bool(true))
        #expect(resolved.value(.volume) == .number(0.8))
        #expect(host.renderer.videoPlayer(for: layer) == nil)
        #expect(host.renderer.videoURL?(resolved.value(.video).textValue) == nil)
    }

    @Test func changingACabledAddressCannotReusePermissionOrResolveAnAsset() throws {
        let (graph, saved) = try imported()
        let input = try #require(graph.routedInputs[1]?[2])
        var document = saved
        let control = document.graph.add(PatchNode(kind: "value", inputs: ["value": .text(url)], valueType: .text))
        document.graph.connect(from: .init(node: control, port: "value"), to: input)
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let source = try #require(runtime.resolved.children.first?.value(.video).textValue)
        let package = DocumentPackage(document: PaperModel.Document(), assets: [source: Data([1]), "clip.mov": Data([2])])
        // No Video views in these hosts: probe the real URL provider without loading AVFoundation.
        let host = PrototypeHost(package: package)
        host.playsVideo = true
        #expect(host.renderer.videoURL?(source) == nil)
        host.setStreamAllowed(true, for: source)
        #expect(host.renderer.videoURL?(source)?.absoluteString == url)
        host.playsVideo = false
        #expect(host.renderer.videoURL?(source) == nil)
        host.playsVideo = true
        for address in [url + "2", "clip.mov", "file:///etc/hosts", "data:text/plain,Hello", "http://media.example.org",
                        "https://localhost/a", "https://127.0.0.1/a", "https://user:pass@media.example.org", "https://media.example.org:8080/a"] {
            document.graph.update(control) { $0.inputs["value"] = .text(address) }
            runtime.update(document: document)
            runtime.tick(dt: 0)
            let changed = try #require(runtime.resolved.children.first?.value(.video).textValue)
            #expect(VideoStream.address(changed) == address)
            #expect(host.renderer.videoURL?(changed) == nil)
            if address != url + "2" {
                host.setStreamAllowed(true, for: changed)
                #expect(host.renderer.videoURL?(changed) == nil)
            }
        }
        host.setStreamAllowed(false, for: source)
        #expect(host.renderer.videoURL?(source) == nil)
        host.setStreamAllowed(true, for: source)
        #expect(host.renderer.videoURL?(source)?.absoluteString == url)
        let fresh = PrototypeHost(package: package)
        fresh.playsVideo = true
        #expect(fresh.renderer.videoURL?(source) == nil)
        for other in [PrototypeHost(package: package, sendsRequests: false), PrototypeHost(package: package, reachesLocalNetwork: false)] {
            other.playsVideo = true
            other.setStreamAllowed(true, for: source)
            #expect(other.renderer.videoURL?(source) == nil)
        }
    }
}
