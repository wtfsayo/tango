import Foundation
import PaperModel

/// Origami's Virtual Touch (`builtin.virtualTouch`, builtin 5017): touches the patch graph
/// makes, which land on the prototype as a finger would (`Engine/builtins/VirtualTouchPatch.cpp`,
/// `Engine/util/VirtualTouchUtils.cpp` and the virtual half of
/// `Engine/evaluation/EvalClientState.cpp`, Apache License 2.0, see LICENSE-Origami).
///
/// - Each loop row whose Down is on makes one touch at its Position with its Force; a row
///   with Down off makes none. The longest input sets the row count, shorter ones repeat,
///   and an empty loop makes no rows.
/// - Touches made while a frame runs are handed over when the next frame starts (`step`,
///   `EvalClientState::step`), where they replace the previous frame's. A touch the graph
///   stops making therefore lifts one frame after Down turns off.
/// - Several patches, and several rows of one patch, add touches side by side
///   (`addVirtualTouchesForNextFrame` appends).
/// - A touch keeps its identity while it is held: Origami uses the patch index path
///   and loop index. Here that is the patch, its enclosing copy and the local row.
///
/// The runtime turns each step into its own touch lifecycle (began, moved, pressed,
/// ended), run through the same hit testing and gesture arena as the host's fingers. No
/// host event is made: nothing leaves the prototype, and a recording of the host's input
/// never contains them, since the graph makes them again on replay.
struct OrigamiVirtualTouches {
    struct Key: Hashable {
        var node: NodeID
        var copy: Int?
        var row: Int
    }

    struct Touch: Equatable {
        var key: Key
        /// The touch's id in the gesture arena and in Touches' list.
        var id: Int
        /// In points from the screen's top-left corner, as the patch's Position gives it.
        var point: Point2
        /// As given: Origami passes a virtual touch's force on without limits.
        var force: Double
    }

    /// What one step does to the touches the runtime holds.
    enum Change: Equatable {
        case began(id: Int, Point2)
        case moved(id: Int, Point2)
        case pressed(id: Int, Double)
        case ended(id: Int, Point2)
    }

    /// The touches on the screen this frame (`virtualClientState_`).
    private(set) var current: [Touch] = []
    /// The touches made so far this frame, for the next one (`nextVirtualClientState_`).
    private var next: [Touch] = []
    // Arrays preserve evaluation order; indexes avoid scanning every other finger per row.
    private var currentIndex: [Key: Int] = [:]
    private var nextIndex: [Key: Int] = [:]
    private var reserved: Set<Int> = []
    private var collisionID = Self.idBase
    private var rowsByNode: [NodeID: Int] = [:]

    /// Virtual touches' ids lie in [2⁴⁸, 2⁴⁹): above any finger a host numbers, and whole
    /// in a `Double`, so Touches lists the exact id the arena uses.
    private static let idBase = 1 << 48
    private static let idSpan = 1 << 48

    /// Whether `id` is one of the runtime's own touches rather than a host's finger.
    static func owns(_ id: Int) -> Bool { id >= idBase && id < idBase + idSpan }

    /// Whether a frame must run: to hand over touches made this frame, or to lift the ones
    /// still down when nothing makes them again.
    var needsFrame: Bool { !next.isEmpty || !current.isEmpty }

    /// Runs one Virtual Touch patch for this frame (`VirtualTouchPatch::evaluate`): a touch
    /// for each row whose Down is on, for the next frame.
    mutating func add(node: NodeID, copy: Int? = nil, downs: [Value], positions: [Value], forces: [Value]) {
        guard !downs.isEmpty, !positions.isEmpty, !forces.isEmpty else { return }
        // As for joined outputs, count rows in copy order, including those with Down off.
        var count = min(max(downs.count, positions.count, forces.count), StandardPatches.origamiLoopLimit)
        if copy != nil {
            let used = rowsByNode[node] ?? 0
            guard used < StandardPatches.origamiLoopLimit else { return }
            count = min(count, StandardPatches.origamiLoopLimit - used)
            rowsByNode[node] = used + count
        }
        for row in 0..<count where downs[row % downs.count].boolValue {
            let key = Key(node: node, copy: copy, row: row)
            let position = positions[row % positions.count].pointValue
            let touch = Touch(
                key: key, id: identifier(for: key),
                point: Point2(x: position.x.clampedFinite, y: position.y.clampedFinite),
                force: forces[row % forces.count].numberValue.clampedFinite
            )
            nextIndex[key] = next.count
            next.append(touch)
        }
    }

    /// A row's id: the one it is held with, or else one made from the patch and the row
    /// that no other touch on the screen or to come has.
    private mutating func identifier(for key: Key) -> Int {
        if let index = currentIndex[key] { return current[index].id }
        let node = withUnsafeBytes(of: key.node.uuid) { bytes in
            bytes.prefix(6).reduce(0) { $0 << 8 | Int($1) }
        }
        // Give each copy a full loop's worth of ids. Keep the original numbering outside
        // repeated bodies, and use one advancing cursor if patch UUID prefixes collide.
        let offset = (key.copy ?? 0) &* StandardPatches.origamiLoopLimit
        let id = Self.idBase + ((node &+ offset &+ key.row) & (Self.idSpan - 1))
        if reserved.insert(id).inserted { return id }
        while !reserved.insert(collisionID).inserted {
            collisionID = Self.idBase + (collisionID - Self.idBase + 1) % Self.idSpan
        }
        return collisionID
    }

    /// Starts a frame (`EvalClientState::step`): the touches made during the last frame
    /// replace those on the screen. Returns what that does to each touch: lifts first, then
    /// moves and presses of touches still held, then new touches with their force.
    mutating func step() -> [Change] {
        if !rowsByNode.isEmpty { rowsByNode.removeAll(keepingCapacity: true) }
        guard needsFrame else { return [] }
        var changes: [Change] = []
        for touch in current where nextIndex[touch.key] == nil {
            reserved.remove(touch.id)
            changes.append(.ended(id: touch.id, touch.point))
        }
        var began: [Change] = []
        for touch in next {
            if let index = currentIndex[touch.key] {
                let held = current[index]
                if held.point != touch.point { changes.append(.moved(id: touch.id, touch.point)) }
                if held.force != touch.force { changes.append(.pressed(id: touch.id, touch.force)) }
            } else {
                began.append(.began(id: touch.id, touch.point))
                began.append(.pressed(id: touch.id, touch.force))
            }
        }
        swap(&current, &next)
        swap(&currentIndex, &nextIndex)
        next.removeAll(keepingCapacity: true)
        nextIndex.removeAll(keepingCapacity: true)
        changes.append(contentsOf: began)
        return changes
    }

    /// Touches' entries for these touches, after the host's (`ClientState::addOtherClientState`
    /// puts the virtual client state last), as `Touch::asUnstructured` writes them: the
    /// point exactly as Position gave it, from the top-left corner rather than the center,
    /// the force as given, and no mouse button.
    func listed(after touches: Value) -> Value {
        guard !current.isEmpty, case var .array(entries) = touches else { return touches }
        for touch in current {
            entries.append(.object([
                "id": .number(Double(touch.id)),
                "point": .object(["x": .number(touch.point.x), "y": .number(touch.point.y)]),
                "force": .number(touch.force),
                "button": .text("None"),
            ]))
        }
        return .array(entries)
    }
}

extension StandardPatches {
    static let origamiVirtualTouch = PatchDefinition(kind: "origamiVirtualTouch", name: "Virtual Touch", category: .utility,
        summary: "Simulates a touch inside the prototype. Set Position in points from the top left. Turn Down on to press or off to release on the next frame.",
        inputs: [
            PortSpec("down", "Down", .bool, .bool(false)),
            PortSpec("position", "Position", .point, .point(.zero)),
            PortSpec("force", "Force", .number, .number(0)),
        ])
}
