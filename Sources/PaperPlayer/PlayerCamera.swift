#if os(iOS)
import AVFoundation
import PaperEngine
import PaperHost
import PaperModel
import SwiftUI
import UIKit

/// Asking for the camera, once: the system asks the person the first time, and after that
/// the answer they gave is known without asking again.
enum CameraAccess {
    static func ask() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .video)
        default: false
        }
    }

    /// The phone's back camera, as an input a session can take.
    static func backCamera() -> AVCaptureDeviceInput? {
        let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(for: .video)
        return device.flatMap { try? AVCaptureDeviceInput(device: $0) }
    }

    /// The phone's camera facing `facing`, as `_preferredVideoDeviceWithCameraType:` picks
    /// one by position (Apps/Diamond/Renderer/Renderer/MediaCapture/DRCaptureSession.mm):
    /// the back camera as `backCamera()` gives it, and for the front the front camera
    /// only, never the back one in its place.
    static func camera(facing: CameraFacing) -> AVCaptureDeviceInput? {
        guard facing == .front else { return backCamera() }
        let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        return device.flatMap { try? AVCaptureDeviceInput(device: $0) }
    }

    /// Starting and stopping a session blocks, so both happen here, one at a time.
    nonisolated static let queue = DispatchQueue(label: "com.tango.player.camera", qos: .userInitiated)

    /// Starts `session`, and says on the main actor whether it runs: a session that could
    /// not start says so only afterwards.
    static func run(_ session: AVCaptureSession, then done: @escaping @MainActor @Sendable (Bool) -> Void) {
        nonisolated(unsafe) let session = session
        queue.async {
            session.startRunning()
            let running = session.isRunning
            Task { @MainActor in done(running) }
        }
    }

    static func halt(_ session: AVCaptureSession) {
        nonisolated(unsafe) let session = session
        queue.async { session.stopRunning() }
    }

    /// Sets the camera `session` runs to an imported Origami Camera's Quality (nil: the
    /// player's own configuration), in order with starting and stopping it.
    static func configure(_ session: AVCaptureSession, device: AVCaptureDevice, quality: Int?) {
        nonisolated(unsafe) let session = session
        nonisolated(unsafe) let device = device
        queue.async { CameraQuality.apply(quality, to: session, device: device) }
    }
}

/// Watches a running session for what stops it: an error, or the camera taken away for a
/// while (another app, a call, the system under pressure). Stops watching when it goes.
final class SessionWatch {
    private var tokens: [any NSObjectProtocol] = []

    /// `failed` gets the error's code; `mediaServicesWereReset` is one a session recovers
    /// from by starting again.
    init(
        _ session: AVCaptureSession,
        failed: @escaping @MainActor @Sendable (AVError.Code?) -> Void,
        interrupted: @escaping @MainActor @Sendable () -> Void,
        resumed: @escaping @MainActor @Sendable () -> Void
    ) {
        let center = NotificationCenter.default
        tokens = [
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { note in
                let code = (note.userInfo?[AVCaptureSessionErrorKey] as? AVError)?.code
                MainActor.assumeIsolated { failed(code) }
            },
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { _ in
                MainActor.assumeIsolated { interrupted() }
            },
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: .main) { _ in
                MainActor.assumeIsolated { resumed() }
            },
        ]
    }

    isolated deinit {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }
}

// MARK: The prototype's camera

/// The camera a prototype's Camera views show and its Camera patch takes photos with: the
/// phone's back camera, as the Mac's `DeviceServices` gives the Viewer the Mac's, or the
/// one imported Origami Camera patches ask for. One session runs one camera at a time.
final class PlayerCamera: NSObject {
    /// Hands a value to the runtime, as `PlayerDevice` does.
    private let report: (String, Value) -> Void
    private let captured: (CameraPhoto, String) -> Void
    /// Keeps a photo and names it. The host's `PictureStore` keeps them, so a prototype
    /// closed and opened again (a new view on the same host) still shows its photos.
    private let keep: (CGImage) -> String
    /// Values changed: the display link runs again.
    var onChange: (() -> Void)?

    private var wanted = false
    private var session: AVCaptureSession?
    /// The camera `session` runs.
    private var device: AVCaptureDevice?
    /// The Quality imported Origami Camera patches ask for; nil keeps the player's own configuration.
    private var quality: Int?
    /// The camera imported Origami Camera patches ask for, and which session is current.
    private var selection = CameraSelection()
    private lazy var tracking = LiveTracking { [weak self] key, value in
        self?.report(key, value)
        self?.onChange?()
    }
    private lazy var stream = CameraStream { [weak self] name in
        self?.report("camera.stream", .text(name))
        self?.onChange?()
    }
    func streamImage(named name: String) -> CGImage? { stream.image(named: name) }
    private var tracksFace = false
    private var tracksHand = false
    private var photoOutput: AVCapturePhotoOutput?
    private var watch: SessionWatch?
    /// Whether the session runs and is not interrupted: what `camera.available` says.
    private(set) var isAvailable = false
    /// The live picture, for Camera views. nil until the camera is set up.
    private(set) var previewLayer: AVCaptureVideoPreviewLayer?

    init(report: @escaping (String, Value) -> Void, captured: @escaping (CameraPhoto, String) -> Void, keep: @escaping (CGImage) -> String) {
        self.report = report
        self.captured = captured
        self.keep = keep
    }

    func start() {
        wanted = true
        setAvailable(false)
        let attempt = selection.advance()
        Task {
            let allowed = await CameraAccess.ask()
            // A switch or a stop while the person was asked makes this start stale.
            guard allowed, wanted, selection.isCurrent(attempt), session == nil else { return }
            let facing = selection.facing
            guard let input = CameraAccess.camera(facing: facing) else { return }
            let session = AVCaptureSession()
            session.sessionPreset = .photo
            let output = AVCapturePhotoOutput()
            guard session.canAddInput(input), session.canAddOutput(output) else { return }
            session.addInput(input)
            session.addOutput(output)
            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            self.session = session
            device = input.device
            if quality != nil { CameraAccess.configure(session, device: input.device, quality: quality) }
            // Said before any frame, so each Camera Stream knows whose frames they are.
            report("camera.facing", .number(Double(facing.rawValue)))
            stream.start(session: session)
            photoOutput = output
            previewLayer = preview
            watch = SessionWatch(
                session,
                failed: { [weak self] code in self?.sessionFailed(code) },
                interrupted: { [weak self] in self?.setAvailable(false) },
                resumed: { [weak self] in self?.setAvailable(true) }
            )
            run(session)
            // The preview layer is there now: Camera views pick it up on the next frame.
            onChange?()
        }
    }

    /// A running camera takes the new Quality at once; one still starting takes it as it starts.
    func setQuality(_ quality: Int?) {
        guard quality != self.quality else { return }
        self.quality = quality
        guard let session, let device else { return }
        CameraAccess.configure(session, device: device, quality: quality)
    }

    /// A new camera asked for. Running, or starting, with the other one: that session goes,
    /// its frames and photos with it, and one of the camera asked for starts in its place,
    /// through the same permission. Stopped: it starts with it.
    func setFacing(_ facing: CameraFacing?) {
        guard selection.request(facing), wanted else { return }
        release()
        start()
    }

    func setTracking(face: Bool, hand: Bool) {
        tracksFace = face
        tracksHand = hand
        updateTracking()
    }

    private func updateTracking() {
        tracking.configure(session: session, face: tracksFace, hand: tracksHand, running: isAvailable)
    }

    func stop() {
        wanted = false
        release()
    }

    /// Lets the session go, started or still starting: a start waiting on permission does
    /// not go on, a frame already on its way is dropped (`CameraStream.stop`), and a photo
    /// it was taking is not reported.
    private func release() {
        _ = selection.advance()
        tracking.stop()
        stream.stop()
        report("camera.stream", .text(""))
        report("camera.facing", .text(""))
        watch = nil
        if let session { CameraAccess.halt(session) }
        previewLayer?.removeFromSuperlayer()
        previewLayer = nil
        photoOutput = nil
        session = nil
        device = nil
        setAvailable(false)
    }

    func capture(_ destination: CameraPhoto) {
        // Only a running session with a live picture takes one: AVFoundation stops the app
        // when asked for a photo with no active video connection.
        guard isAvailable, let photoOutput, session?.isRunning == true,
              let connection = photoOutput.connection(with: .video), connection.isActive, connection.isEnabled
        else { return }
        // The player is held upright: the photo is too.
        if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
        let settings = AVCapturePhotoSettings()
        guard selection.capturing(settings.uniqueID, for: destination) else { return }
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    /// Available is said once the session runs, not when it was asked to: a prototype that
    /// takes a photo as soon as the camera is available gets one.
    private func run(_ session: AVCaptureSession) {
        let id = ObjectIdentifier(session)
        CameraAccess.run(session) { [weak self] running in
            guard let self, let current = self.session, ObjectIdentifier(current) == id else { return }
            self.setAvailable(running)
        }
    }

    private func sessionFailed(_ code: AVError.Code?) {
        setAvailable(false)
        // The media services came back: the session starts again, as Apple's samples do.
        if code == .mediaServicesWereReset, let session { run(session) }
    }

    private func setAvailable(_ available: Bool) {
        isAvailable = available
        updateTracking()
        report("camera.available", .bool(available))
        onChange?()
    }

    fileprivate func received(photo data: Data?, id: Int64) {
        // A photo a session taken down since took (the camera switched or stopped) is not reported.
        guard let destination = selection.took(id), let data else { return }
        // Decoded upright: a phone's photo is stored turned, with its orientation written.
        guard let image = PictureStore.decode(data) else { return }
        captured(destination, keep(image))
        onChange?()
    }
}

extension PlayerCamera: AVCapturePhotoCaptureDelegate {
    // A failed capture can finish without a processing callback.
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings, error: Error?) {
        guard error != nil else { return }
        let id = settings.uniqueID
        Task { @MainActor [weak self] in self?.received(photo: nil, id: id) }
    }

    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        let id = photo.resolvedSettings.uniqueID
        Task { @MainActor [weak self] in self?.received(photo: data, id: id) }
    }
}

// MARK: Scanning the pairing code

/// The camera, looking for a QR code. Each code is reported once, however many frames it
/// stays in view; a camera that cannot start, or stops, says why through `failed`.
struct CodeScanner: UIViewRepresentable {
    let found: (String) -> Void
    let failed: (String) -> Void

    func makeUIView(context: Context) -> ScannerView {
        let view = ScannerView()
        view.found = found
        view.failed = failed
        return view
    }

    func updateUIView(_ view: ScannerView, context: Context) {
        view.found = found
        view.failed = failed
    }

    static func dismantleUIView(_ view: ScannerView, coordinator: ()) {
        view.stop()
    }

    final class ScannerView: UIView, AVCaptureMetadataOutputObjectsDelegate {
        var found: (String) -> Void = { _ in }
        var failed: (String) -> Void = { _ in }
        private var session: AVCaptureSession?
        private var watch: SessionWatch?
        /// It said why it cannot scan: it does not try again.
        private var gaveUp = false
        private let preview = AVCaptureVideoPreviewLayer()
        /// Codes already reported: the camera sees one again on every frame.
        private var reported: Set<String> = []

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            preview.videoGravity = .resizeAspectFill
            layer.addSublayer(preview)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            preview.frame = bounds
        }

        /// Started once on screen, not while SwiftUI makes the view: a failure changes the
        /// sheet, which SwiftUI does not allow in the middle of an update.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { start() }
        }

        private func start() {
            guard session == nil, !gaveUp else { return }
            guard let input = CameraAccess.backCamera() else { return fail("This iPhone has no camera to scan with.") }
            let session = AVCaptureSession()
            let output = AVCaptureMetadataOutput()
            guard session.canAddInput(input), session.canAddOutput(output) else {
                return fail("The camera cannot scan right now.")
            }
            session.addInput(input)
            session.addOutput(output)
            // Types can be set only once the output is in a session.
            guard output.availableMetadataObjectTypes.contains(.qr) else { return fail("The camera cannot read codes.") }
            output.metadataObjectTypes = [.qr]
            output.setMetadataObjectsDelegate(self, queue: .main)
            preview.session = session
            self.session = session
            watch = SessionWatch(
                session,
                failed: { [weak self] code in self?.sessionFailed(code) },
                // Taken away for a while (a call, another app): the picture comes back by itself.
                interrupted: {},
                resumed: {}
            )
            run(session)
        }

        private func run(_ session: AVCaptureSession) {
            let id = ObjectIdentifier(session)
            CameraAccess.run(session) { [weak self] running in
                guard let self, let current = self.session, ObjectIdentifier(current) == id, !running else { return }
                self.fail("The camera could not start.")
            }
        }

        private func sessionFailed(_ code: AVError.Code?) {
            if code == .mediaServicesWereReset, let session { return run(session) }
            fail("The camera stopped.")
        }

        /// Says why it cannot scan, after the current update, and lets the camera go.
        private func fail(_ why: String) {
            gaveUp = true
            stop()
            // Held here, not through the view: the sheet takes the view away when it hears.
            let failed = failed
            Task { @MainActor in failed(why) }
        }

        func stop() {
            watch = nil
            if let session { CameraAccess.halt(session) }
            session = nil
        }

        nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            let texts = metadataObjects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
            MainActor.assumeIsolated {
                for text in texts where reported.insert(text).inserted { found(text) }
            }
        }
    }
}
#endif
