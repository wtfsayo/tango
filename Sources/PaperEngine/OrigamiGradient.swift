import Foundation
import PaperModel

/// A view's gradient: what its Gradient input (`LayerProperty.gradient`) holds, as Origami's
/// `GradientColor` (Engine `types.h`) has it. Start and End are fractions of the view's size,
/// y down. Linear blends along Start→End. Radial is centred on Start with the distance to End,
/// in points, as its radius; Ratio scales its extent across that line.
///
/// Stored as a JSON object so it travels on cables and is saved as it is:
/// `{"type": "linear"|"radial", "stops": [{"position": n, "color": c}], "start": p, "end": p, "ratio": n}`.
/// A stop's color may be a color, `#RRGGBB[AA]` text or `[r, g, b, a]` in extended sRGB.
/// Points may also be `[x, y]` or `{"x": x, "y": y}`.
public struct LayerGradient: Sendable, Hashable {
    public enum Shape: String, Sendable {
        case linear, radial
    }

    public struct Stop: Sendable, Hashable {
        public var position: Double
        public var color: ColorValue

        public init(position: Double, color: ColorValue) {
            self.position = position
            self.color = color
        }
    }

    public var shape: Shape
    /// In the order they were given: Origami does not sort them.
    public var stops: [Stop]
    public var start: Point2
    public var end: Point2
    /// Radial only: the extent across the Start→End line over the radius (1 is a circle).
    public var ratio: Double

    public init(shape: Shape, stops: [Stop], start: Point2, end: Point2, ratio: Double = 1) {
        self.shape = shape
        self.stops = stops
        self.start = start
        self.end = end
        self.ratio = ratio
    }

    /// The patches that produce a gradient or relay one.
    public static let builderKind = "origamiGradientBuilder"
    public static let relayKind = "origamiGradientValue"
    public static let pickerKind = "origamiGradientOptionPicker"
    public static let delayKind = "origamiGradientDelayOne"
    public static let sampleKind = "origamiGradientSample"
    public static let fillKind = "origamiGradientFill"

    /// Reads a Gradient input. Nil for anything without a `stops` array, the empty default
    /// included: the view then shows its fill.
    public init?(_ value: Value) {
        guard case let .object(fields) = value, case let .array(items)? = fields["stops"] else { return nil }
        func point(_ value: Value?) -> Point2? {
            switch value {
            case let .point(given)?: return given
            case let .object(fields)?:
                guard case let .number(x)? = fields["x"], case let .number(y)? = fields["y"] else { return nil }
                return Point2(x: x, y: y)
            case let .array(pair)? where pair.count == 2:
                guard case let .number(x) = pair[0], case let .number(y) = pair[1] else { return nil }
                return Point2(x: x, y: y)
            default: return nil
            }
        }
        if case let .text(type)? = fields["type"], type == Shape.radial.rawValue { shape = .radial } else { shape = .linear }
        stops = items.compactMap(Self.readStop)
        start = point(fields["start"]) ?? .zero
        end = point(fields["end"]) ?? Point2(x: 1, y: 1)
        if case let .number(ratio)? = fields["ratio"] { self.ratio = ratio } else { ratio = 1 }
    }

    private static func readColor(_ value: Value) -> ColorValue? {
        switch value {
        case let .color(color): return color
        case let .text(hex): return ColorValue(hex: hex.trimmingCharacters(in: .whitespacesAndNewlines))
        case let .array(rgba) where rgba.count == 4:
            guard case let .number(r) = rgba[0], case let .number(g) = rgba[1],
                  case let .number(b) = rgba[2], case let .number(a) = rgba[3] else { return nil }
            return ColorValue(red: r, green: g, blue: b, alpha: a)
        default: return nil
        }
    }

    fileprivate static func readStop(_ item: Value) -> Stop? {
        guard case let .object(stop) = item else { return nil }
        let color = stop["color"].flatMap(readColor) ?? .black
        guard case let .number(position)? = stop["position"] else { return Stop(position: 0, color: color) }
        return Stop(position: position, color: color)
    }

    private func encoded(point: (Point2) -> Value, color: (ColorValue) -> Value) -> Value {
        .object([
            "type": .text(shape.rawValue),
            "stops": .array(stops.map { .object(["position": .number($0.position), "color": color($0.color)]) }),
            "start": point(start),
            "end": point(end),
            "ratio": .number(ratio),
        ])
    }

    public var value: Value { encoded(point: Value.point, color: Value.color) }

    private static func rgba(_ color: ColorValue) -> Value {
        .array([.number(color.red), .number(color.green), .number(color.blue), .number(color.alpha)])
    }

    /// Plain JSON for editing, without clipping or rounding extended sRGB to hex.
    public var editableValue: Value {
        encoded(point: { .array([.number($0.x), .number($0.y)]) }, color: Self.rgba)
    }

    /// Only these patches take whole gradients or solid colors on their JSON ports.
    /// Gradient Builder takes individual hex/progress stops instead.
    public static func acceptsGradientInput(kind: String) -> Bool {
        switch kind {
        case relayKind, pickerKind, delayKind, sampleKind, transitionKind, combinerKind: true
        default: false
        }
    }

    public static func editableInput(_ value: Value) -> Value {
        if case let .color(color) = value { return rgba(color) }
        return LayerGradient(value)?.editableValue ?? value
    }

    /// Keep the original Display P3 channels when only geometry or opacity changed.
    public static func storedInput(_ value: Value, preserving original: Value? = nil) -> Value {
        func preservingRGB(_ color: ColorValue, from old: ColorValue) -> ColorValue {
            guard color.red == old.red, color.green == old.green, color.blue == old.blue else { return color }
            var result = old
            result.alpha = color.alpha
            return result
        }
        if let color = readColor(value) {
            guard case let .color(old)? = original else { return .color(color) }
            return .color(preservingRGB(color, from: old))
        }
        guard var gradient = LayerGradient(value) else { return value }
        if let previous = original.flatMap(LayerGradient.init) {
            for index in gradient.stops.indices where previous.stops.indices.contains(index) {
                gradient.stops[index].color = preservingRGB(gradient.stops[index].color, from: previous.stops[index].color)
            }
        }
        return gradient.value
    }

    /// Whether it draws as a gradient: Origami's renderer needs two stops or more
    /// (`gradientStops.size() > 1`) and otherwise paints one color.
    public var isGradient: Bool { stops.count > 1 }

    /// `GradientColor::getFirstColor`: what a solid color input takes from it, and what a
    /// view paints when it is not a gradient. Clear with no stops.
    public var firstColor: ColorValue { stops.first?.color ?? .clear }
}

// MARK: - Origami's stops

extension LayerGradient {
    /// One value on a Gradient Builder stop port, as `parseGradientStop` reads it
    /// (Engine `gradient_color_utils.cpp`). An object gives its `color` hex (`HEXTORGBA`,
    /// read in the patch's color space; anything but text is opaque black) at its `progress`
    /// (a number, unclamped; anything else is 0). A JSON array is one black stop at 0, as any
    /// JSON value that is not an object is. Values that are not JSON (numbers, text, colors
    /// cabled in) add nothing: nil.
    static func origamiStop(_ value: Value, space: OrigamiColorSpace) -> Stop? {
        let black = Stop(position: 0, color: space.color(fromSource: .black))
        switch value {
        case let .object(fields):
            var stop = black
            if case let .text(hex)? = fields["color"] {
                stop.color = space.color(fromSource: OrigamiColorMath.color(hex: hex))
            }
            if case let .number(progress)? = fields["progress"] { stop.position = progress }
            return stop
        case .array:
            return black
        default:
            return nil
        }
    }

    /// What Origami's Gradient Fill layer paints (`GradientConfiguratorHelper`): each color's
    /// first color at 0 and 1, between the two positions. `GradientType(Integer(type))` is
    /// radial only for a type that truncates to 1.
    public static func origamiFill(type: Double, start: Point2, end: Point2, startColor: ColorValue, endColor: ColorValue) -> LayerGradient {
        LayerGradient(shape: type >= 1 && type < 2 ? .radial : .linear,
                      stops: [Stop(position: 0, color: startColor), Stop(position: 1, color: endColor)],
                      start: start, end: end)
    }

    static func solid(_ input: Value) -> LayerGradient {
        LayerGradient(shape: .linear, stops: [Stop(position: 0, color: input.converted(to: .color).colorValue)],
                      start: .zero, end: .init(x: 1, y: 1))
    }

    static func colorRow(_ input: Value) -> [Value] {
        if case let .object(fields) = input, case let .array(items)? = fields["stops"] {
            let first = items.lazy.compactMap(readStop).first
            return [input, .color(first?.color ?? .clear)]
        }
        let gradient = solid(input)
        return [gradient.value, .color(gradient.firstColor)]
    }

    /// BaseSplitterPatch<Color> clamps every stop in the document's color space, not
    /// its position or the gradient's geometry (splitter.h, dmath.h). Keep the original
    /// value when nothing clips, especially for extended sRGB colors from Display P3.
    mutating func clampStops(space: OrigamiColorSpace) -> Bool {
        var changed = false
        for index in stops.indices {
            let color = space.sourceComponents(of: stops[index].color)
            let clipped = ColorValue(red: color.red.clampedFinite(0...1), green: color.green.clampedFinite(0...1),
                                     blue: color.blue.clampedFinite(0...1), alpha: color.alpha.clampedFinite(0...1))
            if clipped != color {
                stops[index].color = space.color(fromSource: clipped)
                changed = true
            }
        }
        return changed
    }

    static func relay(_ input: Value, space: OrigamiColorSpace) -> (Value, ColorValue) {
        let parsed = LayerGradient(input)
        var gradient = parsed ?? solid(input)
        return (gradient.clampStops(space: space) || parsed == nil ? gradient.value : input, gradient.firstColor)
    }

    /// The stop port literal a new Gradient Builder gives its `index`th stop: white at 0 for
    /// the first and black at 1 after it, since Origami copies the last default when a port
    /// is added.
    public static func stopDefault(_ index: Int) -> Value {
        index == 0
            ? .object(["color": .text("#FFFFFF"), "progress": .number(0)])
            : .object(["color": .text("#000000"), "progress": .number(1)])
    }
}

// Origami's Gradient Builder (builtin 8015, Engine/builtins/GradientBuilderPatch.cpp) and the
// gradient its Gradient Fill layer (builtin 7006) paints (render_layer_configurator_helpers.cpp).
extension StandardPatches {
    private static let gradientColorSpace = PortSpec("colorSpace", "Color Space", .text, .text(OrigamiColorSpace.sRGB.rawValue),
                                                     options: OrigamiColorSpace.allCases.map(\.rawValue))

    private static let defaultBuilt = LayerGradient(
        shape: .linear, stops: [LayerGradient.Stop(position: 0, color: .white), LayerGradient.Stop(position: 1, color: .black)],
        start: .zero, end: Point2(x: 1, y: 1))

    private static let defaultFill = LayerGradient.origamiFill(
        type: 0, start: Point2(x: 0.5, y: 0), end: Point2(x: 0.5, y: 1), startColor: .black, endColor: .white)

    // Feedback can read a state patch before its first evaluation.
    private static let initialGradient = LayerGradient.colorRow(.color(.black))
    private static let gradientStateOutputs = [
        PortSpec("gradient", "Gradient", .json, initialGradient[0]),
        PortSpec("color", "First Color", .color, initialGradient[1]),
    ]

    static let origamiGradient: [PatchDefinition] = [
        gradientTransition, gradientCombiner,
        PatchDefinition(kind: LayerGradient.builderKind, name: "Gradient Builder", category: .utility,
            summary: "Builds a linear or radial gradient from color stops, each a JSON object of a hex color and a progress.",
            inputs: [PortSpec("type", "Type", .number, .number(0)),
                     PortSpec("start", "Start", .point, .point(.zero)),
                     PortSpec("end", "End", .point, .point(Point2(x: 1, y: 1))),
                     PortSpec("ratio", "Ratio", .number, .number(1)),
                     gradientColorSpace,
                     PortSpec("stop", "Stop", .json, LayerGradient.stopDefault(0))],
            outputs: [PortSpec("gradient", "Gradient", .json, defaultBuilt.value),
                      PortSpec("color", "First Color", .color, .color(.white))],
            variableInputs: VariableInputs(standard: 2, range: 2...100)
        ).wholeLoop { ctx in
            // Type, Start, End and Ratio read only their first item; an empty loop is the default.
            let inputs = ctx.inputs
            // Integer(type): 0 (what NaN and anything between -1 and 1 truncate to) is Linear.
            let radial = abs(inputs[0].first?.numberValue ?? 0) >= 1
            let space = OrigamiColorSpace(inputs[4].first)
            var stops: [LayerGradient.Stop] = []
            for loop in inputs.dropFirst(5) {
                for item in loop {
                    if let stop = LayerGradient.origamiStop(item, space: space) { stops.append(stop) }
                }
            }
            let gradient = LayerGradient(
                shape: radial ? .radial : .linear, stops: stops,
                start: inputs[1].first?.pointValue ?? .zero,
                end: inputs[2].first?.pointValue ?? Point2(x: 1, y: 1),
                ratio: radial ? inputs[3].first?.numberValue ?? 1 : 1)
            // Always one value, whatever loops arrive.
            ctx.outputs = [[gradient.value, .color(gradient.firstColor)]]
        },
        PatchDefinition(kind: LayerGradient.pickerKind, name: "Gradient Option Picker", category: .state,
            summary: "Chooses a gradient or solid color by option.",
            inputs: [PortSpec("option", "Option", .number), PortSpec("value", "Value", .json, .color(.black))],
            outputs: [PortSpec("gradient", "Gradient", .json), PortSpec("color", "First Color", .color)],
            variableInputs: VariableInputs(standard: 3, range: 1...100)
        ).wholeLoop { ctx in
            ctx.outputs = ctx.optionRows(type: .color, project: LayerGradient.colorRow)
        },
        PatchDefinition(kind: LayerGradient.delayKind, name: "Gradient Delay 1", category: .state,
            summary: "Returns the previous frame’s gradient or solid color, including the entire loop.",
            inputs: [PortSpec("value", "Value", .json, .color(.black))],
            outputs: gradientStateOutputs
        ).wholeLoop { ctx in
            delayOne(&ctx, initial: initialGradient, project: LayerGradient.colorRow)
        },
        PatchDefinition(kind: LayerGradient.sampleKind, name: "Gradient Sample While On", category: .state,
            summary: "Tracks a gradient or solid color while Sample is on and holds it on release.",
            inputs: [PortSpec("value", "Value", .json, .color(.black)),
                     PortSpec("sample", "Sample", .bool), PortSpec("reset", "Reset", .pulse)],
            outputs: gradientStateOutputs
        ).wholeLoop { ctx in
            ctx.sampleWhileOn(type: .color, project: LayerGradient.colorRow)
        },
        PatchDefinition(kind: LayerGradient.relayKind, name: "Gradient Value", category: .utility,
            summary: "Shares a gradient or solid color with both gradient and single-color inputs.",
            inputs: [PortSpec("value", "Value", .json, .color(.black)), gradientColorSpace],
            outputs: [PortSpec("gradient", "Gradient", .json), PortSpec("color", "First Color", .color)]
        ) { ctx in
            let (gradient, first) = LayerGradient.relay(ctx.inputs[0], space: OrigamiColorSpace(ctx.inputs[1]))
            ctx.outputs[0] = gradient
            ctx.outputs[1] = .color(first)
        },
        PatchDefinition(kind: LayerGradient.fillKind, name: "Gradient Fill", category: .utility,
            summary: "Makes the two-color gradient Origami's Gradient Fill layer paints, for a view's Gradient.",
            inputs: [PortSpec("type", "Type", .number, .number(0)),
                     PortSpec("start", "Start Position", .point, .point(Point2(x: 0.5, y: 0))),
                     PortSpec("end", "End Position", .point, .point(Point2(x: 0.5, y: 1))),
                     PortSpec("startColor", "Start Color", .color, .color(.black)),
                     PortSpec("endColor", "End Color", .color, .color(.white))],
            outputs: [PortSpec("gradient", "Gradient", .json, defaultFill.value)]
        ) { ctx in
            ctx.outputs[0] = LayerGradient.origamiFill(
                type: ctx.number(0), start: ctx.point(1), end: ctx.point(2),
                startColor: ctx.inputs[3].colorValue, endColor: ctx.inputs[4].colorValue
            ).value
        },
    ]
}
