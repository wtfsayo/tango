import Foundation
import PaperModel
import PaperEngine

/// The hidden backdrop inside origami.BackgroundEffect and ios.Material.
nonisolated extension OrigamiGraph {
    /// Builtin::PRIVATE_BLUR_LAYER (builtins_generated.h).
    static let backdropBlurBuiltin: UInt64 = 7009
    static let backdropEffectsTag: UInt64 = 39

    /// The view property a Blur Effect input sets, with the range Origami holds it to before
    /// it reaches the renderer (BlurLayerPatch in special_layer_patches.cpp, LayerDefaults):
    /// Blur Radius 171 (0…80), Saturation 172 (0…4) and Blur Scale 173 (0…1).
    static func backdropBlurInput(tag: UInt64) -> (property: LayerProperty, range: ClosedRange<Double>)? {
        switch tag {
        case 171: (.backgroundBlur, 0...80)
        case 172: (.backgroundSaturation, 0...4)
        case 173: (.backgroundBlurScale, 0...1)
        default: nil
        }
    }

    /// A stored Blur Effect value as the renderer receives it: held to its range, with a Blur
    /// Radius of 0.01 or less switching the blur off. Nil for another port or a value that
    /// is not a number.
    static func backdropBlurValue(_ value: Double, tag: UInt64) -> Double? {
        guard let input = backdropBlurInput(tag: tag), value.isFinite else { return nil }
        let held = min(max(value, input.range.lowerBound), input.range.upperBound)
        return tag == 171 && held <= 0.01 ? 0 : held
    }

    /// The input whose stored value `port` takes at playback: itself, or the first input of
    /// the value patches relaying into it, as a component's published input reaches its body
    /// (origami.BackgroundEffect carries its Blend Mode and Effects to its backdrop that way).
    /// Nil when a patch upstream computes it.
    private func storedSource(of port: SourcePort, on id: UInt64) -> SourcePort? {
        var current = port, patch = id
        var visited = Set<UInt64>()
        while let cable = connections.first(where: { $0.2 == patch && $0.3 == current.id }) {
            guard let relay = patches[cable.0], relay.builtin == 4001, relay.inputs.count == 1, relay.outputs.count == 1,
                  visited.insert(cable.0).inserted else { return nil }
            patch = cable.0
            current = relay.inputs[0]
        }
        return current
    }

    /// Holds a cabled Blur Radius, Saturation or Blur Scale to Origami's range through an
    /// editable Clamp patch between the cable and the view.
    mutating func connectBackdropBlur(cables: inout [Connection]) throws {
        for id in patchOrder {
            guard let source = patches[id], source.builtin == Self.backdropBlurBuiltin,
                  let view = nodes[id], view.kind == PatchKind.view else { continue }
            let name = layers[id]?.name ?? (source.name.isEmpty ? "Blur Effect" : source.name)
            var clamps = 0
            for port in source.inputs {
                if let input = Self.backdropBlurInput(tag: port.tag) {
                    guard connections.contains(where: { $0.2 == id && $0.3 == port.id }) else { continue }
                    let clamp = PatchNode(kind: "clamp", position: Point2(x: view.position.x - 300, y: view.position.y + Double(clamps) * 120),
                                          name: port.name.isEmpty ? nil : port.name,
                                          inputs: ["min": .number(input.range.lowerBound), "max": .number(input.range.upperBound)])
                    clamps += 1
                    generated.append(clamp)
                    routedInputs[id, default: [:]][port.id] = PortRef(node: clamp.id, port: "value")
                    cables.append(Connection(from: PortRef(node: clamp.id, port: "result"),
                                             to: PortRef(node: view.id, port: input.property.rawValue)))
                } else if port.tag == Self.backdropEffectsTag {
                    // The Effects are drawn (`OrigamiLayerEffects`); a relayed chain of none filters nothing.
                    var applied = true
                    if let origin = storedSource(of: port, on: id) {
                        let raw = valueTables[origin.id] ?? origin.defaultTable
                        applied = try raw.flatMap { try storedLayerEffects($0) }?.contains { $0.kind != nil } ?? false
                    }
                    if applied { noteBackdropEffects(on: id, name: name) }
                }
            }
        }
    }
}
