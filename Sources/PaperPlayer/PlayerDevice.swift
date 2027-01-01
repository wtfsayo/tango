import Foundation
import PaperEngine
import PaperHost
import PaperModel
import simd
#if canImport(UIKit)
import AudioToolbox
import CoreMotion
import UIKit
#endif

/// What of the phone a prototype gets: haptics, sound, the clock, the appearance, the
/// camera and its motion. The Mac's Viewer has its own (`DeviceServices`, which also has the microphone
/// and location); the player does not yet run those, and their patches say they are
/// unavailable. The clock and the reporting are here and tested on the Mac; what is iOS's
/// own (feedback generators, system sounds, the trait collection, the camera) is behind
/// `canImport(UIKit)` and handed in as closures, which tests replace.
public final class PlayerDevice {
    /// The camera, as what starts it, stops it and takes a photo with it.
    struct Camera {
        var start: () -> Void
        var stop: () -> Void
        var capture: () -> Void
        var tracking: (Bool, Bool) -> Void = { _, _ in }
        /// The Quality imported Origami Camera patches ask for: kept, and applied to the
        /// camera while it runs. It never starts the camera.
        var quality: (Int?) -> Void = { _ in }
    }

    /// The phone's motion sensors: what starts them, handing each reading on (the attitude
    /// as Core Motion's rotation matrix, row by row, and gravity in the phone's axes), and
    /// what stops them.
    struct Motion {
        var start: (@escaping @MainActor (simd_double3x3, SIMD3<Double>) -> Void) -> Void
        var stop: () -> Void
    }

    private let assetSounds = AssetSounds()

    /// What the player supplies without a camera.
    static let always: Set<DeviceCapability> = [.clock, .appearance]
    /// What the player can supply: the camera and motion too, where the phone has them.
    public var supported: Set<DeviceCapability> {
        var supported = Self.always
        if camera != nil { supported.formUnion([.camera, .faceTracking, .handTracking]) }
        if motion != nil { supported.insert(.motion) }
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
        motion: Motion? = nil
    ) {
        self.report = report
        self.appearance = appearance
        self.haptic = haptic
        self.sound = sound
        self.camera = camera
        self.motion = motion
    }

    isolated deinit {
        clock?.invalidate()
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
        if active.contains(.clock), !wanted.contains(.clock) {
            clock?.invalidate()
            clock = nil
        }
        if active.contains(.camera), !wanted.contains(.camera) { camera?.stop() }
        if active.contains(.motion), !wanted.contains(.motion) {
            motion?.stop()
            onMotion?(nil)
        }
        active = wanted
        camera?.tracking(wanted.contains(.faceTracking), wanted.contains(.handTracking))
        if started.contains(.clock) { startClock() }
        if started.contains(.appearance) { reportAppearance() }
        if started.contains(.camera) { camera?.start() }
        if started.contains(.motion) { startMotion() }
    }

    public func stop() {
        assetSounds.stop()
        stopOrigamiHaptics?()
        #if canImport(UIKit)
        stopOrientation()
        #endif
        sync([])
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
        case .capturePhoto: if active.contains(.camera) { camera?.capture() }
        case let .cameraQuality(quality): camera?.quality(quality)
        case .mouseCursor, .snapshot, .mapSnapshot, .freezeImage: break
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
        self.init(
            report: { [weak runtime] key, value in runtime?.setDevice(key, value) },
            appearance: {
                let traits = traits()
                return (UIDevice.current.name, traits.userInterfaceStyle == .dark, Double(traits.displayScale))
            },
            haptic: { feedback.play($0) },
            sound: { name, _ in Self.playSound(name) },
            camera: camera.map { camera in
                Camera(start: { camera.start() }, stop: { camera.stop() }, capture: { camera.capture() },
                       tracking: { camera.setTracking(face: $0, hand: $1) }, quality: { camera.setQuality($0) })
            },
            motion: Self.phoneMotion()
        )
        #if !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        let haptics = PhoneHaptics()
        playOrigamiHaptic = haptics.play
        stopOrigamiHaptics = haptics.stop
        #endif
    }

    /// Core Motion's device motion, sixty times a second, where the phone has it (the
    /// simulator does not). It needs no permission.
    static func phoneMotion() -> Motion? {
        let manager = CMMotionManager()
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
