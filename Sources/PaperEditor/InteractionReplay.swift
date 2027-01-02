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
        enum Event {
            case recognition(GestureArena.TraceEvent)
            case observation(Runtime.GestureObservation)
        }
        var events: [Event] = []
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
            let row = try item["row"].map(AssistantToolbox.loopRow)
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

    private static func values(_ watches: [Watch], runtime: Runtime, bytes: inout Int,
                               observe: ((Int, [Value]) throws -> Void)? = nil) throws -> [[String: Any]] {
        try watches.enumerated().map { index, watch in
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
            try observe?(index, rows)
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
    private static func freshRuntime(_ store: DocumentStore, screen: LayerID?) -> Runtime {
        let runtime = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        runtime.inspectionMap = store.runtimeInspectionMap
        if let screen {
            runtime.startPage = screen
            runtime.restart()
        }
        // Match PrototypeHost.start and ViewerSnapshot.host: layout discovers loop copies,
        // then each Gesture registers its hit target before the first scripted touch.
        runtime.tick(dt: 0)
        runtime.tick(dt: ViewerSnapshot.frameLength)
        return runtime
    }

    static func runtimeValues(input: [String: Any], store: DocumentStore) throws -> [String: Any] {
        guard let runtime = store.runtime else { throw AssistantToolbox.Problem("The Viewer is not running.") }
        var bytes = 0
        return ["ports": try values(watches(input, store: store), runtime: runtime, bytes: &bytes)]
    }

    /// The targeting pass and each measured run get independent copies of the same schedule.
    private struct Schedule {
        enum Update {
            case device(ReplayDevice)
            case controller(ReplayController)
        }

        private var updates: [Int: [Update]] = [:]
        private var controllers = ReplayController.Channels()
        private var frame = 0
        private(set) var lastFrame = -1

        init(_ raw: Any?) throws {
            guard let raw else { return }
            guard let list = raw as? [[String: Any]], list.count <= 256, JSONSerialization.isValidJSONObject(list),
                  try JSONSerialization.data(withJSONObject: list).count <= 65_536 else {
                throw AssistantToolbox.Problem("Use at most 256 stimuli and 64 KiB of finite JSON.")
            }
            for (index, item) in list.enumerated() {
                guard let n = item["frame"] as? NSNumber, let number = AssistantToolbox.number(n),
                      let target = Int(exactly: number), (0..<3600).contains(target), item.count == 2 else {
                    throw AssistantToolbox.Problem("Stimulus \(index) needs a whole frame from 0 to 3599 and one device or controller.")
                }
                let update: Update
                if let device = item["device"] as? [String: Any] {
                    update = .device(try ReplayDevice(device))
                } else if let controller = item["controller"] as? [String: Any] {
                    update = .controller(try ReplayController(controller))
                } else {
                    throw AssistantToolbox.Problem("Stimulus \(index) needs one device or controller object.")
                }
                updates[target, default: []].append(update)
                lastFrame = max(lastFrame, target)
            }
        }

        mutating func tick(_ runtime: Runtime, dt: Double) {
            if let events = updates[frame] {
                for event in events {
                    switch event {
                    case let .device(device): device.apply(to: runtime)
                    case let .controller(controller): controllers.set(controller)
                    }
                }
            }
            controllers.apply(to: runtime)
            runtime.tick(dt: dt)
            frame += 1
        }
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
        let toolbox = AssistantToolbox(store: store)
        let screen = try toolbox.startScreen(input)
        if let screen, let other, !other.isScreen(screen) {
            throw fail("The other variation no longer has this screen. Choose a screen in both versions.")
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
        let schedule = try Schedule(input["stimuli"])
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
            let parsed = try toolbox.interactionSteps(steps).steps
            let resolver = freshRuntime(store, screen: screen)
            var playback = ViewerSnapshot.Playback(steps: parsed, limit: 30)
            var targeting = schedule
            var sequence: [Entry] = []
            while let beat = playback.next(in: resolver.resolved) {
                if case let .frame(frame) = beat {
                    for event in frame.events { sequence.append(.event(event)); resolver.send(event) }
                    for _ in 0..<frame.ticks {
                        sequence.append(.frame(ViewerSnapshot.frameLength))
                        targeting.tick(resolver, dt: ViewerSnapshot.frameLength)
                    }
                }
            }
            guard playback.missing.isEmpty else { throw fail("A targeted view or loop row was not visible.") }
            guard !playback.hasUnfinishedSteps else { throw fail("The steps exceed 30 seconds. Shorten the replay.") }
            entries = sequence
        }
        let frameCount = entries.reduce(extra) { count, entry in
            if case .frame = entry { return count + 1 }
            return count
        }
        guard frameCount <= 3600, frameCount * max(watches.count, 1) <= 20_000 else {
            throw fail("The run exceeds the 3600-frame or 20000 port-sample limit.")
        }
        guard schedule.lastFrame < frameCount else {
            throw fail("Stimulus frame \(schedule.lastFrame) falls outside the \(frameCount) sampled frames. Increase frames.")
        }
        let measureMotion = name == "motion_trace" || name == "compare_motion"
        let first = try sample(entries, extra: extra, schedule: schedule, watches: watches, store: store, screen: screen, measureMotion: measureMotion)
        if name == "compare_motion" {
            guard let other else { throw fail("A second prototype is required.") }
            let otherWatches = try self.watches(input, store: other)
            guard watches.elementsEqual(otherWatches, by: { $0.node == $1.node && $0.instance == $1.instance }) else {
                throw fail("The selected ports must identify the same patches in both variations.")
            }
            let second = try sample(entries, extra: extra, schedule: schedule, watches: otherWatches, store: other, screen: screen, measureMotion: true)
            return ["first": first, "second": second]
        }
        return first
    }

    private enum Axis: String, CaseIterable {
        case scalar, x, y, width, height
    }

    /// Keep the port's native units and the replay clock in seconds. A watch contributes
    /// at most one repetition per frame, even if the loop grows during playback.
    private struct Motion {
        var channels: [Axis: [(Double, Double)]] = [:]

        mutating func observe(_ rows: [Value], at time: Double, measureMotion: Bool) throws {
            guard let value = rows.first else { return }
            if rows.count > 1 {
                if measureMotion, rows.contains(where: {
                    switch $0 {
                    case .number, .point, .size: true
                    default: false
                    }
                }) {
                    throw AssistantToolbox.Problem("A watched port has \(rows.count) rows. Set row to the repetition to measure.")
                }
                return
            }
            // Other replay tools already return scalar metrics, but don't need vector traces.
            switch value {
            case let .number(number):
                channels[.scalar, default: []].append((time, number))
            case let .point(point) where measureMotion:
                channels[.x, default: []].append((time, point.x))
                channels[.y, default: []].append((time, point.y))
            case let .size(size) where measureMotion:
                channels[.width, default: []].append((time, size.width))
                channels[.height, default: []].append((time, size.height))
            default: break
            }
        }
    }

    private static func sample(_ entries: [Entry], extra: Int, schedule: Schedule, watches: [Watch],
                               store: DocumentStore, screen: LayerID?, measureMotion: Bool) throws -> [String: Any] {
        var schedule = schedule
        let runtime = freshRuntime(store, screen: screen)
        let trace = Trace()
        runtime.gestureTrace = { event in if trace.events.count < 20_000 { trace.events.append(.recognition(event)) } }
        runtime.gestureObservation = { event in if trace.events.count < 20_000 { trace.events.append(.observation(event)) } }
        var samples: [[String: Any]] = []
        var motion = Array(repeating: Motion(), count: watches.count)
        var elapsed = 0.0
        var bytes = 0
        var traceTimes: [(Int, Double)] = []
        func frame(_ dt: Double) throws {
            guard dt.isFinite, dt >= 0, (elapsed + dt).isFinite else { throw AssistantToolbox.Problem("Recording contains an invalid frame delta.") }
            schedule.tick(runtime, dt: dt)
            elapsed += dt
            traceTimes.append(contentsOf: repeatElement((samples.count, elapsed), count: trace.events.count - traceTimes.count))
            let ports = try values(watches, runtime: runtime, bytes: &bytes) { index, rows in
                try motion[index].observe(rows, at: elapsed, measureMotion: measureMotion)
            }
            samples.append(["time": elapsed, "dt": dt, "ports": ports])
        }
        for entry in entries {
            switch entry {
            case let .event(event): runtime.send(event)
            case let .frame(dt): try frame(dt)
            }
        }
        for _ in 0..<extra { try frame(ViewerSnapshot.frameLength) }
        var metrics: [[String: Any]] = []
        for (watch, measurement) in zip(watches, motion) {
            for axis in Axis.allCases {
                guard let points = measurement.channels[axis] else { continue }
                var metric = watch.identity
                if axis != .scalar { metric["axis"] = axis.rawValue }
                addMetrics(points, to: &metric)
                metrics.append(metric)
            }
        }
        // Named as get_document names them, or listed in `runningOnly` (`EditorIDs`).
        let ids = EditorIDs(store)
        let gestures: [[String: Any]] = trace.events.enumerated().map { index, event in
            var row: [String: Any] = ["frame": traceTimes[index].0, "time": traceTimes[index].1]
            switch event {
            case let .recognition(event):
                row["action"] = String(describing: event.action)
                row["touch"] = event.touchID
                row["instance"] = event.hit.instance
                ids.write(event.owner, as: "owner", in: &row)
                ids.write(event.hit.layer, as: "layer", in: &row)
                if let destination = event.destination { ids.write(destination, as: "destination", in: &row) }
            case let .observation(event):
                row["action"] = event.following ? "following" : "stoppedFollowing"
                row["contact"] = event.contact
                row["row"] = event.row
                ids.write(event.observer, as: "observer", in: &row)
                if let target = event.target {
                    ids.write(target.layer, as: "layer", in: &row)
                    row["instance"] = target.instance
                }
            }
            return row
        }
        return ["samples": samples, "motion": metrics, "gestures": gestures,
                "tree": ViewerSnapshot.frames(in: runtime.resolved, naming: ids.naming)]
    }

    private static func addMetrics(_ points: [(Double, Double)], to metric: inout [String: Any]) {
        guard let first = points.first, let last = points.last else { return }
        var velocity: [Double] = [], acceleration: [Double] = []
        velocity.reserveCapacity(points.count - 1)
        acceleration.reserveCapacity(max(0, points.count - 2))
        for i in 1..<points.count {
            let dt = points[i].0 - points[i - 1].0
            let speed = dt > 0 ? (points[i].1 - points[i - 1].1) / dt : 0
            velocity.append(speed.isFinite ? speed : 0)
            if i > 1 {
                let rate = dt > 0 ? (velocity[i - 1] - velocity[i - 2]) / dt : 0
                acceleration.append(rate.isFinite ? rate : 0)
            }
        }
        let low = min(first.1, last.1), high = max(first.1, last.1)
        let excess = points.reduce(0.0) { max($0, $1.1 - high, low - $1.1) }
        let range = abs(last.1 - first.1)
        let tolerance = max((range.isFinite ? range : Double.greatestFiniteMagnitude) * 0.02, 0.001)
        let lastOutside = points.lastIndex { abs($0.1 - last.1) > tolerance }
        metric["velocity"] = velocity
        metric["acceleration"] = acceleration
        metric["overshoot"] = excess.isFinite ? excess : Double.greatestFiniteMagnitude
        metric["settlingTime"] = lastOutside.map { points[$0 + 1].0 } ?? first.0
    }
}
