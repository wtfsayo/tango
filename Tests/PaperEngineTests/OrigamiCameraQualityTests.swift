import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// origami.Viewfinder's Camera Quality (CameraPatch's Quality, tag 5) and its Video File's
/// Fill Style (LayerPorts::ContentMode, tag 26).
@Suite struct OrigamiCameraQualityTests {
    private func reopened(_ document: Document) throws -> Document {
        try JSONDecoder().decode(Document.self, from: JSONEncoder().encode(document))
    }

    private func stream(_ graph: inout Graph, enabled: Bool, camera: Double, quality: Double?) -> NodeID {
        var inputs: [String: Value] = ["enable": .bool(enabled), "camera": .number(camera)]
        if let quality { inputs["quality"] = .number(quality) }
        return graph.add(PatchNode(kind: "origamiCameraStream", inputs: inputs))
    }

    /// `DRCaptureSession` keeps the highest Quality of the enabled Camera patches of each
    /// camera whose Camera is 0 or 1; the player runs one, and hears it and its Quality
    /// once, when they change.
    @Test func theCameraIsAskedForItsHighestEnabledQualityWhenItChanges() throws {
        var graph = Graph()
        let front = stream(&graph, enabled: true, camera: 0, quality: 0)
        // Integer conversion snaps to Origami's decimal grid first: 2.999999 is 3.
        let rear = stream(&graph, enabled: true, camera: 1, quality: 2.999999)
        var document = Document(graph: graph)
        let runtime = Runtime(document: try reopened(document))
        runtime.tick(dt: 0)
        // One session: the front camera is kept, at its own Quality, and the rear one let go.
        #expect(runtime.takeEffects() == [.cameraFacing(.front), .cameraQuality(0)])
        #expect(runtime.cameraQuality == 0)
        #expect(runtime.cameraFacing == .front)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.takeEffects().isEmpty)

        document.graph.update(front) { $0.inputs["enable"] = .bool(false) }
        runtime.update(document: try reopened(document))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.takeEffects() == [.cameraFacing(.rear), .cameraQuality(3)])

        // A direction other than 0 or 1 is not a camera, and a disabled patch asks for nothing.
        document.graph.update(rear) { $0.inputs = ["enable": .bool(true), "camera": .number(2), "quality": .number(3)] }
        runtime.update(document: try reopened(document))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.takeEffects() == [.cameraFacing(nil), .cameraQuality(nil)])
        #expect(runtime.cameraQuality == nil)
        #expect(runtime.cameraFacing == nil)

        // Without a stored Quality, CameraPatch asks for Medium.
        document.graph.update(front) { $0.inputs = ["enable": .bool(true), "camera": .number(0)] }
        runtime.update(document: try reopened(document))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.takeEffects() == [.cameraFacing(.front), .cameraQuality(1)])

        // A restart drops pending effects; the request is sent again.
        runtime.restart()
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects() == [.cameraFacing(.front), .cameraQuality(1)])
    }

    /// Every loop item is its own camera user; Quality goes to the camera unclamped.
    @Test func eachLoopItemAsksForItsOwnQuality() throws {
        var graph = Graph()
        let stream = stream(&graph, enabled: true, camera: 1, quality: nil)
        var qualities = PatchNode(kind: "loopOverArray", position: .zero, valueType: .number)
        qualities.inputs["array"] = .array([0, 7, 2].map(Value.number))
        let loop = graph.add(qualities)
        graph.connect(from: .init(node: loop, port: "value"), to: .init(node: stream, port: "quality"))
        let runtime = Runtime(document: try reopened(Document(graph: graph)))
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects() == [.cameraFacing(.rear), .cameraQuality(7)])
    }

    /// `ContentMode(Integer(value))`: 0 Fill and 1 Fit; the rest stretch, Tile included. The
    /// enum is an int8_t, so only the low byte counts.
    @Test func fillStyleNamesOrigamisVideoContentMode() throws {
        let cases: [(Double, String)] = [
            (0, "Fill"), (1, "Fit"), (2, "Stretch"), (3, "Stretch"), (-1, "Stretch"),
            (0.999999, "Fit"), (1.6, "Fit"), (256, "Fill"), (257, "Fit"), (-255, "Fit"),
        ]
        var graph = Graph()
        let adapters = cases.map { style, _ in
            graph.add(PatchNode(kind: "origamiVideoFillStyle", inputs: ["style": .number(style)]))
        }
        let runtime = Runtime(document: try reopened(Document(graph: graph)))
        runtime.tick(dt: 0)
        for (adapter, (style, mode)) in zip(adapters, cases) {
            #expect(runtime.outputValue(.init(node: adapter, port: "mode")) == .text(mode), "\(style)")
        }
    }
}
