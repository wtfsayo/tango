import Foundation
import PaperEngine
import PaperModel

/// Spec 7.7 and 7.9: one complete Game Controller reading, in patch output coordinates.
@MainActor struct ReplayController {
    private static let outputs = PatchRegistry.standard.ports(for: PatchNode(kind: "gameController")).outputs
    private static let buttons = ["a", "b", "x", "y", "leftShoulder", "rightShoulder", "leftStickButton",
                                  "rightStickButton", "home", "menu"]
    private static let axes = ["leftX", "leftY", "rightX", "rightY", "dpadX", "dpadY"]
    private static let triggers = ["leftTrigger", "rightTrigger"]
    private static let vectors = ["acceleration", "rotationRate"]

    static let schema: [String: Any] = {
        let guide = PatchGuide.hardwareGuides["gameController"]
        let axis: [String: Any] = ["type": "number", "minimum": -1, "maximum": 1]
        let point: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["x", "y"],
                                    "properties": ["x": axis, "y": axis]]
        let touch: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["point"],
                                    "properties": ["point": point]]
        let touchpad: [String: Any] = ["type": "object", "additionalProperties": false, "properties": [
            "pressed": ["type": "boolean", "default": false, "description": "Touchpad button state, independent of finger contact."],
            "touches": ["type": "array", "maxItems": 2, "items": touch, "description": "Active fingers in patch coordinates, Y down."],
        ] as [String: Any]]
        var properties: [String: [String: Any]] = [
            "index": ["type": "integer", "minimum": 0, "maximum": 3, "default": 0, "description": "Zero-based controller index."],
            "connected": ["type": "boolean", "default": true, "description": "Set to false to reset all outputs for this controller."],
            "name": ["type": "string", "maxLength": 128], "touchpad": touchpad,
            "options": ["type": "boolean", "description": "True fires Options for this frame only."],
        ]
        for key in buttons { properties[key] = ["type": "boolean"] }
        for key in axes { properties[key] = axis }
        for key in triggers { properties[key] = ["type": "number", "minimum": 0, "maximum": 1] }
        for key in vectors {
            properties[key] = ["type": "array", "minItems": 3, "maxItems": 3, "items": ["type": "number"]]
        }
        for (key, description) in guide?.outputs ?? [:] where properties[key]?["description"] == nil {
            properties[key]?["description"] = description
        }
        return ["type": "object", "additionalProperties": false, "properties": properties,
                "description": "Replace one simulated Game Controller snapshot. Omitted controls return to rest. Readings persist until replaced or disconnected."]
    }()

    let index: Int
    private let values: [String: Value]
    private var options: Bool

    private static func number(_ raw: Any, _ key: String, in range: ClosedRange<Double>? = nil) throws -> Double {
        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {
            throw AssistantToolbox.Problem("controller.\(key) needs a finite number.")
        }
        if let range, !range.contains(n.doubleValue) {
            throw AssistantToolbox.Problem("controller.\(key) must be between \(range.lowerBound) and \(range.upperBound).")
        }
        return n.doubleValue
    }

    private static func flag(_ raw: Any, _ key: String) throws -> Bool {
        guard let n = raw as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
            throw AssistantToolbox.Problem("controller.\(key) needs true or false.")
        }
        return n.boolValue
    }

    private static func touchpad(_ raw: Any) throws -> Value {
        guard let pad = raw as? [String: Any], pad.keys.allSatisfy({ $0 == "pressed" || $0 == "touches" }),
              let touches = (pad["touches"] ?? []) as? [[String: Any]], touches.count <= 2 else {
            throw AssistantToolbox.Problem("controller.touchpad accepts pressed and an array of up to 2 touches.")
        }
        let pressed = try flag(pad["pressed"] ?? false, "touchpad.pressed")
        let fingers: [Value] = try touches.map { touch in
            guard touch.count == 1, let point = touch["point"] as? [String: Any], point.count == 2,
                  let x = point["x"], let y = point["y"] else {
                throw AssistantToolbox.Problem("Each controller touch needs only a point with x and y coordinates.")
            }
            return .object(["point": .object([
                "x": .number(try number(x, "touchpad.touches.point.x", in: -1...1)),
                "y": .number(try number(y, "touchpad.touches.point.y", in: -1...1)),
            ])])
        }
        return .object(["pressed": .bool(pressed), "touches": .array(fingers)])
    }

    init(_ payload: [String: Any]) throws {
        let slot = try Self.number(payload["index"] ?? 0, "index", in: 0...3)
        guard let index = Int(exactly: slot) else {
            throw AssistantToolbox.Problem("controller.index needs a whole number from 0 to 3.")
        }
        self.index = index
        let connected = try Self.flag(payload["connected"] ?? true, "connected")
        let pressed = try Self.flag(payload["options"] ?? false, "options")
        options = connected && pressed
        var reading: [String: Value] = ["connected": .bool(connected)]
        for (key, raw) in payload {
            switch key {
            case "index", "connected", "options": continue
            case "name":
                guard let name = raw as? String, name.unicodeScalars.count <= 128 else {
                    throw AssistantToolbox.Problem("controller.name needs a string of up to 128 characters.")
                }
                reading[key] = .text(name)
            case "touchpad": reading[key] = try Self.touchpad(raw)
            case _ where Self.buttons.contains(key): reading[key] = .bool(try Self.flag(raw, key))
            case _ where Self.axes.contains(key): reading[key] = .number(try Self.number(raw, key, in: -1...1))
            case _ where Self.triggers.contains(key): reading[key] = .number(try Self.number(raw, key, in: 0...1))
            case _ where Self.vectors.contains(key):
                guard let xyz = raw as? [Any], xyz.count == 3 else {
                    throw AssistantToolbox.Problem("controller.\(key) needs an array of 3 numbers: [x, y, z].")
                }
                reading[key] = .array(try xyz.map { .number(try Self.number($0, key)) })
            default: throw AssistantToolbox.Problem("Unknown controller field: \(key).")
            }
        }
        values = connected ? reading : [:]
    }

    private static func publish(_ snapshot: ReplayController?, node: NodeID, runtime: Runtime) {
        for port in outputs where port.type != .pulse {
            runtime.setDevice(HardwareRequest.key(node, port.id), snapshot?.values[port.id] ?? port.defaultValue)
        }
        if snapshot?.options == true { runtime.deviceEvent(HardwareRequest.key(node, "options")) }
    }

    func apply(to runtime: Runtime) {
        for (node, request) in runtime.hardwareRequests where request == .controller(index: index) {
            Self.publish(self, node: node, runtime: runtime)
        }
    }

    /// One per replay runtime. The engine keys device values by node, not controller index.
    /// On a subscription change the engine emits defaults, then reads this refreshed channel next tick.
    @MainActor struct Channels {
        private var snapshots: [Int: ReplayController] = [:]
        private var pending: Set<Int> = []
        private var previous: [NodeID: HardwareRequest] = [:]

        mutating func set(_ controller: ReplayController) {
            snapshots[controller.index] = controller
            pending.insert(controller.index)
        }

        mutating func apply(to runtime: Runtime) {
            guard !snapshots.isEmpty else { return }
            for index in pending {
                snapshots[index]?.apply(to: runtime)
                snapshots[index]?.options = false
            }
            for (node, request) in runtime.hardwareRequests where previous[node] != request {
                guard case let .controller(index) = request, !pending.contains(index) else { continue }
                ReplayController.publish(snapshots[index], node: node, runtime: runtime)
            }
            previous = runtime.hardwareRequests
            pending.removeAll(keepingCapacity: true)
        }
    }
}
