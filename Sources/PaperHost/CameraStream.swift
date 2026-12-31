import AVFoundation
import CoreImage
import Foundation

/// A permission-gated image stream from the same session that supplies the camera preview.
public final class CameraStream {
    private let deliver: (String) -> Void
    private var output: AVCaptureVideoDataOutput?
    private var worker: CameraStreamWorker?
    private weak var session: AVCaptureSession?
    private var image: CGImage?
    private var currentName = ""
    private var serial = 0
    private var generation = 0

    public init(deliver: @escaping (String) -> Void) { self.deliver = deliver }

    public func start(session: AVCaptureSession) {
        stop()
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        guard session.canAddOutput(output) else { return }
        generation += 1
        let generation = generation
        let worker = CameraStreamWorker { [weak self] image in
            guard let self, self.generation == generation else { return }
            self.serial += 1
            self.currentName = "capture:stream:\(self.serial)"
            self.image = image
            self.deliver(self.currentName)
        }
        session.addOutput(output)
        #if os(iOS)
        if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        #endif
        output.setSampleBufferDelegate(worker, queue: worker.queue)
        self.session = session
        self.output = output
        self.worker = worker
    }

    public func image(named name: String) -> CGImage? { name == currentName ? image : nil }

    public func stop() {
        generation += 1
        if let output, let session { session.removeOutput(output) }
        output = nil
        worker = nil
        session = nil
        image = nil
        currentName = ""
    }
}

private final class CameraStreamWorker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    nonisolated let queue = DispatchQueue(label: "com.tango.camera.stream", qos: .userInitiated)
    nonisolated let deliver: @MainActor @Sendable (CGImage) -> Void
    nonisolated private let context = CIContext(options: [.cacheIntermediates: false])
    nonisolated(unsafe) private var lastTime: Double = 0
    nonisolated private let pending = DispatchSemaphore(value: 1)

    init(deliver: @escaping @MainActor @Sendable (CGImage) -> Void) { self.deliver = deliver }

    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard now.isFinite, now - lastTime >= 1.0 / 20, pending.wait(timeout: .now()) == .success else { return }
        lastTime = now
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { pending.signal(); return }
        let frame = CIImage(cvPixelBuffer: buffer)
        guard let image = context.createCGImage(frame, from: frame.extent) else { pending.signal(); return }
        Task { @MainActor in
            self.deliver(image)
            self.pending.signal()
        }
    }
}
