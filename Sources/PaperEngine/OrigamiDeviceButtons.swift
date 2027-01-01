import PaperModel

/// DeviceButtonPatch.cpp (Apache 2.0, see LICENSE-Origami) copies a shared Back flag.
/// Tango counts a pulse on every high frame, so send the key's leading edge, not its level.
package enum OrigamiDeviceButtons {
    package static let kind = "origamiDeviceButtons"
    /// The one-frame event a host sends for a tap of the device's back button.
    package static let backEvent = "deviceButtons.back"
    /// `Runtime.keyName` for "\u{1B}".
    static let backKey = "escape"

    /// Back for this frame, from the host's events and the keys that went down this frame.
    package static func back(events: Set<String>, keysPressed: Set<String>) -> Value {
        .pulse(events.contains(backEvent) || keysPressed.contains(backKey))
    }
}
