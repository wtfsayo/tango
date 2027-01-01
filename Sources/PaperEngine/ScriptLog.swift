import Foundation

/// A line from a prototype’s Log patch or script, including script errors.
public struct ScriptLine: Sendable, Hashable {
    /// The extension whose patch or view said it; nil for a JavaScript patch of the document.
    public let extensionID: String?
    /// The patch or view that said it, as `ExtensionLog.Entry.item` names it; "JavaScript"
    /// for a JavaScript patch.
    public let item: String
    public let message: String
    public let isError: Bool
    /// The running copy, not the script text: multiple patches can run identical source.
    public let node: UUID?
    public let row: Int
    /// Origami’s value type for a Log patch. Its scalar messages use row −1.
    package var valueType: String?

    public init(extensionID: String?, item: String, message: String, isError: Bool, node: UUID? = nil, row: Int = 0) {
        self.extensionID = extensionID
        self.item = item
        self.message = message
        self.isError = isError
        self.node = node
        self.row = row
    }
}

/// Who hears what a prototype's scripts say as they say it, besides `ExtensionLog`. A host
/// that runs the prototype of one document binds a listener around that prototype's frames
/// (`$listener.withValue`), so each line reaches that document and no other; a run for a
/// picture, a replay or a trial binds none, and what its scripts say goes only where it
/// went before. Nothing is kept here.
public enum ScriptLog {
    @TaskLocal public static var listener: (@Sendable (ScriptLine) -> Void)?

    static func note(_ line: ScriptLine) {
        listener?(line)
    }
}
