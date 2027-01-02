import AppKit
import PaperEngine
import PaperHost
import PaperModel

/// Pictures of a prototype as the Viewer would show it, made without a window. Used by
/// `papertool` and by the assistant to look at what it built.
public enum ViewerSnapshot {
    static let fingerNumbers = 1...10
    static let forceRange = 0.0...10.0
    static let maxKeyBytes = 64

    /// String equality folds canonically equivalent spellings; Origami Keyboard does not.
    static func keyID(_ key: String) -> Data? {
        guard !key.isEmpty, key.utf8.count <= maxKeyBytes else { return nil }
        return Data(key.utf8)
    }

    /// One thing done to a running prototype, in order.
    public enum Step: Equatable {
        case tap(Point2)
        /// A finger down at `from`, moved to `to` over `seconds`, then lifted.
        case drag(from: Point2, to: Point2, seconds: Double)
        /// A finger down that stays down, so a picture can be taken while it is held.
        /// Each finger (1 through 10) stays down independently.
        case down(Point2, finger: Int = 1)
        /// That finger moved to a point over `seconds`.
        case move(to: Point2, seconds: Double, finger: Int = 1)
        /// Change the pressure of a held finger without moving it.
        case force(Double, finger: Int = 1)
        /// That finger lifted.
        case up(finger: Int = 1)
        case cancel(finger: Int = 1)
        case wait(Double)
        /// Types into the text field that has focus.
        case type(String)
        /// Return in the text field that has focus.
        case submit
        case deleteBackward
        /// Prototype keyboard input, independent of the focused text field.
        case keyDown(String)
        case keyUp(String)
        /// Two fingers either side of `at`, spread to `scale` times as far apart, turned by
        /// `rotation` degrees and carried `pan` points over `seconds`, then lifted. They
        /// are two touches, so what a patch reports counts from where its gesture began.
        case pinch(at: Point2, scale: Double, rotation: Double, seconds: Double, pan: Point2 = .zero)
        /// A pointer resting at a point without touching, or nil for gone.
        case hover(Point2?)
        /// The complete desktop button state, independent of simulated fingers.
        case mouseButtons(MouseButtons, at: Point2)
        case mouseMove(to: Point2, seconds: Double)
        case mouseForce(Double)
        case scrollWheel(dx: Double, dy: Double, at: Point2)
        /// Take a picture here.
        case look
    }

    /// Runs `document` from the start, optionally taps it, lets `seconds` pass, and draws it.
    /// With no margin the picture is exactly the screen, so a point in it is an screen point.
    public static func bitmap(
        of document: PaperModel.Document,
        assets: [String: Data] = [:],
        registry: PatchRegistry = .standard,
        tap: Point2? = nil,
        seconds: Double = 0,
        margin: CGFloat = 0,
        scale: Int = 1,
        startScreen: LayerID? = nil
    ) -> NSBitmapImageRep? {
        var steps: [Step] = []
        if let tap { steps.append(.tap(tap)) }
        steps += [.wait(seconds), .look]
        return bitmaps(of: document, assets: assets, registry: registry, steps: steps, margin: margin, scale: scale, startScreen: startScreen).first
    }

    /// What one frame of a run does: what the prototype is sent before it, and where
    /// fingers are during it.
    public struct Frame: Equatable {
        public var events: [InputEvent] = []
        /// Fingers touching the screen, in screen points, in the order of their numbers.
        public var fingers: [Point2] = []
        /// The desktop pointer, or a finger hovering or on its way to a touch.
        public var resting: Point2?
        /// How many sixtieths of a second of the prototype's time this frame is. One, except
        /// in a paced run: none while only the finger moves, several while a long wait is
        /// hurried through.
        public var ticks = 1
    }

    /// A run of steps, a frame at a time.
    public enum Beat: Equatable {
        case frame(Frame)
        /// A picture is taken here.
        case look
    }

    /// The length of a frame of a run.
    public static let frameLength = 1.0 / 60.0
    /// The most frames a paced run has, a minute's worth: a run of a thousand taps is not
    /// sat through, and a list of a million steps is not laid out in memory.
    public static let longestPacedRun = 60 * 60

    /// What `steps` mean, frame by frame: this is the one place that says so, for the
    /// pictures the assistant gets and for the replay a person watches.
    ///
    /// `paced` adds what a person needs to follow it: the finger travels to where it will
    /// touch, and a wait is shown in two seconds at most. None of it moves the prototype's
    /// own time. The finger travels during frames in which nothing else happens, and where
    /// there are none the prototype stands still for it (frames of no `ticks`); a long wait
    /// is hurried through (frames of several). So the prototype is sent the same things at
    /// the same moments of its time either way, and a double tap or a delay comes out the
    /// same for the person watching as it did for the assistant. At most `limit` seconds
    /// of steps are run.
    public static func beats(for steps: [Step], limit: Double = 30, paced: Bool = false) -> [Beat] {
        var builder = BeatBuilder(limit: limit, paced: paced)
        for step in steps { builder.append(step) }
        builder.finish()
        return builder.run.beats
    }

    /// Stateful step-to-beat compiler shared by `beats(for:)` and `runDynamic` so held finger
    /// positions, pending touch-up events, and unseen-input timing carry across steps identically.
    private struct BeatBuilder {
        var run: Run
        /// Where the fingers of `down` steps are while they are held, by the id the
        /// prototype knows each by: 0 for finger 1.
        var held: [Int: Point2] = [:]
        var keys: Set<Data> = []
        var buttons: MouseButtons = []
        // A touch is seen by the prototype on the next frame, and a lift on the one after
        // (a down and its up are kept in separate frames). A picture waits for both.
        var unseen = false

        init(limit: Double, paced: Bool) {
            run = Run(framesLeft: (limit / frameLength).whole, paced: paced)
        }

        private static func fingers(_ held: [Int: Point2]) -> [Point2] { held.sorted { $0.key < $1.key }.map(\.value) }

        // A shortcut gesture borrows the lowest free IDs, never an explicit hold.
        // Inserting them in ascending order makes each ID its index in the sorted positions.
        private func freeID(startingAt start: Int = 0) -> Int? {
            (start..<ViewerSnapshot.fingerNumbers.count).first { held[$0] == nil }
        }
        // The first finger is sent as the one-finger events, the way a mouse sends it.
        private static func began(_ id: Int, _ point: Point2) -> InputEvent { id == 0 ? .touchDown(point) : .touchBegan(id: id, point) }
        private static func moved(_ id: Int, _ point: Point2) -> InputEvent { id == 0 ? .touchMoved(point) : .touchChanged(id: id, point) }
        private static func ended(_ id: Int, _ point: Point2) -> InputEvent { id == 0 ? .touchUp(point) : .touchEnded(id: id, point) }

        mutating func append(_ step: Step) {
            if step == .look {
                if unseen { run.run(2 * ViewerSnapshot.frameLength) }
                unseen = false
            } else if case .wait = step {
            } else {
                unseen = true
            }
            switch step {
            case let .tap(point):
                guard let id = freeID() else { return }
                if held.isEmpty && buttons.isEmpty { run.approach(point) }
                // A frame with the finger down, so two taps in a row are two taps.
                run.send(Self.began(id, point))
                run.fingers.insert(point, at: id)
                run.run(ViewerSnapshot.frameLength)
                run.send(Self.ended(id, point))
                run.fingers.remove(at: id)
            case let .drag(from, to, seconds):
                guard let id = freeID() else { return }
                if held.isEmpty && buttons.isEmpty { run.approach(from) }
                run.send(Self.began(id, from))
                run.fingers.insert(from, at: id)
                run.run(ViewerSnapshot.frameLength)
                run.run(max(seconds, 2 * ViewerSnapshot.frameLength)) { run, progress in
                    let point = Point2(x: from.x + (to.x - from.x) * progress, y: from.y + (to.y - from.y) * progress)
                    run.send(Self.moved(id, point))
                    run.fingers[id] = point
                }
                run.send(Self.ended(id, to))
                run.fingers.remove(at: id)
                run.last = to
            case let .down(point, finger):
                guard ViewerSnapshot.fingerNumbers.contains(finger) else { return }
                let id = finger - 1
                if let before = held[id] {
                    run.send(Self.ended(id, before))
                    held[id] = nil
                    run.fingers = Self.fingers(held)
                    run.run(2 * ViewerSnapshot.frameLength)
                }
                // Only the first finger is seen travelling there; another just lands.
                if held.isEmpty && buttons.isEmpty { run.approach(point) }
                run.send(Self.began(id, point))
                held[id] = point
                run.fingers = Self.fingers(held)
                run.run(ViewerSnapshot.frameLength)
            case let .move(to, seconds, finger):
                guard ViewerSnapshot.fingerNumbers.contains(finger) else { return }
                let id = finger - 1
                guard let from = held[id] else { return }
                let index = held.keys.count { $0 < id }
                run.run(max(seconds, 2 * ViewerSnapshot.frameLength)) { run, progress in
                    let point = Point2(x: from.x + (to.x - from.x) * progress, y: from.y + (to.y - from.y) * progress)
                    run.send(Self.moved(id, point))
                    run.fingers[index] = point
                }
                held[id] = to
                run.last = to
            case let .force(value, finger):
                guard ViewerSnapshot.fingerNumbers.contains(finger), held[finger - 1] != nil,
                      ViewerSnapshot.forceRange.contains(value) else { return }
                run.send(.touchForce(id: finger - 1, value))
                run.run(ViewerSnapshot.frameLength)
            case let .up(finger), let .cancel(finger):
                guard ViewerSnapshot.fingerNumbers.contains(finger) else { return }
                let id = finger - 1
                guard let point = held.removeValue(forKey: id) else { return }
                run.send(step == .cancel(finger: finger) ? .touchCancelled(id: id) : Self.ended(id, point))
                run.fingers = Self.fingers(held)
            case let .wait(seconds):
                run.run(seconds, shownIn: 2)
            case let .type(text):
                // A tap that gave a field focus needs its frames first.
                run.run(3 * ViewerSnapshot.frameLength)
                run.send(.text(text))
                run.run(ViewerSnapshot.frameLength)
            case .submit:
                run.run(3 * ViewerSnapshot.frameLength)
                run.send(.submit)
                run.run(ViewerSnapshot.frameLength)
            case .deleteBackward:
                run.run(3 * ViewerSnapshot.frameLength)
                run.send(.deleteBackward)
                run.run(ViewerSnapshot.frameLength)
            case let .keyDown(key):
                guard let id = ViewerSnapshot.keyID(key), keys.insert(id).inserted else { return }
                run.send(.keyDown(key))
                run.run(ViewerSnapshot.frameLength)
            case let .keyUp(key):
                guard let id = ViewerSnapshot.keyID(key), keys.remove(id) != nil else { return }
                run.send(.keyUp(key))
                run.run(ViewerSnapshot.frameLength)
            case let .pinch(at, scale, rotation, seconds, pan):
                guard let first = freeID(), let second = freeID(startingAt: first + 1) else { return }
                if held.isEmpty && buttons.isEmpty { run.approach(at) }
                var places = ViewerSnapshot.pinchFingers(at: at, scale: 1, rotation: 0)
                run.send(.touchBegan(id: first, places[0]))
                run.send(.touchBegan(id: second, places[1]))
                run.fingers.insert(places[0], at: first)
                run.fingers.insert(places[1], at: second)
                run.run(ViewerSnapshot.frameLength)
                run.run(max(seconds, 2 * ViewerSnapshot.frameLength)) { run, progress in
                    let (spread, turn) = (1 + (scale - 1) * progress, rotation * progress)
                    let middle = Point2(x: at.x + pan.x * progress, y: at.y + pan.y * progress)
                    places = ViewerSnapshot.pinchFingers(at: middle, scale: spread, rotation: turn)
                    run.send(.touchChanged(id: first, places[0]))
                    run.send(.touchChanged(id: second, places[1]))
                    run.fingers[first] = places[0]
                    run.fingers[second] = places[1]
                }
                run.send(.touchEnded(id: first, places[0]))
                run.send(.touchEnded(id: second, places[1]))
                run.fingers.remove(at: second)
                run.fingers.remove(at: first)
                run.last = Point2(x: at.x + pan.x, y: at.y + pan.y)
            case let .mouseButtons(state, point):
                guard state.isSubset(of: [.left, .right, .middle]), point.x.isFinite, point.y.isFinite else { return }
                buttons = state
                run.pointer(at: point, buttons: state)
                run.run(ViewerSnapshot.frameLength)
            case let .mouseMove(to, seconds):
                guard let from = run.resting, !buttons.isEmpty, seconds.isFinite, seconds >= 0,
                      to.x.isFinite, to.y.isFinite else { return }
                let state = buttons
                run.run(max(seconds, ViewerSnapshot.frameLength)) { run, progress in
                    let point = Point2(x: from.x * (1 - progress) + to.x * progress,
                                       y: from.y * (1 - progress) + to.y * progress)
                    run.pointer(at: point, buttons: state)
                }
            case let .mouseForce(value):
                guard !buttons.isEmpty, ViewerSnapshot.forceRange.contains(value) else { return }
                run.send(.mouseForce(value))
                run.run(ViewerSnapshot.frameLength)
            case let .scrollWheel(dx, dy, point):
                guard dx.isFinite, dy.isFinite, point.x.isFinite, point.y.isFinite else { return }
                run.pointer(at: point, buttons: buttons.isEmpty ? nil : buttons)
                run.send(.scrollWheel(dx: dx, dy: dy, at: point))
                run.run(ViewerSnapshot.frameLength)
                // Scroll velocity lasts one tick. A look immediately after it must see it.
                unseen = false
            case let .hover(point):
                if let point {
                    run.pointer(at: point, buttons: buttons.isEmpty ? nil : buttons)
                } else if buttons.isEmpty {
                    run.send(.hover(nil))
                    run.resting = nil
                }
                run.run(2 * ViewerSnapshot.frameLength)
            case .look:
                run.beats.append(.look)
            }
        }

        mutating func finish() {
            // A moment to see the last finger leave. What was sent after the last frame is
            // left unsent, as it is in a run that is not paced: there the pictures are done.
            if run.paced { run.rest(0.3) }
        }
    }

    /// Where two fingers are in a pinch: either side of the middle, as far apart as it has
    /// spread and turned as far as it has turned.
    static func pinchFingers(at middle: Point2, scale: Double, rotation: Double) -> [Point2] {
        let reach = 44 * max(scale, 0.1), angle = rotation * .pi / 180
        let offset = Point2(x: cos(angle) * reach, y: sin(angle) * reach)
        return [Point2(x: middle.x - offset.x, y: middle.y - offset.y), Point2(x: middle.x + offset.x, y: middle.y + offset.y)]
    }

    /// The frames of a run as they are put together.
    private struct Run {
        var beats: [Beat] = []
        var pending: [InputEvent] = []
        var fingers: [Point2] = []
        var resting: Point2?
        /// Where a finger last was, which is where it sets off from for the next touch.
        var last: Point2?
        var framesLeft: Int
        var truncated = false
        let paced: Bool

        mutating func send(_ event: InputEvent) { pending.append(event) }

        /// Mouse, Hover and the replay marker share one position, even after release.
        mutating func pointer(at point: Point2, buttons: MouseButtons?) {
            if let buttons { send(.mouseButtons(buttons, point)) }
            send(.hover(point))
            resting = point
            last = point
        }

        private var isFull: Bool { paced && beats.count >= ViewerSnapshot.longestPacedRun }

        /// A frame of the prototype's time, `ticks` sixtieths long, carrying what was sent
        /// since the last.
        mutating func tick(_ ticks: Int = 1) {
            guard !isFull else {
                pending = []
                return
            }
            beats.append(.frame(Frame(events: pending, fingers: fingers, resting: resting, ticks: ticks)))
            pending = []
        }

        /// A frame in which the prototype stands still, for someone watching only. What
        /// was sent since the last frame waits for the next one of the prototype's own.
        mutating func still() {
            guard paced, !isFull else { return }
            beats.append(.frame(Frame(fingers: fingers, resting: resting, ticks: 0)))
        }

        /// Frames for `seconds` of the steps' own time, out of what is left of the limit.
        /// A paced run shows them in `shownIn` seconds at most, by putting several of the
        /// prototype's frames into each one shown.
        mutating func run(_ seconds: Double, shownIn: Double? = nil, each: ((inout Run, Double) -> Void)? = nil) {
            guard seconds > 0 else { return }
            // The budget limits generated frames, never the gesture's speed. A short
            // recording must send the same input as the beginning of a longer one.
            let duration = max((seconds / frameLength).rounded(), 1)
            let frames = min(duration, Double(framesLeft)).whole
            if Double(frames) < duration { truncated = true }
            guard frames > 0 else { return }
            framesLeft -= frames
            if paced, let shownIn, Double(frames) * frameLength > shownIn {
                let shown = max((shownIn / frameLength).whole, 1)
                for index in 0..<shown {
                    tick((index + 1) * frames / shown - index * frames / shown)
                }
                return
            }
            for index in 1...frames {
                each?(&self, Double(index) / duration)
                tick()
            }
        }

        /// Frames in which nothing happens but the prototype stands still, for someone
        /// watching only: time to see the last finger leave.
        mutating func rest(_ seconds: Double) {
            for _ in 0..<max(Int((seconds / frameLength).rounded()), 1) { still() }
        }

        /// The finger travels to where it will touch next, for someone watching only. It
        /// travels during the frames just before in which nothing was touching, such as a
        /// wait. Where there are too few of those the prototype stands still for the rest.
        mutating func approach(_ point: Point2) {
            defer { last = point }
            guard paced else { return }
            let from = last ?? point
            // A finger that is already there only needs a moment to be seen arriving.
            let wanted = from == point ? (last == nil ? 8 : 0) : 18
            guard wanted > 0 else { return }
            // The frames just before in which no finger of ours was anywhere.
            var free: [Int] = []
            var index = beats.count - 1
            while index >= 0, free.count < wanted {
                guard case let .frame(frame) = beats[index] else {
                    index -= 1
                    continue
                }
                guard frame.fingers.isEmpty, frame.resting == nil else { break }
                free.append(index)
                index -= 1
            }
            free.reverse()
            // Too few to read as movement: the prototype waits for the finger instead.
            let added = free.count >= wanted / 2 ? 0 : wanted - free.count
            let total = free.count + added
            func place(_ step: Int) -> Point2 {
                let progress = Double(step) / Double(total)
                // Eases out: quick to set off, gentle to arrive.
                let eased = 1 - (1 - progress) * (1 - progress)
                return Point2(x: from.x + (point.x - from.x) * eased, y: from.y + (point.y - from.y) * eased)
            }
            for (step, index) in free.enumerated() {
                guard case var .frame(frame) = beats[index] else { continue }
                frame.resting = place(step + 1)
                beats[index] = .frame(frame)
            }
            let hovering = resting
            for step in 0..<added {
                resting = place(free.count + step + 1)
                still()
            }
            resting = hovering
        }
    }

    /// Runs `document` from the start through `steps` and returns one picture per `.look`.
    /// At most `limit` seconds of prototype time are run in all.
    public static func bitmaps(
        of document: PaperModel.Document,
        assets: [String: Data] = [:],
        registry: PatchRegistry = .standard,
        steps: [Step],
        margin: CGFloat = 0,
        scale: Int = 1,
        limit: Double = 30,
        startScreen: LayerID? = nil,
        onLook: ((ResolvedLayer) -> Void)? = nil
    ) -> [NSBitmapImageRep] {
        let host = host(of: document, assets: assets, registry: registry, margin: margin, startScreen: startScreen)
        var pictures: [NSBitmapImageRep] = []
        host.renderer.refineSnapshots = true
        for beat in beats(for: steps, limit: limit) {
            switch beat {
            case let .frame(frame):
                for event in frame.events { host.runtime.send(event) }
                // Advance runtime state only on intermediate frames; rendering every tick would
                // invoke CALayer updates and Metal shader/raytraced GPU passes whose output is discarded.
                host.tick(of: frameLength)
            case .look:
                onLook?(host.runtime.resolved)
                host.renderCurrent()
                // Finish the five-sample still without ticking the prototype.
                for _ in 1..<5 {
                    guard host.renderer.needsRefinement else { break }
                    host.renderCurrent()
                }
                // No bigger than a large display (`picture` says no): an screen a million
                // points wide is a mistake. Drawn in sRGB, as the document's colors are.
                guard let picture = host.picture(scale: CGFloat(scale)) else { continue }
                pictures.append(NSBitmapImageRep(cgImage: picture))
            }
        }
        return pictures
    }

    /// The prototype a run of steps is done to, after its first two frames: a host of its
    /// own, with no view, so the running Viewer keeps its place as the document's runtime.
    /// It is the Viewer's prototype with nothing of the Mac's: no hardware, no keys, and no
    /// requests, since a picture is over before any answer could arrive (a Network
    /// Request patch stays in its loading state).
    static func host(
        of document: PaperModel.Document, assets: [String: Data], registry: PatchRegistry,
        margin: CGFloat, startScreen: LayerID?
    ) -> PrototypeHost {
        // The document as a store would run it.
        let document = DocumentStore.settled(document, registry: registry)
        let screen = document.screen.value(.size).sizeValue
        // On `startScreen`, a screen in the middle of a flow, as Preview from Here does; the
        // first two frames are the same either way, and the same as a replay's.
        let host = PrototypeHost(
            package: DocumentPackage(document: document, assets: assets), registry: registry,
            sendsRequests: false, startScreen: startScreen
        )
        host.layer.backgroundColor = ViewerView.backdrop
        // At the density a Viewer has on a Retina display, whatever the picture's scale.
        host.layout(
            in: CGRect(x: 0, y: 0, width: screen.width + margin * 2, height: screen.height + margin * 2),
            fills: margin == 0, backingScale: 2
        )
        host.step(dt: frameLength)
        return host
    }

    /// One step that may target either explicit screen coordinates or a live view by LayerID
    /// (resolved dynamically against the prototype's current layout at the moment the step runs).
    public enum DynamicStep: Equatable {
        case concrete(Step)
        case tapView(LayerID, row: Int? = nil)
        case dragView(from: LayerID, to: LayerID?, by: Point2, seconds: Double, row: Int? = nil, toRow: Int? = nil)
        case downView(LayerID, finger: Int = 1, row: Int? = nil)
        case moveView(LayerID, seconds: Double, finger: Int = 1, row: Int? = nil)
        case hoverView(LayerID, row: Int? = nil)
        case mouseButtonsView(MouseButtons, LayerID, row: Int? = nil)
        case mouseMoveView(LayerID, seconds: Double, row: Int? = nil)
        case scrollWheelView(dx: Double, dy: Double, at: LayerID, row: Int? = nil)
        case pinchView(LayerID, scale: Double, rotation: Double, seconds: Double, pan: Point2 = .zero, row: Int? = nil)
    }

    /// Screen-space center of `id` in `resolved`, accounting for stacks, grids, scroll offsets,
    /// and transforms. Nil if the view is hidden or not on the visible screen.
    public static func center(of id: LayerID, in resolved: ResolvedLayer) -> Point2? {
        center(of: id, row: nil, in: resolved)
    }

    static func center(of id: LayerID, row: Int?, in resolved: ResolvedLayer) -> Point2? {
        // Size and transform must come from the same copy, including repeated ancestors.
        func locate(_ layer: ResolvedLayer) -> CGPoint? {
            if layer.id == id, row == nil || row == layer.instance {
                return CGPoint(x: layer.size.width / 2, y: layer.size.height / 2)
            }
            for child in layer.children {
                if let point = locate(child) { return point.applying(child.transformToParent) }
            }
            return nil
        }
        guard let screenPoint = locate(resolved) else { return nil }
        guard screenPoint.x.isFinite, screenPoint.y.isFinite else { return nil }
        return Point2(x: screenPoint.x, y: screenPoint.y)
    }

    /// Resolved screen-space bounding boxes for visible named views (excluding the root screen).
    /// `naming` gives the id each view is reported by (`EditorIDs.naming`), and whether that is
    /// only the id it runs under, listed then in `runningOnly`.
    public static func frames(
        in resolved: ResolvedLayer, limit: Int = 60,
        naming: (LayerID) -> (id: LayerID, runningOnly: Bool) = { ($0, false) }
    ) -> [[String: Any]] {
        var out: [[String: Any]] = []
        func walk(_ layer: ResolvedLayer, transform: CGAffineTransform) {
            guard out.count < limit else { return }
            let own = layer.kind == .screen ? transform : layer.transformToParent.concatenating(transform)
            if layer.kind != .screen && !layer.isPage && layer.opacity > 0 {
                let rect = CGRect(origin: .zero, size: CGSize(width: layer.size.width, height: layer.size.height)).applying(own)
                if rect.origin.x.isFinite, rect.origin.y.isFinite, rect.size.width.isFinite, rect.size.height.isFinite {
                    let named = naming(layer.id)
                    var frame: [String: Any] = [
                        "id": AssistantToolbox.short(named.id),
                        "name": layer.name,
                        "row": layer.instance,
                        "x": Double(rect.minX).whole,
                        "y": Double(rect.minY).whole,
                        "width": Double(rect.width).whole,
                        "height": Double(rect.height).whole,
                    ]
                    if named.runningOnly { frame["runningOnly"] = ["id"] }
                    out.append(frame)
                }
            }
            for child in layer.children { walk(child, transform: own) }
        }
        walk(resolved, transform: .identity)
        return out
    }

    /// Runs `steps` dynamically on a fresh prototype, resolving any view-targeted steps against
    /// the live layout at the moment each step runs. Returns rendered bitmaps, the resolved
    /// concrete steps (for `replayInViewer`), and the final frame map.
    public static func runDynamic(
        of document: PaperModel.Document,
        assets: [String: Data] = [:],
        registry: PatchRegistry = .standard,
        steps: [DynamicStep],
        margin: CGFloat = 0,
        scale: Int = 1,
        limit: Double = 30,
        startScreen: LayerID? = nil,
        naming: (LayerID) -> (id: LayerID, runningOnly: Bool) = { ($0, false) }
    ) -> (bitmaps: [NSBitmapImageRep], resolvedSteps: [Step], frames: [[String: Any]], missingViews: [LayerID]) {
        let host = host(of: document, assets: assets, registry: registry, margin: margin, startScreen: startScreen)
        var pictures: [NSBitmapImageRep] = []
        var playback = Playback(steps: steps, limit: limit)
        while let beat = playback.next(in: host.runtime.resolved) {
            switch beat {
            case let .frame(frame):
                for event in frame.events { host.runtime.send(event) }
                host.tick(of: frameLength)
            case .look:
                host.renderCurrent()
                if let picture = host.picture(scale: CGFloat(scale)) {
                    pictures.append(NSBitmapImageRep(cgImage: picture))
                }
            }
        }
        return (pictures, playback.resolved, frames(in: host.runtime.resolved, naming: naming), playback.missing)
    }

    /// Both snapshots and recordings resolve named targets just before their first frame.
    struct Playback {
        private var builder: BeatBuilder
        private var cursor = 0
        private var remaining: ArraySlice<DynamicStep>
        private(set) var resolved: [Step] = []
        private(set) var missing: [LayerID] = []

        init(steps: [DynamicStep], limit: Double) {
            builder = BeatBuilder(limit: limit, paced: false)
            remaining = steps[...]
        }

        /// A step can already be resolved while some of its input is still queued.
        var hasUnfinishedSteps: Bool {
            builder.run.truncated || !builder.run.pending.isEmpty
                || remaining.contains { $0 != .concrete(.look) }
                || builder.run.beats[cursor...].contains { $0 != .look }
        }

        mutating func next(in tree: ResolvedLayer) -> Beat? {
            while cursor == builder.run.beats.count {
                guard let dynamic = remaining.popFirst() else { return nil }
                guard let step = resolve(dynamic, in: tree) else { continue }
                resolved.append(step)
                builder.append(step)
            }
            defer { cursor += 1 }
            return builder.run.beats[cursor]
        }

        private mutating func target(_ id: LayerID, row: Int?, in tree: ResolvedLayer) -> Point2? {
            let point = center(of: id, row: row, in: tree)
            if point == nil { missing.append(id) }
            return point
        }

        private mutating func resolve(_ dynamic: DynamicStep, in tree: ResolvedLayer) -> Step? {
            switch dynamic {
            case let .concrete(step):
                return step
            case let .tapView(id, row):
                return target(id, row: row, in: tree).map { .tap($0) }
            case let .dragView(from, to, by, seconds, row, toRow):
                guard let start = target(from, row: row, in: tree) else { return nil }
                let end: Point2
                if let to {
                    guard let point = target(to, row: toRow, in: tree) else { return nil }
                    end = point
                } else {
                    end = Point2(x: start.x + by.x, y: start.y + by.y)
                }
                return .drag(from: start, to: end, seconds: seconds)
            case let .downView(id, finger, row):
                return target(id, row: row, in: tree).map { .down($0, finger: finger) }
            case let .moveView(id, seconds, finger, row):
                return target(id, row: row, in: tree).map { .move(to: $0, seconds: seconds, finger: finger) }
            case let .hoverView(id, row):
                return target(id, row: row, in: tree).map { .hover($0) }
            case let .mouseButtonsView(buttons, id, row):
                return target(id, row: row, in: tree).map { .mouseButtons(buttons, at: $0) }
            case let .mouseMoveView(id, seconds, row):
                return target(id, row: row, in: tree).map { .mouseMove(to: $0, seconds: seconds) }
            case let .scrollWheelView(dx, dy, id, row):
                return target(id, row: row, in: tree).map { .scrollWheel(dx: dx, dy: dy, at: $0) }
            case let .pinchView(id, scaleFactor, rotation, seconds, pan, row):
                return target(id, row: row, in: tree).map {
                    .pinch(at: $0, scale: scaleFactor, rotation: rotation, seconds: seconds, pan: pan)
                }
            }
        }
    }

    public static func png(
        of document: PaperModel.Document, assets: [String: Data] = [:], registry: PatchRegistry = .standard,
        tap: Point2? = nil, seconds: Double = 0, startScreen: LayerID? = nil
    ) -> Data? {
        bitmap(of: document, assets: assets, registry: registry, tap: tap, seconds: seconds, startScreen: startScreen)?
            .representation(using: .png, properties: [:])
    }

    /// JPEG snapshot of a prototype (5-10x smaller than PNG for LLM vision payloads).
    public static func jpeg(
        of document: PaperModel.Document, assets: [String: Data] = [:], registry: PatchRegistry = .standard,
        tap: Point2? = nil, seconds: Double = 0, quality: CGFloat = 0.85, startScreen: LayerID? = nil
    ) -> Data? {
        bitmap(of: document, assets: assets, registry: registry, tap: tap, seconds: seconds, startScreen: startScreen)
            .flatMap { jpeg(from: $0, quality: quality) }
    }

    public static func jpeg(from bitmap: NSBitmapImageRep, quality: CGFloat = 0.85) -> Data? {
        bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }
}
