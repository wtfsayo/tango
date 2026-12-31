import Foundation
import PaperModel

private struct ShimmerAnimationState: Sendable {
    var progress = 0.0
    var actuallyShimmering = false
    var lastShimmering = false
    var lastAnd = false
    var fadeValue = 0.0
    var fadeVelocity = 0.0
    var fadeInitialized = false
}

/// Origami's Material tint, alpha and blur radius per thickness, from ios.Material's
/// light and dark tables. `absent` marks a materialTint saved without a material input.
private enum MaterialTintPalette {
    static let absent = -10000.0
    static let light: [(gray: Double, alpha: Double, radius: Double)] = [
        (0.890, 0.42, 30), (0.890, 0.65, 50), (0.929, 0.80, 50), (0.980, 0.93, 20), (0.976, 0.94, 50),
    ]
    static let dark: [(gray: Double, alpha: Double, radius: Double)] = [
        (0.165, 0.45, 30), (0.067, 0.65, 50), (0.094, 0.70, 50), (0.082, 0.85, 20), (0.114, 0.94, 20),
    ]

    /// Truncated and clamped like Origami's `clamp(v, lo, hi)`.
    static func index(_ value: Double, _ range: ClosedRange<Int>) -> Int {
        let clamped = value.isFinite ? min(max(value, Double(range.lowerBound)), Double(range.upperBound)) : Double(range.lowerBound)
        return Int(clamped)
    }
}

extension StandardPatches {
    static let origamiPresentation: [PatchDefinition] = [
        PatchDefinition(kind: "splitInsets", name: "Split Insets", category: .math,
            summary: "Separates clockwise insets into four distances.",
            inputs: [PortSpec("edges", "Edges", .array)],
            outputs: [PortSpec("top", "Top", .number), PortSpec("right", "Right", .number),
                      PortSpec("bottom", "Bottom", .number), PortSpec("left", "Left", .number)]) { ctx in
            let edges = ctx.inputs[0].arrayValue
            for i in 0..<4 { ctx.outputs[i] = .number(edges.indices.contains(i) ? edges[i].numberValue : 0) }
        },
        PatchDefinition(kind: "transition3D", name: "3D Transition", category: .animation,
            summary: "Interpolates between two 3D vectors.",
            inputs: [SpatialPatches.number("progress", "Progress"), SpatialPatches.vector("start", "Start"),
                     SpatialPatches.vector("end", "End", .init(repeating: 1))],
            outputs: [SpatialPatches.vector("value", "Value")]) { ctx in
            let start = SpatialPatches.read(ctx.inputs[1]), end = SpatialPatches.read(ctx.inputs[2])
            ctx.outputs[0] = SpatialPatches.pack(start + (end - start) * ctx.number(0))
        },
        PatchDefinition(kind: "edgeInsets", name: "Edges", category: .math,
            summary: "Combines four margins in top, right, bottom, left order.",
            inputs: [PortSpec("top", "Top", .number), PortSpec("right", "Right", .number),
                     PortSpec("bottom", "Bottom", .number), PortSpec("left", "Left", .number)],
            outputs: [PortSpec("edges", "Edges", .array)]) { ctx in ctx.outputs[0] = .array(ctx.inputs) },
        PatchDefinition(kind: "keyboardInfo", name: "Keyboard Height", category: .input,
            summary: "Reports the space covered by the software keyboard in prototype points.",
            outputs: [PortSpec("height", "Height", .number)]).device(nil, outputs: ["keyboard.height"]),
        PatchDefinition(kind: "layoutDirection", name: "Layout Direction", category: .utility,
            summary: "Switches between vertical, horizontal and wrapping layouts.",
            inputs: [PortSpec("direction", "Direction", .number)],
            outputs: [PortSpec("layout", "Layout", .text), PortSpec("axis", "Axis", .text)]) { ctx in
            ctx.outputs[0] = .text(ctx.number(0) == 2 ? "Wrap" : "Stack")
            ctx.outputs[1] = .text(ctx.number(0) == 0 ? "Vertical" : "Horizontal")
        },
        PatchDefinition(kind: "materialTint", name: "Material Tint", category: .math,
            summary: "Tints a material and sets its blur radius from appearance, fade and thickness.",
            inputs: [PortSpec("appearance", "Appearance", .number), PortSpec("fade", "Fade", .number, .number(0.5)),
                     PortSpec("material", "Material", .number, .number(MaterialTintPalette.absent))],
            outputs: [PortSpec("color", "Color", .color), PortSpec("blur", "Blur", .number)]) { ctx in
            let appearance = ctx.number(0)
            let fade = ctx.number(1)
            let material = ctx.number(2)
            let absent = material == MaterialTintPalette.absent
            let dark = MaterialTintPalette.index(appearance, 0...2) == 2
            let thickness = absent ? 2 : MaterialTintPalette.index(material, 0...4)
            let entry = (dark ? MaterialTintPalette.dark : MaterialTintPalette.light)[thickness]
            if absent {
                // Saved patches without a material input keep their white or black tint.
                ctx.outputs[0] = .color(ColorValue(white: appearance == 2 ? 0 : 1, alpha: fade.clampedFinite(0...1)))
            } else {
                let alpha = (entry.alpha * fade.clampedFinite(0...1)).clampedFinite(0...1)
                ctx.outputs[0] = .color(ColorValue(red: entry.gray, green: entry.gray, blue: entry.gray, alpha: alpha))
            }
            let scale = fade.isFinite ? fade : 0
            ctx.outputs[1] = .number(min(max(entry.radius * scale, 0), 80))
        },
        PatchDefinition(kind: "shimmerProgress", name: "Shimmer", category: .animation,
            summary: "Dims a black layer and sweeps a soft band across it, finishing the current sweep before stopping.",
            inputs: [PortSpec("trigger", "Shimmer", .bool), PortSpec("speed", "Speed", .number, .number(400)),
                     PortSpec("width", "Width", .number, .number(380)), PortSpec("length", "Length", .number, .number(0.5))],
            outputs: [PortSpec("progress", "Progress", .number),
                      PortSpec("active", "Shimmering", .bool),
                      PortSpec("base", "Base Fill", .color, .color(.black)),
                      PortSpec("slope", "Band Half Width", .number, .number(190))]) { ctx in
            func clean(_ value: Double) -> Double { value.isFinite ? value : 0 }
            let shimmering = ctx.bool(0)
            let speed = ctx.number(1)
            let width = ctx.number(2)
            let length = ctx.number(3)
            var state = ctx.state(as: ShimmerAnimationState.self) ?? ShimmerAnimationState()

            // Shimmer Animation's feedback loop moves progress by one frame of the sweep
            // and lets the current sweep wrap before a stop takes effect.
            let duration = clean(speed == 0 ? 0 : width / speed)
            let ratePerFrame = clean(clean(1.0 / 60.0) / duration)
            let rate = state.actuallyShimmering ? ratePerFrame : 0
            let next = clean(state.progress + rate)
            let wrapped = next > 1
            let progress = wrapped ? 0 : next
            let turnOn = shimmering && !state.lastShimmering
            let turnOff = wrapped && !shimmering && !state.lastAnd
            var actuallyShimmering = state.actuallyShimmering
            if turnOn { actuallyShimmering = true }
            else if turnOff { actuallyShimmering = false }

            // Pop Animation (bounciness 5, speed 10) drives Transition(1 → 0.5) for the base.
            let target = actuallyShimmering ? 1.0 : 0.0
            var fadeStable = true
            if !state.fadeInitialized {
                state.fadeValue = target
                state.fadeVelocity = 0
                state.fadeInitialized = true
            } else {
                let spring = OrigamiAnimation.popSpring(speed: 10, bounciness: 5)
                OrigamiAnimation.popStep(value: &state.fadeValue, velocity: &state.fadeVelocity, target: target,
                                         tension: spring.tension, friction: spring.friction, dt: ctx.dt)
                if !state.fadeValue.isFinite || !state.fadeVelocity.isFinite {
                    state.fadeValue = target
                    state.fadeVelocity = 0
                }
                fadeStable = OrigamiAnimation.isStable(value: [state.fadeValue], target: [target], velocity: [state.fadeVelocity])
                if fadeStable {
                    state.fadeValue = target
                    state.fadeVelocity = 0
                }
            }
            let fadeProgress = OrigamiAnimation.valueEqual([state.fadeValue], [target]) ? target : state.fadeValue
            let baseOpacity = 1 - 0.5 * fadeProgress

            state.progress = progress
            state.actuallyShimmering = actuallyShimmering
            state.lastShimmering = shimmering
            state.lastAnd = wrapped && !shimmering
            ctx.outputs[0] = .number(progress)
            ctx.outputs[1] = .bool(actuallyShimmering)
            ctx.outputs[2] = .color(ColorValue(white: 0, alpha: baseOpacity))
            ctx.outputs[3] = .number(clean(width * length))
            ctx.state = state
            ctx.wantsNextFrame = actuallyShimmering || !fadeStable
        },
        PatchDefinition(kind: "elapsedTime", name: "Elapsed Time", category: .data,
            summary: "Formats a video time as minutes and seconds.", inputs: [PortSpec("time", "Time", .number)],
            outputs: [PortSpec("text", "Text", .text)]) { ctx in
            let seconds = max(0, ctx.number(0).whole)
            ctx.outputs[0] = .text(String(format: "%02ld:%02ld", seconds / 60, seconds % 60))
        },
        PatchDefinition(kind: "textStyle", name: "Text Style", category: .data,
            summary: "Styles a range of characters in a text view.",
            inputs: [PortSpec("start", "Range Start", .number), PortSpec("length", "Range Length", .number, .number(1)),
                     PortSpec("font", "Font Name", .text), PortSpec("size", "Font Size", .number, .number(17)),
                     PortSpec("color", "Text Color", .color), PortSpec("background", "Background Color", .color, .color(.clear)),
                     PortSpec("stroke", "Stroke Color", .color), PortSpec("width", "Stroke Width", .number),
                     PortSpec("spacing", "Character Spacing", .number), PortSpec("decoration", "Decoration", .number),
                     PortSpec("transform", "Transform", .number)], outputs: [PortSpec("style", "Style", .array)]) { ctx in
            ctx.outputs[0] = .array([.array(ctx.inputs)])
        },
        PatchDefinition(kind: "textStyles", name: "Text Style Builder", category: .data,
            summary: "Combines range styles in order. Later styles take precedence.",
            inputs: [PortSpec("style", "Style", .array)], outputs: [PortSpec("styles", "Styles", .array)],
            variableInputs: VariableInputs(standard: 3, range: 1...24)) { ctx in
            ctx.outputs[0] = .array(ctx.inputs.flatMap(\.arrayValue))
        },
    ]
}
