import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

@Suite struct LiveTrackingTests {
    @Test func cameraIsRequestedOnlyByTrackingPatchesAndReadingsReachTheGraph() {
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen))
        let face = b.add("liveFaceTracking", at: .zero)
        let hand = b.add("liveHandTracking", at: .zero)
        let runtime = Runtime(document: b.document)
        runtime.tick(dt: 0)
        #expect(runtime.capabilities == [.camera, .faceTracking, .handTracking])
        #expect(runtime.outputValue(PortRef(node: face, port: "available")) == .bool(false))
        #expect(runtime.outputValue(PortRef(node: hand, port: "detected")) == .bool(false))
        #expect(!runtime.needsAnotherFrame)

        runtime.setDevice("tracking.face.available", .bool(true))
        runtime.setDevice("tracking.face.detected", .bool(true))
        runtime.setDevice("tracking.face.position", .point(Point2(x: 0.25, y: 0.75)))
        runtime.setDevice("tracking.hand.indexTipDetected", .bool(true))
        runtime.setDevice("tracking.hand.indexTip", .point(Point2(x: 1, y: 0)))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(PortRef(node: face, port: "position")) == .point(Point2(x: 0.25, y: 0.75)))
        #expect(runtime.outputValue(PortRef(node: hand, port: "indexTip")) == .point(Point2(x: 1, y: 0)))
        #expect(runtime.outputValue(PortRef(node: hand, port: "indexTipDetected")) == .bool(true))
        runtime.tick(dt: 0)
        #expect(!runtime.needsAnotherFrame)
        runtime.setDevice("tracking.face.available", .bool(false))
        runtime.setDevice("tracking.face.detected", .bool(false))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(PortRef(node: face, port: "available")) == .bool(false))
        #expect(runtime.outputValue(PortRef(node: face, port: "detected")) == .bool(false))
    }

    @Test func ordinaryCameraDoesNotRequestTracking() {
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen))
        _ = b.add("camera", at: .zero)
        let runtime = Runtime(document: b.document)
        #expect(runtime.capabilities == [.camera])
    }
}
