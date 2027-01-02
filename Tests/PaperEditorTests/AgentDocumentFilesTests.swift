import Foundation
import Testing
import PaperModel
@testable import PaperEditor

@MainActor @Suite struct AgentDocumentFilesTests {
    private final class Windows {
        let server = AgentServer(documents: OpenDocuments())
        var opened: [DocumentStore] = []
        var source: URL?
        var destination: URL?
        var choices = 0

        init() {
            server.filePanels = AgentFilePanels(open: { [unowned self] in
                choices += 1
                return source
            }, save: { [unowned self] _ in
                choices += 1
                return destination
            }, duplicate: { [unowned self] staged, name in
                #expect(staged != source)
                #expect(name == "Untitled")
                let store = DocumentStore(package: try DocumentPackage(contentsOf: staged))
                opened.append(store)
                return store
            })
        }

        func call(_ name: String, _ args: Any = [String: Any](), live: Bool = true) async throws -> (failed: Bool, text: String) {
            let params: [String: Any] = ["name": name, "arguments": args]
            let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": params])
            let response = live ? await server.handleLive(body) : server.handle(body)
            let data = try #require(response)
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let result = try #require(object["result"] as? [String: Any])
            let content = try #require(result["content"] as? [[String: Any]])
            let text = try #require(content.first?["text"] as? String)
            #expect(!text.contains("private-source") && !text.contains("private-destination"))
            return (try #require(result["isError"] as? Bool), text)
        }
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @Test func opensIndependentCopiesAndSavesOnlyTheRequestedWindow() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let windows = Windows()
        let original = DocumentPackage(document: .blank(), assets: ["clip.bin": Data([3, 2, 1])])
        let source = root.appendingPathComponent("private-source.tango")
        let shared = root.appendingPathComponent("private-source.tangoz")
        let copy = root.appendingPathComponent("private-destination.tango")
        try original.write(to: source)
        try original.writeArchive(to: shared)
        for url in [source, shared] {
            windows.source = url
            let response = try await windows.call("open_document")
            try #require(!response.failed, "\(response.text)")
            let store = try #require(windows.opened.last)
            #expect(store.fullDocument == original.document)
            #expect(store.package.assets == original.assets)
            let id = try #require(windows.server.documents.front?.entry.id)
            #expect(response.text.contains("\"id\":\"\(id)\""))
        }
        let first = windows.opened[0]
        let edit = try await windows.call("edit_document", ["document": "doc1", "operations": [["op": "add_view", "kind": "view", "name": "New Box"]]])
        try #require(!edit.failed)
        #expect(first.fullDocument != original.document)
        #expect(windows.opened[1].fullDocument == original.document)
        windows.server.documents.bringToFront(windows.opened[1])
        let revision = first.documentRevision
        let snapshot = first.fullDocument
        windows.destination = copy
        let save = try await windows.call("save_copy", ["document": "doc1", "documentRevision": revision])
        try #require(!save.failed, "\(save.text)")
        #expect(first.documentRevision == revision && first.fullDocument == snapshot)
        #expect(windows.server.documents.front?.entry.id == "doc2")
        #expect(try DocumentPackage(contentsOf: source).document == original.document)
        #expect(try DocumentPackage(archiveContentsOf: shared).document == original.document)
        windows.source = copy
        let reopen = try await windows.call("open_document", live: false)
        try #require(!reopen.failed)
        #expect(windows.opened.last?.fullDocument == snapshot)
        #expect(windows.opened.last?.package.assets == original.assets)
    }

    @Test func importsOrigamiAndDoesNotDiscloseReadErrors() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let windows = Windows()
        let source = root.appendingPathComponent("private-source.origami")
        let bytes = OrigamiFixture.colors()
        try bytes.write(to: source)
        windows.source = source
        let response = try await windows.call("open_document")
        try #require(!response.failed)
        #expect(windows.opened.first?.fullDocument.screen.children.contains(where: { $0.kind == .text }) == true)
        #expect(try Data(contentsOf: source) == bytes)
        for ext in ["tangoz", "origami", "diamond", "tango", "json"] {
            let bad = root.appendingPathComponent("private-source-bad.\(ext)")
            try Data([0]).write(to: bad)
            windows.source = bad
            let refused = try await windows.call("open_document")
            #expect(refused.failed && !refused.text.contains(root.lastPathComponent))
        }
        #expect(windows.opened.count == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
    func opensTheSelectedComponentWithItsOwnResources() async throws {
        let folder = try #require(try OrigamiFixture.stockFolders()["origami.SoundKit"])
        let windows = Windows()
        windows.source = folder
        let response = try await windows.call("open_document")
        try #require(!response.failed, "\(response.text)")
        #expect(!response.text.contains(folder.path))
        let store = try #require(windows.opened.first)
        let kit = try #require(store.fullDocument.graph.nodes.first { $0.kind == "origamiSoundKit" })
        let sound = try #require(kit.inputs["sounds"]?.arrayValue.first?.textValue)
        let resources = folder.appendingPathComponent("resources")
        #expect(try Data(contentsOf: resources.appendingPathComponent(sound)) == store.package.assets[sound])
    }

    @Test func refusesUnrequestedFilesAndStaleOrImplicitTargetsBeforePicking() async throws {
        let windows = Windows()
        let store = DocumentStore()
        windows.server.documents.open(store, name: "Checkout")
        let revision = store.documentRevision
        let invalid: [[String: Any]] = [
            [:], ["document": "doc1"], ["documentRevision": revision],
            ["document": "Checkout", "documentRevision": revision], ["document": "", "documentRevision": revision],
            ["document": "doc1", "documentRevision": revision + 1], ["document": "doc1", "documentRevision": false],
            ["document": "doc1", "documentRevision": revision, "path": "/private-destination.tango"],
            ["document": "doc1", "documentRevision": revision, "variation": "v1"],
        ]
        for args in invalid {
            let refused = try await windows.call("save_copy", args)
            #expect(refused.failed)
        }
        let invalidOpen: [Any] = [["path": "/private-source.tango"], ["url": "file:///private-source.tango"], ["document": "doc1"], ["private-source"]]
        for args in invalidOpen {
            let refused = try await windows.call("open_document", args)
            #expect(refused.failed)
        }
        #expect(windows.choices == 0)
        let cancelled = try await windows.call("open_document")
        let cancelledSave = try await windows.call("save_copy", ["document": "doc1", "documentRevision": revision])
        #expect(cancelled.failed && cancelledSave.failed && windows.choices == 2)
        #expect(windows.opened.isEmpty)
    }

    @Test func neverReplacesAnEntryOrSavesAfterAChangeDuringConsent() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let windows = Windows()
        let store = DocumentStore()
        windows.server.documents.open(store, name: "Checkout")
        let args: [String: Any] = ["document": "doc1", "documentRevision": store.documentRevision]
        let destination = root.appendingPathComponent("private-destination.tango")
        windows.destination = destination
        let other = DocumentPackage(assets: ["keep.bin": Data([32])])
        try other.write(to: destination)
        let collision = try await windows.call("save_copy", args)
        #expect(collision.failed)
        #expect(try DocumentPackage(contentsOf: destination).assets == other.assets)
        let empty = root.appendingPathComponent("empty.tango")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        windows.destination = empty
        let emptyCollision = try await windows.call("save_copy", args)
        #expect(emptyCollision.failed)
        #expect(try FileManager.default.contentsOfDirectory(atPath: empty.path).isEmpty)
        let fresh = root.appendingPathComponent("fresh.tango")
        windows.server.filePanels.save = { _ in
            _ = AssistantToolbox(store: store, editName: AgentServer.editName).call("edit_document", input: [
                "operations": [["op": "add_view", "kind": "view", "name": "Changed"]],
            ])
            return fresh
        }
        let stale = try await windows.call("save_copy", args)
        #expect(stale.failed && stale.text.contains("revision mismatch"))
        #expect(!FileManager.default.fileExists(atPath: fresh.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["empty.tango", "private-destination.tango"])
    }
}
