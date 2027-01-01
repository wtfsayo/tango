import Foundation
import PaperEngine
import PaperModel

/// Origami's layer Effects: every layer's Effects port (LayerPorts::ContentLayerEffects, tag
/// 39), the LayerEffects values stored on it and on the value patches that relay it (Type
/// LAYER_EFFECTS, 26), the effect patches that make one and the Layer Effect Combiner that
/// chains them (Engine/builtins/layer_effect_patches.cpp). The seven Core Image effects import
/// as editable patches and stored chains Tango draws; Meta's own filters are named and left out.
nonisolated extension OrigamiGraph.SourcePort {
    /// A layer's Effects port; before ports had tags, the only LAYER_EFFECTS input of a layer.
    var isLayerEffects: Bool { tag == OrigamiGraph.layerEffectsTag || (tag == 0 && type == OrigamiGraph.layerEffectsType) }
}

nonisolated extension OrigamiGraph {
    /// LayerPorts::ContentLayerEffects (layer_ports.h).
    static let layerEffectsTag: UInt64 = 39
    /// Type::LAYER_EFFECTS (types.fbs).
    static let layerEffectsType: UInt64 = 26
    /// An effect patch's value (LAYER_EFFECT_INPUT_VALUE), a Blur Effect's Hard Edges
    /// (LAYER_EFFECT_HARD_EDGES) and every effect patch's output (LAYER_EFFECTS).
    static let layerEffectValueTag: UInt64 = 1103
    static let layerEffectHardEdgesTag: UInt64 = 1105
    static let layerEffectsOutputTag: UInt64 = 1200

    /// Origami's effect patches that run Meta's own filters (builtins.fbs 4038…4062), which its
    /// open-source renderer does not apply (`toLayerEffectFilters` returns none) and Tango does
    /// not draw.
    static let undrawnLayerEffects: [UInt64: String] = [
        4038: "EDR Gain Effect", 4039: "Meteor Effect", 4040: "Multiply Color Effect", 4041: "Color Add Effect",
        4042: "Color Subtract Effect", 4043: "Alpha Threshold Effect", 4044: "Luminance to Alpha Effect",
        4045: "Chromatic Aberration Effect", 4046: "Displacement Map Effect", 4047: "Variable Blur Effect",
        4048: "Distance Field Effect", 4049: "SRL Effect", 4050: "Compress Luminance Effect", 4051: "Vibrant Light Effect",
        4052: "Vibrant Dark Effect", 4053: "Vibrant Luminance Curve Ignore Alpha Effect",
        4054: "Limit Average Pixel Luminance Effect", 4055: "SDR Normalize Effect", 4056: "EDR Gain Multiply Effect",
        4057: "Luminance Map Effect", 4058: "Luminance Curve Map Effect", 4059: "LUT Effect", 4060: "Curves Effect",
        4061: "Alpha Smooth Threshold Effect", 4062: "Chromatic Aberration Map Effect",
    ]

    static func isLayerEffectPatch(_ builtin: UInt64) -> Bool {
        LayerEffect.Kind(builtin: builtin) != nil || builtin == LayerEffect.combinerBuiltin || undrawnLayerEffects[builtin] != nil
    }

    /// The effects of a stored LAYER_EFFECTS value (ValueF field 18, LayerEffectsF), in their
    /// order, those without a filter name left out. Nil for a value of another type.
    func storedLayerEffects(_ raw: Int) throws -> [LayerEffect]? {
        guard try buffer.scalar(raw, 0, 1) == Self.layerEffectsType else { return nil }
        guard let stack = try buffer.table(raw, 18) else { return [] }
        var remaining = 100_000
        var effects: [LayerEffect] = []
        for entry in try buffer.vector(stack, 0) {
            let filter = try buffer.string(entry, 0) ?? ""
            guard !filter.isEmpty else { continue }
            var parameters: [String: Value] = [:]
            if let map = try buffer.table(entry, 3),
               case let .object(fields)? = try buffer.scalarObject(map, depth: 0, remaining: &remaining) {
                parameters = fields
            }
            let amount = try buffer.field(entry, 2).map { try buffer.double($0) } ?? 0
            effects.append(LayerEffect(filter: filter, input: try buffer.string(entry, 1) ?? "", amount: amount, parameters: parameters))
        }
        return effects
    }

    /// `effects` as Tango stores them: each one Tango draws, in order. One it does not draw,
    /// or whose amount or parameters are not finite numbers, is left out and named.
    mutating func importedEffects(_ effects: [LayerEffect], owner: String) -> Value {
        var kept: [LayerEffect] = []
        for effect in effects {
            if effect.kind == nil {
                warnings.append("“\(owner)” uses the \(effect.filter) effect, which Tango does not draw; it was left out.")
            } else if !effect.amount.isFinite || !Value.object(effect.parameters).isFinite {
                warnings.append("“\(owner)” has a \(effect.kind?.name ?? effect.filter) without a finite amount; it was left out.")
            } else {
                kept.append(effect)
            }
        }
        return LayerEffect.stored(kept)
    }

    /// A stored LAYER_EFFECTS value on a value patch's or combiner's input, as Tango keeps it.
    /// Nil when the port holds another type or a cable feeds it.
    mutating func layerEffectsLiteral(_ port: SourcePort, owner: String, connected: Bool) throws -> Value? {
        guard !connected, port.type == Self.layerEffectsType, let raw = valueTables[port.id] ?? port.defaultTable,
              let stored = try storedLayerEffects(raw) else { return nil }
        return importedEffects(stored, owner: owner)
    }

    /// A layer's Effects port: its stored chain, as the view's Effects. A layer Tango cannot
    /// filter (a video, a Lottie animation) keeps none, and is named when it has some.
    mutating func applyLayerEffects(_ port: SourcePort, to layer: inout Layer, connected: Bool) throws {
        let stored = try (valueTables[port.id] ?? port.defaultTable).flatMap { try storedLayerEffects($0) } ?? []
        guard LayerProperty.properties(for: layer.kind).contains(.effects) else {
            if connected || !stored.isEmpty {
                warnings.append("“\(layer.name)” filters its picture with Effects, which Tango does not apply to a \(layer.kind.displayName.lowercased()); it is drawn without them.")
            }
            return
        }
        // A cable replaces the stored chain at playback, as in Origami.
        guard !connected, !stored.isEmpty else { return }
        layer.set(.effects, importedEffects(stored, owner: layer.name))
    }

    /// Whether a view of the layer patch `id` takes a cabled Effects chain.
    func takesLayerEffects(_ id: UInt64) -> Bool {
        layers[id].map { LayerProperty.properties(for: $0.kind).contains(.effects) } ?? false
    }

    /// An effect patch as the editable Tango patch of the same name, or the Layer Effect
    /// Combiner, with its stored values; one of Meta's own effects is named and left out,
    /// with the cables from it.
    mutating func createLayerEffect(_ source: SourcePatch, id: UInt64, unplaced: inout Int, connected: Set<UInt64>) throws {
        if let name = Self.undrawnLayerEffects[source.builtin] {
            let title = source.name.isEmpty || source.name == name ? "“\(name)”" : "“\(source.name)” (\(name))"
            warnings.append("\(title) runs one of Meta’s own filters, which Tango does not draw; it was omitted with its cables.")
            return
        }
        let effect = LayerEffect.Kind(builtin: source.builtin)
        let kind = effect?.patchKind ?? LayerEffect.combinerKind
        let title = source.name.isEmpty ? (effect?.name ?? "Layer Effect Combiner") : source.name
        var node = PatchNode(kind: kind, name: source.name.isEmpty ? nil : source.name)
        if let position = source.position {
            node.position = position
        } else {
            node.position = .init(x: Double(unplaced % 5) * 360, y: Double(unplaced / 5) * 360)
            unplaced += 1
        }
        var mapped: [UInt64: String] = [:]
        if let effect {
            for port in source.inputs {
                let literal = values[port.id] ?? port.defaultValue
                if let control = effect.control,
                   port.tag == Self.layerEffectValueTag || (port.tag == 0 && port.name == control.name) {
                    mapped[port.id] = control.id
                    if case let .number(setting)? = literal, !connected.contains(port.id) { node.inputs[control.id] = .number(setting) }
                } else if effect == .blur, port.tag == Self.layerEffectHardEdgesTag || (port.tag == 0 && port.name == "Hard Edges") {
                    mapped[port.id] = "hardEdges"
                    if let literal, !connected.contains(port.id) { node.inputs["hardEdges"] = .bool(literal.boolValue) }
                }
            }
        } else {
            // The combiner's inputs have no names or tags: each is the next of its chain.
            guard let variable = PatchRegistry.standard.definition(kind)?.variableInputs,
                  variable.range.contains(source.inputs.count) else {
                warnings.append("“\(title)” needs 2–100 inputs and was omitted.")
                return
            }
            node.inputCount = source.inputs.count
            for (index, port) in source.inputs.enumerated() {
                mapped[port.id] = "effects\(index)"
                if let literal = try layerEffectsLiteral(port, owner: title, connected: connected.contains(port.id)) {
                    node.inputs["effects\(index)"] = literal
                }
            }
        }
        let output = effect == nil ? "effects" : "effect"
        for port in source.outputs where port.tag == Self.layerEffectsOutputTag || source.outputs.count == 1 {
            mapped[port.id] = output
        }
        nodes[id] = node
        ports[id] = mapped
    }

    /// A Blur Effect layer's Effects filter what it shows: the picture of what is behind it,
    /// which Tango takes only when its Blur Radius, Saturation or Blur Scale asks for one.
    /// Named when none of them does, since the Effects then have nothing behind it to filter.
    mutating func noteBackdropEffects(on id: UInt64, name: String) {
        guard let layer = layers[id], let source = patches[id] else { return }
        let cabled = source.inputs.contains { port in
            Self.backdropBlurInput(tag: port.tag) != nil && connections.contains { $0.2 == id && $0.3 == port.id }
        }
        let reads = layer.value(.backgroundBlur).numberValue > 0 || layer.value(.backgroundSaturation).numberValue != 1
            || layer.value(.backgroundBlurScale).numberValue < 1
        guard !cabled, !reads else { return }
        warnings.append("“\(name)” filters what is behind it with Effects, but with no Blur Radius, Saturation or Blur Scale Tango takes no picture of what is behind it, so they filter only the view’s own fill.")
    }
}
