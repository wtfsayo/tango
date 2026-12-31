import Testing
import PaperModel
import PaperEngine
import PaperGallery
@testable import PaperHost

@Suite struct LiveTrackingHostTests {
    @Test func unavailableCameraAndStopClearReadingsInRuntime() {
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen))
        let face = b.add("liveFaceTracking", at: .zero)
        let hand = b.add("liveHandTracking", at: .zero)
        let runtime = Runtime(document: b.document)
        let tracking = LiveTracking { key, value in runtime.setDevice(key, value) }
        runtime.setDevice("tracking.face.detected", .bool(true))
        runtime.setDevice("tracking.hand.indexTipDetected", .bool(true))
        runtime.setDevice("tracking.hand.indexTip", .point(Point2(x: 0.8, y: 0.2)))
        tracking.configure(session: nil, face: true, hand: true, running: false)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(PortRef(node: face, port: "available")) == .bool(false))
        #expect(runtime.outputValue(PortRef(node: face, port: "detected")) == .bool(false))
        #expect(runtime.outputValue(PortRef(node: hand, port: "indexTipDetected")) == .bool(false))
        #expect(runtime.outputValue(PortRef(node: hand, port: "indexTip")) == .point(Point2(x: 0, y: 0)))
        tracking.stop()
        runtime.tick(dt: 0)
        #expect(!runtime.needsAnotherFrame)
    }
}
