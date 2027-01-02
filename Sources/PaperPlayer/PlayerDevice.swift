import Foundation
import PaperEngine
import PaperHost
import PaperModel
import simd
#if canImport(UIKit)
import AudioToolbox
import CoreLocation
import CoreMotion
import UIKit
#endif

/// What of the phone a prototype gets: haptics, sound, the clock, the appearance, the
/// camera, its motion, its location and how loud its microphone hears it. The Mac's Viewer
/// has its own (`DeviceServices`). The clock and the reporting are here and tested on the
/// Mac; what is iOS's own (feedback generators, system sounds, the trait collection, the
/// camera, Core Location, the audio input) is behind `canImport(UIKit)` and handed in as
/// closures, which tests replace.
public final class PlayerDevice {
    /// The camera, as what starts it, stops it and takes a photo with it.
    struct Camera {
        var start: () -> Void
        var stop: () -> Void
        var capture: (CameraPhoto) -> Void
        var tracking: (Bool, Bool) -> Void = { _, _ in }
        /// The Quality imported Origami Camera patches ask for: kept, and applied to the
        /// camera while it runs. It never starts the camera.
        var quality: (Int?) -> Void = { _ in }
        /// The camera imported Origami Camera patches ask for (nil: the back one): kept, and
        /// switched to while the camera runs. It never starts the camera.
        var facing: (CameraFacing?) -> Void = { _ in }
    }

    /// The phone's motion sensors: what starts them, handing each reading on (the attitude
    /// as Core Motion's rotation matrix, row by row, and gravity in the phone's axes), and
    /// what stops them.
    struct Motion {
        var start: (@escaping @MainActor (simd_double3x3, SIMD3<Double>) -> Void) -> Void
        var stop: () -> Void
    }

    /// One source of Origami Device Motion's raw readings (`OrigamiMotionSource`): the
    /// phone's accelerometer and gyroscope, or headphones' motion. What starts it, saying
    /// which of its two readings run, handing each reading on, and what stops it.
    struct RawMotion {
        /// One reading, as the platform reports it: no conversion, smoothing or axis
        /// remapping. Headphones send both at once, the phone's accelerometer and gyroscope
        /// each its own. `failed`: the sensor stopped by itself (motion access refused) and
        /// sends nothing more.
        enum Reading: Equatable {
            case sample(acceleration: SIMD3<Double>?, rotationRate: SIMD3<Double>?)
            case failed
        }

        var start: (@escaping @MainActor (Reading) -> Void) -> (acceleration: Bool, rotationRate: Bool)
        var stop: () -> Void
    }

    /// A source started: which start it was, so a reading an earlier one queued is
    /// dropped, and which of its readings run.
    private struct OrigamiMotionRun {
        var start: Int
        var acceleration: Bool
        var rotationRate: Bool
    }

    /// Where the phone is, for the Location patch and Origami's Location Override set to
    /// None (`runtime.capabilities` `.location`), while the prototype is in front only:
    /// the system is asked for When In Use and never for Always. What opens the source
    /// (watching the system's answer, updating nothing), what asks the system, what starts
    /// the updates once allowed, and what stops them and lets the source go.
    struct Location {
        enum Authorization: Equatable {
            case notDetermined, allowed, denied
        }

        /// One fix, as the platform reports it: degrees, the horizontal accuracy in
        /// meters (negative: not valid) and when it was taken.
        struct Reading: Equatable {
            var latitude: Double
            var longitude: Double
            var accuracy: Double
            var timestamp: Date
        }

        /// What an open source hands on: the system's answer as it changes, a fix once
        /// updating, or `failed` when no fix could be had for now (it keeps trying).
        enum Event: Equatable {
            case authorization(Authorization)
            case reading(Reading)
            case heading(trueNorth: Double, magnetic: Double, accuracy: Double, timestamp: Date)
            case headingFailed
            case failed
        }

        /// Returns the system's answer as it stands, asking nothing.
        var open: (@escaping @MainActor (Event) -> Void) -> Authorization
        var requestAuthorization: () -> Void
        var startUpdating: () -> Void
        var close: () -> Void
        var setHeadingUpdates: ((Bool) -> Void)? = nil
    }

    /// The source opened for the prototype's current request: which request it was, so an
    /// event an earlier one queued is dropped, when it opened, so a fix taken before then
    /// (one the system kept from earlier) is dropped, whether it updates, and whether the
    /// system was asked.
    private struct LocationRun {
        var run: Int
        var opened: Date
        var updating = false
        var requested = false
        /// Earliest acceptable sample, advanced past cached headings on loss or restart.
        var headingSince: Date?
        var lastHeading: Date?
    }

    /// The microphone, for the Microphone patch and imported Origami Microphones (which read
    /// it), while the prototype is in front only. What the system says as it stands, what
    /// asks it, what starts the input (false: it could not), and what stops it. The input
    /// hands on readings only, never the sound: it records, keeps and sends nothing.
    struct Microphone {
        enum Authorization: Equatable {
            case notDetermined, allowed, denied
        }

        /// What a running input hands on: a reading, `interrupted` while it cannot hear for
        /// now (a call, the route changing; it starts again by itself), or `failed` when it
        /// stopped for good.
        enum Event: Equatable {
            case reading(AudioReading)
            case interrupted
            case failed
        }

        var authorization: () -> Authorization
        var requestAuthorization: (@escaping @MainActor (Bool) -> Void) -> Void
        var start: (@escaping @MainActor (Event) -> Void) -> Bool
        var stop: () -> Void
    }

    /// The prototype's current microphone request once the person allowed it: which request
    /// it was, so an answer or reading an earlier one queued is dropped, whether the system
    /// was asked, and whether the input runs.
    private struct MicrophoneRun {
        var run: Int
        var requested = false
        var listening = false
    }

    /// What the person is asked about in the player before the system is asked.
    static let asksFirst: Set<DeviceCapability> = [.location, .microphone]

    private let assetSounds = AssetSounds()

    /// What the player supplies without a camera.
    static let always: Set<DeviceCapability> = [.clock, .appearance]
    /// What the player can supply: the camera and motion too, where the phone has them.
    public var supported: Set<DeviceCapability> {
        var supported = Self.always
        if camera != nil { supported.formUnion([.camera, .faceTracking, .handTracking]) }
        if motion != nil { supported.insert(.motion) }
        if location != nil { supported.insert(.location) }
        if microphone != nil { supported.insert(.microphone) }
        return supported
    }

    /// Hands a value to the runtime: `Runtime.setDevice`.
    var report: (String, Value) -> Void
    /// Called after values arrived, so a resting display link runs again.
    public var onChange: (() -> Void)?
    /// Told each tilt reported to the Device Motion patch, and nil when motion stops.
    public var onMotion: (((pitch: Double, roll: Double, yaw: Double)?) -> Void)?
    /// The phone's name, whether it is dark, and its pixels per point.
    var appearance: () -> (name: String, dark: Bool, scale: Double)
    var haptic: (String) -> Void
    var playOrigamiHaptic: ((OrigamiHaptic, Data?) -> Void)?
    var stopOrigamiHaptics: (() -> Void)?
    var sound: (String, Double) -> Void
    var camera: Camera?
    var motion: Motion?
    var location: Location?
    var microphone: Microphone?
    /// Asks the person, in the player, whether the prototype may use the phone's location or
    /// microphone (`asksFirst`), before the system is asked: once for all of them that start
    /// together. Nil: nobody can answer, and neither ever starts. The answer lasts while the
    /// prototype asks for it and is in front; asked for again after that, it is asked again,
    /// except after the system's own prompt took the app from the front.
    var requestConsent: ((Set<DeviceCapability>, @escaping (Bool) -> Void) -> Void)?
    /// What the person allowed whose system prompt was still up when the prototype left the
    /// front (the prompt itself takes the app from the front): counted for the next start
    /// only, so the person is not asked twice for one request.
    private var carriedConsent: Set<DeviceCapability> = []
    /// The time now, which a fix's age is counted against.
    var now: () -> Date = Date.init
    /// A fix older than this is not reported: the system hands on the last one it had,
    /// which may be from far away.
    static let locationMaxAge: TimeInterval = 30
    /// Each location request's number: bumped when it starts, ends or is refused.
    private var locationRuns = 0
    private var locationRun: LocationRun?
    private var wantsHeading = false
    /// Each microphone request's number: bumped when it starts, ends, fails or is refused.
    private var microphoneRuns = 0
    private var microphoneRun: MicrophoneRun?
    /// The Origami Device Motion sources the phone has. One it lacks reads as unavailable.
    var origamiMotion: [OrigamiMotionSource: RawMotion]
    /// The Origami Device Motion sources running, as the runtime last asked for them.
    package private(set) var origamiMotionActive: Set<OrigamiMotionSource> = []
    private var origamiMotionRuns: [OrigamiMotionSource: OrigamiMotionRun] = [:]
    private var origamiMotionStarts = 0
    /// The attitude when motion started: the tilt is counted from how the phone was held then.
    private var motionReference: simd_double3x3?
    /// Whether Core Motion's matrix takes the reference frame's axes to the phone's (rather
    /// than the phone's to the reference frame's). Gravity tells the two apart; until it
    /// can, the first is assumed.
    private var attitudeMapsWorldToDevice = true

    public private(set) var active: Set<DeviceCapability> = []
    private var clock: Timer?
    #if canImport(UIKit)
    private var orientationObserver: NSObjectProtocol?
    private var lastOrientation: Double?
    #endif
    public var isClockRunning: Bool { clock != nil }

    init(
        report: @escaping (String, Value) -> Void,
        appearance: @escaping () -> (name: String, dark: Bool, scale: Double),
        haptic: @escaping (String) -> Void,
        sound: @escaping (String, Double) -> Void,
        camera: Camera? = nil,
        motion: Motion? = nil,
        origamiMotion: [OrigamiMotionSource: RawMotion] = [:],
        location: Location? = nil,
        microphone: Microphone? = nil
    ) {
        self.report = report
        self.appearance = appearance
        self.haptic = haptic
        self.sound = sound
        self.camera = camera
        self.motion = motion
        self.origamiMotion = origamiMotion
        self.location = location
        self.microphone = microphone
    }

    isolated deinit {
        clock?.invalidate()
        closeLocation()
        #if canImport(UIKit)
        stopOrientation()
        #endif
    }

    /// Starts what the prototype needs and the player has, and stops what it no longer
    /// needs. Empty while the prototype is not on screen.
    public func sync(_ wanted: Set<DeviceCapability>) {
        let wanted = wanted.intersection(supported)
        guard wanted != active else { return }
        let started = wanted.subtracting(active)
        let carried = carriedConsent.intersection(started)
        carriedConsent = []
        if active.contains(.clock), !wanted.contains(.clock) {
            clock?.invalidate()
            clock = nil
        }
        if active.contains(.camera), !wanted.contains(.camera) { camera?.stop() }
        if active.contains(.motion), !wanted.contains(.motion) {
            motion?.stop()
            onMotion?(nil)
        }
        if active.contains(.location), !wanted.contains(.location) { stopLocation() }
        if active.contains(.microphone), !wanted.contains(.microphone) { endMicrophone() }
        active = wanted
        camera?.tracking(wanted.contains(.faceTracking), wanted.contains(.handTracking))
        if started.contains(.clock) { startClock() }
        if started.contains(.appearance) { reportAppearance() }
        if started.contains(.camera) { camera?.start() }
        if started.contains(.motion) { startMotion() }
        if started.contains(.location) { startLocation() }
        if started.contains(.microphone) { startMicrophone() }
        askConsent(started.intersection(Self.asksFirst), carried: carried)
    }

    /// Off screen, or the app left the front: everything stops. A request whose system
    /// prompt is still up keeps the person's yes for when the prototype is back.
    public func stop() {
        let awaiting = awaitingSystem
        assetSounds.stop()
        stopOrigamiHaptics?()
        #if canImport(UIKit)
        stopOrientation()
        #endif
        sync([])
        carriedConsent = awaiting
        syncOrigamiMotion([])
    }

    /// What the person allowed and the system is still being asked for.
    private var awaitingSystem: Set<DeviceCapability> {
        var awaiting: Set<DeviceCapability> = []
        if let run = locationRun, run.requested, !run.updating { awaiting.insert(.location) }
        if let run = microphoneRun, run.requested, !run.listening { awaiting.insert(.microphone) }
        return awaiting
    }

    /// Asks the person once for everything in `asks`, which started together; what they
    /// allowed before the system's prompt took the app away (`carried`) goes on unasked.
    private func askConsent(_ asks: Set<DeviceCapability>, carried: Set<DeviceCapability>) {
        let runs = (location: locationRuns, microphone: microphoneRuns)
        if !carried.isEmpty { consented(true, to: carried, runs: runs) }
        let asks = asks.subtracting(carried)
        guard !asks.isEmpty, let requestConsent else { return }
        requestConsent(asks) { [weak self] allowed in
            self?.consented(allowed, to: asks, runs: runs)
        }
    }

    /// The person's answer, taken only by the requests that asked, while they still run:
    /// one given after the prototype left the screen or stopped asking opens nothing.
    private func consented(_ allowed: Bool, to capabilities: Set<DeviceCapability>, runs: (location: Int, microphone: Int)) {
        if capabilities.contains(.location) { consentedLocation(allowed, run: runs.location) }
        if capabilities.contains(.microphone) { consentedMicrophone(allowed, run: runs.microphone) }
    }

    public func perform(_ effect: DeviceEffect, assets: [String: Data] = [:]) {
        switch effect {
        case let .haptic(style): haptic(style)
        case let .origamiHaptic(type, pattern):
            guard let playOrigamiHaptic, type != .alignment, type != .levelChange else { return }
            if type == .custom {
                guard let pattern, let data = Self.hapticPattern(pattern) else { return }
                playOrigamiHaptic(type, data)
            } else {
                playOrigamiHaptic(type, nil)
            }
        case let .sound(name, volume):
            if !assetSounds.play(name, volume: volume, assets: assets) { sound(name, volume) }
        case let .origamiSound(player, request):
            assetSounds.perform(request, for: player, assets: assets)
        // Only while the camera runs: off screen it does not.
        case .capturePhoto: if active.contains(.camera) { camera?.capture(.native) }
        case let .captureImage(request, facing):
            if active.contains(.camera) { camera?.capture(.image(request, facing)) }
        case let .cameraQuality(quality): camera?.quality(quality)
        case let .cameraFacing(facing): camera?.facing(facing)
        case .mouseCursor, .snapshot, .mapSnapshot, .origamiMapView, .freezeImage: break
        }
    }

    /// The appearance changed (dark mode turned on): reported again if it is wanted.
    public func appearanceChanged() {
        if active.contains(.appearance) { reportAppearance() }
    }

    private func set(_ key: String, _ value: Value) {
        report(key, value)
    }

    private func reportAppearance() {
        let now = appearance()
        set("device.name", .text(now.name))
        set("device.dark", .bool(now.dark))
        set("device.scale", .number(now.scale))
        onChange?()
    }

    /// DVRendererViewController sends window points in this order, without scaling by the viewport.
    func reportSafeArea(top: Double, left: Double, bottom: Double, right: Double) {
        set("device.safeArea", .array([.number(top), .number(left), .number(bottom), .number(right)]))
        onChange?()
    }

    // MARK: Motion

    private func startMotion() {
        motionReference = nil
        reportMotion(pitch: 0, roll: 0, yaw: 0)
        motion?.start { [weak self] attitude, gravity in
            self?.receiveMotion(attitude: attitude, gravity: gravity)
        }
    }

    /// Counts the tilt from how the phone is held now: the next reading is the rest, and
    /// until it comes the patch reads 0.
    public func recenterMotion() {
        guard active.contains(.motion) else { return }
        motionReference = nil
        reportMotion(pitch: 0, roll: 0, yaw: 0)
    }

    /// One reading from the sensors, reported as the Device Motion patch's angles: the
    /// first is the rest the tilt is counted from.
    func receiveMotion(attitude: simd_double3x3, gravity: SIMD3<Double>) {
        guard active.contains(.motion) else { return }
        if let worldToDevice = Self.attitudeMapsWorldToDevice(attitude, gravity: gravity) {
            attitudeMapsWorldToDevice = worldToDevice
        }
        guard let reference = motionReference else {
            motionReference = attitude
            return
        }
        // Both as the phone's axes in the reference frame, whichever way Core Motion has it.
        let deviceToWorld = { (matrix: simd_double3x3) in self.attitudeMapsWorldToDevice ? matrix.transpose : matrix }
        let angles = Self.motionAngles(from: deviceToWorld(reference), to: deviceToWorld(attitude))
        reportMotion(pitch: angles.pitch, roll: angles.roll, yaw: angles.yaw)
    }

    private func reportMotion(pitch: Double, roll: Double, yaw: Double) {
        func angle(_ degrees: Double) -> Value { .number(degrees.isFinite ? degrees + 0 : 0) }
        set("motion.pitch", angle(pitch))
        set("motion.roll", angle(roll))
        set("motion.yaw", angle(yaw))
        set("motion.available", .bool(true))
        onChange?()
        if pitch.isFinite, roll.isFinite, yaw.isFinite { onMotion?((pitch + 0, roll + 0, yaw + 0)) }
    }

    /// Whether `attitude` takes the reference frame's axes to the phone's: then it turns
    /// the reference frame's down (its z is up) into `gravity`, as the phone feels it. Nil
    /// when the two readings are too alike to tell, as with the phone lying flat.
    static func attitudeMapsWorldToDevice(_ attitude: simd_double3x3, gravity: SIMD3<Double>) -> Bool? {
        let down = SIMD3<Double>(0, 0, -1)
        let forward = simd_length(attitude * down - gravity)
        let backward = simd_length(attitude.transpose * down - gravity)
        guard forward.isFinite, backward.isFinite, abs(forward - backward) > 0.3 else { return nil }
        return forward < backward
    }

    /// How the phone turned from `rest` to `now` (each its axes in the reference frame, as
    /// columns), in its own axes as it was at rest: x to the right, y up, z out of the
    /// screen. Pitch turns about x (the top coming toward you is positive), roll about y
    /// (the right edge going away) and yaw about z (counter-clockwise), applied as
    /// `Rz(yaw) · Rx(pitch) · Ry(roll)`, the order the Mac's 3D iPhone turns in. Degrees.
    static func motionAngles(from rest: simd_double3x3, to now: simd_double3x3) -> (pitch: Double, roll: Double, yaw: Double) {
        let turn = rest.transpose * now
        // simd is column-major: `turn[column][row]`.
        let pitch = asin(min(max(turn[1][2], -1), 1))
        let roll = atan2(-turn[0][2], turn[2][2])
        let yaw = atan2(-turn[1][0], turn[1][1])
        return (pitch * 180 / .pi, roll * 180 / .pi, yaw * 180 / .pi)
    }

    // MARK: Location

    /// The prototype asks for location: it reads unavailable, at 0, 0, until the person
    /// allows it here, the system allows it and a fresh fix comes.
    private func startLocation() {
        locationRuns += 1
        clearLocation()
    }

    /// The person allowed it (`consented`): the source opens and the system's answer decides.
    private func consentedLocation(_ allowed: Bool, run: Int) {
        guard run == locationRuns, active.contains(.location), let location else { return }
        guard allowed else { return clearLocation(failed: true) }
        locationRun = LocationRun(run: run, opened: now())
        let authorization = location.open { [weak self] event in
            self?.receiveLocation(event, run: run)
        }
        authorize(authorization, run: run)
    }

    /// The system's answer: not yet given asks it (once), allowed starts the updates, and
    /// refused lets the source go, the coordinates cleared.
    private func authorize(_ authorization: Location.Authorization, run: Int) {
        guard var current = locationRun, current.run == run else { return }
        switch authorization {
        case .notDetermined:
            guard !current.requested else { return }
            current.requested = true
            locationRun = current
            location?.requestAuthorization()
        case .allowed:
            guard !current.updating else { return }
            current.updating = true
            locationRun = current
            location?.startUpdating()
            syncMapHeading(wantsHeading)
        case .denied:
            // Not asked again, nor opened again, until the prototype asks anew.
            locationRuns += 1
            closeLocation()
            clearLocation(failed: true)
        }
    }

    /// A subset of an already consented location request, never a separate permission.
    /// Switching modes can start or stop the compass without changing capabilities.
    func syncMapHeading(_ wanted: Bool) {
        wantsHeading = wanted && active.contains(.location)
        guard let update = location?.setHeadingUpdates, let run = locationRun, run.updating,
              wantsHeading != (run.headingSince != nil) else { return }
        locationRun?.headingSince = wantsHeading ? now() : nil
        update(wantsHeading)
        if !wantsHeading { clearHeading() }
    }

    private func clearHeading() {
        if locationRun?.headingSince != nil { locationRun?.headingSince = now() }
        guard locationRun?.lastHeading != nil else { return }
        locationRun?.lastHeading = nil
        set("location.heading", .number(-1))
        onChange?()
    }

    /// One event from the open source, taken only from the request that opened it.
    private func receiveLocation(_ event: Location.Event, run: Int) {
        guard let current = locationRun, current.run == run else { return }
        switch event {
        case let .authorization(authorization):
            authorize(authorization, run: run)
        case let .reading(reading):
            guard current.updating else { return }
            // One the system kept from before, or no good: no location for now, rather
            // than an older fix shown as if it were current.
            guard Self.isFresh(reading, openedAt: current.opened, now: now()) else { return clearLocation() }
            if let last = current.lastHeading, now().timeIntervalSince(last) > Self.locationMaxAge {
                clearHeading()
            }
            set("location.latitude", .number(reading.latitude + 0))
            set("location.longitude", .number(reading.longitude + 0))
            set("location.failed", .bool(false))
            set("location.available", .bool(true))
            onChange?()
        case let .heading(trueNorth, magnetic, accuracy, timestamp):
            guard let since = current.headingSince, timestamp >= (current.lastHeading ?? since) else { return }
            let bearing = (0..<360).contains(trueNorth) ? trueNorth : magnetic
            guard accuracy.isFinite, accuracy >= 0, (0..<360).contains(bearing),
                  (0...Self.locationMaxAge).contains(now().timeIntervalSince(timestamp)) else {
                return clearHeading()
            }
            locationRun?.lastHeading = timestamp
            set("location.heading", .number(bearing))
            onChange?()
        case .headingFailed:
            clearHeading()
        case .failed:
            // No fix for now: the last one is not kept. The source keeps trying.
            clearLocation(failed: true)
        }
    }

    /// A fix taken since the source opened, not too old, with coordinates on the Earth
    /// and a valid accuracy.
    static func isFresh(_ reading: Location.Reading, openedAt opened: Date, now: Date) -> Bool {
        (-90...90).contains(reading.latitude) && (-180...180).contains(reading.longitude)
            && reading.accuracy.isFinite && reading.accuracy >= 0
            && reading.timestamp >= opened && (0...locationMaxAge).contains(now.timeIntervalSince(reading.timestamp))
    }

    /// The prototype no longer asks, or left the screen: the source stops, the
    /// coordinates clear, and an answer or a fix still on its way is dropped.
    private func stopLocation() {
        locationRuns += 1
        wantsHeading = false
        closeLocation()
        clearLocation()
    }

    private func closeLocation() {
        guard locationRun != nil else { return }
        if locationRun?.headingSince != nil {
            locationRun?.headingSince = nil
            location?.setHeadingUpdates?(false)
            clearHeading()
        }
        locationRun = nil
        location?.close()
    }

    /// No location: unavailable, and no coordinate left from before.
    private func clearLocation(failed: Bool = false) {
        clearHeading()
        set("location.failed", .bool(failed))
        set("location.latitude", .number(0))
        set("location.longitude", .number(0))
        set("location.available", .bool(false))
        onChange?()
    }

    // MARK: Microphone

    /// The prototype asks for the microphone: it reads silent and unavailable until the
    /// person allows it here, the system allows it and the input runs.
    private func startMicrophone() {
        microphoneRuns += 1
        clearMicrophone()
    }

    /// The person allowed it (`consented`): the input starts if the system allows it, the
    /// system is asked (once) if it has not said, and a refusal ends the request.
    private func consentedMicrophone(_ allowed: Bool, run: Int) {
        guard allowed, run == microphoneRuns, active.contains(.microphone), let microphone else { return }
        microphoneRun = MicrophoneRun(run: run)
        switch microphone.authorization() {
        case .allowed: listen(run: run)
        case .denied: endMicrophone()
        case .notDetermined:
            microphoneRun?.requested = true
            microphone.requestAuthorization { [weak self] granted in
                self?.authorizedMicrophone(granted, run: run)
            }
        }
    }

    /// The system's answer, taken only by the request that asked it.
    private func authorizedMicrophone(_ granted: Bool, run: Int) {
        guard let current = microphoneRun, current.run == run, !current.listening else { return }
        if granted { listen(run: run) } else { endMicrophone() }
    }

    private func listen(run: Int) {
        guard let microphone else { return }
        let started = microphone.start { [weak self] event in
            self?.receiveMicrophone(event, run: run)
        }
        // No input to be had: ended, not tried again until the prototype asks anew.
        guard started else { return endMicrophone() }
        microphoneRun = MicrophoneRun(run: run, requested: microphoneRun?.requested ?? false, listening: true)
        set("microphone.available", .bool(true))
        onChange?()
    }

    /// One event from the running input, taken only from the request that started it.
    private func receiveMicrophone(_ event: Microphone.Event, run: Int) {
        guard let current = microphoneRun, current.run == run, current.listening else { return }
        switch event {
        case let .reading(reading):
            reading.publishMicrophone(report)
            set("microphone.available", .bool(true))
            onChange?()
        case .interrupted:
            // Silent and unavailable until it hears again, not the last reading held.
            clearMicrophone()
        case .failed:
            endMicrophone()
        }
    }

    /// The prototype no longer asks, left the screen, or was refused, or the input failed:
    /// the input stops, the readings clear, and an answer or reading still on its way is
    /// dropped. Nothing is asked or started again until the prototype asks anew.
    private func endMicrophone() {
        microphoneRuns += 1
        if microphoneRun?.listening == true { microphone?.stop() }
        microphoneRun = nil
        clearMicrophone()
    }

    /// Silence: every reading at rest, unavailable, nothing left from before.
    private func clearMicrophone() {
        AudioReading().publishMicrophone(report)
        set("microphone.available", .bool(false))
        onChange?()
    }

    // MARK: Origami Device Motion

    /// Starts the sources enabled Origami Device Motion patches ask for and stops the rest,
    /// as Origami's viewer does each frame. Empty while the prototype is not on screen. A
    /// source reads zero from when it starts until its first reading, and empty while it
    /// is stopped or the phone lacks it; a reading that comes after it stopped is dropped.
    package func syncOrigamiMotion(_ wanted: Set<OrigamiMotionSource>) {
        guard wanted != origamiMotionActive else { return }
        for source in origamiMotionActive.subtracting(wanted) {
            origamiMotionRuns[source] = nil
            origamiMotion[source]?.stop()
            reportOrigamiMotion(source, acceleration: nil, rotationRate: nil)
        }
        let started = wanted.subtracting(origamiMotionActive)
        origamiMotionActive = wanted
        for source in started { startOrigamiMotion(source) }
        onChange?()
    }

    private func startOrigamiMotion(_ source: OrigamiMotionSource) {
        guard let sensor = origamiMotion[source] else {
            reportOrigamiMotion(source, acceleration: nil, rotationRate: nil)
            return
        }
        origamiMotionStarts += 1
        let start = origamiMotionStarts
        // Nothing runs until the sensor says what started: a reading before then is dropped.
        origamiMotionRuns[source] = OrigamiMotionRun(start: start, acceleration: false, rotationRate: false)
        let running = sensor.start { [weak self] reading in
            self?.receiveOrigamiMotion(reading, from: source, start: start)
        }
        origamiMotionRuns[source] = OrigamiMotionRun(start: start, acceleration: running.acceleration, rotationRate: running.rotationRate)
        reportOrigamiMotion(
            source,
            acceleration: running.acceleration ? .zero : nil,
            rotationRate: running.rotationRate ? .zero : nil
        )
    }

    /// One reading from a source, reported only while the start that asked for it runs.
    private func receiveOrigamiMotion(_ reading: RawMotion.Reading, from source: OrigamiMotionSource, start: Int) {
        guard let run = origamiMotionRuns[source], run.start == start else { return }
        switch reading {
        case let .sample(acceleration, rotationRate):
            if run.acceleration, let acceleration { set(source.accelerationKey, Self.vector(acceleration)) }
            if run.rotationRate, let rotationRate { set(source.rotationRateKey, Self.vector(rotationRate)) }
        case .failed:
            // Still asked for, so not started again until a patch asks anew.
            origamiMotionRuns[source] = OrigamiMotionRun(start: start, acceleration: false, rotationRate: false)
            origamiMotion[source]?.stop()
            reportOrigamiMotion(source, acceleration: nil, rotationRate: nil)
        }
        onChange?()
    }

    /// Each reading as a Point 3D, or empty when that sensor is not running.
    private func reportOrigamiMotion(_ source: OrigamiMotionSource, acceleration: SIMD3<Double>?, rotationRate: SIMD3<Double>?) {
        set(source.accelerationKey, acceleration.map(Self.vector) ?? .array([]))
        set(source.rotationRateKey, rotationRate.map(Self.vector) ?? .array([]))
    }

    private nonisolated static func vector(_ v: SIMD3<Double>) -> Value {
        func number(_ x: Double) -> Value { .number(x.isFinite ? x + 0 : 0) }
        return .array([number(v.x), number(v.y), number(v.z)])
    }

    private func startClock() {
        reportTime()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportTime() }
        }
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    /// The time now, as the Mac's Viewer reports it.
    func reportTime(_ now: Date = Date()) {
        let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: now)
        set("clock.hours", .number(Double(parts.hour ?? 0)))
        set("clock.minutes", .number(Double(parts.minute ?? 0)))
        set("clock.seconds", .number(Double(parts.second ?? 0)))
        set("clock.time", .text(now.formatted(date: .omitted, time: .shortened)))
        set("clock.date", .text(now.formatted(date: .abbreviated, time: .omitted)))
        onChange?()
    }
}

#if canImport(UIKit)
extension PlayerDevice {
    /// The same appearance capability can be in use before an imported Device Info
    /// is added or after the last one is removed. Observe only while one is present.
    func syncOrientation(_ wanted: Bool, onStart: () -> Void) {
        guard wanted != (orientationObserver != nil) else { return }
        guard wanted else { stopOrientation(); return }
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        orientationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification, object: UIDevice.current, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportOrientation() }
        }
        onStart()
        reportOrientation()
    }

    private func stopOrientation() {
        guard let orientationObserver else { return }
        NotificationCenter.default.removeObserver(orientationObserver)
        self.orientationObserver = nil
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

    private func reportOrientation() {
        guard orientationObserver != nil else { return }
        let degrees: Double
        switch UIDevice.current.orientation {
        case .portrait: degrees = 0
        case .landscapeRight: degrees = 90
        case .portraitUpsideDown: degrees = 180
        case .landscapeLeft: degrees = 270
        default: degrees = lastOrientation ?? 0 // Face up/down keep the previous reading.
        }
        guard degrees != lastOrientation else { return }
        lastOrientation = degrees
        set("device.orientation", .number(degrees))
        onChange?()
    }

    /// The phone's own: its feedback generators, its system sounds, its appearance as
    /// `traits` says.
    convenience init(runtime: Runtime, camera: PlayerCamera?, traits: @escaping () -> UITraitCollection) {
        let feedback = Feedback()
        // One manager for the tilt and Origami's raw readings, as Core Motion asks.
        let motionManager = CMMotionManager()
        self.init(
            report: { [weak runtime] key, value in runtime?.setDevice(key, value) },
            appearance: {
                let traits = traits()
                return (UIDevice.current.name, traits.userInterfaceStyle == .dark, Double(traits.displayScale))
            },
            haptic: { feedback.play($0) },
            sound: { name, _ in Self.playSound(name) },
            camera: camera.map { camera in
                Camera(start: { camera.start() }, stop: { camera.stop() }, capture: { camera.capture($0) },
                       tracking: { camera.setTracking(face: $0, hand: $1) }, quality: { camera.setQuality($0) },
                       facing: { camera.setFacing($0) })
            },
            motion: Self.phoneMotion(motionManager),
            origamiMotion: Self.origamiMotion(motionManager),
            location: Self.phoneLocation(),
            microphone: Self.phoneMicrophone()
        )
        #if !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        let haptics = PhoneHaptics()
        playOrigamiHaptic = haptics.play
        stopOrigamiHaptics = haptics.stop
        #endif
    }

    /// Core Motion's device motion, sixty times a second, where the phone has it (the
    /// simulator does not). It needs no permission.
    static func phoneMotion(_ manager: CMMotionManager) -> Motion? {
        guard manager.isDeviceMotionAvailable else { return nil }
        manager.deviceMotionUpdateInterval = 1 / 60
        return Motion(
            start: { receive in
                // The compass keeps the turn about the vertical from drifting, where there is one.
                let frame: CMAttitudeReferenceFrame =
                    CMMotionManager.availableAttitudeReferenceFrames().contains(.xArbitraryCorrectedZVertical)
                    ? .xArbitraryCorrectedZVertical : .xArbitraryZVertical
                manager.startDeviceMotionUpdates(using: frame, to: .main) { data, _ in
                    guard let data else { return }
                    let m = data.attitude.rotationMatrix
                    let attitude = simd_double3x3(rows: [
                        SIMD3(m.m11, m.m12, m.m13), SIMD3(m.m21, m.m22, m.m23), SIMD3(m.m31, m.m32, m.m33),
                    ])
                    let gravity = SIMD3(data.gravity.x, data.gravity.y, data.gravity.z)
                    MainActor.assumeIsolated { receive(attitude, gravity) }
                }
            },
            stop: { manager.stopDeviceMotionUpdates() }
        )
    }

    /// Origami Device Motion's sources, as Origami's iOS viewer reads them: the phone's
    /// accelerometer and gyroscope raw, sixty times a second, which need no permission,
    /// and headphones' motion, their user acceleration plus gravity and their rotation
    /// rate. Headphones ask for motion access the first time a prototype starts them
    /// (`NSMotionUsageDescription`), and are not started once it was refused. The
    /// simulator has neither, so no test run there asks.
    static func origamiMotion(_ manager: CMMotionManager) -> [OrigamiMotionSource: RawMotion] {
        var sources: [OrigamiMotionSource: RawMotion] = [:]
        if manager.isAccelerometerAvailable || manager.isGyroAvailable {
            manager.accelerometerUpdateInterval = 1 / 60
            manager.gyroUpdateInterval = 1 / 60
            sources[.device] = RawMotion(
                start: { receive in
                    let acceleration = manager.isAccelerometerAvailable
                    let rotationRate = manager.isGyroAvailable
                    if acceleration {
                        manager.startAccelerometerUpdates(to: .main) { data, _ in
                            guard let a = data?.acceleration else { return }
                            let reading = SIMD3(a.x, a.y, a.z)
                            MainActor.assumeIsolated { receive(.sample(acceleration: reading, rotationRate: nil)) }
                        }
                    }
                    if rotationRate {
                        manager.startGyroUpdates(to: .main) { data, _ in
                            guard let r = data?.rotationRate else { return }
                            let reading = SIMD3(r.x, r.y, r.z)
                            MainActor.assumeIsolated { receive(.sample(acceleration: nil, rotationRate: reading)) }
                        }
                    }
                    return (acceleration, rotationRate)
                },
                stop: {
                    manager.stopAccelerometerUpdates()
                    manager.stopGyroUpdates()
                }
            )
        }
        #if !targetEnvironment(simulator)
        let headphones = CMHeadphoneMotionManager()
        if headphones.isDeviceMotionAvailable {
            sources[.headphones] = RawMotion(
                start: { receive in
                    switch CMHeadphoneMotionManager.authorizationStatus() {
                    case .denied, .restricted: return (false, false)
                    default: break
                    }
                    headphones.startDeviceMotionUpdates(to: .main) { motion, error in
                        guard error == nil else {
                            MainActor.assumeIsolated { receive(.failed) }
                            return
                        }
                        guard let motion else { return }
                        let a = motion.userAcceleration, g = motion.gravity, r = motion.rotationRate
                        let acceleration = SIMD3(a.x + g.x, a.y + g.y, a.z + g.z)
                        let rotationRate = SIMD3(r.x, r.y, r.z)
                        MainActor.assumeIsolated { receive(.sample(acceleration: acceleration, rotationRate: rotationRate)) }
                    }
                    return (true, true)
                },
                stop: { headphones.stopDeviceMotionUpdates() }
            )
        }
        #endif
        return sources
    }

    /// Core Location, in front only: When In Use is all it asks for (no Always, no
    /// background updates), and it asks only when the prototype opens it after the person
    /// allowed it in the player. To a hundred meters, as the Mac's Viewer.
    static func phoneLocation() -> Location {
        let watcher = LocationWatcher()
        return Location(
            open: { watcher.open($0) },
            requestAuthorization: { watcher.manager?.requestWhenInUseAuthorization() },
            startUpdating: { watcher.manager?.startUpdatingLocation() },
            close: { watcher.close() },
            setHeadingUpdates: { wanted in
                if wanted {
                    if CLLocationManager.headingAvailable() { watcher.manager?.startUpdatingHeading() }
                } else {
                    watcher.manager?.stopUpdatingHeading()
                }
            }
        )
    }

    /// One `CLLocationManager` at a time, made when a request opens and let go when it
    /// closes, so no answer or fix from an earlier one is handed on.
    final class LocationWatcher: NSObject, @preconcurrency CLLocationManagerDelegate {
        private(set) var manager: CLLocationManager?
        private var receive: (@MainActor (Location.Event) -> Void)?

        func open(_ receive: @escaping @MainActor (Location.Event) -> Void) -> Location.Authorization {
            close()
            let manager = CLLocationManager()
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.delegate = self
            self.manager = manager
            self.receive = receive
            return Self.authorization(manager.authorizationStatus)
        }

        func close() {
            manager?.stopUpdatingLocation()
            manager?.delegate = nil
            manager = nil
            receive = nil
        }

        static func authorization(_ status: CLAuthorizationStatus) -> Location.Authorization {
            switch status {
            case .notDetermined: .notDetermined
            case .authorizedWhenInUse, .authorizedAlways: .allowed
            case .denied, .restricted: .denied
            @unknown default: .denied
            }
        }

        func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
            guard manager === self.manager else { return }
            receive?(.authorization(Self.authorization(manager.authorizationStatus)))
        }

        func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
            guard manager === self.manager, let fix = locations.last else { return }
            receive?(.reading(.init(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude,
                                    accuracy: fix.horizontalAccuracy, timestamp: fix.timestamp)))
        }

        func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool { false }

        func locationManager(_ manager: CLLocationManager, didUpdateHeading heading: CLHeading) {
            guard manager === self.manager else { return }
            receive?(.heading(trueNorth: heading.trueHeading, magnetic: heading.magneticHeading,
                              accuracy: heading.headingAccuracy, timestamp: heading.timestamp))
        }

        func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
            guard manager === self.manager else { return }
            switch (error as? CLError)?.code {
            case .denied: receive?(.authorization(.denied))
            case .headingFailure: receive?(.headingFailed)
            default: receive?(.failed)
            }
        }
    }

    /// The Mac's sound names, as the iPhone's nearest system sounds. A system sound plays
    /// at the ringer's volume, and not at all with the phone silenced: Volume is not
    /// heard here. One with no near match (Hero, Funk, Bottle, Submarine) is a tock.
    static let sounds: [String: SystemSoundID] = [
        "Tink": 1103, "Pop": 1104, "Purr": 1105, "Glass": 1009, "Ping": 1057, "Shutter": 1108,
    ]

    static func playSound(_ name: String) {
        AudioServicesPlaySystemSound(sounds[name] ?? 1104)
    }

    /// The generators, kept so each is prepared once rather than made for every tap.
    final class Feedback {
        private lazy var tap = UIImpactFeedbackGenerator(style: .medium)
        private lazy var level = UIImpactFeedbackGenerator(style: .rigid)
        private lazy var selection = UISelectionFeedbackGenerator()

        func play(_ style: String) {
            switch style {
            case "Alignment": selection.selectionChanged()
            case "Level Change": level.impactOccurred()
            default: tap.impactOccurred()
            }
        }
    }
}
#endif
