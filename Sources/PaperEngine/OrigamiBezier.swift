import Foundation
import PaperModel

/// Origami's cubic Bézier timing curve, ported operation for operation from `BezierCurve`
/// (`xplat/diamond/foundation/foundation/bezier_functions.h`) so an imported prototype eases
/// as it did there (spec 7.9). It runs from (0, 0) to (1, 1); only the two handles move, and
/// unlike a CSS curve their X is not held to 0…1, so the curve can fold back on itself.
///
/// Origami's build compiles with clang's default `-ffp-contract=on`: each sum of products
/// below is fused into the product to its right, the left product first, exactly as
/// `resolve2DimensionalProgress` and `easeLinear` compile, so every value matches to the bit.
public struct OrigamiBezier: Sendable, Hashable {
    public var x1, y1, x2, y2: Double

    public init(x1: Double, y1: Double, x2: Double, y2: Double) {
        self.x1 = x1
        self.y1 = y1
        self.x2 = x2
        self.y2 = y2
    }

    /// `defaults::ControlPoint` in bezier_curve.cpp: float literals read as doubles, so the
    /// first handle sits at 0.17000000178813934, not 0.17.
    public static let defaultHandles = (x1: Double(Float(0.17)), y1: Double(Float(0.17)), x2: 0.0, y2: 1.0)

    /// `resolve2DimensionalProgress`: the point at curve parameter `t`, unclamped.
    public func point(_ t: Double) -> Point2 {
        let oneMinusT = 1.0 - t
        let oneMinusTPow2 = oneMinusT * oneMinusT
        let oneMinusTPow3 = oneMinusTPow2 * oneMinusT
        let tPow2 = t * t
        let tPow3 = tPow2 * t
        // (1−t)³·start + 3(1−t)²t·c1 + 3(1−t)t²·c2 + t³·end, with start (0, 0) and end (1, 1).
        func coordinate(_ start: Double, _ c1: Double, _ c2: Double, _ end: Double) -> Double {
            (3.0 * oneMinusTPow2 * t * c1).addingProduct(oneMinusTPow3, start)
                .addingProduct(3.0 * oneMinusT * tPow2, c2)
                .addingProduct(tPow3, end)
        }
        return Point2(x: coordinate(0, x1, x2, 1), y: coordinate(0, y1, y2, 1))
    }

    /// `resolve1DimensionalProgress`: the curve's height where its X is `x`. Below 0 it is
    /// the start's height and above 1 the end's; otherwise a binary search on the curve
    /// parameter stops within a millionth of `x`, so 0 and 1 land a hair inside the ends.
    /// A curve whose X cannot come that close between two neighbouring parameters (handles
    /// with X near ±10¹²) keeps Origami searching forever; here the search stops there.
    public func progress(_ x: Double) -> Double {
        if x < 0 { return point(0).y }
        if x > 1 { return point(1).y }
        let tolerance = 0.000001
        var lower = 0.0, upper = 1.0
        var percent = (upper + lower) / 2
        var found = point(percent)
        while abs(x - found.x) > tolerance {
            if x > found.x { lower = percent } else { upper = percent }
            let next = (upper + lower) / 2
            guard next != percent else { break }
            percent = next
            found = point(percent)
        }
        return found.y
    }

    /// `easeLinear` for a `Float`: `(total * percent) + start`, one fused multiply-add.
    static func linear(_ start: Double, _ end: Double, _ percent: Double) -> Double {
        start.addingProduct(end - start, percent)
    }

    /// `diamond::math::epsilonRound` with `FloatsEqual(double, double)` (utils/math.h):
    /// `l` when `v` is within a relative epsilon of it or closer than the least normal double.
    static func epsilonRound(_ v: Double, _ l: Double) -> Double {
        let difference = abs(v - l)
        return difference < Double.ulpOfOne * abs(v + l) || difference < Double.leastNormalMagnitude ? l : v
    }

    /// The Cubic Bezier Curve patch writes each output through `epsilonRound` to 0, then to 1.
    static func snapped(_ v: Double) -> Double { epsilonRound(epsilonRound(v, 0), 1) }

    /// `IPatchEvaluationContext::loopCount()`: the longest input loop, and at least one.
    static func loopCount(_ inputs: [[Value]]) -> Int {
        max(1, inputs.map(\.count).max() ?? 1)
    }

    /// `valueAtLoopIndex` read as a `Float`: a shorter loop repeats and an empty one reads 0.
    static func number(_ loop: [Value], _ row: Int) -> Double {
        loop.isEmpty ? 0 : loop[row % loop.count].numberValue
    }

    /// The curve whose four handle numbers start at input `first`.
    static func curve(_ inputs: [[Value]], _ row: Int, from first: Int) -> OrigamiBezier {
        OrigamiBezier(x1: number(inputs[first], row), y1: number(inputs[first + 1], row),
                      x2: number(inputs[first + 2], row), y2: number(inputs[first + 3], row))
    }

    /// The four handle inputs both patches share, in Origami's order (tags 10 to 13), which
    /// is also CSS's `cubic-bezier(x1, y1, x2, y2)`.
    static let handlePorts: [PortSpec] = [
        PortSpec("x1", "X1", .number, .number(defaultHandles.x1)),
        PortSpec("y1", "Y1", .number, .number(defaultHandles.y1)),
        PortSpec("x2", "X2", .number, .number(defaultHandles.x2)),
        PortSpec("y2", "Y2", .number, .number(defaultHandles.y2)),
    ]

    /// Native port ids by Origami port tag (`BezierCurvePatch::Ports` and
    /// `BezierCurveAnimationPatch::Ports` in bezier_curve.h).
    public static func port(tag: UInt64, input: Bool, animation: Bool) -> String? {
        switch (tag, input) {
        case (1, true): return animation ? "value" : "progress"
        case (2, true) where animation: return "duration"
        case (10, true): return "x1"
        case (11, true): return "y1"
        case (12, true): return "x2"
        case (13, true): return "y2"
        case (100, false): return animation ? "value" : "progress"
        case (101, false): return animation ? "path" : "point"
        default: return nil
        }
    }
}

extension StandardPatches {
    /// One loop row of `BezierCurveAnimationPatchState`.
    struct OrigamiBezierRow: Sendable {
        var existedLastFrame = false
        var smoothing = false
        var startValue = 0.0
        var startTime = 0.0
        var lastValue = 0.0
    }

    struct OrigamiBezierAnimationState: Sendable {
        var rows: [OrigamiBezierRow] = []
        /// What arrived on every input at the last evaluation, for `anyInputDirty`.
        var inputs: [[Value]]?
    }

    /// `BezierCurvePatch` (builtin 4025): stateless, every loop row with its own curve.
    static let origamiCubicBezier = PatchDefinition(
        kind: "origamiCubicBezier", name: "Cubic Bezier Curve", category: .animation,
        summary: "Reshapes a 0 to 1 progress with a cubic Bézier curve from (0, 0) to (1, 1), as Origami’s Cubic Bezier Curve does.",
        inputs: [PortSpec("progress", "Progress", .number)] + OrigamiBezier.handlePorts,
        outputs: [PortSpec("progress", "Progress", .number), PortSpec("point", "2D Progress", .point)]
    ).wholeLoop { ctx in
        let inputs = ctx.inputs
        ctx.outputs = (0..<OrigamiBezier.loopCount(inputs)).map { row -> [Value] in
            let curve = OrigamiBezier.curve(inputs, row, from: 1)
            let progress = OrigamiBezier.number(inputs[0], row)
            let point = curve.point(progress)
            return [.number(OrigamiBezier.snapped(curve.progress(progress))),
                    .point(Point2(x: OrigamiBezier.snapped(point.x), y: OrigamiBezier.snapped(point.y)))]
        }
    }

    /// `BezierCurveAnimationPatch` (builtin 4026): eases each loop row from where it is to its
    /// number along the curve over Duration. A change to any input of any row restarts every
    /// row that is still easing from where it is now (`anyInputDirty`), and a new row jumps.
    static let origamiCubicBezierAnimation = PatchDefinition(
        kind: "origamiCubicBezierAnimation", name: "Cubic Bezier Animation", category: .animation,
        summary: "Eases to its number over a duration along a cubic Bézier curve, as Origami’s Cubic Bezier Animation does.",
        inputs: [PortSpec("value", "Number", .number), PortSpec("duration", "Duration", .number, .number(0.4))]
            + OrigamiBezier.handlePorts,
        outputs: [PortSpec("value", "Value", .number), PortSpec("path", "Path", .point)]
    ).wholeLoop { ctx in
        let inputs = ctx.inputs, now = ctx.time
        let count = OrigamiBezier.loopCount(inputs)
        var state = ctx.state(as: OrigamiBezierAnimationState.self) ?? OrigamiBezierAnimationState()
        // EvalPort::writeLoop marks an input dirty only when its loop changed.
        let dirty = state.inputs.map { previous in
            previous.count != inputs.count || zip(previous, inputs).contains { old, new in
                old.count != new.count || zip(old, new).contains { !DelayState.same($0, $1) }
            }
        } ?? true
        state.inputs = inputs
        // EvalBuiltinInstance::resizePatchStates drops the states of rows that left and
        // starts new ones fresh; copyOutputLoop keeps earlier rows' outputs.
        if state.rows.count > count { state.rows.removeLast(state.rows.count - count) }
        while state.rows.count < count { state.rows.append(OrigamiBezierRow()) }
        var outputs = ctx.outputs
        if outputs.count > count { outputs.removeLast(outputs.count - count) }
        while outputs.count < count { outputs.append([.number(0), .point(.zero)]) }
        var anySmoothing = false
        for row in 0..<count {
            var rowState = state.rows[row]
            let end = OrigamiBezier.number(inputs[0], row)
            // A row that did not exist last frame jumps straight to its number.
            guard rowState.existedLastFrame else {
                rowState.existedLastFrame = true
                outputs[row] = [.number(end), .point(Point2(x: end, y: end))]
                rowState.lastValue = end
                state.rows[row] = rowState
                continue
            }
            let startValue: Double, startTime: Double
            if !rowState.smoothing || dirty {
                startValue = rowState.lastValue
                startTime = now
            } else {
                startValue = rowState.startValue
                startTime = rowState.startTime
            }
            let curve = OrigamiBezier.curve(inputs, row, from: 2)
            let duration = OrigamiBezier.number(inputs[1], row)
            let elapsed = now - startTime
            // std::min keeps a percent that is not a number, as Swift's min does.
            let percent = duration > Double.ulpOfOne ? min(elapsed / duration, 1.0) : 1.0
            let smoothing = percent < 1.0
            if smoothing {
                let eased = OrigamiBezier.linear(startValue, end, curve.progress(percent))
                let path = curve.point(percent)
                outputs[row] = [.number(eased), .point(Point2(x: OrigamiBezier.linear(startValue, end, path.x),
                                                             y: OrigamiBezier.linear(startValue, end, path.y)))]
                rowState.lastValue = eased
            } else {
                outputs[row] = [.number(end), .point(Point2(x: end, y: end))]
                rowState.lastValue = end
            }
            rowState.startValue = startValue
            rowState.startTime = startTime
            rowState.smoothing = smoothing
            state.rows[row] = rowState
            anySmoothing = anySmoothing || smoothing
        }
        ctx.outputs = outputs
        ctx.state = state
        ctx.wantsNextFrame = anySmoothing
    }
}
