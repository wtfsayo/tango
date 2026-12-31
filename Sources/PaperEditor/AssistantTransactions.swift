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

    /// Applies the ordinary edit vocabulary to an isolated store before publishing it.
    func editTransaction(_ input: [String: Any]) throws -> [String: Any] {
        let revision = try requestedRevision(input)
        guard revision == store.documentRevision else {
            throw Problem("Document revision mismatch: expected \(revision), current \(store.documentRevision).")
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
        answer["documentRevision"] = store.documentRevision
        return answer
    }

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
        if snapshots.count > 1 {
            var before = try fields(snapshots[0].document)
            for snapshot in snapshots.dropFirst() {
                let after = try fields(snapshot.document)
                var fieldsChanged: [String: Any] = [:]
                for key in Set(before.keys).union(after.keys) {
                    let old = before[key], new = after[key]
                    if let old = old as? NSObject, let new, old.isEqual(new) { continue }
                    var change: [String: Any] = [:]
                    if let old { change["before"] = old }
                    if let new { change["after"] = new }
                    fieldsChanged[key] = change
                }
                changes.append(["documentRevision": snapshot.revision, "fields": fieldsChanged])
                before = after
            }
        }
        return ["documentRevision": store.documentRevision, "changes": changes]
    }
}
