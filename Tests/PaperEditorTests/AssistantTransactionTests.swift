import Foundation
import Testing
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct AssistantTransactionTests {
    private func result(_ result: AssistantToolResult) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
    }

    @Test func guardedTransactionsRequireTheWholeComponentPath() throws {
        let inner = ComponentDefinition(name: "Inner", root: Layer(kind: .view))
        let outer = ComponentDefinition(name: "Outer", root: Layer(kind: .view, children: [inner.instance()]))
        var document = PaperModel.Document(screen: Layer(kind: .screen, children: [outer.instance(), inner.instance()]))
        document.components = [outer, inner]
        let store = DocumentStore(package: DocumentPackage(document: document))
        let undo = UndoManager()
        store.undoManager = undo
        let toolbox = AssistantToolbox(store: store)
        let original = store.fullDocument
        let revision = store.documentRevision
        func readGuard() throws -> String {
            let read = try result(toolbox.call("get_document", input: [:]))
            return try #require(read["scopeGuard"] as? String)
        }
        func edit(_ token: Any) throws -> [String: Any] {
            try toolbox.editTransaction(["documentRevision": revision, "scopeGuard": token, "operations": [
                ["op": "restart_prototype"],
                ["op": "add_view", "kind": "view", "name": "Card", "ref": "card"],
            ]])
        }
        let root = try readGuard()
        store.showScope([outer.id])
        let outerGuard = try readGuard()
        store.showScope([outer.id, inner.id])
        let nested = try readGuard()
        store.showScope([inner.id])
        let current = try readGuard()
        let restart = store.restartToken
        for invalid: Any in [root, outerGuard, nested, "", current + " ", NSNull(), true, 0, [current], ["id": current]] {
            #expect(throws: AssistantToolbox.Problem.self) { try edit(invalid) }
        }
        #expect(store.fullDocument == original)
        #expect(store.documentRevision == revision)
        #expect(store.scopePath == [inner.id])
        #expect(store.restartToken == restart)
        #expect(store.agentRefs.layers["card"] == nil)
        #expect(!undo.canUndo)

        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        let answer = try edit(current)
        undo.endUndoGrouping()
        #expect(answer["scopeGuard"] as? String == current)
        #expect(store.document.screen.children.map(\.name) == ["Card"])
        undo.undo()
        #expect(store.fullDocument == original)
    }

    @Test func transactionCommitsOnceAndUndoIsRecorded() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let toolbox = AssistantToolbox(store: store)
        let before = store.fullDocument
        let revision = store.documentRevision
        undo.beginUndoGrouping()
        let answer = try toolbox.editTransaction(["documentRevision": revision, "operations": [
            ["op": "add_view", "kind": "view", "name": "Card", "ref": "card"],
            ["op": "set_properties", "view": "card", "properties": ["opacity": 0.5]],
        ]])
        undo.endUndoGrouping()
        #expect(answer["documentRevision"] as? Int == revision + 1)
        #expect(store.document.screen.children.first?.value(.opacity) == .number(0.5))
        #expect(store.agentRefs.layers["card"] != nil)
        undo.undo()
        #expect(store.fullDocument == before)
        #expect(!undo.canUndo)
        let changes = try toolbox.changesSince(["documentRevision": revision])
        let transitions = try #require(changes["changes"] as? [[String: Any]])
        #expect(transitions.count == 2)
        #expect(transitions.last?["documentRevision"] as? Int == store.documentRevision)
        #expect((transitions.last?["fields"] as? [String: Any])?.isEmpty == false)
    }

    @Test func failedAndStaleTransactionsLeaveEverythingAlone() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        store.undoManager = undo
        let toolbox = AssistantToolbox(store: store)
        let initial = store.fullDocument
        let revision = store.documentRevision
        #expect(throws: AssistantToolbox.Problem.self) {
            try toolbox.editTransaction(["documentRevision": revision, "operations": [
                ["op": "add_view", "kind": "view", "name": "Temporary", "ref": "temp"],
                ["op": "add_patch", "kind": "not-a-patch"],
            ]])
        }
        #expect(store.fullDocument == initial)
        #expect(store.documentRevision == revision)
        #expect(store.agentRefs.layers["temp"] == nil)
        #expect(!undo.canUndo)
        #expect(throws: AssistantToolbox.Problem.self) {
            try toolbox.editTransaction(["documentRevision": revision + 1, "operations": [
                ["op": "add_view", "kind": "view"],
            ]])
        }
        #expect(store.fullDocument == initial)
        #expect(store.documentRevision == revision)
        #expect(!undo.canUndo)
    }

    /// A staged copy has no window: what its steps asked of the Tools column, the graph and
    /// the Viewer happens in the document's once the transaction commits, and never when
    /// it is refused.
    @Test func transactionCarriesWhatItAskedOfTheWindow() throws {
        let store = DocumentStore()
        store.showsTools = false
        store.showsViewer = false
        let toolbox = AssistantToolbox(store: store)
        let restart = store.restartToken, fit = store.fitRequest
        let operations: [[String: Any]] = [
            ["op": "add_design_tool", "name": "Tune"],
            ["op": "add_patch", "kind": "spring", "ref": "spring"],
            ["op": "restart_prototype"],
        ]
        #expect(throws: AssistantToolbox.Problem.self) {
            try toolbox.editTransaction(["documentRevision": store.documentRevision, "operations": operations + [["op": "nope"]]])
        }
        #expect(!store.showsTools && !store.showsViewer && store.tools.isEmpty)
        #expect(store.restartToken == restart && store.fitRequest == fit)

        _ = try toolbox.editTransaction(["documentRevision": store.documentRevision, "operations": operations])
        #expect(store.tools.map(\.name) == ["Tune"])
        #expect(store.showsTools && store.showsViewer)
        #expect(store.fitRequest > fit)
        #expect(store.restartToken == restart + 1)
    }

    /// edit_document keeps its documented partial behavior: a failing step is skipped.
    @Test func editDocumentStillKeepsTheStepsThatWork() throws {
        let store = DocumentStore()
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_view", "kind": "view", "name": "Kept"],
            ["op": "add_patch", "kind": "not-a-patch"],
        ]])
        #expect(!result.isError && result.text.contains("errors"))
        #expect(store.document.screen.children.map(\.name) == ["Kept"])
    }

    /// A transition too large to write names its fields instead, so a reply stays bounded.
    @Test func largeChangesAreNamedNotWritten() throws {
        let store = DocumentStore()
        let revision = store.documentRevision
        store.apply("Big") { $0.screen.children.append(Layer(name: String(repeating: "a", count: 1_100_000), kind: .view)) }
        let answer = try AssistantToolbox(store: store).changesSince(["documentRevision": revision])
        let transition = try #require((answer["changes"] as? [[String: Any]])?.first)
        let fields = try #require(transition["fields"] as? [String: Any])
        #expect((fields["screen"] as? [String: Any])?["omitted"] as? Bool == true)
        #expect((fields["graph"] as? [String: Any])?["after"] != nil)
        #expect(answer["omitted"] is String)
        #expect(try JSONSerialization.data(withJSONObject: answer).count < AssistantToolbox.changesByteLimit + 4096)
    }

    @Test func ordinaryEditsAndUndoAppearInHistory() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let toolbox = AssistantToolbox(store: store)
        let start = store.documentRevision
        #expect(toolbox.describe()["documentRevision"] as? Int == start)
        undo.beginUndoGrouping()
        let edit = toolbox.call("edit_document", input: ["operations": [
            ["op": "add_view", "kind": "view", "name": "Card"],
        ]])
        undo.endUndoGrouping()
        #expect(try result(edit)["documentRevision"] as? Int == store.documentRevision)
        let edited = store.documentRevision
        undo.undo()
        let answer = try toolbox.changesSince(["documentRevision": edited])
        let changes = try #require(answer["changes"] as? [[String: Any]])
        #expect(changes.count == 1)
        #expect((changes[0]["fields"] as? [String: Any])?.isEmpty == false)
        let current = try toolbox.changesSince(["documentRevision": store.documentRevision])
        #expect((current["changes"] as? [[String: Any]])?.isEmpty == true)
    }

    @Test func revisionsAreStrictAndHistoryIsBounded() throws {
        let store = DocumentStore()
        let toolbox = AssistantToolbox(store: store)
        for bad: Any in [true, -1, 1.5, "0", NSNull()] {
            #expect(throws: AssistantToolbox.Problem.self) {
                try toolbox.changesSince(["documentRevision": bad])
            }
        }
        let start = store.documentRevision
        for index in 0..<65 {
            store.apply("Change") { $0.screen.name = "Screen \(index)" }
        }
        #expect(throws: AssistantToolbox.Problem.self) {
            try toolbox.changesSince(["documentRevision": start])
        }
        #expect(throws: AssistantToolbox.Problem.self) {
            try toolbox.changesSince(["documentRevision": store.documentRevision + 1])
        }
        let recent = try toolbox.changesSince(["documentRevision": store.documentRevision - 1])
        #expect((recent["changes"] as? [[String: Any]])?.count == 1)
    }
}
