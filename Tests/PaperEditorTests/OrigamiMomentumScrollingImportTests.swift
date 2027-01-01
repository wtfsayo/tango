import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Momentum Scrolling Engine (builtin 4010) imports as the editable
/// `origamiMomentumScrolling`, not as Tango's own Momentum, its ports matched by the tags of
/// MomentumScrollingPatch.h. Expected numbers come from MomentumScrollingPatch.cpp's evaluate
/// compiled as C++ with clang's defaults and run at 60 frames a second.
@Suite struct OrigamiMomentumScrollingImportTests {
    private static let frame = 1.0 / 60

    fileprivate struct PortEntry {
        var id: UInt64, tag: UInt64, name: String, type: UInt64
        var value: Value? = nil
    }

    /// A Value patch (a boolean) cabled into Sample Value, a Momentum Scrolling Engine whose
    /// inputs are stored in the order Origami lists them (not tag order), and an Add that reads
    /// its unnamed output.
    private static func document() -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file()
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let list = b.vector(3)
        b.link(b.slot(graph, 9), list)
        b.momentumPatch(in: list, at: 0, id: 1, builtin: 4001, prototype: "builtin.value", name: "Touching",
                        inputs: [PortEntry(id: 2, tag: 1, name: "", type: 5, value: .bool(false))],
                        outputs: [PortEntry(id: 3, tag: 100, name: "", type: 5)])
        b.momentumPatch(in: list, at: 1, id: 10, builtin: 4010, prototype: "builtin.momentumScrolling", name: "Momentum Scrolling",
                        inputs: [PortEntry(id: 11, tag: 1, name: "Sample Value", type: 5, value: .bool(false)),
                                 PortEntry(id: 12, tag: 2, name: "Value", type: 0, value: .number(0)),
                                 PortEntry(id: 15, tag: 5, name: "Scrolling Friction", type: 0, value: .number(4)),
                                 PortEntry(id: 16, tag: 6, name: "Rubber Band Friction", type: 0, value: .number(8)),
                                 PortEntry(id: 13, tag: 3, name: "Start Boundary", type: 0, value: .number(-500)),
                                 PortEntry(id: 14, tag: 4, name: "End Boundary", type: 0, value: .number(0)),
                                 PortEntry(id: 17, tag: 7, name: "Rubber Band Tension", type: 0, value: .number(100)),
                                 PortEntry(id: 18, tag: 8, name: "Stick To Boundaries", type: 5, value: .bool(false))],
                        outputs: [PortEntry(id: 19, tag: 100, name: "", type: 0)])
        b.momentumPatch(in: list, at: 2, id: 20, builtin: 1000, prototype: "builtin.add", name: "Offset",
                        inputs: [PortEntry(id: 21, tag: 1, name: "", type: 0, value: .number(0)),
                                 PortEntry(id: 22, tag: 2, name: "", type: 0, value: .number(0.5))],
                        outputs: [PortEntry(id: 23, tag: 100, name: "", type: 0)])
        let cables = b.vector(2)
        b.link(b.slot(graph, 10), cables)
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (1, 3), to: (10, 11))
        OrigamiFixture.cable(&b, vector: cables, index: 1, from: (10, 19), to: (20, 21))
        return b.data
    }

    @Test func importedEngineSavesReopensAndRunsAsOrigamiWhileEdited() throws {
        let result = try OrigamiImport.load(Self.document())
        #expect(!result.warnings.contains { $0.contains("not supported") || $0.contains("unsupported") || $0.contains("omitted") })
        // Saved as a .tango package and opened again, it is the same editable patch.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).tango")
        try result.package.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var document = try DocumentPackage(contentsOf: url).document
        #expect(!document.graph.nodes.contains { $0.kind == "momentum" })
        let engine = try #require(document.graph.nodes.first { $0.kind == "origamiMomentumScrolling" })
        let touching = try #require(document.graph.nodes.first { $0.kind == "value" })
        let offset = try #require(document.graph.nodes.first { $0.kind == "add" })
        #expect(engine.name == "Momentum Scrolling")
        #expect(engine.inputs["start"] == .number(-500) && engine.inputs["end"] == .number(0))
        #expect(engine.inputs["scrollingFriction"] == .number(4) && engine.inputs["rubberBandFriction"] == .number(8))
        #expect(engine.inputs["tension"] == .number(100) && engine.inputs["stick"] == .bool(false))
        #expect(document.graph.connections.contains {
            $0.from == PortRef(node: touching.id, port: "value") && $0.to == PortRef(node: engine.id, port: "sample")
        })
        #expect(document.graph.connections.contains {
            $0.from == PortRef(node: engine.id, port: "value") && $0.to == PortRef(node: offset.id, port: "a")
        })

        let runtime = Runtime(document: document)
        func read() -> Double? { runtime.outputValue(.init(node: engine.id, port: "value"))?.numberValue }
        func set(_ node: NodeID, _ port: String, _ value: Value) {
            document.graph.update(node) { $0.inputs[port] = value }
            runtime.update(document: document)
        }
        // The first frame starts at End Boundary.
        runtime.tick(dt: Self.frame)
        #expect(read() == 0)
        // A drag past the end follows the finger without resistance.
        set(touching.id, "value", .bool(true))
        for value in [0.0, 20, 50] {
            set(engine.id, "value", .number(value))
            #expect(runtime.tick(dt: Self.frame))
            #expect(read() == value)
        }
        // Released, it carries on at the measured speed, then the End spring turns it around.
        set(touching.id, "value", .bool(false))
        runtime.tick(dt: Self.frame)
        #expect(read() == 74.28286036011076)
        #expect(runtime.outputValue(.init(node: offset.id, port: "result")) == .number(74.28286036011076 + 0.5))
        for _ in 0..<5 { runtime.tick(dt: Self.frame) }
        #expect(read() == 131.52600508234073)
        // Sticking, switched on mid-flight, keeps it on the spring once back inside.
        set(engine.id, "stick", .bool(true))
        for _ in 0..<13 { runtime.tick(dt: Self.frame) }
        #expect(read() == -0.71548878440116048)
        runtime.tick(dt: Self.frame)
        #expect(read() == -9.4981908930722057)
        #expect(runtime.settle(within: 10))
        #expect(read() == 9.0351353156519795e-06)
        // An edit evaluates it again, and now it sits exactly on the boundary.
        set(engine.id, "scrollingFriction", .number(5))
        #expect(!runtime.tick(dt: Self.frame))
        #expect(read() == 0)
    }

    @Test func portsFollowTagsThenNamesAndTheUnnamedOutputIsTheValue() throws {
        typealias Port = OrigamiGraph.SourcePort
        var graph = OrigamiGraph(data: Data(), assets: [:])
        // Tags decide even when the names are missing; without tags, the names do.
        graph.patches = [
            1: .init(builtin: 4010, prototype: "builtin.momentumScrolling", name: "",
                     inputs: (UInt64(1)...8).map { Port(id: 10 + $0, name: "", type: $0 == 1 || $0 == 8 ? 5 : 0, tag: $0) },
                     outputs: [Port(id: 19, name: "", type: 0, tag: 100)]),
            2: .init(builtin: 4010, prototype: "builtin.momentumScrolling", name: "Scroller",
                     inputs: ["Sample Value", "Value", "Scrolling Friction", "Rubber Band Friction", "Start Boundary",
                              "End Boundary", "Rubber Band Tension", "Stick To Boundaries"].enumerated().map {
                                  Port(id: 21 + UInt64($0.offset), name: $0.element, type: 0)
                              },
                     outputs: [Port(id: 29, name: "", type: 0)]),
        ]
        graph.patchOrder = [1, 2]
        graph.values = [13: .number(-300), 26: .number(-80), 28: .number(1)]
        try graph.createNodes()
        #expect(graph.nodes[1]?.kind == "origamiMomentumScrolling" && graph.nodes[2]?.kind == "origamiMomentumScrolling")
        #expect(graph.ports[1] == [11: "sample", 12: "value", 13: "start", 14: "end", 15: "scrollingFriction",
                                   16: "rubberBandFriction", 17: "tension", 18: "stick", 19: "value"])
        #expect(graph.ports[2] == [21: "sample", 22: "value", 23: "scrollingFriction", 24: "rubberBandFriction",
                                   25: "start", 26: "end", 27: "tension", 28: "stick", 29: "value"])
        #expect(graph.nodes[1]?.inputs == ["start": .number(-300)])
        // Origami reads a number on a boolean port as on when it is not zero.
        #expect(graph.nodes[2]?.name == "Scroller" && graph.nodes[2]?.inputs == ["end": .number(-80), "stick": .bool(true)])
        #expect(!graph.warnings.contains { $0.contains("not supported") })
    }
}

private extension OrigamiFixture.Builder {
    mutating func momentumPort(_ entry: OrigamiMomentumScrollingImportTests.PortEntry) -> Int {
        let port = table(5, entry.value == nil ? [0, 1, 2, 3] : [0, 1, 2, 3, 4])
        number(slot(port, 0), entry.id, 8)
        number(slot(port, 1), entry.tag, 8)
        let name = string(entry.name)
        link(slot(port, 2), name)
        let info = table(2, [0, 1])
        link(slot(port, 3), info)
        number(slot(info, 0), entry.type, 1)
        switch entry.value {
        case let .number(value)?:
            let literal = table(2, [0, 1])
            link(slot(port, 4), literal)
            number(slot(literal, 1), value.bitPattern, 8)
        case let .bool(on)?:
            // A BOOLEAN ValueF keeps its flag in field 6.
            let literal = table(7, [0, 6])
            link(slot(port, 4), literal)
            number(slot(literal, 0), 5, 1)
            number(slot(literal, 6), on ? 1 : 0, 1)
        default:
            break
        }
        return port
    }

    mutating func momentumPatch(in list: Int, at index: Int, id: UInt64, builtin: UInt64, prototype: String, name: String,
                                inputs: [OrigamiMomentumScrollingImportTests.PortEntry],
                                outputs: [OrigamiMomentumScrollingImportTests.PortEntry]) {
        let patch = table(11, [0, 1, 2, 4, 5, 6])
        link(list + 4 + index * 4, patch)
        number(slot(patch, 0), id, 8)
        number(slot(patch, 1), builtin, 2)
        let prototypeName = string(prototype)
        link(slot(patch, 2), prototypeName)
        let patchName = string(name)
        link(slot(patch, 4), patchName)
        for (field, ports) in [(5, inputs), (6, outputs)] {
            let rows = vector(ports.count)
            link(slot(patch, field), rows)
            for (row, entry) in ports.enumerated() {
                let written = momentumPort(entry)
                link(rows + 4 + row * 4, written)
            }
        }
    }
}
