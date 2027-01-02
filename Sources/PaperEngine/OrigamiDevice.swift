import Foundation
import PaperModel

/// DeviceTimePatch in time_patch.cpp (Apache License 2.0, see LICENSE-Origami).
/// The formatter reads UTC, so Seconds already includes the offset at this instant.
package struct OrigamiDeviceTime {
    let seconds: Double
    let milliseconds: Double

    package init(_ date: Date, in zone: TimeZone) {
        let epoch = date.timeIntervalSince1970
        seconds = epoch.rounded(.towardZero) + Double(zone.secondsFromGMT(for: date))
        milliseconds = (epoch * 1000).rounded(.towardZero).truncatingRemainder(dividingBy: 1000) / 1000
    }
}

extension OrigamiDeviceProfile {
    /// DeviceInfoPatch.cpp reports physical rotation relative to the profile.
    /// The interface can stay locked while the phone turns.
    func read(into row: inout [Value], size: Size2, rotation: String?, device: [String: Value]) {
        let degrees: Double
        switch rotation {
        case "Portrait": degrees = 0
        case "Landscape Right": degrees = 90
        case "Upside Down": degrees = 180
        case "Landscape Left": degrees = 270
        default:
            switch device["device.orientation"]?.numberValue {
            case let current? where current == 0 || current == 90 || current == 180 || current == 270:
                degrees = current
            default: degrees = defaultDegrees
            }
        }
        row[0] = .size(size)
        row[2] = .number((degrees - defaultDegrees + 360).truncatingRemainder(dividingBy: 360))
        #if os(iOS)
        // DVRendererViewController supplies the phone’s own name and scale,
        // with no mouse or measured screen corner radius.
        row[1] = device["device.scale"] ?? .number(scale)
        row[3] = .bool(false)
        row[4] = device["device.name"] ?? .text("")
        row[7] = .number(0)
        #else
        row[1] = .number(scale)
        row[3] = .bool(mouse)
        row[4] = .text(name == Self.unknown.name ? "" : name)
        row[7] = .number(radius)
        #endif
        row[5] = .number(device["device.dark"]?.boolValue == true ? 1 : 0)
        // DEDeviceInfo supplies top, left, bottom, right, not Padding's edge order.
        row[6] = device["device.safeArea"].map(OrigamiVec4.read) ?? (size.width > size.height ? landscape : portrait)
    }
}

package enum OrigamiMotionSource: Hashable, Sendable {
    case device, headphones

    package var accelerationKey: String {
        self == .device ? "device.acceleration" : "headphones.acceleration"
    }

    package var rotationRateKey: String {
        self == .device ? "device.rotationRate" : "headphones.rotationRate"
    }

    static let zero = Value.array([.number(0), .number(0), .number(0)])
    static let unavailable: [Value] = [.bool(false), zero, .bool(false), zero]

    // MotionPatch.cpp: every enabled row requests its source, even before a sample arrives.
    static func read(_ inputs: [[Value]], device: [String: Value], requested: inout Set<Self>, rows: inout [[Value]]) {
        let enabled = inputs[0], hardware = inputs[1]
        let count = max(1, enabled.count, hardware.count)
        if rows.count != count { rows = Array(repeating: unavailable, count: count) }
        for index in 0..<count {
            guard !enabled.isEmpty, enabled[index % enabled.count].boolValue else {
                rows[index] = unavailable
                continue
            }
            let source: Self = hardware.isEmpty || hardware[index % hardware.count].numberValue.rounded(.towardZero) == 0
                ? .device : .headphones
            requested.insert(source)
            let acceleration = device[source.accelerationKey] ?? .array([])
            let rotation = device[source.rotationRateKey] ?? .array([])
            let hasAcceleration = acceleration.arrayValue.count == 3
            let hasRotation = rotation.arrayValue.count == 3
            rows[index][0] = .bool(hasAcceleration)
            rows[index][1] = hasAcceleration ? acceleration : zero
            rows[index][2] = .bool(hasRotation)
            rows[index][3] = hasRotation ? rotation : zero
        }
    }
}

package struct OrigamiBrowserChrome: Equatable, Sendable {
    package let url: String
    package let enableBack: Bool
    package let enableForward: Bool

    // browser_chrome.cpp: the last row of the last evaluated instance wins, even when hidden.
    init?(_ inputs: [[Value]]) {
        let last = inputs.reduce(1) { max($0, $1.count) } - 1
        func value(_ port: Int) -> Value? {
            let loop = inputs[port]
            return loop.isEmpty ? nil : loop[last % loop.count]
        }
        guard value(0)?.boolValue == true else { return nil }
        url = value(1)?.textValue ?? ""
        enableBack = value(2)?.boolValue ?? false
        enableForward = value(3)?.boolValue ?? false
    }
}

extension StandardPatches {
    static let origamiDevice: [PatchDefinition] = [
        PatchDefinition(kind: "origamiMotion", name: "Origami Device Motion", category: .device,
            summary: "Reads acceleration and rotation rate from the phone or connected headphones.",
            inputs: [PortSpec("enabled", "Enable", .bool, .bool(true)), PortSpec("hardware", "Hardware", .number)],
            outputs: [
                PortSpec("hasAcceleration", "Has Acceleration", .bool),
                PortSpec("acceleration", "Acceleration", .array, OrigamiMotionSource.zero),
                PortSpec("hasRotationRate", "Has Rotation Rate", .bool),
                PortSpec("rotationRate", "Rotation Rate", .array, OrigamiMotionSource.zero),
            ]),
        PatchDefinition(kind: "origamiBrowserChrome", name: "Browser Chrome", category: .device,
            summary: "Shows an address and navigation controls in the Mac Viewer without loading a page.",
            inputs: [
                PortSpec("enabled", "Enable", .bool, .bool(true)), PortSpec("url", "URL", .text, .text("facebook.com")),
                PortSpec("enableBack", "Enable Back", .bool), PortSpec("enableForward", "Enable Forward", .bool),
            ]),
        PatchDefinition(kind: "origamiBrowserButtons", name: "Browser Buttons", category: .device,
            summary: "Pulses when you press Back or Forward in the Viewer’s browser bar.",
            outputs: [PortSpec("back", "Back", .pulse), PortSpec("forward", "Forward", .pulse)])
            .device(nil, outputs: ["browser.back", "browser.forward"]),
        PatchDefinition(kind: "origamiTrackpad", name: "Trackpad", category: .device,
            summary: "Reports the fingers touching the Mac’s trackpad as one JSON array.",
            outputs: [PortSpec("touches", "Touches", .json, .array([]))]).device(nil, outputs: ["trackpad.touches"]),
        PatchDefinition(kind: "origamiDeviceInfo", name: "Origami Device Info", category: .device,
            summary: "Reads the preview device’s screen, insets, appearance and rotation.",
            inputs: [
                PortSpec("profile", "Device Profile", .text, .text(OrigamiDeviceProfile.name(for: "iPhone6")),
                         options: [OrigamiDeviceProfile.unknown.name] + OrigamiDeviceProfile.byName.keys.sorted()),
                PortSpec("rotation", "Physical Orientation", .text, .text("Automatic"),
                         options: ["Automatic", "Portrait", "Landscape Right", "Upside Down", "Landscape Left"]),
            ],
            outputs: [
                PortSpec("size", "Screen Size", .size), PortSpec("scale", "Screen Scale", .number),
                PortSpec("orientation", "Orientation", .number), PortSpec("mouse", "Uses a Mouse", .bool),
                PortSpec("name", "Device", .text), PortSpec("appearance", "Appearance", .number),
                PortSpec("safeArea", "Safe Area", .array), PortSpec("radius", "Radius", .number),
            ]).device(.appearance, outputs: []),
        PatchDefinition(kind: "origamiDeviceTime", name: "Device Time", category: .device,
            summary: "Reads the local clock every frame while enabled.",
            inputs: [PortSpec("enabled", "Enable", .bool, .bool(true))],
            outputs: [PortSpec("seconds", "Seconds", .number), PortSpec("milliseconds", "Milliseconds", .number)]),
        PatchDefinition(kind: "origamiDeviceIdentifier", name: "Device Identifier", category: .device,
            summary: "Reports the model code of the preview device, or empty text if unavailable.",
            outputs: [PortSpec("identifier", "Identifier", .text)]).device(nil, outputs: ["device.identifier"]),
        PatchDefinition(kind: OrigamiDeviceButtons.kind, name: "Device Buttons", category: .device,
            summary: "Pulses Back when the device’s back button is pressed, or Escape on a keyboard.",
            outputs: [PortSpec("back", "Back", .pulse)]).device(nil, outputs: [OrigamiDeviceButtons.backEvent]),
        origamiInterfaceOrientation,
    ]

    static func previewIdentifier(for document: PaperModel.Document) -> String {
        #if os(macOS)
        // Match ViewerMode, not the rendered bounds. CoreSimulator’s iPhone 18 Pro
        // device type lists this modelIdentifier (xcrun simctl list devicetypes -j).
        if !document.resizable, DeviceTemplate.matching(document.screen.value(.size).sizeValue) == .iPhone18Pro {
            return "iPhone19,2"
        }
        #endif
        return ""
    }
}
