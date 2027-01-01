import Foundation
import PaperModel
import PaperEngine

/// Origami's color builders and splitters (builtins 8006–8011): ports by the tags in
/// Engine/builtins/color_patches.h, in declaration order when a file has none.
nonisolated extension OrigamiGraph {
    private struct ColorPatch {
        let kind: String
        let inputs: [(tag: UInt64, port: String)]
        let outputs: [(tag: UInt64, port: String)]
    }

    private static let colorPatches: [UInt64: ColorPatch] = [
        8006: ColorPatch(kind: "origamiRGBColor", inputs: [(1, "red"), (2, "green"), (3, "blue"), (4, "alpha")], outputs: [(11, "color")]),
        // HSL Color's output shares tag 1 with Hue; inputs and outputs are matched separately.
        8007: ColorPatch(kind: "origamiHSLColor", inputs: [(1, "hue"), (2, "saturation"), (3, "lightness"), (4, "alpha")], outputs: [(1, "color")]),
        8008: ColorPatch(kind: "origamiColorToRGB", inputs: [(1, "color")], outputs: [(11, "red"), (12, "green"), (13, "blue"), (14, "alpha")]),
        8009: ColorPatch(kind: "origamiColorToHSL", inputs: [(1, "color")], outputs: [(11, "hue"), (12, "saturation"), (13, "lightness"), (14, "alpha")]),
        8010: ColorPatch(kind: "origamiHexColor", inputs: [(1, "hex")], outputs: [(11, "color")]),
        8011: ColorPatch(kind: "origamiColorToHex", inputs: [(1, "color")], outputs: [(11, "hex")]),
    ]

    private static let colorPrototypes: [String: UInt64] = [
        "builtin.color.rgb": 8006, "builtin.color.hsl": 8007, "builtin.color.toRgb": 8008,
        "builtin.color.toHsl": 8009, "builtin.color.hex": 8010, "builtin.color.toHex": 8011,
    ]

    private func colorBuiltin(_ source: SourcePatch) -> UInt64? {
        Self.colorPatches[source.builtin] != nil ? source.builtin : Self.colorPrototypes[source.prototype]
    }

    func handlesColor(_ source: SourcePatch) -> Bool { colorBuiltin(source) != nil }

    mutating func prepareColor() throws {
        let space: OrigamiColorSpace = sourceProfile == .displayP3 ? .displayP3 : .sRGB
        for id in patchOrder {
            guard let source = patches[id], let builtin = colorBuiltin(source), let patch = Self.colorPatches[builtin] else { continue }
            var node = PatchNode(kind: patch.kind, position: source.position ?? .zero, name: source.name.isEmpty ? nil : source.name)
            if space != .sRGB { node.inputs["colorSpace"] = .text(space.rawValue) }
            let native = PatchRegistry.standard.ports(for: node)
            var mapped: [UInt64: String] = [:]
            func match(_ ports: [SourcePort], _ names: [(tag: UInt64, port: String)]) -> [(SourcePort, String)] {
                ports.enumerated().compactMap { index, port -> (SourcePort, String)? in
                    if let named = names.first(where: { $0.tag == port.tag }) { return (port, named.port) }
                    return port.tag == 0 && index < names.count ? (port, names[index].port) : nil
                }
            }
            for (port, name) in match(source.inputs, patch.inputs) {
                mapped[port.id] = name
                guard let type = native.input(name)?.type else { continue }
                if type == .color {
                    // The literal is read as Origami stores it, in the source space, then
                    // carried as the Tango color that converts back to exactly that.
                    if let raw = valueTables[port.id] ?? port.defaultTable, case let .color(color)? = try buffer.value(raw) {
                        node.inputs[name] = .color(space.color(fromSource: color))
                    } else if case let .color(color)? = values[port.id] ?? port.defaultValue {
                        node.inputs[name] = .color(color)
                    }
                } else if let value = (values[port.id] ?? port.defaultValue)?.coerced(to: type) {
                    node.inputs[name] = value
                }
            }
            for (port, name) in match(source.outputs, patch.outputs) { mapped[port.id] = name }
            nodes[id] = node
            ports[id] = mapped
        }
    }
}
