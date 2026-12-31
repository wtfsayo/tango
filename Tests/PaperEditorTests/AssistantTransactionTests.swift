import Foundation
import Testing
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct AssistantTransactionTests {
    private func result(_ result: AssistantToolResult) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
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
