import Foundation

/// Origami's Scroll patch (`ScrollPatch.cpp`), frame for frame: the same per-frame touch
/// deltas, direction locking, velocity from the last six touch samples, UIKit decay,
/// rubber banding (a Runge-Kutta spring on a 1 ms step) and paging, so a scroll imported
/// from Origami moves as it did there.
///
/// It knows nothing of layers or patches. The host says, every frame, where the finger is
/// and how big the content and its viewport are; positions are in Origami's terms: the
/// content's offset from the start of the scroll, zero or negative while the content is
/// inside its bounds, converted to and from the content layer's anchor.
struct OrigamiScroll: Sendable {
    enum Style: Int, Sendable { case off = 0, free = 1, paged = 2 }

    struct Settings: Sendable, Equatable {
        var directionalLock = true
        /// Origami's jump styles: 0 animates for 0.3 s, 1 (the default) is instant.
        var animatedJumpX = false, animatedJumpY = false
        var jumpPosition = SIMD2<Double>.zero
        var jumpX = false, jumpY = false
        var pagePadding = SIMD2<Double>.zero
        var pageSize = SIMD2<Double>.zero
        var contentSize = SIMD2<Double>.zero
        /// "Fast" decelerates at 0.99 a millisecond instead of 0.998.
        var fastDeceleration = false
    }

    struct Frame: Sendable {
        var dt: Double
        var time: Double
        /// The finger on the content, or nil while none is down.
        var touch: SIMD2<Double>?
        var handedOff = false
        var xStyle: Style
        var yStyle: Style
        var settings: Settings
        /// The content layer's size, its anchor, and the padding its own layout takes.
        var layerSize: SIMD2<Double>
        var anchor: SIMD2<Double> = .zero
        var edgePadding: SIMD2<Double> = .zero
        /// The viewport: the content layer's parent.
        var container: SIMD2<Double>
    }

    struct Output: Sendable {
        var position: SIMD2<Double>
        var page: SIMD2<Int>
        var velocity: SIMD2<Double>
        /// Whether anything is still moving, so the next frame must run.
        var needsFrame: Bool
    }

    private enum Touches { case none, began, moved, ended }
    private enum Lock { case none, vertical, horizontal }

    /// How many frames this scroll has run: the first two put it at its start.
    private(set) var frameNumber = 0
    private(set) var position = SIMD2<Double>.zero
    private(set) var velocity = SIMD2<Double>.zero
    private(set) var page = SIMD2<Int>.zero
    private(set) var isRubberBanding = false
    /// Whether a finger was on the content the last time it ran.
    private(set) var hadTouch = false
    private var touchInitialPosition = SIMD2<Double>.zero
    private var touchesState = Touches.none
    private var touchTimestamp = 0.0
    private var lockedDirection = Lock.none
    private var jumpOffsetRemaining = SIMD2<Double>.zero
    private var jumpOffset = SIMD2<Double>.zero
    private var startingJumpPosition = SIMD2<Double>.zero
    private var changedPage = false
    private var solver = Solver()
    private var touchLocation = SIMD2<Double>.zero
    private var previousTouchLocations: [SIMD2<Double>] = []

    // MARK: Constants (ScrollPatch.cpp)

    static let tolerance = 0.01
    /// `kJumpAnimationDuration` is the single float 0.30f.
    static let jumpDuration = Double(Float(0.30))
    /// `kRubberBandConstant` is the single float 0.55f, promoted to double in the drag's damping.
    static let rubberBandConstant = Double(Float(0.55))
    static let previousTouchLocationCount = 6
    static let minimumVelocityForPreviousTouchLocations = 1.0
    /// UIKit's rubber banding: spring speed 5, no bounciness, mass 1. `ScrollPatch.cpp` declares
    /// them `const double` but initialises them with single-float literals (`26.70619f`), so the
    /// spring runs on their single values.
    static let rubberBandFriction = Double(Float(26.70619))
    static let rubberBandTension = Double(Float(193.41441))
    static let rubberBandMass = 1.0

    var isMoving: Bool {
        Self.isNonZero(velocity) || Self.isNonZero(jumpOffsetRemaining) || isRubberBanding
    }

    /// The arena can award the touch late. Measure the first delta from the prior
    /// sample, but lock direction from the original touch-down.
    mutating func touchDown(at location: SIMD2<Double>, origin: SIMD2<Double>, current: SIMD2<Double>) {
        touchesState = .began
        touchInitialPosition = origin
        // A down and move may arrive in one tick. A catch or transfer, however, has
        // no preceding delta: step records the current position exactly once.
        if previousTouchLocations.isEmpty {
            if location != current { setTouchLocation(location) } else { touchLocation = current }
        }
        velocity = .zero
        jumpOffsetRemaining = .zero
        // Direction locking starts over only when nothing is still rubber banding.
        if !isRubberBanding { lockedDirection = .none }
        hadTouch = true
    }

    /// What a disabled Scroll keeps: where it is and the page it is on.
    mutating func disable() {
        previousTouchLocations.removeAll()
        touchLocation = .zero
        touchInitialPosition = .zero
        velocity = .zero
        hadTouch = false
        touchesState = .none
        touchTimestamp = 0
        isRubberBanding = false
        lockedDirection = .none
        jumpOffsetRemaining = .zero
        jumpOffset = .zero
        startingJumpPosition = .zero
        solver.reset()
    }

    // MARK: Spring (spring_solver.h)

    /// POP's spring: RK4 on a fixed 1 ms step, the remainder interpolated.
    private struct Solver: Sendable {
        var accumulated = 0.0

        static let step = Double(Float(0.001))
        static let maxStep = 30.0

        mutating func reset() { accumulated = 0 }

        private static func acceleration(_ p: Double, _ v: Double) -> Double {
            p * (-OrigamiScroll.rubberBandTension / OrigamiScroll.rubberBandMass)
                - v * (OrigamiScroll.rubberBandFriction / OrigamiScroll.rubberBandMass)
        }

        private static func integrate(_ p: inout Double, _ v: inout Double, _ dt: Double) {
            let a = (dp: v, dv: acceleration(p, v))
            let b = (dp: v + a.dv * dt * 0.5, dv: acceleration(p + a.dp * dt * 0.5, v + a.dv * dt * 0.5))
            let c = (dp: v + b.dv * dt * 0.5, dv: acceleration(p + b.dp * dt * 0.5, v + b.dv * dt * 0.5))
            let d = (dp: v + c.dv * dt, dv: acceleration(p + c.dp * dt, v + c.dv * dt))
            let dpdt = (a.dp + (b.dp + c.dp) * 2 + d.dp) * (1.0 / 6.0)
            let dvdt = (a.dv + (b.dv + c.dv) * 2 + d.dv) * (1.0 / 6.0)
            p += dpdt * dt
            v += dvdt * dt
        }

        mutating func advance(p: inout Double, v: inout Double, dt: Double) {
            guard dt <= Solver.maxStep else { return }
            accumulated += dt
            var previous = (p, v), current = (p, v)
            while accumulated >= Solver.step {
                previous = current
                Solver.integrate(&current.0, &current.1, Solver.step)
                accumulated -= Solver.step
            }
            let alpha = accumulated / Solver.step
            p = current.0 * alpha + previous.0 * (1 - alpha)
            v = current.1 * alpha + previous.1 * (1 - alpha)
        }
    }

    /// `ScrollPatch::rubberBand`: how far past its edge the content is after the spring
    /// pulled for `dt`, given how far it was (`p`, signed toward the edge) and how fast it
    /// was moving (`v`, which it updates). Origami passes these as single floats, and the
    /// spring steps whole milliseconds, so rounding them the same way keeps the steps the
    /// same.
    private mutating func rubberBand(dt: Double, p: Double, v: inout Double) -> Double {
        var p = Self.single(p)
        v = Self.single(v)
        if abs(p) < 1e-6, abs(v) < 1e-6 { return 0 }
        // The spring wants a positive distance and a velocity toward it as a negative one.
        let negative = p < 0
        if negative { p *= -1 } else { v *= -1 }
        var distance = p, speed = v
        solver.advance(p: &distance, v: &speed, dt: Self.single(dt))
        v = Self.single(speed)
        p = Self.single(distance)
        if negative { p *= -1 } else { v *= -1 }
        if abs(p) < 0.50 {
            p = 0
            v = 0
        }
        if abs(v) < 0.50 { v = 0 }
        if v.isNaN { v = 0 }
        return p
    }

    /// `ScrollPatch::decayScroll` (POP's decay): the position after `dt` seconds of friction.
    private static func decay(dt: Double, p: Double, v: inout Double, deceleration: Double) -> Double {
        let milliseconds = Float(dt) * 1000
        let kv = powf(Float(deceleration), milliseconds)
        let kx = Float(deceleration) * (1 - kv) / (1 - Float(deceleration))
        let v0 = Float(v) / 1000
        var next = v0 * kv * 1000
        if abs(next) < Float(tolerance) { next = 0 }
        v = Double(next)
        return Double(Float(p) + v0 * kx)
    }

    private static func single(_ value: Double) -> Double { Double(Float(value)) }

    /// C's `roundf`: rounded as a single float, halves away from zero.
    private static func singleRounded(_ value: Double) -> Double { Double(Float(value).rounded()) }

    private static func roundedPage(_ value: Double) -> Int {
        let rounded = singleRounded(value)
        return rounded.isFinite ? Int(max(-1e9, min(1e9, rounded))) : 0
    }

    private static func isNonZero(_ vector: SIMD2<Double>) -> Bool {
        abs(vector.x) >= tolerance || abs(vector.y) >= tolerance
    }

    private static func significant(_ value: Double) -> Bool {
        abs(value) >= tolerance && value > 0
    }

    private static func half(_ value: Double) -> Double { singleRounded(value * 2) / 2 }

    // MARK: Paging

    private static func targetPage(
        current: Int, paging: Bool, pages: Int, changed: Bool, position: Double, velocity: Double,
        parent: Double, dt: Double
    ) -> Int {
        guard paging, !changed else { return current }
        let acceleration = velocity * dt
        var target = current
        if acceleration > 4 {
            target -= 1
        } else if acceleration < -4 {
            target += 1
        } else if position < 0 {
            target = roundedPage(abs(position) / parent)
        }
        return min(max(0, target), pages - 1)
    }

    private struct Bounds { var x = 0.0, y = 0.0, z = 0.0, w = 0.0 }

    private static func scrollBoundary(
        page: Int, count: Int, layerSize: Double, origin: Double, parent: Double, container: Double,
        pageSize: Double, pagePadding: Double, edgePadding: Double, anchor: Double
    ) -> Double {
        let anchorOffset = (container - (pageSize + pagePadding * 2)) * anchor
        var boundary = origin - Double(page) * (parent - pagePadding)
        if page <= 0 {
            boundary -= anchorOffset
        } else if page < count {
            boundary += -anchorOffset + ((container - pageSize - edgePadding) / 2)
        } else {
            boundary += -anchorOffset + (container - (pageSize + pagePadding)) + pagePadding + edgePadding
        }
        // Not so far that there is room left over at the end.
        if count > 1 {
            let maxEdge = -(((pageSize * Double(count)) + (pagePadding * Double(count - 1)) + edgePadding) - container)
            return max(boundary, maxEdge)
        }
        return 0
    }

    private func scrollBoundaries(
        layerSize: SIMD2<Double>, pageSize: SIMD2<Double>, parent: SIMD2<Double>, container: SIMD2<Double>,
        anchor: SIMD2<Double>, position: SIMD2<Double>, velocity: SIMD2<Double>, dt: Double,
        pagingX: Bool, pagingY: Bool, pagePadding: SIMD2<Double>, edgePadding: SIMD2<Double>,
        page: inout SIMD2<Int>, changed: inout Bool
    ) -> Bounds {
        let size = SIMD2(max(layerSize.x, parent.x), max(layerSize.y, parent.y))
        var bounds = Bounds(x: 0, y: 0, z: size.x, w: size.y)
        func count(_ layer: Double, _ edge: Double, _ page: Double, _ padding: Double) -> Int {
            let value = Self.singleRounded((layer - edge) / (page + padding))
            return max(1, value.isFinite ? Int(max(-1e9, min(1e9, value))) : 1)
        }
        let pagesX = count(layerSize.x, edgePadding.x, pageSize.x, pagePadding.x)
        let pagesY = count(layerSize.y, edgePadding.y, pageSize.y, pagePadding.y)
        let targetX = Self.targetPage(
            current: page.x, paging: pagingX, pages: pagesX, changed: changed,
            position: position.x, velocity: velocity.x, parent: parent.x, dt: dt)
        let targetY = Self.targetPage(
            current: page.y, paging: pagingY, pages: pagesY, changed: changed,
            position: position.y, velocity: velocity.y, parent: parent.y, dt: dt)
        if !changed, pagingX || pagingY {
            page = SIMD2(targetX, targetY)
            changed = true
        }
        // Everything but the pages' own alignment is worked out at a (0, 0) anchor.
        if !pagingX {
            bounds.x = 0
            bounds.z = (bounds.z * -1) + parent.x + parent.x
        } else {
            bounds.x = Self.scrollBoundary(
                page: targetX, count: pagesX, layerSize: size.x, origin: 0, parent: parent.x, container: container.x,
                pageSize: pageSize.x, pagePadding: pagePadding.x, edgePadding: edgePadding.x, anchor: anchor.x)
            bounds.z = bounds.x + parent.x
        }
        if !pagingY {
            bounds.y = 0
            bounds.w = (bounds.w * -1) + parent.y + parent.y
        } else {
            bounds.y = Self.scrollBoundary(
                page: targetY, count: pagesY, layerSize: size.y, origin: 0, parent: parent.y, container: container.y,
                pageSize: pageSize.y, pagePadding: pagePadding.y, edgePadding: edgePadding.y, anchor: anchor.y)
            bounds.w = bounds.y + parent.y
        }
        bounds.x = Self.half(bounds.x)
        bounds.y = Self.half(bounds.y)
        bounds.z = Self.half(bounds.z)
        bounds.w = Self.half(bounds.w)
        return bounds
    }

    // MARK: Frame

    /// Runs one frame. A frame that has nothing to do (no finger, nothing moving, no jump)
    /// leaves everything as it was, as the patch is not evaluated then.
    mutating func step(_ f: Frame) -> Output {
        frameNumber += 1
        func unchanged() -> Output {
            Output(position: self.position, page: self.page, velocity: self.velocity, needsFrame: false)
        }
        guard f.dt.isFinite, f.dt > 0, f.container.x.isFinite, f.container.y.isFinite,
              abs(f.container.x) >= Self.tolerance, abs(f.container.y) >= Self.tolerance else { return unchanged() }
        let dt = f.dt, time = f.time
        let settings = f.settings

        if frameNumber <= 2 {
            // The first frame puts the content at the start; the second looks again at
            // what the layout made of it.
        } else if settings.jumpX || settings.jumpY {
        } else if f.touch != nil {
        } else if touchesState == .moved || touchesState == .ended || isMoving {
        } else {
            return unchanged()
        }

        var layerSize = f.layerSize
        var containerSize = f.container
        let anchorPoint = f.anchor
        let edgePadding = f.edgePadding
        var pageSize = containerSize
        let originalContainerSize = containerSize

        let previousHadTouch = hadTouch
        let numberOfTouches = f.touch == nil ? 0 : 1

        if Self.significant(settings.contentSize.x) { layerSize.x = settings.contentSize.x }
        if Self.significant(settings.contentSize.y) { layerSize.y = settings.contentSize.y }

        if f.xStyle == .paged {
            if Self.significant(settings.pageSize.x) {
                pageSize.x = settings.pageSize.x
                containerSize.x = settings.pageSize.x
            }
            if settings.pagePadding.x > 0 { containerSize.x += settings.pagePadding.x * 2 }
        }
        if f.yStyle == .paged {
            if Self.significant(settings.pageSize.y) {
                pageSize.y = settings.pageSize.y
                containerSize.y = settings.pageSize.y
            }
            if settings.pagePadding.y > 0 { containerSize.y += settings.pagePadding.y * 2 }
        }

        let isJumpingX = settings.jumpX, isJumpingY = settings.jumpY
        let isJumping = isJumpingX || isJumpingY

        let previousTouchesState = touchesState
        var currentTouchesState = Touches.none

        var position = self.position
        var velocity = self.velocity
        var lockedDirection = self.lockedDirection
        var currentPage = page
        var jumpOffsetRemaining = self.jumpOffsetRemaining

        if frameNumber <= 2 { position = .zero }

        // To a (0, 0) anchor, where the maths is.
        position = SIMD2(
            position.x - ((layerSize.x * anchorPoint.x) - (containerSize.x * anchorPoint.x)),
            position.y - ((layerSize.y * anchorPoint.y) - (containerSize.y * anchorPoint.y)))

        var currentTouchLocation = SIMD2<Double>.zero
        var delta = SIMD2<Double>.zero

        if let touch = f.touch {
            currentTouchLocation = touch
            if previousHadTouch {
                delta = currentTouchLocation - touchLocation
                velocity = delta / dt
            }
        } else if f.handedOff {
            // A transfer ends the drag without lifting. Clamp in zero-anchor coordinates
            // before restoring the layer's anchor, and leave the velocity to the new owner.
            velocity = .zero
            for axis in 0..<2 where (axis == 0 ? f.xStyle : f.yStyle) != .off {
                let low = min(0, containerSize[axis] - layerSize[axis])
                position[axis] = min(max(position[axis], low), 0)
            }
        } else if previousHadTouch {
            // The frame after the finger lifted: the speed of the last few samples, so a
            // flick that ended on two samples in the same place still has its momentum.
            velocity = velocityForPreviousTouchLocations(dt)
        }

        let previousTouchInitialPosition = touchInitialPosition
        switch previousTouchesState {
        case .none:
            if numberOfTouches > 0 {
                currentTouchesState = .began
                touchInitialPosition = currentTouchLocation
                clearTouchLocation()
                setTouchLocation(currentTouchLocation)
                velocity = .zero
                jumpOffsetRemaining = .zero
                // Direction locking starts over only when nothing is still rubber banding.
                if !isRubberBanding { lockedDirection = .none }
            }
        case .began, .moved:
            if previousHadTouch, numberOfTouches > 0 {
                setTouchLocation(currentTouchLocation)
                currentTouchesState = .moved
            } else if numberOfTouches == 0 {
                currentTouchesState = .ended
            }
        case .ended:
            if numberOfTouches > 0 {
                currentTouchesState = .none
                setTouchLocation(currentTouchLocation)
                velocity = .zero
            } else {
                currentTouchesState = .none
                touchTimestamp = time
                changedPage = false
            }
        }

        // Direction locking: deltas under 8 points say too little about where it is going.
        if settings.directionalLock, currentTouchesState == .moved, lockedDirection == .none {
            let absolute = previousTouchInitialPosition - currentTouchLocation
            if abs(absolute.x) > 8 || abs(absolute.y) > 8 {
                lockedDirection = abs(absolute.x) > abs(absolute.y) ? .horizontal : .vertical
            } else {
                delta = .zero
                velocity = .zero
            }
        }

        // Paging only counts while no finger is down: dragging is free.
        let pagingX = f.xStyle == .paged, pagingY = f.yStyle == .paged
        let boundaries = scrollBoundaries(
            layerSize: layerSize, pageSize: pageSize, parent: containerSize, container: originalContainerSize,
            anchor: anchorPoint, position: position, velocity: velocity, dt: dt,
            pagingX: pagingX && currentTouchesState == .none, pagingY: pagingY && currentTouchesState == .none,
            pagePadding: settings.pagePadding, edgePadding: edgePadding, page: &currentPage, changed: &changedPage)

        var rubberLeft = false, rubberRight = false, rubberTop = false, rubberBottom = false
        var overscroll = SIMD2<Double>.zero
        func dampen(_ delta: Double, _ container: Double) -> Double {
            let value = (delta * Self.rubberBandConstant * container) / (delta * Self.rubberBandConstant + container)
            return value.isNaN ? 0 : value
        }

        if (f.xStyle != .off && lockedDirection != .vertical) || (isRubberBanding && numberOfTouches == 0) {
            if position.x > boundaries.x, abs(position.x - boundaries.x) > Self.tolerance {
                delta.x = dampen(delta.x, containerSize.x)
                rubberLeft = true
                overscroll.x = boundaries.x - position.x
            }
            if position.x + containerSize.x < boundaries.z, abs(position.x + containerSize.x - boundaries.z) > Self.tolerance {
                delta.x = dampen(delta.x, containerSize.x)
                rubberRight = true
                overscroll.x = boundaries.z - containerSize.x - position.x
            }
        } else {
            delta.x = 0
            velocity.x = 0
        }
        if (f.yStyle != .off && lockedDirection != .horizontal) || (isRubberBanding && numberOfTouches == 0) {
            if position.y > boundaries.y, abs(position.y - boundaries.y) > Self.tolerance {
                delta.y = dampen(delta.y, containerSize.y)
                rubberTop = true
                overscroll.y = boundaries.y - position.y
            }
            if position.y + containerSize.y < boundaries.w, abs(position.y + containerSize.y - boundaries.w) > Self.tolerance {
                delta.y = dampen(delta.y, containerSize.y)
                rubberBottom = true
                overscroll.y = boundaries.w - containerSize.y - position.y
            }
        } else {
            delta.y = 0
            velocity.y = 0
        }

        let rubberBanding = rubberLeft || rubberRight || rubberTop || rubberBottom

        if isJumping {
            var jumpOffset = SIMD2<Double>.zero
            startingJumpPosition = position
            // Origami keeps the jump position, and the current one it measures from, as single floats.
            let jumpPosition = SIMD2(Self.single(settings.jumpPosition.x), Self.single(settings.jumpPosition.y))
            if isJumpingX {
                if !settings.animatedJumpX {
                    // Instant: the position is in the layer's own anchor space.
                    position.x = jumpPosition.x - ((layerSize.x * anchorPoint.x) - (containerSize.x * anchorPoint.x))
                } else {
                    let adjusted = Self.single(position.x + ((layerSize.x * anchorPoint.x) - (containerSize.x * anchorPoint.x)))
                    jumpOffset.x = jumpPosition.x - adjusted
                    jumpOffsetRemaining.x = jumpOffset.x
                }
            }
            if isJumpingY {
                if !settings.animatedJumpY {
                    position.y = jumpPosition.y - ((layerSize.y * anchorPoint.y) - (containerSize.y * anchorPoint.y))
                } else {
                    let adjusted = Self.single(position.y + ((layerSize.y * anchorPoint.y) - (containerSize.y * anchorPoint.y)))
                    jumpOffset.y = jumpPosition.y - adjusted
                    jumpOffsetRemaining.y = jumpOffset.y
                }
            }
            currentPage = SIMD2(Self.roundedPage(abs(position.x) / containerSize.x), Self.roundedPage(abs(position.y) / containerSize.y))
            delta = .zero
            velocity = .zero
            lockedDirection = .none
            touchTimestamp = time
            changedPage = false
            self.jumpOffset = jumpOffset
        } else if Self.isNonZero(jumpOffsetRemaining) {
            // Animated jumps take 0.3 s, a fixed share of the distance a frame.
            var step = SIMD2(
                self.jumpOffset.x / (Self.jumpDuration / dt),
                self.jumpOffset.y / (Self.jumpDuration / dt))
            if abs(jumpOffsetRemaining.x) - abs(step.x) < 0 { step.x = jumpOffsetRemaining.x }
            if abs(jumpOffsetRemaining.y) - abs(step.y) < 0 { step.y = jumpOffsetRemaining.y }
            jumpOffsetRemaining -= step
            // `easeSinusoidalInOut`'s `-total / 2.0 * (cos(M_PI * percent) - 1) + start` is one
            // expression, which clang contracts into a fused multiply-add.
            func eased(_ start: Double, _ end: Double, _ percent: Double) -> Double {
                let total = end - start
                return start.addingProduct(-total / 2, cos(Double.pi * percent) - 1)
            }
            // The share done is a single float, so the curve steps on float percentages.
            let percentX = Self.single((self.jumpOffset.x - jumpOffsetRemaining.x) / self.jumpOffset.x)
            if percentX.isFinite {
                position.x = eased(startingJumpPosition.x, startingJumpPosition.x + self.jumpOffset.x, percentX)
            }
            let percentY = Self.single((self.jumpOffset.y - jumpOffsetRemaining.y) / self.jumpOffset.y)
            if percentY.isFinite {
                position.y = eased(startingJumpPosition.y, startingJumpPosition.y + self.jumpOffset.y, percentY)
            }
            // Land exactly, not within the threshold.
            if !Self.isNonZero(jumpOffsetRemaining) {
                position.x = startingJumpPosition.x + self.jumpOffset.x
                position.y = startingJumpPosition.y + self.jumpOffset.y
            }
            delta = .zero
            velocity = .zero
            lockedDirection = .none
            touchTimestamp = time
            changedPage = false
        } else if numberOfTouches == 0, currentTouchesState == .none,
                  Self.isNonZero(velocity) || rubberLeft || rubberRight || rubberTop || rubberBottom {
            var vx = velocity.x, vy = velocity.y
            if previousTouchesState == .ended { solver.reset() }
            let deceleration = settings.fastDeceleration ? 0.99 : 0.998
            if rubberLeft {
                position.x = boundaries.x - rubberBand(dt: dt, p: overscroll.x, v: &vx)
            } else if rubberRight {
                position.x = boundaries.z - containerSize.x - rubberBand(dt: dt, p: overscroll.x, v: &vx)
            } else if f.xStyle != .off {
                position.x = Self.decay(dt: dt, p: position.x, v: &vx, deceleration: deceleration)
            }
            if rubberTop {
                position.y = boundaries.y - rubberBand(dt: dt, p: overscroll.y, v: &vy)
            } else if rubberBottom {
                position.y = boundaries.w - containerSize.y - rubberBand(dt: dt, p: overscroll.y, v: &vy)
            } else if f.yStyle != .off {
                position.y = Self.decay(dt: dt, p: position.y, v: &vy, deceleration: deceleration)
            }
            velocity = SIMD2(vx, vy)
        } else {
            position += delta
        }

        // Back to the layer's anchor.
        position = SIMD2(
            position.x + ((layerSize.x * anchorPoint.x) - (containerSize.x * anchorPoint.x)),
            position.y + ((layerSize.y * anchorPoint.y) - (containerSize.y * anchorPoint.y)))

        // At rest, on half points.
        if numberOfTouches == 0, abs(velocity.x) < 1e-6, abs(velocity.y) < 1e-6,
           abs(jumpOffsetRemaining.x) < 1e-6, abs(jumpOffsetRemaining.y) < 1e-6, !rubberBanding {
            position = SIMD2(Self.half(position.x), Self.half(position.y))
        }

        touchesState = currentTouchesState
        hadTouch = numberOfTouches > 0
        self.velocity = velocity
        self.position = position
        isRubberBanding = rubberBanding
        self.lockedDirection = lockedDirection
        self.jumpOffsetRemaining = jumpOffsetRemaining
        page = currentPage

        let needsFrame = isMoving || touchesState != .none || frameNumber == 1
        return Output(position: position, page: page, velocity: self.velocity, needsFrame: needsFrame)
    }

    // MARK: Touch samples

    /// Also sampled by the arena's pending candidate, before it can move the content.
    mutating func setTouchLocation(_ location: SIMD2<Double>) {
        previousTouchLocations.append(location)
        if previousTouchLocations.count > Self.previousTouchLocationCount { previousTouchLocations.removeFirst() }
        touchLocation = location
    }

    mutating func clearTouchLocation() {
        guard !previousTouchLocations.isEmpty else { return }
        touchLocation = .zero
        previousTouchLocations.removeAll(keepingCapacity: true)
    }

    private func velocityForPreviousTouchLocations(_ dt: Double) -> SIMD2<Double> {
        var result = SIMD2<Double>.zero
        var weightSum = 0.0
        let count = previousTouchLocations.count
        if count >= 2 {
            // Newer samples weigh more, so that neither a stop at the very end nor a
            // long-ago burst decides how fast it goes.
            for index in 1..<count {
                let weight = Double(index) / Double(count - 1)
                result += (previousTouchLocations[index] - previousTouchLocations[index - 1]) / dt * weight
                weightSum += weight
            }
            result /= weightSum
        }
        if abs(result.x) < Self.minimumVelocityForPreviousTouchLocations { result.x = 0 }
        if abs(result.y) < Self.minimumVelocityForPreviousTouchLocations { result.y = 0 }
        return result
    }
}
