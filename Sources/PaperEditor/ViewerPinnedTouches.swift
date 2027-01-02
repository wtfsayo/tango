import AppKit
import QuartzCore

/// The numbered fingers the Viewer leaves resting on the screen, beyond the mouse's (finger 1,
/// id 0) and the mirrored twin Option adds (finger 2, id 1): Option-3 to Option-9 put finger
/// 3 to 9 down where the pointer is, and Option-0 finger 10; the same shortcut lifts it
/// again, and Escape cancels them all. Each is a touch of its own, with id one less than its
/// number, so a prototype can be held with several fingers while the mouse drags another.
nonisolated enum PinnedTouches {
    /// The fingers that can be pinned, by number.
    static let fingers = 3...10

    static func id(ofFinger finger: Int) -> Int { finger - 1 }
    static func finger(ofID id: Int) -> Int { id + 1 }

    /// Whether `id` is one of the pinned fingers' (not the mouse's, its twin's or a phone's).
    static func isPinned(_ touch: Int) -> Bool {
        (id(ofFinger: fingers.lowerBound)...id(ofFinger: fingers.upperBound)).contains(touch)
    }

    /// The finger an exact Option-digit shortcut names: Option and nothing else held, on the
    /// number row or the keypad, read by key rather than by character, since Option types a
    /// symbol there (`£`, `¢`…) that differs between layouts. Nil for any other key.
    static func finger(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Int? {
        guard modifiers.intersection([.command, .control, .option, .shift]) == .option,
              let digit = digits[keyCode] else { return nil }
        let finger = digit == 0 ? 10 : digit
        return fingers.contains(finger) ? finger : nil
    }

    /// Whether `event` is Escape with no modifier held.
    static func isEscape(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        keyCode == 53 && modifiers.intersection([.command, .control, .option, .shift]).isEmpty
    }

    /// The digit each number-row and keypad key types without modifiers (ANSI key codes,
    /// which name the key's place, whatever the layout).
    private static let digits: [UInt16: Int] = [
        29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
        82: 0, 83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9,
    ]
}

/// A finger drawn on the Viewer with its number in it: small and quiet, the look of the
/// pressed touch cursor (or of a mirrored finger, in another prototype), so it reads as a
/// finger resting there and says which shortcut lifts it.
enum TouchMarker {
    static let diameter: CGFloat = 26

    /// A marker with room for a number, hidden until drawn.
    static func make() -> CALayer {
        let marker = CALayer()
        marker.isHidden = true
        marker.zPosition = 10
        marker.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        marker.cornerRadius = diameter / 2
        let label = CATextLayer()
        label.alignmentMode = .center
        label.isHidden = true
        marker.addSublayer(label)
        return marker
    }

    /// Shows `finger`'s number in the marker, or none.
    static func label(_ marker: CALayer, _ finger: Int?, scale: CGFloat) {
        guard let label = marker.sublayers?.first as? CATextLayer else { return }
        guard let finger else {
            label.isHidden = true
            return
        }
        marker.backgroundColor = NSColor(white: 0.12, alpha: 0.8).cgColor
        if !label.isHidden, label.contentsScale == scale,
           (label.string as? NSAttributedString)?.string == String(finger) { return }
        let title = NSAttributedString(string: String(finger), attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor(white: 1, alpha: 0.95),
        ])
        let height = ceil(title.size().height)
        label.string = title
        label.contentsScale = scale
        label.frame = CGRect(x: 0, y: (marker.bounds.height - height) / 2, width: marker.bounds.width, height: height)
        label.isHidden = false
    }
}
