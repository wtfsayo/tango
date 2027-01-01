@preconcurrency import CoreBluetooth
import Foundation
import PaperEngine

/// A characteristic a prototype wants to write, as the person is asked about it.
public struct OrigamiBluetoothWriteTarget: Sendable, Hashable {
    /// The device's identifier on this phone or Mac.
    public let device: String
    /// Its name as the system reports it; empty when it has none.
    public let name: String
    public let characteristic: String

    /// What the question says.
    public var message: String {
        let who = name.isEmpty ? "the device \(device)" : "“\(name)” (\(device))"
        return "This prototype wants to send data to characteristic \(characteristic) on \(who). Tango asks once for each device and characteristic while the prototype stays visible."
    }
}

/// What the radio says happened.
enum OrigamiBluetoothRadioEvent {
    /// Its status, scanning or devices changed.
    case changed
    case connected(String)
    case disconnected(String, error: String)
    case value(device: String, characteristic: String, Data)
}

/// The Bluetooth radio the host drives, after BTCentral: CoreBluetooth in the apps
/// (`CoreBluetoothRadio`). Tests give the host one of their own, so none touches hardware.
protocol OrigamiBluetoothRadio: AnyObject {
    var events: ((OrigamiBluetoothRadioEvent) -> Void)? { get set }
    /// BTServiceStatus.
    var status: Int { get }
    var isScanning: Bool { get }
    /// While scanning, what it has found; afterwards, the list as the scan stopped.
    var peripherals: [OrigamiBluetoothPeripheral] { get }
    func setScanning(_ on: Bool)
    /// Connects a device it has found; asks nothing of one it hasn't.
    func connect(_ device: String)
    func disconnect(_ device: String)
    /// Observes a characteristic, now or once discovered, and reads what it holds.
    func subscribe(_ device: String, _ characteristic: String)
    /// Whether a connected device has the characteristic.
    func has(_ device: String, _ characteristic: String) -> Bool
    /// Writes without response; a reason when it cannot.
    func write(_ data: Data, _ device: String, _ characteristic: String) -> String?
    func stop()
}

/// Origami's Bluetooth data channels (BluetoothDataChannel, BTCentral) for one prototype.
/// `PrototypeHardware` runs it only while the prototype is visible and the person allowed
/// device input; each write also needs the person's yes for that device and
/// characteristic, asked through `requestWriteAuthorization` and kept only here, until
/// the prototype is hidden, stopped, or stops asking for hardware. Nothing in a document
/// answers either question.
public final class OrigamiBluetoothHost {
    public var report: ((OrigamiBluetoothReport) -> Void)?
    /// Asks the person whether the prototype may write a characteristic. Without it every
    /// write is refused.
    public var requestWriteAuthorization: ((OrigamiBluetoothWriteTarget, @escaping (Bool) -> Void) -> Void)?
    /// Writes only go out while this is on; off, they are refused (a replay, an automated run).
    var allowsWrites = true
    var makeRadio: () -> any OrigamiBluetoothRadio = { CoreBluetoothRadio() }

    /// Not sent while the host runs the prototype by itself.
    public static let writesPaused = "Sending is paused while the prototype runs by itself."
    static let mostWaitingWrites = 8

    private struct Link {
        let device: String
        let attempt: Int
        /// The channel's device is still its own (BluetoothDataChannel's `deviceUUID_`).
        var started: Bool
        var connected = false
    }

    private struct Key: Hashable {
        let device: String
        let characteristic: String
    }

    private struct Write {
        let connection: String
        let attempt: Int
        let data: Data
    }

    private var radio: (any OrigamiBluetoothRadio)?
    private var links: [String: Link] = [:]
    private var grants: [Key: Bool] = [:]
    /// Writes waiting for the one open question about their device and characteristic,
    /// with that question's token. An answer to any other question is let go.
    private var waiting: [Key: (token: Int, writes: [Write])] = [:]
    /// Tokens for questions: never reused, so no answer can stand for a later question.
    private var questions = 0
    private var published: (status: Int, scanning: Bool, devices: [OrigamiBluetoothPeripheral])?

    public init() {}

    /// What the prototype asks for after a frame. `allowed` is the person's answer to device
    /// input: nil while not given, when nothing runs.
    func run(_ sync: OrigamiBluetoothSync, allowed: Bool?) {
        guard let allowed else { return }
        guard allowed else {
            refuse(sync)
            return
        }
        if sync.isIdle {
            // Every channel already said it disconnected, in the runtime.
            links = [:]
            if radio != nil { stopRadio() }
            return
        }
        let radio = self.radio ?? startRadio()
        for (id, link) in links where sync.links[id]?.attempt != link.attempt {
            links[id] = nil
            forgetWrites(to: id)
            // BluetoothDataChannel::disconnect.
            if link.started { radio.disconnect(link.device) }
        }
        radio.setScanning(sync.scan)
        for (id, wanted) in sync.links.sorted(by: { $0.value.attempt < $1.value.attempt }) where links[id] == nil {
            // BluetoothDataChannel::connect.
            let status = radio.status
            guard status == OrigamiBluetooth.enabled else {
                links[id] = Link(device: wanted.device, attempt: wanted.attempt, started: false)
                report?(.disconnected(connection: id, attempt: wanted.attempt, error: OrigamiBluetooth.error(forStatus: status)))
                continue
            }
            links[id] = Link(device: wanted.device, attempt: wanted.attempt, started: true)
            radio.connect(wanted.device)
        }
        for command in sync.commands { perform(command, radio) }
        publish()
    }

    /// The prototype was hidden or stopped, or the person's answer was forgotten: the radio
    /// stops, links say they disconnected, and every answer about writes is forgotten.
    func deactivate() {
        grants = [:]
        waiting = [:]
        let open = links.filter { $0.value.started }
        links = [:]
        if radio != nil { stopRadio() }
        for (id, link) in open {
            report?(.disconnected(connection: id, attempt: link.attempt, error: ""))
        }
    }

    /// Device input refused: Bluetooth reads as unauthorized, as Origami's would without
    /// permission, and each connect says so once.
    private func refuse(_ sync: OrigamiBluetoothSync) {
        if radio != nil { stopRadio() }
        guard !sync.isIdle else {
            links = [:]
            return
        }
        links = links.filter { sync.links[$0.key]?.attempt == $0.value.attempt }
        for (id, wanted) in sync.links where links[id] == nil {
            links[id] = Link(device: wanted.device, attempt: wanted.attempt, started: false)
            report?(.disconnected(connection: id, attempt: wanted.attempt,
                                  error: OrigamiBluetooth.error(forStatus: OrigamiBluetooth.unauthorized)))
        }
        publish(status: OrigamiBluetooth.unauthorized, scanning: false, devices: published?.devices ?? [])
    }

    private func startRadio() -> any OrigamiBluetoothRadio {
        let radio = makeRadio()
        radio.events = { [weak self, weak radio] event in
            guard let self, let radio, self.radio === radio else { return }
            self.handle(event, radio)
        }
        self.radio = radio
        return radio
    }

    private func stopRadio() {
        guard let radio else { return }
        let devices = radio.peripherals
        radio.events = nil
        radio.stop()
        self.radio = nil
        waiting = [:]
        for id in Array(links.keys) {
            links[id]?.started = false
            links[id]?.connected = false
        }
        publish(status: published?.status ?? 0, scanning: false, devices: devices)
    }

    private func handle(_ event: OrigamiBluetoothRadioEvent, _ radio: any OrigamiBluetoothRadio) {
        switch event {
        case .changed:
            // BluetoothDataChannel::serviceStatusChanged: no longer connected to anything,
            // without a word.
            if radio.status != OrigamiBluetooth.enabled {
                waiting.removeAll()
                for id in Array(links.keys) {
                    links[id]?.started = false
                    links[id]?.connected = false
                }
            }
            publish()
        case let .connected(device):
            for (id, link) in links where link.started && link.device == device {
                links[id]?.connected = true
                report?(.connected(connection: id, attempt: link.attempt))
            }
        case let .disconnected(device, error):
            for (id, link) in links where link.started && link.device == device {
                links[id]?.started = false
                links[id]?.connected = false
                forgetWrites(to: id)
                report?(.disconnected(connection: id, attempt: link.attempt, error: error))
            }
        case let .value(device, characteristic, data):
            for (id, link) in links where link.started && link.device == device {
                report?(.received(connection: id, attempt: link.attempt, characteristic: characteristic, data: data))
            }
        }
    }

    private func perform(_ command: OrigamiBluetoothSync.Command, _ radio: any OrigamiBluetoothRadio) {
        switch command {
        case let .subscribe(id, attempt, characteristic):
            guard let link = links[id], link.attempt == attempt, link.started else { return }
            radio.subscribe(link.device, characteristic)
        case let .write(id, attempt, characteristic, data):
            // BluetoothDataChannel::sendRequest and BTCentral: nothing for a device that
            // isn't connected or a characteristic it doesn't have.
            guard let link = links[id], link.attempt == attempt, link.connected,
                  radio.has(link.device, characteristic) else { return }
            guard allowsWrites else {
                report?(.problem(connection: id, attempt: attempt, message: Self.writesPaused))
                return
            }
            let key = Key(device: link.device, characteristic: characteristic)
            let write = Write(connection: id, attempt: attempt, data: data)
            switch grants[key] {
            case true?:
                send(write, key, radio)
            case false?:
                report?(.problem(connection: id, attempt: attempt, message: OrigamiBluetooth.writeRefused))
            case nil:
                if let open = waiting[key] {
                    // Asked already: it waits for the answer, with a few others.
                    if open.writes.count < Self.mostWaitingWrites {
                        waiting[key]?.writes.append(write)
                    } else {
                        report?(.problem(connection: id, attempt: attempt, message: OrigamiBluetooth.tooMuch))
                    }
                    return
                }
                questions += 1
                let token = questions
                waiting[key] = (token, [write])
                guard let ask = requestWriteAuthorization else {
                    answer(key, allowed: false, token: token)
                    return
                }
                let name = radio.peripherals.first { $0.identifier == link.device }?.name ?? ""
                ask(OrigamiBluetoothWriteTarget(device: link.device, name: name, characteristic: characteristic)) { [weak self] allowed in
                    self?.answer(key, allowed: allowed, token: token)
                }
            }
        }
    }

    /// The person's answer. One to a question that no longer waits (the prototype was hidden
    /// or stopped, or its writes' device disconnected) is ignored, and the question is
    /// asked again when a write next needs it.
    private func answer(_ key: Key, allowed: Bool, token: Int) {
        guard let open = waiting[key], open.token == token else { return }
        waiting[key] = nil
        grants[key] = allowed
        for write in open.writes {
            guard let link = links[write.connection], link.attempt == write.attempt, link.connected else { continue }
            if !allowed {
                report?(.problem(connection: write.connection, attempt: write.attempt, message: OrigamiBluetooth.writeRefused))
            } else if !allowsWrites {
                report?(.problem(connection: write.connection, attempt: write.attempt, message: Self.writesPaused))
            } else if let radio {
                send(write, key, radio)
            }
        }
    }

    private func send(_ write: Write, _ key: Key, _ radio: any OrigamiBluetoothRadio) {
        if let problem = radio.write(write.data, key.device, key.characteristic) {
            report?(.problem(connection: write.connection, attempt: write.attempt, message: problem))
        }
    }

    private func forgetWrites(to connection: String) {
        for (key, open) in waiting {
            let writes = open.writes.filter { $0.connection != connection }
            // A question left without writes is closed: its answer is let go.
            waiting[key] = writes.isEmpty ? nil : (open.token, writes)
        }
    }

    private func publish() {
        guard let radio else { return }
        publish(status: radio.status, scanning: radio.isScanning, devices: radio.peripherals)
    }

    private func publish(status: Int, scanning: Bool, devices: [OrigamiBluetoothPeripheral]) {
        if let published, published.status == status, published.scanning == scanning, published.devices == devices { return }
        published = (status, scanning, devices)
        report?(.manager(status: status, scanning: scanning, devices: devices))
    }
}

/// BTCentral and BTPeripheralModel over CoreBluetooth, on the main queue.
final class CoreBluetoothRadio: NSObject, OrigamiBluetoothRadio, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    var events: ((OrigamiBluetoothRadioEvent) -> Void)?
    private var central: CBCentralManager?
    private var found: [String: (peripheral: CBPeripheral, info: OrigamiBluetoothPeripheral)] = [:]
    private var order: [String] = []
    private var characteristics: [String: [String: CBCharacteristic]] = [:]
    /// BTCentral's `_scheduledCharacteristicSubscriptions`: device, then characteristics.
    private var scheduled: [String: Set<String>] = [:]
    private var snapshot: [OrigamiBluetoothPeripheral] = []

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    var status: Int {
        switch central?.state {
        case .unsupported?: 1
        case .unauthorized?: 2
        case .poweredOff?: 3
        case .poweredOn?: 4
        default: 0
        }
    }

    var isScanning: Bool { central?.isScanning ?? false }

    var peripherals: [OrigamiBluetoothPeripheral] {
        isScanning ? order.compactMap { found[$0]?.info } : snapshot
    }

    func setScanning(_ on: Bool) {
        guard let central else { return }
        if on, !central.isScanning, central.state == .poweredOn {
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            events?(.changed)
        } else if !on, central.isScanning {
            stopScan()
        }
    }

    private func stopScan() {
        central?.stopScan()
        snapshot = order.compactMap { found[$0]?.info }
        events?(.changed)
    }

    func connect(_ device: String) {
        guard let peripheral = found[device]?.peripheral else { return }
        // BTCentral stops scanning to connect; a Manager still scanning starts it again.
        if isScanning { stopScan() }
        central?.connect(peripheral)
    }

    func disconnect(_ device: String) {
        guard let peripheral = found[device]?.peripheral else { return }
        central?.cancelPeripheralConnection(peripheral)
    }

    func subscribe(_ device: String, _ characteristic: String) {
        guard let peripheral = found[device]?.peripheral, let target = characteristics[device]?[characteristic] else {
            if found[device] != nil, (scheduled[device]?.count ?? 0) < 64 { scheduled[device, default: []].insert(characteristic) }
            return
        }
        observe(target, on: peripheral)
    }

    private func observe(_ characteristic: CBCharacteristic, on peripheral: CBPeripheral) {
        if characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) {
            peripheral.setNotifyValue(true, for: characteristic)
        }
        if peripheral.state == .connected, characteristic.properties.contains(.read) {
            peripheral.readValue(for: characteristic)
        }
    }

    func has(_ device: String, _ characteristic: String) -> Bool {
        found[device]?.peripheral.state == .connected && characteristics[device]?[characteristic] != nil
    }

    func write(_ data: Data, _ device: String, _ characteristic: String) -> String? {
        guard let peripheral = found[device]?.peripheral, let target = characteristics[device]?[characteristic] else { return nil }
        guard target.properties.contains(.writeWithoutResponse) else {
            return "This characteristic doesn’t accept writes without response, so nothing was sent."
        }
        let most = peripheral.maximumWriteValueLength(for: .withoutResponse)
        guard data.count <= most else {
            return "Message is longer than this device accepts (\(most) bytes), so it was not sent."
        }
        peripheral.writeValue(data, for: target, type: .withoutResponse)
        return nil
    }

    func stop() {
        events = nil
        central?.stopScan()
        for (_, entry) in found {
            entry.peripheral.delegate = nil
            if entry.peripheral.state != .disconnected { central?.cancelPeripheralConnection(entry.peripheral) }
        }
        found = [:]
        order = []
        characteristics = [:]
        scheduled = [:]
        central?.delegate = nil
        central = nil
    }

    private func refresh(_ peripheral: CBPeripheral) {
        let id = peripheral.identifier.uuidString
        found[id]?.peripheral = peripheral
        found[id]?.info.name = String((peripheral.name ?? "").prefix(128))
        found[id]?.info.isConnected = peripheral.state == .connected
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        events?(.changed)
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central else { return }
        let id = peripheral.identifier.uuidString
        // Known devices are refreshed; new ones are listed up to Devices' limit.
        guard found[id] != nil || order.count < OrigamiBluetooth.mostListed else { return }
        peripheral.delegate = self
        let uuids = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
            + (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
        var services: [String] = []
        for uuid in uuids where services.count < 32 && !services.contains(uuid.uuidString) { services.append(uuid.uuidString) }
        let rssi = RSSI.doubleValue
        let info = OrigamiBluetoothPeripheral(
            identifier: id, name: String((peripheral.name ?? "").prefix(128)), rssi: rssi.isFinite ? rssi : 0,
            isConnected: peripheral.state == .connected,
            isConnectable: (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? false,
            txPower: Double((advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber)?.intValue ?? 0),
            services: services)
        if found[id] == nil { order.append(id) }
        found[id] = (peripheral, info)
        events?(.changed)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central, found[peripheral.identifier.uuidString] != nil else { return }
        peripheral.discoverServices(nil)
        refresh(peripheral)
        events?(.connected(peripheral.identifier.uuidString))
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        lost(peripheral, central, error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        lost(peripheral, central, error)
    }

    private func lost(_ peripheral: CBPeripheral, _ central: CBCentralManager, _ error: Error?) {
        let id = peripheral.identifier.uuidString
        guard central === self.central, found[id] != nil else { return }
        refresh(peripheral)
        characteristics[id] = nil
        // BTCentral passes the error's description, empty without one.
        let reason = error.map { String(($0 as NSError).description.prefix(256)) } ?? ""
        events?(.disconnected(id, error: reason))
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, found[peripheral.identifier.uuidString]?.peripheral === peripheral else { return }
        for service in peripheral.services ?? [] { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let id = peripheral.identifier.uuidString
        guard error == nil, found[id]?.peripheral === peripheral else { return }
        for characteristic in service.characteristics ?? [] {
            characteristics[id, default: [:]][characteristic.uuid.uuidString] = characteristic
            if scheduled[id]?.remove(characteristic.uuid.uuidString) != nil { observe(characteristic, on: peripheral) }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        // A failed read reaches no Receive (it carries no characteristic), as in Origami.
        let id = peripheral.identifier.uuidString
        guard error == nil, found[id]?.peripheral === peripheral else { return }
        let data = characteristic.value ?? Data()
        guard data.count <= OrigamiBluetooth.largestMessage else { return }
        events?(.value(device: id, characteristic: characteristic.uuid.uuidString, data))
    }
}
