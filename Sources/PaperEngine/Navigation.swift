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
    /// Origami's ios.Screen passes 30 points to its ios.EdgeSwipe as Edge Threshold: a
    /// swipe starts only from a frame whose pointer was nearer the left edge than that.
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
        /// as in Tango and in Origami's Screen with Edge Swipe on. An imported ios.Screen
        /// is dragged through its own `EdgeDrag`, not `Move`.
        var edgeSwipe = true
        /// Only this Navigate's live Transition, Edge Swipe and paired Dismiss
        /// apply, even when other Navigate patches target the same screen.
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

    /// A Pop Animation stops evaluating when stable, keeping its last velocity for
    /// the next change of target (BouncyPatch.cpp).
    private struct Track: Sendable, Equatable {
        var progress: Double
        var velocity = 0.0
        var settled = false

        mutating func step(to target: Double, spring: (tension: Double, friction: Double), dt: Double) {
            guard !settled else { return }
            OrigamiAnimation.popStep(value: &progress, velocity: &velocity, target: target,
                                     tension: spring.tension, friction: spring.friction, dt: dt)
            if !progress.isFinite || !velocity.isFinite {
                progress = target
                velocity = 0
            }
            if abs(progress - target) < OrigamiAnimation.valueTolerance { progress = target }
            settled = progress == target && abs(velocity) < OrigamiAnimation.velocityTolerance
        }
    }

    /// The Option Picker is *after* both animations (ios.Screen graph@248708,
    /// Android.diamond graph@38420). Changing Transition never retargets either.
    private struct ScreenSpring: Sendable, Equatable {
        var push: Track
        var modal: Track
        var target: Double
        var style: Style
        var under: LayerID
        var rank: Int
        var source: NodeID?
        var stepped = false
        var reported = false
        var material: Material?

        var progress: Double {
            style == .replace ? target : style == .push ? push.progress : modal.progress
        }

        var velocity: Double {
            style == .replace ? 0 : style == .push ? (material?.pop.velocity ?? push.velocity) : modal.velocity
        }

        /// An unselected animation can still be running after the visible one ends.
        var moving: Bool {
            style == .push ? !push.settled : style == .modal && !modal.settled
        }
    }

    static func iosScreenVisible(progress: Double, entering: Bool, push: Double) -> Bool {
        progress > 0 && (entering || push >= 0.001)
    }

    /// ios.EdgeSwipeDetection (191c1265) inside each ios.Screen (1aed3f0f): its Mouse
    /// reads the first touch, origami.Velocity (91638d30) takes the X difference from the
    /// previous frame, and Switch 2957995236479752706 turns Swiping on when the pointer
    /// moved right by more than 0.2 points from a frame nearer the left edge than the
    /// Edge Threshold, off when the touch lifts. Every instance reads the same pointer in
    /// the same frame, so one copy serves all of them.
    struct EdgePointer: Sendable, Equatable {
        /// Velocity's Delay 1. Nil before the first frame: Velocity is 0 on the first.
        var lastX: Double?
        /// Delay 1 17243678694883707709 of Less Than 3660038403524166859.
        var wasInEdge = false
        /// Pulse 4434927437237913178, which turns Swiping off when Left lifts.
        var wasDown = false
        /// And 131666737021001541 last frame: the Switch turns on only as it rises.
        var wasStarting = false
        var swiping = false
        /// This frame's Touch Velocity, in points since the last frame.
        var velocity = 0.0
        /// The device width the screens' Width inputs read.
        var width = 0.0

        /// One frame: whether a finger (or the left mouse button) is down, and its X from
        /// the device's centre, as Origami's Mouse reports it.
        mutating func sample(down: Bool, x: Double, width: Double) {
            let velocity = lastX.map { x - $0 } ?? 0
            self.velocity = velocity
            lastX = x
            let starting = down && velocity > 0.2 && wasInEdge
            if starting && !wasStarting {
                swiping = true
            } else if wasDown && !down {
                swiping = false
            }
            wasStarting = starting
            wasInEdge = x < width / -2 + Navigation.origamiEdgeWidth
            wasDown = down
            self.width = width
        }
    }

    /// One ios.Screen's ios.EdgeSwipe (95c72f96) and the switches that decide whether its
    /// Progress follows the drag. Dragging Progress replaces the Push spring's Progress
    /// from the first dragged frame until Present or Dismiss (Dismissed by Dragging), and
    /// Presented turns off the frame after Will Dismiss.
    struct EdgeDrag: Sendable, Equatable {
        /// Switch 12322144381017085102, the Interaction's Enable: on at Present, off at Dismiss.
        var interactive = false
        /// The touch the Interaction 9439918892733700469 holds: its Down.
        var touch: Int?
        /// Last frame's Dragging, for Delay 1 16171927739776609059 and Touch Up 8381312304377412062.
        var dragging = false
        /// Sample and Hold 7814672116491153889: the last dragged frame's Touch Velocity.
        var held = 0.0
        /// Smooth value on drag release's Output, which Add 16493913515592276249 reads a frame later.
        var output = 0.0
        /// Smooth Value 13038388072715677665.
        var smooth = 0.0
        /// Sticky Boundaries' origami.Velocity Delay 1; nil before its first frame.
        var lastAdd: Double?
        /// Delay 1 6263648890287185347: that velocity a frame late.
        var lastVelocity = 0.0
        /// Sample and Hold 17278111562313926733: the velocity held at Touch Up.
        var flick = 0.0
        /// Delay 18345849476889557794 (0.1 s, When Decreasing) on the Reset pulse: its last
        /// input, output and pending fall. A new rise cancels the previous fall.
        var wasReset = false
        var resetting = false
        var resetFall: Double?
        /// Will Dismiss, which the Presented Switch 18175113068238415166 reads on the next frame.
        var willDismiss = false
        /// Switch 10025496581458526091.
        var dismissedByDragging = false
        /// Switch 17538281250883072547, the "hold" in the screen's Enable, and Pulse
        /// 9583318007782151371's last Push Progress < 0.001. Tracked while dragged: a
        /// presented screen not dragged always has it on.
        var hold = true
        var wasBelow = false
        /// Dragging Progress 6000184441418622067: Progress of Output from Width to 0.
        var progress = 1.0

        /// One frame of ios.EdgeSwipe's body, from Dragging through Dragging Progress:
        /// Dragging is `touched` (Enable and Container touch) while the pointer is Swiping,
        /// and `present` is its Reset. Returns whether Dragging turned on this frame.
        mutating func swipe(_ touched: Bool, pointer: EdgePointer, present: Bool, clock: Double) -> Bool {
            let width = pointer.width
            let dragging = touched && pointer.swiping
            let touchUp = self.dragging && !dragging
            let started = dragging && !self.dragging
            // The first dragged frame's velocity is not sampled: it spans the last touch.
            if self.dragging && dragging {
                held = pointer.velocity
            } else if touchUp {
                held = 0
            }
            self.dragging = dragging
            let add = held + output
            // ios.Reset, then Clip between 0 and Width.
            let value = present ? 0 : add
            let position = value < 0 ? 0 : (width < value ? width : value)
            // ios.StickyBoundaries: where the screen lands once let go, from its Progress and
            // 12 times its last frame's movement, as shares of the width.
            let velocity = lastAdd.map { add - $0 } ?? 0
            lastAdd = add
            if touchUp {
                flick = lastVelocity
            } else if present {
                flick = 0
            }
            lastVelocity = velocity
            let beyond = width > 0 && Navigation.progress(add, from: 0, to: width) + flick / (width / 12) > 0.5
            willDismiss = beyond && touchUp
            // The Reset Delay passes a rise at once and holds a fall for 0.1 s.
            if present != wasReset {
                if !present && resetting {
                    resetFall = clock
                } else {
                    resetFall = nil
                    resetting = present
                }
                wasReset = present
            }
            if let fall = resetFall, fall + Navigation.edgeResetDelay <= clock + Material.delayTolerance {
                resetting = false
                resetFall = nil
            }
            // ios.Smoothvalueondragrelease: the finger's position while dragged (and while the
            // Reset Delay is on), otherwise Smooth Value towards it or the boundary chosen.
            smooth = Navigation.edgeSmooth(smooth, toward: dragging ? position : (beyond ? width : 0))
            output = dragging || resetting ? position : smooth
            progress = Navigation.progress(output, from: width, to: 0)
            return started
        }
    }

    struct EdgePulse: Sendable, Equatable {
        var present = false
        var dismiss = false
    }

    /// A material.Screen's transition, as Origami builds it: Push is a Pop Animation
    /// (Speed 20, Bounciness 1) behind a 0.1 s Delay, and Modal is a Classic Animation
    /// (0.4 s Exponential Out in, 0.25 s Exponential In out). Neither moves the screen
    /// underneath, and None switches at once through `Style.replace`.
    private struct Material: Sendable, Equatable {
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
        var elapsed: Double?
        /// Push: the Pop Animation behind the Delay, its clock, and the values waiting
        /// out the Delay in order. Reversing the target does not clear the queue.
        var pop: Track
        var clock = 0.0
        var waiting: [Sample] = []

        mutating func stepPush(_ push: inout Track, target: Double, dt: Double) {
            clock += dt
            let before = pop.progress
            pop.step(to: target, spring: Navigation.materialPush, dt: dt)
            if pop.progress != before {
                if waiting.count == StandardPatches.OrigamiDelayState.limit { waiting.removeFirst() }
                waiting.append(.init(time: clock, value: pop.progress))
            }
            // Delay releases at most one sample per frame (Android.diamond graph@46292).
            if let oldest = waiting.first, oldest.time + Self.pushDelay <= clock + Self.delayTolerance {
                push.progress = oldest.value
                waiting.removeFirst()
            }
            push.settled = waiting.isEmpty && pop.settled && push.progress == target
        }

        mutating func stepModal(_ modal: inout Track, target: Double, dt: Double) {
            // Classic Animation starts at the last output on the pulse frame.
            let time = elapsed.map { $0 + dt } ?? 0
            elapsed = time
            let presenting = target == 1
            let duration = presenting ? Self.modalInDuration : Self.modalOutDuration
            let percent = min(time / duration, 1.0)
            modal.settled = OrigamiAnimation.floatsEqual(percent, 1)
            let curve = presenting ? Self.modalInCurve : Self.modalOutCurve
            modal.progress = modal.settled ? target : OrigamiAnimation.ease(curve, from, target, percent)
        }
    }

    public private(set) var pages: [LayerID] = []
    public private(set) var stack: [Entry] = []
    public private(set) var move: Move?
    public private(set) var event: Event?
    /// The global Back event names its destination. Paired Dismiss outputs also
    /// need to know which screen finished leaving, even for simultaneous exits.
    private(set) var dismissed: Set<NodeID> = []
    /// Only a cabled style can select another animation during a move.
    var liveTransitions: [NodeID: LayerID] = [:]
    private func hasLiveTransition(_ source: NodeID?, on page: LayerID) -> Bool {
        guard let source else { return false }
        return liveTransitions[source] == page
    }

    private var springs: [LayerID: ScreenSpring] = [:]
    private struct Velocities: Sendable, Equatable {
        var push: Double
        var modal: Double
    }
    private var restVelocity: [LayerID: Velocities] = [:]
    /// The page whose spring the public `move` mirrors, when it is an imported one.
    private var springMove: LayerID?
    private var nextRank = 0
    /// Presented iOS screens share a pointer. Both styles listen for touches,
    /// but only Push can turn one into an edge swipe.
    private var edges: [LayerID: EdgeDrag] = [:]
    private var pointer = EdgePointer()
    /// The frame clock the Reset Delay reads, and each screen's edge state as the current
    /// frame began with the Present and Dismiss pulses it has had, so a pulse from a
    /// patch evaluates the frame again as Origami evaluates it once.
    private var edgeClock = 0.0
    private var edgeStarts: [LayerID: EdgeDrag] = [:]
    private var edgePulses: [LayerID: EdgePulse] = [:]
    /// Screens a Navigate or Navigate Back has moved since the prototype started. An
    /// imported material.Screen follows its Start State only until the first of them.
    private var navigated: Set<LayerID> = []
    /// Each screen's Starts Presented as its Navigate last read it.
    private var startStates: [LayerID: Bool] = [:]

    public init() {}

    public var hasPages: Bool { !pages.isEmpty }
    /// The screen on top: the one showing, or arriving.
    public var current: LayerID? { stack.last?.page }
    public var canGoBack: Bool { stack.count > 1 }
    /// The screen that is drawn over the others while one gives way to another.
    public var front: LayerID? {
        guard springs.values.contains(where: \.moving) else { return move?.over }
        var top = stack.last.map { ($0.page, $0.rank) }
        for (page, spring) in springs where spring.moving && (top == nil || spring.rank > top!.1) {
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
        springs = springs.filter { known.contains($0.key) && known.contains($0.value.under) }
        restVelocity = restVelocity.filter { known.contains($0.key) }
        edges = edges.filter { known.contains($0.key) }
        edgeStarts = edgeStarts.filter { known.contains($0.key) }
        edgePulses = edgePulses.filter { known.contains($0.key) }
        navigated = navigated.filter(known.contains)
        startStates = startStates.filter { known.contains($0.key) }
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
        dismissed.removeAll()
        springs.removeAll()
        restVelocity.removeAll()
        springMove = nil
        nextRank = 1
        stack = [Entry(page: page, style: .replace)]
        edges.removeAll()
        edgeStarts.removeAll()
        edgePulses.removeAll()
        navigated.removeAll()
        startStates.removeAll()
        pointer = EdgePointer()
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
        for screen in screens where screen.startsPresented == true && screen.id != first {
            let node = navigates.first { $0.kind == PatchKind.navigate && $0.layerID == screen.id }
            presentAtRest(screen.id, style: node?.inputs["style"].flatMap { Style.named($0.textValue) } ?? .push,
                          origamiTiming: node?.inputs["origamiTiming"]?.boolValue == true,
                          edgeSwipe: node?.inputs["edgeSwipe"]?.boolValue ?? true,
                          material: node?.inputs["material"]?.boolValue == true, source: node?.id)
        }
    }

    /// Puts a screen on the stack already in place, over the screens there, with no
    /// transition: how a prototype opens on a screen that starts presented, whether its
    /// layer says so (`Layer.startsPresented`) or its Navigate's Starts Presented input
    /// is on when the prototype starts. It keeps the style, timing and Edge Swipe given,
    /// so Navigate Back takes it away the way its Navigate brings it. A screen already
    /// on the stack, or not among the screens, is left as it is.
    public mutating func presentAtRest(
        _ page: LayerID, style: Style, origamiTiming: Bool = false, edgeSwipe: Bool = true,
        material: Bool = false, source: NodeID? = nil
    ) {
        guard pages.contains(page), !stack.contains(where: { $0.page == page }) else { return }
        var entry = Entry(page: page, style: style, edgeSwipe: edgeSwipe, source: source, rank: nextRank)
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

    /// Takes a screen off the stack at once, with no transition, uncovering the one
    /// beneath: a material.Screen whose Start State turns Dismissed before anything has
    /// navigated it. The first screen, with nothing beneath it, stays.
    public mutating func dismissAtRest(_ page: LayerID) {
        guard let index = stack.lastIndex(where: { $0.page == page }), index > 0, springs[page] == nil else { return }
        if let move, move.over == page || move.under == page { return }
        stack.remove(at: index)
    }

    /// Whether a Navigate or Navigate Back has moved this screen since the prototype started.
    public func hasNavigated(_ page: LayerID) -> Bool { navigated.contains(page) }

    /// Notes a screen's Starts Presented this frame, and says whether it changed since it
    /// was last noted. The first reading is no change.
    public mutating func noteStartState(_ page: LayerID, _ presented: Bool) -> Bool {
        defer { startStates[page] = presented }
        return startStates[page].map { $0 != presented } ?? false
    }

    /// Whether a finger at the left edge can drag the screen on top away: one that Tango
    /// pushed with edge swipe allowed, as on iPhone, with nothing else moving. Imported
    /// screens are dragged by their own ios.Screen edge swipe (`samplePointer`), and
    /// material.Screen has none.
    public var canSwipeBack: Bool {
        stack.count > 1 && stack.last?.style == .push && stack.last?.edgeSwipe == true
            && stack.last?.origamiTiming != true && (move == nil || move?.dragging == true)
    }

    /// Allows or forbids the edge swipe on a screen on the stack, as a live Edge Swipe
    /// input can change while the screen is showing. When `source` is given, only the
    /// entry put there by that Navigate patch is changed.
    public mutating func setEdgeSwipe(_ enabled: Bool, for page: LayerID, from source: NodeID? = nil) {
        for index in stack.indices where stack[index].page == page && stack[index].source == source && !stack[index].material {
            stack[index].edgeSwipe = enabled
        }
    }

    /// The Navigate that presented the page owns the selector, including after
    /// Dismiss has removed the entry but its animations are still running.
    mutating func selectTransition(_ style: Style, for page: LayerID, from source: NodeID) {
        guard style == .push || style == .modal || style == .replace else { return }
        if let index = stack.lastIndex(where: { $0.page == page && $0.source == source }),
           stack[index].origamiTiming || stack[index].material, stack[index].style != style {
            stack[index].style = style
            // Edge Swipe's Enable reads Transition this frame (ios.Screen graph@209852).
            // Re-evaluate from the same pointer sample, not from the previous style's drag.
            if edges[page] != nil { pulseEdge(page) }
        }
        if let spring = springs[page], spring.source == source, spring.style != style {
            springs[page]?.style = style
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
            move = Move(over: top, under: under, style: .push, back: false, shown: shown, velocity: 0,
                        response: Navigation.defaultResponse, dragging: true)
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
        guard pages.contains(page), let from = current else { return }
        navigated.insert(page)
        let imported = (origamiTiming || material) && (style == .push || style == .modal || style == .replace)
        guard from != page, !imported || !presented(of: page) else {
            // Present on a shown ios.Screen changes no spring, but still resets its edge
            // swipe and turns Dismissed by Dragging off.
            if let entry = stack.last(where: { $0.page == page }),
               entry.origamiTiming, !entry.material, entry.style != .replace || hasLiveTransition(entry.source, on: page) {
                pulseEdge(page, present: true)
            }
            return
        }
        let safeResponse = response.isFinite ? max(response, 0.01) : Navigation.defaultResponse
        if imported, style != .replace || hasLiveTransition(source, on: page) {
            // Imported screens keep their own spring: a screen already arriving or
            // leaving above this one is not cut short by this screen's arrival.
            if let existing = move, !existing.origamiTiming { finish() }
            let rank = nextRank
            nextRank += 1
            // material.Screen has no edge swipe: Android goes back through its nav bar.
            let entry = Entry(page: page, style: style, origamiTiming: true, edgeSwipe: edgeSwipe && !material,
                              source: source, rank: rank, material: material)
            stack.append(entry)
            startSpring(entry, over: from, target: 1, response: safeResponse)
            if !material { pulseEdge(page, present: true) }
            return
        }
        if imported, style == .replace {
            // None and desktop Instant switch this screen only, even when another
            // screen is moving. A new Instant presentation supersedes its own exit.
            if let existing = move, !existing.origamiTiming { finish() }
            if springs.removeValue(forKey: page) != nil { syncMoveWithSprings() }
            presentAtRest(page, style: style, origamiTiming: origamiTiming, material: material, source: source)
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
        let top = stack[stack.count - 1]
        if top.origamiTiming || (top.material && top.style == .replace) {
            dismissImported(at: stack.count - 1, response: response)
            return
        }
        navigated.insert(top.page)
        let safeResponse = response.isFinite ? max(response, 0.01) : Navigation.defaultResponse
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

    /// Dismiss is a screen input, not a request to pop whichever page is on top.
    /// Once the page leaves the stack, another pulse cannot restart its exit.
    mutating func dismissImported(_ page: LayerID, from source: NodeID, response: Double) {
        guard let index = stack.lastIndex(where: { $0.page == page }), index > 0,
              stack[index].source == source, stack[index].origamiTiming || stack[index].material else { return }
        dismissImported(at: index, response: response)
    }

    private mutating func dismissImported(at index: Int, response: Double) {
        let page = stack[index].page
        navigated.insert(page)
        leaveImported(at: index, response: response.isFinite ? max(response, 0.01) : Navigation.defaultResponse)
        if edges[page] != nil { pulseEdge(page, dismiss: true) }
    }

    /// Keep the departing screen's rank and motion, but uncover the new neighbour
    /// beneath any other transition. Otherwise a longer spring can show it again.
    private mutating func leaveImported(at index: Int, response: Double) {
        let top = stack.remove(at: index)
        let to = index > 0 ? stack[index - 1].page : top.page
        for page in springs.keys where springs[page]?.under == top.page {
            springs[page]?.under = to
        }
        if move?.under == top.page { move?.under = to }
        if top.style == .replace, !hasLiveTransition(top.source, on: top.page) {
            if let source = top.source { dismissed.insert(source) }
            event = .wentBack(to: current ?? to)
            fresh = true
            return
        }
        startSpring(top, over: to, target: 0, response: response)
    }

    private mutating func startSpring(_ entry: Entry, over under: LayerID, target: Double, response: Double) {
        let page = entry.page
        let rest = restVelocity.removeValue(forKey: page)
        // Turning around reuses each track's own value and velocity, not the
        // selected output. Only Classic Animation starts a new duration.
        var spring = springs.removeValue(forKey: page) ?? ScreenSpring(
            push: Track(progress: 1 - target, velocity: rest?.push ?? 0),
            modal: Track(progress: 1 - target, velocity: rest?.modal ?? 0),
            target: target, style: entry.style, under: under, rank: entry.rank, source: entry.source)
        spring.target = target
        spring.style = entry.style
        spring.under = under
        spring.rank = entry.rank
        spring.source = entry.source
        spring.reported = false
        spring.push.settled = false
        spring.modal.settled = false
        if entry.material {
            var state = spring.material ?? Material(pop: spring.push)
            state.pop.settled = false
            state.from = spring.modal.progress
            state.elapsed = nil
            spring.material = state
        } else {
            spring.material = nil
        }
        springs[page] = spring
        // An independent exit must not replace a native move above this screen.
        if let move, !move.origamiTiming { return }
        if spring.moving {
            springMove = page
            move = Move(over: page, under: under, style: spring.style, back: target == 0, shown: spring.progress,
                        velocity: spring.velocity, response: response, origamiTiming: true, material: entry.material)
        } else {
            syncMoveWithSprings()
        }
    }

    // MARK: ios.Screen edge swipe

    /// Where the pointer is this frame, for every imported screen's edge swipe: whether a
    /// finger (or the left mouse button) is down, and its X from the device's centre, as
    /// Origami's Mouse reports it. The runtime calls this before `beginTick`.
    mutating func samplePointer(down: Bool, x: Double, width: Double) {
        pointer.sample(down: down, x: x, width: width)
    }

    /// The content Interaction holds the first finger, but blocks touches from
    /// reaching screens behind it for as long as Present has enabled it.
    @discardableResult
    mutating func touchBegan(_ id: Int, onScreen page: LayerID) -> Bool {
        guard var edge = edges[page], edge.interactive else { return false }
        if edge.touch == nil {
            edge.touch = id
            edges[page] = edge
        }
        return true
    }

    /// A finger lifted or was cancelled: an Interaction holding it is no longer down.
    mutating func touchEnded(_ id: Int) {
        for (page, edge) in edges where edge.touch == id {
            edges[page]?.touch = nil
        }
    }

    /// Whether an imported screen is being dragged by its edge swipe this frame.
    func isDraggingBack(_ page: LayerID) -> Bool {
        edges[page]?.dragging == true
    }

    /// An imported screen whose Progress follows its edge swipe: from the first dragged
    /// frame until the next Present or Dismiss, finger down or not.
    private func draggedBack(_ page: LayerID) -> EdgeDrag? {
        guard let edge = edges[page], edge.dismissedByDragging else { return nil }
        let style = springs[page]?.style ?? stack.last(where: { $0.page == page })?.style
        return style == nil || style == .push ? edge : nil
    }

    /// One frame of every imported screen's edge swipe, before the patches. Presented
    /// turns off first for a screen whose Will Dismiss fired last frame.
    private mutating func advanceEdges(dt: Double) -> Bool {
        edgeStarts.removeAll(keepingCapacity: true)
        edgePulses.removeAll(keepingCapacity: true)
        guard !edges.isEmpty else { return false }
        if dt.isFinite { edgeClock += dt }
        var wants = false
        for page in edges.keys {
            guard let before = edges[page] else { continue }
            if before.willDismiss, let index = stack.lastIndex(where: { $0.page == page }) {
                leaveImported(at: index, response: Navigation.defaultResponse)
            }
            edgeStarts[page] = before
            evaluateEdge(page, present: false, dismiss: false)
            if let after = edges[page], after != before || after.resetFall != nil { wants = true }
        }
        return wants
    }

    /// A Present or Dismiss reached an imported iOS screen during the patches: its edge
    /// swipe takes this frame again with the pulse, as its graph sees both in one frame.
    private mutating func pulseEdge(_ page: LayerID, present: Bool = false, dismiss: Bool = false) {
        if let start = edgeStarts[page] {
            edges[page] = start
        } else {
            let start = edges[page] ?? EdgeDrag()
            edgeStarts[page] = start
            edges[page] = start
        }
        var pulse = edgePulses[page] ?? EdgePulse()
        pulse.present = pulse.present || present
        pulse.dismiss = pulse.dismiss || dismiss
        edgePulses[page] = pulse
        evaluateEdge(page, present: pulse.present, dismiss: pulse.dismiss)
    }

    /// One frame of ios.EdgeSwipe and the switches around it, as its graph wires them.
    private mutating func evaluateEdge(_ page: LayerID, present: Bool, dismiss: Bool) {
        guard var edge = edges[page] else { return }
        if present {
            edge.interactive = true
        } else if dismiss {
            // A disabled Interaction forgets its touch.
            edge.interactive = false
            edge.touch = nil
        }
        // Enable: Presented, Transition Push and Edge Swipe on. Container touch: the
        // Interaction's Down.
        let entry = stack.last { $0.page == page }
        let enabled = entry.map { $0.style == .push && $0.edgeSwipe } ?? false
        let started = edge.swipe(enabled && edge.interactive && edge.touch != nil, pointer: pointer,
                                 present: present, clock: edgeClock)
        if started {
            // A presented screen holds itself on; Dragging Progress takes over from here.
            edge.dismissedByDragging = true
            edge.hold = true
            edge.wasBelow = false
        } else if present || dismiss {
            edge.dismissedByDragging = false
        }
        if edge.dismissedByDragging {
            let below = edge.progress < 0.001
            if below && !edge.wasBelow { edge.hold = false }
            edge.wasBelow = below
        }
        edges[page] = edge
    }

    private static let edgeResetDelay = 0.1
    /// Smooth Value's Hysterisis input in ios.Smoothvalueondragrelease (06e4f655).
    private static let edgeRisingHysteresis = 0.6

    /// Origami's Progress patch: 0 when the range is empty.
    private static func progress(_ value: Double, from start: Double, to end: Double) -> Double {
        let divisor = end - start
        return abs(divisor) < .ulpOfOne ? 0 : (value - start) / divisor
    }

    /// One frame of the edge swipe's Smooth Value (SmoothPatch.cpp). Its saved port has
    /// only Rising Hysteresis; the missing Falling Hysteresis reads 0, so a fall lands at
    /// once (a let-go short of half way snaps home) while a rise keeps 0.6 of the gap.
    private static func edgeSmooth(_ previous: Double, toward input: Double) -> Double {
        guard !origamiFloatsEqual(input, previous) else { return previous }
        let hysteresis = input > previous ? edgeRisingHysteresis : 0
        // SmoothPatch rounds the input share before fusing the previous value's share.
        var next = ((1.0 - hysteresis) * input).addingProduct(previous, hysteresis)
        if !next.isFinite { next = input }
        return origamiFloatsEqual(input, next) ? input : next
    }

    /// diamond::math::FloatsEqual for doubles: relative to the values' size.
    private static func origamiFloatsEqual(_ a: Double, _ b: Double) -> Bool {
        let difference = abs(a - b)
        return difference < .ulpOfOne * abs(a + b) || difference < .leastNormalMagnitude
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
        if !kept {
            event = nil
            dismissed.removeAll(keepingCapacity: true)
        }
        let edgesMoving = advanceEdges(dt: dt)
        let springsMoving = stepSprings(dt: dt, deferLive: false)
        let moveMoving = stepActiveMove(dt: dt)
        return kept || edgesMoving || springsMoving || moveMoving
    }

    /// Fixed-style screens step before the patches. A live screen steps at its
    /// Navigate or paired Dismiss, after this frame's selector is available.
    mutating func beginTick(dt: Double) -> Bool {
        // An Instant Dismiss already reported completion at its patch's turn.
        dismissed.removeAll(keepingCapacity: true)
        let edgesMoving = advanceEdges(dt: dt)
        let springsMoving = stepSprings(dt: dt, deferLive: true)
        return edgesMoving || springsMoving
    }

    /// Step a newly triggered screen, or a live one once its selector has run.
    /// A paired Dismiss and Navigate can both reach here during the same tick.
    mutating func stepScreen(_ page: LayerID, from source: NodeID?, dt: Double) -> Bool {
        guard springs[page]?.stepped == false,
              source == nil || springs[page]?.source == source else { return false }
        stepSpring(page, dt: dt)
        syncMoveWithSprings()
        return true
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

    private mutating func stepSprings(dt: Double, deferLive: Bool) -> Bool {
        guard !springs.isEmpty else { return false }
        for page in Array(springs.keys) {
            if deferLive, let source = springs[page]?.source, liveTransitions[source] == page {
                springs[page]?.stepped = false
            } else {
                stepSpring(page, dt: dt)
            }
        }
        syncMoveWithSprings()
        return true
    }

    private mutating func stepSpring(_ page: LayerID, dt: Double) {
        guard var spring = springs.removeValue(forKey: page) else { return }
        spring.stepped = true
        let target = spring.target
        let live = hasLiveTransition(spring.source, on: page)
        if !dt.isFinite {
            spring.push = Track(progress: target, settled: true)
            spring.modal = spring.push
            spring.material = nil
        } else if spring.material != nil {
            if (live || spring.style == .push) && !spring.push.settled {
                spring.material!.stepPush(&spring.push, target: target, dt: dt)
            }
            if (live || spring.style == .modal) && !spring.modal.settled {
                spring.material!.stepModal(&spring.modal, target: target, dt: dt)
            }
        } else {
            // Push also gates a Modal's visibility, even when its faster exit
            // has carried the content below the drawing threshold.
            spring.push.step(to: target, spring: Self.screenSpring, dt: dt)
            if live || spring.style == .modal {
                spring.modal.step(to: target, spring: target == 0 ? Self.dismissSpring : Self.screenSpring, dt: dt)
            }
        }
        if !spring.moving && !spring.reported {
            spring.reported = true
            if target == 0, let source = spring.source { dismissed.insert(source) }
            event = target == 0 ? .wentBack(to: current ?? spring.under) : .arrived(page)
        }
        if spring.moving || (live && (!spring.push.settled || !spring.modal.settled)) {
            springs[page] = spring
        } else {
            restVelocity[page] = Velocities(push: spring.material?.pop.velocity ?? spring.push.velocity,
                                            modal: spring.modal.velocity)
        }
    }

    private mutating func syncMoveWithSprings() {
        if let move, !move.origamiTiming { return }
        if let page = springMove, let spring = springs[page], spring.moving {
            move?.style = spring.style
            move?.shown = spring.progress
            move?.velocity = spring.velocity
            move?.back = spring.target == 0
            move?.under = spring.under
        } else if let next = springs.lazy.filter({ $0.value.moving }).max(by: { $0.value.rank < $1.value.rank }) {
            springMove = next.key
            move = Move(over: next.key, under: next.value.under, style: next.value.style,
                        back: next.value.target == 0, shown: next.value.progress, velocity: next.value.velocity,
                        response: Navigation.defaultResponse, origamiTiming: true, material: next.value.material != nil)
        } else {
            move = nil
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
        let response = moving.response.isFinite ? max(moving.response, 0.01) : Navigation.defaultResponse
        let next = Spring.step(
            position: moving.shown, velocity: moving.velocity, target: target,
            response: response, dampingRatio: 1, dt: dt
        )
        moving.shown = next.position.clampedFinite
        moving.velocity = next.velocity.clampedFinite
        let settled = abs(moving.shown - target) < 0.001 && abs(moving.velocity) < 0.01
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
        // A drag also takes over Push Progress's hold gate for the other styles.
        if let edge = edges[page], edge.dismissedByDragging, !edge.hold { return Placement() }
        if let edge = draggedBack(page) {
            // Screen Progress is Dragging Progress; with Dismissed by Dragging on, the
            // content starts one width away, not 1.4. Enable needs the hold and a
            // Progress other than exactly 0.
            var placement = Placement(visible: edge.progress != 0)
            placement.offset.x = Self.screenOffset(size.width, progress: edge.progress)
            return placement
        }
        if let spring = springs[page], spring.moving {
            if spring.material != nil {
                return materialPlacement(style: spring.style, progress: spring.progress, in: size)
            }
            let shown = spring.progress.clampedFinite(0...1)
            // ios.Screen starts 40% farther away on entry only. The screen
            // underneath moves through its X Offset input, not native parallax.
            let distance = spring.target == 1 ? 1.4 : 1
            var placement = Placement(visible: Self.iosScreenVisible(
                progress: spring.progress, entering: spring.target == 1, push: spring.push.progress))
            if spring.style == .push { placement.offset.x = Self.screenOffset(distance * size.width, progress: shown) }
            else { placement.offset.y = Self.screenOffset(distance * size.height, progress: shown) }
            return placement
        }
        if springs.values.contains(where: { $0.moving && $0.under == page }) {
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

    // ios.Screen uses a Point Transition to zero. Multiplying the remaining
    // fraction instead can move the content just across a pixel boundary.
    private static func screenOffset(_ start: Double, progress: Double) -> Double {
        start - start * progress
    }

    /// Whether a screen is drawn over what floats over every screen (a tab bar): one
    /// presented with Modal covers everything, as a sheet does on iPhone, and so does one
    /// leaving that way.
    public func coversEverything(_ page: LayerID) -> Bool {
        if let spring = springs[page], spring.moving { return spring.style == .modal }
        if let move, move.over == page { return move.style == .modal }
        return stack.contains { $0.page == page && $0.style == .modal }
    }

    /// How much of an imported screen is in place: its own spring's Progress, 1 while it
    /// is presented, 0 while it is not. A screen keeps its own Progress under another.
    public func importedPresence(of page: LayerID) -> Double {
        if let edge = draggedBack(page) { return edge.progress }
        if let spring = springs[page] {
            // material.Screen's Progress, and what it drives, may pass its ends as the
            // spring settles; ios.Screen's stays between them.
            if spring.material != nil { return spring.progress.clampedFinite }
            return spring.progress.clampedFinite(0...1)
        }
        return stack.contains { $0.page == page } ? 1 : 0
    }

    /// Whether an imported screen is presented: on the stack from the frame it starts
    /// arriving until the frame it starts leaving.
    public func presented(of page: LayerID) -> Bool {
        stack.contains { $0.page == page }
    }

    /// An ios.Screen Push's backdrop and edge shadow: its Screen Progress, and whether
    /// Presented is on with Dismissed by Dragging off. material.Screen draws neither.
    func importedPush(of page: LayerID) -> (progress: Double, presenting: Bool)? {
        if let edge = draggedBack(page) { return (edge.progress, false) }
        if let spring = springs[page], spring.moving, spring.style == .push, spring.material == nil {
            return (spring.progress.clampedFinite(0...1), spring.target == 1)
        }
        return nil
    }

    func isOrigamiTimed(_ page: LayerID) -> Bool {
        if springs[page] != nil { return true }
        return stack.last?.page == page && (stack.last?.origamiTiming == true || stack.last?.material == true)
    }

    /// Include departing screens in presentation order until they finish moving.
    /// In particular, a modal dismissed underneath a push must not cover that push.
    var movingOrder: [(page: LayerID, rank: Int)]? {
        guard let top = stack.last, springs.values.contains(where: {
            $0.moving && $0.target == 0 && ($0.rank < top.rank || springs.count > 1)
        }) else { return nil }
        var order = stack.map { (page: $0.page, rank: $0.rank) }
        for (page, spring) in springs where spring.moving && spring.target == 0 {
            order.append((page, spring.rank))
        }
        order.sort { $0.rank < $1.rank }
        return order
    }

    /// How much of a screen is in place, from 0 to 1: what a Navigate patch reports.
    public func presence(of page: LayerID) -> Double {
        if let move {
            if move.over == page { return move.shown.clampedFinite(0...1) }
            if move.under == page { return 1 - move.shown.clampedFinite(0...1) }
        }
        return page == current ? 1 : 0
    }
}
