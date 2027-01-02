import Foundation

/// Origami's animation arithmetic, ported operation for operation from its engine
/// (`xplat/diamond`) so an imported prototype keeps the timing it had there (spec 7.9).
/// Vectors are plain component arrays: a number has one, a point or size two, a color four.
public enum OrigamiAnimation {
    // MARK: Pop (foundation/pop_extras.cpp)

    private static let normalizationRange = 20.0
    private static let normalizationScale = 1.7
    private static let bouncinessNormalizedMin = 0.0
    private static let bouncinessNormalizedMax = 0.8
    private static let speedNormalizedMin = 0.5
    private static let speedNormalizedMax = 200.0
    private static let frictionInterpolationMax = 0.01

    private static func normalize(_ value: Double, _ start: Double, _ end: Double) -> Double {
        (value - start) / (end - start)
    }

    private static func project(_ n: Double, _ start: Double, _ end: Double) -> Double {
        start.addingProduct(n, end - start)
    }

    private static func quadraticOut(_ t: Double, _ start: Double, _ end: Double) -> Double {
        let u = 2 * t - t * t
        return ((1 - u) * start).addingProduct(u, end)
    }

    /// `b3_nobounce`: the friction that just stops a spring of this tension from bouncing.
    /// A tension that is not a number matches none of the source's ranges and gives 0.
    private static func noBounce(_ tension: Double) -> Double {
        // Clang contracts the cubic and linear products in pop_extras.cpp.
        // A one-ulp friction change persists through a screen's dismissal.
        func friction(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
            let quadratic = b * pow(tension, 2)
            return quadratic.addingProduct(a, pow(tension, 3)).addingProduct(c, tension) + d
        }
        if tension <= 18 { return friction(0.0007, -0.031, 0.64, 1.28) }
        if tension <= 44 { return friction(0.000044, -0.006, 0.36, 2) }
        if tension > 44 { return friction(0.00000045, -0.000332, 0.1078, 5.84) }
        return 0
    }

    /// `convertSpeedAndBouncinessToFrictionAndTension`: Pop Animation's spring for mass 1.
    public static func popSpring(speed: Double, bounciness: Double) -> (tension: Double, friction: Double) {
        var b = normalize(bounciness / normalizationScale, 0, normalizationRange)
        b = project(b, bouncinessNormalizedMin, bouncinessNormalizedMax)
        let s = normalize(speed / normalizationScale, 0, normalizationRange)
        let qcTension = project(s, speedNormalizedMin, speedNormalizedMax)
        let qcFriction = quadraticOut(b, noBounce(qcTension), frictionInterpolationMax)
        let tension = 194.0.addingProduct((qcTension - 30) / 50, 375 - 194)
        let friction = 25.0.addingProduct((qcFriction - 8) / 2, 25 - 19)
        return (tension, friction)
    }

    /// `convertTensionAndFrictionToBouncinessAndSpeed`, the inverse of `popSpring`.
    static func popSettings(tension: Double, friction: Double) -> (bounciness: Double, speed: Double) {
        let qcFriction = 8.0 + 2.0 * ((friction - 25.0) / (25.0 - 19.0))
        let qcTension = 30.0 + 50.0 * ((tension - 194.0) / (375.0 - 194.0))
        let noBounceFriction = noBounce(qcTension)
        let a = noBounceFriction - frictionInterpolationMax
        let b = 2 * (frictionInterpolationMax - noBounceFriction)
        let c = noBounceFriction - qcFriction
        let discriminant = (b * b - 4 * a * c).squareRoot()
        let first = (-b + discriminant) / (2 * a)
        let second = (-b - discriminant) / (2 * a)
        let normalized = second < bouncinessNormalizedMax ? second : first
        let bounciness = ((normalizationRange * normalizationScale) / (bouncinessNormalizedMax - bouncinessNormalizedMin))
            * (normalized - bouncinessNormalizedMin)
        let speed = ((normalizationRange * normalizationScale) / (speedNormalizedMax - speedNormalizedMin))
            * (qcTension - speedNormalizedMin)
        return (bounciness, speed)
    }

    /// `convertResponseAndDampingFraction`: SwiftUI's response and damping fraction as a
    /// tension, friction, bounciness and speed. Zero response has no spring at all.
    static func springSettings(response: Double, dampingFraction: Double, mass: Double)
        -> (tension: Double, friction: Double, bounciness: Double, speed: Double) {
        if isZero(response) { return (0, 0, 0, 0) }
        let tension = pow(2.0 * Double.pi / response, 2.0) * mass
        let friction = 4.0 * Double.pi * dampingFraction * mass / response
        let pop = popSettings(tension: tension, friction: friction)
        return (tension, friction, pop.bounciness, pop.speed)
    }

    /// `FluidSpringConverterPatch`: SwiftUI's `Spring(duration:bounce:)` as a response and
    /// damping fraction. Bounce is kept within −1…1; below zero the spring overdamps.
    static func fluidSettings(duration: Double, bounce: Double) -> (response: Double, damping: Double) {
        let response = atLeastZero(duration)
        let bounce = bounce < -1 ? -1 : 1 < bounce ? 1 : bounce
        let damping = bounce >= 0 ? 1.0 - bounce : 1.0 / (1.0 + bounce < 1e-4 ? 1e-4 : 1.0 + bounce)
        return (response.isFinite ? response : 0, damping.isFinite ? damping : 0)
    }

    /// `std::max(0.0, x)`, which keeps 0 for a number that is not one.
    static func atLeastZero(_ x: Double) -> Double { 0 < x ? x : 0 }

    /// `FluidSpringAnimationPatch`'s spring constants for mass 1.
    static func fluidSpring(response: Double, damping: Double) -> (stiffness: Double, damping: Double) {
        (pow(2.0 * Double.pi / response, 2.0), 4.0 * Double.pi * damping / response)
    }

    // MARK: Pop Animation (Engine/builtins/BouncyPatch.cpp)

    /// One frame of Pop Animation: eight explicit Euler steps of a unit-mass spring.
    /// A single component is Origami's `Float` and steps as `popStep(value:velocity:…)` does.
    /// A point, size, color or longer vector goes through `FloatVec` operators
    /// (`foundation/dmath.h`), each a function of its own, so clang fuses nothing and
    /// every product and sum rounds on its own.
    static func popStep(value: inout [Double], velocity: inout [Double], target: [Double],
                        tension: Double, friction: Double, dt: Double) {
        if value.count == 1 {
            popStep(value: &value[0], velocity: &velocity[0], target: target[0], tension: tension, friction: friction, dt: dt)
            return
        }
        for i in value.indices {
            for _ in 0..<8 {
                let acceleration = tension * (target[i] - value[i]) - friction * velocity[i]
                value[i] += dt / 8 * velocity[i]
                velocity[i] += acceleration * dt / 8
            }
        }
    }

    /// The `Float` loop as Origami's build compiles it: clang's default `-ffp-contract=on`
    /// fuses a product into the sum or difference of the same expression, taking the left
    /// product first, so `tension * (target - value) - friction * velocity` is one fused
    /// multiply-add over the rounded `friction * velocity`, and `value += dt / n * velocity`
    /// is another. `acceleration * dt / n` divides its product, so nothing fuses there.
    static func popStep(value: inout Double, velocity: inout Double, target: Double,
                        tension: Double, friction: Double, dt: Double) {
        for _ in 0..<8 {
            let acceleration = (-(friction * velocity)).addingProduct(tension, target - value)
            value.addProduct(dt / 8, velocity)
            velocity += acceleration * dt / 8
        }
    }

    // MARK: Stability (foundation/animation.h)

    static let velocityTolerance = 0.0001
    static let valueTolerance = 0.000001

    /// Whether an animation stops this frame: every component is still and on its target.
    static func isStable(value: [Double], target: [Double], velocity: [Double]) -> Bool {
        velocity.allSatisfy { abs($0) < velocityTolerance } && valueEqual(value, target)
    }

    static func valueEqual(_ a: [Double], _ b: [Double]) -> Bool {
        zip(a, b).allSatisfy { abs($0 - $1) < valueTolerance }
    }

    /// `math::FloatsEqual` and `FloatIsZero`, at the precision of a double.
    static func floatsEqual(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= Double.ulpOfOne }
    static func isZero(_ a: Double) -> Bool { floatsEqual(a, 0) }

    /// dconversion.cpp snaps to a decimal grid before converting a Float to an Integer.
    package static func integer(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        let accuracy = value > 1000 ? 0.0001 : 0.00001
        let snapped = (value / accuracy).rounded() * accuracy
        // Double(Int.max) rounds up to 2^63. Bound the snapped result before the cast.
        if snapped >= Double(Int.max) { return .max }
        if snapped <= Double(Int.min) { return .min }
        return Int(snapped)
    }

    // MARK: Curves (foundation/easing_functions.h)

    /// Origami's curve names, in the order of the Curve setting's numbers.
    static let curveNames = [
        "Linear", "Quadratic In", "Quadratic Out", "Quadratic In-Out", "Cubic In", "Cubic Out", "Cubic In-Out",
        "Exponential In", "Exponential Out", "Exponential In-Out", "Sinusoidal In", "Sinusoidal Out", "Sinusoidal In-Out",
    ]

    /// Robert Penner's easing equations as Origami writes them. A curve number outside
    /// the list is linear.
    static func ease(_ curve: Int, _ start: Double, _ end: Double, _ percent: Double,
                     classicScalar: Bool = false) -> Double {
        let total = end - start
        // Classic Animation's scalar C++ quadratic-in, quadratic-out and sinusoidal-out
        // fuse the final multiply and add. Vector operators and other patches stay separate.
        func offset(_ a: Double, _ b: Double) -> Double {
            classicScalar ? start.addingProduct(a, b) : a * b + start
        }
        switch curve {
        case 1:
            return offset(total * percent, percent)
        case 2:
            return offset(-total * percent, percent - 2)
        case 3:
            var p = percent * 2
            if p < 1 { return total / 2.0 * pow(p, 2) + start }
            p -= 1
            return -total / 2.0 * (p * (p - 2) - 1) + start
        case 4:
            return total * pow(percent, 3) + start
        case 5:
            return total * (pow(percent - 1, 3) + 1) + start
        case 6:
            var p = percent * 2
            if p < 1 { return total / 2.0 * pow(p, 3) + start }
            p -= 2
            return total / 2.0 * (pow(p, 3) + 2) + start
        case 7:
            return exponentialIn(start, end, percent)
        case 8:
            return exponentialOut(start, end, percent)
        case 9:
            if percent == 0 { return start }
            if percent == 1 { return end }
            let p = percent * 2
            if p < 1 { return exponentialIn(start, start + total * 0.5, p) }
            return exponentialOut(start + 0.5 * total, end, p - 1.0)
        case 10:
            return -total * cos(percent * (Double.pi / 2)) + total + start
        case 11:
            return offset(total, sin(percent * (Double.pi / 2)))
        case 12:
            return -total / 2.0 * (cos(Double.pi * percent) - 1) + start
        default:
            return (total * percent) + start
        }
    }

    private static func exponentialIn(_ start: Double, _ end: Double, _ percent: Double) -> Double {
        if percent == 0 { return start }
        let adjustment = pow(2, -10.0)
        let total = end - start
        let factor = pow(2, 10 * (percent - 1))
        let adjusted = (factor - adjustment) * 1.0 / (1 - adjustment)
        return start + total * adjusted
    }

    private static func exponentialOut(_ start: Double, _ end: Double, _ percent: Double) -> Double {
        if percent == 1 { return end }
        let adjustment = 1.0 / (1 - pow(2.0, -10.0))
        let total = end - start
        return start + total * (1 - pow(2, -10 * percent)) * adjustment
    }

    // MARK: Spring Animation (foundation/spring_solver.h)

    /// Origami's fixed-step RK4 spring. It steps a millisecond at a time and carries what is
    /// left of a frame into the next one, blending the last two steps for the frame itself.
    struct SpringSolver: Sendable {
        /// `0.001f`: a float literal stored in a double.
        static let step = Double(Float(0.001))
        static let maxStep = Double(Float(30))

        var stiffness = 0.0, damping = 0.0, mass = 1.0
        var accumulated = 0.0

        private func acceleration(_ p: Double, _ v: Double) -> Double {
            p * (-stiffness / mass) - v * (damping / mass)
        }

        private func integrate(_ p: inout Double, _ v: inout Double, _ dt: Double) {
            let ap = v, av = acceleration(p, v)
            let bp = v + av * (dt * 0.5), bv = acceleration(p + ap * (dt * 0.5), v + av * (dt * 0.5))
            let cp = v + bv * (dt * 0.5), cv = acceleration(p + bp * (dt * 0.5), v + bv * (dt * 0.5))
            let dp = v + cv * dt, dv = acceleration(p + cp * dt, v + cv * dt)
            let dpdt = (ap + (bp + cp) * 2.0 + dp) * (1.0 / 6.0)
            let dvdt = (av + (bv + cv) * 2.0 + dv) * (1.0 / 6.0)
            p = p + dpdt * dt
            v = v + dvdt * dt
        }

        /// Advances displacements `p` (target minus value) and their velocities `v` by `dt`.
        /// A step over thirty seconds leaves them where they are, as the source does.
        mutating func advance(p: inout [Double], v: inout [Double], dt: Double) {
            guard !(dt > Self.maxStep) else { return }
            accumulated += dt
            var previous = (p, v), current = (p, v)
            while accumulated >= Self.step {
                previous = current
                for i in current.0.indices { integrate(&current.0[i], &current.1[i], Self.step) }
                accumulated -= Self.step
            }
            let alpha = accumulated / Self.step
            for i in p.indices {
                p[i] = current.0[i] * alpha + previous.0[i] * (1 - alpha)
                v[i] = current.1[i] * alpha + previous.1[i] * (1 - alpha)
            }
        }
    }

    // MARK: Fluid Spring Animation (foundation/analytic_spring_solver.h)

    /// Advances displacements `p` (value minus target) and velocities `v` by the exact
    /// solution of a damped spring over `dt`.
    static func analyticAdvance(p: inout [Double], v: inout [Double], stiffness k: Double, damping b: Double,
                                mass m: Double, dt: Double) {
        let mass = m > 0 ? m : 1.0
        let wn = (k / mass).squareRoot()
        let denominator = 2.0 * (k * mass).squareRoot()
        let zeta = denominator > 0 ? b / denominator : 0
        guard dt > 0, !(wn <= 0) else { return }
        let a11, a12, a21, a22: Double
        if zeta < 1.0 - 1e-6 {
            let wd = wn * (1.0 - zeta * zeta).squareRoot()
            let decay = exp(-zeta * wn * dt)
            let c = cos(wd * dt), s = sin(wd * dt)
            let sOverWd = s / wd
            a11 = decay * (c + zeta * wn * sOverWd)
            a12 = decay * sOverWd
            a21 = decay * (-(wn * wn) * sOverWd)
            a22 = decay * (c - zeta * wn * sOverWd)
        } else if zeta <= 1.0 + 1e-6 {
            let decay = exp(-wn * dt)
            a11 = decay * (1.0 + wn * dt)
            a12 = decay * dt
            a21 = decay * (-(wn * wn) * dt)
            a22 = decay * (1.0 - wn * dt)
        } else {
            let disc = wn * (zeta * zeta - 1.0).squareRoot()
            let r1 = -zeta * wn + disc, r2 = -zeta * wn - disc
            let e1 = exp(r1 * dt), e2 = exp(r2 * dt)
            let inverse = 1.0 / (r1 - r2)
            a11 = (r1 * e2 - r2 * e1) * inverse
            a12 = (e1 - e2) * inverse
            a21 = (r1 * r2) * (e2 - e1) * inverse
            a22 = (r1 * e1 - r2 * e2) * inverse
        }
        for i in p.indices {
            let p0 = p[i], v0 = v[i]
            p[i] = killNaN(p0 * a11 + v0 * a12)
            v[i] = killNaN(p0 * a21 + v0 * a22)
        }
    }

    /// `killNaNs`: what is not a finite number becomes 0.
    static func killNaN(_ x: Double) -> Double { x.isFinite ? x : 0 }
}
