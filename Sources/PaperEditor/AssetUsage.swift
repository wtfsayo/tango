import Foundation
import PaperEngine
import PaperModel

/// Where a document, as stored, names one of its package's files: on its screens and inside
/// each component definition. Only places whose text is read as a file count, the ones
/// copying and library adoption follow (`DocumentFragment.assetNames`, `collectAssets`,
/// `ComponentDefinition.assetSlots`): a label that reads `photo.png` is not a reference.
struct AssetUsage {
    struct Reference {
        enum Place {
            case view(LayerID, String, property: String, shaderInput: String?, object: (id: String, name: String)?)
            case effectImage(LayerID, String, index: Int, key: String)
            case instance(LayerID, String, component: ComponentID, port: String, portName: String?)
            case patch(NodeID, kind: String, name: String?, port: String, portName: String?, index: Int?)
        }

        var component: (id: ComponentID, name: String)?
        var screen: (id: LayerID, name: String)?
        var place: Place
    }

    private(set) var references: [Reference] = []
    private let target: Value
    private let document: PaperModel.Document
    private let ports: LibraryAssetPorts
    private let registry: PatchRegistry

    init(of name: String, in document: PaperModel.Document, registry: PatchRegistry) {
        target = .text(name)
        self.document = document
        self.registry = registry
        ports = LibraryAssetPorts(document.components)
        var pages: [LayerID: Layer] = [:]
        for page in document.screen.pages {
            for layer in page.flattened { pages[layer.id] = page }
        }
        // Read as a definition is, so the screen's patches go through the same file slots.
        visit(ComponentDefinition(name: "", root: document.screen, graph: document.graph), in: nil, pages: pages)
        for definition in document.components {
            visit(definition, in: (definition.id, definition.name), pages: [:])
        }
    }

    private mutating func visit(_ definition: ComponentDefinition, in component: (id: ComponentID, name: String)?, pages: [LayerID: Layer]) {
        func add(_ place: Reference.Place, on id: LayerID?) {
            let page = id.flatMap { pages[$0] }
            references.append(Reference(component: component, screen: page.map { ($0.id, $0.name) }, place: place))
        }
        for layer in definition.root.flattened {
            func viewRow(_ property: String, shaderInput: String? = nil, object: SceneObject? = nil) {
                add(.view(layer.id, layer.name, property: property, shaderInput: shaderInput,
                          object: object.map { ($0.id, $0.name) }), on: layer.id)
            }
            for property in DocumentFragment.assetProperties where layer.properties[property] == target {
                viewRow(property.rawValue)
            }
            for (index, entry) in (layer.properties[.effects]?.arrayValue ?? []).enumerated() {
                if let effect = LayerEffect(entry), effect.imageAsset.map(Value.text) == target,
                   let key = LayerEffect.Diamond.Drawing(effect.filter)?.imageKey {
                    add(.effectImage(layer.id, layer.name, index: index, key: key), on: layer.id)
                }
            }
            if let shader = layer.shader {
                for input in ShaderSource.uniforms(of: shader) where input.kind == .texture && shader.inputs[input.name] == target {
                    viewRow(ShaderUse.portID(input.name), shaderInput: input.name)
                }
            }
            if let scene = layer.scene {
                if scene.environmentFile.map(Value.text) == target { viewRow("environment") }
                for object in scene.objects {
                    var keys = DocumentFragment.sceneFiles.filter { object.values[$0] == target }
                    if object.model.map(Value.text) == target, !keys.contains("model") { keys.append("model") }
                    for key in keys { viewRow(key, object: object) }
                }
            }
            if let use = layer.component {
                let published = document.component(use.id)?.inputs ?? []
                let order = Dictionary(published.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
                let named = use.inputs.keys
                    .filter { use.inputs[$0] == target && ports.contains(use, $0) }
                    .sorted { (order[$0] ?? .max, $0) < (order[$1] ?? .max, $1) }
                for port in named {
                    add(.instance(layer.id, layer.name, component: use.id, port: port,
                                  portName: published.first { $0.id == port }?.name), on: layer.id)
                }
            }
        }
        let slots = definition.assetSlots(in: ports)
        for node in definition.graph.nodes {
            func patchRow(_ port: String, index: Int? = nil) {
                let portName = registry.ports(for: node).inputs.first { $0.id == port }?.name
                add(.patch(node.id, kind: node.kind, name: node.name, port: port, portName: portName, index: index),
                    on: node.layerID ?? node.home)
            }
            if let key = slots[node.id], node.inputs[key] == target { patchRow(key) }
            if let port = DocumentFragment.assetPort(of: node), node.inputs[port] == target {
                patchRow(port)
            } else if node.kind == OrigamiSoundKit.kind {
                for (index, sound) in (node.inputs["sounds"]?.arrayValue ?? []).enumerated() where sound == target {
                    patchRow("sounds", index: index)
                }
            } else if node.kind == OrigamiMapPins.kind {
                for (index, pin) in (node.inputs["annotations"]?.arrayValue ?? []).enumerated()
                    where DocumentFragment.pinImage(pin).map(Value.text) == target {
                    patchRow("annotations", index: index)
                }
            }
        }
    }

    static func row(_ reference: Reference) -> [String: Any] {
        var row: [String: Any] = [:]
        if let component = reference.component {
            row["scope"] = "component"
            row["component"] = component.id.uuidString
            row["componentName"] = component.name
        } else {
            row["scope"] = "document"
        }
        if let screen = reference.screen {
            row["screen"] = screen.id.uuidString
            row["screenName"] = screen.name
        }
        switch reference.place {
        case let .view(id, name, property, shaderInput, object):
            row["where"] = "view"
            row["view"] = id.uuidString
            row["viewName"] = name
            row["property"] = property
            row["shaderInput"] = shaderInput
            row["object"] = object?.id
            row["objectName"] = object?.name
        case let .effectImage(id, name, index, key):
            row["where"] = "view"
            row["view"] = id.uuidString
            row["viewName"] = name
            row["property"] = LayerProperty.effects.rawValue
            row["index"] = index
            row["parameter"] = key
        case let .instance(id, name, component, port, portName):
            row["where"] = "instanceInput"
            row["view"] = id.uuidString
            row["viewName"] = name
            row["instanceOf"] = component.uuidString
            row["port"] = port
            row["portName"] = portName
        case let .patch(id, kind, name, port, portName, index):
            row["where"] = "patchInput"
            row["patch"] = id.uuidString
            row["patchKind"] = kind
            row["patchName"] = name
            row["port"] = port
            row["portName"] = portName
            row["index"] = index
        }
        return row
    }
}

extension AgentServer {
    static let assetUsageLimit = 200, assetUsageDefaultLimit = 50
    static let assetUsageOffsetLimit = 1_000_000
    /// A file name on the Mac's disk, in UTF-8 bytes.
    static let assetNameLimit = 255

    /// `asset_usage`: the stored document's references to the package file `asset`, `limit`
    /// from `offset`. Reads asset names only, never their contents or the disk.
    static func assetUsage(store: DocumentStore, input: [String: Any]) throws -> [String: Any] {
        guard let name = input["asset"] as? String, !name.isEmpty, name.utf8.count <= assetNameLimit,
              !name.contains("/"), name != ".", name != ".." else {
            throw AssistantToolbox.Problem("Pass asset: the exact name of one of the document's files (at most \(assetNameLimit) bytes), not a path.")
        }
        let offset = try pageNumber("offset", in: input, default: 0, range: 0...assetUsageOffsetLimit)
        let limit = try pageNumber("limit", in: input, default: assetUsageDefaultLimit, range: 1...assetUsageLimit)

        let references = AssetUsage(of: name, in: store.fullDocument, registry: store.registry).references
        let page = offset < references.count ? references[offset..<min(offset + limit, references.count)] : []
        var result: [String: Any] = [
            "asset": name,
            "exists": store.assets[name] != nil,
            "documentRevision": store.documentRevision,
            "total": references.count,
            "references": page.map(AssetUsage.row),
        ]
        if offset + page.count < references.count { result["next"] = offset + page.count }
        return result
    }
}
