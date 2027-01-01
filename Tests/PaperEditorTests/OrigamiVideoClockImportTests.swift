import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Video File has two clocks (Playback Type): Synchronous keeps the time in the
/// engine (`_calculatePlayingTime`, Engine/builtins/video_patches.cpp), Asynchronous, the
/// default, follows the player.
@Suite struct OrigamiVideoClockImportTests {
    private typealias Port = OrigamiGraph.SourcePort
    let frame = 1.0 / 60.0
    let videoID: UInt64 = 7007

    func source(playbackType: Value?) -> (graph: OrigamiGraph, layer: Layer) {
        var layer = Layer(name: "Video", kind: .video)
        layer.set(.video, .text("clip.mov"))
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [
            videoID: .init(
                builtin: 7007, prototype: "builtin.layer.video", name: "Video",
                // LayerPorts tags, and Playback as Origami's archives spell it (Integer, tag 147).
                inputs: [Port(id: 70, name: "Enable", defaultValue: .bool(true), type: 5, tag: 1),
                         Port(id: 71, name: "Video", defaultValue: .text("clip.mov"), type: 13, tag: 23),
                         Port(id: 72, name: "Play", defaultValue: .bool(true), type: 5, tag: 141),
                         Port(id: 73, name: "Rate", defaultValue: .number(1), type: 3, tag: 144),
                         Port(id: 74, name: "Loop", defaultValue: .bool(true), type: 5, tag: 145),
                         Port(id: 75, name: "Scrub", defaultValue: .bool(false), type: 5, tag: 142),
                         Port(id: 76, name: "Scrub Time", defaultValue: .number(0), type: 3, tag: 143),
                         Port(id: 77, name: "Playback", defaultValue: .number(1), type: 6, tag: 147)],
                outputs: [Port(id: 81, name: "Current Time", type: 3),
                          Port(id: 82, name: "Duration", type: 3),
                          Port(id: 83, name: "Natural Size", type: 2, subtype: 2)]
            ),
        ]
        if let playbackType { graph.values[77] = playbackType }
        graph.patchOrder = [videoID]
        graph.layers[videoID] = layer
        graph.nodes[videoID] = PatchNode(kind: PatchKind.view, position: .zero, layerID: layer.id)
        return (graph, layer)
    }

    @Test func aSynchronousVideoKeepsItsTimeInAVideoClock() throws {
        let made = source(playbackType: .number(0))
        var graph = made.graph
        let layer = made.layer
        graph.values[74] = .bool(false)
        // Scrub comes from a cable: it goes to the clock, not to a seek.
        graph.connections = [(1, 11, videoID, 75)]
        var cables: [Connection] = []
        try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
        let clock = try #require(graph.generated.first { $0.kind == "origamiVideoClock" })
        let view = try #require(graph.nodes[videoID]).id
        #expect(!graph.generated.contains { $0.kind == "origamiVideoScrub" })
        #expect(graph.routedOutputs[videoID]?[81] == PortRef(node: clock.id, port: "time"))
        #expect(graph.routedOutputs[videoID]?[82] == PortRef(node: clock.id, port: "duration"))
        #expect(graph.routedOutputs[videoID]?[83]?.port == "size")
        #expect(graph.routedInputs[videoID]?[75] == PortRef(node: clock.id, port: "scrub"))
        #expect(clock.inputs["loop"] == .bool(false))
        #expect(clock.inputs["play"] == .bool(true))
        #expect(clock.inputs["rate"] == .number(1))
        for (output, input) in [("time", "time"), ("playing", "playing"), ("rate", "playbackRate")] {
            #expect(cables.contains(Connection(from: PortRef(node: clock.id, port: output), to: PortRef(node: view, port: input))))
        }

        var screen = Layer(kind: .screen, children: [layer])
        screen.set(.size, .size(Size2(width: 390, height: 844)))
        let document = Document(screen: screen, graph: Graph(nodes: Array(graph.nodes.values) + graph.generated, connections: cables))
        let reopened = try Document.decode(from: document.encoded())
        let currentTime = try #require(graph.routedOutputs[videoID]?[81])
        for document in [document, reopened] {
            let runtime = Runtime(document: document)
            runtime.setVideoDuration(0.04, for: "clip.mov")
            var times: [Double] = []
            for _ in 0..<6 {
                runtime.tick(dt: frame)
                times.append(runtime.outputValue(currentTime)?.numberValue ?? .nan)
            }
            // Held on the first frame, then the prototype's clock, held at the end (Loop off).
            let expected = [0, frame, 2 * frame, 0.04, 0.04, 0.04]
            #expect(zip(times, expected).allSatisfy { abs($0 - $1) < 1e-9 }, "\(times)")
            #expect(runtime.resolved.find(layer.id)?.playhead?.time == times.last)
        }
    }

    @Test func anAsynchronousVideoFollowsThePlayer() throws {
        for playbackType in [nil, Value.number(1)] {
            var graph = source(playbackType: playbackType).graph
            var cables: [Connection] = []
            try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
            #expect(!graph.generated.contains { $0.kind == "origamiVideoClock" })
            let time = try #require(graph.generated.first { $0.kind == PatchKind.videoTime })
            #expect(graph.routedOutputs[videoID]?[81] == PortRef(node: time.id, port: "time"))
            #expect(graph.generated.contains { $0.kind == "origamiVideoScrub" })
        }
    }

    @Test func aCabledPlaybackTypeImportsAsAsynchronousWithAWarning() throws {
        var graph = source(playbackType: .number(0)).graph
        graph.connections = [(1, 11, videoID, 77)]
        var cables: [Connection] = []
        try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
        #expect(!graph.generated.contains { $0.kind == "origamiVideoClock" })
        #expect(graph.warnings.contains { $0.contains("Playback") })
    }
}
