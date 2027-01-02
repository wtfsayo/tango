import Foundation
import PaperEngine
import PaperModel

extension DocumentStore {
    /// The id a view or patch that get_document names runs under in `runtimeDocument`.
    func runningID(_ id: UUID) -> UUID { runtimeInspectionMap?(id) ?? id }
}

/// A component preview runs under a stand-in instance. Map its full IDs back to those
/// in `get_document` before shortening them: two running IDs can share a prefix.
struct EditorIDs {
    private let editorByRunning: [UUID: UUID]

    init(_ store: DocumentStore) {
        let document = store.document
        let map = store.runtimeInspectionMap ?? { $0 }
        var back: [UUID: UUID] = [:]
        for layer in document.screen.flattened { back[map(layer.id)] = layer.id }
        for node in document.graph.nodes { back[map(node.id)] = node.id }
        editorByRunning = back
    }

    func editor(_ running: UUID) -> UUID? { editorByRunning[running] }

    /// For `ViewerSnapshot.frames` and `runDynamic`: the id a view is reported by.
    func naming(_ running: UUID) -> (id: UUID, runningOnly: Bool) {
        editorByRunning[running].map { ($0, false) } ?? (running, true)
    }

    /// Writes `running` into `row[key]` as get_document's id, or as it is, noted in `runningOnly`.
    func write(_ running: UUID, as key: String, in row: inout [String: Any]) {
        if let id = editorByRunning[running] {
            row[key] = id.uuidString
        } else {
            row[key] = running.uuidString
            row["runningOnly"] = (row["runningOnly"] as? [String] ?? []) + [key]
        }
    }
}

extension AgentServer {
    /// DEMCPSetPausedTool and DEMCPPauseState (Origami, Apache 2.0; see LICENSE-Origami).
    /// A stopped display link alone can just mean an idle frame. Report only explicit holds.
    private static func pauseState(_ viewer: ViewerView?) -> [String: Any] {
        if viewer?.pausedByAgent == true { return ["paused": true, "pausedBy": "agent"] }
        if viewer?.inspectionFrozen == true { return ["paused": true, "pausedBy": "debugger"] }
        return ["paused": false]
    }

    func setPaused(_ arguments: [String: Any]) throws -> [String: Any] {
        let id = arguments["document"] as? String
        guard let id, let store = documents.all.first(where: { $0.entry.id == id })?.store else {
            throw AssistantToolbox.Problem("Unknown document: \(id ?? "(missing)"). Call list_documents for the open documents.")
        }
        guard let paused = arguments["paused"] as? NSNumber, CFGetTypeID(paused) == CFBooleanGetTypeID() else {
            throw AssistantToolbox.Problem("`paused` must be true or false.")
        }
        // Use the same Viewer as live snapshots and port reads, never a detached runtime,
        // a different window's prototype or a hidden panel that the person put away.
        guard let viewer = store.runningViewers.last, viewer.runtime === store.runtime, viewer.hasActiveWindow else {
            throw AssistantToolbox.Problem("Open the Viewer for document \(id) before calling set_paused.")
        }
        guard viewer.debuggerPanel == nil, !viewer.inspectionFrozen else {
            throw AssistantToolbox.Problem("Close the 3D Renderer Debugger before calling set_paused.")
        }
        guard !store.isRecording, !viewer.isRecording, !InteractionReplay.isRecording(store) else {
            throw AssistantToolbox.Problem("Stop recording before calling set_paused.")
        }
        viewer.setAgentPaused(paused.boolValue)
        var result = Self.pauseState(viewer)
        result["document"] = id
        return result
    }

    /// The most extensions, and items of each, `runtime_diagnostics` lists.
    static let diagnosticExtensions = 32, diagnosticItems = 16

    /// `runtime_diagnostics`: what the app already knows about the running prototype, as
    /// identifiers, counts and states. No message text: an extension's log lines and errors
    /// can hold whatever its script was given, and its log is shared by every document
    /// that uses the extension.
    static func runtimeDiagnostics(store: DocumentStore) -> [String: Any] {
        let viewers = store.runningViewers
        var viewer: [String: Any] = [
            "attached": store.runtime != nil,
            "viewers": viewers.count,
            "playing": viewers.count { $0.isPlaying },
            "inspectionFrozen": viewers.contains { $0.inspectionFrozen },
            "recordingInteraction": InteractionReplay.isRecording(store),
            "recordingMovie": store.isRecording,
        ]
        viewer.merge(pauseState(viewers.last)) { _, state in state }
        if let runtime = store.runtime {
            var running: [String: Any] = [
                "frame": runtime.frameCount, "time": AssistantToolbox.coordinate(runtime.time),
                "wantsFrame": runtime.needsAnotherFrame, "editingText": runtime.isEditingText,
                "capabilities": runtime.capabilities.map(\.rawValue).sorted(),
            ]
            if runtime.navigation.hasPages, let page = runtime.navigation.current {
                var screen: [String: Any] = ["id": AssistantToolbox.short(page)]
                screen["name"] = runtime.resolved.find(page)?.name
                running["screen"] = screen
            }
            viewer["runtime"] = running
        }
        var extensions: [[String: Any]] = []
        let used = store.usedExtensionIDs.sorted()
        for id in used.prefix(diagnosticExtensions) {
            let entries = ExtensionLog.shared.entries(for: id)
            var errors = 0, logs = 0
            var failures: Set<String> = []
            for entry in entries {
                if entry.isError {
                    errors += entry.count
                    failures.insert(entry.item)
                } else {
                    logs += entry.count
                }
            }
            let items = failures.sorted()
            var row: [String: Any] = [
                "id": id,
                "errors": errors,
                "logs": logs,
                "failingItems": Array(items.prefix(diagnosticItems)),
            ]
            if items.count > diagnosticItems { row["moreFailingItems"] = items.count - diagnosticItems }
            extensions.append(row)
        }
        var result: [String: Any] = ["viewer": viewer, "extensions": extensions, "extensionCountsAreAppWide": true]
        if used.count > diagnosticExtensions { result["moreExtensions"] = used.count - diagnosticExtensions }
        return result
    }

    static func renderTree(store: DocumentStore, input: [String: Any]) throws -> [String: Any] {
        guard let runtime = store.runtime else {
            throw AssistantToolbox.Problem("Open the Viewer to inspect its current layout.")
        }
        guard let offset = AssistantToolbox.number(input["offset"] ?? 0), offset >= 0,
              offset.rounded() == offset else {
            throw AssistantToolbox.Problem("Use a nonnegative whole number for offset.")
        }
        let root = runtime.resolved
        let ids = EditorIDs(store)
        let viewport = CGRect(x: 0, y: 0, width: root.size.width, height: root.size.height)
        var rows: [[String: Any]] = []
        var index = 0
        var more = false
        func visit(_ view: ResolvedLayer, parent: Int?, transform: CGAffineTransform, opacity: Double, clip: CGRect) {
            if rows.count == 500 { more = true; return }
            let order = index
            index += 1
            let matrix = view.kind == .screen ? transform : view.transformToParent.concatenating(transform)
            let frame = CGRect(origin: .zero, size: view.frame.size).applying(matrix)
            let alpha = opacity * view.opacity
            let visible = clip.intersection(frame)
            if Double(order) >= offset {
                var row: [String: Any] = [
                    "index": order, "instance": view.instance,
                    "name": view.name, "kind": view.kind.rawValue, "clips": view.clips,
                    "frame": ["x": AssistantToolbox.coordinate(frame.minX), "y": AssistantToolbox.coordinate(frame.minY),
                              "width": AssistantToolbox.coordinate(frame.width), "height": AssistantToolbox.coordinate(frame.height)],
                    "opacity": AssistantToolbox.coordinate(alpha), "enabled": view.isEnabled,
                    "visible": alpha > 0 && !visible.isEmpty,
                ]
                row["parent"] = parent
                ids.write(view.id, as: "id", in: &row)
                rows.append(row)
            }
            for child in view.children {
                visit(child, parent: order, transform: matrix, opacity: alpha, clip: view.clips ? visible : clip)
                if more { break }
            }
        }
        visit(root, parent: nil, transform: .identity, opacity: 1, clip: viewport)
        var result: [String: Any] = ["frame": runtime.frameCount, "time": runtime.time, "views": rows]
        if more { result["next"] = index }
        return result
    }
}
