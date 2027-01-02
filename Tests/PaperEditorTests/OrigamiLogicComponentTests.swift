import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Local components without a layer of their own, as Origami embeds them: PatchF.kind 5 with
/// builtin 0, whose definition's root has no sublayers. A synthetic file, laid out like the
/// ones Origami writes (Navigation_Grid's Unpack D-Pad, Navigation_Sticky Header's My Photos):
///
/// - "Square" squares its Amount (one published input cabled to both operands of a Multiply),
///   echoes it (a published input cabled straight to a published output) and publishes an
///   Idle output nothing inside drives.
/// - Two instances share Square: A reads the wired Source (3), B its own literal (5).
/// - "Nest" relays its input through a group input into a nested Square, adds 1 and publishes
///   the sum through a group output. Its instance N also reads Source.
/// - "Lossy" cables into a builtin Tango has no patch for; "Unpack D-Pad" has a native patch.
@MainActor
@Suite struct OrigamiLogicComponentTests {
    private typealias PortEntry = (id: UInt64, name: String, type: UInt64, value: Double?)

    private struct Builder {
        var data = Data([0, 0, 0, 0, 79, 82, 71, 77])

        mutating func number(_ offset: Int, _ value: UInt64, _ size: Int) {
            for index in 0..<size { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
        }
        mutating func table(_ fields: Int, _ present: [Int]) -> Int {
            let vtable = data.count
            data.append(Data(count: 4 + fields * 2))
            let object = data.count
            data.append(Data(count: 8 + fields * 8))
            number(vtable, UInt64(4 + fields * 2), 2)
            number(vtable + 2, UInt64(8 + fields * 8), 2)
            number(object, UInt64(object - vtable), 4)
            for index in present { number(vtable + 4 + index * 2, UInt64(8 + index * 8), 2) }
            return object
        }
        func slot(_ object: Int, _ index: Int) -> Int { object + 8 + index * 8 }
        mutating func link(_ location: Int, _ target: Int) { number(location, UInt64(target - location), 4) }
        mutating func vector(_ count: Int) -> Int {
            let start = data.count
            data.append(Data(count: 4 + count * 4))
            number(start, UInt64(count), 4)
            return start
        }
        mutating func string(_ text: String) -> Int {
            let start = data.count, bytes = Array(text.utf8)
            data.append(Data(count: 4))
            number(start, UInt64(bytes.count), 4)
            data.append(contentsOf: bytes)
            data.append(0)
            return start
        }
        mutating func place(_ child: Int, in list: Int, at index: Int) { link(list + 4 + index * 4, child) }

        /// The OrigamiFile root, at file version 130. `definitions` fills documentComponents.
        mutating func file(definitions: Bool = true) -> Int {
            let file = table(15, definitions ? [1, 4, 11] : [1, 4])
            number(0, UInt64(file), 4)
            number(slot(file, 1), 130, 4)
            return file
        }

        /// An empty list writes the enum subtype without editor data.
        var enumLabels: [UInt64: [String]] = [:]

        /// PortF entries with tag 0, so instances match definition ports by position. `modes`
        /// gives each port its own PortLoopBehavior, in place of `loop` for all of them.
        mutating func ports(_ entries: [PortEntry], in patch: Int, field: Int, loop: UInt64 = 0, modes: [UInt64]? = nil,
                            maximum: Double? = nil) {
            let list = vector(entries.count)
            link(slot(patch, field), list)
            for (index, entry) in entries.enumerated() {
                let labels = enumLabels[entry.id]
                var fields = entry.value == nil ? [0, 2, 3, 6] : [0, 2, 3, 4, 6]
                if labels?.isEmpty == false { fields.append(5) }
                let port = table(7, fields)
                number(slot(port, 6), modes?[index] ?? loop, 1)
                place(port, in: list, at: index)
                number(slot(port, 0), entry.id, 8)
                let label = string(entry.name)
                link(slot(port, 2), label)
                let info = table(4, maximum == nil ? [0, 1] : [0, 1, 3])
                link(slot(port, 3), info)
                number(slot(info, 0), entry.type, 1)
                if let labels {
                    number(slot(info, 1), 2, 1)
                    if !labels.isEmpty {
                        let entries = editorArray("enumOptions", count: labels.count, at: slot(port, 5))
                        for (index, label) in labels.enumerated() {
                            let item = table(6, [0, 5])
                            place(item, in: entries, at: index)
                            number(slot(item, 0), 6, 1)
                            let text = string(label)
                            link(slot(item, 5), text)
                        }
                    }
                }
                if let maximum {
                    let limit = table(2, [0, 1])
                    link(slot(info, 3), limit)
                    number(slot(limit, 1), maximum.bitPattern, 8)
                }
                if let value = entry.value {
                    let literal = table(2, [0, 1])
                    link(slot(port, 4), literal)
                    number(slot(literal, 1), value.bitPattern, 8)
                }
            }
        }

        var librarySource = "library"
        var legacyPrototype: String?

        mutating func libraryReference(_ patch: Int, version: String) {
            let reference = table(4, legacyPrototype == nil ? [0, 1, 2] : [0, 1, 2, 3])
            link(slot(patch, 13), reference)
            if let legacyPrototype {
                let legacy = string(legacyPrototype)
                link(slot(reference, 3), legacy)
            }
            for (index, id) in ["main", librarySource, version].enumerated() {
                let wrapper = table(1, [0])
                link(slot(reference, index), wrapper)
                let text = string(id)
                link(slot(wrapper, 0), text)
            }
        }

        /// A LayerHierarchyF entry and the entries under it, back to front.
        struct LayerEntry {
            var id: UInt64
            var children: [LayerEntry] = []
        }

        mutating func hierarchy(_ parent: Int, _ entries: [(UInt64, UInt64?)]) {
            tree(parent, entries.map { LayerEntry(id: $0.0, children: $0.1.map { [LayerEntry(id: $0)] } ?? []) })
        }

        mutating func tree(_ parent: Int, _ entries: [LayerEntry]) {
            let list = vector(entries.count)
            link(slot(parent, 1), list)
            for (index, entry) in entries.enumerated() {
                let node = table(3, entry.children.isEmpty ? [0] : [0, 1])
                place(node, in: list, at: index)
                number(slot(node, 0), entry.id, 8)
                if !entry.children.isEmpty { tree(node, entry.children) }
            }
        }

        mutating func editorArray(_ name: String, count: Int, at location: Int) -> Int {
            let editor = table(2, [0, 1])
            number(slot(editor, 0), 1, 1)
            link(location, editor)
            let entries = vector(1)
            link(slot(editor, 1), entries)
            let entry = table(2, [0, 1])
            place(entry, in: entries, at: 0)
            let key = string(name)
            link(slot(entry, 0), key)
            let value = table(3, [0, 2])
            number(slot(value, 0), 2, 1)
            link(slot(entry, 1), value)
            let array = table(1, [0])
            link(slot(value, 2), array)
            let items = vector(count)
            link(slot(array, 0), items)
            return items
        }

        /// The editor data's "position", in grid units.
        mutating func position(_ point: Point2, of patch: Int) {
            let pair = editorArray("position", count: 2, at: slot(patch, 8))
            for (index, coordinate) in [point.x, point.y].enumerated() {
                let item = table(4, [3])
                place(item, in: pair, at: index)
                number(slot(item, 3), coordinate.bitPattern, 8)
            }
        }

        /// A PatchF without subpatches; PatchKind 5 is a component instance, 4 a builtin.
        mutating func patch(
            _ id: UInt64, builtin: UInt64, prototype: String, name: String,
            inputs: [PortEntry] = [], outputs: [PortEntry] = [], instance: Bool = false, at point: Point2? = nil,
            version: String? = nil, maximum: Double? = nil
        ) -> Int {
            var fields = [0, 1, 2, 4, 5, 6, 11]
            if point != nil { fields.append(8) }
            if version != nil { fields.append(13) }
            let patch = table(14, fields)
            if let version { libraryReference(patch, version: version) }
            number(slot(patch, 0), id, 8)
            number(slot(patch, 1), builtin, 2)
            number(slot(patch, 11), instance ? 5 : 4, 2)
            let label = string(prototype)
            link(slot(patch, 2), label)
            let title = string(name)
            link(slot(patch, 4), title)
            ports(inputs, in: patch, field: 5, maximum: maximum)
            ports(outputs, in: patch, field: 6)
            if let point { position(point, of: patch) }
            return patch
        }

        /// A PatchF with subpatches and cables: a file's root or a component definition.
        mutating func container(
            _ id: UInt64, prototype: String, kind: UInt64, inputs: [PortEntry] = [], outputs: [PortEntry] = [],
            count: Int, cables: [(UInt64, UInt64, UInt64, UInt64)], layers: [(UInt64, UInt64?)] = [],
            tree entries: [LayerEntry]? = nil, version: String? = nil, loop: UInt64 = 0, modes: [UInt64]? = nil
        ) -> (patch: Int, subpatches: Int) {
            let patch = table(14, [0, 2, 3, 5, 6, 9, 10, 11] + (version == nil ? [] : [13]))
            if let version { libraryReference(patch, version: version) }
            number(slot(patch, 0), id, 8)
            number(slot(patch, 11), kind, 2)
            let label = string(prototype)
            link(slot(patch, 2), label)
            let top = table(3, [1])
            link(slot(patch, 3), top)
            if let entries { tree(top, entries) } else { hierarchy(top, layers) }
            ports(inputs, in: patch, field: 5, loop: loop, modes: modes)
            ports(outputs, in: patch, field: 6)
            let subpatches = vector(count)
            link(slot(patch, 9), subpatches)
            let list = vector(cables.count)
            link(slot(patch, 10), list)
            for (index, cable) in cables.enumerated() {
                let entry = table(4, [0, 1, 2, 3])
                place(entry, in: list, at: index)
                number(slot(entry, 0), cable.0, 8)
                number(slot(entry, 1), cable.1, 8)
                number(slot(entry, 2), cable.2, 8)
                number(slot(entry, 3), cable.3, 8)
            }
            return (patch, subpatches)
        }

        /// Every definition the document embeds: OrigamiFile.documentComponents.
        mutating func definitions(_ build: [(String, (inout Builder) -> Int)], in file: Int) {
            let components = table(1, [0])
            link(slot(file, 11), components)
            let entries = vector(build.count)
            link(slot(components, 0), entries)
            for (index, (key, make)) in build.enumerated() {
                let entry = table(2, [0, 1])
                place(entry, in: entries, at: index)
                let name = string(key)
                link(slot(entry, 0), name)
                let values = table(3, [0])
                link(slot(entry, 1), values)
                let root = make(&self)
                link(slot(values, 0), root)
            }
        }
    }

    static let square = "com.facebook.local.7"
    static let nest = "com.facebook.local.8"
    static let lossy = "com.facebook.local.9"
    static let dPad = "com.facebook.local.10"
    private static let squarePorts: (inputs: [PortEntry], outputs: [PortEntry]) = (
        [(0, "Amount", 0, nil)], [(0, "Result", 0, nil), (0, "Echo", 0, nil), (0, "Idle", 0, 7)]
    )

    private static func instancePorts(_ inputs: [UInt64], _ outputs: [UInt64], literal: Double? = nil) -> (inputs: [PortEntry], outputs: [PortEntry]) {
        (zip(inputs, squarePorts.inputs).map { ($0, $1.name, $1.type, literal) },
         zip(outputs, squarePorts.outputs).map { ($0, $1.name, $1.type, $1.value) })
    }

    static func data() -> Data {
        var b = Builder()
        let file = b.file()
        let root = b.container(0, prototype: "", kind: 1, count: 12, cables: [
            (10, 12, 20, 21), (10, 12, 60, 61),
            (20, 22, 40, 41), (30, 32, 40, 42), (20, 22, 50, 51),
            (20, 23, 90, 91), (30, 33, 95, 96), (20, 24, 70, 71), (60, 62, 80, 81),
            (10, 12, 100, 101),
        ])
        b.link(b.slot(file, 4), root.patch)
        func value(_ id: UInt64, _ name: String, _ literal: Double? = nil) -> Int {
            b.patch(id, builtin: 4001, prototype: "builtin.value", name: name,
                    inputs: [(id + 1, "", 0, literal)], outputs: [(id + 2, "", 0, nil)])
        }
        let patches: [Int] = [
            value(10, "Source", 3),
            {
                let ports = Self.instancePorts([21], [22, 23, 24])
                return b.patch(20, builtin: 0, prototype: Self.square, name: "Square A", inputs: ports.inputs, outputs: ports.outputs,
                               instance: true, at: Point2(x: 2, y: 3))
            }(),
            {
                let ports = Self.instancePorts([31], [32, 33, 34], literal: 5)
                return b.patch(30, builtin: 0, prototype: Self.square, name: "Square B", inputs: ports.inputs, outputs: ports.outputs,
                               instance: true, at: Point2(x: 2, y: 30))
            }(),
            b.patch(40, builtin: 1000, prototype: "builtin.add", name: "Sum",
                    inputs: [(41, "", 0, nil), (42, "", 0, nil)], outputs: [(43, "", 0, nil)]),
            value(50, "Also A"), value(90, "Echo A"), value(95, "Echo B"), value(70, "Idle A"), value(80, "Nested"),
            b.patch(60, builtin: 0, prototype: Self.nest, name: "Nest", inputs: [(61, "In", 0, nil)], outputs: [(62, "Out", 0, nil)],
                    instance: true),
            b.patch(100, builtin: 0, prototype: Self.lossy, name: "Lossy", inputs: [(101, "In", 0, nil)], outputs: [(102, "Out", 0, nil)],
                    instance: true),
            b.patch(120, builtin: 0, prototype: "com.facebook.local.11", name: "Orphan", outputs: [(121, "Out", 0, nil)], instance: true),
        ]
        for (index, patch) in patches.enumerated() { b.place(patch, in: root.subpatches, at: index) }
        b.definitions([
            (Self.square, { b in
                let ports = Self.squarePorts
                let definition = b.container(
                    1000, prototype: Self.square, kind: 2,
                    inputs: ports.inputs.map { (1001, $0.name, $0.type, 1) },
                    outputs: zip([UInt64(1002), 1003, 1004], ports.outputs).map { ($0, $1.name, $1.type, $1.value) },
                    count: 2,
                    cables: [(1000, 1001, 1020, 1021), (1000, 1001, 1020, 1022), (1020, 1023, 1030, 1031),
                             (1030, 1032, 1000, 1002), (1000, 1001, 1000, 1003)])
                let multiply = b.patch(1020, builtin: 1002, prototype: "builtin.multiply", name: "Product",
                                       inputs: [(1021, "", 0, nil), (1022, "", 0, nil)], outputs: [(1023, "", 0, nil)],
                                       at: Point2(x: 100, y: 50))
                b.place(multiply, in: definition.subpatches, at: 0)
                let output = b.patch(1030, builtin: 4001, prototype: "builtin.group.output", name: "Result",
                                     inputs: [(1031, "", 0, nil)], outputs: [(1032, "", 0, nil)], at: Point2(x: 110, y: 52))
                b.place(output, in: definition.subpatches, at: 1)
                return definition.patch
            }),
            (Self.nest, { b in
                let definition = b.container(
                    2000, prototype: Self.nest, kind: 2, inputs: [(2001, "In", 0, nil)], outputs: [(2002, "Out", 0, nil)], count: 4,
                    cables: [(2000, 2001, 2010, 2011), (2010, 2012, 2020, 2021), (2020, 2022, 2030, 2031),
                             (2030, 2033, 2040, 2041), (2040, 2042, 2000, 2002)])
                let input = b.patch(2010, builtin: 4001, prototype: "builtin.group.input", name: "In",
                                    inputs: [(2011, "", 0, nil)], outputs: [(2012, "", 0, nil)])
                b.place(input, in: definition.subpatches, at: 0)
                let ports = Self.instancePorts([2021], [2022, 2023, 2024])
                let nested = b.patch(2020, builtin: 0, prototype: Self.square, name: "Inner Square",
                                     inputs: ports.inputs, outputs: ports.outputs, instance: true)
                b.place(nested, in: definition.subpatches, at: 1)
                let add = b.patch(2030, builtin: 1000, prototype: "builtin.add", name: "Plus One",
                                  inputs: [(2031, "", 0, nil), (2032, "", 0, 1)], outputs: [(2033, "", 0, nil)])
                b.place(add, in: definition.subpatches, at: 2)
                let output = b.patch(2040, builtin: 4001, prototype: "builtin.group.output", name: "Out",
                                     inputs: [(2041, "", 0, nil)], outputs: [(2042, "", 0, nil)])
                b.place(output, in: definition.subpatches, at: 3)
                return definition.patch
            }),
            (Self.lossy, { b in
                let definition = b.container(
                    3000, prototype: Self.lossy, kind: 2, inputs: [(3001, "In", 0, nil)], outputs: [(3002, "Out", 0, nil)], count: 1,
                    cables: [(3000, 3001, 3010, 3011), (3010, 3012, 3000, 3002)])
                let unknown = b.patch(3010, builtin: 9999, prototype: "builtin.unknown", name: "Unknown",
                                      inputs: [(3011, "", 0, nil)], outputs: [(3012, "", 0, nil)])
                b.place(unknown, in: definition.subpatches, at: 0)
                return definition.patch
            }),
        ], in: file)
        return b.data
    }

    private func load(_ data: Data = Self.data()) throws -> (
        document: PaperModel.Document, warnings: [String], graph: OrigamiGraph, trace: OrigamiGraph.SourceTrace
    ) {
        var traced: OrigamiGraph?
        let result = try OrigamiImport.load(data, sourceProfile: .displayP3, preview: nil) { traced = $0 }
        let graph = try #require(traced)
        let trace = try #require(graph.trace)
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        return (document, result.warnings, graph, trace)
    }

    private func value(_ id: UInt64, in graph: OrigamiGraph, _ runtime: Runtime) -> Value? {
        graph.nodes[id].flatMap { runtime.outputValue(PortRef(node: $0.id, port: "value")) }
    }

    @Test func publishedEnumChoicesStayOnTheirEditableInputsAfterReopening() throws {
        var b = Builder()
        b.enumLabels = [
            11: [], 101: ["Muted", "Loud"], 15: ["Output only"], 17: ["Idle only"],
            12: ["Left", "Right"], 111: [],
            13: ["Slow", "Fast"], 103: ["Definition only"],
            14: ["Outer"], 141: ["Near", "Far"],
        ]
        let file = b.file()
        let root = b.container(0, prototype: "", kind: 1, count: 2, cables: [(10, 17, 20, 21)])
        b.link(b.slot(file, 4), root.patch)
        b.place(b.patch(10, builtin: 0, prototype: "test.Modes", name: "Modes",
                        inputs: [(11, "Volume", 6, 0), (12, "Side", 6, 0), (13, "Speed", 6, 1), (14, "Depth", 6, 0)],
                        outputs: [(15, "Echo", 6, nil), (16, "Observed", 6, nil), (17, "Idle", 6, 1)], instance: true, maximum: 1),
                in: root.subpatches, at: 0)
        b.place(b.patch(20, builtin: 4001, prototype: "builtin.value", name: "Sink",
                        inputs: [(21, "", 6, nil)], outputs: [(22, "", 6, nil)]), in: root.subpatches, at: 1)
        b.definitions([("test.Modes", { b in
            let body = b.container(100, prototype: "test.Modes", kind: 2,
                                   inputs: [(101, "Volume", 6, nil), (102, "Side", 6, nil), (103, "Speed", 6, nil), (104, "Depth", 6, nil)],
                                   outputs: [(105, "Echo", 6, nil), (106, "Observed", 6, nil), (107, "Idle", 6, nil)],
                                   count: 4, cables: [(100, 101, 100, 105), (100, 102, 110, 111), (110, 112, 120, 121),
                                                      (120, 122, 100, 106), (100, 103, 130, 131), (100, 104, 140, 141)],
                                   modes: [1, 1, 2, 1])
            for (index, name) in ["Side", "Observed", "Speed reader", "Depth"].enumerated() {
                let id = UInt64(110 + index * 10)
                let prototype = index == 0 || index == 3 ? "builtin.group.input" : "builtin.value"
                b.place(b.patch(id, builtin: 4001, prototype: prototype, name: name,
                                inputs: [(id + 1, "", 6, nil)], outputs: [(id + 2, "", 6, nil)]),
                        in: body.subpatches, at: index)
            }
            return body.patch
        })], in: file)
        let (document, _, graph, _) = try load(b.data)
        let echo = try #require(graph.routedOutputs[10]?[15])
        let observed = try #require(graph.routedOutputs[10]?[16])
        let idle = try #require(graph.routedOutputs[10]?[17])
        let store = DocumentStore(package: .init(document: document))
        func choices(_ node: PatchNode) -> [String]? {
            store.registry.ports(for: node).input("value")?.options
        }
        func control(_ name: String) throws -> PatchNode {
            try #require(document.graph.nodes.first { $0.kind == PatchKind.componentInput && $0.name == name })
        }
        let relay = try #require(document.graph.node(echo.node))
        let side = try control("Side"), speed = try control("Speed")
        #expect(choices(relay) == ["Muted", "Loud"])
        #expect(choices(side) == ["Left", "Right"])
        #expect(choices(speed) == ["Slow", "Fast"])
        #expect(speed.inputs["loops"] == .text(PatchKind.repeatComponent))
        #expect(try choices(control("Depth")) == ["Near", "Far"])
        let ordinary = try #require(document.graph.node(observed.node))
        let constant = try #require(document.graph.node(idle.node))
        let reader = try #require(document.graph.nodes.first { $0.name == "Speed reader" })
        #expect(choices(ordinary) == [])
        #expect(choices(constant) == [])
        #expect(choices(reader) == [])
        for control in [relay, side, speed] {
            #expect(store.registry.ports(for: control).input("value")?.limits == PortLimits(minimum: nil, maximum: 1))
        }
        for consumer in [ordinary, constant, reader] {
            #expect(store.registry.ports(for: consumer).input("value")?.limits == nil)
        }

        store.setLiteral(.number(1), node: relay.id, port: "value")
        store.setLiteral(.number(1), node: side.id, port: "value")
        let edited = try PaperModel.Document.decode(from: store.document.encoded())
        let editedRelay = try #require(edited.graph.node(relay.id))
        #expect(choices(editedRelay) == ["Muted", "Loud"])
        let runtime = Runtime(document: edited)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(echo) == .number(1))
        #expect(runtime.outputValue(observed) == .number(1))
    }

    @Test func firstEnabledRootReplacesTheInstanceAfterReopening() throws {
        var b = Builder()
        let file = b.file()
        let root = b.container(0, prototype: "", kind: 1, count: 2, cables: [], layers: [(10, nil), (20, nil)])
        b.link(b.slot(file, 4), root.patch)
        for (index, id) in [UInt64(10), 20].enumerated() {
            let card = b.patch(id, builtin: 7000, prototype: "test.Choice", name: "Choice \(index)",
                               inputs: [(id + 1, "First", 0, Double(index))], instance: true)
            b.place(card, in: root.subpatches, at: index)
        }
        b.definitions([("test.Choice", { b in
            let body = b.container(100, prototype: "test.Choice", kind: 2, inputs: [(101, "First", 0, nil)],
                                   count: 3, cables: [(100, 101, 110, 111), (110, 112, 120, 121)],
                                   layers: [(120, nil), (130, nil)])
            let input = b.patch(110, builtin: 4001, prototype: "builtin.group.input", name: "First",
                                inputs: [(111, "", 0, nil)], outputs: [(112, "", 0, nil)])
            b.place(input, in: body.subpatches, at: 0)
            let first = b.patch(120, builtin: 7000, prototype: "builtin.layer.layer", name: "First",
                                inputs: [(121, "Enable", 5, nil), (122, "Opacity", 0, 0.25)])
            b.place(first, in: body.subpatches, at: 1)
            let second = b.patch(130, builtin: 7000, prototype: "builtin.layer.layer", name: "Second",
                                 inputs: [(131, "Opacity", 0, 0.75)])
            b.place(second, in: body.subpatches, at: 2)
            return body.patch
        })], in: file)
        let (document, warnings, _, _) = try load(b.data)
        #expect(!warnings.contains { $0.contains("connection") || $0.contains("root layer") })
        let cards = document.screen.children
        try #require(cards.count == 2)
        #expect(cards.map { $0.children.map(\.name) } == [["First", "Second"], ["First", "Second"]])
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.resolved.children.map(\.id) == cards.map(\.id))
        #expect(runtime.resolved.children.map(\.opacity) == [0.75, 0.25])
        let a = cards[0]
        let first = a.children[0].id, second = a.children[1].id
        let tree = ResolvedLayer(a, loops: [first: [.visible: [.bool(true)]], second: [.visible: [.bool(true)]]])
        #expect(tree.id == a.id && tree.opacity == 0.25 && tree.children.isEmpty)
        let repeated = ResolvedLayer(document.screen, loops: [first: [.visible: [.bool(false), .bool(true)]]],
                                     repeats: [a.id: 2])
        #expect(repeated.children.filter { $0.id == a.id }.map(\.opacity) == [0.75, 0.25])
        let hidden = ResolvedLayer(document.screen, overrides: [first: [.visible: .bool(false)], second: [.visible: .bool(false)]])
        #expect(hidden.find(a.id) == nil)
        #expect(hidden.find(cards[1].id)?.opacity == 0.25)
    }

    @Test func migratedReferencesUseOnlyAnUnambiguousPublishedReplacement() throws {
        var b = Builder()
        let file = b.file()
        let root = b.container(0, prototype: "", kind: 1, count: 3, cables: [])
        b.link(b.slot(file, 4), root.patch)
        for (index, name) in ["Migrated", "Other Library", "Ambiguous"].enumerated() {
            b.librarySource = index == 1 ? "other" : "face8004-3cc2-4762-9549-d3b670be8968"
            b.legacyPrototype = index == 2 ? "duplicate" : "stock"
            let id = UInt64(10 * (index + 1))
            let copy = b.patch(id, builtin: 0, prototype: "stock", name: name,
                               inputs: [(id + 1, "In", 0, 42)], outputs: [(id + 2, "Out", 0, nil)],
                               instance: true, version: "old")
            b.place(copy, in: root.subpatches, at: index)
        }
        b.librarySource = "published"
        func body(_ b: inout Builder, legacy: String, version: String) -> Int {
            b.legacyPrototype = legacy
            return b.container(100, prototype: "stock", kind: 2, inputs: [(101, "In", 0, nil)],
                               outputs: [(102, "Out", 0, nil)], count: 0,
                               cables: [(100, 101, 100, 102)], version: version).patch
        }
        b.definitions([
            ("stock", { body(&$0, legacy: "stock", version: "new") }),
            ("other", { body(&$0, legacy: "duplicate", version: "a") }),
            ("another", { body(&$0, legacy: "duplicate", version: "b") }),
        ], in: file)
        let (document, warnings, graph, _) = try load(b.data)
        let port = try #require(graph.routedOutputs[10]?[12])
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(port) == .number(42))
        #expect(warnings.contains { $0.contains("“Other Library” was omitted") })
        #expect(warnings.contains { $0.contains("“Ambiguous” was omitted") })
    }

    @Test func nestedLibraryVersionsKeepTheirOwnLoopsAndSublayerSlots() throws {
        var b = Builder()
        let file = b.table(16, [1, 4, 14])
        b.number(0, UInt64(file), 4)
        b.number(b.slot(file, 1), 132, 4)
        let root = b.container(0, prototype: "", kind: 1, count: 6,
                               cables: [(10, 14, 20, 21), (10, 14, 30, 31)], layers: [(20, 40), (30, 50), (60, nil)])
        b.link(b.slot(file, 4), root.patch)
        let loop = b.patch(10, builtin: 10008, prototype: "builtin.loopBuilder", name: "Numbers",
                           inputs: [(11, "", 0, 2), (12, "", 0, 3), (13, "", 0, 4)], outputs: [(14, "Loop", 0, nil)])
        b.place(loop, in: root.subpatches, at: 0)
        for (i, version) in ["inside", "repeat", "absent"].enumerated() {
            let id: UInt64 = [20, 30, 60][i]
            let instance = b.patch(id, builtin: 7000, prototype: "test.Card", name: version,
                                   inputs: [(id + 1, "Numbers", 0, nil)], outputs: [(id + 2, "Total", 0, nil)],
                                   instance: true, version: version)
            b.place(instance, in: root.subpatches, at: 1 + i)
        }
        for (i, name) in ["A", "B"].enumerated() {
            let content = b.patch(UInt64(40 + i * 10), builtin: 7000, prototype: "builtin.layer.layer", name: name)
            b.place(content, in: root.subpatches, at: 4 + i)
        }
        let list = b.vector(1)
        b.link(b.slot(file, 14), list)
        let direct = b.table(3, [0, 1])
        b.place(direct, in: list, at: 0)
        let dependencies = b.table(1, [0])
        b.link(b.slot(direct, 1), dependencies)
        let entries = b.vector(1)
        b.link(b.slot(dependencies, 0), entries)
        let entry = b.table(2, [0, 1])
        b.place(entry, in: entries, at: 0)
        let key = b.string("test.Card")
        b.link(b.slot(entry, 0), key)
        let dependency = b.table(3, [0])
        b.link(b.slot(entry, 1), dependency)
        for (i, external) in [direct, dependency].enumerated() {
            let values = b.table(3, [0])
            b.link(b.slot(external, 0), values)
            let version = i == 0 ? "inside" : "repeat"
            let body = b.container(100, prototype: "test.Card", kind: 2, inputs: [(101, "Numbers", 0, nil)],
                                   outputs: [(102, "Total", 0, nil)], count: 4,
                                   cables: [(100, 101, 110, 111), (110, 112, 120, 121), (120, 122, 100, 102)],
                                   layers: [(130, 140)], version: version, loop: UInt64(i + 1))
            b.link(b.slot(values, 0), body.patch)
            let input = b.patch(110, builtin: 4001, prototype: "builtin.group.input", name: "Numbers",
                                inputs: [(111, "", 0, nil)], outputs: [(112, "", 0, nil)], maximum: i == 1 ? 3.5 : nil)
            b.place(input, in: body.subpatches, at: 0)
            let output = b.patch(120, builtin: i == 0 ? 10012 : 4001, prototype: i == 0 ? "builtin.loopSum" : "builtin.value",
                                 name: "Total", inputs: [(121, "", 0, nil)], outputs: [(122, "", 0, nil)])
            b.place(output, in: body.subpatches, at: 1)
            let base = b.patch(130, builtin: 7000, prototype: "builtin.layer.layer", name: "Body")
            b.place(base, in: body.subpatches, at: 2)
            let slot = b.patch(140, builtin: 7008, prototype: "builtin.layer.sublayerPlaceholder", name: "Slot")
            b.place(slot, in: body.subpatches, at: 3)
        }
        let (document, warnings, graph, _) = try load(b.data)
        #expect(warnings.filter { $0.contains("no matching component definition") }.count == 1)
        #expect(warnings.contains { $0.contains("“absent” has no matching") })
        // Two versions of the same library main reuse every local ID, including the root.
        let insideRoot = try #require(graph.nodes[20]?.origamiOrigin)
        let repeatedRoot = try #require(graph.nodes[30]?.origamiOrigin)
        #expect(insideRoot.path == [20, 130])
        #expect(repeatedRoot.path == [30, 130])
        #expect(insideRoot.localPath == [130] && repeatedRoot.localPath == [130])
        #expect(insideRoot.definition != nil && repeatedRoot.definition != nil)
        #expect(insideRoot.definition != repeatedRoot.definition)
        #expect(!warnings.contains { $0.contains("connection") })
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let inside = try #require(graph.routedOutputs[20]?[22])
        let repeated = try #require(graph.routedOutputs[30]?[32])
        #expect(runtime.outputValues(inside) == [.number(9)])
        #expect(runtime.outputValues(repeated) == [.number(2), .number(3), .number(3.5)])
        // The Component Input holds the editable number; the downstream clamp still runs per row.
        let input = try #require(document.graph.nodes.first {
            $0.kind == PatchKind.componentInput && $0.layerID == graph.layers[30]?.id && $0.name == "Numbers"
        })
        #expect(PatchRegistry.standard.ports(for: input).input("value")?.limits == PortLimits(minimum: nil, maximum: 3.5))
        let cards = runtime.resolved.children
        #expect(cards.filter { $0.name == "inside" }.map(\.instance) == [0])
        #expect(cards.filter { $0.name == "repeat" }.map(\.instance) == [0, 1, 2])
        for card in cards where card.name != "absent" {
            #expect(card.children.map(\.name) == ["Slot"])
            #expect(card.children.first?.children.map(\.name) == [card.name == "inside" ? "A" : "B"])
        }
    }

    /// Four layer components fed the loop 2, 3, 4, each instance its own root layer:
    /// - "legacy": its only input is at Default, as components saved before per-port behaviors are.
    /// - "default passes" and "loop repeats" share a definition whose Count says Loop the Component
    ///   and whose Numbers is at Default. The first feeds the loop to Numbers, the second to Count.
    /// - "fan": one input that loops the component, cabled to two group inputs inside.
    private static func loopModes() -> Data {
        var b = Builder()
        let file = b.file()
        let root = b.container(0, prototype: "", kind: 1, count: 5,
                               cables: [(10, 14, 20, 21), (10, 14, 30, 32), (10, 14, 40, 41), (10, 14, 50, 51)],
                               layers: [(20, nil), (30, nil), (40, nil), (50, nil)])
        b.link(b.slot(file, 4), root.patch)
        let loop = b.patch(10, builtin: 10008, prototype: "builtin.loopBuilder", name: "Numbers",
                           inputs: [(11, "", 0, 2), (12, "", 0, 3), (13, "", 0, 4)], outputs: [(14, "Loop", 0, nil)])
        b.place(loop, in: root.subpatches, at: 0)
        let instances: [(id: UInt64, name: String, prototype: String, inputs: [PortEntry], outputs: [PortEntry])] = [
            (20, "legacy", "test.Legacy", [(21, "Numbers", 0, nil)], [(22, "Echo", 0, nil)]),
            (30, "default passes", "test.Mixed", [(31, "Count", 0, 1), (32, "Numbers", 0, nil)], [(33, "Total", 0, nil)]),
            (40, "loop repeats", "test.Mixed", [(41, "Count", 0, nil), (42, "Numbers", 0, 5)], [(43, "Total", 0, nil)]),
            (50, "fan", "test.Fan", [(51, "Numbers", 0, nil)], [(52, "First", 0, nil), (53, "Second", 0, nil)]),
        ]
        for (index, entry) in instances.enumerated() {
            let instance = b.patch(entry.id, builtin: 7000, prototype: entry.prototype, name: entry.name,
                                   inputs: entry.inputs, outputs: entry.outputs, instance: true)
            b.place(instance, in: root.subpatches, at: 1 + index)
        }
        func input(_ b: inout Builder, _ id: UInt64, _ name: String, in list: Int, at index: Int) {
            b.place(b.patch(id, builtin: 4001, prototype: "builtin.group.input", name: name,
                            inputs: [(id + 1, "", 0, nil)], outputs: [(id + 2, "", 0, nil)]), in: list, at: index)
        }
        func base(_ b: inout Builder, _ id: UInt64, in list: Int, at index: Int) {
            b.place(b.patch(id, builtin: 7000, prototype: "builtin.layer.layer", name: "Body"), in: list, at: index)
        }
        b.definitions([
            ("test.Legacy", { b in
                let body = b.container(100, prototype: "test.Legacy", kind: 2, inputs: [(101, "Numbers", 0, nil)],
                                       outputs: [(102, "Echo", 0, nil)], count: 3,
                                       cables: [(100, 101, 110, 111), (110, 112, 120, 121), (120, 122, 100, 102)],
                                       layers: [(130, nil)])
                input(&b, 110, "Numbers", in: body.subpatches, at: 0)
                b.place(b.patch(120, builtin: 4001, prototype: "builtin.value", name: "Echo",
                                inputs: [(121, "", 0, nil)], outputs: [(122, "", 0, nil)]), in: body.subpatches, at: 1)
                base(&b, 130, in: body.subpatches, at: 2)
                return body.patch
            }),
            ("test.Mixed", { b in
                let body = b.container(200, prototype: "test.Mixed", kind: 2,
                                       inputs: [(201, "Count", 0, nil), (202, "Numbers", 0, nil)],
                                       outputs: [(203, "Total", 0, nil)], count: 4,
                                       cables: [(200, 201, 210, 211), (200, 202, 215, 216),
                                                (215, 217, 220, 221), (220, 222, 200, 203)],
                                       layers: [(230, nil)], modes: [2, 0])
                input(&b, 210, "Count", in: body.subpatches, at: 0)
                input(&b, 215, "Numbers", in: body.subpatches, at: 1)
                b.place(b.patch(220, builtin: 10012, prototype: "builtin.loopSum", name: "Total",
                                inputs: [(221, "", 0, nil)], outputs: [(222, "", 0, nil)]), in: body.subpatches, at: 2)
                base(&b, 230, in: body.subpatches, at: 3)
                return body.patch
            }),
            ("test.Fan", { b in
                let body = b.container(300, prototype: "test.Fan", kind: 2, inputs: [(301, "Numbers", 0, nil)],
                                       outputs: [(302, "First", 0, nil), (303, "Second", 0, nil)], count: 3,
                                       cables: [(300, 301, 310, 311), (300, 301, 315, 316),
                                                (310, 312, 300, 302), (315, 317, 300, 303)],
                                       layers: [(330, nil)], loop: 2)
                input(&b, 310, "First", in: body.subpatches, at: 0)
                input(&b, 315, "Second", in: body.subpatches, at: 1)
                base(&b, 330, in: body.subpatches, at: 2)
                return body.patch
            }),
        ], in: file)
        return b.data
    }

    /// Origami loops a component by every input while none has a loop behavior of its own, and
    /// otherwise only by the inputs set to Loop the Component: Default then passes the loop
    /// inside (ExecPatch.cpp, computeUsesInputLoopBehaviors; ExecPort.cpp, usesInputLoopBehavior
    /// and validatedPortLoopBehavior). The component repeats as often as its longest such loop,
    /// whichever patches inside the input reaches (EvalPatchInstance.cpp, maxInputLoopSize).
    @Test func publishedInputsRepeatALayerComponentByTheirOwnLoopBehaviorAfterReopening() throws {
        let (document, warnings, graph, _) = try load(Self.loopModes())
        #expect(!warnings.contains { $0.contains("connection") || $0.contains("definition") }, "\(warnings)")
        let repeats = PatchKind.repeatComponent, passes = PatchKind.passLoopInside
        func layer(_ document: PaperModel.Document, _ name: String) throws -> Layer {
            try #require(document.screen.children.first { $0.name == name })
        }
        // Each published input's Loops, by the name of the group input it came from.
        func modes(_ document: PaperModel.Document, _ name: String) throws -> [String] {
            let id = try layer(document, name).id
            return document.graph.nodes.filter { $0.kind == PatchKind.componentInput && $0.layerID == id }
                .map { "\($0.name ?? ""): \($0.inputs["loops"]?.textValue ?? "")" }.sorted()
        }
        func copies(_ document: PaperModel.Document) -> [String: [Int]] {
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let names: Set = ["legacy", "default passes", "loop repeats", "fan"]
            return Dictionary(grouping: runtime.resolved.children.filter { names.contains($0.name) }, by: \.name)
                .mapValues { $0.map(\.instance) }
        }
        func edited(_ document: PaperModel.Document, _ name: String, _ inputs: [String], to loops: String) throws -> PaperModel.Document {
            let id = try layer(document, name).id
            var document = document
            for index in document.graph.nodes.indices {
                let node = document.graph.nodes[index]
                guard node.kind == PatchKind.componentInput, node.layerID == id, inputs.contains(node.name ?? "") else { continue }
                document.graph.nodes[index].inputs["loops"] = .text(loops)
            }
            return try PaperModel.Document.decode(from: document.encoded())
        }

        #expect(try modes(document, "legacy") == ["Numbers: \(repeats)"])
        #expect(try modes(document, "default passes") == ["Count: \(repeats)", "Numbers: \(passes)"])
        #expect(try modes(document, "loop repeats") == ["Count: \(repeats)", "Numbers: \(passes)"])
        #expect(try modes(document, "fan") == ["First: \(repeats)", "Second: \(repeats)"])
        #expect(copies(document) == ["legacy": [0, 1, 2], "default passes": [0], "loop repeats": [0, 1, 2], "fan": [0, 1, 2]])

        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let numbers: [Value] = [.number(2), .number(3), .number(4)]
        let echo = try #require(graph.routedOutputs[20]?[22])
        #expect(runtime.outputValues(echo) == numbers)
        // The loop a Default input passes inside reaches the body whole. A component repeated by
        // Count runs its body once per index, each copy summing Numbers' whole loop, the literal
        // alone, and the copies' sums follow one another (Evaluator.cpp, processContainerEnd and
        // processContainerInstanceEnd; EvalContainerOutputCombiner.cpp, combineLoop).
        let passedTotal = try #require(graph.routedOutputs[30]?[33])
        let repeatedTotal = try #require(graph.routedOutputs[40]?[43])
        #expect(runtime.outputValues(passedTotal) == [.number(9)])
        #expect(runtime.outputValues(repeatedTotal) == [.number(5), .number(5), .number(5)])
        let fanned = try [UInt64(52), 53].map { port in try #require(graph.routedOutputs[50]?[port]) }
        for port in fanned { #expect(runtime.outputValues(port) == numbers) }

        // Edited and reopened: the fan repeats once while either of its inputs still repeats it,
        // and the input passing its loop inside hands every copy the whole loop.
        let oneLeft = try edited(document, "fan", ["First"], to: passes)
        #expect(try modes(oneLeft, "fan") == ["First: \(passes)", "Second: \(repeats)"])
        #expect(copies(oneLeft)["fan"] == [0, 1, 2])
        let oneLeftRuntime = Runtime(document: oneLeft)
        oneLeftRuntime.tick(dt: 0)
        #expect(oneLeftRuntime.outputValues(fanned[0]) == numbers + numbers + numbers)
        #expect(oneLeftRuntime.outputValues(fanned[1]) == numbers)
        let neither = try edited(oneLeft, "fan", ["Second"], to: passes)
        #expect(try modes(neither, "fan") == ["First: \(passes)", "Second: \(passes)"])
        #expect(copies(neither)["fan"] == [0])
        // The Default input that passed its loop inside repeats the component once set to, and
        // each copy then sums its own index.
        let switched = try edited(document, "default passes", ["Numbers"], to: repeats)
        #expect(copies(switched) == ["legacy": [0, 1, 2], "default passes": [0, 1, 2], "loop repeats": [0, 1, 2], "fan": [0, 1, 2]])
        let switchedRuntime = Runtime(document: switched)
        switchedRuntime.tick(dt: 0)
        #expect(switchedRuntime.outputValues(passedTotal) == numbers)
        #expect(switchedRuntime.outputValues(repeatedTotal) == [.number(5), .number(5), .number(5)])
    }

    /// Logic components, without a layer, fed the loop 2, 3, 4 ("looped", "passed", "legacy")
    /// or the empty loop of a Loop with Count 0 ("empty"). Their one published input, Numbers, is
    /// set to Loop the Component in "test.Looped", to Pass Inside in "test.Passed" and left at
    /// Default in "test.Legacy". Each body sums and counts Numbers and echoes it to a published
    /// output, all by cables straight from the published input, and appends it to itself on
    /// the first frame with a Loop Append whose Loop comes through a group input.
    private static func logicLoops() -> Data {
        var b = Builder()
        let file = b.file()
        let root = b.container(0, prototype: "", kind: 1, count: 6,
                               cables: [(10, 14, 20, 21), (10, 14, 30, 31), (10, 14, 40, 41), (15, 17, 50, 51)])
        b.link(b.slot(file, 4), root.patch)
        b.place(b.patch(10, builtin: 10008, prototype: "builtin.loopBuilder", name: "Numbers",
                        inputs: [(11, "", 0, 2), (12, "", 0, 3), (13, "", 0, 4)], outputs: [(14, "Loop", 0, nil)]),
                in: root.subpatches, at: 0)
        b.place(b.patch(15, builtin: 10000, prototype: "builtin.loop", name: "Nothing",
                        inputs: [(16, "Count", 0, 0)], outputs: [(17, "Index", 0, nil)]),
                in: root.subpatches, at: 1)
        let instances: [(id: UInt64, name: String, prototype: String)] = [
            (20, "looped", "test.Looped"), (30, "passed", "test.Passed"), (40, "legacy", "test.Legacy"), (50, "empty", "test.Looped"),
        ]
        for (index, entry) in instances.enumerated() {
            let id = entry.id
            b.place(b.patch(id, builtin: 0, prototype: entry.prototype, name: entry.name, inputs: [(id + 1, "Numbers", 0, nil)],
                            outputs: [(id + 2, "Sum", 0, nil), (id + 3, "Count", 0, nil), (id + 4, "Echo", 0, nil), (id + 5, "Appended", 0, nil)],
                            instance: true), in: root.subpatches, at: 2 + index)
        }
        func body(_ b: inout Builder, _ prototype: String, mode: UInt64) -> Int {
            let body = b.container(100, prototype: prototype, kind: 2, inputs: [(101, "Numbers", 0, nil)],
                                   outputs: [(102, "Sum", 0, nil), (103, "Count", 0, nil), (104, "Echo", 0, nil), (105, "Appended", 0, nil)],
                                   count: 5, cables: [
                                       (100, 101, 110, 111), (110, 112, 100, 102), (100, 101, 120, 121), (120, 122, 100, 103),
                                       (100, 101, 100, 104), (100, 101, 130, 131), (130, 132, 140, 141), (100, 101, 140, 142),
                                       (150, 151, 140, 143), (140, 144, 100, 105),
                                   ], loop: mode)
            b.place(b.patch(110, builtin: 10012, prototype: "builtin.loopSum", name: "Sum",
                            inputs: [(111, "", 0, nil)], outputs: [(112, "", 0, nil)]), in: body.subpatches, at: 0)
            b.place(b.patch(120, builtin: 10009, prototype: "builtin.loop.count", name: "Count",
                            inputs: [(121, "", 0, nil)], outputs: [(122, "", 0, nil)]), in: body.subpatches, at: 1)
            b.place(b.patch(130, builtin: 4001, prototype: "builtin.group.input", name: "Numbers",
                            inputs: [(131, "", 0, nil)], outputs: [(132, "", 0, nil)]), in: body.subpatches, at: 2)
            b.place(b.patch(140, builtin: 10100, prototype: "builtin.loop.mutations.append", name: "Append",
                            inputs: [(141, "Loop", 0, nil), (142, "Value", 0, nil), (143, "Append", 5, nil)],
                            outputs: [(144, "Loop", 0, nil), (145, "Index", 0, nil)]), in: body.subpatches, at: 3)
            b.place(b.patch(150, builtin: 4021, prototype: "builtin.pulseOnStart", name: "Start",
                            outputs: [(151, "", 5, nil)]), in: body.subpatches, at: 4)
            return body.patch
        }
        b.definitions([
            ("test.Looped", { body(&$0, "test.Looped", mode: 2) }),
            ("test.Passed", { body(&$0, "test.Passed", mode: 1) }),
            ("test.Legacy", { body(&$0, "test.Legacy", mode: 0) }),
        ], in: file)
        return b.data
    }

    /// Origami runs a component with an input set to Loop the Component once per index of that
    /// input's loop, and at least once: each copy reads its own index, or the whole loop when it
    /// has one value or none, keeps its own state, and the copies' outputs follow one another.
    /// An input at Pass Inside, or a component whose inputs all stay at Default, runs its body
    /// once on the whole loop (EvalContainerInstance.cpp, evaluationLoopCount; Evaluator.cpp,
    /// processContainerBegin; CopyPortValueUtils.cpp, copyPortValues; EvalContainerOutputCombiner.cpp).
    @Test func loopedLogicComponentsRunOncePerIndexAfterReopening() throws {
        let (document, warnings, graph, _) = try load(Self.logicLoops())
        #expect(!warnings.contains { $0.contains("connection") || $0.contains("definition") || $0.contains("not supported") },
                "\(warnings)")
        let n: ([Double]) -> [Value] = { $0.map(Value.number) }
        // Sum, Count, Echo and Appended of an instance.
        func results(_ runtime: Runtime, _ instance: UInt64) throws -> [[Value]] {
            try (2...5).map { offset in
                let port = try #require(graph.routedOutputs[instance]?[instance + UInt64(offset)])
                return runtime.outputValues(port)
            }
        }
        let looped = [n([2, 3, 4]), n([1, 1, 1]), n([2, 3, 4]), n([2, 2, 3, 3, 4, 4])]
        let whole = [n([9]), n([3]), n([2, 3, 4]), n([2, 3, 4, 2, 3, 4])]

        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(try results(runtime, 20) == looped)
        #expect(try results(runtime, 30) == whole)
        #expect(try results(runtime, 40) == whole)
        // An empty loop still runs one copy, on the empty loop.
        #expect(try results(runtime, 50) == [n([0]), n([0]), [], []])
        // No copy appends again: each keeps its own Start and its own appended loop.
        runtime.tick(dt: 1 / 60)
        runtime.tick(dt: 1 / 60)
        #expect(try results(runtime, 20) == looped)
        #expect(try results(runtime, 30) == whole)

        // The Component Inputs each instance's outputs read through: the group input, and for
        // "looped" the one in front of the patches Numbers reaches directly. A component whose
        // inputs all stay at Default has none.
        func inputs(_ instance: UInt64, in document: PaperModel.Document) throws -> Set<NodeID> {
            let outputs = try (2...5).map { offset in try #require(graph.routedOutputs[instance]?[instance + UInt64(offset)]) }
            var queue = outputs.map(\.node)
            var found: Set<NodeID> = [], seen: Set<NodeID> = []
            while let id = queue.popLast() {
                guard seen.insert(id).inserted, let node = document.graph.node(id) else { continue }
                if node.kind == PatchKind.componentInput {
                    found.insert(id)
                } else {
                    queue += document.graph.connections.filter { $0.to.node == id }.map(\.from.node)
                }
            }
            return found
        }
        func loops(_ document: PaperModel.Document, _ inputs: Set<NodeID>) -> [String] {
            document.graph.nodes.filter { inputs.contains($0.id) }.map { $0.inputs["loops"]?.textValue ?? "" }
        }
        func edited(_ document: PaperModel.Document, _ inputs: Set<NodeID>, to loops: String) throws -> PaperModel.Document {
            var document = document
            for index in document.graph.nodes.indices where inputs.contains(document.graph.nodes[index].id) {
                document.graph.nodes[index].inputs["loops"] = .text(loops)
            }
            return try PaperModel.Document.decode(from: document.encoded())
        }
        let repeating = try inputs(20, in: document)
        let passingInside = try inputs(30, in: document)
        #expect(loops(document, repeating) == [PatchKind.repeatComponent, PatchKind.repeatComponent])
        #expect(loops(document, passingInside) == [PatchKind.passLoopInside])
        #expect(try inputs(40, in: document).isEmpty)

        // Set to Pass Inside and reopened, "looped" runs once on the whole loop; set back, once per index.
        let passing = try edited(document, repeating, to: PatchKind.passLoopInside)
        let passed = Runtime(document: passing)
        passed.tick(dt: 0)
        #expect(try results(passed, 20) == whole)
        #expect(try results(passed, 30) == whole)
        let again = try edited(passing, repeating, to: PatchKind.repeatComponent)
        let repeated = Runtime(document: again)
        repeated.tick(dt: 0)
        #expect(try results(repeated, 20) == looped)

        // The same edits while it runs.
        runtime.update(document: passing)
        runtime.tick(dt: 1 / 60)
        #expect(try results(runtime, 20).prefix(3) == whole.prefix(3))
        runtime.update(document: again)
        runtime.tick(dt: 1 / 60)
        #expect(try results(runtime, 20).prefix(3) == looped.prefix(3))
        #expect(try results(runtime, 30) == whole)
    }

    private typealias Entry = Builder.LayerEntry
    private static let virtualSublayer = "com.virtualSublayer.900"

    private func layer(_ b: inout Builder, _ id: UInt64, _ name: String, in list: Int, at index: Int,
                       builtin: UInt64 = 7000, prototype: String = "builtin.layer.layer", inputs: [PortEntry] = []) {
        b.place(b.patch(id, builtin: builtin, prototype: prototype, name: name, inputs: inputs, instance: builtin == 7000 && prototype != "builtin.layer.layer"),
                in: list, at: index)
    }

    /// A Sublayer Container as the Origami editor saves it: a Virtual Sublayer instance is its only child.
    private func slot(_ b: inout Builder, _ id: UInt64, _ name: String, in list: Int, at index: Int, inputs: [PortEntry] = []) {
        layer(&b, id, name, in: list, at: index, builtin: 7008, prototype: "builtin.layer.sublayerPlaceholder", inputs: inputs)
        layer(&b, id + 1, "Virtual Sublayer", in: list, at: index + 1, prototype: Self.virtualSublayer)
    }

    private static func names(_ layers: [Layer]) -> [String] { layers.flatMap { [$0.name] + names($0.children) } }

    @Test func nestedAndRepeatedInstancesFillTheirOwnSublayerContainersAfterReopening() throws {
        var b = Builder()
        let file = b.file()
        let root = b.container(0, prototype: "", kind: 1, count: 7, cables: [], tree: [
            Entry(id: 10, children: [Entry(id: 11), Entry(id: 12)]),
            Entry(id: 20, children: [Entry(id: 21)]),
            Entry(id: 30, children: [Entry(id: 31)]),
        ])
        b.link(b.slot(file, 4), root.patch)
        for (index, (id, name)) in [(UInt64(10), "Card One"), (20, "Card Two")].enumerated() {
            layer(&b, id, name, in: root.subpatches, at: index * 2, prototype: "test.Card")
        }
        layer(&b, 11, "One A", in: root.subpatches, at: 1)
        layer(&b, 21, "Two", in: root.subpatches, at: 3)
        layer(&b, 12, "One B", in: root.subpatches, at: 4)
        layer(&b, 30, "Bare Panel", in: root.subpatches, at: 5, prototype: "test.Panel")
        layer(&b, 31, "Direct", in: root.subpatches, at: 6)
        b.definitions([
            (Self.virtualSublayer, { b in
                b.container(900, prototype: Self.virtualSublayer, kind: 2, count: 0, cables: []).patch
            }),
            // Header, the slot and Footer, in that order, inside the panel's body.
            ("test.Panel", { b in
                let body = b.container(200, prototype: "test.Panel", kind: 2, count: 5, cables: [], tree: [
                    Entry(id: 210, children: [Entry(id: 220), Entry(id: 230, children: [Entry(id: 231)]), Entry(id: 250)]),
                ])
                self.layer(&b, 210, "Panel Body", in: body.subpatches, at: 0)
                self.layer(&b, 220, "Header", in: body.subpatches, at: 1)
                self.slot(&b, 230, "Panel Slot", in: body.subpatches, at: 2)
                self.layer(&b, 250, "Footer", in: body.subpatches, at: 4)
                return body.patch
            }),
            // The card's own slot is nested under its Panel instance, so it goes into the panel's slot.
            ("test.Card", { b in
                let body = b.container(300, prototype: "test.Card", kind: 2, count: 5, cables: [], tree: [
                    Entry(id: 310, children: [
                        Entry(id: 320, children: [Entry(id: 330, children: [Entry(id: 331)])]), Entry(id: 350),
                    ]),
                ])
                self.layer(&b, 310, "Card Body", in: body.subpatches, at: 0)
                self.layer(&b, 320, "Inner Panel", in: body.subpatches, at: 1, prototype: "test.Panel")
                self.slot(&b, 330, "Card Slot", in: body.subpatches, at: 2)
                self.layer(&b, 350, "Badge", in: body.subpatches, at: 4)
                return body.patch
            }),
        ], in: file)
        let (document, warnings, _, _) = try load(b.data)
        #expect(!warnings.contains {
            $0.contains("Virtual Sublayer") || $0.contains("hidden") || $0.contains("hierarchy entry") || $0.contains("no supported view")
        }, "\(warnings)")
        #expect(!Self.names(document.screen.children).contains("Virtual Sublayer"))
        let items = document.screen.children
        #expect(items.map(\.name) == ["Card One", "Card Two", "Bare Panel"])
        func at(_ layer: Layer, _ path: [String]) throws -> Layer {
            try path.reduce(layer) { parent, name in try #require(parent.children.first { $0.name == name }) }
        }
        let cards = try [(at(document.screen, ["Card One"]), ["One A", "One B"]), (at(document.screen, ["Card Two"]), ["Two"])]
        var slots: [Layer] = []
        for (card, inserted) in cards {
            #expect(card.children.map(\.name) == ["Inner Panel", "Badge"])
            #expect(try at(card, ["Inner Panel"]).children.map(\.name) == ["Header", "Panel Slot", "Footer"])
            let panelSlot = try at(card, ["Inner Panel", "Panel Slot"])
            #expect(panelSlot.children.map(\.name) == ["Card Slot"])
            #expect(try at(panelSlot, ["Card Slot"]).children.map(\.name) == inserted)
            slots += try [panelSlot, at(panelSlot, ["Card Slot"])]
        }
        let bare = try at(document.screen, ["Bare Panel"])
        #expect(bare.children.map(\.name) == ["Header", "Panel Slot", "Footer"])
        #expect(try at(bare, ["Panel Slot"]).children.map(\.name) == ["Direct"])
        // Every copy of a container is its own view.
        try slots.append(at(bare, ["Panel Slot"]))
        #expect(Set(slots.map(\.id)).count == 5)
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        func resolved(_ path: [String]) throws -> ResolvedLayer {
            try path.reduce(runtime.resolved) { parent, name in try #require(parent.children.first { $0.name == name }) }
        }
        #expect(try resolved(["Card One", "Inner Panel", "Panel Slot", "Card Slot"]).children.map(\.name) == ["One A", "One B"])
        #expect(try resolved(["Card Two", "Inner Panel", "Panel Slot", "Card Slot"]).children.map(\.name) == ["Two"])
        #expect(try resolved(["Bare Panel"]).children.map(\.name) == ["Header", "Panel Slot", "Footer"])
        #expect(try resolved(["Bare Panel", "Panel Slot"]).children.map(\.name) == ["Direct"])
    }

    @Test func missingDisabledAndOccupiedSublayerContainersShowWhatOrigamiShows() throws {
        var b = Builder()
        let file = b.file()
        let root = b.container(0, prototype: "", kind: 1, count: 8, cables: [], tree: [
            Entry(id: 10, children: [Entry(id: 11)]), Entry(id: 20, children: [Entry(id: 21)]),
            Entry(id: 30, children: [Entry(id: 31)]), Entry(id: 40, children: [Entry(id: 41)]),
        ])
        b.link(b.slot(file, 4), root.patch)
        for (index, (id, name, prototype)) in [
            (UInt64(10), "No Slot", "test.Bare"), (20, "Off", "test.Off"), (30, "Occupied", "test.Occupied"), (40, "Rooted", "test.Rooted"),
        ].enumerated() {
            layer(&b, id, name, in: root.subpatches, at: index * 2, prototype: prototype)
            layer(&b, id + 1, "\(name) Child", in: root.subpatches, at: index * 2 + 1)
        }
        // No definition of the Virtual Sublayer: nothing of it is needed.
        b.definitions([
            ("test.Bare", { b in
                let body = b.container(400, prototype: "test.Bare", kind: 2, count: 2, cables: [],
                                       tree: [Entry(id: 410, children: [Entry(id: 420)])])
                self.layer(&b, 410, "Bare Body", in: body.subpatches, at: 0)
                self.layer(&b, 420, "Inside", in: body.subpatches, at: 1)
                return body.patch
            }),
            ("test.Off", { b in
                let body = b.container(500, prototype: "test.Off", kind: 2, count: 3, cables: [],
                                       tree: [Entry(id: 510, children: [Entry(id: 520, children: [Entry(id: 521)])])])
                self.layer(&b, 510, "Off Body", in: body.subpatches, at: 0)
                self.slot(&b, 520, "Off Slot", in: body.subpatches, at: 1, inputs: [(522, "Enable", 0, 0)])
                return body.patch
            }),
            // Layers authored inside a container are never shown (EvalTreeBuilder.cpp).
            ("test.Occupied", { b in
                let body = b.container(600, prototype: "test.Occupied", kind: 2, count: 4, cables: [], tree: [
                    Entry(id: 610, children: [Entry(id: 620, children: [Entry(id: 630), Entry(id: 621)])]),
                ])
                self.layer(&b, 610, "Occupied Body", in: body.subpatches, at: 0)
                self.slot(&b, 620, "Occupied Slot", in: body.subpatches, at: 1)
                self.layer(&b, 630, "Stray", in: body.subpatches, at: 3)
                return body.patch
            }),
            ("test.Rooted", { b in
                let body = b.container(700, prototype: "test.Rooted", kind: 2, count: 2, cables: [],
                                       tree: [Entry(id: 710, children: [Entry(id: 711)])])
                self.slot(&b, 710, "Rooted Slot", in: body.subpatches, at: 0)
                return body.patch
            }),
        ], in: file)
        let (document, warnings, _, _) = try load(b.data)
        #expect(!warnings.contains { $0.contains("Virtual Sublayer") || $0.contains("hierarchy entry") || $0.contains("no supported view") },
                "\(warnings)")
        #expect(warnings.contains("“No Slot” has no sublayer container. The layers placed in it were kept hidden."))
        #expect(warnings.contains { $0.contains("sublayer container “Occupied Slot” were kept hidden") })
        #expect(warnings.count { $0.contains("kept hidden") } == 2)
        let items = document.screen.children
        try #require(items.map(\.name) == ["No Slot", "Off", "Occupied", "Rooted"])
        #expect(!Self.names(items).contains("Virtual Sublayer"))
        // Kept in the document, hidden.
        #expect(items[0].children.map(\.name) == ["Inside", "No Slot hidden layers"])
        let orphans = try #require(items[0].children.last)
        #expect(orphans.value(.visible) == .bool(false))
        #expect(orphans.children.map(\.name) == ["No Slot Child"])
        let offSlot = try #require(items[1].children.first)
        #expect(offSlot.children.map(\.name) == ["Off Child"])
        #expect(offSlot.value(.visible) == .bool(false))
        let occupied = try #require(items[2].children.first)
        #expect(occupied.children.map(\.name) == ["Occupied Child", "Occupied Slot hidden layers"])
        #expect(occupied.children.last?.children.map(\.name) == ["Stray"])
        #expect(items[3].children.map(\.name) == ["Rooted Child"])
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let resolved = runtime.resolved.children
        try #require(resolved.map(\.name) == ["No Slot", "Off", "Occupied", "Rooted"])
        #expect(resolved[0].children.map(\.name) == ["Inside"])
        #expect(resolved[1].children.isEmpty)
        #expect(resolved[2].children.first?.children.map(\.name) == ["Occupied Child"])
        #expect(resolved[3].children.map(\.name) == ["Rooted Child"])
    }

    @Test func sharedDefinitionsEvaluateEachInstanceWithItsOwnInputsAfterReopening() throws {
        let (document, warnings, graph, _) = try load()
        // Only the cable into Lossy, which stays unsupported, is lost.
        #expect(warnings.filter { $0.contains("connection") }.count == 1, "\(warnings)")
        #expect(warnings.contains { $0.contains("from patch 10 to 100 ") }, "\(warnings)")
        #expect(!warnings.contains { $0.contains("“Square") || $0.contains("“Nest") }, "\(warnings)")
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        // A squares the wired 3 and B its own 5; their sum reaches the outer Add.
        let sum = try #require(graph.nodes[40])
        #expect(runtime.outputValue(PortRef(node: sum.id, port: "result")) == .number(34))
        // One published output fans out to two outer patches, each with its own cable.
        #expect(value(50, in: graph, runtime) == .number(9))
        // A published input cabled straight to a published output carries the wired and literal values.
        #expect(value(90, in: graph, runtime) == .number(3))
        #expect(value(95, in: graph, runtime) == .number(5))
        // An output nothing inside drives holds its port's default.
        #expect(value(70, in: graph, runtime) == .number(7))
        // Nest relays Source through a nested Square and adds one.
        #expect(value(80, in: graph, runtime) == .number(10))
    }

    @Test func instancesAreReplacedByOwnCopiesOfTheirBody() throws {
        let (document, _, graph, trace) = try load()
        for id: UInt64 in [20, 30, 60] {
            #expect(graph.patches[id] == nil && graph.nodes[id] == nil)
            #expect(graph.rootPatches[id] != nil)
            #expect(trace.components[id] == nil)
        }
        let products = trace.paths.filter { $0.value.last == 1020 }
        let square = try #require(document.graph.nodes.first { $0.kind == "multiply" }?.origamiOrigin?.definition)
        let nest = try #require(document.graph.nodes.first { $0.name == "Plus One" }?.origamiOrigin?.definition)
        #expect(square != nest)
        #expect(Set(products.values) == [[20, 1020], [30, 1020], [60, 2020, 1020]])
        #expect(Set(products.keys).count == 3)
        for (id, path) in products {
            // The copies of the instances around each one, outermost first.
            let enclosing = try #require(trace.enclosing[id])
            #expect(enclosing.count == path.count - 1 && enclosing.first == path[0])
            let output = try #require(graph.patches[id]?.outputs.first)
            #expect(output.id != 1023 && trace.ports[output.id] == 1023)
            let node = try #require(graph.nodes[id])
            #expect(document.graph.node(node.id)?.kind == "multiply")
            let expected = OrigamiOrigin(path: path, definition: square, localPath: [1020])
            #expect(node.origamiOrigin == expected)
            #expect(document.graph.node(node.id)?.origamiOrigin == expected)
        }
        // The nested instance inside Nest's copy is replaced too, with no path of its own left behind.
        #expect(!trace.paths.values.contains([60, 2020]))
        #expect(document.graph.nodes.count { $0.kind == "multiply" } == 3)
        // Each copy starts where its instance was placed, so two instances never overlap.
        let placed = products.compactMap { id, path -> (UInt64, Point2?)? in path.count == 2 ? (path[0], graph.patches[id]?.position) : nil }
        let positions = Dictionary(uniqueKeysWithValues: placed)
        #expect(positions[20] == Point2(x: 2 * PatchGrid.unit, y: 3 * PatchGrid.unit))
        #expect(positions[30] == Point2(x: 2 * PatchGrid.unit, y: 30 * PatchGrid.unit))
        let results = trace.paths.filter { $0.value.count == 2 && $0.value.last == 1030 }
        #expect(Set(results.compactMap { graph.patches[$0.key]?.position }) == [
            Point2(x: 12 * PatchGrid.unit, y: 5 * PatchGrid.unit), Point2(x: 12 * PatchGrid.unit, y: 32 * PatchGrid.unit),
        ])
    }

    @Test func publishedOutputsOfReplacedInstancesStillBindForAnObserver() throws {
        let (document, _, graph, _) = try load()
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        let expected: [(UInt64, UInt64, Value)] = [
            (20, 22, .number(9)), (20, 23, .number(3)), (20, 24, .number(7)),
            (30, 32, .number(25)), (30, 33, .number(5)), (60, 62, .number(10)),
        ]
        for (instance, port, value) in expected {
            let output = try #require(graph.routedOutputs[instance]?[port], "\(instance):\(port)")
            #expect(document.graph.node(output.node) != nil)
            #expect(runtime.outputValue(output) == value, "\(instance):\(port)")
        }
        // Pass-through and undriven outputs use synthetic value relays, not authored patches.
        for (instance, port) in [(UInt64(20), UInt64(23)), (30, 33), (20, 24)] {
            let relay = try #require(graph.routedOutputs[instance]?[port])
            #expect(document.graph.node(relay.node)?.origamiOrigin == nil)
        }
        // Square B's Idle has no cable, so nothing carries it.
        #expect(graph.routedOutputs[30]?[34] == nil)
    }

    @Test func aBodyThatWouldDropACableStaysUnsupported() throws {
        let (document, warnings, graph, trace) = try load()
        #expect(graph.patches[100] != nil && graph.nodes[100] == nil)
        #expect(warnings.contains { $0.contains("“Lossy” (builtin 0) is not supported") })
        #expect(!graph.patches.values.contains { $0.builtin == 9999 })
        // Origami still evaluates the body, so an observer lists it as not imported.
        #expect(trace.skipped.contains { $0.path == [100, 3010] && $0.outputs == [3012] })
        #expect(!document.graph.nodes.contains { $0.name == "Unknown" })
    }

    @Test func plainImportKeepsGroupPathsAndFullWidthIDsAfterReopening() throws {
        var b = Builder()
        let file = b.file()
        let root = b.container(0, prototype: "", kind: 1, count: 1, cables: [])
        b.link(b.slot(file, 4), root.patch)
        let group = b.container(42, prototype: "builtin.group", kind: 4, count: 1, cables: [])
        b.place(group.patch, in: root.subpatches, at: 0)
        let copy = b.patch(43, builtin: 7000, prototype: "test.Card", name: "Card", instance: true)
        b.place(copy, in: group.subpatches, at: 0)
        b.definitions([("test.Card", { b in
            let body = b.container(100, prototype: "test.Card", kind: 2, count: 2, cables: [], layers: [(110, nil)])
            self.layer(&b, 110, "Base", in: body.subpatches, at: 0)
            let inner = b.container(42, prototype: "builtin.group", kind: 4, count: 1, cables: [])
            b.place(inner.patch, in: body.subpatches, at: 1)
            let value = b.patch(UInt64.max - 10, builtin: 4001, prototype: "builtin.value", name: "Grouped",
                                inputs: [(101, "", 0, 3)], outputs: [(102, "", 0, nil)])
            b.place(value, in: inner.subpatches, at: 0)
            return body.patch
        })], in: file)
        let document = try OrigamiImport.load(b.data).package.document
        let grouped = try #require(document.graph.nodes.first { $0.name == "Grouped" })
        let origin = try #require(grouped.origamiOrigin)
        #expect(origin.path == [42, 43, 42, UInt64.max - 10])
        #expect(origin.localPath == [42, UInt64.max - 10])
        #expect(origin.definition != nil)
        let reopened = try PaperModel.Document.decode(from: document.encoded())
        #expect(reopened.graph.node(grouped.id)?.origamiOrigin == origin)
    }

    @Test func importsWithoutAnObserverBuildTheSameGraph() throws {
        var plain = OrigamiGraph(data: Self.data(), assets: [:])
        let document = try plain.load()
        var traced = OrigamiGraph(data: Self.data(), assets: [:])
        let observed = try traced.load(retainSource: true)
        #expect(plain.trace == nil)
        let source = OrigamiOrigin(path: [10], definition: nil, localPath: [10])
        #expect(plain.nodes[10]?.origamiOrigin == source)
        #expect(traced.nodes[10]?.origamiOrigin == source)
        let products = document.graph.nodes.filter { $0.kind == "multiply" }.compactMap(\.origamiOrigin)
        #expect(Set(products.map(\.path)) == [[20, 1020], [30, 1020], [60, 2020, 1020]])
        let definition = try #require(products.first?.definition)
        #expect(products.allSatisfy { $0.definition == definition && $0.localPath == [1020] })
        let independent = try #require(observed.graph.nodes.first { $0.kind == "multiply" }?.origamiOrigin?.definition)
        #expect(independent != definition)
        #expect(plain.warnings == traced.warnings)
        #expect(document.graph.nodes.map(\.kind).sorted() == observed.graph.nodes.map(\.kind).sorted())
        #expect(document.graph.connections.count == observed.graph.connections.count)
    }

    /// An instance whose definition is not in the file says so, whether or not the file embeds
    /// other definitions. A library component with a native patch needs no definition.
    @Test func missingDefinitionsAreReported() throws {
        let missing = "“Orphan” was omitted because its component definition is not in the file."
        #expect(try load().warnings.contains(missing))
        var b = Builder()
        let file = b.file(definitions: false)
        let root = b.container(0, prototype: "", kind: 1, count: 2, cables: [])
        b.link(b.slot(file, 4), root.patch)
        let orphan = b.patch(10, builtin: 0, prototype: "com.facebook.local.11", name: "Orphan", instance: true)
        b.place(orphan, in: root.subpatches, at: 0)
        let velocity = b.patch(20, builtin: 0, prototype: "origami.Velocity", name: "Velocity",
                               inputs: [(21, "Value", 0, nil)], outputs: [(22, "Velocity", 0, nil)], instance: true)
        b.place(velocity, in: root.subpatches, at: 1)
        let warnings = try OrigamiImport.load(b.data).warnings
        #expect(warnings.filter { $0.contains("component definition") } == [missing])
    }

    /// A local component named and shaped like Origami's Unpack D-Pad keeps its native patch.
    @Test func nativeLocalComponentsKeepTheirAdapter() throws {
        var b = Builder()
        let file = b.file()
        let root = b.container(0, prototype: "", kind: 1, count: 1, cables: [])
        b.link(b.slot(file, 4), root.patch)
        let directions: [PortEntry] = [(12, "Right", 5, nil), (13, "Left", 5, nil), (14, "Up", 5, nil), (15, "Down", 5, nil)]
        let instance = b.patch(10, builtin: 0, prototype: Self.dPad, name: "Unpack D-Pad",
                               inputs: [(11, "D-Pad", 1, nil)], outputs: directions, instance: true)
        b.place(instance, in: root.subpatches, at: 0)
        b.definitions([(Self.dPad, { b in
            let definition = b.container(
                4000, prototype: Self.dPad, kind: 2, inputs: [(4001, "D-Pad", 1, nil)],
                outputs: [(4002, "Right", 5, nil), (4003, "Left", 5, nil), (4004, "Up", 5, nil), (4005, "Down", 5, nil)],
                count: 1, cables: [(4000, 4001, 4010, 4011)])
            let split = b.patch(4010, builtin: 8003, prototype: "builtin.getPoint", name: "Split",
                                inputs: [(4011, "", 1, nil)], outputs: [(4012, "X", 0, nil), (4013, "Y", 0, nil)])
            b.place(split, in: definition.subpatches, at: 0)
            return definition.patch
        })], in: file)
        let (document, _, graph, _) = try load(b.data)
        #expect(graph.patches[10] != nil)
        #expect(document.graph.nodes.contains { $0.kind == "origamiUnpackDPad" })
        #expect(!document.graph.nodes.contains { $0.kind == "splitPoint" })
    }

    /// Layer components whose only root is an instance of another, which Origami nests as one
    /// component layer inside the other (EvalTreeBuilder.cpp, buildEvalLayers):
    /// - "test.Inner": Base (Corner Radius 8) holding B Header and B Slot. Opacity and Scale reach
    ///   Base through group inputs; Level publishes the Opacity back out.
    /// - "test.Outer": its root Inner Root is an Inner instance whose Scale it sets to 2. It publishes
    ///   the root's Opacity and Level, and nests A Extra and its own A Slot under the root.
    /// - "test.Deep": its root Deep Root is an Outer instance, with Deep Slot under it.
    /// Outer One and Outer Two share Outer: One sets Opacity 0.3, Two reads Source's 0.6 by cable.
    /// Each Level feeds a Sink. Deep sets its Opacity to 0.9.
    private func instanceRoots() -> Data {
        var b = Builder()
        let file = b.file()
        let root = b.container(0, prototype: "", kind: 1, count: 9,
                               cables: [(30, 32, 20, 21), (10, 12, 40, 41), (20, 22, 50, 51)], tree: [
                                   Entry(id: 10, children: [Entry(id: 13)]), Entry(id: 20, children: [Entry(id: 23)]),
                                   Entry(id: 60, children: [Entry(id: 63)]),
                               ])
        b.link(b.slot(file, 4), root.patch)
        let outer: [(id: UInt64, name: String, opacity: Double?)] = [(10, "Outer One", 0.3), (20, "Outer Two", nil)]
        for (index, entry) in outer.enumerated() {
            b.place(b.patch(entry.id, builtin: 7000, prototype: "test.Outer", name: entry.name,
                            inputs: [(entry.id + 1, "Opacity", 0, entry.opacity)], outputs: [(entry.id + 2, "Level", 0, nil)],
                            instance: true), in: root.subpatches, at: index)
        }
        b.place(b.patch(60, builtin: 7000, prototype: "test.Deep", name: "Deep", inputs: [(61, "Opacity", 0, 0.9)], instance: true),
                in: root.subpatches, at: 2)
        let values: [(id: UInt64, name: String, literal: Double?)] = [(30, "Source", 0.6), (40, "Sink One", nil), (50, "Sink Two", nil)]
        for (index, entry) in values.enumerated() {
            b.place(b.patch(entry.id, builtin: 4001, prototype: "builtin.value", name: entry.name,
                            inputs: [(entry.id + 1, "", 0, entry.literal)], outputs: [(entry.id + 2, "", 0, nil)]),
                    in: root.subpatches, at: 3 + index)
        }
        for (index, (id, name)) in [(UInt64(13), "Placed One"), (23, "Placed Two"), (63, "Placed Deep")].enumerated() {
            layer(&b, id, name, in: root.subpatches, at: 6 + index)
        }
        b.definitions([
            ("test.Inner", { b in
                let body = b.container(200, prototype: "test.Inner", kind: 2,
                                       inputs: [(201, "Opacity", 0, nil), (202, "Scale", 0, nil)], outputs: [(203, "Level", 0, nil)],
                                       count: 6, cables: [(200, 201, 210, 211), (200, 202, 215, 216), (210, 212, 220, 221),
                                                          (215, 217, 220, 222), (210, 212, 200, 203)],
                                       tree: [Entry(id: 220, children: [Entry(id: 225), Entry(id: 230, children: [Entry(id: 231)])])])
                for (index, (id, name)) in [(UInt64(210), "Opacity"), (215, "Scale")].enumerated() {
                    b.place(b.patch(id, builtin: 4001, prototype: "builtin.group.input", name: name,
                                    inputs: [(id + 1, "", 0, nil)], outputs: [(id + 2, "", 0, nil)]), in: body.subpatches, at: index)
                }
                self.layer(&b, 220, "Base", in: body.subpatches, at: 2,
                           inputs: [(221, "Opacity", 0, 1), (222, "Scale", 0, 1), (223, "Corner Radius", 0, 8)])
                self.layer(&b, 225, "B Header", in: body.subpatches, at: 3)
                self.slot(&b, 230, "B Slot", in: body.subpatches, at: 4)
                return body.patch
            }),
            ("test.Outer", { b in
                let body = b.container(100, prototype: "test.Outer", kind: 2, inputs: [(101, "Opacity", 0, nil)],
                                       outputs: [(102, "Level", 0, nil)], count: 4,
                                       cables: [(100, 101, 110, 111), (110, 113, 100, 102)],
                                       tree: [Entry(id: 110, children: [Entry(id: 120), Entry(id: 130, children: [Entry(id: 131)])])])
                b.place(b.patch(110, builtin: 7000, prototype: "test.Inner", name: "Inner Root",
                                inputs: [(111, "Opacity", 0, nil), (112, "Scale", 0, 2)], outputs: [(113, "Level", 0, nil)],
                                instance: true), in: body.subpatches, at: 0)
                self.layer(&b, 120, "A Extra", in: body.subpatches, at: 1)
                self.slot(&b, 130, "A Slot", in: body.subpatches, at: 2)
                return body.patch
            }),
            ("test.Deep", { b in
                let body = b.container(300, prototype: "test.Deep", kind: 2, inputs: [(301, "Opacity", 0, nil)], count: 3,
                                       cables: [(300, 301, 310, 311)],
                                       tree: [Entry(id: 310, children: [Entry(id: 330, children: [Entry(id: 331)])])])
                b.place(b.patch(310, builtin: 7000, prototype: "test.Outer", name: "Deep Root",
                                inputs: [(311, "Opacity", 0, nil)], outputs: [(312, "Level", 0, nil)], instance: true),
                        in: body.subpatches, at: 0)
                self.slot(&b, 330, "Deep Slot", in: body.subpatches, at: 1)
                return body.patch
            }),
        ], in: file)
        return b.data
    }

    private static func at(_ layer: Layer, _ path: [String]) throws -> Layer {
        try path.reduce(layer) { parent, name in try #require(parent.children.first { $0.name == name }) }
    }

    @Test func aRootThatIsAnInstanceIsExpandedInPlaceForEachCopyAfterReopening() throws {
        let (document, warnings, graph, trace) = try load(instanceRoots())
        let unexpected = ["connection", "definition", "hidden", "hierarchy entry", "no supported view", "not imported", "already inside"]
        #expect(!warnings.contains { warning in unexpected.contains { warning.contains($0) } }, "\(warnings)")
        let items = document.screen.children
        try #require(items.map(\.name) == ["Outer One", "Outer Two", "Deep"])
        let roots = try items.map { item in try #require(document.graph.viewNode(layer: item.id)?.origamiOrigin) }
        #expect(roots.map(\.path) == [[10, 110, 220], [20, 110, 220], [60, 310, 110, 220]])
        let inner = try #require(roots.first?.definition)
        #expect(roots.allSatisfy { $0.definition == inner && $0.localPath == [220] })
        #expect(trace.paths[10] == nil && trace.paths[20] == nil && trace.paths[60] == nil)
        // Each view is Inner's Base under the instance's name: what Outer nests under its root fills
        // Inner's slot, and what is placed under the instance fills Outer's.
        for (item, placed) in zip(items, [["Placed One"], ["Placed Two"], ["Deep Slot"]]) {
            #expect(item.children.map(\.name) == ["B Header", "B Slot"])
            #expect(try Self.at(item, ["B Slot"]).children.map(\.name) == ["A Extra", "A Slot"])
            #expect(try Self.at(item, ["B Slot", "A Slot"]).children.map(\.name) == placed)
            #expect(item.value(.cornerRadius) == .number(8))
        }
        #expect(try Self.at(items[2], ["B Slot", "A Slot", "Deep Slot"]).children.map(\.name) == ["Placed Deep"])
        #expect(!Self.names(items).contains { ["Inner Root", "Deep Root", "Base", "Virtual Sublayer"].contains($0) })
        let copies = try items.flatMap { item in
            try [["B Header"], ["B Slot"], ["B Slot", "A Extra"], ["B Slot", "A Slot"]].map { try Self.at(item, $0).id }
        }
        #expect(Set(copies).count == 12)
        for (id, levels) in [(UInt64(10), 2), (20, 2), (60, 3)] {
            #expect(graph.componentChildren[id]?.count == levels)
            #expect(graph.patches[id]?.reference == nil)
            #expect(trace.components[id] == nil)
        }
        // Each copy of Inner's body is traced under the instances Origami nests it in, and repeats
        // with the one view they all stand in.
        let inputs = trace.paths.filter { $0.value.last == 210 }
        #expect(Set(inputs.values) == [[10, 110, 210], [20, 110, 210], [60, 310, 110, 210]])
        for (id, path) in inputs { #expect(trace.enclosing[id] == [path[0]]) }
        #expect(!trace.skipped.contains { $0.path.contains(210) || $0.path.contains(220) })
        // Every view holds its own copy of Inner's published inputs.
        for item in items {
            let names = document.graph.nodes.filter { $0.kind == PatchKind.componentInput && $0.layerID == item.id }.compactMap(\.name)
            #expect(names.sorted() == ["Opacity", "Scale"])
        }

        // One's own Opacity, Two's wired Source, Deep's through Outer, and Outer's Scale on its root for all.
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let resolved = runtime.resolved.children
        try #require(resolved.map(\.name) == ["Outer One", "Outer Two", "Deep"])
        #expect(resolved.map(\.opacity) == [0.3, 0.6, 0.9])
        #expect(resolved.map(\.scale) == [2, 2, 2])
        #expect(resolved.map(\.instance) == [0, 0, 0])
        // Outer's Level is its root's, which Inner publishes from the Opacity.
        #expect(value(40, in: graph, runtime) == .number(0.3))
        #expect(value(50, in: graph, runtime) == .number(0.6))
        let level = try #require(graph.routedOutputs[20]?[22])
        #expect(runtime.outputValue(level) == .number(0.6))
        let slot = try #require(resolved[1].children.first { $0.name == "B Slot" })
        #expect(slot.children.first { $0.name == "A Slot" }?.children.map(\.name) == ["Placed Two"])
    }

    /// Editing one copy's published inputs after reopening leaves the other copy of the same
    /// definition as it was.
    @Test func aRootInstanceKeepsEachCopysEditsAfterReopening() throws {
        let (imported, _, graph, _) = try load(instanceRoots())
        var document = imported
        let one = try #require(document.screen.children.first { $0.name == "Outer One" }).id
        for index in document.graph.nodes.indices {
            let node = document.graph.nodes[index]
            guard node.kind == PatchKind.componentInput, node.layerID == one else { continue }
            document.graph.nodes[index].inputs["value"] = .number(node.name == "Opacity" ? 0.5 : 3)
        }
        let reopened = try PaperModel.Document.decode(from: document.encoded())
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        let resolved = runtime.resolved.children
        try #require(resolved.map(\.name) == ["Outer One", "Outer Two", "Deep"])
        #expect(resolved.map(\.opacity) == [0.5, 0.6, 0.9])
        #expect(resolved.map(\.scale) == [3, 2, 2])
        #expect(value(40, in: graph, runtime) == .number(0.5))
        #expect(value(50, in: graph, runtime) == .number(0.6))
    }

    /// A chain of single roots that reaches a definition it already expanded for the same view
    /// stops there: Mirror's root is a Mirror, Ping's a Pong whose root is a Ping.
    @Test func aRootChainThatReachesItsOwnComponentStopsWithAWarning() throws {
        var b = Builder()
        let file = b.file()
        let root = b.container(0, prototype: "", kind: 1, count: 2, cables: [], layers: [(10, nil), (20, nil)])
        b.link(b.slot(file, 4), root.patch)
        for (index, (id, name)) in [(UInt64(10), "Mirror"), (20, "Ping")].enumerated() {
            b.place(b.patch(id, builtin: 7000, prototype: "test.\(name)", name: name, inputs: [(id + 1, "Opacity", 0, 0.5)],
                            instance: true), in: root.subpatches, at: index)
        }
        func looped(_ b: inout Builder, _ id: UInt64, _ prototype: String, root next: String) -> Int {
            let body = b.container(id, prototype: prototype, kind: 2, inputs: [(id + 1, "Opacity", 0, nil)], count: 1,
                                   cables: [(id, id + 1, id + 10, id + 11)], layers: [(id + 10, nil)])
            b.place(b.patch(id + 10, builtin: 7000, prototype: next, name: "\(prototype) Root",
                            inputs: [(id + 11, "Opacity", 0, nil)], instance: true), in: body.subpatches, at: 0)
            return body.patch
        }
        b.definitions([
            ("test.Mirror", { looped(&$0, 100, "test.Mirror", root: "test.Mirror") }),
            ("test.Ping", { looped(&$0, 200, "test.Ping", root: "test.Pong") }),
            ("test.Pong", { looped(&$0, 300, "test.Pong", root: "test.Ping") }),
        ], in: file)
        let (document, warnings, graph, trace) = try load(b.data)
        #expect(warnings.filter { $0.contains("already inside") } == ["Mirror", "Ping"].map {
            "The root layer of “\($0)” is an instance of a component it is already inside. That instance was imported with only its own properties."
        })
        #expect(document.screen.children.map(\.name) == ["Mirror", "Ping"])
        #expect(graph.componentChildren[10]?.count == 1)
        #expect(graph.componentChildren[20]?.count == 2)
        // The instance the chain stops at keeps its own properties, with what the bodies wired into them.
        #expect(graph.patches[10]?.prototype == "test.Mirror" && graph.patches[20]?.prototype == "test.Ping")
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.resolved.children.map(\.opacity) == [0.5, 0.5])
        // Origami would still evaluate that body, so an observer lists it as not imported.
        #expect(trace.components[10] == [10, 110])
        #expect(trace.components[20] == [20, 210, 310])
        #expect(trace.skipped.contains { $0.path == [10, 110, 110] })
        #expect(trace.skipped.contains { $0.path == [20, 210, 310, 210] })
    }
}
