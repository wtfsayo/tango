@preconcurrency import CoreBluetooth
@preconcurrency import GameController
import Foundation
import PaperEngine
import PaperModel

/// Read-only hardware subscriptions shared by the Mac Viewer and the device player.
public final class PrototypeHardware: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    public var report: ((String, Value) -> Void)?
    /// The visible player must ask the person before starting hardware subscriptions.
    public var requestAuthorization: ((@escaping (Bool) -> Void) -> Void)?
    private var authorization: Bool?
    private var asking = false
    private var generation = 0
    public var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            if isActive {
                apply()
            } else {
                generation += 1
                asking = false
                authorization = nil
                tearDown()
                origamiBluetooth.deactivate()
            }
        }
    }
    /// Imported Origami Bluetooth patches' channels. They run under the same answer and
    /// visibility as the rest; their writes ask again, for each device and characteristic.
    public let origamiBluetooth = OrigamiBluetoothHost()
    private var bluetooth = OrigamiBluetoothSync()
    private var requested: [NodeID: HardwareRequest] = [:]
    private var running: [NodeID: HardwareRequest] = [:]
    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var observers: [NSObjectProtocol] = []
    private var controllers: [Int: GCController] = [:]
    private var activatedSensors: [GCMotion] = []
    private static let controllerOutputs = PatchRegistry.standard.ports(for: PatchNode(kind: "gameController")).outputs
    private var last: [String: Value] = [:]
    // A subscription refresh can clear the published values without releasing the physical button.
    private var heldOptions: [NodeID: ObjectIdentifier] = [:]
    private static let limit = 16

    public func sync(_ requests: [NodeID: HardwareRequest]) {
        guard requests != requested else { return }
        // Stable selection also bounds Core Bluetooth's scan filters and connections.
        let ids = requests.keys.sorted { $0.uuidString < $1.uuidString }.prefix(Self.limit)
        let bounded = Dictionary(uniqueKeysWithValues: ids.compactMap { id in requests[id].map { (id, $0) } })
        guard bounded != requested else { return }
        requested = bounded
        if bounded.isEmpty && bluetooth.isIdle { forgetAuthorization() }
        if isActive { apply() }
    }

    /// What the runtime's Origami Bluetooth patches asked for in the frame just run
    /// (`Runtime.takeOrigamiBluetooth`). With `allowsWrites` off (a replay, an automated
    /// run), writes are refused and nothing else changes.
    public func syncOrigamiBluetooth(_ sync: OrigamiBluetoothSync, allowsWrites: Bool = true) {
        bluetooth = sync
        origamiBluetooth.allowsWrites = allowsWrites
        if sync.isIdle && requested.isEmpty && (authorization != nil || asking) { forgetAuthorization() }
        if isActive { apply() }
        bluetooth.commands = []
    }

    /// Nothing asks for hardware any more: the next request asks the person again.
    private func forgetAuthorization() {
        generation += 1
        asking = false
        authorization = nil
        origamiBluetooth.deactivate()
    }

    public func stop() {
        isActive = false
        requested.removeAll()
        bluetooth = OrigamiBluetoothSync()
    }

    func updateOptions(_ id: NodeID, controller: ObjectIdentifier, pressed: Bool) {
        guard pressed else {
            heldOptions[id] = nil
            return
        }
        guard heldOptions[id] != controller else { return }
        heldOptions[id] = controller
        report?(HardwareRequest.key(id, "options"), .pulse(true))
    }

    func publish(_ id: NodeID, _ port: String, _ value: Value) {
        let key = HardwareRequest.key(id, port)
        guard last[key] != value else { return }
        last[key] = value
        report?(key, value)
    }

    func clear(_ id: NodeID, _ request: HardwareRequest, keeping next: HardwareRequest? = nil) {
        switch request {
        case .advertisement:
            publish(id, "available", .bool(false)); publish(id, "peripheral", .text(""))
            publish(id, "name", .text("")); publish(id, "rssi", .number(0)); publish(id, "data", .text(""))
        case .characteristic:
            publish(id, "connected", .bool(false)); publish(id, "value", .text("")); publish(id, "error", .text(""))
        case .controller:
            if next != request { heldOptions[id] = nil }
            for port in Self.controllerOutputs { publish(id, port.id, port.defaultValue) }
        }
    }

    private func apply() {
        guard isActive else { return }
        let wanted = !requested.isEmpty || !bluetooth.isIdle
        if wanted, authorization == nil {
            // Nothing runs, and no command is kept, until the person answers.
            origamiBluetooth.run(bluetooth, allowed: nil)
            bluetooth.commands = []
            guard !asking, let requestAuthorization else { return }
            asking = true
            let token = generation
            requestAuthorization { [weak self] allowed in
                guard let self, self.isActive, self.generation == token else { return }
                self.asking = false
                self.authorization = allowed
                self.apply()
            }
            return
        }
        origamiBluetooth.run(bluetooth, allowed: wanted ? authorization : true)
        bluetooth.commands = []
        guard running != requested else { return }
        guard requested.isEmpty || authorization == true else { tearDown(); return }
        tearDown(keeping: requested)
        running = requested
        guard !running.isEmpty else { return }
        if running.values.contains(where: { if case .controller = $0 { true } else { false } }) {
            let center = NotificationCenter.default
            for name in [Notification.Name.GCControllerDidConnect, Notification.Name.GCControllerDidDisconnect] {
                observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refreshControllers() }
                })
            }
            refreshControllers()
        }
        if running.values.contains(where: { if case .controller = $0 { false } else { true } }) {
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    private func tearDown(keeping next: [NodeID: HardwareRequest] = [:]) {
        for (id, request) in running { clear(id, request, keeping: next[id]) }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        stopControllers()
        central?.stopScan()
        for peripheral in peripherals.values {
            peripheral.delegate = nil
            central?.cancelPeripheralConnection(peripheral)
        }
        peripherals.removeAll()
        central?.delegate = nil
        central = nil
        running.removeAll()
        last.removeAll()
    }

    private func stopControllers() {
        for controller in controllers.values {
            controller.extendedGamepad?.valueChangedHandler = nil
            controller.motion?.valueChangedHandler = nil
        }
        for motion in activatedSensors { motion.sensorsActive = false }
        activatedSensors.removeAll()
        controllers.removeAll()
    }

    private func refreshControllers() {
        stopControllers()
        for (index, controller) in GCController.controllers().prefix(4).enumerated() {
            guard running.values.contains(.controller(index: index)) else { continue }
            controllers[index] = controller
            controller.handlerQueue = .main
            controller.extendedGamepad?.valueChangedHandler = { [weak self] _, _ in
                MainActor.assumeIsolated { self?.publishControllers(changed: index) }
            }
            if let motion = controller.motion {
                motion.valueChangedHandler = { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let current = self.controllers[index]?.motion else { return }
                        self.publishMotion(current, index: index)
                    }
                }
                if motion.sensorsRequireManualActivation && !motion.sensorsActive {
                    motion.sensorsActive = true
                    activatedSensors.append(motion)
                }
            }
            publishMotion(controller.motion, index: index)
        }
        publishControllers()
    }

    private func publishMotion(_ motion: GCMotion?, index: Int) {
        func vector(_ x: Double, _ y: Double, _ z: Double) -> Value {
            .array([.number(x.clampedFinite), .number(y.clampedFinite), .number(z.clampedFinite)])
        }
        let acceleration: Value
        if let motion {
            let a = motion.hasGravityAndUserAcceleration ? motion.userAcceleration : motion.acceleration
            acceleration = vector(a.x, a.y, a.z)
        } else {
            acceleration = vector(0, 0, 0)
        }
        let rotation: Value
        if let motion, motion.hasRotationRate {
            let r = motion.rotationRate
            rotation = vector(r.x, r.y, r.z)
        } else {
            rotation = vector(0, 0, 0)
        }
        for (id, request) in running where request == .controller(index: index) {
            publish(id, "acceleration", acceleration)
            publish(id, "rotationRate", rotation)
        }
    }

    nonisolated static func touchpadValue(pressed: Bool, primary: (Float, Float), secondary: (Float, Float)) -> Value {
        var touches: [Value] = []
        func append(_ slot: (Float, Float)) {
            let (x, y) = slot
            // Origami treats the exact center as a released slot and flips only touchpad Y.
            guard x.isFinite, y.isFinite, x != 0 || y != 0 else { return }
            touches.append(.object(["point": .object(["x": .number(Double(x)), "y": .number(-Double(y))])]))
        }
        append(primary)
        append(secondary)
        if !pressed && touches.isEmpty { return HardwarePatches.emptyTouchpad }
        return .object(["pressed": .bool(pressed), "touches": .array(touches)])
    }

    private static func readTouchpad(_ pad: GCExtendedGamepad) -> Value {
        func axes(_ slot: GCControllerDirectionPad?) -> (Float, Float) {
            guard let slot else { return (0, 0) }
            return (slot.xAxis.value, slot.yAxis.value)
        }
        switch pad {
        case let sense as GCDualSenseGamepad:
            return touchpadValue(pressed: sense.touchpadButton.isPressed,
                                 primary: axes(sense.touchpadPrimary), secondary: axes(sense.touchpadSecondary))
        case let shock as GCDualShockGamepad:
            let button: GCControllerButtonInput? = shock.touchpadButton
            return touchpadValue(pressed: button?.isPressed ?? false,
                                 primary: axes(shock.touchpadPrimary), secondary: axes(shock.touchpadSecondary))
        default:
            return HardwarePatches.emptyTouchpad
        }
    }

    // A controller without an extended profile can still report motion.
    func clearGamepad(_ id: NodeID) {
        heldOptions[id] = nil
        for port in Self.controllerOutputs {
            switch port.id {
            case "connected", "name", "acceleration", "rotationRate": continue
            default: publish(id, port.id, port.defaultValue)
            }
        }
    }

    private func publishControllers(changed: Int? = nil) {
        func number(_ n: Float) -> Value { .number(n.isFinite ? Double(max(-1, min(1, n))) : 0) }
        for (id, request) in running {
            guard case let .controller(index) = request, changed == nil || changed == index else { continue }
            guard let controller = controllers[index] else {
                clear(id, request)
                continue
            }
            publish(id, "connected", .bool(true))
            publish(id, "name", .text(String((controller.vendorName ?? "Game Controller").prefix(128))))
            guard let pad = controller.extendedGamepad else {
                clearGamepad(id)
                continue
            }
            publish(id, "leftX", number(pad.leftThumbstick.xAxis.value)); publish(id, "leftY", number(pad.leftThumbstick.yAxis.value))
            publish(id, "rightX", number(pad.rightThumbstick.xAxis.value)); publish(id, "rightY", number(pad.rightThumbstick.yAxis.value))
            publish(id, "dpadX", number(pad.dpad.xAxis.value)); publish(id, "dpadY", number(pad.dpad.yAxis.value))
            publish(id, "a", .bool(pad.buttonA.isPressed)); publish(id, "b", .bool(pad.buttonB.isPressed))
            publish(id, "x", .bool(pad.buttonX.isPressed)); publish(id, "y", .bool(pad.buttonY.isPressed))
            publish(id, "leftTrigger", number(pad.leftTrigger.value)); publish(id, "rightTrigger", number(pad.rightTrigger.value))
            publish(id, "leftShoulder", .bool(pad.leftShoulder.isPressed))
            publish(id, "rightShoulder", .bool(pad.rightShoulder.isPressed))
            publish(id, "leftStickButton", .bool(pad.leftThumbstickButton?.isPressed ?? false))
            publish(id, "rightStickButton", .bool(pad.rightThumbstickButton?.isPressed ?? false))
            publish(id, "home", .bool(pad.buttonHome?.isPressed ?? false))
            publish(id, "menu", .bool(pad.buttonMenu.isPressed))
            publish(id, "touchpad", Self.readTouchpad(pad))
            updateOptions(id, controller: ObjectIdentifier(controller), pressed: pad.buttonOptions?.isPressed ?? false)
        }
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        let powered = central.state == .poweredOn
        for (id, request) in running {
            if case .advertisement = request {
                if !powered { clear(id, request) }
                publish(id, "available", .bool(powered))
            }
            if case .characteristic = request, !powered { clear(id, request) }
        }
        guard powered else { return }
        var services = Set<String>()
        var ids = Set<UUID>()
        for request in running.values {
            switch request {
            case let .advertisement(service): services.insert(service)
            case let .characteristic(peripheral, service, _): services.insert(service); ids.insert(peripheral)
            case .controller: break
            }
        }
        for peripheral in central.retrievePeripherals(withIdentifiers: Array(ids)) { connect(peripheral) }
        if !services.isEmpty {
            central.scanForPeripherals(withServices: services.sorted().map(CBUUID.init(string:)), options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        }
    }

    private func connect(_ peripheral: CBPeripheral) {
        guard peripherals[peripheral.identifier] == nil else { return }
        peripherals[peripheral.identifier] = peripheral
        peripheral.delegate = self
        central?.connect(peripheral)
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central else { return }
        let advertised = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []) +
            (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? []) +
            Array((advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] ?? [:]).keys)
        for (id, request) in running {
            switch request {
            case let .advertisement(service) where advertised.contains(CBUUID(string: service)):
                publish(id, "peripheral", .text(peripheral.identifier.uuidString))
                publish(id, "name", .text(String(((advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "").prefix(128))))
                let signal = RSSI.doubleValue
                publish(id, "rssi", .number(signal.isFinite ? signal : 0))
                publish(id, "data", .text(Self.hex(advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data)))
            case let .characteristic(target, _, _) where target == peripheral.identifier: connect(peripheral)
            default: break
            }
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central, peripherals[peripheral.identifier] === peripheral else { return }
        let services = Set(running.values.compactMap { request -> String? in
            if case let .characteristic(id, service, _) = request, id == peripheral.identifier { return service }
            return nil
        })
        peripheral.discoverServices(services.sorted().map(CBUUID.init(string:)))
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard central === self.central else { return }
        failed(peripheral, error: error)
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard central === self.central else { return }
        failed(peripheral, error: error)
    }

    private func failed(_ peripheral: CBPeripheral, error: Error?) {
        peripherals[peripheral.identifier] = nil
        for (id, request) in running {
            if case let .characteristic(target, _, _) = request, target == peripheral.identifier {
                publish(id, "connected", .bool(false)); publish(id, "value", .text(""))
                publish(id, "error", .text(String((error?.localizedDescription ?? "Disconnected").prefix(256))))
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripherals[peripheral.identifier] === peripheral else { return }
        if let error { failed(peripheral, error: error); return }
        for service in peripheral.services ?? [] {
            let chars = Set(running.values.compactMap { request -> String? in
                if case let .characteristic(id, name, characteristic) = request,
                   id == peripheral.identifier, CBUUID(string: name) == service.uuid { return characteristic }
                return nil
            })
            if !chars.isEmpty { peripheral.discoverCharacteristics(chars.sorted().map(CBUUID.init(string:)), for: service) }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripherals[peripheral.identifier] === peripheral else { return }
        if let error { failed(peripheral, error: error); return }
        for characteristic in service.characteristics ?? [] {
            let matches = matching(peripheral, service: service, characteristic: characteristic)
            guard !matches.isEmpty else { continue }
            let readable = characteristic.properties.contains(.read)
            let notifiable = characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate)
            for id in matches {
                publish(id, "connected", .bool(true))
                publish(id, "error", .text(readable || notifiable ? "" : "This characteristic cannot be read or observed."))
            }
            if readable { peripheral.readValue(for: characteristic) }
            if characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) {
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripherals[peripheral.identifier] === peripheral, let service = characteristic.service, let error else { return }
        for id in matching(peripheral, service: service, characteristic: characteristic) {
            publish(id, "error", .text(String(error.localizedDescription.prefix(256))))
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripherals[peripheral.identifier] === peripheral, let service = characteristic.service else { return }
        for id in matching(peripheral, service: service, characteristic: characteristic) {
            if let error { publish(id, "error", .text(String(error.localizedDescription.prefix(256)))) }
            else { publish(id, "error", .text("")); publish(id, "value", .text(Self.hex(characteristic.value))) }
        }
    }

    private func matching(_ peripheral: CBPeripheral, service: CBService, characteristic: CBCharacteristic) -> [NodeID] {
        running.compactMap { id, request in
            guard case let .characteristic(target, serviceID, characteristicID) = request,
                  target == peripheral.identifier, CBUUID(string: serviceID) == service.uuid,
                  CBUUID(string: characteristicID) == characteristic.uuid else { return nil }
            return id
        }
    }

    private static func hex(_ data: Data?) -> String {
        (data ?? Data()).prefix(512).map { String(format: "%02X", $0) }.joined()
    }
}
