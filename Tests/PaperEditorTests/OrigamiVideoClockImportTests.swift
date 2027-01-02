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
        layer.origamiTransform = true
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
        let duration = try #require(graph.routedOutputs[videoID]?[82])
        let naturalSize = try #require(graph.routedOutputs[videoID]?[83])
        let size = Size2(width: 1280, height: 720)
        for document in [document, reopened] {
            let runtime = Runtime(document: document)
            runtime.setVideoDuration(0.04, for: "clip.mov")
            runtime.setVideoSize(size, for: "clip.mov")
            var times: [Double] = []
            for index in 0..<6 {
                runtime.tick(dt: frame)
                #expect(runtime.outputValue(duration) == .number(index < 2 ? 0 : 0.04))
                #expect(runtime.outputValue(naturalSize) == .size(index < 2 ? .zero : size))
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
            let made = source(playbackType: playbackType)
            var graph = made.graph
            var layer = made.layer
            layer.set(.playing, .bool(true))
            layer.set(.playbackRate, .number(1))
            graph.layers[videoID] = layer
            graph.values[76] = .number(2)
            var cables: [Connection] = []
            let screen = Layer(kind: .screen, children: [layer])
            try graph.connectMedia(screen: screen, cables: &cables)
            let current = try #require(graph.routedOutputs[videoID]?[81])
            let duration = try #require(graph.routedOutputs[videoID]?[82])
            let naturalSize = try #require(graph.routedOutputs[videoID]?[83])
            let scrub = try #require(graph.routedInputs[videoID]?[75])
            let control = PatchNode(kind: "microphone")
            cables.append(Connection(from: .init(node: control.id, port: "available"), to: scrub))
            let nodes = Array(graph.nodes.values) + graph.generated + [control]
            let document = Document(screen: screen, graph: Graph(nodes: nodes, connections: cables))
            let runtime = Runtime(document: try Document.decode(from: document.encoded()))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(current) == .number(0))
            #expect(runtime.resolved.find(layer.id)?.playhead?.time == 0)
            let size = Size2(width: 1280, height: 720)
            runtime.setVideoDuration(4, for: "clip.mov")
            runtime.setVideoSize(size, for: "clip.mov")
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(current) == .number(0))
            #expect(runtime.outputValue(duration) == .number(0))
            #expect(runtime.outputValue(naturalSize) == .size(.zero))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(current) == .number(frame))
            #expect(runtime.outputValue(duration) == .number(4))
            #expect(runtime.outputValue(naturalSize) == .size(size))

            // The scrub takes over immediately, even while Play is on.
            runtime.setDevice("microphone.available", .bool(true))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(current) == .number(2))
            #expect(runtime.resolved.find(layer.id)?.playhead?.time == 2)
            #expect(runtime.resolved.find(layer.id)?.playhead?.isPlaying == false)

            runtime.setDevice("microphone.available", .bool(false))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(current) == .number(2))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(current) == .number(2 + frame))

            // Seeking to the same time again must still move the player back.
            runtime.setDevice("microphone.available", .bool(true))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(current) == .number(2))
            #expect(runtime.resolved.find(layer.id)?.playhead?.time == 2)
            #expect(runtime.resolved.find(layer.id)?.playhead?.isPlaying == false)

            // A released seek belongs to the old player, not to its replacement.
            runtime.setDevice("microphone.available", .bool(false))
            var replacement = document
            replacement.screen.children[0].set(.video, .text("next.mov"))
            runtime.setVideoDuration(6, for: "next.mov")
            runtime.update(document: replacement)
            runtime.tick(dt: frame)
            #expect(runtime.resolved.find(layer.id)?.playhead?.time == 0)
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(current) == .number(0))
            #expect(runtime.outputValue(duration) == .number(0))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(current) == .number(frame))
            #expect(runtime.outputValue(duration) == .number(6))
        }
    }

    @Test func asynchronousReadbackWaitsForThePlayerButAHeldSeekIsImmediateWhenReady() throws {
        let made = source(playbackType: .number(1))
        var graph = made.graph
        graph.values[76] = .number(8)
        let screen = Layer(kind: .screen, children: [made.layer])
        var cables: [Connection] = []
        try graph.connectMedia(screen: screen, cables: &cables)
        let current = try #require(graph.routedOutputs[videoID]?[81])
        let scrub = try #require(graph.routedInputs[videoID]?[75])
        let control = PatchNode(kind: "microphone")
        cables.append(Connection(from: .init(node: control.id, port: "available"), to: scrub))
        let nodes = Array(graph.nodes.values) + graph.generated + [control]
        let runtime = Runtime(document: Document(screen: screen, graph: Graph(nodes: nodes, connections: cables)))
        for _ in 0..<4 {
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(current) == .number(0))
        }
        runtime.setDevice("microphone.available", .bool(true))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(current) == .number(0))
        runtime.setVideoDuration(4, for: "clip.mov")
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(current) == .number(4))
        #expect(runtime.resolved.find(made.layer.id)?.playhead == Playhead(time: 4, isPlaying: false))
    }

    @Test(arguments: [0.0, 1.0])
    func durationFeedsAScrubLoopOnTheNextFrameAfterReopening(_ playback: Double) throws {
        let made = source(playbackType: .number(playback))
        var graph = made.graph
        graph.connections = [(1, 11, videoID, 76)]
        graph.values[75] = .bool(true)
        let screen = Layer(kind: .screen, children: [made.layer])
        var cables: [Connection] = []
        try graph.connectMedia(screen: screen, cables: &cables)
        let duration = try #require(graph.routedOutputs[videoID]?[82])
        let current = try #require(graph.routedOutputs[videoID]?[81])
        let target = try #require(graph.routedInputs[videoID]?[76])
        let half = PatchNode(kind: "multiply", inputs: ["b": .number(0.5)])
        cables.append(.init(from: duration, to: .init(node: half.id, port: "a")))
        cables.append(.init(from: .init(node: half.id, port: "result"), to: target))
        let nodes = Array(graph.nodes.values) + [half] + graph.generated
        var model = Graph(nodes: nodes, connections: cables)
        model.origamiFeedback = true
        let document = Document(screen: screen, graph: model)
        let runtime = Runtime(document: try Document.decode(from: document.encoded()))
        runtime.setVideoDuration(4, for: "clip.mov")
        for _ in 0..<3 { runtime.tick(dt: frame) }
        #expect(runtime.outputValue(duration) == .number(4))
        #expect(runtime.outputValue(current) == .number(0))
        #expect(runtime.outputValue(.init(node: half.id, port: "result")) == .number(0))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(current) == .number(2))
    }

    @Test func aPlaybackCableSwitchesClocksAndScrubOverridesBothAfterReopening() throws {
        let made = source(playbackType: .number(0))
        var graph = made.graph
        graph.connections = [(1, 11, videoID, 77)]
        graph.values[76] = .number(3)
        var cables: [Connection] = []
        let screen = Layer(kind: .screen, children: [made.layer])
        try graph.connectMedia(screen: screen, cables: &cables)
        let mode = try #require(graph.routedInputs[videoID]?[77])
        let current = try #require(graph.routedOutputs[videoID]?[81])
        let control = PatchNode(kind: "value", inputs: ["value": .number(0)], valueType: .number)
        cables.append(.init(from: .init(node: control.id, port: "value"), to: mode))
        let nodes = Array(graph.nodes.values) + graph.generated + [control]
        var document = try PaperModel.Document.decode(from: Document(screen: screen, graph: Graph(nodes: nodes, connections: cables)).encoded())
        let runtime = Runtime(document: document)
        runtime.videoPlayerTime = { _ in 1.25 }
        runtime.setVideoDuration(4, for: "clip.mov")
        for _ in 0..<4 { runtime.tick(dt: frame) }
        #expect(abs((runtime.outputValue(current)?.numberValue ?? -1) - 3 * frame) < 1e-9)
        func set(_ node: NodeID, _ port: String, _ value: Value) {
            document.graph.update(node) { $0.inputs[port] = value }
            runtime.update(document: document)
            runtime.tick(dt: frame)
        }
        set(control.id, "value", .number(1))
        #expect(runtime.outputValue(current) == .number(1.25))
        #expect(runtime.resolved.find(made.layer.id)?.usesPlayerClock == true)
        set(mode.node, "scrub", .bool(true))
        #expect(runtime.outputValue(current) == .number(3))
        #expect(runtime.resolved.find(made.layer.id)?.usesPlayerClock == true)
        runtime.videoPlayerTime = { _ in 1.75 }
        set(mode.node, "scrub", .bool(false))
        #expect(runtime.outputValue(current) == .number(1.75))
        set(control.id, "value", .number(0))
        #expect(runtime.resolved.find(made.layer.id)?.usesPlayerClock == false)
        #expect(abs((runtime.outputValue(current)?.numberValue ?? -1) - (1.75 + frame)) < 1e-9)
    }
}
