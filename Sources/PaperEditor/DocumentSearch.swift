import Foundation
import PaperEngine
import PaperModel

extension AgentServer {
    static func searchDocument(store: DocumentStore, input: [String: Any]) throws -> [String: Any] {
        let text = input["query"] as? String ?? ""
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, text.unicodeScalars.count <= 256 else {
            throw AssistantToolbox.Problem("Use a nonblank query of at most 256 characters.")
        }
        let offset = try pageNumber("offset", in: input, default: 0, range: 0...Int.max)
        let limit = try pageNumber("limit", in: input, default: 50, range: 1...100)
        func matches(_ string: String) -> Bool {
            string.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }

        let document = store.fullDocument
        let registry = store.registry
        var rows: [[String: Any]] = []
        var index = 0

        struct Scope {
            let type: String
            let id: UUID
            let name: String
        }
        struct ViewInfo {
            let name: String
            let kind: String
            let parent: LayerID
            let container: Bool
            let scope: Scope
        }

        // A page and its descendants share a screen. Graph levels are finer: a bound
        // patch shows beside its view, but a free patch shows *inside* its home.
        func search(_ graph: Graph, root: Layer, scope: Scope) -> Bool {
            var views: [LayerID: ViewInfo] = [:]
            func visit(_ view: Layer, parent: LayerID, scope: Scope) {
                let owner = view.isPage ? Scope(type: "screen", id: view.id, name: view.name) : scope
                views[view.id] = ViewInfo(name: view.name, kind: view.custom?.kind ?? view.type.rawValue,
                                          parent: parent, container: view.kind.canHaveChildren, scope: owner)
                for child in view.children { visit(child, parent: view.id, scope: owner) }
            }
            visit(root, parent: root.id, scope: scope)

            // One graph node per view, including the root. Never follow an instance
            // into its definition or infer reachability from the cables.
            for node in graph.nodes {
                let bound = node.layerID.flatMap { views[$0] }
                let view = node.kind == PatchKind.view ? bound : nil
                let kind = view?.kind ?? node.kind
                let name = view?.name ?? node.name ?? registry.defaultTitle(for: node)
                let page = view?.scope.type == "screen" && node.layerID == view?.scope.id
                guard matches(name) || matches(kind) || (page && matches("screen")) else { continue }
                if index < offset { index += 1; continue }
                if rows.count == limit { return true }
                let home = node.home.flatMap { views[$0]?.container == true ? $0 : nil } ?? root.id
                let level = bound?.parent ?? home
                let owner = bound?.scope ?? views[level]?.scope ?? scope
                var row: [String: Any] = [
                    "type": view == nil ? "patch" : "view", "id": node.id.uuidString,
                    "node": node.id.uuidString, "name": name, "kind": kind, "level": level.uuidString,
                    "scope": ["type": owner.type, "id": owner.id.uuidString, "name": owner.name],
                ]
                if let target = node.layerID { row[view == nil ? "view" : "id"] = target.uuidString }
                if view != nil, let definition = node.componentID { row["definition"] = definition.uuidString }
                // Where an imported Origami patch, or a view through its patch, came from. Its
                // ids can pass 2^53, so they are decimal strings, never JSON numbers.
                if let origin = node.origamiOrigin {
                    var described: [String: Any] = [
                        "path": origin.path.map { String($0) }, "localPath": origin.localPath.map { String($0) },
                    ]
                    if let definition = origin.definition { described["definition"] = definition.uuidString }
                    row["origin"] = described
                }
                rows.append(row)
                index += 1
            }
            return false
        }

        let root = document.screen
        let scope = Scope(type: root.children.contains(where: \.isPage) ? "device" : "screen", id: root.id, name: root.name)
        var more = search(document.graph, root: root, scope: scope)
        for component in document.components {
            if more { break }
            more = search(component.graph, root: component.root,
                          scope: Scope(type: "component", id: component.id, name: component.name))
        }
        var result: [String: Any] = ["documentRevision": store.documentRevision, "matches": rows]
        if more { result["next"] = index }
        return result
    }
}
