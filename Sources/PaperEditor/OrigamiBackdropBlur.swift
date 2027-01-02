import Foundation
import PaperModel
import PaperEngine

/// The hidden backdrop inside origami.BackgroundEffect and ios.Material.
nonisolated extension OrigamiGraph {
    /// Builtin::PRIVATE_BLUR_LAYER (builtins_generated.h).
    static let backdropBlurBuiltin: UInt64 = 7009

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

    /// Holds a cabled Blur Radius, Saturation or Blur Scale to Origami's range through an
    /// editable Clamp patch between the cable and the view.
    mutating func connectBackdropBlur(cables: inout [Connection]) {
        for id in patchOrder {
            guard let source = patches[id], source.builtin == Self.backdropBlurBuiltin,
                  let view = nodes[id], view.kind == PatchKind.view else { continue }
            var clamps = 0
            for port in source.inputs {
                guard let input = Self.backdropBlurInput(tag: port.tag),
                      connections.contains(where: { $0.2 == id && $0.3 == port.id }) else { continue }
                let clamp = PatchNode(kind: "clamp", position: Point2(x: view.position.x - 300, y: view.position.y + Double(clamps) * 120),
                                      name: port.name.isEmpty ? nil : port.name,
                                      inputs: ["min": .number(input.range.lowerBound), "max": .number(input.range.upperBound)])
                clamps += 1
                generated.append(clamp)
                routedInputs[id, default: [:]][port.id] = PortRef(node: clamp.id, port: "value")
                cables.append(Connection(from: PortRef(node: clamp.id, port: "result"),
                                         to: PortRef(node: view.id, port: input.property.rawValue)))
            }
        }
    }
}
