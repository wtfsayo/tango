import Foundation
import PaperModel

/// Every touch down on the screen, as Origami's Touches patch reports them
/// (`Engine/builtins/TouchesPatch.cpp` and `Touch::asUnstructured` in
/// `foundation/touch.cpp`, Apache License 2.0, see LICENSE-Origami).
///
/// - It follows the host's touches themselves, not the gesture arena: no view, gesture,
///   scroll view or edge swipe takes a touch from it, as no layer can in Origami.
/// - Touches are in the order they came down (Origami's viewer sorts by start time).
/// - A touch that comes down and lifts before a frame is still reported for that one frame,
///   then the list is empty (`DRTouchInputMerger`). A cancelled touch lifts as an ended one
///   does (`touchesCancelled` calls `touchesEnded` in Origami's viewer).
/// - Each touch carries its own force (`Touch::force`), as its host last measured it.
struct OrigamiScreenTouches {
    struct Touch: Equatable {
        var id: Int
        var point: Point2
        /// Nil until the host measures it (`InputEvent.touchForce`); a new touch starts
        /// without one.
        var force: Double?
    }

    private(set) var down: [Touch] = []
    /// Touches that lifted in the frame they came down: shown for that frame, gone at the next.
    private var liftedAfterShown: Set<Int> = []
    private var begunThisFrame: Set<Int> = []

    /// Whether a lifted touch is still shown, so the next frame must run to clear it.
    var holdsLifted: Bool { !liftedAfterShown.isEmpty }

    mutating func beginFrame() {
        if !liftedAfterShown.isEmpty {
            down.removeAll { liftedAfterShown.contains($0.id) }
            liftedAfterShown.removeAll()
        }
        begunThisFrame.removeAll(keepingCapacity: true)
    }

    /// A force as the engine keeps it: finite and not below zero. Origami sets no upper
    /// limit (a Force Touch trackpad's deep click reads 6.667 in its Viewer).
    static func force(_ value: Double) -> Double { max(value.clampedFinite, 0) }

    /// Takes a touch event with its id (the one-finger events already made finger 0), and
    /// ignores the rest. Applying the same lift twice changes nothing, so an event the
    /// runtime puts off to the next frame can be applied again then.
    mutating func apply(_ event: InputEvent) {
        // Points are made finite on the way in, as the runtime makes every touch.
        func finite(_ point: Point2) -> Point2 { Point2(x: point.x.clampedFinite, y: point.y.clampedFinite) }
        switch event {
        case let .touchBegan(id, point):
            let point = finite(point)
            liftedAfterShown.remove(id)
            if let index = down.firstIndex(where: { $0.id == id }) {
                // The same finger down again without lifting: it came down now.
                down.remove(at: index)
            }
            down.append(Touch(id: id, point: point))
            begunThisFrame.insert(id)
        case let .touchChanged(id, point):
            if let index = down.firstIndex(where: { $0.id == id }), !liftedAfterShown.contains(id) {
                down[index].point = finite(point)
            }
        case let .touchForce(id, force):
            if let index = down.firstIndex(where: { $0.id == id }), !liftedAfterShown.contains(id) {
                down[index].force = Self.force(force)
            }
        case let .touchEnded(id, point):
            guard let index = down.firstIndex(where: { $0.id == id }), !liftedAfterShown.contains(id) else { return }
            if begunThisFrame.contains(id) {
                down[index].point = finite(point)
                liftedAfterShown.insert(id)
            } else {
                down.remove(at: index)
            }
        case let .touchCancelled(id):
            guard let index = down.firstIndex(where: { $0.id == id }), !liftedAfterShown.contains(id) else { return }
            if begunThisFrame.contains(id) {
                liftedAfterShown.insert(id)
            } else {
                down.remove(at: index)
            }
        default:
            break
        }
    }

    /// Origami's viewer on a Mac gives each mouse button held one entry with the mouse's
    /// identifier (`kMouseIdentifier` in `DEViewerController.mm`).
    static let mouseIdentifier = 1

    /// The patch's output: one JSON array, one object per touch with `id`, `point` measured
    /// from the screen center in points with y down, `force` and `button`.
    ///
    /// Fingers report `"Left"`, as every finger does in Origami's iOS viewer. The desktop's
    /// right and middle buttons (which touch nothing in Tango) add their own entries, as held
    /// buttons do in Origami's Mac viewer; the left button is already finger 0, and only adds
    /// an entry when the host sent it without a finger. Those entries share `mouseForce`,
    /// as Origami's held buttons share one pressure.
    ///
    /// A scripted touch without a reading omits `force`. A reported zero stays zero.
    func value(origin: Point2, buttons: MouseButtons, mousePoint: Point2?, mouseForce: Double?) -> Value {
        func entry(_ id: Int, _ point: Point2, _ force: Double?, _ button: String) -> Value {
            let relative = point - origin
            var fields: [String: Value] = [
                "id": .number(Double(id)),
                "point": .object(["x": .number(relative.x.clampedFinite), "y": .number(relative.y.clampedFinite)]),
                "button": .text(button),
            ]
            if let force { fields["force"] = .number(force) }
            return .object(fields)
        }
        var entries = down.map { entry($0.id, $0.point, $0.force, "Left") }
        if let mousePoint {
            if buttons.contains(.left), down.isEmpty { entries.append(entry(Self.mouseIdentifier, mousePoint, mouseForce, "Left")) }
            if buttons.contains(.right) { entries.append(entry(Self.mouseIdentifier, mousePoint, mouseForce, "Right")) }
            if buttons.contains(.middle) { entries.append(entry(Self.mouseIdentifier, mousePoint, mouseForce, "Middle")) }
        }
        return .array(entries)
    }
}

extension StandardPatches {
    static let origamiTouches = PatchDefinition(kind: "origamiTouches", name: "Touches", category: .input,
        summary: "Reports every touch down anywhere on the screen as one JSON array, measured from the center of the prototype.",
        outputs: [PortSpec("touches", "Touches", .json, .array([]))])
}
