import Foundation
import PaperModel

/// The text of Origami's Date & Time Formatter (DateTimeFormatterPatch.cpp).
private enum OrigamiDateTimeFormat {
    /// `formatPresets()`, in port order; the last, Custom, has no format of its own.
    static let presets = [
        "%-l:%M %p", "%-l:%M:%S %p", "%H:%M", "%H:%M:%S", "%Y-%m-%d", "%d-%m-%Y", "%m-%d-%Y",
        "%b %-d, %Y", "%-d %b, %Y", "%B %-d, %Y", "%-d %B, %Y", "%M:%S", "%-M:%S", "",
    ]

    static func text(time: Double, format: Double, custom: String) -> String {
        // The time is cut to whole seconds toward zero and kept to what gmtime takes:
        // 0 (January 1, 1970) to INT_MAX.
        var seconds = time_t(time.isFinite ? min(max(time, 0), Double(Int32.max)) : 0)
        // Value's Integer conversion (dconversion.cpp `floatToInteger`) snaps a number within
        // its accuracy of a whole one, then cuts it toward zero. A negative index compares as
        // unsigned, so it is Custom.
        let accuracy = format > 1000 ? 0.0001 : 0.00001
        let index = ((format / accuracy).rounded() * accuracy).rounded(.towardZero)
        var pattern = ""
        if index >= 0, index < Double(presets.count - 1) { pattern = presets[Int(index)] }
        if pattern.isEmpty { pattern = custom }
        var parts = tm()
        gmtime_r(&seconds, &parts)
        return withUnsafeTemporaryAllocation(of: CChar.self, capacity: 128) { buffer in
            let written = pattern.withCString { strftime(buffer.baseAddress, buffer.count, $0, &parts) }
            return String(decoding: UnsafeRawBufferPointer(buffer).prefix(written), as: UTF8.self)
        }
    }
}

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
    typealias Entry = (gray: Double, alpha: Double, radius: Double)
    // The Light Colors and Dark Colors multiplexers store exact byte fractions.
    // Keep them unrounded through animation and compositing.
    static let light: [Entry] = [
        (227 / 255, 0.42, 30), (227 / 255, 0.65, 50), (237 / 255, 0.80, 50),
        (250 / 255, 0.93, 20), (249 / 255, 0.94, 50),
    ]
    static let dark: [Entry] = [
        (42 / 255, 0.45, 30), (17 / 255, 0.65, 50), (24 / 255, 0.70, 50),
        (21 / 255, 0.85, 20), (29 / 255, 0.94, 20),
    ]

    /// Truncated and clamped like Origami's `clamp(v, lo, hi)`.
    static func index(_ value: Double, _ range: ClosedRange<Int>) -> Int {
        let clamped = value.isFinite ? min(max(value, Double(range.lowerBound)), Double(range.upperBound)) : Double(range.lowerBound)
        return Int(clamped)
    }
}

/// ios.Material eases the selected color and radius before applying Fade. Changing
/// appearance can retarget the color without restarting an in-flight radius change.
private struct MaterialTintAnimation: Sendable {
    typealias Entry = MaterialTintPalette.Entry
    var current: Entry
    private var start: Entry
    private var target: Entry
    private var colorTime = 0.0
    private var radiusTime = 0.0

    init(_ entry: Entry) {
        current = entry
        start = entry
        target = entry
    }

    mutating func advance(to entry: Entry, at time: Double) {
        if target.gray != entry.gray || target.alpha != entry.alpha {
            start.gray = current.gray
            start.alpha = current.alpha
            colorTime = time
        }
        if target.radius != entry.radius {
            start.radius = current.radius
            radiusTime = time
        }
        target = entry
        if current.gray != target.gray || current.alpha != target.alpha {
            current.gray = Self.ease(start.gray, target.gray, time - colorTime)
            current.alpha = Self.ease(start.alpha, target.alpha, time - colorTime)
        }
        if current.radius != target.radius {
            current.radius = Self.ease(start.radius, target.radius, time - radiusTime)
        }
    }

    private static func ease(_ start: Double, _ end: Double, _ elapsed: Double) -> Double {
        let percent = min(elapsed / 0.5, 1)
        return OrigamiAnimation.floatsEqual(percent, 1) ? end : OrigamiAnimation.ease(8, start, end, percent)
    }
}

extension StandardPatches {
    /// TransitionPatch passes through endpoints before clamping color inputs.
    /// FloatVec operators round the product before adding; scalars and dimensions fuse it.
    private static func origamiTransition(_ start: Value, _ end: Value, _ progress: Double) -> Value {
        if abs(progress) < Double.ulpOfOne || progress.isNaN { return start }
        if abs(progress - 1) < Double.ulpOfOne * abs(progress + 1) { return end }

        func mix(_ a: Double, _ b: Double) -> Double {
            if a == b { return a.clampedFinite }
            return a.addingProduct(b - a, progress).clampedFinite
        }
        func vector(_ a: Double, _ b: Double) -> Double {
            if a == b { return a.clampedFinite }
            return (a + (b - a) * progress).clampedFinite
        }
        switch (start, end) {
        case let (.number(a), .number(b)):
            return .number(mix(a, b))
        case let (.point(a), .point(b)):
            return .point(Point2(x: vector(a.x, b.x), y: vector(a.y, b.y)))
        case let (.size(a), .size(b)):
            return .size(Size2(width: mix(a.width, b.width), height: mix(a.height, b.height)))
        case let (.color(a), .color(b)):
            func channel(_ x: Double, _ y: Double) -> Double {
                vector(x.clampedFinite(0...1), y.clampedFinite(0...1))
            }
            return .color(ColorValue(red: channel(a.red, b.red), green: channel(a.green, b.green),
                                     blue: channel(a.blue, b.blue), alpha: channel(a.alpha, b.alpha)))
        case (.array, .array):
            let a = SpatialPatches.read(start), b = SpatialPatches.read(end)
            return SpatialPatches.pack(.init(vector(a.x, b.x), vector(a.y, b.y), vector(a.z, b.z)))
        default:
            return Value.lerp(start, end, progress)
        }
    }

    static let origamiPresentation: [PatchDefinition] = [
        PatchDefinition(kind: "splitInsets", name: "Split Insets", category: .math,
            summary: "Separates clockwise insets into four distances.",
            inputs: [PortSpec("edges", "Edges", .array)],
            outputs: [PortSpec("top", "Top", .number), PortSpec("right", "Right", .number),
                      PortSpec("bottom", "Bottom", .number), PortSpec("left", "Left", .number)]) { ctx in
            let edges = ctx.inputs[0].arrayValue
            for i in 0..<4 { ctx.outputs[i] = .number(edges.indices.contains(i) ? edges[i].numberValue : 0) }
        },
        PatchDefinition(kind: "origamiTransition", name: "Origami Transition", category: .animation,
            summary: "Maps progress onto a range using Origami’s interpolation.",
            inputs: [PortSpec("progress", "Progress", .number), .generic("start", "Start"), .generic("end", "End", .number(1))],
            outputs: [.generic("value", "Value")], genericTypes: blendable) { ctx in
            ctx.outputs[0] = origamiTransition(ctx.inputs[1], ctx.inputs[2], ctx.number(0))
        },
        PatchDefinition(kind: "transition3D", name: "3D Transition", category: .animation,
            summary: "Interpolates between two 3D vectors.",
            inputs: [SpatialPatches.number("progress", "Progress"), SpatialPatches.vector("start", "Start"),
                     SpatialPatches.vector("end", "End", .init(repeating: 1))],
            outputs: [SpatialPatches.vector("value", "Value")]) { ctx in
            ctx.outputs[0] = origamiTransition(ctx.inputs[1], ctx.inputs[2], ctx.number(0))
        },
        PatchDefinition(kind: "edgeInsets", name: "Edges", category: .math,
            summary: "Combines four margins in top, right, bottom, left order.",
            inputs: [PortSpec("top", "Top", .number), PortSpec("right", "Right", .number),
                     PortSpec("bottom", "Bottom", .number), PortSpec("left", "Left", .number)],
            outputs: [PortSpec("edges", "Edges", .array)]) { ctx in ctx.outputs[0] = .array(ctx.inputs) },
        PatchDefinition(kind: "keyboardInfo", name: "Keyboard Info", category: .input,
            summary: "Reports the keyboard settings, covered height, opening progress and keyboard taps.",
            outputs: [PortSpec("type", "Type", .number), PortSpec("appearance", "Appearance", .number),
                      PortSpec("height", "Height", .number), PortSpec("progress", "Progress", .number),
                      PortSpec("tap", "Tap", .pulse)])
            .device(nil, outputs: ["keyboard.type", "keyboard.appearance", "keyboard.height", "keyboard.progress", "keyboard.tap"]),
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
            let target = (dark ? MaterialTintPalette.dark : MaterialTintPalette.light)[thickness]
            let radius: Double
            if absent {
                // Saved patches without a material input keep their white or black tint.
                ctx.state = nil
                ctx.outputs[0] = .color(ColorValue(white: appearance == 2 ? 0 : 1, alpha: fade.clampedFinite(0...1)))
                radius = target.radius
            } else {
                var animation = ctx.state(as: MaterialTintAnimation.self) ?? MaterialTintAnimation(target)
                animation.advance(to: target, at: ctx.time)
                ctx.state = animation
                let entry = animation.current
                ctx.wantsNextFrame = entry != target
                let alpha = (entry.alpha * fade.clampedFinite(0...1)).clampedFinite(0...1)
                ctx.outputs[0] = .color(ColorValue(red: entry.gray, green: entry.gray, blue: entry.gray, alpha: alpha))
                radius = entry.radius
            }
            let scale = fade.isFinite ? fade : 0
            ctx.outputs[1] = .number(min(max(radius * scale, 0), 80))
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
        // DateTimeFormatterPatch.cpp (Apache License 2.0, see LICENSE-Origami).
        PatchDefinition(kind: "origamiDateTimeFormatter", name: "Date & Time Formatter", category: .data,
            summary: "Formats whole seconds as a date, clock time or media time in UTC.",
            inputs: [PortSpec("time", "Time", .number), PortSpec("format", "Format", .number),
                     PortSpec("customFormat", "Custom Format", .text)],
            outputs: [PortSpec("text", "Text", .text)]) { ctx in
            ctx.outputs[0] = .text(OrigamiDateTimeFormat.text(time: ctx.number(0), format: ctx.number(1), custom: ctx.text(2)))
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
