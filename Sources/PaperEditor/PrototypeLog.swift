import Foundation
import PaperEngine
import PaperModel

/// What the running prototype of one document said, oldest first: its scripts' log lines and
/// errors (an extension's patches and views, the document's JavaScript patches) and each
/// time it started over. One per `DocumentStore`, filled only while that store's own Viewer
/// runs a frame (`DocumentStore.runningPrototype`), not when an isolated replay or picture runs.
///
/// Every occurrence has a sequence number one more than the last, so a reader asks for what
/// came after the last it saw. A line said again right after itself is kept once, for all
/// the occurrences in a row. A restart clears what came before it and goes on counting.
///
/// No input events are recorded here. Scripts may include their inputs in a message.
final class PrototypeLog {
    struct Entry {
        enum Kind: String { case log, system }

        /// The sequence numbers of the first and the latest occurrence.
        var first: Int
        var last: Int
        let kind: Kind
        let isError: Bool
        let extensionID: String?
        let item: String
        let valueType: String?
        /// At most `messageLimit` characters; `length` is the whole message's when it was cut.
        let message: String
        let length: Int?
        let node: NodeID?
        let row: Int
        let origin: (component: ComponentID, patch: NodeID)?
        /// The document's revision, and the prototype's frame and time, at the latest occurrence.
        var documentRevision: Int
        var frame: Int
        var time: Double
    }

    /// The most entries kept; the oldest go first.
    static let capacity = 1000
    /// The most characters of a message kept.
    static let messageLimit = 500
    static let restartMessage = "Prototype restarted"

    private(set) var entries: [Entry] = []
    /// The newest occurrence's number, 0 before the first.
    private(set) var lastSequence = 0
    /// The number of the entry that marks the latest restart, 0 before the first. What came
    /// before it was cleared.
    private(set) var restartSequence = 0

    func record(_ line: ScriptLine, origin: (component: ComponentID, patch: NodeID)? = nil,
                documentRevision: Int, frame: Int, time: Double) {
        let full = line.message.count
        let message = full > Self.messageLimit ? String(line.message.prefix(Self.messageLimit)) : line.message
        let length = full > Self.messageLimit ? full : nil
        lastSequence += 1
        if var latest = entries.last, latest.kind == .log, latest.isError == line.isError,
           latest.extensionID == line.extensionID, latest.item == line.item, latest.node == line.node, latest.row == line.row,
           latest.origin?.component == origin?.component, latest.origin?.patch == origin?.patch,
           latest.valueType == line.valueType, latest.message == message, latest.length == length {
            latest.last = lastSequence
            latest.documentRevision = documentRevision
            latest.frame = frame
            latest.time = time
            entries[entries.count - 1] = latest
            return
        }
        append(Entry(
            first: lastSequence, last: lastSequence, kind: .log, isError: line.isError, extensionID: line.extensionID,
            item: line.item, valueType: line.valueType, message: message, length: length, node: line.node, row: line.row, origin: origin,
            documentRevision: documentRevision, frame: frame, time: time
        ))
    }

    /// The prototype started over: what it said before is cleared, and the restart is the
    /// first entry of the new run. The numbers go on, so readers' cursors stay valid.
    func restart(documentRevision: Int) {
        entries.removeAll(keepingCapacity: true)
        lastSequence += 1
        restartSequence = lastSequence
        append(Entry(
            first: lastSequence, last: lastSequence, kind: .system, isError: false, extensionID: nil,
            item: "", valueType: nil, message: Self.restartMessage, length: nil, node: nil, row: 0, origin: nil,
            documentRevision: documentRevision, frame: 0, time: 0
        ))
    }

    private func append(_ entry: Entry) {
        entries.append(entry)
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }

    /// The entries with an occurrence after `sequence`, oldest first.
    func entries(after sequence: Int) -> ArraySlice<Entry> {
        guard let start = entries.firstIndex(where: { $0.last > sequence }) else { return [] }
        return entries[start...]
    }
}

extension DocumentStore {
    /// Runs `body`, frames of `runtime`, with what its scripts say going into this document's
    /// `prototypeLog`, when `runtime` is the one this store shows (`runtime`): a second Viewer
    /// of the same document, a replay or a picture adds nothing. A runtime about to run its
    /// first frame, new or restarted, starts the log over.
    func runningPrototype(_ runtime: Runtime, _ body: () -> Void) {
        guard runtime === self.runtime else { return ScriptLog.$listener.withValue(nil, operation: body) }
        if runtime.frameCount == 0 { prototypeLog.restart(documentRevision: documentRevision) }
        let listener: @Sendable (ScriptLine) -> Void = { [weak self] line in
            MainActor.assumeIsolated { self?.noteScriptLine(line) }
        }
        return ScriptLog.$listener.withValue(listener, operation: body)
    }

    private func noteScriptLine(_ line: ScriptLine) {
        guard let runtime else { return }
        prototypeLog.record(line, origin: line.node.flatMap(runtime.scriptOrigin),
                            documentRevision: documentRevision, frame: runtime.frameCount, time: runtime.time)
    }
}

extension AgentServer {
    /// The most entries one `logs` call returns, and how many it returns when not asked.
    static let logsLimit = 1000, logsDefaultLimit = 200

    /// `logs`: what the document's running prototype said after the cursor `since`, oldest
    /// first, at most `limit` entries. Reads `prototypeLog` and nothing else; changes nothing.
    static func logs(store: DocumentStore, input: [String: Any]) throws -> [String: Any] {
        func whole(_ key: String, default fallback: Int) -> Int? {
            guard let raw = input[key] else { return fallback }
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, number.doubleValue.rounded() == number.doubleValue,
                  abs(number.doubleValue) <= 9_007_199_254_740_992 else { return nil }
            return Int(number.doubleValue)
        }
        guard let since = whole("since", default: 0), let limit = whole("limit", default: logsDefaultLimit),
              since >= 0, (1...logsLimit).contains(limit) else {
            throw AssistantToolbox.Problem("`since` must be 0 or more and `limit` from 1 to \(logsLimit).")
        }
        let log = store.prototypeLog
        // The log starts over with the document's store, so a newer cursor is from before that.
        let reset = since > log.lastSequence
        // A restart cleared everything before its own entry.
        let clearedThrough = max(log.restartSequence - 1, 0)
        let restarted = !reset && since < clearedThrough
        let after = reset ? clearedThrough : max(since, clearedThrough)
        let pending = log.entries(after: after)
        let returned = pending.prefix(limit)

        let document = store.fullDocument
        let rows: [[String: Any]] = returned.map { entry in
            let first = max(entry.first, after + 1)
            var row: [String: Any] = [
                "seq": entry.last, "kind": entry.kind.rawValue, "message": entry.message,
                "documentRevision": entry.documentRevision,
            ]
            if entry.last > first {
                row["count"] = entry.last - first + 1
                row["firstSeq"] = first
            }
            if entry.frame > 0, entry.time.isFinite {
                row["frame"] = entry.frame
                row["t"] = (entry.time * 1000).rounded() / 1000
            }
            if entry.kind == .log {
                row["level"] = entry.isError ? "error" : "info"
                row["name"] = entry.item
                row["valueType"] = entry.valueType
            }
            row["extension"] = entry.extensionID
            row["length"] = entry.length
            if let running = entry.node {
                let patch = entry.origin?.patch ?? running
                let present: Bool
                if let origin = entry.origin {
                    row["component"] = origin.component.uuidString
                    row["running"] = running.uuidString
                    present = document.component(origin.component)?.graph.node(patch) != nil
                } else {
                    present = document.graph.node(patch) != nil
                }
                row["row"] = entry.row
                if present { row["patches"] = [AssistantToolbox.short(patch)] } else { row["gone"] = true }
            }
            return row
        }
        var result: [String: Any] = [
            "attached": store.runtime != nil,
            "documentRevision": store.documentRevision,
            "cursor": returned.last?.last ?? log.lastSequence,
            "entries": rows,
        ]
        if reset { result["reset"] = true }
        if restarted { result["restarted"] = true }
        let firstKept = pending.first.map { max($0.first, after + 1) } ?? log.lastSequence + 1
        if firstKept > after + 1 { result["dropped"] = firstKept - after - 1 }
        if pending.count > returned.count { result["more"] = true }
        return result
    }
}
