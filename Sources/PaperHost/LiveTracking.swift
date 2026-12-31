import AVFoundation
import ImageIO
import PaperModel
import Vision

/// Local-only Vision analysis of the camera session already used by the player.
public final class LiveTracking {
    private let report: (String, Value) -> Void
    private var output: AVCaptureVideoDataOutput?
    private var worker: TrackingWorker?
    private weak var session: AVCaptureSession?
    private var generation = 0
    private var face = false
    private var hand = false
    private var running = false

    public init(report: @escaping (String, Value) -> Void) { self.report = report }

    public func configure(session: AVCaptureSession?, face: Bool, hand: Bool, running: Bool) {
        if self.session === session, self.face == face, self.hand == hand, self.running == running { return }
        generation += 1
        if let output, let old = self.session { old.removeOutput(output) }
        output = nil
        worker = nil
        self.session = session
        self.face = face
        self.hand = hand
        self.running = running
        clear()
        guard let session, running, face || hand else { return }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        guard session.canAddOutput(output) else { return }
        let current = generation
        let worker = TrackingWorker(face: face, hand: hand) { [weak self] values in
            guard let self, self.generation == current else { return }
            for (key, value) in values { self.report(key, value) }
        }
        session.addOutput(output)
        #if os(iOS)
        if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        #endif
        output.setSampleBufferDelegate(worker, queue: worker.queue)
        self.worker = worker
        self.output = output
        report("tracking.face.available", .bool(face))
        report("tracking.hand.available", .bool(hand))
    }

    public func stop() { configure(session: nil, face: false, hand: false, running: false) }

    private func clear() {
        for kind in ["face", "hand"] {
            report("tracking.\(kind).available", .bool(false))
            report("tracking.\(kind).detected", .bool(false))
        }
        report("tracking.face.position", .point(Point2(x: 0, y: 0)))
        report("tracking.face.size", .size(Size2(width: 0, height: 0)))
        report("tracking.hand.wrist", .point(Point2(x: 0, y: 0)))
        report("tracking.hand.indexTip", .point(Point2(x: 0, y: 0)))
        report("tracking.hand.wristDetected", .bool(false))
        report("tracking.hand.indexTipDetected", .bool(false))
    }
}

private final class TrackingWorker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    nonisolated let queue = DispatchQueue(label: "com.tango.vision.tracking", qos: .userInitiated)
    nonisolated let face: Bool
    nonisolated let hand: Bool
    nonisolated let deliver: @MainActor @Sendable ([(String, Value)]) -> Void
    nonisolated let pending = DispatchSemaphore(value: 1)

    init(face: Bool, hand: Bool, deliver: @escaping @MainActor @Sendable ([(String, Value)]) -> Void) {
        self.face = face
        self.hand = hand
        self.deliver = deliver
    }

    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard pending.wait(timeout: .now()) == .success else { return }
        guard let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { pending.signal(); return }
        let faces = VNDetectFaceRectanglesRequest()
        let hands = VNDetectHumanHandPoseRequest()
        hands.maximumHandCount = 1
        var requests: [VNRequest] = []
        if face { requests.append(faces) }
        if hand { requests.append(hands) }
        var values: [(String, Value)] = []
        do {
            try VNImageRequestHandler(cvPixelBuffer: image, orientation: .up).perform(requests)
            if face {
                let rect = faces.results?.first?.boundingBox
                values.append(("tracking.face.detected", .bool(rect != nil)))
                let r = rect ?? .zero
                values.append(("tracking.face.position", .point(Point2(x: rect == nil ? 0 : unit(r.midX), y: rect == nil ? 0 : unit(1 - r.midY)))))
                values.append(("tracking.face.size", .size(Size2(width: unit(r.width), height: unit(r.height)))))
            }
            if hand {
                let observation = hands.results?.first
                values.append(("tracking.hand.detected", .bool(observation != nil)))
                for (name, joint) in [("wrist", VNHumanHandPoseObservation.JointName.wrist), ("indexTip", .indexTip)] {
                    let point = try? observation?.recognizedPoint(joint)
                    let found = point.map { $0.confidence >= 0.3 } ?? false
                    values.append(("tracking.hand.\(name)Detected", .bool(found)))
                    values.append(("tracking.hand.\(name)", .point(Point2(x: found ? unit(point!.location.x) : 0, y: found ? unit(1 - point!.location.y) : 0))))
                }
            }
        } catch {
            if face {
                values.append(("tracking.face.detected", .bool(false)))
                values.append(("tracking.face.position", .point(Point2(x: 0, y: 0))))
                values.append(("tracking.face.size", .size(Size2(width: 0, height: 0))))
            }
            if hand {
                values.append(("tracking.hand.detected", .bool(false)))
                values.append(("tracking.hand.wristDetected", .bool(false)))
                values.append(("tracking.hand.indexTipDetected", .bool(false)))
                values.append(("tracking.hand.wrist", .point(Point2(x: 0, y: 0))))
                values.append(("tracking.hand.indexTip", .point(Point2(x: 0, y: 0))))
            }
        }
        let result = values
        Task { @MainActor [deliver, pending] in
            deliver(result)
            pending.signal()
        }
    }

    nonisolated private func unit(_ value: CGFloat) -> Double {
        value.isFinite ? Double(min(max(value, 0), 1)) : 0
    }
}
