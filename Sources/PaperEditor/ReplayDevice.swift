import Foundation
import PaperEngine
import PaperModel

/// A partial update to the isolated replay runtime, never a request for hardware.
@MainActor
struct ReplayDevice {
    private static let orientations = [0, 90, 180, 270]
    private static let buttons = ["None", "Left", "Right", "Middle"]
    private static let maxTouches = 16
    private static let maxID = (1 << 53) - 1
    private var readings: [String: Value] = [:]
    private var events: [String] = []

    static let schema: [String: Any] = {
        func vector(_ description: String) -> [String: Any] {
            ["type": "array", "description": description + " Send [] when unavailable.",
             "items": ["type": "number"], "maxItems": 3, "oneOf": [["maxItems": 0], ["minItems": 3]]]
        }
        let touch: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": ["id", "point", "force", "button"],
            "properties": [
                "id": ["type": "integer", "minimum": 0, "maximum": maxID, "description": "Unique finger ID, stable across frames."],
                "point": ["type": "object", "description": "Normalized coordinates with negative y, as reported by Trackpad.",
                          "additionalProperties": false, "required": ["x", "y"], "properties": [
                            "x": ["type": "number", "minimum": 0, "maximum": 1],
                            "y": ["type": "number", "minimum": -1, "maximum": 0],
                          ]],
                "force": ["type": "number", "minimum": 0, "description": "Trackpad pressure."],
                "button": ["type": "string", "enum": buttons, "description": "Held mouse button."],
            ],
        ]
        let properties: [String: Any] = [
            "source": ["type": "string", "enum": ["device", "headphones"], "default": "device",
                       "description": "Motion source for this update only."],
            "acceleration": vector("X, Y and Z acceleration in g."),
            "rotationRate": vector("X, Y and Z rotation rates in radians per second."),
            "orientation": ["type": "integer", "enum": orientations, "description": "Physical device rotation in degrees."],
            "browserBack": ["type": "boolean", "description": "True pulses Browser Buttons Back for this frame."],
            "browserForward": ["type": "boolean", "description": "True pulses Browser Buttons Forward for this frame."],
            "deviceBack": ["type": "boolean", "description": "True pulses Device Buttons Back for this frame."],
            "trackpad.touches": ["type": "array", "items": touch, "maxItems": maxTouches,
                                 "description": "All fingers still down. Send [] to release them all."],
        ]
        return ["type": "object", "description": "Update only the supplied device inputs in this simulation.",
                "properties": properties, "additionalProperties": false, "minProperties": 1,
                "not": ["required": ["source"], "maxProperties": 1]]
    }()

    init(_ payload: [String: Any]) throws {
        let source: OrigamiMotionSource
        switch (payload["source"] ?? "device") as? String {
        case "device": source = .device
        case "headphones": source = .headphones
        default: throw AssistantToolbox.Problem("Use device or headphones for source.")
        }
        guard !payload.isEmpty, payload.count > 1 || payload["source"] == nil else {
            throw AssistantToolbox.Problem("Supply at least one device reading or button.")
        }
        for (field, raw) in payload {
            switch field {
            case "source": continue
            case "acceleration", "rotationRate":
                guard let components = raw as? [Any], components.isEmpty || components.count == 3 else {
                    throw AssistantToolbox.Problem("Use [x, y, z] or [] for \(field).")
                }
                let key = field == "acceleration" ? source.accelerationKey : source.rotationRateKey
                readings[key] = .array(try components.map { .number(try Self.number($0, field)) })
            case "orientation":
                let degrees = try Self.number(raw, field)
                guard Self.orientations.contains(where: { Double($0) == degrees }) else {
                    throw AssistantToolbox.Problem("Use 0, 90, 180 or 270 degrees for orientation.")
                }
                readings["device.orientation"] = .number(degrees)
            case "browserBack", "browserForward", "deviceBack":
                guard let flag = raw as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
                    throw AssistantToolbox.Problem("Use true or false for \(field).")
                }
                if flag.boolValue {
                    let event = switch field {
                    case "browserBack": "browser.back"
                    case "browserForward": "browser.forward"
                    default: OrigamiDeviceButtons.backEvent
                    }
                    events.append(event)
                }
            case "trackpad.touches": readings[field] = try Self.touches(raw)
            default: throw AssistantToolbox.Problem("Unknown device field: \(field).")
            }
        }
    }

    func apply(to runtime: Runtime) {
        for (key, value) in readings { runtime.setDevice(key, value) }
        for event in events { runtime.deviceEvent(event) }
    }

    private static func number(_ raw: Any?, _ field: String) throws -> Double {
        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {
            throw AssistantToolbox.Problem("Use a finite number for \(field).")
        }
        return n.doubleValue
    }

    private static func touches(_ raw: Any) throws -> Value {
        guard let contacts = raw as? [[String: Any]], contacts.count <= maxTouches else {
            throw AssistantToolbox.Problem("Use an array of up to \(maxTouches) contacts for trackpad.touches.")
        }
        var fingers: [Double: Value] = [:]
        for contact in contacts {
            guard contact.count == 4, let point = contact["point"] as? [String: Any], point.count == 2,
                  let button = contact["button"] as? String, buttons.contains(button) else {
                throw AssistantToolbox.Problem("Each contact needs id, point {x, y}, force and button (None, Left, Right or Middle).")
            }
            let id = try number(contact["id"], "contact id")
            guard (0...Double(maxID)).contains(id), id.rounded() == id, fingers[id] == nil else {
                throw AssistantToolbox.Problem("Use unique whole contact IDs from 0 to \(maxID).")
            }
            let x = try number(point["x"], "point.x"), y = try number(point["y"], "point.y")
            let force = try number(contact["force"], "force")
            guard (0...1).contains(x), (-1...0).contains(y), force >= 0 else {
                throw AssistantToolbox.Problem("Use x from 0 to 1, y from −1 to 0 and a nonnegative force.")
            }
            fingers[id] = .object(["id": .number(id), "point": .object(["x": .number(x), "y": .number(y)]),
                                   "force": .number(force), "button": .text(button)])
        }
        // Match TrackpadFinger.snapshot's descending identity order, independent of JSON order.
        return .array(fingers.sorted { $0.key > $1.key }.map(\.value))
    }
}
