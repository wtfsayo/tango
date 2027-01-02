import Foundation
import PaperEngine
import PaperModel

/// Origami's layer Effects: every layer's Effects port (LayerPorts::ContentLayerEffects, tag
/// 39), the LayerEffects values stored on it and on the value patches that relay it (Type
/// LAYER_EFFECTS, 26), the effect patches that make one and the Layer Effect Combiner that
/// chains them (Engine/builtins/layer_effect_patches.cpp). Even filters Tango cannot draw
/// keep their values and cables.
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

    private static let diamondEffects = Dictionary(uniqueKeysWithValues: LayerEffect.Diamond.all.map { ($0.builtin, $0) })

    static func isLayerEffectPatch(_ builtin: UInt64) -> Bool {
        builtin == LayerEffect.combinerBuiltin || diamondEffects[builtin] != nil || LayerEffect.Kind(builtin: builtin) != nil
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

    private func effectImageName(_ resource: UInt64) -> String? {
        guard resource != 0, !nonImageResources.contains(resource),
              let name = resourceNames[resource], assets[name] != nil else { return nil }
        return name
    }

    /// A filter need not be drawable to be part of the value or travel on a cable.
    mutating func importedEffects(_ effects: [LayerEffect], owner: String) -> Value {
        .array(effects.compactMap { effect in
            guard effect.amount.isFinite, Value.object(effect.parameters).isFinite else {
                warnings.append("“\(owner)” has a nonfinite value in \(effect.kind?.name ?? effect.filter), so that effect was left out.")
                return nil
            }
            if !effect.canDraw {
                warnings.append("“\(owner)” uses the \(effect.filter) effect. Tango keeps its settings but does not draw it.")
            }
            var bound = effect
            if let key = LayerEffect.Diamond.Drawing(effect.filter)?.imageKey,
               case var .object(reference) = effect.parameters[key],
               reference["type"] == .number(7), case let .text(id) = reference["id"],
               let resource = UInt64(id), resource != 0 {
                if let name = effectImageName(resource) {
                    reference["asset"] = .text(name)
                    bound.parameters[key] = .object(reference)
                } else {
                    warnings.append("“\(owner)” uses \(effect.filter) without its image \(id). Tango skips this effect.")
                }
            }
            return bound.stored
        })
    }

    /// A stored LAYER_EFFECTS value on a value patch's or combiner's input, as Tango keeps it.
    /// Nil when the port holds another type or a cable feeds it.
    mutating func layerEffectsLiteral(_ port: SourcePort, owner: String, connected: Bool) throws -> Value? {
        guard !connected, port.type == Self.layerEffectsType, let raw = valueTables[port.id] ?? port.defaultTable,
              let stored = try storedLayerEffects(raw) else { return nil }
        return importedEffects(stored, owner: owner)
    }

    /// A layer's Effects port: its stored chain, as the view's Effects. Video, HLS and Lottie
    /// layers keep theirs and are filtered frame by frame, as Origami's renderer wraps any
    /// content layer with effects (`DRCARenderLayerHostPlan`). A kind Tango cannot filter
    /// (`LayerProperty.properties(for:)` leaves Effects out: a screen, a camera, a component
    /// instance) keeps none, and is named when it has some.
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

    /// An editable effect patch or Layer Effect Combiner, including filters the viewer skips.
    mutating func createLayerEffect(_ source: SourcePatch, id: UInt64, unplaced: inout Int, connected: Set<UInt64>) throws {
        let effect = LayerEffect.Kind(builtin: source.builtin)
        let diamond = Self.diamondEffects[source.builtin]
        let kind = effect?.patchKind ?? diamond?.patchKind ?? LayerEffect.combinerKind
        let title = source.name.isEmpty ? (effect?.name ?? diamond?.name ?? "Layer Effect Combiner") : source.name
        var node = PatchNode(kind: kind, name: source.name.isEmpty ? nil : source.name)
        if let position = source.position {
            node.position = position
        } else {
            node.position = .init(x: Double(unplaced % 5) * 360, y: Double(unplaced / 5) * 360)
            unplaced += 1
        }
        var mapped: [UInt64: String] = [:]
        if let diamond {
            if diamond.drawing == nil {
                warnings.append("“\(title)” produces a \(diamond.filter) effect. Tango keeps the patch and its cables but does not draw the filter.")
            }
            for port in source.inputs {
                guard let input = diamond.inputs.first(where: { port.tag == 0 ? $0.port.name == port.name : $0.tag == port.tag }) else {
                    warnings.append("“\(title)” has an unknown input “\(port.name)”, which was left out.")
                    continue
                }
                let key = input.port.id
                mapped[port.id] = key
                if input.port.type == .fixed(.json) {
                    node.inputs[key] = try jsonLiteral(port)
                } else if input.port.type == .fixed(.text), let raw = valueTables[port.id] ?? port.defaultTable,
                          try [6, 7].contains(buffer.scalar(raw, 0, 1)) {
                    let resource = try buffer.scalar(raw, 7, 8)
                    if input.key == diamond.drawing?.imageKey {
                        let name = effectImageName(resource)
                        if resource != 0, name == nil, !connected.contains(port.id) {
                            warnings.append("“\(title)” is missing image \(resource) for \(input.port.name). Tango skips this effect.")
                        }
                        node.inputs[key] = .text(name ?? "")
                    } else {
                        node.inputs[key] = .text(resource == 0 ? "" : String(resource))
                    }
                } else {
                    node.inputs[key] = values[port.id] ?? port.defaultValue
                }
            }
        } else if let effect {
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
        let output = source.builtin == LayerEffect.combinerBuiltin ? "effects" : "effect"
        for port in source.outputs where port.tag == Self.layerEffectsOutputTag || source.outputs.count == 1 {
            mapped[port.id] = output
        }
        nodes[id] = node
        ports[id] = mapped
    }
}
