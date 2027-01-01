import Foundation
import PaperModel

/// Which of a prototype's screens is showing, and how one gives way to another. Plain
/// values with no views or patches, like `GestureArena`: the runtime tells it where to go
/// (Navigate and Navigate Back patches), steps it once a frame, and asks where each screen
/// is. With no screens it does nothing.
public struct Navigation: Sendable, Equatable {
    /// How a screen arrives. Going back replays in reverse the way the screen on top came.
    public enum Style: String, Sendable, CaseIterable {
        /// In from the right while the one before drifts a little to the left.
        case push = "Push"
        /// Up from the bottom, over the one before.
        case modal = "Modal"
        /// Fades in over the one before.
        case fade = "Fade"
        /// At once, starting over on that screen: there is nothing to go back to, as when a
        /// tab is chosen. "Instant", as design tools call it; "Switch" was the Switch patch's.
        case replace = "Instant"
        /// Views with the same name on both screens move from one place to the other, and
        /// the rest crossfades (`ResolvedLayer.morph`).
        case morph = "Morph"

        /// The style a name stands for, ignoring case; "Switch", its first name, too.
        public static func named(_ name: String) -> Style? {
            let lower = name.lowercased()
            if lower == "switch" { return .replace }
            return allCases.first { $0.rawValue.lowercased() == lower }
        }
    }

    /// How close to the left edge a finger must come down to swipe back, in points.
    public static let edgeWidth = 20.0
    /// Origami's ios.Screen uses a 30-point edge zone for its Push edge swipe.
    public static let origamiEdgeWidth = 30.0

    /// How far the screen underneath drifts during a push, as a share of the width.
    public static let parallax = 0.3
    public static let defaultResponse = 0.33

    /// One screen on the stack, and how it got there.
    public struct Entry: Sendable, Equatable {
        public var page: LayerID
        public var style: Style
        var origamiTiming = false
        /// Whether a finger at the left edge can drag this screen back. On by default,
        /// as in Tango and in Origami's Screen with Edge Swipe on.
        var edgeSwipe = true
        /// The Navigate patch that put this screen on the stack. A live Edge Swipe
        /// update from another Navigate patch for the same screen does not apply.
        var source: NodeID? = nil
        /// Where this screen sits in the stack, so an imported screen leaving above
        /// another stays in front of it until its own spring ends.
        var rank = 0
        /// Whether this screen came from Origami's material.Screen: Android's timing and
        /// placement, no edge swipe and no iOS push shadow.
        var material = false
    }

    /// One screen giving way to another. `over` is the one that travels (arriving, or
    /// leaving when going back) and `shown` runs from 0, out of sight, to 1, in place.
    public struct Move: Sendable, Equatable {
        public var over: LayerID
        public var under: LayerID
        public var style: Style
        public var back: Bool
        public var shown: Double
        public var velocity: Double
        public var response: Double
        /// Held by a finger (a swipe back from the edge): it stays where the finger puts it.
        public var dragging = false
        /// Ends without saying so: a swipe back let go too early, sliding home again.
        public var quiet = false
        var origamiTiming = false
        var material = false
    }

    /// What ended in the last step, for the patches to report on the next frame.
    public enum Event: Sendable, Equatable {
        case arrived(LayerID)
        case wentBack(to: LayerID)
    }

    /// Where a screen is this frame.
    public struct Placement: Sendable, Equatable {
        public var visible = false
        /// From the device's top-left corner.
        public var offset = Point2.zero
        public var opacity = 1.0
    }

    /// An imported screen's own transition: Origami's ios.Screen animates each screen
    /// by itself, so one keeps arriving under a modal while another slides away.
    struct ScreenSpring: Sendable, Equatable {
        var progress: Double
        var velocity: Double
        var target: Double
        var style: Style
        var under: LayerID?
        var rank: Int
        /// Whether this screen has already taken its step in the current frame.
        var stepped = false
        /// Set for a screen imported from material.Screen, whose transition is its own.
        var material: Material?
    }

    /// A material.Screen's transition, as Origami builds it: Push is a Pop Animation
    /// (Speed 20, Bounciness 1) behind a 0.1 s Delay, and Modal is a Classic Animation
    /// (0.4 s Exponential Out in, 0.25 s Exponential In out). Neither moves the screen
    /// underneath, and None switches at once through `Style.replace`.
    struct Material: Sendable, Equatable {
        struct Sample: Sendable, Equatable {
            var time: Double
            var value: Double
        }

        static let pushDelay = 0.1
        /// Keeps a frame clock's rounding from holding a waiting value back one frame.
        static let delayTolerance = 1e-9
        static let modalInDuration = 0.4
        static let modalInCurve = 8
        static let modalOutDuration = 0.25
        static let modalOutCurve = 7

        /// Modal: Classic Animation's start value and time since the target changed.
        var from = 0.0
        var elapsed = 0.0
        /// Push: the Pop Animation behind the Delay, its clock, and the values waiting
        /// out the Delay in order.
        var pop = 0.0
        var popVelocity = 0.0
        var clock = 0.0
        var waiting: [Sample] = []
        /// Whether the transition has taken its first step, the frame the pulse arrives.
        var ticked = false

        var isFinite: Bool {
            from.isFinite && elapsed.isFinite && pop.isFinite && popVelocity.isFinite && clock.isFinite
        }
    }

    public private(set) var pages: [LayerID] = []
    public private(set) var stack: [Entry] = []
    public private(set) var move: Move?
    public private(set) var event: Event?
    private var springs: [LayerID: ScreenSpring] = [:]
    /// Origami's iOS screen spring snaps to its target but keeps the last velocity
    /// until Present or Dismiss wakes it again (BouncyPatch.cpp).
    private var restVelocity: [LayerID: Double] = [:]
    /// The page whose spring the public `move` mirrors, when it is an imported one.
    private var springMove: LayerID?
    private var nextRank = 0

    public init() {}

    public var hasPages: Bool { !pages.isEmpty }
    /// The screen on top: the one showing, or arriving.
    public var current: LayerID? { stack.last?.page }
    public var canGoBack: Bool { stack.count > 1 }
    /// The screen that is drawn over the others while one gives way to another.
    public var front: LayerID? {
        guard !springs.isEmpty else { return move?.over }
        var top = stack.last.map { ($0.page, $0.rank) }
        for (page, spring) in springs where top == nil || spring.rank > top!.1 {
            top = (page, spring.rank)
        }
        return top?.0
    }

    /// Tells it which screens there are, in order. The first is where it starts; screens
    /// that are gone leave the stack.
    public mutating func settle(pages: [LayerID]) {
        guard pages != self.pages || stack.isEmpty != pages.isEmpty else { return }
        self.pages = pages
        let known = Set(pages)
        stack.removeAll { !known.contains($0.page) }
        springs = springs.filter { known.contains($0.key) && ($0.value.under.map(known.contains) ?? true) }
        restVelocity = restVelocity.filter { known.contains($0.key) }
        if let move, !known.contains(move.over) || !known.contains(move.under) {
            self.move = nil
            springMove = nil
        } else if let springMove = springMove, springs[springMove] == nil {
            self.springMove = nil
            if move?.origamiTiming == true { self.move = nil }
        }
        if stack.isEmpty, let first = pages.first {
            stack = [Entry(page: first, style: .replace)]
            nextRank = max(nextRank, 1)
        }
    }

    /// Starts over on a screen, with nothing to go back to: what a person previewing a
    /// screen in the middle of a flow sees. A screen that is not there leaves it as it is.
    public mutating func start(at page: LayerID) {
        guard pages.contains(page) else { return }
        move = nil
        event = nil
        springs.removeAll()
        restVelocity.removeAll()
        springMove = nil
        nextRank = 1
        stack = [Entry(page: page, style: .replace)]
    }

    /// Starts over the way a prototype opens. On `page` alone, with nothing to go back to,
    /// when it is given and is not the first screen; otherwise on the first screen, with
    /// every later screen marked `startsPresented` already presented over it in order, as
    /// Origami shows every Screen whose Start State is on. Each presented screen is at rest,
    /// and keeps the style, timing and Edge Swipe of the first Navigate patch attached to
    /// it, so Navigate Back takes it away the way that patch brings it. `screens` are the
    /// screens `settle(pages:)` was given.
    public mutating func start(at page: LayerID?, screens: [Layer], navigates: [PatchNode]) {
        if let page, pages.contains(page), page != pages.first {
            start(at: page)
            return
        }
        guard let first = pages.first else { return }
        start(at: first)
        for screen in screens where screen.startsPresented == true && screen.id != first && pages.contains(screen.id) {
            guard !stack.contains(where: { $0.page == screen.id }) else { continue }
            let node = navigates.first { $0.kind == PatchKind.navigate && $0.layerID == screen.id }
            let style = node?.inputs["style"].flatMap { Style.named($0.textValue) } ?? .push
            let origamiTiming = node?.inputs["origamiTiming"]?.boolValue == true
            let material = node?.inputs["material"]?.boolValue == true
            let edgeSwipe = node?.inputs["edgeSwipe"]?.boolValue ?? true
            var entry = Entry(page: screen.id, style: style, edgeSwipe: edgeSwipe, source: node?.id, rank: nextRank)
            nextRank += 1
            if material {
                // As `go` stacks a material.Screen: None switches, Push and Modal keep their timing.
                entry.origamiTiming = style == .push || style == .modal
                entry.edgeSwipe = false
                entry.material = true
            } else if origamiTiming, style == .push || style == .modal || style == .replace {
                entry.origamiTiming = true
                if style == .replace { entry.edgeSwipe = false }
            }
            stack.append(entry)
        }
    }

    /// Whether a finger at the left edge can drag the screen on top away: one that was
    /// pushed with edge swipe allowed, as on iPhone, with nothing else moving.
    public var canSwipeBack: Bool {
        stack.count > 1 && stack.last?.style == .push && stack.last?.edgeSwipe == true
            && stack.last?.material != true && (move == nil || move?.dragging == true)
    }

    /// The left-edge zone for the screen on top: imported Origami screens use the
    /// source 30 points, while Tango's own screens keep `edgeWidth`.
    public var swipeBackWidth: Double {
        stack.last?.origamiTiming == true ? Self.origamiEdgeWidth : Self.edgeWidth
    }

    /// Allows or forbids the edge swipe on a screen on the stack, as a live Edge Swipe
    /// input can change while the screen is showing. When `source` is given, only the
    /// entry put there by that Navigate patch is changed.
    public mutating func setEdgeSwipe(_ enabled: Bool, for page: LayerID, from source: NodeID? = nil) {
        for index in stack.indices where stack[index].page == page && stack[index].source == source && !stack[index].material {
            stack[index].edgeSwipe = enabled
        }
    }

    /// A finger dragging the screen on top back: `fraction` of the width it has travelled
    /// from the edge. The stack is not changed until the finger lets go.
    public mutating func dragBack(_ fraction: Double) {
        guard stack.count > 1, let top = current else { return }
        let under = stack[stack.count - 2].page
        let shown = 1 - min(max(fraction.clampedFinite, 0), 1)
        if var held = move, held.dragging {
            held.shown = shown
            move = held
        } else {
            guard canSwipeBack else { return }
            springMove = nil
            // The finger takes the screen from its spring: no settled velocity carries on.
            restVelocity[top] = nil
            move = Move(over: top, under: under, style: .push, back: false, shown: shown, velocity: 0,
                        response: Navigation.defaultResponse, dragging: true, origamiTiming: stack.last?.origamiTiming == true)
        }
    }

    /// The finger lets go. Past half way, or flicked towards the right (`velocity` in widths
    /// a second), the screen goes back; otherwise it slides home and nothing has happened.
    public mutating func endDragBack(velocity: Double) {
        guard var held = move, held.dragging else { return }
        let flick = velocity.clampedFinite
        held.dragging = false
        held.velocity = -flick
        if held.shown < 0.5 && flick > -0.5 || flick > 0.8 {
            stack.removeLast()
            held.back = true
        } else {
            held.quiet = true
        }
        move = held
    }

    /// Shows a screen. Nothing happens if it is the one showing. Edge swipe is allowed
    /// by default; only a pushed screen can use it.
    public mutating func go(
        to page: LayerID, style: Style, response: Double = Navigation.defaultResponse,
        origamiTiming: Bool = false, edgeSwipe: Bool = true, material: Bool = false, source: NodeID? = nil
    ) {
        guard pages.contains(page), let from = current, from != page else { return }
        let safeResponse = response.isFinite ? max(response, 0.01) : Navigation.defaultResponse
        if origamiTiming || material, style == .push || style == .modal {
            // Imported screens keep their own spring: a screen already arriving or
            // leaving above this one is not cut short by this screen's arrival.
            if let existing = move, !existing.origamiTiming { finish() }
            let rank = nextRank
            nextRank += 1
            // material.Screen has no edge swipe: Android goes back through its nav bar.
            stack.append(Entry(page: page, style: style, origamiTiming: true, edgeSwipe: edgeSwipe && !material,
                               source: source, rank: rank, material: material))
            let previous = springs[page]
            let rest = restVelocity.removeValue(forKey: page)
            var spring = ScreenSpring(progress: previous?.progress ?? 0,
                                      velocity: previous?.velocity ?? (material ? 0 : rest ?? 0),
                                      target: 1, style: style, under: from, rank: rank, stepped: previous?.stepped ?? false)
            if material {
                // A screen already moving turns round from where it is; a Classic
                // Animation takes its new duration from the frame of the change.
                var state = previous?.material ?? Material(from: spring.progress, pop: spring.progress,
                                                           popVelocity: spring.velocity)
                state.from = spring.progress
                state.elapsed = 0
                spring.material = state
            }
            springs[page] = spring
            springMove = page
            move = Move(over: page, under: from, style: style, back: false, shown: spring.progress,
                        velocity: spring.velocity, response: safeResponse, origamiTiming: true, material: material)
            return
        }
        if material, style == .replace {
            // material.Screen None switches in place with no motion. The screen beneath
            // stays on the stack so Dismiss can switch straight back to it.
            if let existing = move, !existing.origamiTiming { finish() }
            let rank = nextRank
            nextRank += 1
            stack.append(Entry(page: page, style: .replace, edgeSwipe: false, source: source, rank: rank, material: true))
            event = .arrived(page)
            fresh = true
            return
        }
        finish()
        guard style != .replace else {
            springs.removeAll()
            restVelocity.removeAll()
            springMove = nil
            let rank = nextRank
            nextRank += 1
            stack = [Entry(page: page, style: .replace, edgeSwipe: edgeSwipe, source: source, rank: rank)]
            event = .arrived(page)
            fresh = true
            return
        }
        stack.append(Entry(page: page, style: style, edgeSwipe: edgeSwipe, source: source, rank: nextRank))
        nextRank += 1
        move = Move(over: page, under: from, style: style, back: false, shown: 0, velocity: 0,
                    response: safeResponse)
    }

    /// Goes back to the screen before. One that is still arriving turns round where it is.
    public mutating func back(response: Double = Navigation.defaultResponse) {
        guard stack.count > 1 else { return }
        let safeResponse = response.isFinite ? max(response, 0.01) : Navigation.defaultResponse
        let top = stack[stack.count - 1]
        if top.style == .replace, top.material || top.origamiTiming {
            // material.Screen None, and an imported screen with no transition that started
            // presented, leave at once, uncovering the screen beneath.
            finish()
            stack.removeLast()
            guard let to = current else { return }
            event = .wentBack(to: to)
            fresh = true
            return
        }
        if top.origamiTiming {
            stack.removeLast()
            let to = current ?? top.page
            let rest = restVelocity.removeValue(forKey: top.page)
            var spring = springs[top.page] ?? ScreenSpring(
                progress: 1, velocity: top.material ? 0 : rest ?? 0, target: 0, style: top.style, under: to, rank: top.rank)
            spring.target = 0
            spring.under = to
            spring.rank = top.rank
            if top.material {
                // Leaving from rest starts its own timing; one already moving turns round.
                var state = spring.material ?? Material(from: spring.progress, pop: spring.progress,
                                                       popVelocity: spring.velocity)
                state.from = spring.progress
                state.elapsed = 0
                spring.material = state
            }
            springs[top.page] = spring
            springMove = top.page
            move = Move(over: top.page, under: to, style: top.style, back: true, shown: spring.progress,
                        velocity: spring.velocity, response: safeResponse, origamiTiming: true, material: top.material)
            return
        }
        if var turning = move, !turning.back {
            turning.back = true
            turning.dragging = false
            turning.quiet = false
            turning.response = safeResponse
            move = turning
            stack.removeLast()
            return
        }
        finish()
        let leaving = stack.removeLast()
        guard let to = current else { return }
        move = Move(over: leaving.page, under: to, style: leaving.style, back: true, shown: 1, velocity: 0,
                    response: safeResponse, origamiTiming: leaving.origamiTiming)
    }

    /// Ends a move where it was going.
    private mutating func finish() {
        guard let move else { return }
        self.move = nil
        springMove = nil
        guard !move.quiet, !move.dragging else { return }
        event = move.back ? .wentBack(to: move.under) : .arrived(move.over)
        fresh = true
    }

    /// Moves on by `dt` seconds. Returns whether another frame is wanted: while a screen
    /// is moving, and for the one frame in which the patches report that it stopped.
    public mutating func step(dt: Double) -> Bool {
        // What ended before this frame's patches ran has been reported by them; what they
        // themselves ended a moment ago is reported on the next frame.
        let kept = fresh
        fresh = false
        if !kept { event = nil }
        let springsMoving = stepSprings(dt: dt, onlyNew: false)
        let moveMoving = stepActiveMove(dt: dt)
        return kept || springsMoving || moveMoving
    }

    /// Steps imported screens that were already moving before this frame's patches, so
    /// their Progress reads this frame's value. The runtime calls this before the patches.
    mutating func beginTick(dt: Double) -> Bool {
        stepSprings(dt: dt, onlyNew: false)
    }

    /// Steps an imported screen a Navigate or Navigate Back pulse just started in this
    /// frame, once, so its Progress is already moving when the patches read it.
    mutating func stepTriggered(dt: Double) -> Bool {
        stepSprings(dt: dt, onlyNew: true)
    }

    /// Finishes the frame after the patches: reports and clears events and steps a native
    /// (or edge-dragged) move, as `step` did before imported screens had their own springs.
    mutating func endTick(dt: Double) -> Bool {
        let kept = fresh
        fresh = false
        if !kept { event = nil }
        let moveMoving = stepActiveMove(dt: dt)
        return kept || moveMoving
    }

    private mutating func stepSprings(dt: Double, onlyNew: Bool) -> Bool {
        guard !springs.isEmpty else { return false }
        var wants = false
        for page in Array(springs.keys) {
            guard var spring = springs[page], !onlyNew || !spring.stepped else { continue }
            spring.stepped = true
            let target = spring.target
            if !dt.isFinite || !spring.progress.isFinite || !spring.velocity.isFinite
                || spring.material?.isFinite == false {
                springs.removeValue(forKey: page)
                restVelocity[page] = nil
                event = target == 0 ? .wentBack(to: spring.under ?? page) : .arrived(page)
                wants = true
                continue
            }
            let settled: Bool
            if spring.material != nil {
                settled = stepMaterial(&spring, dt: dt)
            } else {
                let springConstants = spring.style == .modal && target == 0 ? Self.dismissSpring : Self.screenSpring
                OrigamiAnimation.popStep(value: &spring.progress, velocity: &spring.velocity, target: target,
                                         tension: springConstants.tension, friction: springConstants.friction, dt: dt)
                if abs(spring.progress - target) < OrigamiAnimation.valueTolerance { spring.progress = target }
                settled = !spring.progress.isFinite || !spring.velocity.isFinite
                    || (spring.progress == target && abs(spring.velocity) < OrigamiAnimation.velocityTolerance)
            }
            if settled {
                springs.removeValue(forKey: page)
                restVelocity[page] = spring.material == nil && spring.velocity.isFinite ? spring.velocity : nil
                event = target == 0 ? .wentBack(to: spring.under ?? page) : .arrived(page)
            } else {
                springs[page] = spring
            }
            wants = true
        }
        syncMoveWithSprings()
        return wants
    }

    private mutating func syncMoveWithSprings() {
        guard let page = springMove, var move = move else { return }
        if let spring = springs[page] {
            move.shown = spring.progress
            move.velocity = spring.velocity
            move.back = spring.target == 0
            if let under = spring.under { move.under = under }
            self.move = move
        } else if let next = springs.max(by: { $0.value.rank < $1.value.rank }) {
            springMove = next.key
            self.move = Move(over: next.key, under: next.value.under ?? stack.last?.page ?? next.key,
                             style: next.value.style, back: next.value.target == 0,
                             shown: next.value.progress, velocity: next.value.velocity,
                             response: Navigation.defaultResponse, origamiTiming: true,
                             material: next.value.material != nil)
        } else {
            self.move = nil
            springMove = nil
        }
    }

    private mutating func stepActiveMove(dt: Double) -> Bool {
        guard springMove == nil, var moving = move else { return false }
        // A finger holds it: it is where the finger is.
        if moving.dragging { return true }
        guard dt.isFinite else {
            finish()
            fresh = false
            return true
        }
        let target = moving.back ? 0.0 : 1.0
        guard moving.shown.isFinite, moving.velocity.isFinite else {
            finish()
            fresh = false
            return true
        }
        let settled: Bool
        if moving.origamiTiming {
            let spring = moving.style == .modal && moving.back ? Self.dismissSpring : Self.screenSpring
            OrigamiAnimation.popStep(value: &moving.shown, velocity: &moving.velocity, target: target,
                                     tension: spring.tension, friction: spring.friction, dt: dt)
            if abs(moving.shown - target) < OrigamiAnimation.valueTolerance { moving.shown = target }
            settled = !moving.shown.isFinite || !moving.velocity.isFinite
                || (moving.shown == target && abs(moving.velocity) < OrigamiAnimation.velocityTolerance)
        } else {
            let response = moving.response.isFinite ? max(moving.response, 0.01) : Navigation.defaultResponse
            let next = Spring.step(
                position: moving.shown, velocity: moving.velocity, target: target,
                response: response, dampingRatio: 1, dt: dt
            )
            moving.shown = next.position.clampedFinite
            moving.velocity = next.velocity.clampedFinite
            settled = abs(moving.shown - target) < 0.001 && abs(moving.velocity) < 0.01
        }
        move = moving
        if settled {
            finish()
            fresh = false
        }
        return true
    }

    /// Set when a patch ended something during this frame (a Switch, or a move cut short
    /// by the next one), so the step that follows in the same frame keeps the event.
    private var fresh = false

    // ios.Screen uses the faster Pop speed only when its modal is going away.
    private static let screenSpring = OrigamiAnimation.popSpring(speed: 10, bounciness: 0)
    private static let dismissSpring = OrigamiAnimation.popSpring(speed: 11.5, bounciness: 0)
    // material.Screen's Push: a stiff spring behind a tenth of a second's Delay.
    private static let materialPush = OrigamiAnimation.popSpring(speed: 20, bounciness: 1)
    /// material.Screen's Modal rises this many points as it fades in.
    private static let materialModalRise = 100.0

    /// One frame of a material.Screen's transition. Returns whether it has settled.
    private func stepMaterial(_ spring: inout ScreenSpring, dt: Double) -> Bool {
        guard var state = spring.material else { return true }
        let target = spring.target
        if !state.ticked {
            // The frame the pulse arrives: Pop steps at once, behind the Delay, while a
            // Classic Animation starts from where it is and leaves its output unmoved.
            state.ticked = true
            if spring.style == .push {
                let before = state.pop
                stepMaterialPop(&state, target: target, dt: dt)
                state.clock = 0
                if state.pop != before { state.waiting = [.init(time: 0, value: state.pop)] }
                spring.velocity = state.popVelocity
            }
            spring.material = state
            return spring.style == .push && state.waiting.isEmpty && state.pop == target && spring.progress == target
        }
        if spring.style == .push {
            state.clock += dt
            if state.pop != target || state.popVelocity != 0 {
                let before = state.pop
                stepMaterialPop(&state, target: target, dt: dt)
                if state.pop != before {
                    if state.waiting.count == StandardPatches.OrigamiDelayState.limit { state.waiting.removeFirst() }
                    state.waiting.append(.init(time: state.clock, value: state.pop))
                }
            }
            // Delay releases at most one waiting value a frame, once it has waited 0.1 s.
            if let oldest = state.waiting.first, oldest.time + Material.pushDelay <= state.clock + Material.delayTolerance {
                spring.progress = oldest.value
                state.waiting.removeFirst()
            }
            spring.velocity = state.popVelocity
            spring.material = state
            return state.waiting.isEmpty && state.pop == target && spring.progress == target
        }
        state.elapsed += dt
        let presenting = target == 1
        let duration = presenting ? Material.modalInDuration : Material.modalOutDuration
        let percent = min(state.elapsed / duration, 1.0)
        let settled = OrigamiAnimation.floatsEqual(percent, 1)
        if settled {
            spring.progress = target
        } else {
            let curve = presenting ? Material.modalInCurve : Material.modalOutCurve
            let eased = OrigamiAnimation.ease(curve, state.from, target, percent)
            spring.progress = eased.isFinite ? eased : target
        }
        spring.velocity = 0
        spring.material = state
        return settled
    }

    /// One frame of material.Screen Push's Pop Animation.
    private func stepMaterialPop(_ state: inout Material, target: Double, dt: Double) {
        var value = state.pop, velocity = state.popVelocity
        OrigamiAnimation.popStep(value: &value, velocity: &velocity, target: target,
                                 tension: Self.materialPush.tension, friction: Self.materialPush.friction, dt: dt)
        if !value.isFinite || !velocity.isFinite {
            state.pop = target
            state.popVelocity = 0
            return
        }
        if abs(value - target) < OrigamiAnimation.valueTolerance { value = target }
        if value == target && abs(velocity) < OrigamiAnimation.velocityTolerance { velocity = 0 }
        state.pop = value
        state.popVelocity = velocity
    }

    /// Where a material.Screen sits: Push slides a screen width in from the right at full
    /// opacity, Modal rises 100 points and fades in, and neither moves what is underneath.
    private func materialPlacement(style: Style, progress: Double, in size: Size2) -> Placement {
        let shown = progress.clampedFinite(-0.25...1.25)
        var placement = Placement(visible: shown != 0)
        switch style {
        case .push: placement.offset.x = (1 - shown) * size.width
        case .modal:
            placement.offset.y = (1 - shown) * Self.materialModalRise
            placement.opacity = shown.clampedFinite(0...1)
        default: break
        }
        return placement
    }

    /// An ios.Screen keeps the screens beneath it drawn, including their live X Offset.
    /// A native transition, an instant replacement or a material.Screen starts a new base.
    var drawnStack: ArraySlice<Entry> {
        let base = stack.lastIndex { !$0.origamiTiming || $0.material || $0.style == .replace }
        return stack[(base ?? stack.startIndex)...]
    }

    /// Where a screen is, on a device of a size.
    public func placement(of page: LayerID, in size: Size2) -> Placement {
        if let spring = springs[page] {
            if spring.material != nil {
                return materialPlacement(style: spring.style, progress: spring.progress, in: size)
            }
            let shown = spring.progress.clampedFinite(0...1)
            // ios.Screen starts 40% farther away on entry only. The screen
            // underneath moves through its X Offset input, not native parallax.
            let travel = (spring.target == 1 ? 1.4 : 1) * (1 - shown)
            var placement = Placement(visible: shown > 0 && (spring.target == 1 || shown >= 0.001))
            if spring.style == .push { placement.offset.x = travel * size.width }
            else { placement.offset.y = travel * size.height }
            return placement
        }
        if springs.values.contains(where: { $0.under == page }) {
            return Placement(visible: true)
        }
        guard let move, move.over == page || move.under == page else {
            return Placement(visible: drawnStack.contains { $0.page == page })
        }
        if move.material, move.over == page {
            return materialPlacement(style: move.style, progress: move.shown, in: size)
        }
        var placement = Placement(visible: true)
        let shown = move.shown.clampedFinite(-0.25...1.25)
        if move.over == page {
            switch move.style {
            case .push: placement.offset.x = (1 - shown) * size.width
            case .modal: placement.offset.y = (1 - shown) * size.height
            case .fade: placement.opacity = shown.clampedFinite(0...1)
            // Both stay where they rest: the runtime blends what is on them.
            case .replace, .morph: break
            }
        } else if move.style == .push && !move.origamiTiming {
            placement.offset.x = -Navigation.parallax * shown * size.width
        }
        return placement
    }

    /// Whether a screen is drawn over what floats over every screen (a tab bar): one
    /// presented with Modal covers everything, as a sheet does on iPhone, and so does one
    /// leaving that way.
    public func coversEverything(_ page: LayerID) -> Bool {
        if let spring = springs[page] { return spring.style == .modal }
        if let move, move.over == page { return move.style == .modal }
        return stack.contains { $0.page == page && $0.style == .modal }
    }

    /// How much of an imported screen is in place: its own spring's Progress, 1 while it
    /// is presented, 0 while it is not. A screen keeps its own Progress under another.
    public func importedPresence(of page: LayerID) -> Double {
        if let spring = springs[page] {
            // material.Screen's Progress, and what it drives, may pass its ends as the
            // spring settles; ios.Screen's stays between them.
            if spring.material != nil { return spring.progress.clampedFinite }
            return spring.progress.clampedFinite(0...1)
        }
        if springMove == nil, let move, move.origamiTiming, move.over == page {
            return move.material ? move.shown.clampedFinite : move.shown.clampedFinite(0...1)
        }
        return stack.contains { $0.page == page } ? 1 : 0
    }

    /// Whether an imported screen is presented: on the stack from the frame it starts
    /// arriving until the frame it starts leaving.
    public func presented(of page: LayerID) -> Bool {
        stack.contains { $0.page == page }
    }

    func importedPush(of page: LayerID) -> (progress: Double, presenting: Bool)? {
        if let spring = springs[page], spring.style == .push, spring.material == nil {
            return (spring.progress.clampedFinite(0...1), spring.target == 1)
        }
        // Only ios.Screen draws the Push edge shadow; material.Screen has none.
        if let move, move.origamiTiming, !move.material, move.over == page, move.style == .push {
            return (move.shown.clampedFinite(0...1), false)
        }
        return nil
    }

    func isOrigamiTimed(_ page: LayerID) -> Bool {
        if springs[page] != nil { return true }
        return stack.last?.page == page && (stack.last?.origamiTiming == true || stack.last?.material == true)
    }

    /// Screens whose own imported spring is still moving.
    var transitioningPages: [LayerID] { Array(springs.keys) }

    /// How much of a screen is in place, from 0 to 1: what a Navigate patch reports.
    public func presence(of page: LayerID) -> Double {
        if let move {
            if move.over == page { return move.shown.clampedFinite(0...1) }
            if move.under == page { return 1 - move.shown.clampedFinite(0...1) }
        }
        return page == current ? 1 : 0
    }
}
