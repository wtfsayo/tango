import Foundation
import PaperModel

extension PatchNode {
    package var isCoordinatedGesture: Bool {
        switch kind {
        case PatchKind.tap, PatchKind.longPress, PatchKind.pan, PatchKind.swipe, PatchKind.pinch, PatchKind.rotation: true
        default: false
        }
    }

    package mutating func remapGestureDependency(_ map: (UUID) -> UUID?) {
        guard isCoordinatedGesture, let value = inputs["requireFailure"],
              let original = UUID(uuidString: value.textValue) else { return }
        inputs["requireFailure"] = map(original).map { .text($0.uuidString) }
    }
}

/// The distances and times gestures are told apart by.
public enum GestureMetrics {
    /// How far a touch may move and still count as a tap; a pan or native scroll begins beyond it.
    public static let tapSlop: Double = 10
    /// Origami's Interaction (builtin 7500) counts a press as a tap when it stayed within
    /// this many points of where it began, however long it was held.
    public static let origamiTapSlop: Double = 4
    /// Two taps within this many seconds are a double tap.
    public static let doubleTapInterval: Double = 0.3
    /// Holding still this long is a long press, and no longer a tap.
    public static let longPressDelay: Double = 0.5
    /// A swipe is a touch that moved at least this far and was still moving this fast when lifted.
    public static let swipeDistance: Double = 40
    public static let swipeSpeed: Double = 200
    /// Points the distance between two fingers must change before a pinch begins.
    public static let pinchSlop: Double = 8
    /// Degrees two fingers must turn before a rotation begins.
    public static let rotationSlop: Double = 5
}

/// Recognizes gestures from touches, as UIKit's gesture recognizers do: every recognizer a
/// touch could mean is tried at once, and the first to begin takes the touch from the rest.
///
/// The arena knows nothing of views or patches. Its host says, for each touch that comes
/// down, which recognizers it is offered to (`Candidate`, innermost view first), and reads
/// back what each one reports (`reading`). It has no clock: `advance` is told the time.
///
/// The rules, in order:
/// 1. The first recognizer to begin wins: the others on its touches fail. One listed
///    earlier (a deeper view) is asked first.
/// 2. Pan, Pinch and Rotation on the same view recognize together.
/// 3. A tap waits for a tap with more taps on the same view to fail.
/// 4. A long press that begins fails the taps on its touches.
/// 5. A scroll view begins once the finger has left its threshold (`tapSlop` by default), and then
///    cancels the touch of what is inside it. A drag across its axis that something in
///    the content could mean is left to the content.
/// 6. A value never jumps when a gesture begins: it is measured from where it began.
/// 7. A scroll view takes one finger: two on a view that listens for two take it away.
/// 8. A raw touch (`Kind.touch`, or `Kind.origamiTouch` for an imported Interaction) is no
///    recognizer. It never stops another, and only a scroll view or the host cancels it.
/// 9. With `handoff`, a scroll view at its end hands the touch to a scroll view or a Pan
///    around it (`Candidate.enclosing`), and a Pan hands it to a scroll view around it:
///    outward only, never to one inside or beside it.
/// 10. A Pan whose motion is still `moving` is caught when the finger lands, as a moving
///    scroll view is: it begins at once and fails the taps on its touch.
public struct GestureArena: Sendable {
    public typealias Hit = ResolvedLayer.Hit

    public enum PanDirection: Sendable, Equatable { case any, horizontal, vertical }
    public enum SwipeDirection: Int, Sendable, Equatable { case left, right, up, down }

    public enum Kind: Sendable, Equatable {
        /// The first finger on a view, followed from down to up: what an Interaction reports.
        case touch
        /// The first finger on a view as Origami's Interaction (builtin 7500) reports it:
        /// a 4 pt tap limit with no hold limit.
        case origamiTouch
        case tap(taps: Int, fingers: Int)
        case longPress(duration: Double, fingers: Int)
        /// `maxFingers` 0 is any number.
        case pan(direction: PanDirection, minFingers: Int, maxFingers: Int)
        case pinch
        case rotation
        case swipe(fingers: Int)
        /// A scroll view. One that is `moving` when the finger lands is caught at once.
        case scroll(horizontal: Bool, moving: Bool)

        /// A raw touch that follows the first finger on a view.
        var isRawTouch: Bool { self == .touch || self == .origamiTouch }
    }

    public struct Coordination: Sendable, Equatable {
        public var priority = 0.0
        public var simultaneousGroup = ""
        public var requireFailure: UUID?
        public var directionalLock = false
        /// A frame-sampled scroll takes the crossing frame's delta after either axis
        /// exceeds this distance. Native scroll views instead follow from the tap slop.
        var scrollThreshold: Double?
        public var handoff = false
        /// For a Pan: what it drives is still moving, so a finger that lands catches it at
        /// once, without leaving the tap slop first.
        public var moving = false
        /// For a Pinch that turns an imported Map View: it also begins once the fingers turn
        /// past the rotation slop without spreading, and its Rotation stays 0 until they have
        /// turned that far since both came down, then counts from there, as a Rotation's does.
        var beginsOnTurn = false
        public init() {}
    }

    public struct TraceEvent: Sendable {
        public enum Action: Sendable, Equatable { case began, failed, cancelled, handoff }
        public var action: Action
        public var touchID: Int
        public var owner: UUID
        public var hit: Hit
        public var destination: UUID?
    }

    /// A recognizer a touch is offered to. `owner` is whatever the host tells them apart by.
    public struct Candidate: Sendable, Equatable {
        public var owner: Int
        public var hit: Hit
        public var kind: Kind
        public var identity: UUID?
        public var coordination: Coordination
        /// The views under the finger that this one's view is inside, not counting itself:
        /// those a handoff may pass the touch out to.
        public var enclosing: Set<LayerID>

        public init(owner: Int, hit: Hit, kind: Kind, identity: UUID? = nil, coordination: Coordination = Coordination(),
                    enclosing: Set<LayerID> = []) {
            self.owner = owner
            self.hit = hit
            self.kind = kind
            self.identity = identity
            self.coordination = coordination
            self.enclosing = enclosing
        }
    }

    public struct Key: Sendable, Hashable {
        public var owner: Int
        public var hit: Hit

        public init(owner: Int, hit: Hit) {
            self.owner = owner
            self.hit = hit
        }
    }

    /// What a recognizer reports. `began`, `ended`, `recognized`, `tapped`, `doubleTapped`
    /// and `longPressed` are true for the one frame it happened in.
    public struct Reading: Sendable, Equatable {
        /// A continuous gesture is under way; for a raw touch, the finger is down.
        public var isActive = false
        public var began = false
        public var ended = false
        /// It ended by handing its touch to another gesture at a boundary: what it moved
        /// stops where it is rather than coasting on with the finger's speed.
        public var handedOff = false
        /// A tap or a swipe happened.
        public var recognized = false
        public var swipe: SwipeDirection?
        /// How far the fingers have travelled since the gesture began (a raw touch: since
        /// the finger came down).
        public var translation = Point2.zero
        /// Points a second.
        public var velocity = Point2.zero
        /// The middle of the fingers.
        public var position = Point2.zero
        /// A down or move arrived this frame, even if it repeated the same point.
        var receivedTouchPosition = false
        /// How hard the finger a raw touch follows presses (`TouchPoint.force`), nil with
        /// no reading. Read afresh each time, so it is the finger's pressure now.
        var force: Double?
        /// Direction locking measures from touch-down, not the start of translation.
        var scrollOrigin = Point2.zero
        /// Imported scrolls sample before recognition, but only move after it.
        var scrollPending = false
        var resetScrollSamples = false
        public var scale = 1.0
        /// Scale a second.
        public var scaleVelocity = 0.0
        /// Degrees, clockwise, counted past half and full turns.
        public var rotation = 0.0
        /// Degrees a second.
        public var rotationVelocity = 0.0
        public var tapped = false
        public var doubleTapped = false
        public var longPressed = false
    }

    /// A finger, from when it came down.
    public struct TouchPoint: Sendable, Equatable {
        public let id: Int
        public let start: Point2
        public internal(set) var current: Point2
        /// Where it was when its speed was last measured, and when.
        var previous: Point2
        var sampled = 0.0
        public internal(set) var velocity = Point2.zero
        public let downTime: Double
        /// The furthest it has been from where it came down.
        public internal(set) var travelled = 0.0
        public internal(set) var isDown = true
        /// Whether anything was listening for it.
        public internal(set) var isTracked = false
        /// Held still long enough to be a long press, so no longer a tap.
        public internal(set) var heldLong = false
        /// A scroll view took it, or the host cancelled it.
        public internal(set) var wasTaken = false
        /// Pressure in UIKit's units, nil until the host sends `InputEvent.touchForce`.
        public internal(set) var force: Double?

        /// Whether it came down and went up as a tap does.
        public var isTap: Bool {
            !isDown && travelled <= GestureMetrics.tapSlop && !heldLong && !wasTaken
        }
    }

    // A held coast still supplies a stationary finger to the solver until lift, but
    // no longer competes with the scroll that took the drag across it.
    private enum State: Sendable { case possible, active, holdingCoast, ended, failed }

    private struct Recognizer: Sendable {
        /// Changes only when the host renumbers its owners.
        var key: Key
        var kind: Kind
        var identity: UUID?
        var coordination = Coordination()
        var enclosing: Set<LayerID> = []
        var lockedHorizontal: Bool?
        var ready = false
        var lastTouch: Int?
        /// Its place among the candidates of the touch that made it: lower is deeper.
        var depth: Int
        var state = State.possible
        /// The touches it follows that are still down, in the order they came.
        var touches: [Int] = []
        var reading = Reading()
        /// Driven by the host's own recognition (a trackpad), not by touches.
        var indirect = false

        // Tap.
        var tapsDone = 0
        var fingersThisTap = 0
        var lastTapTime = 0.0
        /// Has its taps and waits for a tap with more of them to fail.
        var deferred = false

        // Pan: where the middle of the fingers was when the set of fingers last changed,
        // and what the gesture had reported by then.
        var origin = Point2.zero
        var base = Point2.zero
        var carried = Point2.zero
        /// Caught moving and not yet dragged out of the slop: which way it goes is still to
        /// be seen, and what else the touch could mean waits for it.
        var caught = false

        // Pinch and rotation.
        var originSpread = 1.0
        var baseSpread = 1.0
        var lastAngle = 0.0
        /// Degrees the fingers have turned since both were down.
        var turned = 0.0
        var baseTurn = 0.0
        /// A Pinch that `beginsOnTurn` has turned past the rotation slop.
        var turning = false
        var lastScale = 1.0
        var lastRotation = 0.0

        // Swipe.
        var mostFingers = 0

        var isContinuous: Bool {
            switch kind {
            case .pan, .pinch, .rotation: true
            default: false
            }
        }

        var isScroll: Bool {
            if case .scroll = kind { true } else { false }
        }

        func canBeginScroll(_ touch: TouchPoint) -> Bool {
            guard let threshold = coordination.scrollThreshold else { return touch.travelled > GestureMetrics.tapSlop }
            let travel = touch.current - touch.start
            return abs(travel.x) > threshold || abs(travel.y) > threshold
        }
    }

    /// Seconds over which a finger's speed is smoothed: at 60 frames a second each frame
    /// counts for half, and a longer gap between measurements counts for more.
    static let speedSmoothing = (1.0 / 60) / log(2.0)

    private var touches: [Int: TouchPoint] = [:]
    private var recognizers: [Key: Recognizer] = [:]
    /// Keys in the order recognizers are asked: deeper views first, then as they were made.
    private var order: [Key] = []
    /// When each raw touch last saw a tap, for telling a double tap. Kept by recognizer:
    /// two Interactions on one view each count their own.
    private var lastTaps: [Key: Double] = [:]
    /// Fingers still down that a turned-off imported Drag's copy takes once it is turned on
    /// again (`suspendInteraction`, `park`, `resumeInteraction`), by that copy's recognizer.
    private var parked: [Key: Parked] = [:]
    /// The fingers that have moved since the recognizers last looked.
    private var moved: Set<Int> = []
    /// Called only for actual ownership changes; nil adds no tracing work.
    public var trace: (@Sendable (TraceEvent) -> Void)?

    public init() {}

    private func emit(_ action: TraceEvent.Action, _ recognizer: Recognizer, destination: UUID? = nil) {
        guard let trace, let identity = recognizer.identity else { return }
        if recognizer.touches.isEmpty, let id = recognizer.lastTouch {
            trace(TraceEvent(action: action, touchID: id, owner: identity, hit: recognizer.key.hit, destination: destination))
        } else {
            for id in recognizer.touches {
                trace(TraceEvent(action: action, touchID: id, owner: identity, hit: recognizer.key.hit, destination: destination))
            }
        }
    }

    // MARK: Reading

    /// What a recognizer reports this frame, or nil when no touch concerns it.
    public func reading(owner: Int, hit: Hit) -> Reading? {
        guard let recognizer = recognizers[Key(owner: owner, hit: hit)] else { return nil }
        var reading = recognizer.reading
        if recognizer.kind.isRawTouch, let id = recognizer.touches.first { reading.force = touches[id]?.force }
        if recognizer.state == .possible, recognizer.coordination.scrollThreshold != nil,
           let id = recognizer.touches.first, let touch = touches[id] {
            reading.scrollPending = true
            reading.position = touch.current
        }
        return reading
    }

    public func touch(_ id: Int) -> TouchPoint? { touches[id] }

    /// The fingers that are down, by id.
    public var fingersDown: [TouchPoint] {
        touches.values.filter(\.isDown).sorted { $0.id < $1.id }
    }

    /// Whether something here changes with time alone: a finger down (a long press may
    /// come), a tap waiting for another, a gesture under way.
    public var needsFrames: Bool {
        touches.values.contains { $0.isDown && $0.isTracked } || recognizers.values.contains { recognizer in
            recognizer.state == .active || (recognizer.state == .possible && (recognizer.tapsDone > 0 || recognizer.deferred))
        }
    }

    // MARK: Frames

    /// Starts a frame: what happened in the last one is no longer new, and recognizers
    /// that have finished and have no finger left are forgotten.
    public mutating func beginFrame() {
        for key in order {
            guard var recognizer = recognizers[key] else { continue }
            recognizer.reading.began = false
            recognizer.reading.ended = false
            recognizer.reading.handedOff = false
            recognizer.reading.resetScrollSamples = false
            recognizer.reading.receivedTouchPosition = false
            recognizer.reading.recognized = false
            recognizer.reading.swipe = nil
            recognizer.reading.tapped = false
            recognizer.reading.doubleTapped = false
            recognizer.reading.longPressed = false
            let waiting = recognizer.state == .possible && (recognizer.tapsDone > 0 || recognizer.deferred)
            let done = recognizer.touches.isEmpty && !waiting && !(recognizer.indirect && recognizer.state == .active)
            recognizers[key] = done ? nil : recognizer
        }
        order.removeAll { recognizers[$0] == nil }
        touches = touches.filter(\.value.isDown)
        if !parked.isEmpty {
            parked = parked.compactMapValues { held in
                var held = held
                held.touches.removeAll { touches[$0] == nil }
                return held.touches.isEmpty ? nil : held
            }
        }
    }

    /// Moves time on: speeds are measured, long presses begin, taps stop waiting.
    public mutating func advance(time now: Double, dt: Double) {
        settle()
        if !lastTaps.isEmpty {
            lastTaps = lastTaps.filter { now - $0.value <= GestureMetrics.doubleTapInterval }
        }
        for (id, var touch) in touches where touch.isDown {
            measureSpeed(of: &touch, at: now)
            let held = touch.isTracked && !touch.wasTaken && touch.travelled <= GestureMetrics.tapSlop
                && now - touch.downTime >= GestureMetrics.longPressDelay
            if held, !touch.heldLong {
                touch.heldLong = true
                for key in order where recognizers[key]?.kind == .touch && recognizers[key]?.touches.first == id {
                    recognizers[key]?.reading.longPressed = true
                }
            }
            touches[id] = touch
        }

        for key in order {
            guard var recognizer = recognizers[key] else { continue }
            let previousState = recognizer.state
            switch recognizer.kind {
            case let .longPress(duration, fingers):
                guard recognizer.state == .possible, recognizer.touches.count == max(fingers, 1) else { break }
                let latest = recognizer.touches.compactMap { touches[$0]?.downTime }.max() ?? now
                if now - latest >= max(duration, 0) {
                    recognizer.reading.position = middle(of: recognizer)
                    recognizers[key] = recognizer
                    begin(key)
                    continue
                }
            case .tap:
                guard recognizer.state == .possible else { break }
                if recognizer.ready { break }
                if let first = recognizer.touches.compactMap({ touches[$0]?.downTime }).min() {
                    // Held too long to be a tap.
                    if now - first >= GestureMetrics.longPressDelay { recognizer.state = .failed }
                } else if recognizer.deferred {
                    if !isWaitedFor(by: recognizer) {
                        recognizers[key] = recognizer
                        recognizeTap(key)
                        continue
                    }
                } else if recognizer.tapsDone > 0, now - recognizer.lastTapTime > GestureMetrics.doubleTapInterval {
                    recognizer.state = .failed
                }
            case .pan where recognizer.state == .active:
                if let velocity = speed(of: recognizer) { recognizer.reading.velocity = velocity }
            case .pinch where recognizer.state == .active, .rotation where recognizer.state == .active:
                if dt > 0 {
                    let scaling = (recognizer.reading.scale - recognizer.lastScale) / dt
                    let turning = (recognizer.reading.rotation - recognizer.lastRotation) / dt
                    recognizer.reading.scaleVelocity = (recognizer.reading.scaleVelocity * 0.5 + scaling * 0.5).clampedFinite
                    recognizer.reading.rotationVelocity = (recognizer.reading.rotationVelocity * 0.5 + turning * 0.5).clampedFinite
                }
                recognizer.lastScale = recognizer.reading.scale
                recognizer.lastRotation = recognizer.reading.rotation
            case .touch where recognizer.state == .active,
                 .origamiTouch where recognizer.state == .active:
                if let id = recognizer.touches.first, let touch = touches[id] {
                    recognizer.reading.velocity = touch.velocity
                }
            default:
                break
            }
            if previousState != .failed, recognizer.state == .failed { emit(.failed, recognizer) }
            recognizers[key] = recognizer
        }
        for key in order {
            guard let recognizer = recognizers[key], recognizer.state == .possible, recognizer.ready else { continue }
            if case .tap = recognizer.kind {
                switch dependencyStatus(recognizer) {
                case .failed:
                    recognizeTap(key)
                case .recognized, .cycle:
                    emit(.failed, recognizer)
                    recognizers[key]?.state = .failed
                    recognizers[key]?.ready = false
                    recognizers[key]?.deferred = false
                case .waiting: break
                }
            } else {
                _ = begin(key)
            }
        }
    }

    /// The host has renumbered its owners (a document was edited while fingers were down):
    /// each recognizer goes on under its new number, and one whose owner is gone is
    /// dropped, its gesture with it.
    public mutating func renumberOwners(_ new: (Int) -> Int?) {
        var renamed: [Key: Recognizer] = [:]
        var kept: [Key] = []
        var taps: [Key: Double] = [:]
        for key in order {
            guard let recognizer = recognizers[key], let owner = new(key.owner) else { continue }
            let moved = Key(owner: owner, hit: key.hit)
            guard renamed[moved] == nil else { continue }
            var copy = recognizer
            copy.key = moved
            renamed[moved] = copy
            kept.append(moved)
        }
        for (key, time) in lastTaps {
            if let owner = new(key.owner) { taps[Key(owner: owner, hit: key.hit)] = time }
        }
        var held: [Key: Parked] = [:]
        for (key, fingers) in parked {
            if let owner = new(key.owner) { held[Key(owner: owner, hit: key.hit)] = fingers }
        }
        recognizers = renamed
        order = kept
        lastTaps = taps
        parked = held
    }

    /// Forgets everything, as when the prototype restarts.
    public mutating func reset() {
        let callback = trace
        self = GestureArena()
        trace = callback
    }

    // MARK: Touches

    /// A finger came down. `candidates` are the recognizers it could mean, the deepest
    /// view's first.
    public mutating func begin(id: Int, at point: Point2, time now: Double, candidates: [Candidate]) {
        settle()
        if touches[id]?.isDown == true { cancel(id: id) }
        var touch = TouchPoint(id: id, start: point, current: point, previous: point, sampled: now, downTime: now)
        touch.isTracked = !candidates.isEmpty
        touches[id] = touch

        for (depth, candidate) in candidates.enumerated() {
            let key = Key(owner: candidate.owner, hit: candidate.hit)
            // It follows this finger now, not one it was kept from while turned off.
            parked[key] = nil
            var recognizer = recognizers[key] ?? Recognizer(key: key, kind: candidate.kind, depth: depth)
            let finished = recognizer.state == .ended || recognizer.state == .failed
            if finished, recognizer.touches.isEmpty || recognizer.indirect {
                // Everything it followed has lifted: it starts over. What it reported in
                // this frame (a tap, an end) is still to be read.
                var reading = recognizer.reading
                reading.isActive = false
                recognizer = Recognizer(key: key, kind: candidate.kind, depth: depth)
                recognizer.reading = reading
            }
            if recognizers[key] == nil || !order.contains(key) { insert(key, depth: depth) }
            // Its settings are read afresh while it has not made up its mind.
            if recognizer.state == .possible {
                recognizer.kind = candidate.kind
                recognizer.identity = candidate.identity
                recognizer.coordination = candidate.coordination
                recognizer.enclosing = candidate.enclosing
            }
            recognizer.lastTouch = id
            let previousState = recognizer.state
            add(id, to: &recognizer, at: now)
            recognizers[key] = recognizer
            if previousState != .active, recognizer.state == .active { emit(.began, recognizer) }
            if previousState != .failed, recognizer.state == .failed { emit(.failed, recognizer) }
        }

        // Stop the coast at once. An imported Interaction keeps the press until a drag.
        for key in order {
            if let recognizer = recognizers[key], recognizer.state == .possible, recognizer.touches == [id],
               case let .scroll(horizontal, moving: true) = recognizer.kind {
                recognizers[key]?.base = point
                recognizers[key]?.caught = candidates.contains { candidate in
                    if candidate.kind == .origamiTouch { return true }
                    guard recognizer.coordination.scrollThreshold != nil, candidate.coordination.scrollThreshold != nil,
                          case let .scroll(other, _) = candidate.kind else { return false }
                    return other != horizontal
                }
                begin(key)
                break
            }
        }
        // So is a Pan whose motion is still moving: the finger holds it where it lands.
        for key in order {
            guard var pan = recognizers[key], pan.state == .possible, pan.coordination.moving, pan.touches.contains(id),
                  case let .pan(_, least, most) = pan.kind,
                  pan.touches.count >= max(least, 1), most <= 0 || pan.touches.count <= most else { continue }
            pan.origin = middle(of: pan)
            pan.base = pan.origin
            pan.carried = .zero
            pan.lockedHorizontal = nil
            pan.caught = true
            pan.reading.translation = .zero
            pan.reading.position = pan.origin
            pan.reading.velocity = .zero
            recognizers[key] = pan
            // One that waits for another to fail is caught once it may begin.
            if !begin(key), recognizers[key]?.ready != true { recognizers[key]?.caught = false }
        }
        // Two fingers on something that listens for two are not a scroll.
        for key in order {
            guard let recognizer = recognizers[key], recognizer.state == .possible, case .scroll = recognizer.kind,
                  let first = recognizer.touches.first, first != id else { continue }
            let takesTwo = recognizers.values.contains { other in
                other.state == .possible && other.touches.contains(first) && other.touches.contains(id) && {
                    switch other.kind {
                    case .pinch, .rotation: true
                    case let .pan(_, _, most): most != 1
                    default: false
                    }
                }()
            }
            if takesTwo { recognizers[key]?.state = .failed }
        }
    }

    /// A finger that is down presses this hard now. It changes no gesture: a raw touch
    /// reports it while it follows the finger.
    public mutating func press(id: Int, force: Double) {
        guard touches[id]?.isDown == true else { return }
        touches[id]?.force = force
    }

    /// A finger moved. Fingers that move in the same moment are looked at together, at
    /// the next `settle`, so two fingers spreading are a pinch and never, for an instant,
    /// one finger dragging.
    public mutating func move(id: Int, to point: Point2) {
        guard var touch = touches[id], touch.isDown else { return }
        touch.current = point
        touch.travelled = max(touch.travelled, (point - touch.start).length.clampedFinite)
        touches[id] = touch
        moved.insert(id)
    }

    /// Lets the recognizers see where the fingers have moved to. `canScroll` says whether
    /// the scroll view a recognizer stands for can still move its content the way a finger
    /// travelling `along` (points along its axis) would take it. Whatever else happens to
    /// a touch settles the moves before it first.
    public mutating func settle(canScroll: (_ key: Key, _ along: Double) -> Bool = { _, _ in true }) {
        guard !moved.isEmpty else { return }
        let ids = moved
        moved = []
        func left(_ recognizer: Recognizer) -> Bool {
            recognizer.touches.contains { ids.contains($0) && (touches[$0]?.travelled ?? 0) > GestureMetrics.tapSlop }
        }

        for key in order {
            guard var recognizer = recognizers[key], recognizer.touches.contains(where: ids.contains) else { continue }
            let leftSlop = left(recognizer)
            switch recognizer.kind {
            case .touch, .origamiTouch:
                guard recognizer.state == .active, let id = recognizer.touches.first, ids.contains(id),
                      let touch = touches[id] else { continue }
                recognizer.reading.translation = finite(touch.current - touch.start)
                recognizer.reading.position = touch.current
                recognizer.reading.receivedTouchPosition = recognizer.kind == .origamiTouch
            case .tap:
                if recognizer.state == .possible, leftSlop {
                    emit(.failed, recognizer)
                    recognizer.state = .failed
                }
            case .longPress:
                if recognizer.state == .possible, leftSlop {
                    emit(.failed, recognizer)
                    recognizer.state = .failed
                }
                if recognizer.state == .active { recognizer.reading.position = middle(of: recognizer) }
            case .swipe:
                break
            case let .pan(direction, least, most):
                let center = middle(of: recognizer)
                if recognizer.state == .active {
                    if recognizer.caught {
                        let travel = center - recognizer.origin
                        if travel.length > GestureMetrics.tapSlop {
                            recognizer.caught = false
                            let sideways = abs(travel.x) >= abs(travel.y)
                            if (direction == .horizontal && !sideways) || (direction == .vertical && sideways) {
                                // Caught, then dragged the way it does not go: it lets go where
                                // it was held, and the drag is left to what else it could mean.
                                finish(&recognizer)
                                recognizer.reading.velocity = .zero
                                recognizers[key] = recognizer
                                continue
                            }
                            recognizer.lockedHorizontal = recognizer.coordination.directionalLock ? sideways : nil
                            recognizers[key] = recognizer
                            failOthers(than: key)
                        }
                    }
                    if recognizer.coordination.handoff, !recognizer.caught, let id = recognizer.touches.first,
                       let touch = touches[id] {
                        let delta = touch.current - touch.previous
                        if let next = order.first(where: { other in
                            // Out to a scroll view it is in; never into one inside it.
                            guard let rival = recognizers[other], rival.state == .possible, rival.touches.contains(id),
                                  case let .scroll(horizontal, _) = rival.kind,
                                  recognizer.enclosing.contains(other.hit.layer) else { return false }
                            let along = horizontal ? delta.x : delta.y
                            let across = horizontal ? delta.y : delta.x
                            return abs(along) > abs(across) && canScroll(other, along)
                        }), hand(&recognizer, from: key, to: next, touch: touch) {
                            continue
                        }
                    }
                    var translation = finite(recognizer.carried + (center - recognizer.base))
                    if let horizontal = recognizer.lockedHorizontal {
                        if horizontal { translation.y = 0 } else { translation.x = 0 }
                    }
                    recognizer.reading.translation = translation
                    recognizer.reading.position = center
                } else if recognizer.state == .possible {
                    let count = recognizer.touches.count
                    guard count >= max(least, 1), most <= 0 || count <= most else { break }
                    let travel = center - recognizer.origin
                    guard travel.length > GestureMetrics.tapSlop else { break }
                    let sideways = abs(travel.x) >= abs(travel.y)
                    if (direction == .horizontal && !sideways) || (direction == .vertical && sideways) {
                        emit(.failed, recognizer)
                        recognizer.state = .failed
                        break
                    }
                    // Measured from where it left the slop, so nothing jumps.
                    recognizer.base = slopBoundary(from: recognizer.origin, travel: travel)
                    recognizer.carried = .zero
                    recognizer.lockedHorizontal = recognizer.coordination.directionalLock ? sideways : nil
                    var translation = finite(center - recognizer.base)
                    if recognizer.coordination.directionalLock {
                        if sideways { translation.y = 0 } else { translation.x = 0 }
                    }
                    recognizer.reading.translation = translation
                    recognizer.reading.position = center
                    recognizer.reading.velocity = .zero
                    recognizers[key] = recognizer
                    begin(key)
                    continue
                }
            case .pinch, .rotation:
                guard recognizer.touches.count == 2, !recognizer.indirect else { break }
                let (spread, angle) = arms(of: recognizer)
                turn(&recognizer, to: angle, spread: spread)
                let center = middle(of: recognizer)
                if recognizer.state == .possible {
                    if recognizer.kind == .pinch {
                        let change = spread - recognizer.originSpread
                        if abs(change) > GestureMetrics.pinchSlop {
                            recognizer.baseSpread = max(recognizer.originSpread + (change > 0 ? 1 : -1) * GestureMetrics.pinchSlop, 1)
                            if !recognizer.coordination.beginsOnTurn { recognizer.baseTurn = recognizer.turned }
                        } else {
                            // A turn alone begins it, its Scale counting from where the fingers were.
                            guard recognizer.coordination.beginsOnTurn, abs(recognizer.turned) > GestureMetrics.rotationSlop
                            else { break }
                            recognizer.baseSpread = max(recognizer.originSpread, 1)
                        }
                    } else {
                        guard abs(recognizer.turned) > GestureMetrics.rotationSlop else { break }
                        recognizer.baseTurn = (recognizer.turned > 0 ? 1 : -1) * GestureMetrics.rotationSlop
                    }
                    measure(&recognizer, spread: spread, center: center)
                    recognizer.lastScale = 1
                    recognizer.lastRotation = 0
                    recognizer.reading.scaleVelocity = 0
                    recognizer.reading.rotationVelocity = 0
                    recognizers[key] = recognizer
                    begin(key)
                    continue
                } else if recognizer.state == .active {
                    measure(&recognizer, spread: spread, center: center)
                }
            case let .scroll(horizontal, _):
                guard let id = recognizer.touches.first, ids.contains(id), let touch = touches[id] else { continue }
                if recognizer.state == .active {
                    if recognizer.caught, recognizer.canBeginScroll(touch) {
                        recognizer.caught = false
                        let travel = touch.current - touch.start
                        if recognizer.coordination.scrollThreshold != nil, horizontal != (abs(travel.x) > abs(travel.y)) {
                            let choices = scrollChoices(for: touch, sampledOnly: true, canScroll: canScroll)
                            if let next = choices.able ?? choices.along, recognizers[next]?.canBeginScroll(touch) == true {
                                // Unlike an edge handoff, this is the first drag sample.
                                // Keep the pending history and count the crossing frame.
                                recognizer.state = .holdingCoast
                                recognizers[key] = recognizer
                                recognizers[next]?.base = touch.previous
                                if begin(next) { continue }
                                recognizer.state = .active
                            }
                        }
                        recognizers[key] = recognizer
                        failOthers(than: key)
                        takeOverScroll(recognizer)
                    }
                    if recognizer.coordination.handoff {
                        let delta = touch.current - touch.previous
                        let along = horizontal ? delta.x : delta.y
                        if along != 0, !canScroll(key, along),
                           let next = order.first(where: { other in
                               guard let rival = recognizers[other], rival.state == .possible,
                                     rival.touches.contains(id) else { return false }
                               switch rival.kind {
                               case let .scroll(horizontal, _):
                                   let along = horizontal ? delta.x : delta.y
                                   let across = horizontal ? delta.y : delta.x
                                   return along != 0 && abs(along) >= abs(across) && canScroll(other, along)
                               case .pan:
                                   // A Pan around it carries on where it can go no further: a
                                   // sheet dragged on by the list inside it.
                                   return recognizer.enclosing.contains(other.hit.layer) && accepts(rival, delta)
                               default:
                                   return false
                               }
                           }), hand(&recognizer, from: key, to: next, touch: touch) {
                            continue
                        }
                    }
                    recognizer.reading.translation = finite(touch.current - recognizer.base)
                    recognizer.reading.position = touch.current
                } else if recognizer.state == .possible, recognizer.canBeginScroll(touch) {
                    if recognizers.values.contains(where: {
                        $0.state == .active && ($0.coordination.handoff || $0.caught) && shares($0, recognizer)
                    }) { break }
                    // Settled here, at the innermost scroll view's turn: what is inside it
                    // has had its chance, and what is around it has not.
                    decideScroll(for: touch, canScroll: canScroll)
                    continue
                }
            }
            recognizers[key] = recognizer
        }
    }

    /// A finger lifted. Returns it as it was, so the host can tell a tap from a drag.
    @discardableResult
    public mutating func end(id: Int, at point: Point2, time now: Double) -> TouchPoint? {
        settle()
        guard var touch = touches[id], touch.isDown else { return nil }
        touch.current = point
        touch.travelled = max(touch.travelled, (point - touch.start).length.clampedFinite)
        // The last stretch before it lifted counts toward the speed it was let go at. Lifted
        // where it last was measured, it tells nothing new: the frames it was held still
        // have already slowed it.
        if touch.current != touch.previous { measureSpeed(of: &touch, at: now) }
        touch.isDown = false
        touches[id] = touch

        for key in order {
            guard var recognizer = recognizers[key], recognizer.touches.contains(id) else { continue }
            let previousState = recognizer.state
            let left = recognizer.touches.filter { $0 != id }
            switch recognizer.kind {
            case .touch, .origamiTouch:
                guard recognizer.touches.first == id, recognizer.state == .active else { break }
                recognizer.state = .ended
                recognizer.reading.isActive = false
                recognizer.reading.translation = finite(point - touch.start)
                recognizer.reading.position = point
                recognizer.reading.velocity = touch.velocity
                let tapped = recognizer.kind == .origamiTouch
                    ? !touch.wasTaken && touch.travelled <= GestureMetrics.origamiTapSlop
                    : touch.isTap
                if tapped {
                    recognizer.reading.tapped = true
                    if let last = lastTaps[key], now - last <= GestureMetrics.doubleTapInterval {
                        recognizer.reading.doubleTapped = true
                        lastTaps[key] = nil
                    } else {
                        lastTaps[key] = now
                    }
                }
            case let .tap(taps, fingers):
                guard recognizer.state == .possible else { break }
                if touch.travelled > GestureMetrics.tapSlop || touch.heldLong {
                    recognizer.state = .failed
                } else if left.isEmpty {
                    if recognizer.fingersThisTap != max(fingers, 1) {
                        recognizer.state = .failed
                    } else {
                        recognizer.tapsDone += 1
                        recognizer.fingersThisTap = 0
                        recognizer.lastTapTime = now
                        recognizer.reading.position = point
                        if recognizer.tapsDone >= max(taps, 1) {
                            recognizer.touches = left
                            if recognizer.coordination.requireFailure != nil && dependencyStatus(recognizer) != .failed {
                                recognizer.deferred = true
                                recognizer.ready = true
                                recognizers[key] = recognizer
                            } else if isWaitedFor(by: recognizer) {
                                recognizer.deferred = true
                                recognizers[key] = recognizer
                            } else {
                                recognizers[key] = recognizer
                                recognizeTap(key, touch: id)
                            }
                            continue
                        }
                    }
                }
            case .longPress:
                if recognizer.state == .active {
                    finish(&recognizer)
                } else if recognizer.state == .possible {
                    recognizer.state = .failed
                }
            case let .pan(_, least, _):
                if recognizer.state == .active {
                    // Where it lifted is the last place it went.
                    let center = middle(of: recognizer)
                    var translation = finite(recognizer.carried + (center - recognizer.base))
                    if let horizontal = recognizer.lockedHorizontal {
                        if horizontal { translation.y = 0 } else { translation.x = 0 }
                    }
                    recognizer.reading.translation = translation
                    recognizer.reading.position = center
                    if let velocity = speed(of: recognizer) { recognizer.reading.velocity = velocity }
                    if left.count < max(least, 1) {
                        finish(&recognizer)
                    } else {
                        // The fingers that stay carry on from here.
                        recognizer.carried = recognizer.reading.translation
                        recognizer.base = middle(of: left)
                        recognizer.reading.position = recognizer.base
                    }
                } else if recognizer.state == .possible {
                    if left.isEmpty { recognizer.state = .failed } else { recognizer.origin = middle(of: left) }
                }
            case .pinch, .rotation:
                if recognizer.state == .active {
                    if recognizer.touches.count == 2, !recognizer.indirect {
                        let (spread, angle) = arms(of: recognizer)
                        turn(&recognizer, to: angle, spread: spread)
                        measure(&recognizer, spread: spread, center: middle(of: recognizer))
                    }
                    finish(&recognizer)
                } else if recognizer.state == .possible, left.isEmpty {
                    recognizer.state = .failed
                }
            case let .swipe(fingers):
                guard recognizer.state == .possible else { break }
                let travel = point - touch.start
                if recognizer.mostFingers == max(fingers, 1), travel.length >= GestureMetrics.swipeDistance,
                   touch.velocity.length >= GestureMetrics.swipeSpeed, !isBlocked(recognizer) {
                    recognizer.reading.swipe = abs(travel.x) >= abs(travel.y)
                        ? (travel.x < 0 ? .left : .right) : (travel.y < 0 ? .up : .down)
                    recognizer.reading.recognized = true
                    recognizer.reading.position = point
                    recognizer.state = .ended
                    recognizers[key] = recognizer
                    emit(.began, recognizer)
                    failOthers(than: key)
                    recognizer = recognizers[key] ?? recognizer
                } else {
                    recognizer.state = .failed
                }
            case .scroll:
                guard recognizer.touches.first == id else { break }
                if recognizer.state == .holdingCoast {
                    recognizer.reading.resetScrollSamples = true
                    finish(&recognizer)
                } else if recognizer.state == .active {
                    recognizer.reading.translation = finite(point - recognizer.base)
                    finish(&recognizer)
                } else if recognizer.state == .possible {
                    recognizer.state = .failed
                }
            }
            if previousState != .failed, recognizer.state == .failed { emit(.failed, recognizer) }
            recognizer.touches = left
            recognizers[key] = recognizer
        }
        return touch
    }

    /// Disabling an imported Interaction forgets only that copy, not the finger
    /// its ancestors and other listeners may still be following.
    mutating func disableInteraction(owner: Int, hit: Hit) {
        let key = Key(owner: owner, hit: hit)
        lastTaps[key] = nil
        guard let recognizer = recognizers.removeValue(forKey: key) else { return }
        if recognizer.state == .active { emit(.cancelled, recognizer) }
        order.removeAll { $0 == key }
    }

    /// A finger a turned-off imported Drag's copy would take back once turned on again.
    private struct Parked: Sendable {
        /// In the order they came down or were let go.
        var touches: [Int]
        var identity: UUID?
        var coordination: Coordination
        var depth: Int
    }

    /// Turning off an imported Drag's copy lets go of its finger, as `disableInteraction`
    /// does. Origami's Gesture, which the Drag follows its finger with, forgets the touch
    /// (`GesturePatch.cpp`: `isDirtyAtLoopIndex(Enable)` clears its state) but takes it
    /// again when turned on while it is still down, as the touch still names the layer it
    /// came down on (`Touch::doesHit`), so the finger is kept for `resumeInteraction`.
    mutating func suspendInteraction(owner: Int, hit: Hit) {
        let key = Key(owner: owner, hit: hit)
        if let recognizer = recognizers[key], recognizer.kind == .origamiTouch, recognizer.state == .active,
           let id = recognizer.touches.first, let touch = touches[id], touch.isDown, !touch.wasTaken {
            var held = parked[key] ?? Parked(touches: [], identity: recognizer.identity,
                                             coordination: recognizer.coordination, depth: recognizer.depth)
            if !held.touches.contains(id) { held.touches.append(id) }
            parked[key] = held
        }
        disableInteraction(owner: owner, hit: hit)
    }

    /// A finger came down on the layers of turned-off imported Drags' copies (`candidates`,
    /// the deepest view's first): none of them takes it now, and each may once turned on.
    mutating func park(id: Int, candidates: [Candidate]) {
        guard touches[id]?.isDown == true else { return }
        for (depth, candidate) in candidates.enumerated() {
            let key = Key(owner: candidate.owner, hit: candidate.hit)
            var held = parked[key] ?? Parked(touches: [], identity: candidate.identity,
                                             coordination: candidate.coordination, depth: depth)
            if !held.touches.contains(id) { held.touches.append(id) }
            parked[key] = held
        }
    }

    /// An imported Drag's copy turned on with no finger: it takes the first finger still
    /// down, in touch-down order, that it was kept from, as Origami's Gesture takes the
    /// first touch whose layers include its own. It follows that finger from where it is
    /// now. Returns whether it took one.
    mutating func resumeInteraction(owner: Int, hit: Hit) -> Bool {
        guard !parked.isEmpty else { return false }
        let key = Key(owner: owner, hit: hit)
        guard recognizers[key] == nil, let held = parked.removeValue(forKey: key) else { return false }
        var waiting: TouchPoint?
        for id in held.touches {
            guard let touch = touches[id], touch.isDown, !touch.wasTaken else { continue }
            if waiting.map({ touch.downTime < $0.downTime }) ?? true { waiting = touch }
        }
        guard let touch = waiting else { return false }
        var recognizer = Recognizer(key: key, kind: .origamiTouch, depth: held.depth)
        recognizer.identity = held.identity
        recognizer.coordination = held.coordination
        recognizer.lastTouch = touch.id
        recognizer.state = .active
        recognizer.touches = [touch.id]
        recognizer.reading.isActive = true
        recognizer.reading.translation = finite(touch.current - touch.start)
        recognizer.reading.position = touch.current
        recognizer.reading.receivedTouchPosition = true
        touches[touch.id]?.isTracked = true
        recognizers[key] = recognizer
        insert(key, depth: held.depth)
        emit(.began, recognizer)
        return true
    }

    /// A finger was taken away without lifting: the host lost it. Nothing it was doing
    /// counts as done.
    public mutating func cancel(id: Int) {
        settle()
        guard var touch = touches[id], touch.isDown else { return }
        touch.isDown = false
        touch.wasTaken = true
        touches[id] = touch
        for key in order {
            guard var recognizer = recognizers[key], recognizer.touches.contains(id) else { continue }
            if recognizer.state == .active || recognizer.state == .holdingCoast {
                emit(.cancelled, recognizer)
                finish(&recognizer)
                // Nothing to throw with: what it drives settles from where it is.
                if case .pan = recognizer.kind { recognizer.reading.velocity = .zero }
                if recognizer.coordination.scrollThreshold != nil { recognizer.reading.resetScrollSamples = true }
            } else if recognizer.state == .possible {
                emit(.failed, recognizer)
                recognizer.state = .failed
            }
            recognizer.touches.removeAll { $0 == id }
            recognizers[key] = recognizer
        }
    }

    // MARK: A pinch the host recognized

    /// A pinch the host has already recognized, as a trackpad's: `candidates` are the
    /// Pinch and Rotation recognizers of the view under it.
    public mutating func indirectBegan(at point: Point2, candidates: [Candidate]) {
        indirectEnded()
        for (depth, candidate) in candidates.enumerated() {
            let key = Key(owner: candidate.owner, hit: candidate.hit)
            // Touches that could have meant something else on this view no longer do.
            for other in order where other != key {
                guard let rival = recognizers[other], rival.key.hit == key.hit, !rival.kind.isRawTouch,
                      rival.state == .possible, !candidates.contains(where: { $0.owner == other.owner && $0.hit == other.hit })
                else { continue }
                recognizers[other]?.state = .failed
            }
            var recognizer = Recognizer(key: key, kind: candidate.kind, depth: depth)
            recognizer.indirect = true
            recognizer.state = .active
            recognizer.reading.isActive = true
            recognizer.reading.began = true
            recognizer.reading.position = point
            recognizer.identity = candidate.identity
            recognizer.coordination = candidate.coordination
            if recognizers[key] == nil || !order.contains(key) { insert(key, depth: depth) }
            recognizers[key] = recognizer
        }
    }

    /// How far the host's pinch has spread (1 is where it started) and turned, in degrees.
    public mutating func indirectChanged(scale: Double, rotation: Double) {
        for key in order {
            guard var recognizer = recognizers[key], recognizer.indirect, recognizer.state == .active else { continue }
            recognizer.reading.scale = scale.clampedFinite
            recognizer.reading.rotation = rotation.clampedFinite
            recognizers[key] = recognizer
        }
    }

    public mutating func indirectEnded() {
        for key in order {
            guard var recognizer = recognizers[key], recognizer.indirect, recognizer.state == .active else { continue }
            finish(&recognizer)
            recognizers[key] = recognizer
        }
    }

    // MARK: Rules

    private mutating func insert(_ key: Key, depth: Int) {
        order.removeAll { $0 == key }
        let index = order.firstIndex { (recognizers[$0]?.depth ?? 0) > depth } ?? order.count
        order.insert(key, at: index)
    }

    private mutating func add(_ id: Int, to recognizer: inout Recognizer, at now: Double) {
        guard let touch = touches[id] else { return }
        switch recognizer.kind {
        case .touch, .origamiTouch:
            // The first finger only.
            guard recognizer.touches.isEmpty else { return }
            recognizer.state = .active
            recognizer.reading.isActive = true
            recognizer.reading.translation = .zero
            recognizer.reading.position = touch.start
            recognizer.reading.velocity = .zero
            recognizer.touches = [id]
            recognizer.reading.receivedTouchPosition = recognizer.kind == .origamiTouch
        case let .tap(_, fingers):
            guard recognizer.state == .possible else { recognizer.touches.append(id); return }
            // It has its taps and waits to hear whether they were the start of more.
            if recognizer.deferred { return }
            if recognizer.tapsDone > 0, recognizer.touches.isEmpty,
               now - recognizer.lastTapTime > GestureMetrics.doubleTapInterval {
                recognizer.tapsDone = 0
            }
            recognizer.touches.append(id)
            recognizer.fingersThisTap = max(recognizer.fingersThisTap, recognizer.touches.count)
            if recognizer.fingersThisTap > max(fingers, 1) { recognizer.state = .failed }
        case let .longPress(_, fingers):
            recognizer.touches.append(id)
            if recognizer.state == .possible, recognizer.touches.count > max(fingers, 1) { recognizer.state = .failed }
        case let .pan(_, _, most):
            if recognizer.state == .active {
                // One more finger joins a pan that has room for it; the middle moves, the pan does not.
                guard most <= 0 || recognizer.touches.count < most else { return }
                recognizer.carried = recognizer.reading.translation
                recognizer.touches.append(id)
                recognizer.base = middle(of: recognizer)
            } else {
                recognizer.touches.append(id)
                recognizer.origin = middle(of: recognizer)
                if recognizer.state == .possible, most > 0, recognizer.touches.count > most { recognizer.state = .failed }
            }
        case .pinch, .rotation:
            guard recognizer.touches.count < 2, !recognizer.indirect else { return }
            recognizer.touches.append(id)
            if recognizer.touches.count == 2 {
                let (spread, angle) = arms(of: recognizer)
                recognizer.originSpread = spread
                recognizer.lastAngle = angle
                recognizer.turned = 0
                recognizer.turning = false
            }
        case .swipe:
            recognizer.touches.append(id)
            recognizer.mostFingers = max(recognizer.mostFingers, recognizer.touches.count)
        case .scroll:
            // One finger.
            guard recognizer.touches.isEmpty else { return }
            recognizer.touches = [id]
            if recognizer.coordination.scrollThreshold != nil { recognizer.reading.resetScrollSamples = true }
        }
    }

    private func middle(of recognizer: Recognizer) -> Point2 { middle(of: recognizer.touches) }

    private func middle(of ids: [Int]) -> Point2 {
        average(ids.compactMap { touches[$0]?.current })
    }

    private func finite(_ point: Point2) -> Point2 {
        Point2(x: point.x.clampedFinite, y: point.y.clampedFinite)
    }

    /// Measures how fast a finger moves, from where it was last measured. With no time
    /// gone by, nothing is measured and the move counts toward the next measurement.
    private func measureSpeed(of touch: inout TouchPoint, at now: Double) {
        let elapsed = now - touch.sampled
        guard elapsed > 0, elapsed.isFinite else { return }
        // A far move over a tiny step is faster than a Double holds.
        let raw = (touch.current - touch.previous) * (1 / elapsed)
        let weight = 1 - exp(-elapsed / GestureArena.speedSmoothing)
        touch.velocity = finite(touch.velocity * (1 - weight) + raw * weight)
        touch.previous = touch.current
        touch.sampled = now
    }

    /// The speed of the fingers a Pan follows, along the axis it is locked to; nil with no
    /// finger to measure.
    private func speed(of recognizer: Recognizer) -> Point2? {
        let speeds = recognizer.touches.compactMap { touches[$0]?.velocity }
        guard !speeds.isEmpty else { return nil }
        var velocity = average(speeds)
        if let horizontal = recognizer.lockedHorizontal {
            if horizontal { velocity.y = 0 } else { velocity.x = 0 }
        }
        return velocity
    }

    /// Whether a Pan that has not begun would follow fingers moving `travel`: by its
    /// direction, and by how many fingers it has.
    private func accepts(_ pan: Recognizer, _ travel: Point2) -> Bool {
        guard case let .pan(direction, least, most) = pan.kind, travel.x != 0 || travel.y != 0 else { return false }
        let count = pan.touches.count
        guard count >= max(least, 1), most <= 0 || count <= most else { return false }
        let sideways = abs(travel.x) >= abs(travel.y)
        switch direction {
        case .any: return true
        case .horizontal: return sideways
        case .vertical: return !sideways
        }
    }

    /// Hands a touch from a gesture under way to one waiting on it, at a boundary: the one
    /// that had it ends, and the other carries on from where the finger was when the first
    /// last moved anything, so nothing jumps and this frame's move is not lost. When the
    /// other cannot begin, the first keeps the touch.
    private mutating func hand(_ recognizer: inout Recognizer, from key: Key, to next: Key, touch: TouchPoint) -> Bool {
        guard var taker = recognizers[next] else { return false }
        let held = recognizer
        finish(&recognizer)
        recognizers[key] = recognizer
        if case .pan = taker.kind {
            let delta = touch.current - touch.previous
            let center = middle(of: taker)
            taker.base = finite(center - delta)
            taker.origin = taker.base
            taker.carried = .zero
            taker.lockedHorizontal = taker.coordination.directionalLock ? abs(delta.x) >= abs(delta.y) : nil
            var translation = finite(center - taker.base)
            if let horizontal = taker.lockedHorizontal {
                if horizontal { translation.y = 0 } else { translation.x = 0 }
            }
            taker.reading.translation = translation
            taker.reading.position = center
            taker.reading.velocity = speed(of: taker) ?? .zero
        } else {
            taker.base = touch.current
            if taker.coordination.scrollThreshold != nil { taker.reading.resetScrollSamples = true }
        }
        recognizers[next] = taker
        if begin(next) {
            recognizer.reading.handedOff = true
            recognizers[key] = recognizer
            emit(.handoff, recognizer, destination: recognizers[next]?.identity)
            return true
        }
        recognizer = held
        recognizers[key] = held
        return false
    }

    private func average(_ points: [Point2]) -> Point2 {
        guard !points.isEmpty else { return .zero }
        let weight = 1 / Double(points.count)
        return finite(points.reduce(.zero) { $0 + $1 * weight })
    }

    private func slopBoundary(from origin: Point2, travel: Point2) -> Point2 {
        let length = travel.length
        guard length.isFinite else { return origin }
        return finite(origin + travel * (GestureMetrics.tapSlop / max(length, GestureMetrics.tapSlop)))
    }

    /// How far apart a recognizer's two fingers are, and the angle from the first to the second.
    private func arms(of recognizer: Recognizer) -> (spread: Double, angle: Double) {
        guard recognizer.touches.count == 2, let first = touches[recognizer.touches[0]],
              let second = touches[recognizer.touches[1]] else { return (1, 0) }
        let arm = second.current - first.current
        return (max(arm.length, 1), atan2(arm.y, arm.x))
    }

    /// Counts how far two fingers have turned, past half and full turns.
    private func turn(_ recognizer: inout Recognizer, to angle: Double, spread: Double) {
        // Too close together to say which way they point.
        guard spread > 1 else { return }
        var turn = angle - recognizer.lastAngle
        if turn > .pi { turn -= 2 * .pi }
        if turn < -.pi { turn += 2 * .pi }
        recognizer.turned += turn * 180 / .pi
        recognizer.lastAngle = angle
    }

    private func measure(_ recognizer: inout Recognizer, spread: Double, center: Point2) {
        if recognizer.kind == .pinch {
            recognizer.reading.scale = (spread / max(recognizer.baseSpread, 1)).clampedFinite
        }
        if recognizer.kind == .pinch, recognizer.coordination.beginsOnTurn {
            if !recognizer.turning, abs(recognizer.turned) > GestureMetrics.rotationSlop {
                recognizer.turning = true
                recognizer.baseTurn = (recognizer.turned > 0 ? 1 : -1) * GestureMetrics.rotationSlop
            }
            recognizer.reading.rotation = recognizer.turning ? recognizer.turned - recognizer.baseTurn : 0
            recognizer.reading.position = center
            return
        }
        recognizer.reading.rotation = recognizer.turned - recognizer.baseTurn
        recognizer.reading.position = center
    }

    private func finish(_ recognizer: inout Recognizer) {
        recognizer.state = .ended
        recognizer.reading.isActive = false
        recognizer.reading.ended = true
    }

    /// Pan, Pinch and Rotation on one view go together.
    private func goTogether(_ a: Recognizer, _ b: Recognizer) -> Bool {
        if !a.coordination.simultaneousGroup.isEmpty,
           a.coordination.simultaneousGroup == b.coordination.simultaneousGroup { return true }
        return a.key.hit == b.key.hit && a.isContinuous && b.isContinuous
    }

    private func shares(_ a: Recognizer, _ b: Recognizer) -> Bool {
        a.touches.contains { b.touches.contains($0) }
    }

    /// Whether a gesture already under way on its touches keeps this one from beginning.
    private func isBlocked(_ recognizer: Recognizer) -> Bool {
        recognizers.values.contains { other in
            other.key != recognizer.key && !other.kind.isRawTouch && other.state == .active && !other.indirect
                && shares(other, recognizer) && !goTogether(other, recognizer)
        }
    }

    /// Fails every recognizer that was still deciding on the touches of the one that won.
    /// One caught moving fails only the discrete ones until it knows which way it goes.
    private mutating func failOthers(than key: Key) {
        guard let winner = recognizers[key] else { return }
        for other in order where other != key {
            guard let rival = recognizers[other], !rival.kind.isRawTouch, rival.state == .possible,
                  shares(rival, winner), !goTogether(rival, winner) else { continue }
            if winner.caught, rival.isContinuous || rival.isScroll { continue }
            if winner.coordination.handoff {
                if rival.isScroll { continue }
                // A Pan around a scroll view waits for the scroll view to reach its end.
                if winner.isScroll, case .pan = rival.kind, winner.enclosing.contains(other.hit.layer) { continue }
            }
            emit(.failed, rival)
            recognizers[other]?.state = .failed
        }
    }

    private enum DependencyStatus { case failed, waiting, recognized, cycle }

    private func dependencyStatus(_ recognizer: Recognizer) -> DependencyStatus {
        var current = recognizer
        var visited: Set<Key> = [recognizer.key]
        var immediate: DependencyStatus = .failed
        while let required = current.coordination.requireFailure {
            guard let dependency = recognizers.values.first(where: {
                $0.identity == required && (shares($0, recognizer) ||
                    (recognizer.touches.isEmpty && $0.key.hit.instance == recognizer.key.hit.instance))
            }) else { break }
            if !visited.insert(dependency.key).inserted { return .cycle }
            if current.key == recognizer.key {
                switch dependency.state {
                case .possible: immediate = .waiting
                case .active, .holdingCoast, .ended: immediate = .recognized
                case .failed: immediate = .failed
                }
            }
            current = dependency
        }
        return immediate
    }

    /// A continuous gesture begins, unless one already has its touches.
    @discardableResult
    private mutating func begin(_ key: Key) -> Bool {
        guard var recognizer = recognizers[key] else { return false }
        switch dependencyStatus(recognizer) {
        case .waiting:
            recognizers[key]?.ready = true
            return false
        case .recognized, .cycle:
            emit(.failed, recognizer)
            recognizers[key]?.state = .failed
            return false
        case .failed: break
        }
        // A gesture under way that may yet let the touch go, or hand it on to this one,
        // keeps it waiting rather than failing it.
        if recognizers.values.contains(where: { other in
            guard other.key != key, other.state == .active, shares(other, recognizer), !goTogether(other, recognizer)
            else { return false }
            if other.caught { return true }
            guard case .pan = recognizer.kind else { return false }
            return other.isScroll && other.coordination.handoff && other.enclosing.contains(key.hit.layer)
        }) { return false }
        if isBlocked(recognizer) {
            emit(.failed, recognizer)
            recognizers[key]?.state = .failed
            return false
        }
        recognizer.state = .active
        recognizer.reading.isActive = true
        if recognizer.isScroll, let id = recognizer.touches.first, let touch = touches[id] {
            // Acquisition, catching a coast and handoff all seed the same first sample.
            recognizer.reading.scrollOrigin = touch.start
            recognizer.reading.position = touch.current
            recognizer.reading.translation = finite(touch.current - recognizer.base)
        }
        recognizer.reading.began = true
        recognizer.ready = false
        recognizers[key] = recognizer
        emit(.began, recognizer)
        failOthers(than: key)
        if recognizer.isScroll, !recognizer.caught { takeOverScroll(recognizer) }
        return true
    }

    private mutating func takeOverScroll(_ recognizer: Recognizer) {
        for id in recognizer.touches { touches[id]?.wasTaken = true }
        for other in order {
            guard var inside = recognizers[other], inside.kind.isRawTouch, inside.state == .active,
                  shares(inside, recognizer) else { continue }
            emit(.cancelled, inside)
            inside.state = .ended
            inside.reading.isActive = false
            recognizers[other] = inside
        }
    }

    /// Whether a tap with more taps on the same view could still happen.
    private func isWaitedFor(by recognizer: Recognizer) -> Bool {
        guard case let .tap(taps, fingers) = recognizer.kind else { return false }
        return recognizers.values.contains { other in
            guard other.key != recognizer.key, other.key.hit == recognizer.key.hit, other.state == .possible,
                  case let .tap(more, same) = other.kind else { return false }
            return more > taps && same == fingers && (other.tapsDone > 0 || !other.touches.isEmpty)
        }
    }

    private mutating func recognizeTap(_ key: Key, touch id: Int? = nil) {
        guard var recognizer = recognizers[key] else { return }
        // For the rule that the first wins, the finger that just lifted still counts.
        if let id { recognizer.touches.append(id) }
        recognizers[key] = recognizer
        failOthers(than: key)
        recognizer.touches.removeAll { $0 == id }
        recognizer.state = .ended
        recognizer.deferred = false
        recognizer.ready = false
        recognizer.reading.recognized = true
        recognizers[key] = recognizer
        emit(.began, recognizer)
        // A tap that was waiting on this one has its answer.
        for other in order where other != key {
            guard let waiting = recognizers[other], waiting.key.hit == key.hit, waiting.deferred else { continue }
            recognizers[other]?.state = .failed
            recognizers[other]?.deferred = false
        }
    }

    private func scrollChoices(
        for touch: TouchPoint, sampledOnly: Bool = false, canScroll: (Key, Double) -> Bool
    ) -> (first: Key?, along: Key?, able: Key?) {
        let travel = touch.current - touch.start
        let sideways = abs(travel.x) > abs(travel.y)
        let distance = (sideways ? travel.x : travel.y).clampedFinite
        var first: Key?, along: Key?, able: Key?
        for key in order {
            guard let scroll = recognizers[key], scroll.state == .possible, scroll.touches.first == touch.id,
                  !sampledOnly || scroll.coordination.scrollThreshold != nil,
                  case let .scroll(horizontal, _) = scroll.kind else { continue }
            if first == nil { first = key }
            guard horizontal == sideways else { continue }
            if along == nil { along = key }
            if canScroll(key, distance) {
                able = key
                break
            }
        }
        return (first, along, able)
    }

    /// Once a finger has left the slop, the scroll views waiting on it are settled: the
    /// innermost along the way it went that can still move takes it. A drag across them
    /// all is left to the content when the content has a use for it.
    private mutating func decideScroll(for touch: TouchPoint, canScroll: (Key, Double) -> Bool) {
        let travel = touch.current - touch.start
        let (first, along, able) = scrollChoices(for: touch, canScroll: canScroll)
        // A nested scroll reaching its threshold must not start a native view early.
        guard let chosen = able ?? along ?? first, let scroll = recognizers[chosen],
              scroll.canBeginScroll(touch) else { return }
        // A drag the innermost cannot follow, and hands on, goes to a Pan around it that takes
        // it, unless a scroll view inside that Pan still can: the Pan begins in its own turn.
        if let inner = along, let innermost = recognizers[inner], innermost.coordination.handoff,
           let pan = order.first(where: { other in
               guard let rival = recognizers[other], rival.state == .possible, rival.touches.contains(touch.id)
               else { return false }
               return innermost.enclosing.contains(other.hit.layer) && accepts(rival, travel)
           }),
           able.map({ recognizers[$0]?.enclosing.contains(pan.hit.layer) != true }) ?? true {
            return
        }
        if along == nil {
            // Only what follows a drag: a tap or a long press still waiting is about to
            // fail on this very move, wherever it is in the order.
            let contentWantsIt = recognizers.values.contains { other in
                guard other.touches.contains(touch.id) else { return false }
                switch other.kind {
                case .touch, .origamiTouch, .pan, .swipe, .pinch, .rotation: return other.state == .active || other.state == .possible
                case .longPress: return other.state == .active
                case .tap, .scroll: return false
                }
            }
            if contentWantsIt {
                for key in order {
                    guard let rival = recognizers[key], rival.isScroll, rival.state == .possible,
                          rival.touches.first == touch.id else { continue }
                    emit(.failed, rival)
                    recognizers[key]?.state = .failed
                }
                return
            }
        }
        let base = scroll.coordination.scrollThreshold == nil
            ? slopBoundary(from: touch.start, travel: travel) : touch.previous
        recognizers[chosen]?.base = base
        begin(chosen)
    }
}
