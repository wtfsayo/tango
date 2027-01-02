import PaperModel

// Spec 6.4: the two Material components pick handles and feed Cubic Bezier Animation.
extension StandardPatches {
    private typealias MaterialCurve = (label: String, x1: Double, y1: Double, x2: Double, y2: Double)
    private static let materialDurations: [(label: String, seconds: Double)] = [
        ("Emphasized", 0.5), ("Emphasized Decelerate", 0.4), ("Emphasized Accelerate", 0.2),
        ("Standard", 0.3), ("Standard Decelerate", 0.25), ("Standard Accelerate", 0.2),
        ("Short 1", 0.05), ("Short 2", 0.1), ("Short 3", 0.15), ("Short 4", 0.2),
        ("Medium 1", 0.25), ("Medium 2", 0.3), ("Medium 3", 0.35), ("Medium 4", 0.4),
        ("Long 1", 0.45), ("Long 2", 0.5), ("Long 3", 0.55), ("Long 4", 0.6),
        ("Extra Long 1", 0.7), ("Extra Long 2", 0.8), ("Extra Long 3", 0.9), ("Extra Long 4", 1),
    ]

    static let origamiMaterial2EaseCurves = materialEase(version: 2, curves: [
        ("Standard", 0.4, 0, 0.2, 1), ("Decelerate", 0, 0, 0.2, 1),
        ("Accelerate", 0.4, 0, 1, 1), ("Emphasized", 0.2, 0, 0.2, 1),
    ])

    // The stock Standard and Emphasized pickers really do select the same handles.
    static let origamiMaterial3EaseCurves = materialEase(version: 3, curves: [
        ("Linear", 0, 0, 1, 1), ("Standard", 0.2, 0, 0, 1),
        ("Standard Accelerate", 0.3, 0, 1, 1), ("Standard Decelerate", 0, 0, 0, 1),
        ("Emphasized", 0.2, 0, 0, 1), ("Emphasized Decelerate", 0.05, 0.7, 0.1, 1),
        ("Emphasized Accelerate", 0.3, 0, 0.8, 0.15), ("Legacy", 0.4, 0, 0.2, 1),
        ("Legacy Decelerate", 0, 0, 0.2, 1), ("Legacy Accelerate", 0.4, 0, 1, 1),
    ])

    private struct MaterialEaseState: Sendable {
        var inputs: [[Value]] = []
        var animation = OrigamiBezierAnimationState()
    }

    private static func materialEase(version: Int, curves: [MaterialCurve]) -> PatchDefinition {
        let presets = version == 3
        let duration = presets
            ? PortSpec("duration", "Duration", .number, .number(1), options: materialDurations.map(\.label))
            : PortSpec("duration", "Duration", .number, .number(0.4))
        let easing = PortSpec(presets ? "easing" : "type", presets ? "Easing" : "Type", .number, options: curves.map(\.label))
        let animate = origamiCubicBezierAnimation.evaluateLoop!
        return PatchDefinition(
            kind: "origamiMaterial\(version)EaseCurves", name: "Material \(version) Ease Curves", category: .animation,
            summary: "Eases to a changing number with a Material \(version) timing curve.",
            inputs: [PortSpec("number", "Number", .number), duration, easing],
            outputs: [PortSpec("progress", "Progress", .number)] + (presets ? [PortSpec("path", "Path", .point)] : [])
        ).wholeLoop { ctx in
            var state = ctx.state(as: MaterialEaseState.self) ?? MaterialEaseState()
            let inputs: [[Value]]
            if state.inputs == ctx.inputs, let cached = state.animation.inputs {
                inputs = cached
            } else {
                // As in Option Picker, an empty option loop selects the first scalar.
                func pick<T>(_ options: [Value], _ table: [T]) -> [T] {
                    if options.isEmpty { return [table[0]] }
                    return options.map { table[min(max(OrigamiAnimation.integer($0.numberValue), 0), table.count - 1)] }
                }
                let seconds = presets ? pick(ctx.inputs[1], materialDurations).map { Value.number($0.seconds) } : ctx.inputs[1]
                let selected = pick(ctx.inputs[2], curves)
                inputs = [ctx.inputs[0], seconds, selected.map { .number($0.x1) }, selected.map { .number($0.y1) },
                          selected.map { .number($0.x2) }, selected.map { .number($0.y2) }]
                state.inputs = ctx.inputs
            }
            // Only changes to the resolved numbers restart the ease, not changes between equivalent presets.
            var timing = LoopContext(inputs: inputs, outputs: ctx.outputs, state: state.animation,
                                     dt: ctx.dt, time: ctx.time, valueType: .number)
            animate(&timing)
            state.animation = timing.state(as: OrigamiBezierAnimationState.self)!
            ctx.state = state
            if !presets {
                for row in timing.outputs.indices { timing.outputs[row].removeLast() }
            }
            ctx.outputs = timing.outputs
            ctx.wantsNextFrame = timing.wantsNextFrame
        }
    }
}
