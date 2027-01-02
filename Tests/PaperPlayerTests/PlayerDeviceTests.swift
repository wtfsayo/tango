import Foundation
import QuartzCore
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

    @Test func turnedPrototypeMapsEachPhoneCornerBackToItsScreen() {
        let phone = CALayer(), screen = CALayer()
        phone.bounds = CGRect(x: 0, y: 0, width: 390, height: 844)
        phone.addSublayer(screen)
        let cases: [(OrigamiInterfaceOrientation?, CGPoint)] = [
            (.landscapeRight, CGPoint(x: 20, y: 380)),
            (.landscapeLeft, CGPoint(x: 824, y: 10)),
            (.upsideDown, CGPoint(x: 380, y: 824)),
            (nil, CGPoint(x: 10, y: 20)),
        ]
        for (orientation, expected) in cases {
            PlayerPresentation.fit(screen, in: phone.bounds, orientation: orientation)
            let location = screen.convert(CGPoint(x: 10, y: 20), from: phone)
            #expect(abs(location.x - expected.x) < 0.001 && abs(location.y - expected.y) < 0.001)
            #expect(screen.bounds.width == (orientation?.isLandscape == true ? 844 : 390))
            #expect(screen.bounds.height == (orientation?.isLandscape == true ? 390 : 844))
        }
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
            camera: .init(start: { heard.append("start") }, stop: { heard.append("stop") }, capture: { _ in heard.append("capture") })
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
            camera: .init(start: { starts += 1 }, stop: { stops += 1 }, capture: { _ in },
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

    // MARK: Location

    /// Core Location as a test drives it: it counts opens, system requests, update starts
    /// and closes, answers each open with `authorization`, and keeps what each open was
    /// handed, so a test can send an event as a request that already ended.
    final class FakeLocation {
        var authorization: PlayerDevice.Location.Authorization
        var receivers: [@MainActor (PlayerDevice.Location.Event) -> Void] = []
        var requests = 0
        var updates = 0
        var headingUpdates: [Bool] = []
        var closes = 0
        var opens: Int { receivers.count }

        init(_ authorization: PlayerDevice.Location.Authorization) {
            self.authorization = authorization
        }

        var source: PlayerDevice.Location {
            .init(
                open: { [self] in receivers.append($0); return authorization },
                requestAuthorization: { [self] in requests += 1 },
                startUpdating: { [self] in updates += 1 },
                close: { [self] in closes += 1 },
                setHeadingUpdates: { [self] in headingUpdates.append($0) }
            )
        }

        /// An event from the latest open, or from `run`, counted from 0.
        func send(_ event: PlayerDevice.Location.Event, run: Int? = nil) {
            receivers[run ?? receivers.count - 1](event)
        }
    }

    final class FakeClock {
        var now = Date(timeIntervalSinceReferenceDate: 820_000_000)
    }

    /// The person in front of the player: each request for consent, what it asked for, and
    /// its answer, given when a test says.
    final class Person {
        var asked: [(Bool) -> Void] = []
        var asks: [Set<DeviceCapability>] = []
        func answer(_ allowed: Bool, request: Int? = nil) { asked[request ?? asked.count - 1](allowed) }
    }

    private func fix(_ latitude: Double, _ longitude: Double, at timestamp: Date, accuracy: Double = 10) -> PlayerDevice.Location.Event {
        .reading(.init(latitude: latitude, longitude: longitude, accuracy: accuracy, timestamp: timestamp))
    }

    private func locationDevice(
        _ fake: FakeLocation?, microphone: FakeMicrophone? = nil, report: ((String, Value) -> Void)? = nil
    ) -> (PlayerDevice, Heard, Person, FakeClock) {
        let heard = Heard(), person = Person(), clock = FakeClock()
        let device = PlayerDevice(
            report: report ?? { heard.values[$0] = $1 }, appearance: { ("Test iPhone", false, 3) },
            haptic: { _ in }, sound: { _, _ in }, location: fake?.source, microphone: microphone?.source
        )
        device.now = { clock.now }
        device.requestConsent = { person.asks.append($0); person.asked.append($1) }
        return (device, heard, person, clock)
    }

    private func expectNoLocation(_ heard: Heard, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(heard.values["location.latitude"] == .number(0), sourceLocation: sourceLocation)
        #expect(heard.values["location.longitude"] == .number(0), sourceLocation: sourceLocation)
        #expect(heard.values["location.available"] == .bool(false), sourceLocation: sourceLocation)
    }

    @Test func locationAsksThePersonFirstThenTheSystemAndReportsOnlyOnceBothAllow() {
        let fake = FakeLocation(.notDetermined)
        let (device, heard, person, clock) = locationDevice(fake)
        #expect(device.supported.contains(.location))
        device.sync([])
        #expect(person.asked.isEmpty && fake.opens == 0)

        // Asked for: unavailable at 0, 0, and the person is asked before anything opens.
        device.sync([.location, .clock])
        #expect(device.active == [.location, .clock])
        #expect(person.asked.count == 1 && fake.opens == 0)
        expectNoLocation(heard)
        // Asked for again, as every frame does: not asked twice.
        device.sync([.location, .clock])
        #expect(person.asked.count == 1)

        // Refused: nothing opens, nor is asked again while the request lasts.
        person.answer(false)
        device.sync([.location, .clock])
        #expect(fake.opens == 0 && person.asked.count == 1)
        expectNoLocation(heard)
        #expect(heard.values["location.failed"] == .bool(true))

        // Asked for anew: asked anew. Allowed: the system is asked, once, and nothing updates yet.
        device.sync([.clock])
        device.sync([.location, .clock])
        #expect(person.asked.count == 2 && fake.opens == 0)
        #expect(heard.values["location.failed"] == .bool(false))
        person.answer(true)
        #expect(fake.opens == 1 && fake.requests == 1 && fake.updates == 0)
        fake.send(.authorization(.notDetermined))
        #expect(fake.requests == 1)
        clock.now += 1
        fake.send(fix(51.5, -0.12, at: clock.now))
        expectNoLocation(heard)

        // The system allows it: updates start, and a fresh fix is reported.
        fake.send(.authorization(.allowed))
        fake.send(.authorization(.allowed))
        #expect(fake.updates == 1)
        clock.now += 1
        fake.send(fix(51.5, -0.12, at: clock.now))
        #expect(heard.values["location.latitude"] == .number(51.5))
        #expect(heard.values["location.longitude"] == .number(-0.12))
        #expect(heard.values["location.available"] == .bool(true))

        // A player nobody can answer in never starts location.
        let other = FakeLocation(.allowed)
        let (unasked, unaskedHeard, _, _) = locationDevice(other)
        unasked.requestConsent = nil
        unasked.sync([.location])
        #expect(other.opens == 0 && other.updates == 0)
        expectNoLocation(unaskedHeard)
    }

    @Test func mapHeadingSharesConsentAndStopsIndependentlyOfLocation() {
        let fake = FakeLocation(.notDetermined)
        let (device, heard, person, clock) = locationDevice(fake)
        device.sync([.location])
        device.syncMapHeading(true)
        #expect(person.asks == [[.location]] && fake.opens == 0)
        person.answer(true)
        #expect(fake.requests == 1 && fake.headingUpdates.isEmpty)
        fake.send(.authorization(.allowed))
        device.syncMapHeading(true)
        #expect(fake.headingUpdates == [true] && fake.updates == 1)
        fake.send(fix(48, 2, at: clock.now))
        fake.send(.heading(trueNorth: 80, magnetic: 76, accuracy: 2, timestamp: clock.now))
        #expect(heard.values["location.heading"] == .number(80))

        device.syncMapHeading(false)
        fake.send(.heading(trueNorth: 45, magnetic: 43, accuracy: 2, timestamp: clock.now))
        #expect(fake.headingUpdates == [true, false] && fake.closes == 0)
        #expect(heard.values["location.heading"] == .number(-1))
        #expect(heard.values["location.available"] == .bool(true))

        clock.now += 2
        device.syncMapHeading(true)
        fake.send(.heading(trueNorth: 40, magnetic: 39, accuracy: 3, timestamp: clock.now - 1))
        #expect(heard.values["location.heading"] == .number(-1))
        fake.send(.heading(trueNorth: -1, magnetic: 39, accuracy: 3, timestamp: clock.now))
        #expect(heard.values["location.heading"] == .number(39))
        #expect(person.asks.count == 1 && fake.requests == 1 && fake.opens == 1)
        fake.send(.authorization(.denied))
        fake.send(.heading(trueNorth: 5, magnetic: 4, accuracy: 1, timestamp: clock.now))
        #expect(fake.headingUpdates == [true, false, true, false] && fake.closes == 1)
        #expect(heard.values["location.heading"] == .number(-1))
        expectNoLocation(heard)
    }

    @Test func badHeadingsNeverReplaceCoordinatesOrSurviveAStoppedRun() {
        let fake = FakeLocation(.allowed)
        let (device, heard, person, clock) = locationDevice(fake)
        device.sync([.location])
        person.answer(true)
        #expect(fake.headingUpdates.isEmpty)
        device.syncMapHeading(true)
        let start = clock.now
        clock.now += PlayerDevice.locationMaxAge + 1
        fake.send(fix(0, -120, at: clock.now))
        let bad: [PlayerDevice.Location.Event] = [
            .heading(trueNorth: 1, magnetic: 2, accuracy: -1, timestamp: clock.now),
            .heading(trueNorth: .nan, magnetic: 360, accuracy: 2, timestamp: clock.now),
            .heading(trueNorth: 360, magnetic: -1, accuracy: 2, timestamp: clock.now),
            .heading(trueNorth: 2, magnetic: 4, accuracy: .infinity, timestamp: clock.now),
            .heading(trueNorth: 1, magnetic: 2, accuracy: 1, timestamp: clock.now + 1),
            .headingFailed,
        ]
        fake.send(.heading(trueNorth: 3, magnetic: 5, accuracy: 1, timestamp: start))
        #expect(heard.values["location.heading"] != .number(3))
        for event in bad {
            fake.send(.heading(trueNorth: 0, magnetic: 5, accuracy: 1, timestamp: clock.now))
            #expect(heard.values["location.heading"] == .number(0))
            fake.send(event)
            #expect(heard.values["location.heading"] == .number(-1))
            #expect(heard.values["location.available"] == .bool(true))
            #expect(heard.values["location.longitude"] == .number(-120))
        }
        fake.send(.heading(trueNorth: 20, magnetic: 21, accuracy: 2, timestamp: clock.now))
        device.stop()
        #expect(fake.headingUpdates == [true, false])
        device.sync([.location])
        device.syncMapHeading(true)
        person.answer(true)
        fake.send(.heading(trueNorth: 89, magnetic: 87, accuracy: 2, timestamp: clock.now), run: 0)
        #expect(heard.values["location.heading"] == .number(-1))
        device.stop()
    }

    @Test func cachedStaleOrInvalidFixesClearTheLocationInsteadOfShowingAnOlderOne() {
        let fake = FakeLocation(.allowed)
        let (device, heard, person, clock) = locationDevice(fake)
        let opened = clock.now
        device.sync([.location])
        person.answer(true)
        #expect(fake.opens == 1 && fake.requests == 0 && fake.updates == 1)

        // The fix the system kept from before it opened is not shown.
        fake.send(fix(40.7, -73.9, at: opened - 5))
        expectNoLocation(heard)
        clock.now += 2
        fake.send(fix(35.7, 139.7, at: clock.now))
        #expect(heard.values["location.latitude"] == .number(35.7))

        // Not valid, not on the Earth, or too old when it arrives: cleared, not kept.
        let bad: [PlayerDevice.Location.Event] = [
            fix(35.8, 139.8, at: clock.now, accuracy: -1), fix(35.8, 139.8, at: clock.now, accuracy: .nan),
            fix(91, 0, at: clock.now), fix(0, -180.5, at: clock.now), fix(.nan, 0, at: clock.now),
            fix(35.8, 139.8, at: clock.now + 1),
        ]
        for event in bad {
            fake.send(fix(35.7, 139.7, at: clock.now))
            #expect(heard.values["location.available"] == .bool(true))
            fake.send(event)
            expectNoLocation(heard)
        }
        fake.send(fix(35.7, 139.7, at: clock.now))
        let taken = clock.now
        clock.now += PlayerDevice.locationMaxAge + 1
        fake.send(fix(35.9, 139.9, at: taken))
        expectNoLocation(heard)
        #expect(PlayerDevice.isFresh(.init(latitude: -90, longitude: 180, accuracy: 0, timestamp: taken),
                                     openedAt: taken, now: taken + PlayerDevice.locationMaxAge))

        // No fix for now: cleared, still updating, and the next fix reports again.
        fake.send(fix(35.7, 139.7, at: clock.now))
        fake.send(.failed)
        expectNoLocation(heard)
        #expect(fake.closes == 0)
        fake.send(fix(-33.86, 151.2, at: clock.now))
        #expect(heard.values["location.latitude"] == .number(-33.86))
        #expect(heard.values["location.longitude"] == .number(151.2))
    }

    @Test func deniedOrRevokedLocationClosesClearsAndDropsWhatFollows() {
        // Already refused in Settings: opened to learn so, closed at once, nothing asked or updated.
        let refused = FakeLocation(.denied)
        let (device, heard, person, clock) = locationDevice(refused)
        device.sync([.location])
        person.answer(true)
        #expect(refused.opens == 1 && refused.closes == 1 && refused.requests == 0 && refused.updates == 0)
        refused.send(.authorization(.allowed))
        refused.send(fix(1, 2, at: clock.now))
        #expect(refused.updates == 0)
        expectNoLocation(heard)

        // Refused at the system's prompt.
        let prompted = FakeLocation(.notDetermined)
        let (asking, askingHeard, askingPerson, _) = locationDevice(prompted)
        asking.sync([.location])
        askingPerson.answer(true)
        prompted.send(.authorization(.denied))
        #expect(prompted.requests == 1 && prompted.updates == 0 && prompted.closes == 1)
        expectNoLocation(askingHeard)

        // Revoked while running: the coordinates go at once, and a late fix is dropped.
        let revoked = FakeLocation(.allowed)
        let (running, runningHeard, runningPerson, runningClock) = locationDevice(revoked)
        running.sync([.location])
        runningPerson.answer(true)
        runningClock.now += 1
        revoked.send(fix(37.33, -122.03, at: runningClock.now))
        #expect(runningHeard.values["location.latitude"] == .number(37.33))
        revoked.send(.authorization(.denied))
        #expect(revoked.closes == 1)
        expectNoLocation(runningHeard)
        revoked.send(fix(37.34, -122.04, at: runningClock.now))
        expectNoLocation(runningHeard)
        // Still asked for: not opened again. Stopped: not closed again.
        running.sync([.location])
        #expect(revoked.opens == 1 && runningPerson.asked.count == 1)
        running.sync([])
        #expect(revoked.closes == 1)
    }

    @Test func leavingTheScreenStopsLocationForgetsConsentAndDropsLateAnswersAndFixes() {
        let fake = FakeLocation(.allowed)
        let (device, heard, person, clock) = locationDevice(fake)
        device.sync([.location])
        person.answer(true)
        clock.now += 1
        fake.send(fix(19.4, -99.1, at: clock.now))
        #expect(heard.values["location.available"] == .bool(true))

        // Hidden, or the app left the front: closed and cleared; what the old run sends is dropped.
        device.stop()
        #expect(device.active.isEmpty && fake.closes == 1)
        expectNoLocation(heard)
        fake.send(fix(19.5, -99.2, at: clock.now), run: 0)
        expectNoLocation(heard)

        // Back in front: the person is asked again before anything opens; an answer given
        // after it left again opens nothing.
        device.sync([.location])
        #expect(person.asked.count == 2 && fake.opens == 1)
        device.stop()
        person.answer(true)
        #expect(fake.opens == 1 && fake.closes == 1)
        expectNoLocation(heard)

        // Asked again and allowed: a new run, at 0 until its own fresh fix.
        device.sync([.location])
        person.answer(true)
        #expect(fake.opens == 2 && fake.updates == 2)
        fake.send(fix(19.5, -99.2, at: clock.now), run: 0)
        expectNoLocation(heard)
        clock.now += 1
        fake.send(fix(19.6, -99.3, at: clock.now))
        #expect(heard.values["location.latitude"] == .number(19.6))
    }

    private func reopened(_ graph: Graph) throws -> PaperModel.Document {
        try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(PaperModel.Document(graph: graph)))
    }

    /// The runtime's Location Override asks for the device only while a row picks None; the
    /// player follows each frame, as `PlayerView.step` syncs after the runtime ran.
    @Test func origamiLocationOverrideDrivesTheSourceThroughConsentAndPermission() throws {
        var graph = Graph()
        let value = graph.add(PatchNode(kind: "value", inputs: ["value": .number(9)], valueType: .number))
        let node = graph.add(PatchNode(kind: OrigamiLocation.kind, inputs: ["override": .number(9)]))
        graph.connect(from: PortRef(node: value, port: "value"), to: PortRef(node: node, port: "override"))
        var document = try reopened(graph)
        let runtime = Runtime(document: document)
        let fake = FakeLocation(.notDetermined)
        let (device, _, person, clock) = locationDevice(fake, report: { runtime.setDevice($0, $1) })
        func frame() {
            runtime.tick(dt: 1.0 / 60)
            device.sync(runtime.capabilities)
        }
        func column(_ port: String) -> [Value] { runtime.outputValues(PortRef(node: node, port: port)) }
        func pick(_ override: Double) {
            document.graph.update(value) { $0.inputs["value"] = .number(override) }
            runtime.update(document: document)
            frame()
        }

        // A preset never asks anyone nor opens anything.
        frame(); frame()
        #expect(runtime.capabilities.isEmpty)
        #expect(person.asked.isEmpty && fake.opens == 0)
        #expect(column("name") == [.text("San Francisco, CA, USA")])

        // None: the person is asked, then the system, then a fix reaches the row.
        pick(0)
        #expect(runtime.capabilities == [.location])
        #expect(person.asked.count == 1 && fake.opens == 0)
        #expect(column("latitude") == [.number(0)])
        person.answer(true)
        #expect(fake.opens == 1 && fake.requests == 1 && fake.updates == 0)
        fake.send(.authorization(.allowed))
        #expect(fake.updates == 1)
        clock.now += 1
        let first = clock.now
        fake.send(fix(48.85, 2.35, at: first))
        frame()
        #expect(column("latitude") == [.number(48.85)] && column("longitude") == [.number(2.35)])

        // Revoked in Settings: the row reads 0, 0 on the next frame, still asking.
        fake.send(.authorization(.denied))
        frame()
        #expect(fake.closes == 1 && fake.opens == 1)
        #expect(column("latitude") == [.number(0)] && column("longitude") == [.number(0)])
        #expect(runtime.capabilities == [.location])

        // A preset again: the request ends. None again: asked again, and (allowed in
        // Settings meanwhile) updates start at once.
        pick(12)
        #expect(runtime.capabilities.isEmpty && fake.closes == 1)
        #expect(column("name") == [.text("New York, NY")])
        fake.authorization = .allowed
        clock.now += 5
        pick(0)
        #expect(person.asked.count == 2 && fake.opens == 1)
        person.answer(true)
        #expect(fake.opens == 2 && fake.requests == 1 && fake.updates == 2)
        // What the system kept from the first run is not shown.
        fake.send(fix(48.85, 2.35, at: first))
        frame()
        #expect(column("latitude") == [.number(0)])
        clock.now += 1
        fake.send(fix(40.76, -73.98, at: clock.now))
        frame()
        #expect(column("latitude") == [.number(40.76)])

        // Turned back to a preset: closed, and a late fix reaches nothing.
        pick(1)
        #expect(fake.closes == 2)
        fake.send(fix(1, 1, at: clock.now))
        pick(0)
        #expect(column("latitude") == [.number(0)] && column("longitude") == [.number(0)])
    }

    @Test func aNativeLocationPatchReadsOnlyWhileAddedAndShownAndNeverKeepsAnOldFix() throws {
        var document = try reopened(Graph())
        let runtime = Runtime(document: document)
        let fake = FakeLocation(.allowed)
        let (device, _, person, clock) = locationDevice(fake, report: { runtime.setDevice($0, $1) })
        func frame() {
            runtime.tick(dt: 1.0 / 60)
            device.sync(runtime.capabilities)
        }
        frame()
        #expect(person.asked.isEmpty && fake.opens == 0)

        // Added: asked for at once, and its outputs follow the fix.
        let native = document.graph.add(PatchNode(kind: "location"))
        runtime.update(document: document)
        frame()
        func output(_ port: String) -> Value? { runtime.outputValue(PortRef(node: native, port: port)) }
        #expect(person.asked.count == 1 && fake.opens == 0)
        person.answer(true)
        #expect(fake.opens == 1 && fake.updates == 1)
        clock.now += 1
        fake.send(fix(37.33, -122.03, at: clock.now))
        frame()
        #expect(output("latitude") == .number(37.33) && output("longitude") == .number(-122.03))
        #expect(output("available") == .bool(true))

        // The player hidden, or the app inactive: it stops, as `PlayerView` does, and the
        // runtime keeps no coordinate.
        device.stop()
        _ = runtime.tick(dt: 1.0 / 60)
        #expect(fake.closes == 1)
        #expect(output("latitude") == .number(0) && output("longitude") == .number(0))
        #expect(output("available") == .bool(false))
        fake.send(fix(37.34, -122.04, at: clock.now), run: 0)
        _ = runtime.tick(dt: 1.0 / 60)
        #expect(output("latitude") == .number(0))

        // Shown again: asked again; refused, nothing opens and it stays at 0.
        frame()
        #expect(person.asked.count == 2)
        person.answer(false)
        frame()
        #expect(fake.opens == 1)
        #expect(output("latitude") == .number(0) && output("available") == .bool(false))

        // Removed: nothing asks any more, and nothing runs.
        document.graph.remove(native)
        runtime.update(document: document)
        frame()
        #expect(runtime.capabilities.isEmpty && device.active.isEmpty)
        #expect(fake.opens == 1 && fake.closes == 1 && person.asked.count == 2)
    }

    // MARK: Microphone

    /// The audio input as a test drives it: it answers with `authorization`, keeps each
    /// system request and each start's receiver (so a test can answer or send as a request
    /// that already ended), and counts stops.
    final class FakeMicrophone {
        var authorization: PlayerDevice.Microphone.Authorization
        var hasInput = true
        var requests: [@MainActor (Bool) -> Void] = []
        var receivers: [@MainActor (PlayerDevice.Microphone.Event) -> Void] = []
        var stops = 0
        var starts: Int { receivers.count }

        init(_ authorization: PlayerDevice.Microphone.Authorization) {
            self.authorization = authorization
        }

        var source: PlayerDevice.Microphone {
            .init(
                authorization: { [self] in authorization },
                requestAuthorization: { [self] in requests.append($0) },
                start: { [self] in receivers.append($0); return hasInput },
                stop: { [self] in stops += 1 }
            )
        }

        func send(_ event: PlayerDevice.Microphone.Event, run: Int? = nil) {
            receivers[run ?? receivers.count - 1](event)
        }

        /// The system's answer to the latest request, or to `request`, counted from 0.
        func answer(_ granted: Bool, request: Int? = nil) { requests[request ?? requests.count - 1](granted) }
    }

    private func heardReading(_ heard: Heard) -> (level: Value?, peak: Value?, spectrum: Value?, available: Value?) {
        (heard.values["microphone.level"], heard.values["microphone.peak"],
         heard.values["microphone.spectrum"], heard.values["microphone.available"])
    }

    private func expectSilent(_ heard: Heard, sourceLocation: SourceLocation = #_sourceLocation) {
        for port in ["level", "peak", "low", "mid", "high", "frequency"] {
            #expect(heard.values["microphone." + port] == .number(0), sourceLocation: sourceLocation)
        }
        #expect(heard.values["microphone.waveform"] == .array([]), sourceLocation: sourceLocation)
        #expect(heard.values["microphone.spectrum"] == .array([]), sourceLocation: sourceLocation)
        #expect(heard.values["microphone.available"] == .bool(false), sourceLocation: sourceLocation)
    }

    @Test func microphoneAsksThePersonThenTheSystemAndReadsOnlyWhileRunning() {
        let mic = FakeMicrophone(.notDetermined)
        let (device, heard, person, _) = locationDevice(nil, microphone: mic)
        #expect(device.supported.contains(.microphone))

        // Asked for: silent and unavailable, and the person is asked before the system.
        device.sync([.microphone])
        #expect(person.asks == [[.microphone]] && mic.requests.isEmpty && mic.starts == 0)
        expectSilent(heard)
        device.sync([.microphone])
        #expect(person.asked.count == 1)

        // Allowed here, then by the system: the input starts, once.
        person.answer(true)
        #expect(mic.requests.count == 1 && mic.starts == 0)
        mic.answer(true)
        mic.answer(true)
        #expect(mic.starts == 1 && heard.values["microphone.available"] == .bool(true))

        // Readings reach every port; what is out of range or not a number is held to it.
        mic.send(.reading(AudioReading(level: 0.5, peak: 0.8, frequency: 440, spectrum: [0.1, 0.2])))
        #expect(heardReading(heard).level == .number(0.5) && heardReading(heard).peak == .number(0.8))
        #expect(heard.values["microphone.frequency"] == .number(440))
        #expect(heardReading(heard).spectrum == .array([.number(0.1), .number(0.2)]))
        mic.send(.reading(AudioReading(level: .nan, peak: 7, frequency: -1, spectrum: [.infinity])))
        #expect(heardReading(heard).level == .number(0) && heardReading(heard).peak == .number(1))
        #expect(heard.values["microphone.frequency"] == .number(0))
        #expect(heardReading(heard).spectrum == .array([.number(1)]))

        // Interrupted (a call, the route changing): silent, not the last reading, and
        // heard again when it comes back; nothing was stopped.
        mic.send(.interrupted)
        expectSilent(heard)
        #expect(mic.stops == 0)
        mic.send(.reading(AudioReading(level: 0.3)))
        #expect(heardReading(heard).level == .number(0.3) && heardReading(heard).available == .bool(true))

        // No longer asked for: stopped and cleared; a reading still on its way is dropped.
        device.sync([])
        #expect(mic.stops == 1)
        expectSilent(heard)
        mic.send(.reading(AudioReading(level: 0.9)), run: 0)
        expectSilent(heard)

        // Asked for anew: asked anew, and (already allowed by the system) started at once.
        mic.authorization = .allowed
        device.sync([.microphone])
        #expect(person.asked.count == 2 && mic.starts == 1)
        person.answer(true)
        #expect(mic.requests.count == 1 && mic.starts == 2)
        // The old request's system answer arriving late starts nothing more.
        mic.answer(true, request: 0)
        #expect(mic.starts == 2)

        // A player nobody can answer in never starts the microphone.
        let other = FakeMicrophone(.allowed)
        let (unasked, unaskedHeard, _, _) = locationDevice(nil, microphone: other)
        unasked.requestConsent = nil
        unasked.sync([.microphone])
        #expect(other.starts == 0 && other.requests.isEmpty)
        expectSilent(unaskedHeard)
    }

    @Test func refusedMissingOrFailedMicrophoneStaysSilentUntilAskedAnew() {
        // The person says no: nothing is asked of the system, nothing starts.
        let declined = FakeMicrophone(.allowed)
        let (device, heard, person, _) = locationDevice(nil, microphone: declined)
        device.sync([.microphone])
        person.answer(false)
        device.sync([.microphone])
        #expect(declined.starts == 0 && declined.requests.isEmpty && person.asked.count == 1)
        expectSilent(heard)

        // Refused in Settings: not asked, not started, and not again while still asked for.
        let refused = FakeMicrophone(.denied)
        let (settings, settingsHeard, settingsPerson, _) = locationDevice(nil, microphone: refused)
        settings.sync([.microphone])
        settingsPerson.answer(true)
        settings.sync([.microphone])
        #expect(refused.requests.isEmpty && refused.starts == 0 && settingsPerson.asked.count == 1)
        expectSilent(settingsHeard)

        // Refused at the system's prompt.
        let prompted = FakeMicrophone(.notDetermined)
        let (asking, askingHeard, askingPerson, _) = locationDevice(nil, microphone: prompted)
        asking.sync([.microphone])
        askingPerson.answer(true)
        prompted.answer(false)
        #expect(prompted.starts == 0 && prompted.stops == 0)
        expectSilent(askingHeard)

        // No input to be had: unavailable, nothing to stop.
        let missing = FakeMicrophone(.allowed)
        missing.hasInput = false
        let (noInput, noInputHeard, noInputPerson, _) = locationDevice(nil, microphone: missing)
        noInput.sync([.microphone])
        noInputPerson.answer(true)
        #expect(missing.starts == 1 && missing.stops == 0)
        expectSilent(noInputHeard)
        missing.send(.reading(AudioReading(level: 0.4)))
        expectSilent(noInputHeard)

        // Failed while running: stopped and cleared, a late reading dropped, and not
        // started again until the prototype asks anew.
        let failing = FakeMicrophone(.allowed)
        let (running, runningHeard, runningPerson, _) = locationDevice(nil, microphone: failing)
        running.sync([.microphone])
        runningPerson.answer(true)
        failing.send(.reading(AudioReading(level: 0.6)))
        failing.send(.failed)
        #expect(failing.stops == 1)
        expectSilent(runningHeard)
        failing.send(.reading(AudioReading(level: 0.6)))
        expectSilent(runningHeard)
        running.sync([.microphone])
        #expect(failing.starts == 1 && runningPerson.asked.count == 1)
        running.sync([])
        #expect(failing.stops == 1)
    }

    @Test func locationAndMicrophoneStartedTogetherAreAskedOnceAndTheSystemPromptIsNotAskedTwice() {
        let fake = FakeLocation(.notDetermined), mic = FakeMicrophone(.notDetermined)
        let (device, heard, person, clock) = locationDevice(fake, microphone: mic)

        // One question for both, and one yes opens both to the system.
        device.sync([.location, .microphone])
        #expect(person.asks == [[.location, .microphone]])
        person.answer(true)
        #expect(fake.opens == 1 && fake.requests == 1 && mic.requests.count == 1)

        // The system's prompts take the app from the front, which stops everything; back in
        // front, the person is not asked again, and what the system said now counts.
        device.stop()
        #expect(fake.closes == 1 && mic.stops == 0)
        mic.answer(true)
        #expect(mic.starts == 0)
        fake.authorization = .allowed
        mic.authorization = .allowed
        device.sync([.location, .microphone])
        #expect(person.asked.count == 1)
        #expect(fake.opens == 2 && fake.updates == 1 && mic.starts == 1)
        clock.now += 1
        fake.send(fix(52.52, 13.4, at: clock.now))
        mic.send(.reading(AudioReading(level: 0.7)))
        #expect(heard.values["location.latitude"] == .number(52.52) && heardReading(heard).level == .number(0.7))

        // Leaving the front once both run forgets the yes: asked again, once for both.
        device.stop()
        #expect(mic.stops == 1 && fake.closes == 2)
        expectSilent(heard)
        expectNoLocation(heard)
        device.sync([.location, .microphone])
        #expect(person.asks.count == 2 && person.asks.last == [.location, .microphone])

        // A carried yes lasts one return only: left again before it came back, it is gone.
        let later = FakeMicrophone(.notDetermined)
        let (again, _, againPerson, _) = locationDevice(nil, microphone: later)
        again.sync([.microphone])
        againPerson.answer(true)
        again.stop()
        again.stop()
        again.sync([.microphone])
        #expect(againPerson.asked.count == 2 && later.requests.count == 1)

        // The microphone added while location already runs is asked for alone.
        let (adding, _, addingPerson, _) = locationDevice(FakeLocation(.allowed), microphone: FakeMicrophone(.allowed))
        adding.sync([.location])
        addingPerson.answer(true)
        adding.sync([.location, .microphone])
        #expect(addingPerson.asks == [[.location], [.microphone]])
    }

    /// Native and imported Origami microphones through a saved document, as the player
    /// runs one: `PlayerView.step` syncs after each frame.
    @Test func savedMicrophoneMeterGraphFollowsTheInputThroughEditsAndLeavingTheScreen() throws {
        var graph = Graph()
        let native = graph.add(PatchNode(kind: "microphone"))
        let pack = graph.add(PatchNode(kind: "origamiMicrophone", inputs: ["enable": .bool(false)]))
        let meter = graph.add(PatchNode(kind: "origamiAudioMeter", inputs: ["resolution": .number(3)]))
        for port in ["spectrum", "level", "peak"] {
            graph.connect(from: PortRef(node: native, port: port), to: PortRef(node: pack, port: port))
        }
        graph.connect(from: PortRef(node: pack, port: "metering"), to: PortRef(node: meter, port: "metering"))
        var document = try reopened(graph)
        let runtime = Runtime(document: document)
        let mic = FakeMicrophone(.allowed)
        let (device, _, person, _) = locationDevice(nil, microphone: mic, report: { runtime.setDevice($0, $1) })
        func frame() {
            runtime.tick(dt: 1.0 / 60)
            device.sync(runtime.capabilities)
        }
        func output(_ node: UUID, _ port: String) -> Value? { runtime.outputValue(PortRef(node: node, port: port)) }

        // Neither opening the document nor evaluating a disabled meter asks for access.
        #expect(runtime.capabilities.isEmpty)
        frame()
        #expect(person.asks.isEmpty && runtime.capabilities.isEmpty)
        document.graph.update(pack) { $0.inputs["enable"] = .bool(true) }
        runtime.update(document: document)
        frame()
        frame()
        #expect(runtime.capabilities == [.microphone])
        #expect(person.asks == [[.microphone]] && mic.starts == 0)
        #expect(output(meter, "volume") == .number(0) && output(pack, "metering") == .array([]))
        person.answer(true)
        #expect(mic.starts == 1)
        mic.send(.reading(AudioReading(level: 1, peak: 1, spectrum: [0.1, 0.3, 0.4, 0.6, 0.8, 1.0])))
        frame()
        #expect(output(native, "level") == .number(1) && output(native, "available") == .bool(true))
        #expect(output(meter, "volume") == .number(1) && output(meter, "peak") == .number(1))
        #expect(output(meter, "bands")?.arrayValue.count == 3)

        // Enable off: the meter clears immediately, then the player's reset reaches the feeder.
        document.graph.update(pack) { $0.inputs["enable"] = .bool(false) }
        runtime.update(document: document)
        frame()
        #expect(output(pack, "metering") == .array([]) && output(meter, "volume") == .number(0))
        #expect(runtime.capabilities.isEmpty && device.active.isEmpty && mic.stops == 1)
        frame()
        #expect(output(native, "level") == .number(0) && output(native, "available") == .bool(false))
        #expect(output(native, "spectrum") == .array([]))
        mic.send(.reading(AudioReading(level: 0.8)), run: 0)
        _ = runtime.tick(dt: 1.0 / 60)
        #expect(output(native, "level") == .number(0))

        // Enabled again: asked again, and the meter follows the new input.
        document.graph.update(pack) { $0.inputs["enable"] = .bool(true) }
        runtime.update(document: document)
        frame()
        #expect(person.asked.count == 2)
        person.answer(true)
        mic.send(.reading(AudioReading(level: 1, peak: 1)))
        frame()
        #expect(output(meter, "volume") == .number(1))

        // Hidden while running: a late reading cannot reach the graph on return.
        device.stop()
        mic.send(.reading(AudioReading(level: 0.8)), run: 1)
        _ = runtime.tick(dt: 1.0 / 60)
        #expect(mic.stops == 2 && output(native, "available") == .bool(false))
        #expect(output(meter, "volume") == .number(0))
        frame()
        #expect(person.asked.count == 3)
        person.answer(true)
        #expect(mic.starts == 3)

        // The microphone patch removed: nothing asks, the input stops, the meter is silent.
        document.graph.remove(native)
        runtime.update(document: document)
        frame()
        #expect(runtime.capabilities.isEmpty && device.active.isEmpty && mic.stops == 3)
        frame()
        #expect(output(meter, "volume") == .number(0) && output(pack, "metering") == .array([]))
    }

    @Test func microphoneDemandFollowsLiveRowsSharedFeedersAndIndependentWires() throws {
        var graph = Graph()
        let native = graph.add(PatchNode(kind: "microphone"))
        let off = graph.add(PatchNode(kind: "origamiMicrophone", inputs: ["enable": .bool(false)]))
        let mixed = graph.add(PatchNode(kind: "origamiMicrophone"))
        let flags = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .bool(false), "value1": .bool(true)],
                                        valueType: .bool, inputCount: 2))
        let level = PortRef(node: native, port: "level")
        let mixedLevel = PortRef(node: mixed, port: "level")
        graph.connect(from: level, to: .init(node: off, port: "level"))
        graph.connect(from: level, to: mixedLevel)
        graph.connect(from: .init(node: flags, port: "loop"), to: .init(node: mixed, port: "enable"))
        var document = try reopened(graph)
        let runtime = Runtime(document: document)
        func editFrame() {
            runtime.update(document: document)
            runtime.tick(dt: 0)
        }
        runtime.setDevice("microphone.level", .number(1))
        runtime.tick(dt: 0)
        let metering = PortRef(node: mixed, port: "metering")
        #expect(runtime.outputValues(metering) == [.array([]), .array([.number(1), .number(0)])])
        #expect(runtime.capabilities == [.microphone])
        runtime.restart()
        #expect(runtime.capabilities.isEmpty)
        runtime.tick(dt: 0)
        runtime.tick(dt: 0)
        #expect(runtime.capabilities == [.microphone])

        document.graph.update(flags) { $0.inputs["value1"] = .bool(false) }
        editFrame()
        #expect(runtime.capabilities.isEmpty)
        document.graph.update(flags) { $0.inputs["value1"] = .bool(true) }
        editFrame()
        #expect(runtime.capabilities == [.microphone])

        // Even a true Enable has no rows if another input loop is empty.
        let empty = document.graph.add(PatchNode(kind: "loop", inputs: ["count": .number(0)]))
        document.graph.connect(from: .init(node: empty, port: "index"), to: .init(node: mixed, port: "peak"))
        editFrame()
        #expect(runtime.outputValues(metering).isEmpty && runtime.capabilities.isEmpty)
        document.graph.remove(empty)
        editFrame()
        #expect(runtime.capabilities == [.microphone])

        // A literal-only enabled pack cannot turn on the disabled sibling's feeder.
        document.graph.disconnect(input: mixedLevel)
        editFrame()
        #expect(runtime.capabilities.isEmpty)
        let reader = document.graph.add(PatchNode(kind: "loop"))
        document.graph.connect(from: level, to: .init(node: reader, port: "count"))
        editFrame()
        #expect(runtime.capabilities == [.microphone])
        document.graph.remove(reader)
        editFrame()
        #expect(runtime.capabilities.isEmpty)
        let standalone = document.graph.add(PatchNode(kind: "microphone"))
        editFrame()
        #expect(runtime.capabilities == [.microphone])
        document.graph.remove(standalone)
        editFrame()
        #expect(runtime.capabilities.isEmpty)
    }
}
