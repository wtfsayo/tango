import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// origami.Viewfinder feeds its Content Mode into its Video File's Fill Style (tag 26) and its
/// Quality into its Camera patch's Quality (tag 5).
@Suite struct OrigamiViewfinderImportTests {
    private typealias Port = OrigamiGraph.SourcePort
    private static let videoID: UInt64 = 7007
    private static let cameraID: UInt64 = 1
    private static let sourceID: UInt64 = 2

    private func reopened(_ document: PaperModel.Document) throws -> PaperModel.Document {
        try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
    }

    private func videoGraph(cabled: Bool) -> (OrigamiGraph, Layer) {
        var layer = Layer(name: "stream", kind: .video)
        layer.origamiTransform = true
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [
            Self.videoID: .init(
                builtin: 7007, prototype: "builtin.layer.video", name: "stream",
                inputs: [Port(id: 71, name: "Video", type: 13, tag: 23),
                         Port(id: 72, name: "Fill Style", defaultValue: .number(2), type: 6, subtype: 2, tag: 26)],
                outputs: []
            ),
        ]
        graph.patchOrder = [Self.videoID]
        graph.layers[Self.videoID] = layer
        graph.nodes[Self.videoID] = PatchNode(kind: PatchKind.view, position: .zero, layerID: layer.id)
        if cabled { graph.connections = [(Self.sourceID, 21, Self.videoID, 72)] }
        return (graph, layer)
    }

    /// A cabled Fill Style reaches the view's Content Mode through the adapter, which keeps
    /// the stored value and survives saving and reopening.
    @Test func cabledFillStyleDrivesTheVideosContentMode() throws {
        let made = videoGraph(cabled: true)
        var graph = made.0
        let layer = made.1
        var cables: [Connection] = []
        try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
        #expect(graph.warnings.isEmpty)
        let view = try #require(graph.nodes[Self.videoID])
        let adapter = try #require(graph.generated.first { $0.kind == "origamiVideoFillStyle" })
        let route = try #require(graph.routedInputs[Self.videoID]?[72])
        #expect(route == PortRef(node: adapter.id, port: "style"))
        #expect(adapter.inputs["style"] == .number(2))
        #expect(cables.contains(Connection(from: PortRef(node: adapter.id, port: "mode"),
                                           to: PortRef(node: view.id, port: LayerProperty.contentMode.rawValue))))

        for (style, mode) in [(0.0, "Fill"), (1, "Fit"), (2, "Stretch"), (3, "Stretch"), (257, "Fit")] {
            let source = PatchNode(kind: "value", inputs: ["value": .number(style)], valueType: .number)
            let document = PaperModel.Document(
                screen: Layer(kind: .screen, children: [layer]),
                graph: Graph(nodes: [source, view] + graph.generated,
                             connections: cables + [Connection(from: PortRef(node: source.id, port: "value"), to: route)])
            )
            let runtime = Runtime(document: try reopened(document))
            runtime.tick(dt: 0)
            #expect(runtime.resolved.find(layer.id)?.value(.contentMode) == .text(mode), "\(style)")
        }
    }

    /// Without a cable the stored Fill Style is the layer's own Content Mode; nothing is added.
    @Test func uncabledFillStyleAddsNoAdapter() throws {
        var (graph, _) = videoGraph(cabled: false)
        var cables: [Connection] = []
        try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
        #expect(graph.routedInputs[Self.videoID]?[72] == nil)
        #expect(!graph.generated.contains { $0.kind == "origamiVideoFillStyle" })
    }

    /// Camera Quality goes to the Camera Stream, stored or cabled, and from there to the player.
    @Test func cameraQualityReachesThePlayersCamera() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [
            Self.cameraID: .init(
                builtin: 0, prototype: "builtin.camera", name: "Camera",
                inputs: [Port(id: 10, name: "Enable", defaultValue: .bool(false), type: 5, tag: 1),
                         Port(id: 11, name: "Camera", defaultValue: .number(0), type: 6, subtype: 2, tag: 2),
                         Port(id: 12, name: "Quality", defaultValue: .number(1), type: 6, subtype: 2, tag: 5),
                         Port(id: 13, name: "Record Video", defaultValue: .bool(false), type: 5, tag: 3),
                         Port(id: 14, name: "Capture Image", defaultValue: .bool(false), type: 5, tag: 4)],
                outputs: [Port(id: 20, name: "Stream", tag: 10)]
            ),
        ]
        graph.patchOrder = [Self.cameraID]
        graph.values[10] = .bool(true)
        graph.values[12] = .number(2)
        try graph.prepareMedia()
        var cables: [Connection] = []
        try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
        let camera = try #require(graph.nodes[Self.cameraID])
        let stream = try #require(graph.generated.first { $0.kind == "origamiCameraStream" })
        let quality = try #require(graph.routedInputs[Self.cameraID]?[12])
        #expect(quality == PortRef(node: stream.id, port: "quality"))
        #expect(stream.inputs["quality"] == .number(2))

        let stored = Runtime(document: try reopened(PaperModel.Document(graph: Graph(nodes: [camera] + graph.generated, connections: cables))))
        stored.tick(dt: 0)
        #expect(stored.takeEffects() == [.cameraFacing(.front), .cameraQuality(2)])

        let source = PatchNode(kind: "value", inputs: ["value": .number(3)], valueType: .number)
        let cabled = Runtime(document: try reopened(PaperModel.Document(graph: Graph(
            nodes: [camera, source] + graph.generated,
            connections: cables + [Connection(from: PortRef(node: source.id, port: "value"), to: quality)]
        ))))
        cabled.tick(dt: 0)
        #expect(cabled.takeEffects() == [.cameraFacing(.front), .cameraQuality(3)])
    }
}

/// origami.Viewfinder as Origami ships it. Point TANGO_ORIGAMI_SYSTEM_PATCHES at Origami's
/// Apps/Diamond/Patches directory.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
struct OrigamiStockViewfinderTests {
    private func layers(_ layer: Layer) -> [Layer] { [layer] + layer.children.flatMap(layers) }

    @Test func contentModeAndQualityAreImportedLive() throws {
        let (graph, document) = try OrigamiFixture.stock("origami.Viewfinder")
        #expect(!graph.warnings.contains { $0.contains("Fill Style") || $0.hasPrefix("A connection from patch ") }, "\(graph.warnings)")
        let saved = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        let nodes = saved.graph.nodes
        let adapter = try #require(nodes.first { $0.kind == "origamiVideoFillStyle" })
        let stream = try #require(nodes.first { $0.kind == "origamiCameraStream" })
        #expect(saved.graph.connections.contains { $0.from == PortRef(node: adapter.id, port: "mode") && $0.to.port == LayerProperty.contentMode.rawValue })
        #expect(saved.graph.connections.contains { $0.to == PortRef(node: adapter.id, port: "style") })
        #expect(saved.graph.connections.contains { $0.to == PortRef(node: stream.id, port: "quality") })
        let video = try #require(layers(saved.screen).first { $0.kind == .video })

        let runtime = Runtime(document: saved)
        runtime.tick(dt: 0)
        runtime.tick(dt: 1 / 60)
        // Content Mode 0 is Fill; the layer binding's own stored 2 (Stretch) is overridden.
        #expect(runtime.resolved.find(video.id)?.value(.contentMode) == .text("Fill"))
        // Enable on, Front-Facing, Quality Medium.
        #expect(runtime.cameraQuality == 1)
        #expect(runtime.takeEffects().contains(.cameraQuality(1)))
    }
}
