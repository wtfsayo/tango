import Foundation
import Testing
import PaperEngine
import PaperModel
import PaperGallery
import simd
@testable import PaperPlayer

@Suite struct PlayerDeviceTests {
    final class Heard {
        var values: [String: Value] = [:]
        var haptics: [String] = []
        var sounds: [String] = []
    }

    private func device() -> (PlayerDevice, Heard) {
        let heard = Heard()
        let device = PlayerDevice(
            report: { heard.values[$0] = $1 },
            appearance: { ("Test iPhone", true, 3) },
            haptic: { heard.haptics.append($0) },
            sound: { name, _ in heard.sounds.append(name) }
        )
        return (device, heard)
    }

    @Test func windowInsetsReachOrigamiDeviceInfoInWindowOrder() {
        let info = PatchNode(kind: "origamiDeviceInfo")
        let runtime = Runtime(document: PaperModel.Document(graph: Graph(nodes: [info])))
        let (device, _) = device()
        device.report = { runtime.setDevice($0, $1) }
        let area = PortRef(node: info.id, port: "safeArea")
        device.reportSafeArea(top: 59, left: 1, bottom: 34, right: 2)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(area) == .array([59, 1, 34, 2].map(Value.number)))
        device.reportSafeArea(top: 0, left: 59, bottom: 21, right: 0)
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(area) == .array([0, 59, 21, 0].map(Value.number)))
    }

    @Test func onlyWhatThePhoneHasStartsAndTheClockStopsWithIt() {
        let (device, heard) = device()
        device.sync([.clock, .appearance, .camera, .microphone, .location])
        #expect(device.active == [.clock, .appearance])
        #expect(device.isClockRunning)
        #expect(heard.values["device.name"] == .text("Test iPhone"))
        #expect(heard.values["device.dark"] == .bool(true))
        #expect(heard.values["device.scale"] == .number(3))
        #expect(heard.values["clock.hours"] != nil)
        #expect(heard.values["camera.available"] == nil)
        // Off screen, or in the background: nothing runs.
        device.stop()
        #expect(device.active.isEmpty)
        #expect(!device.isClockRunning)
    }

    @Test func aPhoneWithACameraRunsItOnlyWhileWantedAndTakesPhotosThen() {
        var heard: [String] = []
        let device = PlayerDevice(
            report: { _, _ in }, appearance: { ("Test iPhone", false, 3) }, haptic: { _ in }, sound: { _, _ in },
            camera: .init(start: { heard.append("start") }, stop: { heard.append("stop") }, capture: { heard.append("capture") })
        )
        #expect(device.supported.contains(.camera))
        device.perform(.capturePhoto)
        #expect(heard.isEmpty)
        device.sync([.camera, .microphone])
        #expect(device.active == [.camera])
        device.sync([.camera, .clock])
        device.perform(.capturePhoto)
        #expect(heard == ["start", "capture"])
        device.stop()
        device.perform(.capturePhoto)
        #expect(heard == ["start", "capture", "stop"])
    }

    @Test func trackingFollowsRuntimeCapabilitiesAndStopsWithThePlayer() {
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen))
        _ = b.add("liveHandTracking", at: .zero)
        let runtime = Runtime(document: b.document)
        var changes: [(Bool, Bool)] = []
        var starts = 0
        var stops = 0
        let device = PlayerDevice(
            report: { runtime.setDevice($0, $1) }, appearance: { ("Phone", false, 3) },
            haptic: { _ in }, sound: { _, _ in },
            camera: .init(start: { starts += 1 }, stop: { stops += 1 }, capture: {},
                          tracking: { changes.append(($0, $1)) })
        )
        device.sync(runtime.capabilities)
        #expect(starts == 1)
        #expect(changes.last?.0 == false && changes.last?.1 == true)
        device.stop()
        #expect(stops == 1)
        #expect(changes.last?.0 == false && changes.last?.1 == false)
        #expect(device.active.isEmpty)
    }

    /// A turn as the patch counts it: `Rz(yaw) · Rx(pitch) · Ry(roll)`, right-handed, degrees.
    private func turn(pitch: Double, roll: Double, yaw: Double) -> simd_double3x3 {
        let (a, b, c) = (pitch * .pi / 180, roll * .pi / 180, yaw * .pi / 180)
        let x = simd_double3x3(rows: [SIMD3(1, 0, 0), SIMD3(0, cos(a), -sin(a)), SIMD3(0, sin(a), cos(a))])
        let y = simd_double3x3(rows: [SIMD3(cos(b), 0, sin(b)), SIMD3(0, 1, 0), SIMD3(-sin(b), 0, cos(b))])
        let z = simd_double3x3(rows: [SIMD3(cos(c), -sin(c), 0), SIMD3(sin(c), cos(c), 0), SIMD3(0, 0, 1)])
        return z * x * y
    }

    @Test func thePhonesTiltIsCountedFromHowItWasHeldWhenItStarted() throws {
        var heard: [String: Value] = [:]
        var receive: (@MainActor (simd_double3x3, SIMD3<Double>) -> Void)?
        var stopped = false
        let device = PlayerDevice(
            report: { heard[$0] = $1 }, appearance: { ("Test iPhone", false, 3) }, haptic: { _ in }, sound: { _, _ in },
            motion: .init(start: { receive = $0 }, stop: { stopped = true })
        )
        #expect(device.supported.contains(.motion))
        device.sync([.motion])
        #expect(heard["motion.available"] == .bool(true))
        #expect(heard["motion.roll"] == .number(0))
        let send = try #require(receive)
        let down = SIMD3<Double>(0, 0, -1)
        func degrees(_ key: String) -> Double { heard[key]?.numberValue ?? .nan }

        // Held tipped back, as one holds a phone; then turned from there. Core Motion's
        // matrix takes the reference frame's axes to the phone's, and gravity says so.
        let rest = turn(pitch: 70, roll: 0, yaw: 0)
        for (pitch, roll, yaw) in [(0.0, 0.0, 0.0), (10.0, 20.0, 5.0), (-30.0, -45.0, 12.0)] {
            let now = rest * turn(pitch: pitch, roll: roll, yaw: yaw)
            if pitch == 0, roll == 0, yaw == 0 { send(rest.transpose, rest.transpose * down); continue }
            send(now.transpose, now.transpose * down)
            #expect(abs(degrees("motion.pitch") - pitch) < 1e-6)
            #expect(abs(degrees("motion.roll") - roll) < 1e-6)
            #expect(abs(degrees("motion.yaw") - yaw) < 1e-6)
        }

        // Read the other way round (the phone's axes to the reference frame's), gravity
        // tells it apart and the angles are the same.
        device.stop()
        #expect(stopped)
        device.sync([.motion])
        let flipped = turn(pitch: 70, roll: 0, yaw: 30)
        let now = flipped * turn(pitch: 15, roll: -25, yaw: 8)
        send(flipped, flipped.transpose * down)
        send(now, now.transpose * down)
        #expect(abs(degrees("motion.pitch") - 15) < 1e-6)
        #expect(abs(degrees("motion.roll") + 25) < 1e-6)
        #expect(abs(degrees("motion.yaw") - 8) < 1e-6)

        // Recentered while held turned: 0 at once, then counted from how it is held now.
        device.recenterMotion()
        #expect(degrees("motion.pitch") == 0 && degrees("motion.roll") == 0 && degrees("motion.yaw") == 0)
        send(now, now.transpose * down)
        #expect(degrees("motion.pitch") == 0)
        let further = now * turn(pitch: 5, roll: 0, yaw: 0)
        send(further, further.transpose * down)
        #expect(abs(degrees("motion.pitch") - 5) < 1e-6)
        #expect(abs(degrees("motion.roll")) < 1e-6)

        // Readings after it stopped are dropped.
        device.stop()
        send(rest.transpose, rest.transpose * down)
        #expect(abs(degrees("motion.pitch") - 5) < 1e-6)
    }

    @Test func theClockReportsTheTimeAsTheMacDoes() throws {
        let (device, heard) = device()
        let noon = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 12, minute: 34, second: 56)))
        device.reportTime(noon)
        #expect(heard.values["clock.hours"] == .number(12))
        #expect(heard.values["clock.minutes"] == .number(34))
        #expect(heard.values["clock.seconds"] == .number(56))
    }

    @Test func effectsReachTheHapticsAndSounds() {
        let (device, heard) = device()
        device.perform(.haptic(style: "Alignment"))
        device.perform(.sound(name: "Tink", volume: 0.5))
        device.perform(.capturePhoto)
        #expect(heard.haptics == ["Alignment"])
        #expect(heard.sounds == ["Tink"])
    }

    @Test func aChangedAppearanceIsReportedOnlyWhenWanted() {
        let (device, heard) = device()
        device.appearanceChanged()
        #expect(heard.values.isEmpty)
        device.sync([.appearance])
        heard.values = [:]
        device.appearanceChanged()
        #expect(heard.values["device.dark"] == .bool(true))
    }

    // MARK: Origami Device Motion

    /// An Origami Device Motion source a test drives: it counts starts and stops, says which
    /// readings run, and keeps what each start was handed, so a test can send a reading as
    /// a run that already ended.
    final class FakeSensor {
        let runs: (acceleration: Bool, rotationRate: Bool)
        var receivers: [@MainActor (PlayerDevice.RawMotion.Reading) -> Void] = []
        var stops = 0
        var starts: Int { receivers.count }

        init(acceleration: Bool = true, rotationRate: Bool = true) {
            runs = (acceleration, rotationRate)
        }

        var sensor: PlayerDevice.RawMotion {
            .init(start: { [self] in receivers.append($0); return runs }, stop: { [self] in stops += 1 })
        }

        /// A reading from the latest start, or from `run`, counted from 0.
        func send(_ reading: PlayerDevice.RawMotion.Reading, run: Int? = nil) {
            receivers[run ?? receivers.count - 1](reading)
        }
    }

    private func vector(_ x: Double, _ y: Double, _ z: Double) -> Value {
        .array([.number(x), .number(y), .number(z)])
    }

    private func motionDevice(_ sources: [OrigamiMotionSource: PlayerDevice.RawMotion]) -> (PlayerDevice, Heard, () -> Int) {
        let heard = Heard()
        var changes = 0
        let device = PlayerDevice(
            report: { heard.values[$0] = $1 }, appearance: { ("Test iPhone", false, 3) }, haptic: { _ in }, sound: { _, _ in },
            origamiMotion: sources
        )
        device.onChange = { changes += 1 }
        return (device, heard, { changes })
    }

    private let phoneKeys = (
        acceleration: OrigamiMotionSource.device.accelerationKey, rotationRate: OrigamiMotionSource.device.rotationRateKey
    )
    private let headphoneKeys = (
        acceleration: OrigamiMotionSource.headphones.accelerationKey, rotationRate: OrigamiMotionSource.headphones.rotationRateKey
    )

    @Test func eachOrigamiMotionSourceRunsOnlyWhileAskedForAndReportsOnlyItsOwnReadings() {
        let phone = FakeSensor(), airpods = FakeSensor()
        let (device, heard, changes) = motionDevice([.device: phone.sensor, .headphones: airpods.sensor])
        #expect(phoneKeys.acceleration != headphoneKeys.acceleration)
        // Nothing starts, and nothing asks for permission, until a patch asks.
        device.syncOrigamiMotion([])
        #expect(phone.starts == 0 && airpods.starts == 0)
        #expect(heard.values.isEmpty)

        // Both at once: each reads zero until its first reading.
        device.syncOrigamiMotion([.device, .headphones])
        #expect(phone.starts == 1 && airpods.starts == 1)
        for key in [phoneKeys.acceleration, phoneKeys.rotationRate, headphoneKeys.acceleration, headphoneKeys.rotationRate] {
            #expect(heard.values[key] == vector(0, 0, 0))
        }

        // The accelerometer and gyroscope each report their own, raw.
        let before = changes()
        phone.send(.sample(acceleration: SIMD3(0.1, -0.98, 0.02), rotationRate: nil))
        #expect(changes() == before + 1)
        #expect(heard.values[phoneKeys.acceleration] == vector(0.1, -0.98, 0.02))
        #expect(heard.values[phoneKeys.rotationRate] == vector(0, 0, 0))
        phone.send(.sample(acceleration: nil, rotationRate: SIMD3(1.5, 0, -0.25)))
        #expect(heard.values[phoneKeys.acceleration] == vector(0.1, -0.98, 0.02))
        #expect(heard.values[phoneKeys.rotationRate] == vector(1.5, 0, -0.25))
        #expect(heard.values[headphoneKeys.acceleration] == vector(0, 0, 0))
        airpods.send(.sample(acceleration: SIMD3(0, -1, 0), rotationRate: SIMD3(0.3, 0.2, 0.1)))
        #expect(heard.values[headphoneKeys.acceleration] == vector(0, -1, 0))
        #expect(heard.values[headphoneKeys.rotationRate] == vector(0.3, 0.2, 0.1))
        #expect(heard.values[phoneKeys.rotationRate] == vector(1.5, 0, -0.25))

        // Asked for again, as every frame does: nothing restarts.
        device.syncOrigamiMotion([.headphones, .device])
        #expect(phone.starts == 1 && airpods.starts == 1)

        // Only the headphones still asked for: the phone's sensors stop, theirs run on.
        device.syncOrigamiMotion([.headphones])
        #expect(phone.stops == 1 && airpods.stops == 0)
        #expect(device.origamiMotionActive == [.headphones])
        #expect(heard.values[phoneKeys.acceleration] == .array([]))
        #expect(heard.values[phoneKeys.rotationRate] == .array([]))
        phone.send(.sample(acceleration: SIMD3(9, 9, 9), rotationRate: SIMD3(9, 9, 9)))
        #expect(heard.values[phoneKeys.acceleration] == .array([]))
        #expect(heard.values[phoneKeys.rotationRate] == .array([]))
        airpods.send(.sample(acceleration: SIMD3(0.5, -0.5, 0), rotationRate: nil))
        #expect(heard.values[headphoneKeys.acceleration] == vector(0.5, -0.5, 0))
        #expect(heard.values[headphoneKeys.rotationRate] == vector(0.3, 0.2, 0.1))
    }

    @Test func disabledOrOffScreenOrigamiMotionStopsAndDropsLateReadings() {
        let phone = FakeSensor()
        let (device, heard, _) = motionDevice([.device: phone.sensor])
        device.syncOrigamiMotion([.device])
        phone.send(.sample(acceleration: SIMD3(1, 2, 3), rotationRate: SIMD3(4, 5, 6)))
        #expect(heard.values[phoneKeys.acceleration] == vector(1, 2, 3))

        // The player leaves the screen, or the app the front: the sensors stop with it.
        device.stop()
        #expect(phone.stops == 1)
        #expect(device.origamiMotionActive.isEmpty)
        #expect(heard.values[phoneKeys.acceleration] == .array([]))
        #expect(heard.values[phoneKeys.rotationRate] == .array([]))
        phone.send(.sample(acceleration: SIMD3(7, 7, 7), rotationRate: SIMD3(7, 7, 7)), run: 0)
        #expect(heard.values[phoneKeys.acceleration] == .array([]))

        // Back on screen: started anew at zero, and a reading the first run queued is
        // still dropped.
        device.syncOrigamiMotion([.device])
        #expect(phone.starts == 2)
        #expect(heard.values[phoneKeys.acceleration] == vector(0, 0, 0))
        phone.send(.sample(acceleration: SIMD3(7, 7, 7), rotationRate: SIMD3(7, 7, 7)), run: 0)
        #expect(heard.values[phoneKeys.acceleration] == vector(0, 0, 0))
        #expect(heard.values[phoneKeys.rotationRate] == vector(0, 0, 0))
        phone.send(.sample(acceleration: SIMD3(0, 0, -1), rotationRate: nil))
        #expect(heard.values[phoneKeys.acceleration] == vector(0, 0, -1))

        // Enable turned off: the runtime asks for nothing, and the sensors stop.
        device.syncOrigamiMotion([])
        #expect(phone.stops == 2)
        #expect(heard.values[phoneKeys.acceleration] == .array([]))
        phone.send(.sample(acceleration: SIMD3(3, 3, 3), rotationRate: nil))
        #expect(heard.values[phoneKeys.acceleration] == .array([]))
        // Stopped already: leaving the screen stops nothing again.
        device.stop()
        #expect(phone.stops == 2)
    }

    @Test func missingRefusedOrFailedOrigamiMotionReadsAsUnavailable() {
        // A phone with neither source, as the simulator: both read unavailable.
        let (bare, bareHeard, _) = motionDevice([:])
        bare.syncOrigamiMotion([.device, .headphones])
        #expect(bare.origamiMotionActive == [.device, .headphones])
        for key in [phoneKeys.acceleration, phoneKeys.rotationRate, headphoneKeys.acceleration, headphoneKeys.rotationRate] {
            #expect(bareHeard.values[key] == .array([]))
        }

        // An accelerometer without a gyroscope; headphones whose motion access was refused.
        let phone = FakeSensor(acceleration: true, rotationRate: false)
        let airpods = FakeSensor(acceleration: false, rotationRate: false)
        let (device, heard, _) = motionDevice([.device: phone.sensor, .headphones: airpods.sensor])
        device.syncOrigamiMotion([.device, .headphones])
        #expect(heard.values[phoneKeys.acceleration] == vector(0, 0, 0))
        #expect(heard.values[phoneKeys.rotationRate] == .array([]))
        #expect(heard.values[headphoneKeys.acceleration] == .array([]))
        #expect(heard.values[headphoneKeys.rotationRate] == .array([]))
        phone.send(.sample(acceleration: SIMD3(0, 0, -1), rotationRate: SIMD3(1, 1, 1)))
        #expect(heard.values[phoneKeys.acceleration] == vector(0, 0, -1))
        #expect(heard.values[phoneKeys.rotationRate] == .array([]))
        airpods.send(.sample(acceleration: SIMD3(1, 1, 1), rotationRate: SIMD3(1, 1, 1)))
        #expect(heard.values[headphoneKeys.acceleration] == .array([]))

        // A sensor that stops by itself reads unavailable, says nothing more, and is not
        // started again while it is still asked for.
        phone.send(.failed)
        #expect(phone.stops == 1)
        #expect(heard.values[phoneKeys.acceleration] == .array([]))
        phone.send(.sample(acceleration: SIMD3(2, 2, 2), rotationRate: nil))
        #expect(heard.values[phoneKeys.acceleration] == .array([]))
        device.syncOrigamiMotion([.device, .headphones])
        #expect(phone.starts == 1)
        // Asked for anew, it starts again.
        device.syncOrigamiMotion([.headphones])
        device.syncOrigamiMotion([.device, .headphones])
        #expect(phone.starts == 2)
        #expect(heard.values[phoneKeys.acceleration] == vector(0, 0, 0))
    }

    @Test func origamiMotionLeavesThePhonesTiltAndItsRecenteringAlone() throws {
        var heard: [String: Value] = [:]
        var receive: (@MainActor (simd_double3x3, SIMD3<Double>) -> Void)?
        var tiltStops = 0
        let phone = FakeSensor()
        let device = PlayerDevice(
            report: { heard[$0] = $1 }, appearance: { ("Test iPhone", false, 3) }, haptic: { _ in }, sound: { _, _ in },
            motion: .init(start: { receive = $0 }, stop: { tiltStops += 1 }),
            origamiMotion: [.device: phone.sensor]
        )
        device.sync([.motion])
        device.syncOrigamiMotion([.device])
        #expect(device.active == [.motion])
        let send = try #require(receive)
        let down = SIMD3<Double>(0, 0, -1)
        let rest = turn(pitch: 70, roll: 0, yaw: 0)
        send(rest.transpose, rest.transpose * down)
        let tipped = rest * turn(pitch: 10, roll: 0, yaw: 0)
        send(tipped.transpose, tipped.transpose * down)
        #expect(abs((heard["motion.pitch"]?.numberValue ?? .nan) - 10) < 1e-6)

        // Raw readings stopping leave the tilt running, and recentering still works.
        device.syncOrigamiMotion([])
        #expect(tiltStops == 0 && phone.stops == 1)
        device.recenterMotion()
        #expect(heard["motion.pitch"] == .number(0))
        send(tipped.transpose, tipped.transpose * down)
        let further = tipped * turn(pitch: 5, roll: 0, yaw: 0)
        send(further.transpose, further.transpose * down)
        #expect(abs((heard["motion.pitch"]?.numberValue ?? .nan) - 5) < 1e-6)

        // And the tilt stopping leaves the raw readings running.
        device.syncOrigamiMotion([.device])
        device.sync([])
        #expect(tiltStops == 1 && phone.stops == 1)
        phone.send(.sample(acceleration: SIMD3(0, -1, 0), rotationRate: nil))
        #expect(heard[phoneKeys.acceleration] == vector(0, -1, 0))
    }
}
