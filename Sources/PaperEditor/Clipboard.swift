import AppKit
import PaperEngine
import PaperModel

/// A piece of a document that can be copied: layers, patches, the cables into them, and
/// the components the layers use.
public struct DocumentFragment: Codable, Sendable {
    public var layers: [Layer] = []
    public var nodes: [PatchNode] = []
    public var connections: [Connection] = []
    public var components: [ComponentDefinition] = []
    /// The document's files the copied views show (pictures, movies, models), so they
    /// come along into another document. Absent in what older versions copied.
    public var assets: [String: Data]?
    var imageScales: [String: Double]?
    var imageNames: [String: String]?

    public var isEmpty: Bool { layers.isEmpty && nodes.isEmpty }

    /// Use the library's typed cable and instance slots for the copied level too.
    fileprivate var copiedLevel: ComponentDefinition {
        ComponentDefinition(name: "", root: Layer(name: "", kind: .screen, children: layers),
                            graph: Graph(nodes: nodes, connections: connections))
    }

    @MainActor fileprivate mutating func renameAssets(_ renamed: [String: String]) {
        let ports = LibraryAssetPorts(components)
        var level = copiedLevel
        level.renameAssets(renamed, ports: ports)
        layers = level.root.children
        nodes = level.graph.nodes
        for index in components.indices { components[index].renameAssets(renamed, ports: ports) }
    }

    /// The properties whose text names a file of the document. Only these: a label that
    /// happens to read `photo.png` is words, not a reference.
    static let assetProperties: [LayerProperty] = [.image, .video]

    static let sceneFiles = ["model", "texture", "normalMap", "armMap", "emissionMap", "heightMap", "scatterMask"]

    /// Imported images keep their resource ID; only the binding is a filename.
    /// Change just that field, retaining unknown fields and disabled effects.
    static func renameEffectImage(in entry: inout Value, key: String, to name: String) {
        guard case var .object(fields) = entry, case var .object(parameters)? = fields["parameters"],
              case var .object(image)? = parameters[key] else { return }
        if case .text? = image["asset"] {
            image["asset"] = .text(name)
        } else {
            image["id"] = .text(name)
            if UInt64(name) != nil { image["asset"] = .text(name) }
        }
        parameters[key] = .object(image)
        fields["parameters"] = .object(parameters)
        entry = .object(fields)
    }

    /// The asset names `layers` refer to, including effect masks and color maps.
    static func assetNames(in layers: [Layer], among names: Set<String>) -> Set<String> {
        var found: Set<String> = []
        func visit(_ layer: Layer) {
            for property in assetProperties {
                if case let .text(text)? = layer.properties[property], names.contains(text) { found.insert(text) }
            }
            for entry in layer.properties[.effects]?.arrayValue ?? [] {
                if let name = LayerEffect(entry)?.imageAsset, names.contains(name) { found.insert(name) }
            }
            if let shader = layer.shader {
                for input in ShaderSource.uniforms(of: shader) where input.kind == .texture {
                    if case let .text(name)? = shader.inputs[input.name], names.contains(name) { found.insert(name) }
                }
            }
            if let sky = layer.scene?.environmentFile, names.contains(sky) { found.insert(sky) }
            for object in layer.scene?.objects ?? [] {
                for key in sceneFiles {
                    if case let .text(file)? = object.values[key], names.contains(file) { found.insert(file) }
                }
                if let model = object.model, names.contains(model) { found.insert(model) }
            }
            layer.children.forEach(visit)
        }
        layers.forEach(visit)
        return found
    }

    static func assetPort(of node: PatchNode) -> String? {
        switch node.kind {
        case "playSound", "origamiSoundPlayer": "sound"
        case "origamiBase64EncodeImage", "origamiBase64EncodeSound": "data"
        case "origamiImageInfo", "origamiResourceInfo": "image"
        case "origamiVariableBlurEffect", "origamiDisplacementMapEffect", "origamiChromaticAberrationMapEffect": "maskImage"
        case "origamiLuminanceMapEffect", "origamiLUTEffect": "colorMap"
        default: nil
        }
    }

    // A pin’s title and ID can have the same spelling as a file.
    static func pinImage(_ entry: Value) -> String? {
        guard case let .object(fields) = entry, case let .text(name)? = fields["image"], !name.isEmpty else { return nil }
        return name
    }

    static func collectAssets(in node: PatchNode, among assets: [String: Data], into names: inout Set<String>) {
        if let port = assetPort(of: node), case let .text(name)? = node.inputs[port], assets[name] != nil {
            names.insert(name)
        } else if node.kind == OrigamiSoundKit.kind {
            for case let .text(name) in node.inputs["sounds"]?.arrayValue ?? [] where assets[name] != nil {
                names.insert(name)
            }
        } else if node.kind == OrigamiMapPins.kind {
            for entry in node.inputs["annotations"]?.arrayValue ?? [] {
                if let name = pinImage(entry), assets[name] != nil { names.insert(name) }
            }
        }
    }

    static func renamingAssets(in node: PatchNode, _ renamed: [String: String]) -> PatchNode {
        if node.kind == OrigamiSoundKit.kind, case let .array(sounds)? = node.inputs["sounds"] {
            var copy = node
            copy.inputs["sounds"] = .array(sounds.map { sound in renamed[sound.textValue].map(Value.text) ?? sound })
            return copy
        }
        var copy = node
        let port = assetPort(of: node)
        if node.kind == OrigamiMapPins.kind {
            if case var .array(items)? = node.inputs["annotations"] {
                for index in items.indices {
                    guard let name = pinImage(items[index]), let new = renamed[name],
                          case var .object(fields) = items[index] else { continue }
                    fields["image"] = .text(new)
                    items[index] = .object(fields)
                }
                copy.inputs["annotations"] = .array(items)
            }
        } else if let port, case let .text(name)? = node.inputs[port], let new = renamed[name] {
            copy.inputs[port] = .text(new)
        }
        // A cable can select a different picture on each row. Move table keys together
        // so a collision chain never reads a row written earlier in the same paste.
        if port == "image" || node.kind == OrigamiMapPins.kind, case let .object(rows)? = node.inputs["pictures"] {
            var moved = rows
            for old in renamed.keys { moved[old] = nil }
            for (old, new) in renamed {
                if let row = rows[old] { moved[new] = row }
            }
            copy.inputs["pictures"] = .object(moved)
        }
        return copy
    }

    /// Every reference to an asset in `renamed` changed to its new name.
    static func renaming(_ layer: Layer, _ renamed: [String: String]) -> Layer {
        var copy = layer
        for property in assetProperties {
            if case let .text(text)? = copy.properties[property], let new = renamed[text] { copy.properties[property] = .text(new) }
        }
        if case var .array(entries)? = copy.properties[.effects] {
            for index in entries.indices {
                if let effect = LayerEffect(entries[index]), let name = effect.imageAsset, let new = renamed[name],
                   let key = LayerEffect.Diamond.Drawing(effect.filter)?.imageKey {
                    renameEffectImage(in: &entries[index], key: key, to: new)
                }
            }
            copy.properties[.effects] = .array(entries)
        }
        if var shader = copy.shader {
            for input in ShaderSource.uniforms(of: shader) where input.kind == .texture {
                if case let .text(name)? = shader.inputs[input.name], let new = renamed[name] {
                    shader.inputs[input.name] = .text(new)
                }
            }
            copy.shader = shader
        }
        renameSceneFiles(in: &copy, renamed)
        copy.children = copy.children.map { renaming($0, renamed) }
        return copy
    }

    static func renameSceneFiles(in copy: inout Layer, _ renamed: [String: String]) {
        if var scene = copy.scene {
            if let sky = scene.environmentFile, let new = renamed[sky] { scene.values["environment"] = .text(new) }
            for index in scene.objects.indices {
                for key in sceneFiles {
                    if case let .text(file)? = scene.objects[index].values[key], let new = renamed[file] {
                        scene.objects[index].values[key] = .text(new)
                    }
                }
                if let model = scene.objects[index].model, let new = renamed[model] { scene.objects[index].model = new }
            }
            copy.scene = scene
        }
    }
}

extension DocumentStore {
    static let pasteboardType = NSPasteboard.PasteboardType("com.tango.fragment")

    /// The selected layers (outermost ones only) with the patches bound to them.
    public func fragmentOfSelectedLayers() -> DocumentFragment {
        fragment(ofLayers: selectedLayers, with: [])
    }

    /// The selected patches. A view's patch is the view, so the view comes along with
    /// everything bound to it. Other patches bound to a view (an Interaction) stay behind
    /// unless their view is copied too.
    public func fragmentOfSelectedPatches() -> DocumentFragment {
        let chosen = document.graph.nodes.filter { selectedNodes.contains($0.id) }
        let views = Set(chosen.filter { $0.kind == PatchKind.view }.compactMap(\.layerID))
        return fragment(ofLayers: views, with: chosen.filter { $0.layerID == nil })
    }

    private func fragment(ofLayers ids: Set<LayerID>, with free: [PatchNode]) -> DocumentFragment {
        let screen = document.screen
        // The screen itself is never copied, so it does not hide the views in it either.
        let candidates = ids.subtracting([screen.id])
        let chosen = candidates.filter { id in
            !screen.path(to: id).dropLast().contains { candidates.contains($0.id) }
        }
        let layers = screen.flattened.filter { chosen.contains($0.id) }
        let inside = Set(layers.flatMap { $0.flattened.map(\.id) })
        // What is attached to a copied view comes along, and so does what is kept in one:
        // the patches that give a container its behavior, and that it publishes from.
        let nodes = document.graph.nodes.filter { node in
            node.layerID.map(inside.contains) ?? node.home.map(inside.contains) ?? false
        }
        let taken = Set(nodes.map(\.id))
        return fragment(layers: layers, nodes: nodes + free.filter { !taken.contains($0.id) })
    }

    private func fragment(layers: [Layer], nodes: [PatchNode]) -> DocumentFragment {
        let ids = Set(nodes.map(\.id))
        var used: Set<ComponentID> = []
        func collect(_ layer: Layer) {
            if let use = layer.component, let definition = fullDocument.component(use.id), !used.contains(use.id) {
                used.insert(use.id)
                used.formUnion(fullDocument.componentsUsed(by: definition))
            }
            layer.children.forEach(collect)
        }
        layers.forEach(collect)
        let components = fullDocument.components.filter { used.contains($0.id) }
        var fragment = DocumentFragment(
            layers: layers, nodes: nodes,
            connections: document.graph.connections.filter { ids.contains($0.to.node) },
            components: components
        )
        guard !assets.isEmpty else { return fragment }
        let ports = LibraryAssetPorts(components)
        var named = fragment.copiedLevel.files(among: assets, ports: ports)
        for component in components { named.formUnion(component.files(among: assets, ports: ports)) }
        if !named.isEmpty {
            fragment.assets = assets.filter { named.contains($0.key) }
            fragment.imageScales = fullDocument.screen.origamiImageScales?.filter { named.contains($0.key) }
            fragment.imageNames = fullDocument.screen.origamiImageNames?.filter { named.contains($0.key) }
        }
        return fragment
    }

    /// Deep-clones a single view (its subtree, attached/homed patches, internal cables, and
    /// referenced components) into `parent` (or its current parent if nil), returning the new
    /// view's id without disturbing the person's selection.
    @discardableResult
    public func duplicateView(_ id: LayerID, into targetParent: LayerID? = nil, named name: String? = nil) -> LayerID? {
        guard id != document.screen.id, let original = document.layer(id) else { return nil }
        let destination = targetParent ?? document.screen.parent(of: id)?.id ?? document.screen.id
        guard document.layer(destination)?.kind.canHaveChildren == true else { return nil }
        let fragment = fragment(ofLayers: [id], with: [])
        guard !fragment.isEmpty else { return nil }
        let previousSelection = selectedNodes
        let beforeIDs = Set(document.screen.flattened.map(\.id))
        guard insert(fragment, actionName: "Duplicate View") else { return nil }
        let createdID = document.screen.flattened.first { !beforeIDs.contains($0.id) && $0.name == original.name }?.id
            ?? document.screen.flattened.first { !beforeIDs.contains($0.id) }?.id
        guard let createdID else {
            selectedNodes = previousSelection
            return nil
        }
        if document.screen.parent(of: createdID)?.id != destination {
            moveView(createdID, toParent: destination, at: nil)
        }
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            renameLayer(createdID, to: name)
        }
        selectedNodes = previousSelection
        return createdID
    }

    /// Adds a copy of `fragment` to what is being edited, with fresh ids, and selects it.
    /// Cables from patches outside the fragment are kept when those patches exist here.
    @discardableResult
    public func insert(_ fragment: DocumentFragment, actionName: String = "Paste") -> Bool {
        var fragment = fragment
        // What cannot be pasted here (a component into itself) changes nothing, files included.
        guard !fragment.isEmpty, fragment.components.allSatisfy(canInsert) else { return false }
        // Files the views show come along; one whose name is taken here by other bytes
        // comes under a new name, and the copied views say that name.
        var added: [String] = []
        let before = Set(assets.keys)
        if let carried = fragment.assets, !carried.isEmpty {
            var renamed: [String: String] = [:]
            var scales: [String: Double] = [:], names: [String: String] = [:]
            let screen = fullDocument.screen
            for (name, data) in carried.sorted(by: { $0.key < $1.key }) {
                // Identical pixels can represent different point sizes or source names.
                let scale = fragment.imageScales?[name], original = fragment.imageNames?[name]
                let given = Self.addAsset(data, named: name, into: &assets) { existing in
                    (scales[existing] ?? screen.origamiImageScales?[existing] ?? 1) == (scale ?? 1)
                        && (names[existing] ?? screen.origamiImageNames?[existing]) == original
                }
                if given != name { renamed[name] = given }
                if !before.contains(given) {
                    scales[given] = scale
                    names[given] = original
                }
                added.append(given)
            }
            if !renamed.isEmpty { fragment.renameAssets(renamed) }
            fragment.imageScales = scales.isEmpty ? nil : scales
            fragment.imageNames = names.isEmpty ? nil : names
        } else {
            fragment.imageScales = nil
            fragment.imageNames = nil
        }
        guard let copied = insertCopy(fragment, into: containerForNewViews.id, home: openView, actionName: actionName) else {
            // Refused after all: the files brought for it go again.
            for name in added where !before.contains(name) { assets[name] = nil }
            return false
        }
        for name in Set(added).subtracting(before) {
            if let data = assets[name] { registerUndoWithStep { self.registerUndoOfAsset(name, data: data) } }
        }
        // Only what shows at this level is selected: the copied views (not the views
        // inside them) and the patches kept here, never those kept inside a copied view.
        let tops = Set(copied.layers)
        let made = Set(copied.nodes)
        let document = self.document
        let level = openContainer
        let shown = document.graph.nodes.filter { made.contains($0.id) && document.shows($0, in: level) }
        if !tops.isEmpty { selectedLayers = tops }
        if !shown.isEmpty { selectedNodes = Set(shown.map(\.id)) }
        return true
    }

    /// Adds a copy of `fragment` with fresh ids, selecting nothing, and says what was made:
    /// the copies of its top views and of its patches. A view whose original is here lands
    /// beside it; one from elsewhere goes into `container`, and a patch kept nowhere in the
    /// fragment is kept in `home`. One undo step.
    func insertCopy(
        _ fragment: DocumentFragment, into container: LayerID, home: LayerID?, actionName: String
    ) -> (layers: [LayerID], nodes: [NodeID])? {
        guard !fragment.isEmpty else { return nil }
        let screen = document.screen
        var layerIDs: [LayerID: LayerID] = [:]
        func copy(_ layer: Layer) -> Layer {
            var clone = layer
            clone.id = LayerID()
            layerIDs[layer.id] = clone.id
            clone.children = layer.children.map(copy)
            return clone
        }
        // A copy lands beside the original when the original is here, else on the screen.
        var placements: [(layer: Layer, parent: LayerID)] = []
        for layer in fragment.layers {
            var clone = copy(layer)
            let parent = screen.parent(of: layer.id)
            let nudge = (parent?.arrangement ?? .view) == .view ? 16.0 : 0
            let position = clone.value(.position).pointValue
            clone.set(.position, .point(Point2(x: position.x + nudge, y: position.y + nudge)))
            // One from elsewhere goes where new views go; a screen stays a screen.
            placements.append((clone, parent?.id ?? (layer.isPage ? screen.id : container)))
        }
        // Resolve cross-tree sources only after every copied view has its new ID.
        for index in placements.indices { placements[index].layer.remapCloneSources { layerIDs[$0] } }

        var nodeIDs: [NodeID: NodeID] = [:]
        var nodes: [PatchNode] = []
        for node in fragment.nodes {
            var clone = node
            clone.id = NodeID()
            if let layer = node.layerID {
                // Bound patches come along only with their layer.
                guard let mapped = layerIDs[layer] else { continue }
                clone.layerID = mapped
            }
            if node.layerID == nil { clone.home = node.home.flatMap { layerIDs[$0] } ?? home }
            clone.remapLayerInputs { layerIDs[$0] }
            if node.kind == OrigamiMapView.kind, node.inputs["identity"] == .text(node.id.uuidString) {
                clone.inputs["identity"] = .text(clone.id.uuidString)
            }
            clone.position = Point2(x: node.position.x + 24, y: node.position.y + 24)
            nodeIDs[node.id] = clone.id
            nodes.append(clone)
        }
        for index in nodes.indices {
            nodes[index].remapGestureDependency { nodeIDs[$0] ?? document.graph.node($0)?.id }
            // A copied screen's Navigate keeps its Navigate Back only when that came along too.
            nodes[index].origamiDismiss = nodes[index].origamiDismiss.flatMap { nodeIDs[$0] }
        }
        // What a copied view published points at the copies inside it.
        for index in nodes.indices where nodes[index].published != nil {
            let kept = (nodes[index].published ?? []).compactMap { port -> PublishedPort? in
                guard let inner = nodeIDs[port.inner.node] else { return nil }
                // The port keeps its id: cables on it and a port published from it further
                // out are copied with that id.
                var copy = port
                copy.inner.node = inner
                return copy
            }
            nodes[index].published = kept.isEmpty ? nil : kept
        }
        let existing = Set(document.graph.nodes.map(\.id))
        let connections = fragment.connections.compactMap { connection -> Connection? in
            guard let to = nodeIDs[connection.to.node] else { return nil }
            let from = nodeIDs[connection.from.node] ?? (existing.contains(connection.from.node) ? connection.from.node : nil)
            guard let from else { return nil }
            return Connection(
                from: PortRef(node: from, port: connection.from.port), to: PortRef(node: to, port: connection.to.port)
            )
        }
        let usable = fragment.components.filter(canInsert)
        guard usable.count == fragment.components.count else { return nil }

        apply(actionName) { document in
            if let scales = fragment.imageScales {
                document.screen.origamiImageScales = (document.screen.origamiImageScales ?? [:]).merging(scales) { _, new in new }
            }
            if let names = fragment.imageNames {
                document.screen.origamiImageNames = (document.screen.origamiImageNames ?? [:]).merging(names) { _, new in new }
            }
            for component in usable { document.adopt(component) }
            for placement in placements { document.screen.insert(placement.layer, into: placement.parent) }
            for node in nodes { document.graph.add(node) }
            for connection in connections { document.graph.connect(from: connection.from, to: connection.to) }
        }
        return (placements.map(\.layer.id), nodes.map(\.id))
    }

    public func duplicateSelectedLayers() { insert(fragmentOfSelectedLayers(), actionName: "Duplicate") }
    public func duplicateSelectedPatches() { insert(fragmentOfSelectedPatches(), actionName: "Duplicate") }

    // MARK: Pasteboard

    /// Puts `fragment` on the pasteboard. False when there was nothing to put there.
    @discardableResult
    func copyToPasteboard(_ fragment: DocumentFragment) -> Bool {
        guard !fragment.isEmpty, let data = try? JSONEncoder().encode(fragment) else { return false }
        let pasteboard = self.pasteboard
        pasteboard.clearContents()
        pasteboard.setData(data, forType: Self.pasteboardType)
        return true
    }

    /// Cut: copies the selected patches and deletes them, but only when something was
    /// copied. A patch bound to a view (an Interaction) cannot be copied without its view,
    /// and is not deleted as if it had been. False when nothing happened.
    @discardableResult
    func cutSelectedPatches() -> Bool {
        let fragment = fragmentOfSelectedPatches()
        guard copyToPasteboard(fragment) else { return false }
        // Only what went to the pasteboard is deleted: a patch bound to a view left behind
        // (or the screen's own patch) stays.
        let copiedViews = Set(fragment.layers.map(\.id))
        let copiedNodes = Set(fragment.nodes.map(\.id))
        let doomed = selectedNodes.filter { id in
            guard let node = document.graph.node(id) else { return false }
            if node.kind == PatchKind.view { return node.layerID.map(copiedViews.contains) ?? false }
            return copiedNodes.contains(id)
        }
        deletePatches(doomed)
        return true
    }

    @discardableResult
    func pasteFromPasteboard() -> Bool {
        guard let data = pasteboard.data(forType: Self.pasteboardType),
              let fragment = try? JSONDecoder().decode(DocumentFragment.self, from: data)
        else { return false }
        return insert(fragment)
    }

    /// Moves a layer to a new place among its siblings. `index` counts from the back.
    public func moveLayer(_ id: LayerID, in parent: LayerID, to index: Int) {
        guard let container = document.layer(parent),
              let current = container.children.firstIndex(where: { $0.id == id })
        else { return }
        let target = min(max(index > current ? index - 1 : index, 0), container.children.count - 1)
        guard target != current else { return }
        apply("Reorder View") { document in
            document.screen.update(parent) { parent in
                let layer = parent.children.remove(at: current)
                parent.children.insert(layer, at: target)
            }
        }
    }
}
