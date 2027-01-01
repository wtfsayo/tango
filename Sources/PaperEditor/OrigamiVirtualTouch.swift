import Foundation
import PaperModel
import PaperEngine

/// Origami's Virtual Touch (`builtin.virtualTouch`, builtin 5017; `Engine/builtins/VirtualTouchPatch.h`):
/// inputs Down (tag 1), Position (tag 2) and Force (tag 3), and no outputs. It runs as
/// `origamiVirtualTouch`, whose touches the runtime lands on the prototype a frame later.
nonisolated extension OrigamiGraph {
    func handlesVirtualTouch(_ source: SourcePatch) -> Bool {
        source.builtin == 5017 || (source.builtin == 0 && source.prototype == "builtin.virtualTouch")
    }

    mutating func prepareVirtualTouch() {
        let byTag: [UInt64: String] = [1: "down", 2: "position", 3: "force"]
        let byName = ["down": "down", "position": "position", "force": "force"]
        for id in patchOrder {
            guard let source = patches[id], handlesVirtualTouch(source) else { continue }
            var node = PatchNode(kind: "origamiVirtualTouch", position: source.position ?? .zero,
                                 name: source.name.isEmpty ? nil : source.name)
            let spec = PatchRegistry.standard.ports(for: node)
            var mapped: [UInt64: String] = [:]
            for port in source.inputs {
                // By its tag; a file without tags by its name.
                guard let key = byTag[port.tag] ?? (port.tag == 0 ? byName[port.name.lowercased()] : nil) else { continue }
                mapped[port.id] = key
                if let value = values[port.id] ?? port.defaultValue, let type = spec.input(key)?.type,
                   let converted = value.coerced(to: type) {
                    node.inputs[key] = converted
                }
            }
            nodes[id] = node
            ports[id] = mapped
        }
    }
}
