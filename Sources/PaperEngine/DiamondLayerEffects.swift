import PaperModel

extension LayerEffect {
    package struct Diamond: Sendable {
        package enum Drawing: Sendable {
            case color, channels, curves, variableBlur, displacement, chromaticMap, luminanceMap, luminanceCurveMap, lut, distanceField

            package var imageKey: String? {
                switch self {
                case .variableBlur, .displacement, .chromaticMap: "inputMaskImage"
                case .luminanceMap, .lut: "inputColorMap"
                default: nil
                }
            }

            package init?(_ filter: String) {
                switch filter {
                case "DiamondMultiplyColor", "DiamondColorAdd", "DiamondColorSubtract", "DiamondLuminanceToAlpha":
                    self = .color
                case "DiamondChromaticAberration", "DiamondAlphaThreshold", "DiamondAlphaSmoothThreshold":
                    self = .channels
                case "DiamondCurves":
                    self = .curves
                case "DiamondLuminanceMap": self = .luminanceMap
                case "DiamondLUT": self = .lut
                case "DiamondLuminanceCurveMap": self = .luminanceCurveMap
                case "DiamondVariableBlur": self = .variableBlur
                case "DiamondDistanceField": self = .distanceField
                case "DiamondDisplacementMap": self = .displacement
                case "DiamondChromaticAberrationMap": self = .chromaticMap
                default: return nil
                }
            }
        }

        /// A curve is one JSON array, not a loop. Validate channels independently and
        /// leave the samples unchanged in the document and on cables.
        package static func curveValues(_ value: Value?) -> [Value]? {
            guard case let .array(items)? = value, items.allSatisfy({
                if case let .number(n) = $0 { return n.isFinite }
                return false
            }) else { return nil }
            return items
        }

        package var drawing: Drawing? { Drawing(filter) }
        package static let drawable = all.filter { $0.drawing != nil }
        package struct Input: Sendable {
            package let tag: UInt64
            package let port: PortSpec
            package let key: String
            package let help: String

            init(_ tag: UInt64, _ id: String, _ label: String, _ value: Value, _ key: String, _ help: String) {
                self.tag = tag
                // Curves take UNSTRUCTURED, not just arrays: a non-array omits the key.
                port = PortSpec(id, label, value.type == .array ? .json : value.type, value)
                self.key = key
                self.help = help
            }

            // foundation/unstructured.cpp represents vectors as maps, not arrays. IMAGE
            // cables carry Tango asset names; direct image literals can retain the source ID.
            func parameter(_ value: Value, drawing: Drawing?) -> Value? {
                switch port.type {
                case .fixed(.json):
                    guard case let .array(items) = value, items.allSatisfy({ $0.type == .number }) else { return nil }
                    return value
                case .fixed(.text):
                    guard case let .text(image) = value, !image.isEmpty else { return nil }
                    // A numeric filename is still an asset, never an unresolved ORGM ID.
                    if drawing?.imageKey == key, UInt64(image) != nil {
                        return .object(["type": .number(7), "id": value, "asset": value])
                    }
                    return .object(["type": .number(7), "id": value])
                case .fixed(.point):
                    guard case let .point(point) = value else { return nil }
                    return .object(["X": .number(point.x), "Y": .number(point.y)])
                case .fixed(.color):
                    guard case let .color(c) = value else { return nil }
                    return .object(["X": .number(c.red), "Y": .number(c.green), "Z": .number(c.blue), "W": .number(c.alpha)])
                case .fixed(.bool) where (1112...1114).contains(tag):
                    return value.boolValue ? .bool(true) : nil
                case .fixed(.number) where tag == 1115:
                    return .number(Double(OrigamiAnimation.integer(value.numberValue)))
                default: return value
                }
            }
        }

        package let builtin: UInt64
        package let name: String
        package let patchKind: String
        package let filter: String
        package let inputs: [Input]
        private let maximum: Double?

        private init(_ builtin: UInt64, _ stem: String, _ title: String, _ inputs: [Input], maximum: Double? = nil) {
            self.builtin = builtin
            self.name = title + " Effect"
            patchKind = "origami" + stem + "Effect"
            filter = "Diamond" + stem
            self.inputs = inputs
            self.maximum = maximum
        }

        package func set(_ value: Value, for input: Input, on effect: inout LayerEffect) {
            if input.tag == 1103 {
                let amount = value.numberValue
                effect.amount = maximum.map { min(max(amount, 0), $0) } ?? amount
            } else {
                effect.parameters[input.key] = input.parameter(value, drawing: drawing)
            }
        }

        package var initialEffect: LayerEffect {
            var effect = LayerEffect(filter: filter, input: maximum == nil ? "" : "inputAmount", amount: 0)
            for input in inputs {
                if let value = input.port.defaultValue { set(value, for: input, on: &effect) }
            }
            return effect
        }

        package var summary: String {
            switch drawing {
            case nil: "Builds Origami’s \(name) value. Tango keeps the settings but does not draw this filter."
            case .distanceField: "Tango approximates the shape from the view’s alpha. Fill paints the inside, Stroke follows the edge, and Fill Stroke does both. Inverts Shape swaps inside and outside within the view."
            case .variableBlur: "Tango varies blur by mask alpha, up to 512 pixels. Normalize Edges extends edge pixels. Normalize Transparent Edges keeps the view’s own outline and stops clear pixels from darkening the blur. Dither adds a fixed, faint pattern where the mask blurs, to break up banding. Tango approximates all three."
            case .displacement: "Tango samples the view at the mask’s red and green values minus Offset, scaled by Amount in points. Transparent pixels leave it unchanged."
            case .chromaticMap: "Tango shifts red by Offset in points and blue the opposite way. Amount (0–1) and mask opacity control the blend. Green stays in place."
            case .curves: "Tango approximates Curves with evenly spaced samples from 0 to 1. Use [1, 0] to invert a channel or [] to leave it unchanged."
            case .luminanceMap: "Tango maps shadows to the left of the picture’s middle row and highlights to the right. Amount blends from the original (0) to the mapped colors (1)."
            case .lut: "Tango approximates a 3D color lookup table with 2–64 samples per channel. Color Map takes priority over Values. Missing or invalid tables leave the picture unchanged."
            case .luminanceCurveMap: "Tango maps brightness to evenly spaced gray levels. Try [1, 0] for a negative. Amount blends from the original (0) to the mapped picture (1)."
            default: "Applies \(name) to a view when connected to Effects."
            }
        }

        var definition: PatchDefinition {
            PatchDefinition(
                kind: patchKind, name: name, category: .utility,
                summary: summary,
                inputs: inputs.map(\.port), outputs: [PortSpec("effect", "Layer Effect", .array, .array([]))]
            ) { ctx in
                // Only the four metadata-driven patches use initializeLayerEffectsForEvaluation.
                // The others set currentValue directly and leave filterInputKey empty.
                var effect = LayerEffect(filter: filter, input: maximum == nil ? "" : "inputAmount", amount: 0)
                for (index, input) in inputs.enumerated() {
                    set(ctx.inputs[index], for: input, on: &effect)
                }
                ctx.outputs[0] = .array([effect.stored])
            }
        }

        // Engine/builtins/layer_effect_patches.cpp: prototype input order, tags, defaults
        // and exact additionalParameters keys. A value input writes currentValue instead.
        package static let all: [Diamond] = {
            func amount(_ value: Double = 1) -> Input {
                Input(1103, "amount", "Amount", .number(value), "", "The amount stored on the effect.")
            }
            func color(_ value: ColorValue) -> Input {
                Input(1106, "color", "Color", .color(value), "inputColor", "The solid color, including its alpha.")
            }
            func offset(_ value: Double) -> Input {
                Input(1111, "offset", "Offset", .point(.init(x: value, y: value)), "inputOffset", "Horizontal and vertical offsets for the map.")
            }
            func vibrant(_ second: ColorValue) -> [Input] {
                [Input(1121, "color0", "Color 0", .color(.white), "inputColor0", "The first color of the pair."),
                 Input(1122, "color1", "Color 1", .color(second), "inputColor1", "The second color of the pair."),
                 Input(1123, "reversed", "Reversed", .bool(false), "inputReversed", "Marks the color pair as reversed.")]
            }
            func curve(_ tag: UInt64, _ id: String, _ name: String, _ key: String) -> Input {
                Input(tag, id, name, .array([]), key, "An array of numbers. Any other value leaves this parameter out.")
            }
            let values = curve(1124, "values", "Values", "inputValues")
            let mask = Input(1110, "maskImage", "Mask Image", .text(""), "inputMaskImage", "Name a picture in this document. With no matching picture the effect is skipped.")
            let map = Input(1134, "colorMap", "Color Map", .text(""), "inputColorMap", "Image ID or asset name. Leave empty for no color map.")
            let scale = Input(1126, "scale", "Scale", .number(1), "inputScale", "Scale factor stored alongside the effect.")
            let start = Input(1132, "start", "Start", .number(0), "inputStart", "The start of the effect’s range.")
            let end = Input(1133, "end", "End", .number(1), "inputEnd", "The end of the effect’s range.")
            return [
                Diamond(4038, "EDRGain", "EDR Gain", [amount()], maximum: 10),
                Diamond(4039, "Meteor", "Meteor", [amount()], maximum: 10),
                Diamond(4040, "MultiplyColor", "Multiply Color", [color(.white)]),
                Diamond(4041, "ColorAdd", "Color Add", [color(.clear)]),
                Diamond(4042, "ColorSubtract", "Color Subtract", [color(.clear)]),
                Diamond(4043, "AlphaThreshold", "Alpha Threshold", [amount(0.5), color(.black)]),
                Diamond(4044, "LuminanceToAlpha", "Luminance to Alpha", []),
                Diamond(4045, "ChromaticAberration", "Chromatic Aberration", [
                    Input(1107, "redOffset", "Red Offset", .point(.zero), "inputRedOffset", "Horizontal and vertical offsets for red."),
                    Input(1108, "greenOffset", "Green Offset", .point(.zero), "inputGreenOffset", "Horizontal and vertical offsets for green."),
                    Input(1109, "blueOffset", "Blue Offset", .point(.zero), "inputBlueOffset", "Horizontal and vertical offsets for blue."),
                ]),
                Diamond(4046, "DisplacementMap", "Displacement Map", [amount(), offset(0.5), mask]),
                Diamond(4047, "VariableBlur", "Variable Blur", [
                    Input(1103, "radius", "Radius", .number(10), "", "Blur radius stored in points."), mask,
                    Input(1112, "normalizeEdges", "Normalize Edges", .bool(false), "inputNormalizeEdges", "Adds the edge normalization flag when on."),
                    Input(1113, "normalizeEdgesTransparent", "Normalize Transparent Edges", .bool(false), "inputNormalizeEdgesTransparent", "When on, the blur keeps the view’s outline and clear pixels don’t darken its colors."),
                    Input(1114, "dither", "Dither", .bool(false), "inputDither", "When on, adds a faint fixed pattern where the mask blurs, to reduce banding."),
                ]),
                Diamond(4048, "DistanceField", "Distance Field", [
                    Input(1115, "renderMode", "Render Mode", .number(0), "renderMode", "0 for Fill, 1 for Stroke, 2 for Fill Stroke."),
                    Input(1116, "invertsShape", "Inverts Shape", .bool(false), "invertsShape", "Marks the shape as inverted."),
                    Input(1117, "foregroundColor", "Foreground Color", .color(.white), "foregroundColor", "Solid fill or stroke color."),
                    Input(1118, "offset", "Offset", .number(0), "offset", "Positive values expand the shape in points. Negative values shrink it."),
                    Input(1119, "sharpness", "Sharpness", .number(1), "sharpness", "Lower values soften the edge. At 1 the edge spans one pixel."),
                    Input(1120, "lineWidth", "Line Width", .number(1), "lineWidth", "Width in points, centered on the shifted edge."),
                ]),
                Diamond(4049, "SRL", "SRL", [amount(0.5)], maximum: 1),
                Diamond(4050, "CompressLuminance", "Compress Luminance", [amount()], maximum: 1),
                Diamond(4051, "VibrantLight", "Vibrant Light", vibrant(.init(red: 0, green: 0.75, blue: 1))),
                Diamond(4052, "VibrantDark", "Vibrant Dark", vibrant(.black)),
                Diamond(4053, "VibrantLuminanceCurveIgnoreAlpha", "Vibrant Luminance Curve Ignore Alpha", [
                    values, curve(1125, "valuesTransparent", "Values Transparent", "inputValuesTransparent"),
                ]),
                Diamond(4054, "LimitAveragePixelLuminance", "Limit Average Pixel Luminance", [
                    amount(), scale, values,
                    Input(1127, "useP3Space", "Use P3 Space", .bool(false), "inputUseP3Space", "Whether to use the P3 color space."),
                    Input(1128, "displayInvertAware", "Display Invert Aware", .bool(false), "inputDisplayInvertAware", "Whether to account for inverted display colors."),
                ]),
                Diamond(4055, "SDRNormalize", "SDR Normalize", [
                    Input(1103, "clamp", "Clamp", .number(1), "", "The clamp level for standard dynamic range."),
                    Input(1129, "clampPreserveHue", "Clamp Preserve Hue", .bool(false), "inputClampPreserveHue", "Whether clamping should preserve hue."),
                ]),
                Diamond(4056, "EDRGainMultiply", "EDR Gain Multiply", [
                    amount(), scale,
                    Input(1130, "allowsGroup", "Allows Group", .bool(false), "inputAllowsGroup", "Whether the gain can apply to a group."),
                    Input(1131, "adaptive", "Adaptive", .bool(false), "inputAdaptive", "Whether the gain is adaptive."), start, end,
                ]),
                Diamond(4057, "LuminanceMap", "Luminance Map", [amount(), map]),
                Diamond(4058, "LuminanceCurveMap", "Luminance Curve Map", [amount(), values]),
                Diamond(4059, "LUT", "LUT", [
                    Input(1124, "values", "Values", .array([]), "inputValues", "A flat array of sRGB triples from 0 to 1, with red changing fastest, then green, then blue. A 2 × 2 × 2 cube needs 24 numbers."),
                    Input(1134, "colorMap", "Color Map", .text(""), "inputColorMap", "Choose an opaque picture from this document. Arrange blue slices in one horizontal strip or a square grid, left to right from the top. Red increases to the right and green down. Leave empty to use Values."),
                    Input(1126, "scale", "Scale", .number(1), "inputScale", "0 keeps the original colors. 1 applies the table. Higher values exaggerate the change, up to 10."),
                ]),
                Diamond(4060, "Curves", "Curves", [
                    curve(1135, "redValues", "Red Values", "inputRedValues"), curve(1136, "greenValues", "Green Values", "inputGreenValues"),
                    curve(1137, "blueValues", "Blue Values", "inputBlueValues"), curve(1138, "alphaValues", "Alpha Values", "inputAlphaValues"),
                ]),
                Diamond(4061, "AlphaSmoothThreshold", "Alpha Smooth Threshold", [start, end, amount(0), color(.black)]),
                Diamond(4062, "ChromaticAberrationMap", "Chromatic Aberration Map", [amount(), offset(0), mask]),
            ]
        }()
    }
}
