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
            #expect(runtime.takeEffects().contains(.capturePhoto) == (enabled == .bool(true)))
        }
    }
}
