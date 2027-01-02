import PaperModel

/// Origami's Interface Orientation: DeviceOrientationPatch.cpp, device_orientation.cpp, and how
/// its viewers apply it, DEViewerController.mm (Mac) and DVRendererViewController.mm (iPhone)
/// (Apache License 2.0, see LICENSE-Origami). The cases are InterfaceOrientation's, in its order,
/// which Start In's options and the input tags 102–105 follow.
package enum OrigamiInterfaceOrientation: Int, CaseIterable, Sendable {
    case portrait, landscapeRight, landscapeLeft, upsideDown

    package static let kind = "origamiInterfaceOrientation"
    /// interfaceOrientationNames().
    package static let names = ["Portrait", "Landscape Right", "Landscape Left", "Upside Down"]

    package var isLandscape: Bool { self == .landscapeRight || self == .landscapeLeft }

    /// interfaceOrientationForDeviceOrientation, from the `device.orientation` reading in
    /// DeviceInfoPatch's degrees. The landscapes are opposite: a device turned to landscape
    /// right (90) shows the interface in landscape left.
    package init?(deviceDegrees: Double) {
        switch deviceDegrees {
        case 0: self = .portrait
        case 90: self = .landscapeLeft
        case 180: self = .upsideDown
        case 270: self = .landscapeRight
        default: return nil
        }
    }

    /// The screen in this orientation. DEDeviceInfo swaps the device's size for a landscape
    /// interface; the document's size keeps its own shape, so a portrait interface shows it
    /// taller than wide and a landscape one wider than tall. A square one never turns.
    package func screenSize(_ stored: Size2) -> Size2 {
        let turned = isLandscape ? stored.height > stored.width : stored.width > stored.height
        return turned ? Size2(width: stored.height, height: stored.width) : stored
    }

    /// `_nextSupportedInterfaceOrientation` turning clockwise from portrait.
    private static let clockwiseFromPortrait: [OrigamiInterfaceOrientation] = [.landscapeLeft, .upsideDown, .landscapeRight]

    /// What the patch asks for in one frame.
    package struct Settings: Equatable, Sendable {
        /// Start In as InterfaceOrientation's raw value. -1 is InterfaceOrientationInvalid.
        package var start: Int
        package var allowed: Set<OrigamiInterfaceOrientation>

        package init(start: Int, allowed: Set<OrigamiInterfaceOrientation>) {
            self.start = start
            self.allowed = allowed
        }

        /// DeviceOrientationPatch::evaluate reads the last loop row. RendererPatchInfo keeps the
        /// first patch whose Start In is valid, so one set to -1 claims nothing (nil).
        init?(_ inputs: [[Value]]) {
            let last = inputs.reduce(1) { max($0, $1.count) } - 1
            func value(_ port: Int) -> Value? {
                guard inputs.indices.contains(port), !inputs[port].isEmpty else { return nil }
                return inputs[port][last % inputs[port].count]
            }
            let start = (value(0)?.numberValue ?? 0).rounded(.towardZero).whole
            guard start != -1 else { return nil }
            // Port order: Start In, Portrait, Landscape Left, Landscape Right, Upside Down.
            let ports: [(Int, OrigamiInterfaceOrientation)] = [(1, .portrait), (2, .landscapeLeft), (3, .landscapeRight), (4, .upsideDown)]
            self.init(start: start, allowed: Set(ports.compactMap { value($0.0)?.boolValue == true ? $0.1 : nil }))
        }

        /// What the viewer supports: the device's orientations (every one here) and the patch's.
        /// When none is left, the device's default, portrait.
        package var supported: Set<OrigamiInterfaceOrientation> { allowed.isEmpty ? [.portrait] : allowed }

        /// `_updateInterfaceOrientationWithForceUpdate`: Start In when supported, else the
        /// device's default (portrait), else the next supported turning clockwise from portrait.
        package var initial: OrigamiInterfaceOrientation {
            let supported = supported
            if let start = OrigamiInterfaceOrientation(rawValue: start), supported.contains(start) { return start }
            if supported.contains(.portrait) { return .portrait }
            return OrigamiInterfaceOrientation.clockwiseFromPortrait.first(where: supported.contains) ?? .portrait
        }
    }

    /// The interface orientation a running prototype shows.
    package struct State: Equatable, Sendable {
        package private(set) var current: OrigamiInterfaceOrientation?
        private var supported: Set<OrigamiInterfaceOrientation> = []
        /// The last device reading, as the interface orientation it asks for.
        private var device: OrigamiInterfaceOrientation?

        package init() {}

        /// One frame of the claiming patch, with the device's reading if the player has one.
        /// Starting, the Mac viewer turns the device to Start In (`updatedDefaultInterfaceOrientation`).
        /// Afterwards, as the iPhone viewer does, a new reading or a new set of orientations asks
        /// for the device's (`desiredInterfaceOrientation`), which is kept only when supported;
        /// an orientation no longer supported falls back as at the start.
        package mutating func step(_ settings: Settings, device reading: OrigamiInterfaceOrientation?) {
            let supported = settings.supported
            let asks = current == nil || supported != self.supported || (reading != nil && reading != device)
            self.supported = supported
            if let reading { device = reading }
            var next = current ?? settings.initial
            if asks, let device, supported.contains(device) { next = device }
            if !supported.contains(next) { next = settings.initial }
            current = next
        }
    }
}

extension StandardPatches {
    static let origamiInterfaceOrientation = PatchDefinition(
        kind: OrigamiInterfaceOrientation.kind, name: "Interface Orientation", category: .device,
        summary: "Sets which ways the screen may turn and which it starts in. A landscape orientation turns the screen wider than tall.",
        inputs: [
            PortSpec("startIn", "Start In", .number, .number(0), options: OrigamiInterfaceOrientation.names),
            PortSpec("portrait", "Portrait", .bool, .bool(true)),
            PortSpec("landscapeLeft", "Landscape Left", .bool, .bool(true)),
            PortSpec("landscapeRight", "Landscape Right", .bool, .bool(true)),
            PortSpec("upsideDown", "Upside Down", .bool, .bool(false)),
        ])
}
