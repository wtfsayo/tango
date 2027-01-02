import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@Suite struct OrigamiCameraImportTests {
    private typealias Port = OrigamiGraph.SourcePort
    private static let cameraID: UInt64 = 1

    /// A Camera patch with its ports as CameraPatch declares them (media_capture_patches.cpp).
    private func cameraGraph(enabled: Value?) -> OrigamiGraph {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [
            Self.cameraID: .init(
                builtin: 0, prototype: "builtin.camera", name: "Camera",
                inputs: [Port(id: 10, name: "Enable", defaultValue: .bool(false), type: 5, tag: 1),
                         Port(id: 11, name: "Camera", defaultValue: .number(0), type: 0, tag: 2),
                         Port(id: 12, name: "Quality", defaultValue: .number(1), type: 0, tag: 5),
                         Port(id: 13, name: "Record Video", defaultValue: .bool(false), type: 5, tag: 3),
                         Port(id: 14, name: "Capture Image", defaultValue: .bool(false), type: 5, tag: 4)],
                outputs: [Port(id: 20, name: "Stream", tag: 10),
                          Port(id: 21, name: "Video", tag: 11),
                          Port(id: 22, name: "Image", tag: 12)]
            ),
        ]
        graph.patchOrder = [Self.cameraID]
        if let enabled { graph.values[10] = enabled }
        return graph
    }

    @Test func taggedImageFollowsTheEditedShutterAfterReopening() throws {
        var source = cameraGraph(enabled: .bool(true))
        var patch = try #require(source.patches[Self.cameraID])
        patch.builtin = 7103
        patch.prototype = ""
        patch.name = "Portrait"
        for i in patch.inputs.indices { patch.inputs[i].name = "" }
        patch.outputs = [Port(id: 20, name: "Image", tag: 10), Port(id: 21, name: "Image", tag: 11),
                         Port(id: 22, name: "Stream", tag: 12)]
        source.patches[Self.cameraID] = patch
        try source.prepareMedia()
        var cables: [Connection] = []
        try source.connectMedia(screen: Layer(kind: .screen), cables: &cables)
        let camera = try #require(source.nodes[Self.cameraID])
        let shutter = try #require(source.routedInputs[Self.cameraID]?[14])
        let image = try #require(source.routedOutputs[Self.cameraID]?[22])
        let stream = try #require(source.routedOutputs[Self.cameraID]?[20])
        #expect(source.routedOutputs[Self.cameraID]?[21] == PortRef(node: image.node, port: "video"))
        var graph = Graph(nodes: [camera] + source.generated, connections: cables)
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("s")]))
        graph.connect(from: .init(node: key, port: "pressed"), to: shutter)
        let display = graph.add(PatchNode(kind: "value", valueType: .text))
        graph.connect(from: image, to: .init(node: display, port: "value"))
        var document = try Document.decode(from: Document(graph: graph).encoded())
        document.graph.update(key) { $0.inputs["key"] = .text("p") }
        let runtime = Runtime(document: try Document.decode(from: document.encoded()))
        runtime.setDevice("camera.stream", .text("capture:stream:7"))
        runtime.setDevice("camera.photo", .text("capture:old"))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(stream) == .text("capture:stream:7"))
        let shown = PortRef(node: display, port: "value")
        #expect(runtime.outputValue(shown) == .text(""))
        _ = runtime.takeEffects()
        runtime.send(.keyDown("s"))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.takeEffects().isEmpty)
        runtime.send(.keyDown("p"))
        runtime.tick(dt: 1 / 60)
        let effect = try #require(runtime.takeEffects().first)
        guard case let .captureImage(id, facing) = effect else {
            Issue.record("The edited shutter did not request a still")
            return
        }
        runtime.tick(dt: 1 / 60)
        CameraPhoto.native.publish("capture:native", to: runtime)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(shown) == .text(""))
        CameraPhoto.image(id, facing).publish("capture:portrait", to: runtime)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(shown) == .text("capture:portrait"))
        #expect(runtime.outputValue(.init(node: camera.id, port: "photo")) == .text("capture:native"))
        #expect(runtime.outputValue(.init(node: camera.id, port: "captured")) == .pulse(false))
    }

    @MainActor @Test(arguments: [0, 1]) func recordCableAndFinishedMovieReachTheVideoViewAfterReopening(playback: Int64) throws {
        let bytes = OrigamiSoundPlayerImportTests.file([
            .init(id: 1, builtin: 4001, name: "Hold", inputs: [.init(id: 11, tag: 1, type: 5, literal: .bool(true))],
                  outputs: [.init(id: 12, tag: 2, type: 5)]),
            .init(id: 2, builtin: 7103, name: "Lens", inputs: [.init(id: 23, tag: 3, type: 5),
                  .init(id: 21, tag: 1, type: 5, literal: .bool(true))], outputs: [.init(id: 24, tag: 11, type: 8)]),
            .init(id: 3, builtin: 7007, name: "Playback", inputs: [.init(id: 31, tag: 23, type: 8),
                  .init(id: 32, tag: 147, type: 6, literal: .integer(playback))], outputs: []),
        ], cables: [((1, 12), (2, 23)), ((2, 24), (3, 31))])
        let result = try OrigamiImport.load(bytes)
        #expect(!result.warnings.contains { $0.contains("omitted") || $0.contains("not supported") }, "\(result.warnings)")
        var document = try DocumentPackage(fileWrapper: result.package.fileWrapper()).document
        let driver = try #require(document.graph.nodes.first { $0.name == "Hold" })
        let layer = try #require(document.screen.children.first { $0.kind == .video })
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let id = try #require(runtime.cameraRecordingRequests.keys.first)
        document.graph.update(driver.id) { $0.inputs["value"] = .bool(false) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.cameraRecordingPending.contains(id))
        runtime.receiveCameraVideo(id, name: "capture:video:clip")
        runtime.tick(dt: 1 / 60)
        #expect(runtime.resolved.find(layer.id)?.value(.video) == .text("capture:video:clip"))
        #expect(try !document.encoded().contains(Data("capture:video:clip".utf8)))
    }

    @Test func legacyCameraLabelsKeepVideoSeparateFromStreamAndImage() throws {
        var graph = cameraGraph(enabled: .bool(true))
        graph.patches[Self.cameraID]?.inputs = [Port(id: 13, name: "Record Video", defaultValue: .bool(true), type: 5)]
        graph.patches[Self.cameraID]?.outputs = [Port(id: 21, name: "Video"), Port(id: 22, name: "Video", tag: 99)]
        try graph.prepareMedia()
        let stream = try #require(graph.generated.first { $0.kind == "origamiCameraStream" })
        #expect(stream.inputs["record"] == .bool(true))
        #expect(graph.routedInputs[Self.cameraID]?[13] == PortRef(node: stream.id, port: "record"))
        #expect(graph.routedOutputs[Self.cameraID]?[21] == PortRef(node: stream.id, port: "video"))
        #expect(graph.routedOutputs[Self.cameraID]?[22] == nil)
    }

    /// Origami's Stream always names a stream: a Video File layer showing it reports a
    /// Natural Size even with no camera, where Tango's own camera names nothing.
    @Test func cameraStreamGoesThroughOrigamisPlaceholders() throws {
        for (enabled, expected) in [(nil, "capture:stream:origami-disabled"), (Value.bool(true), "capture:stream:origami-live")] {
            var graph = cameraGraph(enabled: enabled)
            try graph.prepareMedia()
            var cables: [Connection] = []
            try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
            let stream = try #require(graph.routedOutputs[Self.cameraID]?[20])
            let node = try #require(graph.generated.first { $0.id == stream.node })
            #expect(node.kind == "origamiCameraStream" && stream.port == "stream")
            #expect(graph.routedInputs[Self.cameraID]?[10] == PortRef(node: node.id, port: "enable"))
            #expect(graph.routedInputs[Self.cameraID]?[11] == PortRef(node: node.id, port: "camera"))
            let camera = try #require(graph.nodes[Self.cameraID])
            #expect(cables.contains(Connection(from: PortRef(node: camera.id, port: "stream"), to: PortRef(node: node.id, port: "frame"))))

            let shutter = PatchNode(kind: "keyboard", inputs: ["key": .text("s")])
            let capture = try #require(graph.routedInputs[Self.cameraID]?[14])
            cables.append(.init(from: .init(node: shutter.id, port: "pressed"), to: capture))
            let saved = try JSONEncoder().encode(Graph(nodes: [camera, shutter] + graph.generated, connections: cables))
            let runtime = Runtime(document: Document(graph: try JSONDecoder().decode(Graph.self, from: saved)))
            runtime.tick(dt: 0)
            #expect(runtime.outputValue(stream) == .text(expected))
            runtime.send(.keyDown("s"))
            runtime.tick(dt: 1 / 60)
            let requests = runtime.takeEffects().filter { if case .captureImage = $0 { true } else { false } }
            #expect(requests.count == (enabled == .bool(true) ? 1 : 0))
        }
    }
}
