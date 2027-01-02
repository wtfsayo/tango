import Foundation
import PaperModel

/// One row of Origami's Gesture (`builtin.layer.gesture`, builtin 7504;
/// `Engine/builtins/GesturePatch.cpp` and `foundation/touch.cpp`, Apache License 2.0, see
/// LICENSE-Origami). It follows one touch, by identity, from the frame it takes it to the
/// frame the touch is gone:
///
/// - With no touch, it takes the first touch, in touch-down order, whose layers include its
///   layer (`Touch::doesHit`); with no layer (Origami's empty path) the first touch at all.
///   Once taken, the touch is followed wherever it goes, off the layer too.
/// - Tap is on for the one frame the followed touch is gone, unless it had moved more than
///   4 pt from where it came down, in screen points, as sampled once a frame. A touch already
///   on the layer takes over on that same frame, and Down stays on.
/// - Translation and Velocity are zero until the touch has moved beyond those 4 pt, and on
///   the frame it is gone. Velocity is the touch's move in the layer it came down on since
///   the last frame, over the frame's length, with y negated.
/// - Turned off, every output is zero and the touch is forgotten, with no Tap.
package struct OrigamiGesture: Sendable {
    /// A touch as the engine has it in a frame (`Touch` in `foundation/touch.h`).
    package struct Touch: Sendable, Equatable {
        /// Which touch it is: a new one each time a finger comes down, even with an id the
        /// host used before (Origami tells touches apart by their `UITouch`).
        package var id: Int
        /// From the centre of the prototype, in points (`Touch::location`).
        package var location: Point2
        /// In the topmost interactive layer under the touch where it came down, from that
        /// layer's centre (`Touch::layerLocation`); `location` when it came down on none.
        package var layerLocation: Point2
        /// That layer (`Touch::layerPath`), nil for none.
        package var layer: ResolvedLayer.Hit?
        /// The interactive layers that layer is in, each with the touch measured in it
        /// (`Touch::ancestorTouches`).
        package var ancestors: [Located]

        package init(id: Int, location: Point2, layerLocation: Point2, layer: ResolvedLayer.Hit? = nil, ancestors: [Located] = []) {
            self.id = id
            self.location = location
            self.layerLocation = layerLocation
            self.layer = layer
            self.ancestors = ancestors
        }
    }

    package struct Located: Sendable, Equatable {
        package var hit: ResolvedLayer.Hit
        package var location: Point2

        package init(hit: ResolvedLayer.Hit, location: Point2) {
            self.hit = hit
            self.location = location
        }
    }

    /// What the Layer input names for this row.
    package enum Target: Sendable, Equatable {
        /// No layer, Origami's empty path: any touch, measured from the prototype's centre.
        case document
        case layer(ResolvedLayer.Hit)
        /// A layer that is not there: no touch lands on it.
        case missing

        func hits(_ touch: Touch) -> Bool {
            switch self {
            case .document: true
            case let .layer(hit): touch.layer == hit || touch.ancestors.contains { $0.hit == hit }
            case .missing: false
            }
        }

        /// `Touch::locationInLayer`: in the layer itself when the touch is on it or inside
        /// it, otherwise in the layer the touch came down on.
        func position(of touch: Touch) -> Point2 {
            switch self {
            case .document: touch.location
            case let .layer(hit): touch.ancestors.first { $0.hit == hit }?.location ?? touch.layerLocation
            case .missing: touch.layerLocation
            }
        }
    }

    package struct Output: Sendable, Equatable {
        package var down = false
        package var tap = false
        package var position = Point2.zero
        package var velocity = Point2.zero
        package var translation = Point2.zero
    }

    /// `tapThresholdDistance` in `GesturePatch.cpp`.
    static let tapThreshold = 4.0

    /// The touch as it was when this row last ran, nil with none.
    private var touch: Touch?
    var contact: Int? { touch?.id }
    /// Where the followed touch came down, in screen points.
    private var start = Point2.zero
    private var moved = false
    private var tapped = false
    /// The copy of a layer this row made a touch target when it last ran enabled
    /// (`setObservedLayerPath`): touches that come down on it count it among their layers.
    package private(set) var observed: ResolvedLayer.Hit?

    package init() {}

    /// One enabled frame. `dt` is the frame's length in seconds.
    package mutating func step(_ touches: [Touch], target: Target, dt: Double) -> Output {
        var output = Output()
        if case let .layer(hit) = target { observed = hit } else { observed = nil }
        let previous = touch
        // Nothing to turn off, and nothing that could start.
        guard previous != nil || tapped || !touches.isEmpty else { return output }
        var current = previous.flatMap { previous in touches.first { $0.id == previous.id } }
        if current == nil { current = touches.first(where: target.hits) }
        guard previous != nil || tapped || current != nil else { return output }

        var movedNow = false
        if current?.id != previous?.id {
            if previous != nil { output.tap = !moved }
            if let current { start = current.location }
        } else if let current {
            movedNow = moved || Self.length(start - current.location) > Self.tapThreshold
        }
        if movedNow, let current, let previous {
            let delta = current.layerLocation - previous.layerLocation
            output.velocity = Point2(x: (delta.x / dt).clampedFinite, y: (-delta.y / dt).clampedFinite)
            output.translation = current.location - start
        }
        if let current {
            output.down = true
            output.position = target.position(of: current)
        }
        touch = current
        tapped = output.tap
        moved = movedNow
        return output
    }

    /// A frame with Enable off: the layer is no touch target, the touch is let go with no
    /// Tap, and every output is zero.
    package mutating func disable() -> Output {
        self = OrigamiGesture()
        return Output()
    }

    /// `length(FloatVec2)`, `sqrt(x * x + y * y)`, with the multiply-add clang fuses in it.
    static func length(_ v: Point2) -> Double {
        (v.y * v.y).addingProduct(v.x, v.x).squareRoot()
    }
}

/// What Origami's viewer fixes for each touch where it comes down: the topmost interactive
/// layer under it and that layer's interactive containers
/// (`hitLayerAndInteractiveAncestorsAtPoint`, kept in `DVTouchEventManager`), and where the
/// touch is in each, measured whenever the touch arrives (`touchForHitLayers_`). A touch
/// that did not arrive in a frame keeps what it was last measured at.
struct OrigamiGestureTouches {
    private struct Record {
        var serial: Int
        var layer: ResolvedLayer.Hit?
        var layerLocation: Point2?
        var ancestors: [OrigamiGesture.Located] = []
    }

    /// By the host's finger id.
    private var records: [Int: Record] = [:]
    private var serial = 0

    /// A finger came down, as Touches lists it: a new touch, on no layer until `begin`
    /// says which. One the edge swipe takes stays on none.
    mutating func arrive(_ id: Int) {
        serial += 1
        records[id] = Record(serial: serial)
    }

    /// The layers the finger that just arrived came down on. `locate` measures its point
    /// in a layer, from the layer's centre.
    mutating func begin(_ id: Int, layer: ResolvedLayer.Hit?, ancestors: [ResolvedLayer.Hit],
                        locate: (ResolvedLayer.Hit) -> Point2) {
        guard var record = records[id] else { return }
        record.layer = layer
        record.layerLocation = layer.map(locate)
        record.ancestors = ancestors.map { .init(hit: $0, location: locate($0)) }
        records[id] = record
    }

    /// A finger arrived again, moved or lifted, at the point `locate` measures.
    mutating func sample(_ id: Int, locate: (ResolvedLayer.Hit) -> Point2) {
        guard var record = records[id] else { return }
        record.layerLocation = record.layer.map(locate)
        for index in record.ancestors.indices {
            record.ancestors[index].location = locate(record.ancestors[index].hit)
        }
        records[id] = record
    }

    /// Forgets the fingers that are no longer on the screen.
    mutating func retain(_ down: [OrigamiScreenTouches.Touch]) {
        guard !records.isEmpty else { return }
        let ids = Set(down.map(\.id))
        records = records.filter { ids.contains($0.key) }
    }

    /// The frame's touches, in touch-down order, as the engine has them. `origin` is the
    /// prototype's centre in screen points. Every finger in `down` arrived here when it
    /// came down (`arrive`), as the runtime hands both the same events.
    func touches(_ down: [OrigamiScreenTouches.Touch], origin: Point2) -> [OrigamiGesture.Touch] {
        down.compactMap { finger in
            guard let record = records[finger.id] else { return nil }
            let location = Point2(x: (finger.point.x - origin.x).clampedFinite, y: (finger.point.y - origin.y).clampedFinite)
            return OrigamiGesture.Touch(id: record.serial, location: location, layerLocation: record.layerLocation ?? location,
                                        layer: record.layer, ancestors: record.ancestors)
        }
    }
}

extension StandardPatches {
    static let origamiGesture = PatchDefinition(kind: "origamiGesture", name: "Gesture", category: .input,
        summary: "Follows one touch on a view, or anywhere with no view, from press to release: whether it is down, a tap, and where it is, how fast and how far it has been dragged.",
        inputs: [PortSpec(OrigamiLayerTarget.port, "Layer", .text, .text("")), PortSpec("enabled", "Enable", .bool, .bool(true))],
        outputs: [
            PortSpec("down", "Down", .bool),
            PortSpec("tap", "Tap", .pulse),
            PortSpec("position", "Position", .point),
            PortSpec("velocity", "Velocity", .point),
            PortSpec("translation", "Translation", .point),
        ])
}
