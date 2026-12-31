import Foundation
import PaperEngine
import PaperModel

extension AgentServer {
    static func renderTree(store: DocumentStore, input: [String: Any]) throws -> [String: Any] {
        guard let runtime = store.runtime else {
            throw AssistantToolbox.Problem("Open the Viewer to inspect its current layout.")
        }
        guard let offset = AssistantToolbox.number(input["offset"] ?? 0), offset >= 0,
              offset.rounded() == offset else {
            throw AssistantToolbox.Problem("Use a nonnegative whole number for offset.")
        }
        let root = runtime.resolved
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
                    "index": order, "id": view.id.uuidString, "instance": view.instance,
                    "name": view.name, "kind": view.kind.rawValue, "clips": view.clips,
                    "frame": ["x": AssistantToolbox.coordinate(frame.minX), "y": AssistantToolbox.coordinate(frame.minY),
                              "width": AssistantToolbox.coordinate(frame.width), "height": AssistantToolbox.coordinate(frame.height)],
                    "opacity": AssistantToolbox.coordinate(alpha), "enabled": view.isEnabled,
                    "visible": alpha > 0 && !visible.isEmpty,
                ]
                row["parent"] = parent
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
