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
        #expect(source.routedOutputs[Self.cameraID]?[21] == nil && source.ports[Self.cameraID]?[21] == nil)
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
