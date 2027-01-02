import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// An imported Origami Camera's Camera port (CameraPatch's CameraType, tag 2) picks the
/// player's camera. The player runs one session and reports the camera it runs as
/// `camera.facing`; no hardware is touched here: the tests report what a player would.
@Suite struct OrigamiCameraFacingTests {
    private func reopened(_ document: Document) throws -> Document {
        try JSONDecoder().decode(Document.self, from: JSONEncoder().encode(document))
    }

    /// The nodes an import makes: Tango's Camera, whose Stream feeds the Camera Stream's
    /// Live Stream, as `OrigamiGraph.connectMedia` cables them.
    private func importedCamera(_ graph: inout Graph, inputs: [String: Value]) -> (camera: NodeID, stream: NodeID) {
        let camera = graph.add(PatchNode(kind: "camera"))
        let stream = graph.add(PatchNode(kind: "origamiCameraStream", inputs: inputs))
        graph.connect(from: .init(node: camera, port: "stream"), to: .init(node: stream, port: "frame"))
        return (camera, stream)
    }

    /// The player switched to `facing` and has a frame of it.
    private func running(_ runtime: Runtime, _ facing: CameraFacing?, frame: String) {
        runtime.setDevice("camera.stream", .text(frame))
        runtime.setDevice("camera.facing", facing.map { .number(Double($0.rawValue)) } ?? .text(""))
    }

    /// A cabled Camera edited from Front to Rear, saved and opened again, switches the
    /// player's camera; the front camera's last frame is never shown as the rear's.
    @Test func aSavedCableEditSwitchesTheCamera() throws {
        var graph = Graph()
        let (_, stream) = importedCamera(&graph, inputs: ["enable": .bool(true), "quality": .number(2)])
        let direction = graph.add(PatchNode(kind: "value", inputs: ["value": .number(0)], valueType: .number))
        graph.connect(from: .init(node: direction, port: "value"), to: .init(node: stream, port: "camera"))
        var document = try reopened(Document(graph: graph))
        let output = PortRef(node: stream, port: "stream")

        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects() == [.cameraFacing(.front), .cameraQuality(2)])
        #expect(runtime.capabilities.contains(.camera))
        #expect(runtime.outputValue(output) == .text(OrigamiCameraStream.live))
        running(runtime, .front, frame: "capture:stream:1")
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(output) == .text("capture:stream:1"))

        document.graph.update(direction) { $0.inputs["value"] = .number(1) }
        document = try reopened(document)
        #expect(document.graph.connections.contains { $0.to == PortRef(node: stream, port: "camera") })
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        // Only the camera changes; its Quality stays.
        #expect(runtime.takeEffects() == [.cameraFacing(.rear)])
        #expect(runtime.cameraFacing == .rear)
        // Until the player switches, the frame it has is the front camera's.
        #expect(runtime.outputValue(output) == .text(OrigamiCameraStream.live))

        // The front session goes, then the rear one runs.
        running(runtime, nil, frame: "")
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(output) == .text(OrigamiCameraStream.live))
        running(runtime, .rear, frame: "capture:stream:2")
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(output) == .text("capture:stream:2"))
        #expect(runtime.takeEffects().isEmpty)
    }

    /// Origami converts Camera to an Integer (snapped, then truncated): only 0 and 1 name
    /// a camera. A disabled Camera, or one that names none, neither starts the camera nor
    /// takes a photo; a valid one takes its photo with its own camera only.
    @Test func onlyAnEnabledValidCameraStartsTheCameraOrTakesAPhoto() throws {
        let cases: [(enabled: Bool, camera: Double, facing: CameraFacing?, stream: String)] = [
            (false, 0, nil, OrigamiCameraStream.disabled),
            (false, 1, nil, OrigamiCameraStream.disabled),
            (true, 2, nil, OrigamiCameraStream.invalidDirection),
            (true, -1, nil, OrigamiCameraStream.invalidDirection),
            (true, .infinity, nil, OrigamiCameraStream.invalidDirection),
            (true, .nan, nil, OrigamiCameraStream.invalidDirection),
            (true, 0.999999, .rear, "capture:stream:3"),
            (true, 1.999, .rear, "capture:stream:3"),
            (true, -0.999, .front, "capture:stream:3"),
            (true, 0, .front, "capture:stream:3"),
        ]
        for (enabled, camera, facing, expected) in cases {
            var graph = Graph()
            let (_, stream) = importedCamera(&graph, inputs: ["enable": .bool(enabled), "camera": .number(camera)])
            let shutter = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("s")]))
            graph.connect(from: .init(node: shutter, port: "pressed"), to: .init(node: stream, port: "capture"))
            let document = try reopened(Document(graph: graph))
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let asked = runtime.takeEffects()
            #expect(runtime.capabilities.contains(.camera) == (facing != nil), "\(enabled) \(camera)")
            if let facing {
                #expect(asked == [.cameraFacing(facing), .cameraQuality(1)], "\(camera)")
                running(runtime, facing, frame: "capture:stream:3")
            } else {
                #expect(asked.isEmpty, "\(enabled) \(camera)")
            }
            runtime.send(.keyDown("s"))
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValue(.init(node: stream, port: "stream")) == .text(expected), "\(enabled) \(camera)")
            #expect(runtime.takeEffects().contains(.capturePhoto) == (facing != nil), "\(enabled) \(camera)")
        }
    }

    /// Front and rear asked for at once: the one session runs the front camera, as
    /// `DRCaptureSession` does without several cameras. The rear item gets no frame and
    /// takes no photo of the front camera.
    @Test func oneSessionServesTheFrontWhenBothAreAskedFor() throws {
        var graph = Graph()
        let camera = graph.add(PatchNode(kind: "camera"))
        var streams: [NodeID] = []
        for (direction, key) in [(1.0, "r"), (0.0, "f")] {
            let stream = graph.add(PatchNode(kind: "origamiCameraStream", inputs: [
                "enable": .bool(true), "camera": .number(direction), "quality": .number(direction * 3),
            ]))
            graph.connect(from: .init(node: camera, port: "stream"), to: .init(node: stream, port: "frame"))
            let shutter = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text(key)]))
            graph.connect(from: .init(node: shutter, port: "pressed"), to: .init(node: stream, port: "capture"))
            streams.append(stream)
        }
        let rear = PortRef(node: streams[0], port: "stream")
        let front = PortRef(node: streams[1], port: "stream")
        let runtime = Runtime(document: try reopened(Document(graph: graph)))
        runtime.tick(dt: 0)
        // The front camera at its own Quality, not the rear item's higher one.
        #expect(runtime.takeEffects() == [.cameraFacing(.front), .cameraQuality(0)])
        running(runtime, .front, frame: "capture:stream:5")
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(front) == .text("capture:stream:5"))
        #expect(runtime.outputValue(rear) == .text(OrigamiCameraStream.live))

        runtime.send(.keyDown("r"))
        runtime.tick(dt: 1 / 60)
        #expect(!runtime.takeEffects().contains(.capturePhoto))
        runtime.send(.keyDown("f"))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.takeEffects() == [.capturePhoto])
    }

    /// A Camera of Tango's own, or one whose frames something else reads, keeps the camera
    /// whatever the imported Camera asks; only the import's own Camera waits for its
    /// Enable, and a photo it already took needs no camera.
    @Test func tangosOwnCameraKeepsTheCamera() throws {
        var graph = Graph()
        _ = graph.add(PatchNode(kind: "camera"))
        var runtime = Runtime(document: try reopened(Document(graph: graph)))
        runtime.tick(dt: 0)
        #expect(runtime.capabilities == [.camera])
        #expect(runtime.takeEffects().isEmpty)
        #expect(runtime.cameraFacing == nil)

        graph = Graph()
        let (camera, stream) = importedCamera(&graph, inputs: ["enable": .bool(false), "camera": .number(0)])
        let photo = graph.add(PatchNode(kind: "value", valueType: .text))
        graph.connect(from: .init(node: camera, port: "photo"), to: .init(node: photo, port: "value"))
        var document = try reopened(Document(graph: graph))
        runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(!runtime.capabilities.contains(.camera))

        document.graph.update(stream) { $0.inputs["enable"] = .bool(true) }
        runtime.update(document: try reopened(document))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.capabilities.contains(.camera))
        #expect(runtime.takeEffects() == [.cameraFacing(.front), .cameraQuality(1)])
        // Recompiled with the camera still asked for, it keeps running.
        runtime.update(document: try reopened(document))
        #expect(runtime.capabilities.contains(.camera))

        document.graph.update(stream) { $0.inputs["enable"] = .bool(false) }
        runtime.update(document: try reopened(document))
        runtime.tick(dt: 1 / 60)
        #expect(!runtime.capabilities.contains(.camera))
        #expect(runtime.takeEffects() == [.cameraFacing(nil), .cameraQuality(nil)])

        let available = graph.add(PatchNode(kind: "value", valueType: .bool))
        graph.connect(from: .init(node: camera, port: "available"), to: .init(node: available, port: "value"))
        runtime = Runtime(document: try reopened(Document(graph: graph)))
        runtime.tick(dt: 0)
        #expect(runtime.capabilities.contains(.camera))
    }
}
