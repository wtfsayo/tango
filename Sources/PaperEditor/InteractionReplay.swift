import Foundation
import PaperEngine
import PaperModel

/// Spec 7.2 and 7.9: inspect the same input sequence on fresh prototype runtimes.
enum InteractionReplay {
    private enum Entry {
        case event(InputEvent)
        case frame(Double)
    }

    private final class Recording {
        weak var runtime: Runtime?
        var entries: [Entry] = []
        var truncated = false
        init(_ runtime: Runtime) { self.runtime = runtime }
        func append(_ entry: Entry) {
            guard entries.count < 20_000 else { truncated = true; return }
            entries.append(entry)
        }
    }

    /// One selected port, resolved once before any frame runs.
    private struct Watch {
        /// The patch as get_document names it, or inside `instance` as its component does.
        let node: UUID
        /// The instance views the patch runs inside, outermost first: empty for a bare watch,
        /// which reads the patch at the current editing level.
        let instance: [UUID]
        let input: Bool
        let row: Int?
        /// The port as it runs (`Runtime.inspect(running:)`), so no frame maps ids again.
        let running: PortRef
        /// The fields every report of this watch starts with.
        let identity: [String: Any]
    }

    /// Matches a full UUID or a unique prefix of at least 8 characters, in any case, against
    /// `ids`: the index of the one it names. `place` says where the ids were looked for.
    private static func match(_ value: Any?, among ids: [UUID], what: String, place: String) throws -> Int {
        guard let text = value as? String, (8...36).contains(text.count),
              text.allSatisfy({ $0 == "-" || $0.isHexDigit }) else {
            throw AssistantToolbox.Problem("Each \(what) needs a UUID or a unique prefix of at least 8 characters.")
        }
        let prefix = text.lowercased()
        var found: Int?
        for (index, id) in ids.enumerated() where id.uuidString.lowercased().hasPrefix(prefix) {
            guard found == nil else { throw AssistantToolbox.Problem("The \(what) prefix \(text) matches more than one \(place).") }
            found = index
        }
        guard let found else { throw AssistantToolbox.Problem("No \(what) \(place) has the ID \(text).") }
        return found
    }

    private nonisolated final class Trace: @unchecked Sendable {
        var events: [GestureArena.TraceEvent] = []
    }

    private static var active: [ObjectIdentifier: Recording] = [:]
    private static var saved: [String: [Entry]] = [:]
    private static var savedOrder: [String] = []

    private static func watches(_ input: [String: Any], store: DocumentStore) throws -> [Watch] {
        guard input["ports"] == nil || input["ports"] is [[String: Any]] else {
            throw AssistantToolbox.Problem("Ports must be an array of objects.")
        }
        let raw = input["ports"] as? [[String: Any]] ?? []
        guard raw.count <= 64 else { throw AssistantToolbox.Problem("At most 64 ports can be watched.") }
        // The patches get_document names: inside a component being edited, its own, which
        // run in the instance standing in for it (`runningID`). With `instance`, a patch of
        // the component those views are instances of, nested as deep as they say, read where
        // that very repetition of it runs without entering the component.
        let document = store.document
        return try raw.map { item in
            guard let port = item["port"] as? String, !port.isEmpty else {
                throw AssistantToolbox.Problem("Each port needs a node UUID or unique prefix and port id.")
            }
            var graph = document.graph
            var path: [UUID] = []
            var running: UUID?
            if let steps = item["instance"] {
                guard let steps = steps as? [Any], (1...8).contains(steps.count) else {
                    throw AssistantToolbox.Problem("Instance must list 1 to 8 component instance view IDs, outermost first.")
                }
                var root = document.screen
                var place = "at this editing level"
                for step in steps {
                    let layers = root.flattened
                    let layer = layers[try match(step, among: layers.map(\.id), what: "view", place: place)]
                    guard layer.kind == .component, let use = layer.component,
                          let definition = document.component(use.id) else {
                        throw AssistantToolbox.Problem("View \(layer.id.uuidString) is not a component instance.")
                    }
                    place = "inside instance \(layer.id.uuidString)"
                    // As `ComponentExpansion` names what an instance copies: its root
                    // becomes the instance view, everything else is derived from it.
                    if let outer = running {
                        running = layer.id == root.id ? outer : ComponentExpansion.derive(outer, layer.id)
                    } else {
                        running = store.runningID(layer.id)
                    }
                    path.append(layer.id)
                    root = definition.root
                    graph = definition.graph
                }
            }
            let node = graph.nodes[try match(item["node"], among: graph.nodes.map(\.id), what: "patch",
                                             place: path.last.map { "inside instance \($0.uuidString)" } ?? "at this editing level")]
            let direction = item["direction"] as? String ?? "output"
            guard direction == "input" || direction == "output" else {
                throw AssistantToolbox.Problem("Direction must be input or output.")
            }
            var row: Int?
            if let value = item["row"] {
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      number.doubleValue >= 0, number.doubleValue <= 1_000_000,
                      number.doubleValue.rounded() == number.doubleValue else {
                    throw AssistantToolbox.Problem("Row must be a whole number from 0 to 1000000.")
                }
                row = number.intValue
            }
            let available = store.registry.ports(for: node)
            let ports = direction == "input" ? available.inputs : available.outputs
            guard ports.contains(where: { $0.id == port }) else {
                throw AssistantToolbox.Problem("The patch has no \(direction) port named \(port).")
            }
            var identity: [String: Any] = ["node": node.id.uuidString, "port": port, "direction": direction]
            if !path.isEmpty { identity["instance"] = path.map(\.uuidString) }
            identity["row"] = row
            let runs = running.map { ComponentExpansion.derive($0, node.id) } ?? store.runningID(node.id)
            return Watch(node: node.id, instance: path, input: direction == "input", row: row,
                         running: PortRef(node: runs, port: port), identity: identity)
        }
    }

    private static let encoder = JSONEncoder()

    private static func values(_ watches: [Watch], runtime: Runtime, bytes: inout Int) throws -> [[String: Any]] {
        try watches.map { watch in
            let rows: [Value]
            if let found = runtime.inspect(running: watch.running, input: watch.input, row: watch.row) {
                if let row = watch.row {
                    guard row < found.rows else {
                        throw AssistantToolbox.Problem("Row \(row) is outside the \(found.rows) rows of the watched port.")
                    }
                } else {
                    guard found.rows <= 64 else { throw AssistantToolbox.Problem("A watched port has more than 64 rows; pick one with row.") }
                }
                rows = found.values
            } else if watch.instance.isEmpty {
                guard watch.row == nil else { throw AssistantToolbox.Problem("Row \(watch.row ?? 0) is outside the 0 rows of the watched port.") }
                rows = []
            } else {
                throw AssistantToolbox.Problem("The watched patch does not run inside that instance: it is nested past the Viewer's limits or not running yet.")
            }
            let encoded: [Any] = try rows.map { value in
                if case let .pulse(firing) = value {
                    bytes += 32
                    guard bytes <= 1_000_000 else { throw AssistantToolbox.Problem("The value report exceeds 1 MB.") }
                    return ["type": "pulse", "value": firing]
                }
                let data = try encoder.encode(value)
                bytes += data.count
                guard data.count <= 8192, bytes <= 1_000_000 else { throw AssistantToolbox.Problem("A value exceeds 8192 bytes or the report exceeds 1 MB.") }
                return try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
            }
            var report = watch.identity
            report["values"] = encoded
            return report
        }
    }

    /// Whether `record_interaction` is capturing this store's Viewer input now.
    static func isRecording(_ store: DocumentStore) -> Bool {
        active[ObjectIdentifier(store)]?.runtime != nil
    }

    /// A fresh run of the prototype the Viewer runs, reading the ids get_document gives.
    private static func freshRuntime(_ store: DocumentStore) -> Runtime {
        let runtime = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        runtime.inspectionMap = store.runtimeInspectionMap
        return runtime
    }

    static func runtimeValues(input: [String: Any], store: DocumentStore) throws -> [String: Any] {
        guard let runtime = store.runtime else { throw AssistantToolbox.Problem("The Viewer is not running.") }
        var bytes = 0
        return ["ports": try values(watches(input, store: store), runtime: runtime, bytes: &bytes)]
    }

    static func run(_ name: String, input: [String: Any], store: DocumentStore, other: DocumentStore?) throws -> [String: Any] {
        func fail(_ message: String) -> AssistantToolbox.Problem { AssistantToolbox.Problem(message) }
        if name == "record_interaction" {
            let key = ObjectIdentifier(store)
            switch input["action"] as? String {
            case "start":
                active = active.filter { $0.value.runtime != nil }
                guard active[key] == nil else { throw fail("A recording is already active.") }
                guard let runtime = store.runtime else { throw fail("The Viewer is not running.") }
                let recording = Recording(runtime)
                active[key] = recording
                runtime.interactionRecording = { [weak recording] event, dt in
                    if let event { recording?.append(.event(event)) }
                    if let dt { recording?.append(.frame(dt)) }
                }
                return ["action": "start"]
            case "stop":
                guard let recording = active.removeValue(forKey: key) else { throw fail("No recording is active.") }
                recording.runtime?.interactionRecording = nil
                let id = UUID().uuidString
                saved[id] = recording.entries
                savedOrder.append(id)
                if savedOrder.count > 16 { saved.removeValue(forKey: savedOrder.removeFirst()) }
                return ["action": "stop", "recording": id, "entries": recording.entries.count, "truncated": recording.truncated]
            default: throw fail("Action must be start or stop.")
            }
        }
        guard ["replay_interaction", "watch_values", "motion_trace", "gesture_trace", "compare_motion"].contains(name) else {
            throw fail("Unknown interaction diagnostic.")
        }
        let watches = try watches(input, store: store)
        let extra: Int
        if let n = input["frames"] as? NSNumber {
            let number = n.doubleValue
            guard CFGetTypeID(n) != CFBooleanGetTypeID(), number.isFinite, number >= 0, number <= 3600,
                  number.rounded() == number else { throw fail("Frames must be an integer from 0 to 3600.") }
            extra = Int(number)
        } else if input["frames"] == nil { extra = 0 }
        else { throw fail("Frames must be an integer from 0 to 3600.") }
        let entries: [Entry]
        if let id = input["recording"] as? String {
            guard input["steps"] == nil, let found = saved[id] else { throw fail("Recording not found or steps also supplied.") }
            entries = found
        } else {
            guard input["recording"] == nil, input["steps"] == nil || input["steps"] is [[String: Any]] else {
                throw fail("Recording must be an id and steps must be an array.")
            }
            let steps = input["steps"] as? [[String: Any]] ?? []
            guard steps.count <= 256, JSONSerialization.isValidJSONObject(steps),
                  let data = try? JSONSerialization.data(withJSONObject: steps), data.count <= 65_536 else {
                throw fail("Steps must contain finite JSON and fit within 256 steps and 64 KiB.")
            }
            // Already aimed at the ids the views run under.
            let parsed = try AssistantToolbox(store: store).interactionSteps(steps).steps
            let resolver = freshRuntime(store)
            resolver.tick(dt: ViewerSnapshot.frameLength)
            var playback = ViewerSnapshot.Playback(steps: parsed, limit: 30)
            var sequence: [Entry] = []
            while let beat = playback.next(in: resolver.resolved) {
                if case let .frame(frame) = beat {
                    for event in frame.events { sequence.append(.event(event)); resolver.send(event) }
                    for _ in 0..<frame.ticks { sequence.append(.frame(ViewerSnapshot.frameLength)); resolver.tick(dt: ViewerSnapshot.frameLength) }
                }
            }
            guard playback.missing.isEmpty else { throw fail("A targeted view was not visible.") }
            entries = sequence
        }
        let frameCount = entries.reduce(extra) { count, entry in
            if case .frame = entry { return count + 1 }
            return count
        }
        guard frameCount <= 3600, frameCount * max(watches.count, 1) <= 20_000 else {
            throw fail("The run exceeds the 3600-frame or 20000 port-sample limit.")
        }
        let first = try sample(entries, extra: extra, watches: watches, store: store)
        if name == "compare_motion" {
            guard let other else { throw fail("A second prototype is required.") }
            let otherWatches = try self.watches(input, store: other)
            guard watches.elementsEqual(otherWatches, by: { $0.node == $1.node && $0.instance == $1.instance }) else {
                throw fail("The selected ports must identify the same patches in both variations.")
            }
            let second = try sample(entries, extra: extra, watches: otherWatches, store: other)
            return ["first": first, "second": second]
        }
        return first
    }

    private static func sample(_ entries: [Entry], extra: Int, watches: [Watch], store: DocumentStore) throws -> [String: Any] {
        let runtime = freshRuntime(store)
        runtime.tick(dt: ViewerSnapshot.frameLength)
        let trace = Trace()
        runtime.gestureTrace = { event in if trace.events.count < 20_000 { trace.events.append(event) } }
        var samples: [[String: Any]] = []
        var elapsed = 0.0
        var bytes = 0
        var traceTimes: [(Int, Double)] = []
        func frame(_ dt: Double) throws {
            guard dt.isFinite, dt >= 0, (elapsed + dt).isFinite else { throw AssistantToolbox.Problem("Recording contains an invalid frame delta.") }
            let previousTraceCount = trace.events.count
            runtime.tick(dt: dt)
            elapsed += dt
            traceTimes.append(contentsOf: repeatElement((samples.count, elapsed), count: trace.events.count - previousTraceCount))
            samples.append(["time": elapsed, "dt": dt, "ports": try values(watches, runtime: runtime, bytes: &bytes)])
        }
        for entry in entries {
            switch entry {
            case let .event(event): runtime.send(event)
            case let .frame(dt): try frame(dt)
            }
        }
        for _ in 0..<extra { try frame(ViewerSnapshot.frameLength) }
        var metrics: [[String: Any]] = []
        for (index, watch) in watches.enumerated() {
            var points: [(Double, Double)] = []
            for sample in samples {
                guard let ports = sample["ports"] as? [[String: Any]],
                      let values = ports[index]["values"] as? [Any], let value = values.first as? [String: Any],
                      value["type"] as? String == "number", let number = value["value"] as? Double, number.isFinite,
                      let time = sample["time"] as? Double else { continue }
                points.append((time, number))
            }
            var velocity: [Double] = [], acceleration: [Double] = []
            if points.count > 1 {
                for i in 1..<points.count {
                    let dt = points[i].0 - points[i-1].0
                    let speed = dt > 0 ? (points[i].1 - points[i-1].1) / dt : 0
                    velocity.append(speed.isFinite ? speed : 0)
                }
                if velocity.count > 1 {
                    for i in 1..<velocity.count {
                        let dt = points[i+1].0 - points[i].0
                        let rate = dt > 0 ? (velocity[i] - velocity[i-1]) / dt : 0
                        acceleration.append(rate.isFinite ? rate : 0)
                    }
                }
            }
            guard let firstPoint = points.first, let lastPoint = points.last else { continue }
            let final = lastPoint.1
            let initial = firstPoint.1
            let low = min(initial, final), high = max(initial, final)
            let excess = points.map { max(0, max($0.1 - high, low - $0.1)) }.max() ?? 0
            let overshoot = excess.isFinite ? excess : Double.greatestFiniteMagnitude
            let range = abs(final - initial)
            let tolerance = max((range.isFinite ? range : Double.greatestFiniteMagnitude) * 0.02, 0.001)
            let lastOutside = points.lastIndex { abs($0.1 - final) > tolerance }
            let settling: Double
            if let lastOutside, lastOutside + 1 < points.count {
                settling = points[lastOutside + 1].0
            } else {
                settling = firstPoint.0
            }
            var metric = watch.identity
            metric["velocity"] = velocity
            metric["acceleration"] = acceleration
            metric["overshoot"] = overshoot
            metric["settlingTime"] = settling
            metrics.append(metric)
        }
        // Named as get_document names them, or listed in `runningOnly` (`EditorIDs`).
        let ids = EditorIDs(store)
        let gestures: [[String: Any]] = trace.events.enumerated().map { index, event in
            var row: [String: Any] = ["action": String(describing: event.action), "touch": event.touchID, "instance": event.hit.instance, "frame": traceTimes[index].0, "time": traceTimes[index].1]
            ids.write(event.owner, as: "owner", in: &row)
            ids.write(event.hit.layer, as: "layer", in: &row)
            if let destination = event.destination { ids.write(destination, as: "destination", in: &row) }
            return row
        }
        return ["samples": samples, "motion": metrics, "gestures": gestures,
                "tree": ViewerSnapshot.frames(in: runtime.resolved, naming: ids.naming)]
    }
}
