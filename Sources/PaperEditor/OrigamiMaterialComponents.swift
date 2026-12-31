import Foundation
import PaperModel

nonisolated extension OrigamiGraph {
    /// ExternalComponentF can carry a full ComponentAndValuesF, even without a cache entry.
    mutating func externalComponentDefinitions(_ external: [Int]) throws -> [String: Int] {
        var definitions: [String: Int] = [:]
        for entry in external {
            guard let container = try buffer.table(entry, 0), let patch = try buffer.table(container, 0),
                  let prototype = try buffer.string(patch, 2), !prototype.isEmpty else {
                warnings.append("An external component without an embedded definition needs its original library.")
                continue
            }
            // These have native adapters that consume the instance ports, not the body ports.
            switch prototype {
            case "ios.Screen", "desktop.Screen", "material.Screen", "ios.TextField",
                 "ios.VisualEffect", "ios.Slider", "origami.Shimmer": continue
            default: definitions[prototype] = container
            }
        }
        return definitions
    }

    /// Preserve published output identity even when it has no outgoing cable.
    mutating func routeComponentOutputs() {
        for (id, outputs) in componentOutputs where nodes[id] != nil {
            for (port, source) in outputs {
                guard routedOutputs[id]?[port] == nil else { continue }
                if let output = routedOutputs[source.patch]?[source.port] {
                    routedOutputs[id, default: [:]][port] = output
                } else if let node = nodes[source.patch], let name = ports[source.patch]?[source.port] {
                    routedOutputs[id, default: [:]][port] = PortRef(node: node.id, port: name)
                }
            }
        }
    }
}
