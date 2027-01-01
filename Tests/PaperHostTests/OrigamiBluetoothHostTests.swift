import Foundation
import Testing
import PaperEngine
@testable import PaperHost

/// The host side of Origami's Bluetooth patches: nothing runs before the person allows
/// device input in a visible Viewer, every write waits for a yes for its device and
/// characteristic, and no answer outlives the prototype being hidden or stopped. The radio
/// here records what it is asked; no test touches Bluetooth.
@Suite struct OrigamiBluetoothHostTests {
    final class Radio: OrigamiBluetoothRadio {
        var events: ((OrigamiBluetoothRadioEvent) -> Void)?
        var status = OrigamiBluetooth.enabled
        var isScanning = false
        var peripherals: [OrigamiBluetoothPeripheral] = [
            .init(identifier: "DEV-1", name: "Strap", rssi: -50, isConnected: false, isConnectable: true, txPower: 0, services: []),
        ]
        var characteristics: Set<String> = ["2A37", "2A38"]
        var log: [String] = []

        func setScanning(_ on: Bool) {
            guard on != isScanning else { return }
            isScanning = on
            log.append("scan \(on)")
        }
        func connect(_ device: String) { log.append("connect \(device)") }
        func disconnect(_ device: String) { log.append("disconnect \(device)") }
        func subscribe(_ device: String, _ characteristic: String) { log.append("subscribe \(device) \(characteristic)") }
        func has(_ device: String, _ characteristic: String) -> Bool { characteristics.contains(characteristic) }
        func write(_ data: Data, _ device: String, _ characteristic: String) -> String? {
            log.append("write \(device) \(characteristic) \(data.count)")
            return nil
        }
        func stop() { log.append("stop") }
        var writes: [String] { log.filter { $0.hasPrefix("write") } }
    }

    final class Rig {
        let hardware = PrototypeHardware()
        var radios: [Radio] = []
        var reports: [OrigamiBluetoothReport] = []
        var consent: [(Bool) -> Void] = []
        var asked: [(target: OrigamiBluetoothWriteTarget, answer: (Bool) -> Void)] = []
        var radio: Radio { radios.last! }

        init(consent answer: Bool? = true, asks: Bool = true) {
            hardware.origamiBluetooth.makeRadio = { [unowned self] in
                let radio = Radio()
                self.radios.append(radio)
                return radio
            }
            hardware.origamiBluetooth.report = { [unowned self] in self.reports.append($0) }
            hardware.requestAuthorization = { [unowned self] reply in
                if let answer { reply(answer) } else { self.consent.append(reply) }
            }
            if asks {
                hardware.origamiBluetooth.requestWriteAuthorization = { [unowned self] in self.asked.append(($0, $1)) }
            }
        }

        static let link = OrigamiBluetoothSync(scan: true, links: ["C": .init(device: "DEV-1", attempt: 1)])

        func sync(_ commands: [OrigamiBluetoothSync.Command] = [], allowsWrites: Bool = true) {
            var sync = Self.link
            sync.commands = commands
            hardware.syncOrigamiBluetooth(sync, allowsWrites: allowsWrites)
        }

        func write(_ characteristic: String = "2A37", attempt: Int = 1) -> OrigamiBluetoothSync.Command {
            .write(connection: "C", attempt: attempt, characteristic: characteristic, data: Data([1, 2]))
        }

        func problems() -> [String] {
            reports.compactMap { if case let .problem(_, _, message) = $0 { message } else { nil } }
        }

        /// Visible, allowed, connected.
        func connect() {
            hardware.isActive = true
            sync()
            radio.events?(.connected("DEV-1"))
        }
    }

    @Test func eachWriteWaitsForItsOwnYesAndADeclinedOneIsNeverAskedAgain() throws {
        let rig = Rig()
        rig.connect()
        #expect(rig.radio.log == ["scan true", "connect DEV-1"])
        #expect(rig.reports.contains(.connected(connection: "C", attempt: 1)))

        // The first write asks; the next to the same characteristic waits with it.
        rig.sync([rig.write()])
        rig.sync([rig.write()])
        #expect(rig.asked.count == 1)
        let target = try #require(rig.asked.first?.target)
        #expect(target == OrigamiBluetoothWriteTarget(device: "DEV-1", name: "Strap", characteristic: "2A37"))
        #expect(target.message.contains("2A37") && target.message.contains("Strap"))
        #expect(rig.radio.writes.isEmpty)

        rig.asked[0].answer(false)
        #expect(rig.problems() == [OrigamiBluetooth.writeRefused, OrigamiBluetooth.writeRefused])
        // Declined, it stays declined: writes every frame ask nothing more.
        for _ in 0..<5 { rig.sync([rig.write()]) }
        #expect(rig.asked.count == 1)
        #expect(rig.radio.writes.isEmpty)
        #expect(rig.problems().count == 7)

        // Another characteristic is its own question.
        rig.sync([rig.write("2A38")])
        #expect(rig.asked.count == 2)
        rig.asked[1].answer(true)
        rig.sync([rig.write("2A38")])
        #expect(rig.asked.count == 2)
        #expect(rig.radio.writes == ["write DEV-1 2A38 2", "write DEV-1 2A38 2"])

        // A characteristic the device doesn't have, or a closed attempt, asks and writes nothing.
        rig.sync([rig.write("FFFF"), rig.write("2A38", attempt: 9)])
        #expect(rig.asked.count == 2)
        #expect(rig.radio.writes.count == 2)
    }

    @Test func hidingForgetsEveryAnswerAndLateAnswersDoNothing() throws {
        let rig = Rig()
        rig.connect()
        rig.sync([rig.write()])
        let late = try #require(rig.asked.first?.answer)

        rig.hardware.isActive = false
        #expect(rig.radio.log.last == "stop")
        #expect(rig.reports.last == .disconnected(connection: "C", attempt: 1, error: ""))
        late(true)
        #expect(rig.radios.count == 1)
        #expect(rig.radio.writes.isEmpty)

        // Visible again: device input is asked again, the same attempt reconnects, and the
        // write asks again.
        rig.connect()
        #expect(rig.radios.count == 2)
        #expect(rig.radio.log.contains("connect DEV-1"))
        rig.sync([rig.write()])
        #expect(rig.asked.count == 2)
        late(true)
        #expect(rig.radio.writes.isEmpty)
        rig.asked[1].answer(true)
        #expect(rig.radio.writes == ["write DEV-1 2A37 2"])
    }

    @Test func aQuestionClosedByADisconnectCannotAnswerTheNextOneAndADeclineEndsWithHiding() throws {
        let rig = Rig()
        rig.connect()
        rig.sync([rig.write()])
        let stale = try #require(rig.asked.first?.answer)

        // The device goes, Connect turns off and on: the same device and characteristic,
        // asked about again for the new attempt.
        rig.radio.events?(.disconnected("DEV-1", error: ""))
        var again = OrigamiBluetoothSync(scan: true, links: ["C": .init(device: "DEV-1", attempt: 2)])
        rig.hardware.syncOrigamiBluetooth(again)
        rig.radio.events?(.connected("DEV-1"))
        again.commands = [rig.write(attempt: 2)]
        rig.hardware.syncOrigamiBluetooth(again)
        #expect(rig.asked.count == 2)
        stale(true)
        #expect(rig.radio.writes.isEmpty)
        #expect(rig.problems().isEmpty)

        // Declined, it stays declined while visible.
        rig.asked[1].answer(false)
        #expect(rig.problems() == [OrigamiBluetooth.writeRefused])
        rig.hardware.syncOrigamiBluetooth(again)
        #expect(rig.asked.count == 2)
        stale(true)
        #expect(rig.radio.writes.isEmpty)

        // Hidden and shown, the decline is forgotten and the person is asked afresh.
        rig.hardware.isActive = false
        rig.hardware.isActive = true
        again.commands = []
        rig.hardware.syncOrigamiBluetooth(again)
        rig.radio.events?(.connected("DEV-1"))
        again.commands = [rig.write(attempt: 2)]
        rig.hardware.syncOrigamiBluetooth(again)
        #expect(rig.asked.count == 3)
        rig.asked[1].answer(true)
        stale(true)
        #expect(rig.radio.writes.isEmpty)
        rig.asked[2].answer(true)
        #expect(rig.radio.writes == ["write DEV-1 2A37 2"])
    }

    @Test func consentAfterStopStartsNothing() throws {
        let rig = Rig(consent: nil)
        rig.hardware.isActive = true
        rig.sync()
        #expect(rig.consent.count == 1)
        #expect(rig.radios.isEmpty)
        // Asked once, however many frames ask for Bluetooth.
        rig.sync()
        #expect(rig.consent.count == 1)
        rig.hardware.stop()
        rig.consent[0](true)
        #expect(rig.radios.isEmpty)
        #expect(rig.reports.isEmpty)
    }

    @Test func declinedDeviceInputReadsAsUnauthorizedOnce() {
        let rig = Rig(consent: false)
        rig.hardware.isActive = true
        rig.sync()
        rig.sync([rig.write()])
        #expect(rig.radios.isEmpty)
        #expect(rig.asked.isEmpty)
        let unauthorized = OrigamiBluetooth.error(forStatus: OrigamiBluetooth.unauthorized)
        #expect(rig.reports == [
            .disconnected(connection: "C", attempt: 1, error: unauthorized),
            .manager(status: OrigamiBluetooth.unauthorized, scanning: false, devices: []),
        ])
    }

    @Test func withoutAPersonOrWhileReplayingNothingIsWritten() {
        // A host that cannot ask (a shared or headless one) refuses every write.
        let headless = Rig(asks: false)
        headless.connect()
        headless.sync([headless.write()])
        #expect(headless.radio.writes.isEmpty)
        #expect(headless.problems() == [OrigamiBluetooth.writeRefused])

        // A replay refuses writes without asking, and leaves reading alone.
        let replay = Rig()
        replay.connect()
        replay.sync([replay.write(), .subscribe(connection: "C", attempt: 1, characteristic: "2A37")], allowsWrites: false)
        #expect(replay.asked.isEmpty)
        #expect(replay.radio.writes.isEmpty)
        #expect(replay.radio.log.contains("subscribe DEV-1 2A37"))
        #expect(replay.problems() == [OrigamiBluetoothHost.writesPaused])
        // An answer that comes during a replay sends nothing either.
        replay.sync([replay.write()])
        replay.hardware.syncOrigamiBluetooth(Rig.link, allowsWrites: false)
        replay.asked[0].answer(true)
        #expect(replay.radio.writes.isEmpty)

        // Without a Viewer to ask for device input, no radio is made at all.
        let hardware = PrototypeHardware()
        var made = 0
        hardware.origamiBluetooth.makeRadio = { made += 1; return Radio() }
        hardware.isActive = true
        hardware.syncOrigamiBluetooth(Rig.link)
        #expect(made == 0)
    }

    @Test func losingRadioPowerCancelsPendingWritePermission() throws {
        let rig = Rig()
        rig.connect()
        rig.sync([rig.write()])
        let stale = try #require(rig.asked.first?.answer)
        rig.radio.status = 3
        rig.radio.events?(.changed)
        stale(true)
        rig.radio.status = OrigamiBluetooth.enabled
        rig.radio.events?(.changed)
        var next = OrigamiBluetoothSync(scan: true, links: ["C": .init(device: "DEV-1", attempt: 2)])
        rig.hardware.syncOrigamiBluetooth(next)
        rig.radio.events?(.connected("DEV-1"))
        next.commands = [rig.write(attempt: 2)]
        rig.hardware.syncOrigamiBluetooth(next)
        try #require(rig.asked.count == 2)
        #expect(rig.radio.writes.isEmpty)
        rig.asked[1].answer(true)
        #expect(rig.radio.writes == ["write DEV-1 2A37 2"])
    }

    @Test func aBluetoothThatIsOffAnswersEachConnect() {
        let rig = Rig()
        rig.hardware.origamiBluetooth.makeRadio = { [unowned rig] in
            let radio = Radio()
            radio.status = 3
            rig.radios.append(radio)
            return radio
        }
        rig.hardware.isActive = true
        rig.sync()
        #expect(rig.reports.contains(.disconnected(connection: "C", attempt: 1, error: "Bluetooth is turned off.")))
        #expect(!rig.radio.log.contains("connect DEV-1"))
        // Closing the link and going idle stops the radio.
        rig.hardware.syncOrigamiBluetooth(OrigamiBluetoothSync())
        #expect(rig.radio.log.last == "stop")
    }
}
