import Foundation
import Testing
import PaperModel
@testable import PaperEditor

@Suite struct DocumentSearchTests {
    private func call(_ store: DocumentStore, _ arguments: [String: Any], expectingError: Bool = false) throws -> [String: Any] {
        let documents = OpenDocuments()
        documents.open(store, name: "Search")
        let server = AgentServer(documents: documents)
        let params: [String: Any] = ["name": "search_document", "arguments": arguments]
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": params]
        let data = try #require(server.handle(try JSONSerialization.data(withJSONObject: request)))
        let response = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let result = try #require(response["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        let text = try #require(content.first?["text"] as? String)
        #expect(content.count == 1 && content.first?["type"] as? String == "text")
        #expect(result["isError"] as? Bool == expectingError, "\(text)")
        if expectingError { return [:] }
        return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test func duplicateViewsBelongToTheirAuthoredScreensAndDefinitionOnlyOnce() throws {
        let labels = (0..<3).map { _ in Layer(name: "Café Badge", kind: .text) }
        let card = ComponentDefinition(name: "Card", root: Layer(kind: .view, children: [labels[2]]))
        var pages = [Layer]()
        for index in 0..<2 {
            let instance = Layer(name: "Card", kind: .component, component: ComponentUse(id: card.id))
            var page = Layer(name: "Page \(index)", kind: .view, children: [labels[index], instance])
            page.page = true
            pages.append(page)
        }
        var document = PaperModel.Document(screen: Layer(kind: .screen, children: pages))
        document.components = [card]
        let store = DocumentStore(package: DocumentPackage(document: document))
        store.showScope([card.id])
        let original = store.fullDocument
        let revision = store.documentRevision
        let result = try call(store, ["query": "  FE baD\n"])
        let rows = try #require(result["matches"] as? [[String: Any]])
        #expect(rows.compactMap { $0["id"] as? String } == labels.map { $0.id.uuidString })
        let scopes = rows.compactMap { $0["scope"] as? [String: String] }
        #expect(scopes.map { $0["id"] } == [pages[0].id.uuidString, pages[1].id.uuidString, card.id.uuidString])
        #expect(scopes.map { $0["name"] } == ["Page 0", "Page 1", "Card"])
        #expect(scopes.map { $0["type"] } == ["screen", "screen", "component"])
        for (row, label) in zip(rows, labels) {
            let graph = label.id == labels[2].id ? original.components[0].graph : original.graph
            let node = try #require(graph.viewNode(layer: label.id))
            #expect(row["node"] as? String == node.id.uuidString)
            #expect(row["kind"] as? String == "text" && row["name"] as? String == label.name)
        }
        #expect(result["documentRevision"] as? Int == revision)
        #expect(store.scope == card.id && store.documentRevision == revision && store.fullDocument == original)
    }

    @Test func disconnectedPatchesPageAcrossGraphsWithoutSearchingOrReturningContent() throws {
        var page = Layer(name: "Checkout", kind: .view, children: [
            Layer(name: "Title", kind: .text, properties: [.text: .text("private-content")]),
        ])
        page.page = true
        var script = PatchNode(kind: PatchKind.javascript, name: "Probe A", inputs: ["input": .text("private-content")],
                               script: "// private-content")
        script.home = page.id
        let tap = PatchNode(kind: PatchKind.tap, name: "Probe B", layerID: page.children[0].id)
        let last = PatchNode(kind: PatchKind.javascript, name: "Probe C")
        let unused = ComponentDefinition(name: "Unused", root: Layer(kind: .view), graph: Graph(nodes: [last]))
        var document = PaperModel.Document(screen: Layer(kind: .screen, children: [page]), graph: Graph(nodes: [script, tap]))
        document.components = [unused]
        let store = DocumentStore(package: DocumentPackage(document: document))
        let first = try call(store, ["query": "Probe", "limit": 2])
        let rows = try #require(first["matches"] as? [[String: Any]])
        #expect(rows.compactMap { $0["node"] as? String } == [script.id.uuidString, tap.id.uuidString])
        #expect(rows.compactMap { $0["level"] as? String } == [page.id.uuidString, page.id.uuidString])
        #expect(rows.last?["view"] as? String == page.children[0].id.uuidString)
        let next = try #require(first["next"] as? Int)
        let second = try call(store, ["query": "Probe", "limit": 1, "offset": next])
        let tail = try #require(second["matches"] as? [[String: Any]])
        #expect(tail.compactMap { $0["id"] as? String } == [last.id.uuidString])
        #expect(second["next"] == nil)
        let byKind = try call(store, ["query": "JaVaScRiPt"])
        let scripts = try #require(byKind["matches"] as? [[String: Any]])
        #expect(scripts.compactMap { $0["node"] as? String } == [script.id.uuidString, last.id.uuidString])
        let views = try call(store, ["query": "text"])
        let data = try JSONSerialization.data(withJSONObject: [byKind, views])
        #expect(!String(decoding: data, as: UTF8.self).contains("private-content"))
        let hidden = try call(store, ["query": "private-content"])
        #expect((hidden["matches"] as? [Any])?.isEmpty == true)
    }

    @Test func importedOriginsNameTheirDefinitionWithDecimalIDs() throws {
        let definition = UUID()
        let big = UInt64(1) << 53
        let card = Layer(name: "Imported Card", kind: .view)
        var view = PatchNode.view(of: card.id)
        view.origamiOrigin = OrigamiOrigin(path: [UInt64.max, big + 1], definition: definition, localPath: [big + 1])
        var step = PatchNode(kind: "counter", name: "Imported Step")
        step.origamiOrigin = OrigamiOrigin(path: [UInt64.max, big], definition: definition, localPath: [big])
        var top = PatchNode(kind: "counter", name: "Imported Top")
        top.origamiOrigin = OrigamiOrigin(path: [9], definition: nil, localPath: [9])
        let plain = PatchNode(kind: "counter", name: "Imported Plain")
        let document = PaperModel.Document(screen: Layer(kind: .screen, children: [card]),
                                           graph: Graph(nodes: [view, step, top, plain]))
        let store = DocumentStore(package: DocumentPackage(document: document))
        let rows = try #require(try call(store, ["query": "Imported"])["matches"] as? [[String: Any]])
        #expect(rows.compactMap { $0["node"] as? String } == [view, step, top, plain].map(\.id.uuidString))
        #expect(rows.compactMap { $0["type"] as? String } == ["view", "patch", "patch", "patch"])
        let origins = rows.map { $0["origin"] as? [String: Any] }
        #expect(origins[0]?["path"] as? [String] == ["18446744073709551615", "9007199254740993"])
        #expect(origins[0]?["localPath"] as? [String] == ["9007199254740993"])
        #expect(origins[1]?["path"] as? [String] == ["18446744073709551615", "9007199254740992"])
        #expect(origins[1]?["localPath"] as? [String] == ["9007199254740992"])
        #expect(origins[0]?["definition"] as? String == definition.uuidString)
        #expect(origins[1]?["definition"] as? String == definition.uuidString)
        #expect(origins[2]?["path"] as? [String] == ["9"] && origins[2]?["definition"] == nil)
        #expect(origins[3] == nil)
    }

    @Test func rejectsInvalidQueriesAndPageBounds() throws {
        let store = DocumentStore()
        let invalid: [[String: Any]] = [
            [:], ["query": " \n"], ["query": 1], ["query": String(repeating: "a", count: 257)],
            ["query": "x", "offset": -1], ["query": "x", "offset": 0.5], ["query": "x", "offset": 1e100],
            ["query": "x", "limit": true], ["query": "x", "limit": "2"], ["query": "x", "limit": 0],
            ["query": "x", "limit": 101], ["query": "x", "unknown": 0],
            ["query": "x", "document": false], ["query": "x", "variation": 1],
        ]
        for arguments in invalid { _ = try call(store, arguments, expectingError: true) }
    }
}
