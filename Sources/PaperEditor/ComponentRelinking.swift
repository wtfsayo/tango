import Foundation
import PaperModel

/// One component instance given a definition of its own (fork), or moved to another
/// definition in the document (relink), keeping what the instance itself holds: its name,
/// frame and other properties, the values given to its inputs, and its cables.
///
/// The ids inside a definition belong to that definition: expansion gives every instance
/// its own copies (`ComponentExpansion.derive`), and a component is edited on its own
/// (`Document.inside(of:)`). So a fork keeps the inside's ids, and with them the ids of its
/// published ports, which its uses store: only the component's own id is new. A relink
/// moves each port the instance uses to the target's port of the same id, or else of the
/// same name, of the same type.
extension DocumentStore {
    /// Why an instance could not be forked or relinked. Nothing was changed.
    public struct ComponentLinkError: Error, CustomStringConvertible, Equatable {
        public let message: String
        public var description: String { message }
        init(_ message: String) { self.message = message }
    }

    /// The instance `id` in what is being edited, and the definition it uses.
    private func linkedInstance(_ id: LayerID) throws -> (layer: Layer, definition: ComponentDefinition) {
        guard let layer = document.layer(id) else {
            throw ComponentLinkError("That view is not in what is being edited.")
        }
        guard layer.kind == .component, let use = layer.component else {
            throw ComponentLinkError("\(layer.name) is not a component instance.")
        }
        guard let definition = fullDocument.component(use.id) else {
            throw ComponentLinkError("The component \(layer.name) uses is not in this document.")
        }
        return (layer, definition)
    }

    /// Gives instance `id` a copy of its component of its own, to edit without changing the
    /// component's other uses. The copy is local (no library, so no library updates), named
    /// `name` or after the original, made unique. Components used inside it are shared, not
    /// copied. One undo step; returns the copy's id.
    @discardableResult
    public func forkComponent(of id: LayerID, named name: String? = nil) throws -> ComponentID {
        let original = try linkedInstance(id).definition
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var fork = original
        fork.id = ComponentID()
        fork.name = uniqueComponentName(trimmed.isEmpty ? original.name : trimmed)
        fork.library = nil
        fork.origin = nil
        guard canInsert(fork) else {
            throw ComponentLinkError("\(original.name) cannot be forked here: it would contain the component being edited.")
        }
        apply("Fork Component") { document in
            document.components.append(fork)
            Self.use(fork.id, for: id, in: &document, ports: nil)
        }
        guard document.layer(id)?.component?.id == fork.id else {
            throw ComponentLinkError("The instance could not be forked.")
        }
        return fork.id
    }

    /// Makes instance `id` use component `target`, a definition in this document. Every
    /// published input and output the instance uses (a value given to an input, a cable, a
    /// port shown on its patch or published further out) must have a counterpart in
    /// `target`: the port of the same id, or else the one port of the same name, of the same
    /// type. Those uses move to it; nothing else about the instance changes. One undo step.
    public func relinkComponent(_ id: LayerID, to target: ComponentID) throws {
        let (layer, current) = try linkedInstance(id)
        guard let definition = fullDocument.component(target) else {
            throw ComponentLinkError("That component is not in this document.")
        }
        guard definition.id != current.id else {
            throw ComponentLinkError("\(layer.name) already uses \(definition.name).")
        }
        guard canInsert(definition) else {
            throw ComponentLinkError("\(definition.name) cannot go here: it contains the component being edited.")
        }
        let ports = try relinkedPorts(of: layer, from: current, to: definition)
        apply("Relink Component") { document in
            Self.use(definition.id, for: id, in: &document, ports: ports)
        }
        guard document.layer(id)?.component?.id == definition.id else {
            throw ComponentLinkError("The instance could not be relinked.")
        }
    }

    /// For each port of `old` that `layer` uses, the id it has in `new`.
    private func relinkedPorts(
        of layer: Layer, from old: ComponentDefinition, to new: ComponentDefinition
    ) throws -> [String: String] {
        let inputs = Dictionary(old.inputs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let outputs = Dictionary(old.outputs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var used = Set(layer.component?.inputs.keys.filter { inputs[$0] != nil } ?? [])
        let graph = document.graph
        if let node = graph.viewNode(layer: layer.id) {
            for cable in graph.connections {
                if cable.to.node == node.id, inputs[cable.to.port] != nil { used.insert(cable.to.port) }
                if cable.from.node == node.id, outputs[cable.from.port] != nil { used.insert(cable.from.port) }
            }
            for port in node.shownPorts ?? [] where inputs[port] != nil || outputs[port] != nil { used.insert(port) }
            for holder in graph.nodes {
                for port in holder.published ?? [] where port.inner.node == node.id {
                    if port.isOutput ? outputs[port.inner.port] != nil : inputs[port.inner.port] != nil { used.insert(port.inner.port) }
                }
            }
        }
        var map: [String: String] = [:]
        var taken: [String: ComponentPort] = [:]
        // In the order the component shows its ports, so the same refusal comes each time.
        for port in old.inputs + old.outputs where used.contains(port.id) {
            let isInput = inputs[port.id] != nil
            let what = isInput ? "input" : "output"
            let candidates = isInput ? new.inputs : new.outputs
            let match: ComponentPort
            if let same = candidates.first(where: { $0.id == port.id }) {
                match = same
            } else {
                let named = candidates.filter { $0.name == port.name }
                guard let only = named.first else {
                    throw ComponentLinkError("\(new.name) has no \(what) \"\(port.name)\" (\(port.type.rawValue)), which \(layer.name) uses.")
                }
                guard named.count == 1 else {
                    throw ComponentLinkError("\(new.name) has \(named.count) \(what)s called \"\(port.name)\": it cannot be told which one \(layer.name)'s becomes. Rename one of them.")
                }
                match = only
            }
            guard match.type == port.type else {
                throw ComponentLinkError("The \(what) \"\(port.name)\" of \(layer.name) is \(port.type.rawValue), but \"\(match.name)\" of \(new.name) is \(match.type.rawValue).")
            }
            if let other = taken[match.id] {
                throw ComponentLinkError("The \(what)s \"\(other.name)\" and \"\(port.name)\" of \(layer.name) would both become \"\(match.name)\" of \(new.name).")
            }
            taken[match.id] = port
            map[port.id] = match.id
        }
        return map
    }

    /// Points the instance layer `id` and its patch at component `component`, moving the
    /// ports in `ports` (old id → new id) wherever the instance's uses name them. nil when
    /// every port keeps its id (a fork).
    private static func use(_ component: ComponentID, for id: LayerID, in document: inout Document, ports: [String: String]?) {
        let newInputs: Set<String> = ports == nil ? [] : Set(document.component(component)?.inputs.map(\.id) ?? [])
        document.screen.update(id) { layer in
            guard let old = layer.component else { return }
            var inputs = old.inputs
            if let ports {
                inputs = [:]
                // A value kept for a port the old component no longer had stays, unless the
                // new component has a port by that id, which it would then set unasked.
                for (port, value) in old.inputs where ports[port] == nil && !newInputs.contains(port) { inputs[port] = value }
                for (port, value) in old.inputs { if let moved = ports[port] { inputs[moved] = value } }
            }
            layer.component = ComponentUse(id: component, inputs: inputs)
        }
        guard let node = document.graph.viewNode(layer: id) else { return }
        document.graph.update(node.id) { patch in
            patch.componentID = component
            if let ports, let shown = patch.shownPorts { patch.shownPorts = shown.map { ports[$0] ?? $0 } }
        }
        guard let ports, !ports.isEmpty else { return }
        for holder in document.graph.nodes where holder.published?.contains(where: { $0.inner.node == node.id }) == true {
            document.graph.update(holder.id) { patch in
                patch.published = patch.published?.map { port in
                    var moved = port
                    if port.inner.node == node.id, let id = ports[port.inner.port] { moved.inner.port = id }
                    return moved
                }
            }
        }
        // Cables on ports whose id changes, taken out and put back on the new ids, in order.
        let moving = document.graph.connections.filter { cable in
            (cable.to.node == node.id && ports[cable.to.port].map { $0 != cable.to.port } == true)
                || (cable.from.node == node.id && ports[cable.from.port].map { $0 != cable.from.port } == true)
        }
        for cable in moving { document.graph.disconnect(input: cable.to) }
        for cable in moving {
            var to = cable.to, from = cable.from
            if to.node == node.id, let id = ports[to.port] { to.port = id }
            if from.node == node.id, let id = ports[from.port] { from.port = id }
            document.graph.connect(from: from, to: to)
        }
    }
}
