import Foundation
import PaperModel

extension StandardPatches {
    /// A swipe in from the screen's left edge that a person adds from the Patch Library.
    /// The runtime feeds it the pointer itself (`Runtime.Role.edgeSwipe`): it reads the first
    /// finger, else the left mouse button, and the screen's width, as an imported ios.Screen's
    /// edge swipe does, and drags with the same steps (`EdgeSwipe`). It only watches: the
    /// touch still reaches the views under it, and a swipe back that Tango's own navigation
    /// takes never reaches it.
    static let edgeSwipe = PatchDefinition(
        kind: "edgeSwipe", name: "Edge Swipe", category: .input,
        summary: "Follows a finger swiping in from the left edge of the screen and reports how far across it is, when it is let go past half way, and when it springs back.",
        inputs: [PortSpec("enabled", "Enable", .bool, .bool(true)), PortSpec("reset", "Reset", .pulse)],
        outputs: [
            PortSpec("progress", "Progress", .number), PortSpec("offset", "Offset", .number),
            PortSpec("dragging", "Dragging", .bool),
            PortSpec("completed", "Completed", .pulse), PortSpec("cancelled", "Cancelled", .pulse),
        ]
    )
}

/// One Edge Swipe patch's state: the pointer and drag of an imported ios.Screen's edge swipe
/// (`Navigation.EdgePointer`, `Navigation.EdgeDrag`) with no screen to present. The drag
/// starts from a frame within `Navigation.origamiEdgeWidth` of the left edge followed by a
/// move right, follows the finger from the frame after, and when let go glides the rest of
/// the way across if its position and last movement carry it past half way, or lands back
/// at once. A completed swipe holds at the far side until Reset.
struct EdgeSwipe: Sendable, Equatable {
    var pointer = Navigation.EdgePointer()
    var edge = Navigation.EdgeDrag()
    /// Let go past half way: no swipe starts until Reset.
    var completed = false
    /// The pointer's swipe was cancelled or began while disabled: it drags nothing until it lifts.
    var blocked = false

    /// What the patch reports for a frame: Progress, Offset, Dragging, Completed, Cancelled.
    struct Frame: Equatable {
        var progress: Double
        var offset: Double
        var dragging: Bool
        var completed: Bool
        var cancelled: Bool

        var row: [Value] {
            [.number(progress), .number(offset), .bool(dragging), .pulse(completed), .pulse(cancelled)]
        }
    }

    /// All rows watch the same pointer, but each has its own drag, glide and Reset latch.
    static func evaluate(_ inputs: [[Value]], down: Bool, x: Double, width: Double, clock: Double,
                         rows: inout [[Value]], states: inout [(any Sendable)?]) -> Bool {
        let enabled = inputs[0], reset = inputs[1]
        let count = enabled.isEmpty || reset.isEmpty ? 0 : max(enabled.count, reset.count)
        if rows.count > count { rows.removeLast(rows.count - count) }
        if states.count > count { states.removeLast(states.count - count) }
        var active = false
        for row in 0..<count {
            if row == states.count { states.append(nil) }
            var swipe = states[row] as? EdgeSwipe ?? EdgeSwipe()
            let before = swipe
            let frame = swipe.step(enabled: enabled[row % enabled.count].boolValue,
                                   reset: reset[row % reset.count].pulseValue,
                                   down: down, x: x, width: width, clock: clock)
            if row == rows.count { rows.append(frame.row) } else { rows[row] = frame.row }
            // A glide moves on its own, and a pulse needs the frame that clears it.
            if swipe != before {
                states[row] = swipe
                active = true
            } else if frame.completed || frame.cancelled {
                active = true
            }
        }
        return active
    }

    /// One frame: Enable, a Reset pulse, whether a finger (or the left button) is down and its
    /// X from the screen's centre, and the screen's width.
    mutating func step(enabled: Bool, reset: Bool, down: Bool, x: Double, width: Double, clock: Double) -> Frame {
        pointer.sample(down: down, x: x.clampedFinite, width: width.clampedFinite)
        if !pointer.swiping { blocked = false }
        // Enable off or Reset ends a drag under way where it started, not as a let-go, which
        // could carry it across.
        var cancelled = false
        if reset || (!enabled && edge.dragging) {
            cancelled = edge.dragging
            edge = Navigation.EdgeDrag()
        }
        if reset { completed = false }
        if reset || !enabled, pointer.swiping { blocked = true }
        let wasDragging = edge.dragging
        _ = edge.swipe(enabled && !completed && !blocked, pointer: pointer, present: false, clock: clock)
        let released = wasDragging && !edge.dragging
        let done = released && edge.willDismiss
        if done { completed = true }
        let span = pointer.width
        let offset = edge.output.clampedFinite
        return Frame(progress: span > 0 ? min(max(offset / span, 0), 1) : 0, offset: offset,
                     dragging: edge.dragging, completed: done, cancelled: cancelled || (released && !done))
    }
}
