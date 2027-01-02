import Foundation
import PaperModel

/// A read-only subscription requested by one enabled hardware patch.
public enum HardwareRequest: Sendable, Equatable {
    case advertisement(service: String)
    case characteristic(peripheral: UUID, service: String, characteristic: String)
    case controller(index: Int)

    public static func key(_ node: NodeID, _ port: String) -> String {
        "hardware.\(node.uuidString).\(port)"
    }

    static func isHardware(kind: String) -> Bool {
        kind == "bluetoothAdvertisement" || kind == "bluetoothCharacteristic" || kind == "gameController"
    }

    /// Only explicit opt-in with complete identifiers can start a subscription.
    static func make(kind: String, inputs: [[Value]]) -> HardwareRequest? {
        func value(_ i: Int) -> Value { i < inputs.count ? (inputs[i].first ?? .text("")) : .text("") }
        guard isHardware(kind: kind), value(0).boolValue else { return nil }
        switch kind {
        case "bluetoothAdvertisement":
            guard let service = bluetoothUUID(value(1).textValue) else { return nil }
            return .advertisement(service: service)
        case "bluetoothCharacteristic":
            guard value(1).textValue.utf8.count <= 64,
                  let peripheral = UUID(uuidString: value(1).textValue.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let service = bluetoothUUID(value(2).textValue),
                  let characteristic = bluetoothUUID(value(3).textValue) else { return nil }
            return .characteristic(peripheral: peripheral, service: service, characteristic: characteristic)
        case "gameController":
            let n = value(1).numberValue
            guard n.isFinite, n >= 0, n < 4 else { return nil }
            return .controller(index: Int(n))
        default: return nil
        }
    }

    private static func bluetoothUUID(_ text: String) -> String? {
        guard text.utf8.count <= 64 else { return nil }
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if s.count == 4 || s.count == 8 {
            return s.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) } ? s : nil
        }
        return UUID(uuidString: s)?.uuidString
    }
}

package enum HardwarePatches {
    package static let emptyTouchpad: Value = .object(["pressed": .bool(false), "touches": .array([])])
    private static let controllerOutputs = [
        PortSpec("connected", "Connected", .bool), PortSpec("name", "Name", .text),
        PortSpec("leftX", "Left Stick X", .number), PortSpec("leftY", "Left Stick Y", .number),
        PortSpec("rightX", "Right Stick X", .number), PortSpec("rightY", "Right Stick Y", .number),
        PortSpec("dpadX", "D-Pad X", .number), PortSpec("dpadY", "D-Pad Y", .number),
        PortSpec("a", "A", .bool), PortSpec("b", "B", .bool), PortSpec("x", "X", .bool),
        PortSpec("y", "Y", .bool), PortSpec("leftTrigger", "Left Trigger", .number),
        PortSpec("rightTrigger", "Right Trigger", .number),
        PortSpec("leftShoulder", "L1", .bool), PortSpec("rightShoulder", "R1", .bool),
        PortSpec("leftStickButton", "L3", .bool), PortSpec("rightStickButton", "R3", .bool),
        PortSpec("home", "Home", .bool), PortSpec("menu", "Menu", .bool), PortSpec("options", "Options", .pulse),
        SpatialPatches.vector("acceleration", "Acceleration"), SpatialPatches.vector("rotationRate", "Rotation Rate"),
        PortSpec("touchpad", "Touchpad", .json, emptyTouchpad),
    ]

    static let all: [PatchDefinition] = [
        PatchDefinition(kind: "bluetoothAdvertisement", name: "Bluetooth Advertisement", category: .device,
            summary: "Reads nearby Bluetooth LE advertisements for a selected service UUID while enabled.",
            inputs: [PortSpec("enabled", "Enable", .bool), PortSpec("service", "Service UUID", .text)],
            outputs: [PortSpec("available", "Available", .bool), PortSpec("peripheral", "Peripheral ID", .text),
                      PortSpec("name", "Name", .text), PortSpec("rssi", "Signal Strength", .number),
                      PortSpec("data", "Manufacturer Data (Hex)", .text)]
        ).device(.bluetooth, outputs: ["available", "peripheral", "name", "rssi", "data"]),
        PatchDefinition(kind: "bluetoothCharacteristic", name: "Bluetooth Characteristic", category: .device,
            summary: "Reads and subscribes to one Bluetooth LE characteristic on a selected peripheral.",
            inputs: [PortSpec("enabled", "Enable", .bool), PortSpec("peripheral", "Peripheral ID", .text),
                     PortSpec("service", "Service UUID", .text), PortSpec("characteristic", "Characteristic UUID", .text)],
            outputs: [PortSpec("connected", "Connected", .bool), PortSpec("value", "Value (Hex)", .text),
                      PortSpec("error", "Error", .text)]
        ).device(.bluetooth, outputs: ["connected", "value", "error"]),
        PatchDefinition(kind: "gameController", name: "Game Controller", category: .device,
            summary: "Reads a game controller’s buttons, sticks, directional pad, motion and touchpad.",
            inputs: [PortSpec("enabled", "Enable", .bool), PortSpec("index", "Controller Index", .number)],
            outputs: controllerOutputs
        ).device(.gameController, outputs: controllerOutputs.map(\.id)),
    ]
}
