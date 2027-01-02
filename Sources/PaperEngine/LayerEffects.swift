import Foundation
import PaperModel

/// One filter of a view's Effects (`LayerProperty.effects`), as Origami's `LayerEffect`
/// (foundation `layer_effects.h`) has it: a filter's name, the input its amount
/// sets, the amount, and any further parameters. Tango adds whether it is on, so an effect
/// can be switched off in the Inspector without losing its place or amount.
///
/// Stored as a JSON object so a chain travels on cables and is saved as it is:
/// `{"filter": "CIGaussianBlur", "input": "inputRadius", "value": 10, "parameters": {…}, "enabled": false}`.
/// `parameters` and `enabled` are left out when empty and on.
public struct LayerEffect: Sendable, Hashable {
    public var filter: String
    public var input: String
    /// Origami's `currentValue`: what the filter's input is set to, in the filter's units
    /// (radians for Hue-Rotate).
    public var amount: Double
    /// Origami's `additionalParameters`, such as `inputHardEdges` of a Blur Effect.
    public var parameters: [String: Value]
    public var enabled: Bool

    public init(filter: String, input: String, amount: Double, parameters: [String: Value] = [:], enabled: Bool = true) {
        self.filter = filter
        self.input = input
        self.amount = amount
        self.parameters = parameters
        self.enabled = enabled
    }

    /// Reads one entry of a chain. Nil for anything without a filter name: Origami's
    /// `LayerEffects::pushLayerEffect` drops an effect whose `filterName` is empty.
    public init?(_ value: Value) {
        guard case let .object(fields) = value, case let .text(filter)? = fields["filter"], !filter.isEmpty else { return nil }
        self.filter = filter
        if case let .text(input)? = fields["input"] { self.input = input } else { input = "" }
        if case let .number(amount)? = fields["value"] { self.amount = amount } else { amount = 0 }
        if case let .object(parameters)? = fields["parameters"] { self.parameters = parameters } else { parameters = [:] }
        if case let .bool(enabled)? = fields["enabled"] { self.enabled = enabled } else { enabled = true }
    }

    public var stored: Value {
        var fields: [String: Value] = ["filter": .text(filter), "input": .text(input), "value": .number(amount)]
        if !parameters.isEmpty { fields["parameters"] = .object(parameters) }
        if !enabled { fields["enabled"] = .bool(false) }
        return .object(fields)
    }

    /// Every entry of an Effects value, in the order they are applied; entries without a
    /// filter name are left out, as Origami leaves them out.
    public static func chain(_ value: Value) -> [LayerEffect] { value.arrayValue.compactMap(LayerEffect.init) }

    public static func stored(_ chain: [LayerEffect]) -> Value { .array(chain.map(\.stored)) }

    /// A built-in Core Image filter. Diamond filters use their own parameter schema.
    public var kind: Kind? { Kind(filter: filter, input: input) }
    package var diamond: Diamond? { Diamond.drawable.first { $0.filter == filter } }
    package var canDraw: Bool { kind != nil || Diamond.Drawing(filter) != nil }

    /// An ORGM resource ID is not a filename. Only the importer can bind one
    /// to a document asset. Image cables already carry filenames.
    package var imageAsset: String? {
        guard let key = Diamond.Drawing(filter)?.imageKey,
              case let .object(fields) = parameters[key], fields["type"] == .number(7),
              case let .text(id) = fields["id"], !id.isEmpty else { return nil }
        if case let .text(name) = fields["asset"] { return name.isEmpty ? nil : name }
        return UInt64(id) == nil ? id : nil
    }

    /// A Blur Effect's Hard Edges: `inputHardEdges` true in its parameters.
    public var hardEdges: Bool { parameters["inputHardEdges"] == .bool(true) }

    /// Whether the renderer applies it: switched on, a filter Tango draws and a finite amount.
    public var isDrawn: Bool { enabled && canDraw && amount.isFinite }

    /// The entries of an Effects value the renderer applies to a view of `kind`, in order.
    /// Empty for a kind whose picture cannot be filtered (`LayerProperty.properties(for:)`
    /// leaves Effects out of it: a screen, a component instance and the live camera). A
    /// video's and a Lottie animation's frames are pictures, so they are filtered.
    public static func drawn(_ value: Value, on kind: LayerKind) -> [LayerEffect] {
        let effects = Self.chain(value).filter(\.isDrawn)
        guard !effects.isEmpty, LayerProperty.properties(for: kind).contains(.effects) else { return [] }
        return effects
    }
}

// MARK: - The effects Tango draws

extension LayerEffect {
    /// Origami's seven Core Image layer effects (`layer_effect_patches.cpp`), each with its
    /// patch and the value port `LayerEffectsDefaults` declares for it.
    public enum Kind: String, CaseIterable, Sendable, Identifiable {
        case blur, brightness, contrast, saturation, hueRotate, invert, sepia

        public var id: String { rawValue }

        /// The Origami builtin (`builtins.fbs`: BLUR_LAYER_EFFECT is 4029, SEPIA_LAYER_EFFECT 4035).
        public var builtin: UInt64 {
            switch self {
            case .blur: 4029
            case .brightness: 4030
            case .contrast: 4031
            case .saturation: 4032
            case .hueRotate: 4033
            case .invert: 4034
            case .sepia: 4035
            }
        }

        public var patchKind: String {
            switch self {
            case .blur: "origamiBlurEffect"
            case .brightness: "origamiBrightnessEffect"
            case .contrast: "origamiContrastEffect"
            case .saturation: "origamiSaturationEffect"
            case .hueRotate: "origamiHueRotateEffect"
            case .invert: "origamiInvertEffect"
            case .sepia: "origamiSepiaEffect"
            }
        }

        public var name: String {
            switch self {
            case .blur: "Blur Effect"
            case .brightness: "Brightness Effect"
            case .contrast: "Contrast Effect"
            case .saturation: "Saturation Effect"
            case .hueRotate: "Hue-Rotate Effect"
            case .invert: "Invert Effect"
            case .sepia: "Sepia Effect"
            }
        }

        public var filter: String {
            switch self {
            case .blur: "CIGaussianBlur"
            case .brightness, .contrast, .saturation: "CIColorControls"
            case .hueRotate: "CIHueAdjust"
            case .invert: "CIColorInvert"
            case .sepia: "CISepiaTone"
            }
        }

        public var input: String {
            switch self {
            case .blur: "inputRadius"
            case .brightness: "inputBrightness"
            case .contrast: "inputContrast"
            case .saturation: "inputSaturation"
            case .hueRotate: "inputAngle"
            case .invert: "inputImage"
            case .sepia: "inputIntensity"
            }
        }

        /// The value port: its id, Origami's name for it, the range the amount is held to and
        /// its default (`LayerEffectsDefaults::metadataFor…`). Hue-Rotate's is in degrees.
        /// Nil for Invert, which has none.
        public var control: (id: String, name: String, range: ClosedRange<Double>, standard: Double)? {
            switch self {
            case .blur: ("radius", "Radius", 0...100, 10)
            case .brightness: ("brightness", "Brightness", -1...1, 0)
            case .contrast: ("contrast", "Contrast", 0.25...4, 1)
            case .saturation: ("saturation", "Saturation", 0...2, 1)
            case .hueRotate: ("angle", "Angle", 0...360, 0)
            case .invert: nil
            case .sepia: ("intensity", "Intensity", 0...1, 1)
            }
        }

        public init?(builtin: UInt64) {
            guard let kind = Kind.allCases.first(where: { $0.builtin == builtin }) else { return nil }
            self = kind
        }

        public init?(patchKind: String) {
            guard let kind = Kind.allCases.first(where: { $0.patchKind == patchKind }) else { return nil }
            self = kind
        }

        /// The kind of a stored entry. Color Controls is three kinds, one per input; Invert
        /// has no input to set, so any entry naming its filter is one.
        public init?(filter: String, input: String) {
            guard let kind = Kind.allCases.first(where: { $0.filter == filter && ($0 == .invert || $0.input == input) }) else { return nil }
            self = kind
        }

        /// What the kind's patch outputs for `setting` on its value port, as its `evaluate`
        /// does: the setting held to the port's range (`std::clamp`, so not-a-number passes
        /// through). Hue-Rotate turns degrees into radians first and then holds the radians
        /// to 0…360, as `initializeLayerEffectsForEvaluation` does, so a negative angle is 0.
        /// Hard Edges adds `inputHardEdges` to a Blur Effect.
        public func effect(_ setting: Double, hardEdges: Bool = false, enabled: Bool = true) -> LayerEffect {
            var amount = 0.0
            if let control {
                let value = self == .hueRotate ? setting * .pi / 180 : setting
                amount = Swift.min(Swift.max(value, control.range.lowerBound), control.range.upperBound)
            }
            let parameters: [String: Value] = self == .blur && hardEdges ? ["inputHardEdges": .bool(true)] : [:]
            return LayerEffect(filter: filter, input: input, amount: amount, parameters: parameters, enabled: enabled)
        }

        /// The value port setting an entry of this kind shows: its amount, in degrees for Hue-Rotate.
        public func setting(of effect: LayerEffect) -> Double {
            self == .hueRotate ? effect.amount * 180 / .pi : effect.amount
        }
    }
}

// MARK: - Patches

// Origami's layer effect patches and their combiner (Engine/builtins/layer_effect_patches.cpp).
extension LayerEffect {
    /// The Layer Effect Combiner's patch kind (Origami builtin 4036, LAYER_EFFECT_COMBINER).
    public static let combinerKind = "origamiLayerEffectCombiner"
    public static let combinerBuiltin: UInt64 = 4036
}

extension StandardPatches {
    static let origamiLayerEffects: [PatchDefinition] =
        LayerEffect.Kind.allCases.map { kind -> PatchDefinition in
            var inputs: [PortSpec] = []
            if let control = kind.control {
                inputs.append(PortSpec(control.id, control.name, .number, .number(control.standard)))
            }
            if kind == .blur { inputs.append(PortSpec("hardEdges", "Hard Edges", .bool, .bool(false))) }
            let standard = LayerEffect.stored([kind.effect(kind.control?.standard ?? 0)])
            return PatchDefinition(
                kind: kind.patchKind, name: kind.name, category: .utility,
                summary: "Makes Origami’s \(kind.name) for a view’s Effects.",
                inputs: inputs,
                outputs: [PortSpec("effect", "Layer Effect", .array, standard)]
            ) { ctx in
                let setting = kind.control == nil ? 0 : ctx.number(0)
                let hardEdges = kind == .blur && ctx.bool(1)
                ctx.outputs[0] = LayerEffect.stored([kind.effect(setting, hardEdges: hardEdges)])
            }
        } + LayerEffect.Diamond.all.map(\.definition) + [
            PatchDefinition(
                kind: LayerEffect.combinerKind, name: "Layer Effect Combiner", category: .utility,
                summary: "Joins layer effects into one chain, applied in the order of its inputs.",
                inputs: [PortSpec("effects", "Layer Effects", .array, .array([]))],
                outputs: [PortSpec("effects", "Layer Effects", .array, .array([]))],
                variableInputs: VariableInputs(standard: 5, range: 2...100)
            ) { ctx in
                // LayerEffects::mergeLayerEffects, input by input: each input's effects in
                // their own order, those without a filter name left out.
                ctx.outputs[0] = LayerEffect.stored(ctx.inputs.flatMap { LayerEffect.chain($0) })
            },
        ]
}
