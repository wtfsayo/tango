import AVFoundation
import AppKit
import CoreLocation
import PaperEngine
import PaperHost
import PaperModel
import PaperRender

/// Gives a running prototype this Mac's hardware: camera, microphone, location, haptics
/// and sound. Each service starts only when the prototype has a patch or layer that needs
/// it, which is also when the system asks the person for permission.
final class DeviceServices: NSObject {
    private weak var runtime: Runtime?
    /// Called after a value arrives, so the Viewer draws a frame.
    var onChange: (() -> Void)?
    private var active: Set<DeviceCapability> = []
    var activeCapabilities: Set<DeviceCapability> { active }
    var isClockRunning: Bool { clock != nil }

    private(set) var prototypeCursor: NSCursor?
    private let voiceInput: VoiceInput
    var performTrackpadFeedback: (NSHapticFeedbackManager.FeedbackPattern) -> Void = {
        NSHapticFeedbackManager.defaultPerformer.perform($0, performanceTime: .drawCompleted)
    }

    init(runtime: Runtime, voiceInput: VoiceInput = VoiceInput()) {
        self.voiceInput = voiceInput
        self.runtime = runtime
        super.init()
        voiceInput.onMonitorInterrupted = { [weak self] in
            guard let self, self.active.contains(.microphone) else { return }
            if let runtime = self.runtime { AudioReading().publishMicrophone(to: runtime) }
            self.startMicrophone()
        }
    }

    isolated deinit {
        onChange = nil
        runtime = nil
        stop()
    }

    /// Starts what the prototype needs and stops what it no longer does.
    func sync(_ wanted: Set<DeviceCapability>) {
        guard wanted != active else { return }
        for capability in DeviceCapability.allCases {
            let needed = wanted.contains(capability)
            guard needed != active.contains(capability) else { continue }
            switch capability {
            case .camera: needed ? startCamera() : stopCamera()
            case .microphone: needed ? startMicrophone() : stopMicrophone()
            case .location: needed ? startLocation() : stopLocation()
            case .clock: needed ? startClock() : stopClock()
            case .appearance: needed ? startAppearance() : stopAppearance()
            case .motion: needed ? startMotion() : stopMotion()
            case .faceTracking, .handTracking, .bluetooth, .gameController: break
            }
        }
        active = wanted
        updateTracking()
    }

    func stop() {
        assetSounds.stop()
        prototypeCursor = nil
        sync([])
    }

    func perform(_ effect: DeviceEffect, assets: [String: Data] = [:]) {
        switch effect {
        case let .origamiHaptic(type, _):
            switch type {
            case .selection, .success, .warning, .error, .alignment: performTrackpadFeedback(.alignment)
            case .impactLight, .impactMedium, .impactHeavy, .levelChange: performTrackpadFeedback(.levelChange)
            case .vibrate, .custom: break
            }
        case let .haptic(style):
            let pattern: NSHapticFeedbackManager.FeedbackPattern =
                style == "Alignment" ? .alignment : style == "Level Change" ? .levelChange : .generic
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        case let .sound(name, volume):
            if !assetSounds.play(name, volume: volume, assets: assets) { play(name, volume: volume) }
        case let .origamiSound(player, request):
            assetSounds.perform(request, for: player, assets: assets)
        case .capturePhoto:
            capturePhoto(.native)
        case let .captureImage(request, facing):
            capturePhoto(.image(request, facing))
        case let .cameraQuality(quality):
            setCameraQuality(quality)
        case .cameraFacing:
            break // The Mac's one camera serves both; it reports no `camera.facing`.
        case let .mouseCursor(index, image, size):
            let cursor: NSCursor?
            switch index {
            case 0:
                let blank = NSImage(size: NSSize(width: 1, height: 1))
                cursor = NSCursor(image: blank, hotSpot: .zero)
            case 1:
                if let data = assets[image], let picture = NSImage(data: data) {
                    picture.size = NSSize(width: max(1, size.width), height: max(1, size.height))
                    cursor = NSCursor(image: picture, hotSpot: .zero)
                } else { cursor = nil }
            case 2: cursor = .arrow
            case 3: cursor = .iBeam
            case 4: cursor = .crosshair
            case 5: cursor = .closedHand
            case 6: cursor = .openHand
            case 7: cursor = .pointingHand
            case 8: cursor = .resizeLeft
            case 9: cursor = .resizeRight
            case 10: cursor = .resizeLeftRight
            case 11: cursor = .resizeUp
            case 12: cursor = .resizeDown
            case 13: cursor = .resizeUpDown
            case 14: cursor = .disappearingItem
            case 15: cursor = .iBeamCursorForVerticalLayout
            case 16: cursor = .operationNotAllowed
            case 17: cursor = .dragLink
            case 18: cursor = .dragCopy
            case 19: cursor = .contextualMenu
            default: cursor = nil
            }
            if let cursor { prototypeCursor = cursor; cursor.set() }
        case .snapshot, .mapSnapshot, .origamiMapView, .freezeImage:
            break // Handled by PrototypeHost.
        }
    }

    private func set(_ key: String, _ value: Value) {
        runtime?.setDevice(key, value)
        onChange?()
    }

    // MARK: Sound

    private let assetSounds = AssetSounds()
    private var sounds: [String: NSSound] = [:]

    private func play(_ name: String, volume: Double) {
        let sound: NSSound?
        if let cached = sounds[name] {
            sound = cached
        } else if name == "Shutter" {
            let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Shutter.aif"
            sound = NSSound(contentsOfFile: path, byReference: true) ?? NSSound(named: "Tink")
        } else {
            sound = NSSound(named: name)
        }
        guard let sound else { return }
        sounds[name] = sound
        sound.stop()
        sound.volume = Float(volume)
        sound.play()
    }

    // MARK: Appearance and clock

    private var clock: Timer?

    private var appearanceObservation: NSKeyValueObservation?

    /// Reports the appearance now and again whenever it changes (Light, Dark, Auto at dusk).
    private func startAppearance() {
        reportAppearance()
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.active.contains(.appearance) else { return }
                self.reportAppearance()
            }
        }
    }

    private func stopAppearance() {
        appearanceObservation?.invalidate()
        appearanceObservation = nil
    }

    private func reportAppearance() {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        set("device.name", .text(Host.current().localizedName ?? "Mac"))
        set("device.dark", .bool(dark))
        set("device.scale", .number(Double(NSScreen.main?.backingScaleFactor ?? 2)))
    }

    // MARK: Motion

    /// How the Viewer's 3D iPhone is turned, in its own terms (`DeviceOrientation3D`, in
    /// degrees): the Mac has no gyroscope, so the turned phone stands in for the held one.
    var orbit: (pitch: Double, yaw: Double, roll: Double) = (0, 0, 0) {
        didSet { if active.contains(.motion) { reportMotion() } }
    }
    /// Whether turning the 3D iPhone tilts the prototype; read when reporting, by default
    /// the setting (`ViewerFrameSettings.orbitTiltsPrototype`).
    var orbitTiltsPrototype: () -> Bool = { ViewerFrameSettings.orbitTiltsPrototype }
    /// On while a paired phone's own tilt turns the 3D iPhone: that is the phone's motion,
    /// which the prototype feels whatever the setting says.
    var orbitFollowsPhone = false {
        didSet { if orbitFollowsPhone != oldValue, active.contains(.motion) { reportMotion() } }
    }
    private var motionSettingObserver: NSObjectProtocol?

    private func startMotion() {
        reportMotion()
        motionSettingObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.active.contains(.motion) else { return }
                self.reportMotion()
            }
        }
    }

    private func stopMotion() {
        if let motionSettingObserver { NotificationCenter.default.removeObserver(motionSettingObserver) }
        motionSettingObserver = nil
    }

    /// The orbit as the Device Motion patch reports it: iOS's axes for a phone held
    /// upright facing you (x to the right, y up, z out of the screen), so pitch is the
    /// orbit's pitch (its positive brings the top toward you, as the phone's does), roll
    /// its yaw and yaw its roll. With the setting off, nothing reports the tilt.
    static func motion(pitch: Double, yaw: Double, roll: Double, enabled: Bool) -> [(String, Value)] {
        func angle(_ degrees: Double) -> Value { .number(enabled && degrees.isFinite ? degrees + 0 : 0) }
        return [
            ("motion.pitch", angle(pitch)),
            ("motion.roll", angle(yaw)),
            ("motion.yaw", angle(roll)),
            ("motion.available", .bool(enabled)),
        ]
    }

    /// The other way: the 3D iPhone's angle (`DeviceOrientation3D`'s pitch, yaw and roll)
    /// for a phone that reports these.
    static func orbit(pitch: Double, roll: Double, yaw: Double) -> DeviceOrientation3D {
        DeviceOrientation3D(pitch: pitch, yaw: roll, roll: yaw)
    }

    private func reportMotion() {
        let enabled = orbitFollowsPhone || orbitTiltsPrototype()
        for (key, value) in Self.motion(pitch: orbit.pitch, yaw: orbit.yaw, roll: orbit.roll, enabled: enabled) {
            runtime?.setDevice(key, value)
        }
        onChange?()
    }

    private func startClock() {
        reportTime()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportTime() }
        }
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    private func stopClock() {
        clock?.invalidate()
        clock = nil
    }

    private func reportTime() {
        let now = Date()
        let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: now)
        set("clock.hours", .number(Double(parts.hour ?? 0)))
        set("clock.minutes", .number(Double(parts.minute ?? 0)))
        set("clock.seconds", .number(Double(parts.second ?? 0)))
        set("clock.time", .text(now.formatted(date: .omitted, time: .shortened)))
        set("clock.date", .text(now.formatted(date: .abbreviated, time: .omitted)))
    }

    // MARK: Microphone

    private func startMicrophone() {
        set("microphone.available", .bool(false))
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            Task { @MainActor in
                guard let self, granted, self.active.contains(.microphone) else { return }
                do {
                    try self.voiceInput.monitor { [weak self] reading in
                        guard let self, let runtime = self.runtime else { return }
                        reading.publishMicrophone(to: runtime)
                        self.onChange?()
                    }
                    self.set("microphone.available", .bool(true))
                } catch { self.set("microphone.available", .bool(false)) }
            }
        }
    }

    private func stopMicrophone() {
        voiceInput.stopMonitoring()
        if let runtime { AudioReading().publishMicrophone(to: runtime) }
        set("microphone.available", .bool(false))
    }

    // MARK: Location

    private var locator: CLLocationManager?

    private func clearLocation(failed: Bool = false) {
        set("location.failed", .bool(failed))
        set("location.latitude", .number(0))
        set("location.longitude", .number(0))
        set("location.available", .bool(false))
    }

    private func startLocation() {
        clearLocation()
        let manager = CLLocationManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
        locator = manager
    }

    private func stopLocation() {
        locator?.stopUpdatingLocation()
        locator?.delegate = nil
        locator = nil
        clearLocation()
    }

    // MARK: Camera

    /// Serializes `AVCaptureSession.startRunning()` and `stopRunning()` so rapid
    /// start/stop transitions cannot race across concurrent global queues.
    private nonisolated static let cameraQueue = DispatchQueue(label: "com.tango.device.camera", qos: .userInitiated)
    static let maxPhotos = 5

    private var session: AVCaptureSession?
    /// The camera `session` runs.
    private var cameraDevice: AVCaptureDevice?
    /// The Quality imported Origami Camera patches ask for; nil keeps Tango's own configuration.
    /// It configures the camera the prototype runs and never starts one.
    private var cameraQuality: Int?
    private var cameraObservers: [NSObjectProtocol] = []
    private var cameraInterrupted = false
    private lazy var tracking = LiveTracking { [weak self] key, value in self?.set(key, value) }
    private lazy var stream = CameraStream { [weak self] name in self?.set("camera.stream", .text(name)) }
    private var photoOutput: AVCapturePhotoOutput?
    private var pendingPhotos: [Int64: CameraPhoto] = [:]
    private var photos: [String: CGImage] = [:]
    private var photoOrder: [String] = []
    private var photoCount = 0
    /// The live picture, for Camera views. nil until the camera is running.
    private(set) var previewLayer: AVCaptureVideoPreviewLayer?

    /// A photo taken by the Camera patch, by the name its Photo output carries.
    func photo(named name: String) -> CGImage? { photos[name] ?? stream.image(named: name) }

    private func startCamera() {
        set("camera.available", .bool(false))
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            Task { @MainActor in
                guard let self, granted, self.active.contains(.camera), self.session == nil,
                      let camera = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: camera)
                else { return }
                let session = AVCaptureSession()
                session.sessionPreset = .photo
                let output = AVCapturePhotoOutput()
                guard session.canAddInput(input), session.canAddOutput(output) else { return }
                session.addInput(input)
                session.addOutput(output)
                let preview = AVCaptureVideoPreviewLayer(session: session)
                preview.videoGravity = .resizeAspectFill
                self.session = session
                self.cameraDevice = camera
                self.stream.start(session: session)
                self.photoOutput = output
                self.previewLayer = preview
                self.watchCamera(session)
                // Starting the session blocks, so it happens on the dedicated serial camera queue.
                nonisolated(unsafe) let captureSession = session
                nonisolated(unsafe) let device = camera
                let quality = self.cameraQuality
                Self.cameraQueue.async { [weak self] in
                    if quality != nil { CameraQuality.apply(quality, to: captureSession, device: device) }
                    captureSession.startRunning()
                    let running = captureSession.isRunning
                    Task { @MainActor in
                        guard let self, self.session === captureSession else { return }
                        self.set("camera.available", .bool(running))
                        self.updateTracking()
                    }
                }
            }
        }
    }

    private func watchCamera(_ session: AVCaptureSession) {
        let center = NotificationCenter.default
        let id = ObjectIdentifier(session)
        for name in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.interruptionEndedNotification,
                     AVCaptureSession.runtimeErrorNotification] {
            cameraObservers.append(center.addObserver(forName: name, object: session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let session = self.session, ObjectIdentifier(session) == id else { return }
                    self.cameraInterrupted = name != AVCaptureSession.interruptionEndedNotification
                    let available = !self.cameraInterrupted && session.isRunning
                    self.set("camera.available", .bool(available))
                    self.updateTracking()
                }
            })
        }
    }

    private func updateTracking() {
        tracking.configure(session: session, face: active.contains(.faceTracking),
                           hand: active.contains(.handTracking), running: session?.isRunning == true && !cameraInterrupted)
    }

    private func stopCamera() {
        for observer in cameraObservers { NotificationCenter.default.removeObserver(observer) }
        cameraObservers.removeAll()
        cameraInterrupted = false
        tracking.stop()
        stream.stop()
        set("camera.stream", .text(""))
        if let session {
            nonisolated(unsafe) let captureSession = session
            Self.cameraQueue.async { captureSession.stopRunning() }
        }
        previewLayer?.removeFromSuperlayer()
        previewLayer = nil
        photoOutput = nil
        pendingPhotos.removeAll()
        session = nil
        cameraDevice = nil
        set("camera.available", .bool(false))
    }

    /// A running camera takes the new Quality at once; one still starting takes it as it starts.
    private func setCameraQuality(_ quality: Int?) {
        guard quality != cameraQuality else { return }
        cameraQuality = quality
        guard let session, let cameraDevice else { return }
        nonisolated(unsafe) let captureSession = session
        nonisolated(unsafe) let device = cameraDevice
        Self.cameraQueue.async { CameraQuality.apply(quality, to: captureSession, device: device) }
    }

    private func capturePhoto(_ destination: CameraPhoto) {
        guard let photoOutput, session?.isRunning == true, !cameraInterrupted,
              let connection = photoOutput.connection(with: .video), connection.isActive, connection.isEnabled else { return }
        let settings = AVCapturePhotoSettings()
        pendingPhotos[settings.uniqueID] = destination
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    @discardableResult
    func storePhoto(_ image: CGImage) -> String {
        photoCount += 1
        let name = "capture:\(photoCount)"
        photos[name] = image
        photoOrder.append(name)
        // Evict oldest photos first (FIFO) instead of dropping the entire cache.
        while photoOrder.count > Self.maxPhotos {
            let oldest = photoOrder.removeFirst()
            photos.removeValue(forKey: oldest)
        }
        return name
    }

    fileprivate func received(photo data: Data?, id: Int64) {
        guard let destination = pendingPhotos.removeValue(forKey: id), let runtime, let data,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return }
        destination.publish(storePhoto(image), to: runtime)
        onChange?()
    }
}

extension DeviceServices: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        let latitude = coordinate.latitude
        let longitude = coordinate.longitude
        let id = ObjectIdentifier(manager)
        Task { @MainActor [weak self] in
            guard let self, let locator = self.locator, ObjectIdentifier(locator) == id,
                  locator.authorizationStatus == .authorizedAlways || locator.authorizationStatus == .authorized else { return }
            self.set("location.latitude", .number(latitude))
            self.set("location.longitude", .number(longitude))
            self.set("location.failed", .bool(false))
            self.set("location.available", .bool(true))
        }
    }

    /// Allowed (or refused) after the prompt: updates start then, or the prototype is told
    /// there is no location.
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let id = ObjectIdentifier(manager)
        Task { @MainActor [weak self] in
            guard let self, let locator = self.locator, ObjectIdentifier(locator) == id else { return }
            switch status {
            case .authorizedAlways, .authorized: locator.startUpdatingLocation()
            case .denied, .restricted: self.clearLocation(failed: true)
            default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let id = ObjectIdentifier(manager)
        Task { @MainActor [weak self] in
            guard let self, let locator = self.locator, ObjectIdentifier(locator) == id else { return }
            self.clearLocation(failed: true)
        }
    }
}

extension DeviceServices: AVCapturePhotoCaptureDelegate {
    // A failed capture can finish without a processing callback.
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings, error: Error?) {
        guard error != nil else { return }
        let id = settings.uniqueID
        Task { @MainActor [weak self] in self?.received(photo: nil, id: id) }
    }

    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let id = photo.resolvedSettings.uniqueID
        let data = error == nil ? photo.fileDataRepresentation() : nil
        Task { @MainActor [weak self] in self?.received(photo: data, id: id) }
    }
}
