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
        let index = format.isFinite ? OrigamiAnimation.integer(format) : -1
        var pattern = ""
        if presets.indices.contains(index) { pattern = presets[index] }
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
    var lastWrapped = false
    var lastAnd = false
    var fadeValue = 0.0
    var fadeVelocity = 0.0
    var fadeInitialized = false
}

/// Origami's Material tint, alpha, blur radius and saturation per thickness, from ios.Material's
/// light and dark tables. `absent` marks a materialTint saved without a material input.
private enum MaterialTintPalette {
    static let absent = -10000.0
    typealias Entry = (gray: Double, alpha: Double, radius: Double, saturation: Double)
    // The Light Colors and Dark Colors multiplexers store exact byte fractions.
    // Keep them unrounded through animation and compositing.
    static let light: [Entry] = [
        (227 / 255, 0.42, 30, 1.2), (227 / 255, 0.65, 50, 1.25), (237 / 255, 0.80, 50, 1.4),
        (250 / 255, 0.93, 20, 1.5), (249 / 255, 0.94, 50, 2),
    ]
    static let dark: [Entry] = [
        (42 / 255, 0.45, 30, 1.15), (17 / 255, 0.65, 50, 1.5), (24 / 255, 0.70, 50, 1.4),
        (21 / 255, 0.85, 20, 1.7), (29 / 255, 0.94, 20, 1.3),
    ]

    /// Truncated and clamped like Origami's `clamp(v, lo, hi)`.
    static func index(_ value: Double, _ range: ClosedRange<Int>) -> Int {
        let clamped = value.isFinite ? min(max(value, Double(range.lowerBound)), Double(range.upperBound)) : Double(range.lowerBound)
        return Int(clamped)
    }
}

/// ios.Material runs independent Classic Animations before applying Fade. Changing
/// appearance can retarget the color and saturation without restarting a radius change.
private struct MaterialTintAnimation: Sendable {
    typealias Entry = MaterialTintPalette.Entry
    var current: Entry
    private var start: Entry
    private var target: Entry
    private var colorTime = 0.0
    private var radiusTime = 0.0
    private var saturationTime = 0.0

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
        if target.saturation != entry.saturation {
            start.saturation = current.saturation
            saturationTime = time
        }
        target = entry
        if current.gray != target.gray || current.alpha != target.alpha {
            current.gray = Self.ease(start.gray, target.gray, time - colorTime)
            current.alpha = Self.ease(start.alpha, target.alpha, time - colorTime)
        }
        if current.radius != target.radius {
            current.radius = Self.ease(start.radius, target.radius, time - radiusTime)
        }
        if current.saturation != target.saturation {
            current.saturation = Self.ease(start.saturation, target.saturation, time - saturationTime)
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
    static func origamiTransition(_ start: Value, _ end: Value, _ progress: Double,
                                  fourAxes: Bool = false, space: OrigamiColorSpace = .sRGB) -> Value {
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
        case let (.color(from), .color(to)):
            let a = space.sourceComponents(of: from), b = space.sourceComponents(of: to)
            func channel(_ x: Double, _ y: Double) -> Double {
                vector(x.clampedFinite(0...1), y.clampedFinite(0...1))
            }
            let mixed = ColorValue(red: channel(a.red, b.red), green: channel(a.green, b.green),
                                   blue: channel(a.blue, b.blue), alpha: channel(a.alpha, b.alpha))
            return .color(space.color(fromSource: mixed))
        case (.array, .array) where fourAxes:
            return ScalarMath.components(start, end, vector)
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
            inputs: [PortSpec("progress", "Progress", .number), .generic("start", "Start"), .generic("end", "End", .number(1)), colorSpacePort],
            outputs: [.generic("value", "Value")], genericTypes: blendable) { ctx in
            let space = ctx.valueType == .color ? OrigamiColorSpace(ctx.inputs[3]) : .sRGB
            ctx.outputs[0] = origamiTransition(ctx.inputs[1], ctx.inputs[2], ctx.number(0), space: space)
        },
        PatchDefinition(kind: "transition3D", name: "3D Transition", category: .animation,
            summary: "Interpolates between two 3D vectors.",
            inputs: [SpatialPatches.number("progress", "Progress"), SpatialPatches.vector("start", "Start"),
                     SpatialPatches.vector("end", "End", .init(repeating: 1))],
            outputs: [SpatialPatches.vector("value", "Value")]) { ctx in
            ctx.outputs[0] = origamiTransition(ctx.inputs[1], ctx.inputs[2], ctx.number(0))
        },
        PatchDefinition(kind: "transition4D", name: "4D Transition", category: .animation,
            summary: "Interpolates all four coordinates of a vector.",
            inputs: [PortSpec("progress", "Progress", .number),
                     PortSpec("start", "Start", .array, .array(Array(repeating: .number(0), count: 4))),
                     PortSpec("end", "End", .array, .array(Array(repeating: .number(1), count: 4)))],
            outputs: [PortSpec("value", "Value", .array)]) { ctx in
            ctx.outputs[0] = origamiTransition(OrigamiVec4.read(ctx.inputs[1]), OrigamiVec4.read(ctx.inputs[2]),
                                              ctx.number(0), fourAxes: true)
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
        // Older documents use Color on one view. New imports give the Color Fill its
        // own opacity and leave the backdrop sharp, as in Origami's DRViewRenderer.
        PatchDefinition(kind: "materialTint", name: "Material Tint", category: .math,
            summary: "Sets the tint, blur and saturation of a material.",
            inputs: [PortSpec("appearance", "Appearance", .number), PortSpec("fade", "Fade", .number, .number(0.5)),
                     PortSpec("material", "Material", .number, .number(MaterialTintPalette.absent)),
                     PortSpec("dark", "Dark Mode", .bool), PortSpec("frosted", "Frosted Backdrop", .bool, .bool(true))],
            outputs: [PortSpec("color", "Color", .color), PortSpec("blur", "Blur", .number),
                      PortSpec("saturation", "Saturation", .number, .number(1)),
                      PortSpec("tint", "Tint", .color), PortSpec("opacity", "Tint Opacity", .number, .number(1))]) { ctx in
            let appearance = ctx.number(0)
            let fade = ctx.number(1)
            let material = ctx.number(2)
            let frosted = ctx.bool(4)
            let absent = material == MaterialTintPalette.absent
            let mode = MaterialTintPalette.index(appearance, 0...2)
            let dark = mode == 2 || (mode == 0 && ctx.bool(3))
            let thickness = absent ? 2 : MaterialTintPalette.index(material, 0...4)
            let target = (dark ? MaterialTintPalette.dark : MaterialTintPalette.light)[thickness]
            let radius: Double
            let saturation: Double
            if absent {
                // Saved patches without a material input keep their white or black tint.
                ctx.state = nil
                ctx.outputs[0] = .color(ColorValue(white: appearance == 2 ? 0 : 1, alpha: fade.clampedFinite(0...1)))
                ctx.outputs[3] = .color(ColorValue(white: appearance == 2 ? 0 : 1))
                radius = target.radius
                saturation = 1
            } else {
                var animation = ctx.state(as: MaterialTintAnimation.self) ?? MaterialTintAnimation(target)
                animation.advance(to: target, at: ctx.time)
                ctx.state = animation
                let entry = animation.current
                ctx.wantsNextFrame = entry != target
                let alpha = (entry.alpha * fade.clampedFinite(0...1)).clampedFinite(0...1)
                ctx.outputs[0] = .color(ColorValue(red: entry.gray, green: entry.gray, blue: entry.gray, alpha: alpha))
                ctx.outputs[3] = .color(ColorValue(red: entry.gray, green: entry.gray, blue: entry.gray,
                                                   alpha: entry.alpha.clampedFinite(0...1)))
                radius = entry.radius
                saturation = entry.saturation
            }
            // The Color Fill's Opacity port holds Fade to 0…1.
            ctx.outputs[4] = .number(fade.clampedFinite(0...1))
            guard frosted else {
                ctx.outputs[1] = .number(0)
                ctx.outputs[2] = .number(1)
                return
            }
            let scale = fade.isFinite ? fade : 0
            ctx.outputs[1] = .number(min(max(radius * scale, 0), 80))
            // Fade is the Progress of a Transition from neutral, not a multiplier.
            ctx.outputs[2] = .number(min(max(1.0.addingProduct(saturation - 1, scale), 0), 4))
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

            // Shimmer Animation's execution order: the backwards edges are Current Animation
            // Value → + and Greater Than → And, so And sees last frame's wrap, the switch
            // settles, and this frame's Rate moves the sweep. A sweep starts on the frame
            // Shimmer turns on and stops the frame after it wraps.
            let duration = clean(speed == 0 ? 0 : width / speed)
            let ratePerFrame = clean(clean(1.0 / 60.0) / duration)
            let ending = state.lastWrapped && !shimmering
            let turnOn = shimmering && !state.lastShimmering
            let turnOff = ending && !state.lastAnd
            var actuallyShimmering = state.actuallyShimmering
            if turnOn { actuallyShimmering = true }
            else if turnOff { actuallyShimmering = false }
            let rate = actuallyShimmering ? ratePerFrame : 0
            let next = clean(state.progress + rate)
            let wrapped = next > 1
            let progress = wrapped ? 0 : next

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
            state.lastWrapped = wrapped
            state.lastAnd = ending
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
                     PortSpec("font", "Font Name", .json, .text("")), PortSpec("size", "Font Size", .number, .number(17)),
                     PortSpec("color", "Text Color", .color), PortSpec("background", "Background Color", .color, .color(.clear)),
                     PortSpec("stroke", "Stroke Color", .color), PortSpec("width", "Stroke Width", .number),
                     PortSpec("spacing", "Character Spacing", .number), PortSpec("decoration", "Decoration", .number),
                     PortSpec("transform", "Transform", .number)], outputs: [PortSpec("style", "Style", .array)]) { ctx in
            // TextStylePatch::evaluate keeps both the face and its descriptor. Use the
            // same trailing references as a saved Text Attributes run (applyText).
            var fields = ctx.inputs
            fields[0] = .number(Double(max(0, OrigamiAnimation.integer(ctx.number(0)))))
            fields[1] = .number(Double(max(0, OrigamiAnimation.integer(ctx.number(1)))))
            fields[9] = .number(Double(OrigamiAnimation.integer(ctx.number(9))))
            fields[10] = .number(Double(OrigamiAnimation.integer(ctx.number(10))))
            if fields[2].type != .text {
                let font = OrigamiJSON.stored(fields[2])
                fields[2] = .text(OrigamiTextFace.name(from: font))
                if case let .object(map) = font, !map.isEmpty {
                    fields.append(.object(["font": font]))
                }
            }
            ctx.outputs[0] = .array([.array(fields)])
        },
        PatchDefinition(kind: "textStyles", name: "Text Style Builder", category: .data,
            summary: "Combines range styles in order. Later styles take precedence.",
            inputs: [PortSpec("style", "Style", .array)], outputs: [PortSpec("styles", "Styles", .array)],
            variableInputs: VariableInputs(standard: 3, range: 1...100)) { ctx in
            ctx.outputs[0] = .array(ctx.inputs.flatMap(\.arrayValue))
        },
    ]
}
