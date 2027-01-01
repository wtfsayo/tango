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

extension StandardPatches {
    static let origamiDevice: [PatchDefinition] = [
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
