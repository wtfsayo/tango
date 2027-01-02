import Foundation
import PaperModel
import PaperEngine

nonisolated extension OrigamiGraph {
    /// Origami passes a layer along as a value: a Value, Wireless Broadcaster or Receiver that
    /// holds one hands it to the Interaction or Layer Info its cable reaches. Tango names a
    /// layer by its ID as text (`OrigamiLayerTarget`), so each such input holds the ID of
    /// the view it names. An empty path stays empty, the root; a layer that is not in the
    /// document is named by no ID, so what reads it observes nothing.
    mutating func initializeLayerValues() {
        // A Clone Layer's own Layer names the view it mirrors (`initializeCloneSources`).
        initializeCloneSources()
        let registry = PatchRegistry.standard
        for id in patchOrder {
            guard let source = patches[id], var node = nodes[id], node.kind != PatchKind.view,
                  // Interaction, Layer Info and Scroll are attached to their view; Option Picker,
                  // Convert Position and Snapshot name their layers themselves.
                  ![PatchKind.interaction, "origamiLayerInfo", "origamiOptionPicker", "scroll"].contains(node.kind),
                  !hasDedicatedImporter(source) else { continue }
            let native = registry.ports(for: node)
            var changed = false
            for port in source.inputs where port.type == 13 {
                guard let target = targets[port.id], target != 0, let name = ports[id]?[port.id],
                      native.input(name)?.type == .text, node.inputs[name] == nil else { continue }
                if let layer = layers[target] {
                    node.inputs[name] = .text(layer.id.uuidString)
                    if OrigamiImageDetection.Kind(rawValue: node.kind) == nil {
                        if node.origamiLayerInputs == nil { node.origamiLayerInputs = [] }
                        node.origamiLayerInputs?.append(name)
                    }
                } else {
                    node.inputs[name] = .text("missing")
                    warnings.append("“\(source.name.isEmpty ? source.prototype : source.name)” names missing view \(target). What reads it observes nothing.")
                }
                changed = true
            }
            if changed { nodes[id] = node }
        }
    }
}
