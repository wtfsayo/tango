import PaperEngine
import PaperModel

extension AssistantToolbox {
    private static let builtInPatchKinds = Set(PatchRegistry.standard.library.map(\.kind))

    /// A replacement must not acquire a binding, run code, or start a service by
    /// inheriting a live patch's inputs. Check both ends, even on an unwired patch.
    private func ordinaryPatch(_ kind: String, in registry: PatchRegistry) throws -> PatchDefinition {
        guard Self.builtInPatchKinds.contains(kind), let definition = registry.definition(kind), definition.isAvailable,
              definition.origin == nil, definition.capability == nil, definition.deviceOutputs == nil,
              !DocumentStore.touchPatchKinds.contains(kind),
              !OrigamiBluetooth.kinds.contains(kind), !OrigamiWebSocket.kinds.contains(kind),
              ![PatchKind.javascript, PatchKind.navigateBack, "restartPrototype", "networkRequest",
                OrigamiNetworkRequest.kind, "webSocket", "broadcast", "receive"].contains(kind) else {
            throw Problem("“\(kind)” isn’t an ordinary built-in patch. Choose another patch from the library.")
        }
        switch definition.category {
        case .math, .logic, .animation, .loop, .state, .utility, .data, .input: return definition
        case .component, .control, .layer, .device, .ai, .media:
            throw Problem("Can’t use \(definition.name) in replace_patch. Choose an ordinary processing patch.")
        }
    }

    func replacePatch(_ old: PatchNode, with kind: String) throws {
        let registry = store.registry
        let source = try ordinaryPatch(old.kind, in: registry)
        let target = try ordinaryPatch(kind, in: registry)
        // Only ordinary metadata travels. Reject kind-specific state (including
        // imported behavior) rather than discarding it or leaving it dormant.
        var next = PatchNode(id: old.id, kind: old.kind, position: old.position, name: old.name,
                             inputs: old.inputs, valueType: old.valueType, inputCount: old.inputCount)
        next.home = old.home
        next.source = old.source
        guard next == old else { throw Problem("This patch has special settings that can’t move to another kind.") }
        guard old.kind != kind else { throw Problem("This patch is already \(target.name).") }
        next.kind = kind
        if source.isGeneric || old.valueType != nil {
            let type = old.valueType ?? registry.valueType(for: old)
            guard source.genericTypes.contains(type), target.genericTypes.contains(type) else {
                throw Problem("\(target.name) can’t keep the patch’s \(type.rawValue) type.")
            }
            if registry.valueType(for: next) != type { next.valueType = type }
        }
        if let count = old.inputCount, target.variableInputs?.range.contains(count) != true {
            throw Problem("\(target.name) can’t keep \(count) repeated inputs.")
        }

        let before = registry.ports(for: old), after = registry.ports(for: next)
        func requirePort(_ id: String, output: Bool) throws {
            let original = output ? before.output(id) : before.input(id)
            let replacement = output ? after.output(id) : after.input(id)
            guard let original, let replacement, original.type == replacement.type,
                  original.options == replacement.options else {
                throw Problem("\(target.name) can’t keep the \(output ? "output" : "input") “\(id)” with its original type and choices.")
            }
        }
        for (id, value) in old.inputs {
            try requirePort(id, output: false)
            guard let input = after.input(id), value.coerced(to: input.type) != nil,
                  input.options.isEmpty || input.options.contains(value.textValue) else {
                throw Problem("The stored value for “\(id)” doesn’t fit \(target.name).")
            }
        }
        // A different library default must not change the value shown when a
        // cable is unplugged (e.g. Add's B is zero, Multiply's is one).
        for input in before.inputs where old.inputs[input.id] == nil {
            if let other = after.input(input.id), other.type == input.type,
               other.defaultValue != input.defaultValue {
                try requirePort(input.id, output: false)
                next.inputs[input.id] = input.defaultValue
            }
        }
        let graph = store.document.graph
        for cable in graph.connections where cable.from.node == old.id || cable.to.node == old.id {
            if cable.from.node == old.id { try requirePort(cable.from.port, output: true) }
            if cable.to.node == old.id { try requirePort(cable.to.port, output: false) }
            // With the same concrete type at this end, the original graph also
            // checks the peer and any conversion without copying the graph.
            guard registry.canConnect(from: cable.from, to: cable.to, in: graph) else {
                throw Problem("An existing cable is incompatible. Check its two ports before replacing the patch.")
            }
        }
        // Published ports reference the inner port even without a direct cable.
        for view in graph.nodes where view.published != nil {
            for port in view.published ?? [] where port.inner.node == old.id {
                try requirePort(port.inner.port, output: port.isOutput)
            }
        }
        func change(_ document: inout PaperModel.Document) {
            document.graph.update(old.id) { $0 = next }
        }
        if store.scope == nil, graph.connections.contains(where: { $0.to.port == ShaderUse.codePort }) {
            // A change far upstream can change the shader's declared inputs.
            let staged = store.privateCopy()
            staged.apply("Replace Patch", change)
            staged.settleArrivingShaderCode()
            guard staged.document.graph.connections == graph.connections else {
                throw Problem("Replacing this patch would disconnect a shader input.")
            }
            store.apply("Replace Patch") { $0 = staged.document }
        } else {
            store.apply("Replace Patch", change)
        }
    }
}
