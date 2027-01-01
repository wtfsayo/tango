import Foundation
import PaperModel
import PaperEngine

/// Origami's Accent Color (builtin 8012, `builtin.color.accentColor`), which material.Home
/// feeds its wallpaper before seeding a Material 3 Color System with the result.
///
/// The Origami this imports has no implementation of it. `builtin_to_prototype.cpp` names the
/// builtin, but `Engine/core/builtins.cpp` registers no PatchPrototype for it
/// (`builtins/color_patches.cpp` stops at Color to Hex, 8011). `Evaluator.cpp` returns before
/// evaluating a builtin without a prototype, so its Color output (tag 200) is never written and
/// every reader gets the port's stored default (`EvalPort::readLoop`). A missing default is
/// `Value{0.0}` (`graph.h`), and an untyped one is a FLOAT too (`value.fbs`). A Color port reads
/// that through `ToFloatVec4Visitor` (`value.cpp`), and a VEC4 splitter casts it with the same
/// visitor. The picture never reaches the output.
///
/// Keep the picture connected for editing without letting it drive or repeat the stored color.
/// This happens only when the value is one of the types that visitor reads
/// exactly and every reader is a Color port (VEC4 subtype 4). Otherwise the patch stays
/// unsupported.
nonisolated extension OrigamiGraph {
    func isAccentColor(_ source: SourcePatch) -> Bool {
        source.builtin == 8012 || source.prototype == "builtin.color.accentColor"
    }

    mutating func prepareAccentColor(_ id: UInt64, _ source: SourcePatch) throws {
        let output = source.outputs.first(where: { $0.tag == 200 }) ?? (source.outputs.count == 1 ? source.outputs.first : nil)
        guard let output, let color = try heldAccentColor(output),
              connections.allSatisfy({ cable in
                  guard cable.0 == id, cable.1 == output.id else { return true }
                  guard let reader = patches[cable.2]?.inputs.first(where: { $0.id == cable.3 }) else { return false }
                  return reader.type == 3 && reader.subtype == 4
              }) else {
            warnings.append("Patch “\(source.name.isEmpty ? source.prototype : source.name)” (builtin \(source.builtin)) is not supported and was omitted.")
            return
        }
        let name = source.name.isEmpty ? "Accent Color" : source.name
        var node = PatchNode(kind: "origamiAccentColor", position: source.position ?? .zero,
                             name: name, inputs: ["value": .color(color)])
        ports[id] = [output.id: "value"]
        if let image = source.inputs.first(where: { $0.tag == 100 || ($0.tag == 0 && $0.name == "Image") }) {
            ports[id, default: [:]][image.id] = "image"
            node.inputs["image"] = values[image.id] ?? image.defaultValue
        }
        nodes[id] = node
        warnings.append("“\(name)” can’t pick a color from a picture. Like open-source Origami, Tango uses the stored color. Edit Stored Color to change it.")
    }

    /// The output's stored default as a Color port reads it (`ToFloatVec4Visitor`), in Tango's
    /// color space, or nil for a value type that isn't handled here.
    private func heldAccentColor(_ port: SourcePort) throws -> ColorValue? {
        guard let table = port.defaultTable else {
            switch port.defaultValue {
            case nil: return .clear
            case let .number(value)?: return ColorValue(white: value, alpha: value)
            case let .bool(value)?: return ColorValue(white: value ? 1 : 0, alpha: value ? 1 : 0)
            // A color literal on a Color port was already read into Tango's space.
            case let .color(value)?: return value
            default: return nil
            }
        }
        func vector(_ index: Int, count: Int) throws -> [Double] {
            guard let offset = try buffer.field(table, index) else { return Array(repeating: 0, count: count) }
            return try (0..<count).map { try buffer.double(offset + $0 * 8) }
        }
        let components: [Double]
        // Type and value slots of ValueF (value.fbs).
        switch try buffer.scalar(table, 0, 1) {
        case 0: components = try Array(repeating: vector(1, count: 1)[0], count: 4)
        case 1: components = try vector(2, count: 2) + [0, 0]
        case 2: components = try vector(3, count: 3) + [0]
        case 3: components = try vector(4, count: 4)
        case 5: components = try Array(repeating: buffer.scalar(table, 6, 1) != 0 ? 1 : 0, count: 4)
        case 6: components = try Array(repeating: Double(Int64(bitPattern: buffer.scalar(table, 7, 8))), count: 4)
        default: return nil
        }
        return sourceProfile.sRGBColor(ColorValue(red: components[0], green: components[1], blue: components[2], alpha: components[3]))
    }
}
