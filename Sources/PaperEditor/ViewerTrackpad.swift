import AppKit
import PaperEngine
import PaperModel

/// DEViewerController and DRAbstractTouch (Origami, Apache 2.0; see LICENSE-Origami).
/// A complete snapshot of the contacts still down, not a stream of screen touch events.
struct TrackpadFinger {
    let id: UInt
    let position: CGPoint

    init(identity: AnyObject, position: CGPoint) {
        // Keep AppKit's opaque identity stable across events without publishing process
        // addresses to a document. Keep only bits that a JSON number represents exactly.
        id = UInt(bitPattern: ObjectIdentifier(identity).hashValue) & ((1 << 53) - 1)
        self.position = position
    }

    static func snapshot(_ fingers: [Self], pressure: Double, buttons: MouseButtons) -> Value {
        let button: String = switch buttons.first {
        case .left: "Left"
        case .right: "Right"
        case .middle: "Middle"
        default: "None"
        }
        return .array(fingers.sorted { $0.id > $1.id }.map { finger in
            .object([
                "id": .number(Double(finger.id)),
                "point": .object(["x": .number(finger.position.x), "y": .number(-finger.position.y)]),
                "force": .number(max(pressure.clampedFinite, 0)),
                "button": .text(button),
            ])
        })
    }
}

extension ViewerView {
    /// Only opt this view into AppKit's indirect touches. Keep scroll, magnify and rotate
    /// on their normal responder paths and never mirror trackpad hardware to other Viewers.
    func syncTrackpad(active: Bool) {
        let enabled = active && runtime.usesTrackpad && window != nil
        guard enabled != allowedTouchTypes.contains(.indirect) else { return }
        if enabled {
            NotificationCenter.default.addObserver(self, selector: #selector(trackpadLostFocus(_:)),
                name: NSWindow.didResignKeyNotification, object: window)
            allowedTouchTypes.insert(.indirect)
        } else {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            allowedTouchTypes.remove(.indirect)
            runtime.setDevice("trackpad.touches", .array([]))
        }
    }

    @objc private func trackpadLostFocus(_ notification: Notification) {
        runtime.setDevice("trackpad.touches", .array([]))
    }
}
