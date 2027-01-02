import Foundation
import PaperModel
import PaperEngine

nonisolated extension OrigamiGraph.SourcePort {
    // GesturePatch.h and InteractionPatch.h assign different tags to Tap,
    // and the same tag to Translation and Force.
    func touchOutput(gesture: Bool) -> String? {
        switch tag {
        case 1001: return "down"
        case 1010: return "position"
        case 1002 where gesture, 1003 where !gesture: return "tap"
        case 1004 where gesture: return "velocity"
        case 1005: return gesture ? "translation" : "force"
        case 0:
            let key = name.lowercased()
            switch key {
            case "down", "position", "tap": return key
            case "velocity", "translation": return gesture ? key : nil
            case "force": return gesture ? nil : key
            default: return nil
            }
        default: return nil
        }
    }
}

/// Origami's Gesture (`builtin.layer.gesture`, builtin 7504; `Engine/builtins/GesturePatch.h`):
/// Layer (tag 100) and Enable (tag 1) in; Down (1001), Tap (1002), Position (1010), Velocity
/// (1004) and Translation (1005) out. It runs as `origamiGesture`, which follows one touch
/// as Origami's does (`OrigamiGesture`).
nonisolated extension OrigamiGraph {
    static let gestureBuiltin: UInt64 = 7504

    func handlesGesture(_ source: SourcePatch) -> Bool {
        source.builtin == Self.gestureBuiltin || (source.builtin == 0 && source.prototype == "builtin.layer.gesture")
    }

    /// The Layer a file stores becomes the view the patch is attached to. An unwritten Layer,
    /// or an empty one, is Origami's empty path: the patch follows a touch anywhere. A cable
    /// into Layer stays, and names the layer every frame; a layer stored as well stays
    /// attached for editing, as on Interaction. A layer the document lacks is named by no
    /// view, so the patch observes nothing and keeps its cables.
    mutating func prepareGesture() {
        for id in patchOrder {
            guard let source = patches[id], handlesGesture(source) else { continue }
            let title = source.name.isEmpty ? source.prototype : source.name
            var node = PatchNode(kind: "origamiGesture", position: source.position ?? .zero, name: source.name.isEmpty ? nil : source.name)
            var mapped: [UInt64: String] = [:]
            // By tag; a file without tags by name.
            func named(_ port: SourcePort, _ name: String) -> Bool { port.tag == 0 && port.name.lowercased() == name }
            for port in source.inputs {
                if port.tag == 100 || named(port, "layer") { mapped[port.id] = OrigamiLayerTarget.port }
                else if port.tag == 1 || named(port, "enable") { mapped[port.id] = "enabled" }
            }
            for port in source.outputs {
                mapped[port.id] = port.touchOutput(gesture: true)
            }
            if let enable = source.inputs.first(where: { mapped[$0.id] == "enabled" }),
               let value = (values[enable.id] ?? enable.defaultValue)?.coerced(to: .bool) {
                node.inputs["enabled"] = value
            }
            if let input = source.inputs.first(where: { mapped[$0.id] == OrigamiLayerTarget.port }) {
                // An unwritten Layer is IDInvalid, the empty path.
                let stored = targets[input.id] ?? (valueTables[input.id] == nil ? 0 : nil)
                if connections.contains(where: { $0.2 == id && $0.3 == input.id }) {
                    node.layerID = stored.flatMap { $0 == 0 ? nil : layers[$0]?.id }
                } else if let stored, stored != 0 {
                    if let layer = layers[stored] {
                        node.layerID = layer.id
                    } else {
                        node.inputs[OrigamiLayerTarget.port] = .text("missing")
                        warnings.append("“\(title)” targets missing view \(stored). Its Gesture patch observes nothing and keeps its cables.")
                    }
                } else if stored == nil {
                    node.inputs[OrigamiLayerTarget.port] = .text("missing")
                    warnings.append("“\(title)” stores a Layer that names no view. Its Gesture patch observes nothing and keeps its cables.")
                }
            }
            nodes[id] = node
            ports[id] = mapped
        }
    }
}
