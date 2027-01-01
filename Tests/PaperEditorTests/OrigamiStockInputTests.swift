import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Every published input of the stock libraries: what each definition declares, and where the
/// import takes a cable into it once the document is edited, saved and opened again.
///
/// Point TANGO_ORIGAMI_SYSTEM_PATCHES at Origami's Patches directory. Set
/// TANGO_ORIGAMI_STOCK_INPUT_REPORT to a file path to also write one tab-separated row per
/// input (component, input, type/subtype, route, unused, declared reads, importer routes,
/// Tango cables, destination readers, edited, note):
///
///     TANGO_ORIGAMI_SYSTEM_PATCHES=<Origami>/Apps/Diamond/Patches \
///     TANGO_ORIGAMI_STOCK_INPUT_REPORT=/tmp/stock-inputs.tsv \
///     swift test --filter OrigamiStockInputTests
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
struct OrigamiStockInputTests {
    /// A published input as its definition declares it.
    struct Declared {
        var id: UInt64
        var name: String
        var type: UInt64?
        var subtype: UInt64
        /// The prototypes of the body patches the definition's own cables carry it to.
        var relays: [String]
        /// Body patches that read it past the patches passing it on unchanged. None means the
        /// component publishes an input its body never reads.
        var reads: Int
    }

    /// Value patches that carry a published input on unchanged: the group input, Splitters, and
    /// the wireless Broadcasters and Receivers, which the file joins with ordinary cables.
    static let passThrough: Set<String> = [
        "builtin.group.input", "builtin.splitter", "builtin.wirelessBroadcaster", "builtin.wirelessReceiver",
    ]

    static func declared(in folder: URL) throws -> [Declared] {
        var body = OrigamiGraph(data: try Data(contentsOf: folder.appendingPathComponent("graph")), assets: [:])
        let buffer = body.buffer
        let definition = try #require(try buffer.table(buffer.reference(0), 4))
        let owner = try buffer.scalar(definition, 0, 8)
        try body.collect(definition, depth: 0, isRoot: true)
        var published: [UInt64: [UInt64]] = [:], next: [UInt64: [UInt64]] = [:]
        for (from, output, to, _) in body.connections {
            if from == owner {
                published[output, default: []].append(to)
            } else {
                next[from, default: []].append(to)
            }
        }
        return try buffer.vector(definition, 5).map { port in
            let id = try buffer.scalar(port, 0, 8)
            let info = try buffer.table(port, 3)
            let relays = published[id] ?? []
            var seen = Set<UInt64>(), frontier = relays, reads = 0
            while let patch = frontier.popLast() {
                guard seen.insert(patch).inserted else { continue }
                if patch != owner, let source = body.patches[patch], source.builtin == 4001,
                   source.inputs.count == 1, source.outputs.count == 1, passThrough.contains(source.prototype) {
                    frontier += next[patch] ?? []
                } else {
                    reads += 1
                }
            }
            return Declared(id: id, name: try buffer.string(port, 2) ?? "",
                            type: try info.map { try buffer.scalar($0, 0, 1) },
                            subtype: try info.map { try buffer.scalar($0, 1, 1) } ?? 0,
                            relays: relays.map { body.patches[$0]?.prototype ?? "missing" }, reads: reads)
        }
    }

    /// Where a cable into a published input lands after import.
    enum Route: String, CaseIterable {
        /// The import expanded the component's body; the cable reaches the body patch the input feeds.
        case body
        /// A native adapter reads the kept instance's interface (`routedInputs`).
        case adapter
        /// The instance imports as one native patch, and the input is one of its ports.
        case native
        /// No cable from the driver survives the import.
        case dropped
        /// A cable survives but names no Tango port.
        case unmapped
        /// The Tango port has no cable from the driver, directly or through generated adapters.
        case unconnected
        /// Another cable already ends at the same Tango port.
        case shared
        /// The root Value patch driving the input did not import (a fixture limit, not an input).
        case undriven

        var isGap: Bool { ![.body, .adapter, .native].contains(self) }
    }

    struct Row {
        var component: String
        var input: String
        var type: String
        var route = Route.body
        var unused: Bool
        /// Body patches reading the input in its definition.
        var reads: Int
        /// Cables the import keeps from the driver: the importer's fan-out.
        var routes = 0
        /// Tango cables leaving the driver, generated adapters included.
        var cables = 0
        /// Tango cables leaving the patch the input lands on: the fan-out inside the body.
        var readers = 0
        var edited = false
        var note = ""

        var line: String {
            [component, input, type, route.rawValue, unused ? "unused" : "", "\(reads)", "\(routes)",
             "\(cables)", "\(readers)", edited ? "edited" : "", note].joined(separator: "\t")
        }
    }

    static func edit(_ value: Value, input: Declared) -> Value? {
        switch input.type {
        case 13 where input.subtype == 0:
            return .object(["enabled": .bool(true), "offset": .number(12)])
        case 20:
            return .array([.array([.number(0), .number(7)]), .array([.number(0), .number(13)])])
        case 26:
            return LayerEffect.stored([LayerEffect(filter: "CIGaussianBlur", input: "inputRadius", amount: 3)])
        default: break
        }
        switch value {
        case let .number(number):
            // Both page controls also get an edited zero-based page index of 1.
            if input.name == "Page Count" || input.name == "Count" { return .number(2) }
            if input.name == "Clear Button" { return .number(2) }
            if input.type == 6 { return .number(number == 0 ? 1 : 0) }
            if input.subtype == 6 { return .number(number == 0.5 ? 0.25 : 0.5) }
            return .number(number + 1)
        case let .bool(flag): return .bool(!flag)
        // Text fields can create a loop row per character.
        case let .text(text): return .text(text == "A" ? "B" : "A")
        case let .point(point): return .point(Point2(x: point.x + 1, y: point.y + 1))
        case let .size(size): return .size(Size2(width: size.width + 1, height: size.height + 1))
        case let .color(color): return .color(ColorValue(red: color.red == 0.25 ? 0.75 : 0.25, green: 0.5, blue: 0.125))
        case let .array(items):
            var changed = false
            let edited = items.map { item -> Value in
                guard case let .number(number) = item else { return item }
                changed = true
                return .number(number + 1)
            }
            return changed ? .array(edited) : nil
        case .pulse, .object: return nil
        }
    }

    @Test func everyStockInputIsPublishedThroughOneRelay() throws {
        let folders = try OrigamiFixture.stockFolders()
        try #require(folders.count == 67)
        var count = 0, relays: [String: Int] = [:], reads: [Int: Int] = [:], unused: [String] = []
        for (name, folder) in folders.sorted(by: { $0.key < $1.key }) {
            for input in try Self.declared(in: folder) {
                count += 1
                // The published port is read once; whatever fans out does so inside the body.
                #expect(input.relays.count == 1, "\(name): \(input.name) \(input.relays)")
                for relay in input.relays { relays[relay, default: 0] += 1 }
                reads[input.reads, default: 0] += 1
                if input.reads == 0 { unused.append("\(name): \(input.name)") }
            }
        }
        #expect(count == 718)
        #expect(relays == ["builtin.group.input": 675, "builtin.splitter": 43])
        // How many body patches read each input past its relays: the fan-out Tango must keep.
        #expect(reads == [
            0: 5, 1: 549, 2: 76, 3: 32, 4: 14, 5: 21, 6: 6, 7: 2, 8: 3, 9: 2, 10: 2,
            11: 1, 12: 1, 13: 1, 15: 1, 16: 1, 19: 1,
        ])
        // Each of these reaches only a wireless Broadcaster that no Receiver listens to.
        #expect(unused == [
            "ios.StatusBar: Enable", "material.Checkbox: Color", "material.Dialog: Action 1",
            "material.Dialog: Action 2", "material.TextField: Color",
        ])
    }

    /// Cables a root Value patch into every published input, edits each Value, saves and
    /// reopens. Every input the import routes must still reach its destination and deliver
    /// the edit there. Inputs it cannot route are gaps: listed, and written to the report,
    /// not asserted away.
    @Test func everyRoutedStockInputCarriesAnEditAfterReopening() async throws {
        let folders = try OrigamiFixture.stockFolders()
        try #require(folders.count == 67)
        let registry = PatchRegistry.standard
        var rows: [Row] = []
        for (name, folder) in folders.sorted(by: { $0.key < $1.key }) {
            await Task.yield()
            let declared = try Self.declared(in: folder)
            let (source, imported) = try OrigamiFixture.stock(in: folder, drivingInputs: true)
            let instance = try #require(source.rootPatches.first { $0.value.prototype == name }, "\(name)")
            try #require(instance.value.inputs.map(\.id) == declared.map(\.id), "\(name)")
            let document = try PaperModel.Document.decode(from: imported.encoded())
            #expect(document.graph.connections == imported.graph.connections, "\(name)")
            let graph = document.graph

            // A logic body replaces its instance; a layer body is listed under the instance it fills.
            let expanded = source.patches[instance.key] == nil || source.componentChildren[instance.key] != nil
            func port(_ patch: UInt64, _ id: UInt64) -> PortRef? {
                guard let node = source.nodes[patch], let key = source.ports[patch]?[id] else { return nil }
                return PortRef(node: node.id, port: key)
            }
            func end(_ cable: (UInt64, UInt64, UInt64, UInt64)) -> PortRef? {
                source.gradientCable(cable.0, cable.1, cable.2, cable.3)?.target
                    ?? source.routedInputs[cable.2]?[cable.3] ?? port(cable.2, cable.3)
            }
            let drivers = Set(declared.indices.map { OrigamiFixture.stockDriver($0).patch })
            let body = source.connections.filter { !drivers.contains($0.0) }
            var taken = Set(body.compactMap(end))
            let into = Dictionary(graph.connections.map { ($0.to, $0.from) }, uniquingKeysWith: { first, _ in first })
            var incoming: [NodeID: [PortRef]] = [:]
            for cable in graph.connections { incoming[cable.to.node, default: []].append(cable.from) }
            // Whether what arrives at `target` comes from `start`, directly or through adapters.
            func carries(_ start: PortRef, to target: PortRef) -> Bool {
                guard let first = into[target] else { return false }
                var frontier = [first]
                for _ in 0..<5 where !frontier.isEmpty {
                    if frontier.contains(start) { return true }
                    frontier = frontier.flatMap { incoming[$0.node] ?? [] }
                }
                return false
            }

            var edited = document
            var pulseSource: NodeID?
            var pulses: [PortRef] = []
            var expected: [PortRef: Value] = [:]
            var starts: [(port: PortRef, input: String)] = []
            var direct: [(UInt64, UInt64, UInt64, UInt64)] = []
            for (index, input) in declared.enumerated() {
                let driver = OrigamiFixture.stockDriver(index)
                var row = Row(component: name, input: input.name,
                              type: "\(input.type.map { String($0) } ?? "-")/\(input.subtype)",
                              unused: input.reads == 0, reads: input.reads)
                let warnings = source.warnings.filter { $0.contains("patch \(driver.patch) ") }
                let routes = source.connections.filter { $0.0 == driver.patch && $0.1 == driver.output }
                row.routes = routes.count
                guard let start = source.routedOutputs[driver.patch]?[driver.output] ?? port(driver.patch, driver.output) else {
                    row.route = .undriven
                    row.note = warnings.joined(separator: " | ")
                    rows.append(row)
                    continue
                }
                row.cables = graph.connections.filter { $0.from == start }.count
                if routes.isEmpty { row.route = .dropped }
                var notes: [String] = []
                for route in routes where !row.route.isGap {
                    guard let target = end(route) else {
                        row.route = .unmapped
                        continue
                    }
                    let kind = graph.node(target.node)?.kind ?? "?"
                    notes.append("\(kind).\(target.port)")
                    guard taken.insert(target).inserted else {
                        row.route = .shared
                        continue
                    }
                    guard carries(start, to: target) else {
                        row.route = .unconnected
                        if let other = into[target] { notes.append("fed by \(graph.node(other.node)?.kind ?? "?")") }
                        continue
                    }
                    row.readers += graph.connections.filter { $0.from.node == target.node }.count
                    if into[target] == start {
                        direct.append(route)
                    } else if let via = into[target] {
                        notes.append("via \(graph.node(via.node)?.kind ?? "?")")
                    }
                    if expanded {
                        row.route = .body
                    } else if source.routedInputs[route.2]?[route.3] != nil
                                || source.gradientCable(route.0, route.1, route.2, route.3) != nil {
                        row.route = .adapter
                    } else {
                        row.route = .native
                    }
                }
                row.note = (notes + (row.route.isGap ? warnings : [])).joined(separator: " | ")
                if !row.route.isGap {
                    starts.append((start, input.name))
                    if let slot = edited.graph.nodes.firstIndex(where: { $0.id == start.node }),
                       source.nodes[driver.patch]?.id == start.node {
                        let node = edited.graph.nodes[slot]
                        var value: Value?
                        if node.kind == "clamp" {
                            let a = node.inputs["min"]?.numberValue ?? 0, b = node.inputs["max"]?.numberValue ?? 1
                            let low = min(a, b), high = max(a, b)
                            let current = node.inputs["value"]?.numberValue ?? 0
                            // Number and Categories drive repeated bodies. Use the smallest
                            // legal whole count, not the midpoint of the published range.
                            let candidates: [Double]
                            if input.name == "Number" || input.name == "Categories" {
                                candidates = [low, low + 1]
                            } else if input.name == "Selected Index" {
                                candidates = [1, 0]
                            } else {
                                candidates = [0.5, 1, 0.25, current + 1, current - 1, (low + high) / 2]
                            }
                            let next = try #require(candidates.first { (low...high).contains($0) && $0 != current },
                                                    "\(name): \(input.name) needs a distinct in-range edit")
                            value = .number(next)
                        } else if input.type == 5 && input.subtype == 1 {
                            // A pulse is an event, not a persistent true literal.
                            let trigger = pulseSource ?? edited.graph.add(PatchNode(kind: "startPulse"))
                            pulseSource = trigger
                            edited.graph.connect(from: .init(node: trigger, port: "pulse"),
                                                 to: .init(node: start.node, port: "value"))
                            pulses.append(start)
                            row.edited = true
                        } else if let type = registry.ports(for: node).input("value")?.type,
                                  let current = (node.inputs["value"] ?? Value.defaultValue(for: type)).coerced(to: type) {
                            value = Self.edit(current, input: input)
                        }
                        if let value {
                            edited.graph.nodes[slot].inputs["value"] = value
                            expected[start] = value
                            row.edited = true
                        }
                    }
                }
                rows.append(row)
            }

            let reopened = try PaperModel.Document.decode(from: edited.encoded())
            #expect(reopened.graph.connections == edited.graph.connections, "\(name)")
            let runtime = Runtime(document: reopened)
            for frame in 0..<3 {
                runtime.tick(dt: 1 / 60)
                for start in pulses {
                    let event = [Value.pulse(frame == 0)]
                    #expect(runtime.outputValues(start) == event, "\(name): \(start) frame \(frame)")
                    for cable in reopened.graph.connections where cable.from == start {
                        #expect(runtime.inputValues(cable.to) == event, "\(name): \(cable) frame \(frame)")
                    }
                }
            }
            for (start, input) in starts {
                if let value = expected[start] {
                    #expect(runtime.outputValues(start) == [value], "\(name): \(input) keeps its edit")
                }
                for cable in reopened.graph.connections where cable.from == start {
                    guard let node = reopened.graph.node(cable.to.node),
                          let target = registry.ports(for: node).input(cable.to.port) else {
                        Issue.record("\(name): \(cable) ends at no registered input")
                        continue
                    }
                    let received = runtime.inputValues(cable.to)
                    let sent = runtime.outputValues(start)
                    if node.kind == "view", cable.to.port == LayerProperty.clearButton.rawValue {
                        // A view resolves this indexed choice before ordinary number-to-text coercion.
                        #expect(sent == [.number(2)], "\(name): \(input) sends the edited mode index")
                        #expect(received == [.text("Unless Editing")], "\(name): \(input) receives the mode name")
                    } else {
                        #expect(!received.isEmpty && received.elementsEqual(sent) { $0 == $1.coerced(to: target.type) },
                                "\(name): \(input) → \(node.kind).\(cable.to.port) receives \(sent), got \(received)")
                    }
                }
            }
            // The body's own routes, and each driver route that lands without an adapter.
            var checked = source
            checked.connections = body + direct
            do {
                try OrigamiExampleTests.checkRoutes(checked, in: reopened.graph, name: name)
            } catch is ExpectationFailedError {
                // Recorded already; measure the remaining components before the report is written.
            }
        }

        #expect(rows.count == 718)
        func histogram(_ values: [Int]) -> String {
            Dictionary(values.map { ($0, 1) }, uniquingKeysWith: +).sorted { $0.key < $1.key }
                .map { "\($0.key)×\($0.value)" }.joined(separator: " ")
        }
        let routed = rows.filter { !$0.route.isGap }
        for row in routed {
            #expect(row.edited, "\(row.component): \(row.input) never received a test edit")
        }
        var summary = ["Stock published inputs: \(rows.count)"]
        summary.append(Route.allCases.map { route in "\(route.rawValue) \(rows.filter { $0.route == route }.count)" }
            .joined(separator: ", "))
        summary.append("declared unused \(rows.filter(\.unused).count), edited \(rows.filter(\.edited).count)")
        summary.append("declared reads: \(histogram(rows.map(\.reads)))")
        summary.append("importer routes: \(histogram(rows.map(\.routes)))")
        summary.append("Tango cables from the driver: \(histogram(routed.map(\.cables)))")
        summary.append("readers at the destination: \(histogram(routed.map(\.readers)))")
        print(summary.joined(separator: "\n"))
        for gap in rows where gap.route.isGap { print("gap\t" + gap.line) }
        if let path = ProcessInfo.processInfo.environment["TANGO_ORIGAMI_STOCK_INPUT_REPORT"] {
            let header = "component\tinput\ttype\troute\tunused\treads\troutes\tcables\treaders\tedited\tnote"
            try ([header] + rows.map(\.line)).joined(separator: "\n")
                .write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
        }
    }
}
