import Foundation
import CoreFoundation
import PaperModel

extension AssistantToolbox {
    private func requestedRevision(_ input: [String: Any]) throws -> Int {
        guard let value = input["documentRevision"] as? NSNumber,
              CFGetTypeID(value) != CFBooleanGetTypeID(),
              let revision = Int(value.stringValue), revision >= 0 else {
            throw Problem("documentRevision must be a nonnegative integer.")
        }
        return revision
    }

    /// Navigation does not advance the revision. Keep the entire route, even when
    /// two routes lead to the same definition, and distinguish its top level from a view.
    var scopeGuard: String {
        var token = store.fullDocument.screen.id.uuidString
        for component in store.scopePath { token += "/\(component.uuidString)" }
        if let view = store.openView { token += ":\(view.uuidString)" }
        return token
    }

    func transactionScopeError(_ input: [String: Any]) -> Problem? {
        guard let supplied = input["scopeGuard"] else { return nil }
        guard let token = supplied as? String, token == scopeGuard else {
            return Problem("Invalid or stale scopeGuard. Nothing was changed. Read get_document and check the component and open view before retrying.")
        }
        return nil
    }

    /// Applies the ordinary edit vocabulary to an isolated store before publishing it.
    func editTransaction(_ input: [String: Any]) throws -> [String: Any] {
        if let error = transactionScopeError(input) { throw error }
        let revision = try requestedRevision(input)
        guard revision == store.documentRevision else {
            throw Problem("Document revision mismatch: expected \(revision), current \(store.documentRevision). Nothing was changed. Read changes_since with documentRevision \(revision) (or get_document), reconcile, then retry with documentRevision \(store.documentRevision).")
        }
        guard store.canCommitAtomicEdit else {
            throw Problem("Cannot commit an atomic edit while another edit is in progress.")
        }
        guard let operations = input["operations"] as? [[String: Any]],
              !operations.isEmpty, operations.count <= 1024 else {
            throw Problem("operations must contain between 1 and 1024 edit operations.")
        }
        let staged = store.privateCopy()
        staged.showScope(store.scopePath, restoring: false)
        staged.open(store.openView)
        staged.selectedNodes = store.selectedNodes
        staged.previewScreen = store.previewScreen
        staged.agentRefs = store.agentRefs
        let effects = store.prepareEffects(of: staged)
        var toolbox = AssistantToolbox(store: staged, editName: editName)
        toolbox.preparation = preparation
        toolbox.sceneReview = sceneReview
        toolbox.sceneImportFolder = sceneImportFolder
        let result = toolbox.call("edit_document", input: ["operations": operations])
        guard let data = result.text.data(using: .utf8),
              var answer = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Problem(result.text)
        }
        if let errors = answer["errors"] as? [[String: Any]], !errors.isEmpty {
            throw Problem("Transaction rejected: \(Self.json(errors))")
        }
        guard !result.isError else { throw Problem(result.text) }
        store.commitAtomicEdit(from: staged, actionName: editName)
        store.replay(effects, from: staged)
        answer["documentRevision"] = store.documentRevision
        answer["scopeGuard"] = scopeGuard
        return answer
    }

    /// The most `changes_since` writes of before and after values; beyond it a field is named
    /// with `omitted`, and get_document has it.
    static let changesByteLimit = 1_000_000

    /// Returns each retained transition, including undo and redo, in revision order.
    func changesSince(_ input: [String: Any]) throws -> [String: Any] {
        let revision = try requestedRevision(input)
        guard let snapshots = store.documentsSince(revision) else {
            throw Problem("Revision \(revision) is unavailable; read get_document at revision \(store.documentRevision).")
        }
        let encoder = JSONEncoder()
        func fields(_ document: PaperModel.Document) throws -> [String: Any] {
            guard let object = try JSONSerialization.jsonObject(with: encoder.encode(document)) as? [String: Any] else {
                throw Problem("Could not describe the document.")
            }
            return object
        }
        var changes: [[String: Any]] = []
        var bytes = 0
        var omitted = false
        if snapshots.count > 1 {
            var before = try fields(snapshots[0].document)
            for snapshot in snapshots.dropFirst() {
                let after = try fields(snapshot.document)
                var fieldsChanged: [String: Any] = [:]
                for key in Set(before.keys).union(after.keys).sorted() {
                    let old = before[key], new = after[key]
                    if let old = old as? NSObject, let new, old.isEqual(new) { continue }
                    var change: [String: Any] = [:]
                    if let old { change["before"] = old }
                    if let new { change["after"] = new }
                    let size = try JSONSerialization.data(withJSONObject: change).count
                    if bytes + size > Self.changesByteLimit {
                        fieldsChanged[key] = ["omitted": true]
                        omitted = true
                    } else {
                        bytes += size
                        fieldsChanged[key] = change
                    }
                }
                changes.append(["documentRevision": snapshot.revision, "fields": fieldsChanged])
                before = after
            }
        }
        var answer: [String: Any] = ["documentRevision": store.documentRevision, "changes": changes]
        if omitted { answer["omitted"] = "Some fields exceed the 1 MB limit; read them with get_document." }
        return answer
    }
}
