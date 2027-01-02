import Foundation
import PaperEngine
import PaperModel
import PaperRender
import UniformTypeIdentifiers

/// How the place a stored file name arrives at reads the file.
nonisolated enum AssetKind: Hashable, Comparable {
    case picture, movie, sound, model, environment
    /// The same stored value also reaches something that reads it as words or a number,
    /// so changing it would change more than which file is shown.
    case notAFile

    var noun: String {
        switch self {
        case .picture: "a picture (PNG, JPEG, GIF, HEIC, TIFF, BMP or WebP)"
        case .movie: "a movie"
        case .sound: "a sound"
        case .model: "a 3D model (USDZ, USD, USDA, USDC or OBJ)"
        case .environment: "a picture or Radiance HDR file"
        case .notAFile: "something other than a file"
        }
    }
}

/// Where the value of a patch that `AssetUsage` counts as a file goes: the media views,
/// sound and encoding patches it is cabled to, followed through component inputs.
struct AssetDestinations {
    private let document: PaperModel.Document
    private var known: [String: Set<AssetKind>] = [:]

    init(_ document: PaperModel.Document) { self.document = document }

    static func viewFile(_ port: String) -> AssetKind? {
        switch port {
        case LayerProperty.image.rawValue: .picture
        case LayerProperty.video.rawValue: .movie
        case SceneUse.portID("environment"): .environment
        default: nil
        }
    }

    /// The file patch port `port` of `node` reads, if it reads one (`DocumentFragment.assetPort`).
    static func kind(readBy node: PatchNode, port: String) -> AssetKind? {
        guard DocumentFragment.assetPort(of: node) == port else { return nil }
        return port == "image" || port == "maskImage" || port == "colorMap" || node.kind == "origamiBase64EncodeImage" ? .picture : .sound
    }

    /// What the `value` output of `source` reaches, in the screen's graph (nil) or a component's.
    /// Empty when it reaches nothing; `.notAFile` among them when anything reads it otherwise.
    mutating func kinds(from source: NodeID, in component: ComponentID?) -> Set<AssetKind> {
        let key = "\(component?.uuidString ?? "screen")/\(source.uuidString)"
        if let found = known[key] { return found }
        // A component that reaches itself is not followed: it reads as unclear.
        known[key] = [.notAFile]
        let root: Layer
        let graph: Graph
        if let component {
            guard let definition = document.component(component) else { return [.notAFile] }
            root = definition.root
            graph = definition.graph
        } else {
            root = document.screen
            graph = document.graph
        }
        var found: Set<AssetKind> = []
        for cable in graph.connections {
            let from = graph.resolved(cable.from, output: true)
            guard from.node == source, from.port == "value" else { continue }
            let to = graph.resolved(cable.to, output: false)
            guard let target = graph.node(to.node) else {
                found.insert(.notAFile)
                continue
            }
            if target.kind == PatchKind.view {
                if let kind = Self.viewFile(to.port) {
                    found.insert(kind)
                    continue
                }
                if let layer = target.layerID, let use = root.find(layer)?.component,
                   let port = UUID(uuidString: to.port),
                   document.component(use.id)?.graph.node(port)?.kind == PatchKind.componentInput {
                    found.formUnion(kinds(from: port, in: use.id))
                    continue
                }
            } else if let kind = Self.kind(readBy: target, port: to.port) {
                found.insert(kind)
                continue
            }
            found.insert(.notAFile)
        }
        known[key] = found
        return found
    }
}

extension AssistantToolbox {
    /// At most this many of the document's files are offered when a replacement is refused.
    static let replaceAssetSuggestionLimit = 12

    /// The kinds a package file can be read as, from its name, as imports and the
    /// Inspector tell them apart. Its bytes are never opened.
    static func assetKinds(ofFile name: String) -> Set<AssetKind> {
        let suffix = (name as NSString).pathExtension.lowercased()
        var kinds: Set<AssetKind> = []
        if suffix == "hdr" { kinds.insert(.environment) }
        if LayerRenderer.modelExtensions.contains(suffix) { kinds.insert(.model) }
        if let type = UTType(filenameExtension: suffix) {
            if ImportedPicture.portableTypes.contains(where: { type.conforms(to: $0) }) {
                kinds.formUnion([.picture, .environment])
            }
            if type.conforms(to: .movie) { kinds.insert(.movie) }
            if type.conforms(to: .audio) { kinds.insert(.sound) }
        }
        return kinds
    }

    /// `asset` or `replacement`: the exact name of a package file, as `asset_usage` takes it.
    private func packageFileName(_ any: Any?, _ key: String) throws -> String {
        let limit = AgentServer.assetNameLimit
        guard let name = any as? String, !name.isEmpty, name.utf8.count <= limit,
              !name.contains("/"), name != ".", name != ".." else {
            throw Problem("Pass \(key): the exact name of one of the document's files (at most \(limit) bytes), not a path.")
        }
        return name
    }

    private func describe(_ use: AssetUsage.Reference) -> String {
        var text: String
        switch use.place {
        case let .view(_, name, property, shaderInput, object):
            text = "“\(name)” " + (object.map { "\($0.name) \(property)" } ?? shaderInput.map { "texture \($0)" } ?? property)
        case let .effectImage(_, name, index, key):
            text = "“\(name)” effect \(index + 1) " + (key == "inputColorMap" ? "color map" : "mask")
        case let .instance(_, name, _, port, portName):
            text = "“\(name)” input \(portName ?? port)"
        case let .patch(_, kind, name, port, portName, index):
            text = "patch “\(name ?? kind)” \(portName ?? port)" + (index.map { " item \($0 + 1)" } ?? "")
        }
        if let component = use.component { text += " in component “\(component.name)”" }
        return text
    }

    /// How the place `use` names the file reads it.
    private func kinds(of use: AssetUsage.Reference, in document: PaperModel.Document,
                       _ destinations: inout AssetDestinations) -> Set<AssetKind> {
        switch use.place {
        case let .view(_, _, property, shaderInput, object):
            if shaderInput != nil { return [.picture] }
            if object != nil { return [property == "model" ? .model : .picture] }
            switch property {
            case "environment": return [.environment]
            case LayerProperty.image.rawValue: return [.picture]
            case LayerProperty.video.rawValue: return [.movie]
            default: return [.notAFile]
            }
        case .effectImage: return [.picture]
        case let .instance(_, _, component, port, _):
            guard let id = UUID(uuidString: port) else { return [] }
            return destinations.kinds(from: id, in: component)
        case let .patch(id, kind, _, port, _, index):
            if index != nil { return kind == OrigamiMapPins.kind ? [.picture] : [.sound] }
            let graph = use.component.map { document.component($0.id)?.graph ?? Graph() } ?? document.graph
            guard let node = graph.node(id) else { return [] }
            if let kind = AssetDestinations.kind(readBy: node, port: port) { return [kind] }
            return destinations.kinds(from: id, in: use.component?.id)
        }
    }

    /// Points one use at `new`. False when the use no longer names `old` exactly.
    private func retarget(_ use: AssetUsage.Reference, in document: inout PaperModel.Document,
                          from old: String, to new: String) -> Bool {
        let was = Value.text(old), now = Value.text(new)
        var done = false
        func point(_ value: inout Value?) {
            guard value == was else { return }
            value = now
            done = true
        }
        func editRoot(_ change: (inout Layer) -> Void) {
            if let id = use.component?.id {
                guard let index = document.components.firstIndex(where: { $0.id == id }) else { return }
                change(&document.components[index].root)
            } else {
                change(&document.screen)
            }
        }
        func editGraph(_ change: (inout Graph) -> Void) {
            if let id = use.component?.id {
                guard let index = document.components.firstIndex(where: { $0.id == id }) else { return }
                change(&document.components[index].graph)
            } else {
                change(&document.graph)
            }
        }
        switch use.place {
        case let .view(id, _, property, shaderInput, object):
            editRoot { root in
                root.update(id) { layer in
                    if let shaderInput {
                        guard var shader = layer.shader else { return }
                        point(&shader.inputs[shaderInput])
                        layer.shader = shader
                    } else if let object {
                        guard var scene = layer.scene, let index = scene.objects.firstIndex(where: { $0.id == object.id }) else { return }
                        if property == "model", scene.objects[index].model == old {
                            scene.objects[index].model = new
                            done = true
                        }
                        point(&scene.objects[index].values[property])
                        layer.scene = scene
                    } else if property == "environment" {
                        guard var scene = layer.scene, scene.environmentFile == old else { return }
                        scene.values["environment"] = now
                        layer.scene = scene
                        done = true
                    } else if let key = LayerProperty(rawValue: property) {
                        point(&layer.properties[key])
                    }
                }
            }
        case let .effectImage(id, _, index, key):
            editRoot { root in
                root.update(id) { layer in
                    guard case var .array(entries)? = layer.properties[.effects], entries.indices.contains(index),
                          LayerEffect(entries[index])?.imageAsset == old else { return }
                    DocumentFragment.renameEffectImage(in: &entries[index], key: key, to: new)
                    layer.properties[.effects] = .array(entries)
                    done = true
                }
            }
        case let .instance(id, _, _, port, _):
            editRoot { root in
                root.update(id) { layer in
                    guard var component = layer.component else { return }
                    point(&component.inputs[port])
                    layer.component = component
                }
            }
        case let .patch(id, _, _, port, _, index):
            editGraph { graph in
                graph.update(id) { node in
                    if let index {
                        guard case var .array(items)? = node.inputs[port], items.indices.contains(index) else { return }
                        if node.kind == OrigamiMapPins.kind {
                            guard case var .object(fields) = items[index], fields["image"] == was else { return }
                            fields["image"] = now
                            items[index] = .object(fields)
                        } else {
                            guard items[index] == was else { return }
                            items[index] = now
                        }
                        node.inputs[port] = .array(items)
                        done = true
                    } else {
                        point(&node.inputs[port])
                    }
                }
            }
        }
        return done
    }

    /// `replace_asset`: every typed use of the package file `asset` (views, shader textures,
    /// scene files, sound and encoding patches, component instances' inputs and the local
    /// component definitions) points at `replacement` instead, one undo step. Files are
    /// neither opened, written nor removed. Refused whole, with nothing changed, when a use
    /// is inside a library component, is read as more than a file, or can't read `replacement`.
    func replaceAsset(_ asset: Any?, with replacement: Any?) throws {
        let old = try packageFileName(asset, "asset")
        let new = try packageFileName(replacement, "replacement")
        guard store.scope == nil else {
            throw Problem("replace_asset changes every use in the document, not only this component's. Use exit_component first.")
        }
        guard old != new else { throw Problem("“\(old)” is both asset and replacement. Name another of the document's files as replacement.") }
        let document = store.fullDocument
        let uses = AssetUsage(of: old, in: document, registry: store.registry).references
        guard !uses.isEmpty else {
            throw Problem("Nothing in the document uses “\(old)” as a file. Names are exact; asset_usage lists where a file is used.")
        }
        for use in uses {
            guard let component = use.component, let definition = document.component(component.id),
                  definition.library != nil || definition.origin != nil else { continue }
            throw Problem("\(describe(use)) uses “\(old)”, and “\(definition.name)” comes from the \(definition.library ?? "linked") library, so its definition stays as the library has it. Make a local copy of the component first.")
        }
        var destinations = AssetDestinations(document)
        var needed: [(use: AssetUsage.Reference, kind: AssetKind)] = []
        for use in uses {
            let read = kinds(of: use, in: document, &destinations)
            // A picture can feed a view and the scene's lighting through the same cable.
            if read == [.picture, .environment] {
                needed.append((use, .picture))
                continue
            }
            guard read.count == 1, let kind = read.first, kind != .notAFile else {
                let reads = read.sorted().map(\.noun).joined(separator: " and ")
                throw Problem("\(describe(use)) passes “\(old)” on to \(reads.isEmpty ? "nothing that reads it as a file" : reads), so replacing it is ambiguous. Change that use by itself.")
            }
            needed.append((use, kind))
        }
        let wanted = Set(needed.map(\.kind))
        guard let data = store.assets[new], !data.isEmpty else {
            let fitting = store.assets.filter { !$0.value.isEmpty && wanted.isSubset(of: Self.assetKinds(ofFile: $0.key)) && $0.key != old }
                .keys.sorted().prefix(Self.replaceAssetSuggestionLimit)
            throw Problem("The document has no file “\(new)”. Files that fit every use: \(fitting.isEmpty ? "none" : fitting.joined(separator: ", ")).")
        }
        let offered = Self.assetKinds(ofFile: new)
        if let misfit = needed.first(where: { !offered.contains($0.kind) }) {
            throw Problem("\(describe(misfit.use)) needs \(misfit.kind.noun), and “\(new)” isn’t one.")
        }
        var next = document
        for use in uses {
            guard retarget(use, in: &next, from: old, to: new) else {
                throw Problem("\(describe(use)) no longer names “\(old)” exactly.")
            }
        }
        // Each use moved, and only those: a place that named both files would lose one.
        let before = AssetUsage(of: new, in: document, registry: store.registry).references.count
        guard AssetUsage(of: old, in: next, registry: store.registry).references.isEmpty,
              AssetUsage(of: new, in: next, registry: store.registry).references.count == before + uses.count else {
            throw Problem("A place names both “\(old)” and “\(new)”, so replacing one would lose the other. Change it by itself.")
        }
        store.apply("Replace Asset") { $0 = next }
    }
}
