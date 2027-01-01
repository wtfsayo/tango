import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Cubic Bezier Curve (builtin 4025) and Cubic Bezier Animation (4026) import as
/// editable patches, matched by port tag (Engine/builtins/bezier_curve.h). Expected numbers
/// come from bezier_curve.cpp's evaluate loops compiled as C++ and run at 60 frames a second.
@Suite struct OrigamiBezierImportTests {
    private static let frame = 1.0 / 60
    private static let handle = Double(Float(0.17))

    /// The FlatBuffer shapes an ORGM graph needs, written front to back so every offset
    /// points forward.
    private struct Buffer {
        var data = Data([0, 0, 0, 0, 79, 82, 71, 77])

        struct Port {
            var id: UInt64, tag: UInt64, name: String, type: UInt64
            var value: Double?
        }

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

        mutating func port(_ spec: Port) -> Int {
            let port = table(5, spec.value == nil ? [0, 1, 2, 3] : [0, 1, 2, 3, 4])
            number(slot(port, 0), spec.id, 8)
            number(slot(port, 1), spec.tag, 8)
            let name = string(spec.name)
            link(slot(port, 2), name)
            let info = table(2, [0, 1])
            link(slot(port, 3), info)
            number(slot(info, 0), spec.type, 1)
            if let value = spec.value {
                let literal = table(2, [0, 1])
                link(slot(port, 4), literal)
                number(slot(literal, 1), value.bitPattern, 8)
            }
            return port
        }

        mutating func patch(in list: Int, at index: Int, id: UInt64, builtin: UInt64, prototype: String, name: String,
                            inputs: [Port], outputs: [Port]) {
            let patch = table(11, [0, 1, 2, 4, 5, 6])
            link(list + 4 + index * 4, patch)
            number(slot(patch, 0), id, 8)
            number(slot(patch, 1), builtin, 2)
            let prototypeName = string(prototype)
            link(slot(patch, 2), prototypeName)
            let patchName = string(name)
            link(slot(patch, 4), patchName)
            for (field, ports) in [(5, inputs), (6, outputs)] {
                let rows = self.vector(ports.count)
                link(slot(patch, field), rows)
                for (row, spec) in ports.enumerated() {
                    let written = self.port(spec)
                    link(rows + 4 + row * 4, written)
                }
            }
        }
    }

    /// A Cubic Bezier Animation whose unnamed Progress output is cabled into a Cubic Bezier
    /// Curve. The curve's inputs are stored out of tag order and two of its handles were
    /// edited to values of other types: a point (its X counts) and a boolean.
    private static func document() -> Data {
        var b = Buffer()
        let root = b.table(5, [1, 3, 4])
        b.number(0, UInt64(root), 4)
        b.number(b.slot(root, 1), 132, 4)
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let list = b.vector(2)
        b.link(b.slot(graph, 9), list)
        b.patch(in: list, at: 0, id: 1, builtin: 4026, prototype: "builtin.cubicAnimation", name: "Cubic Bezier Animation",
                inputs: [.init(id: 11, tag: 1, name: "Number", type: 0, value: 0.5),
                         .init(id: 12, tag: 2, name: "Duration", type: 0, value: 0.4),
                         .init(id: 13, tag: 10, name: "", type: 0, value: handle), .init(id: 14, tag: 11, name: "", type: 0, value: handle),
                         .init(id: 15, tag: 12, name: "", type: 0, value: 0), .init(id: 16, tag: 13, name: "", type: 0, value: 1)],
                outputs: [.init(id: 17, tag: 100, name: "", type: 0), .init(id: 18, tag: 101, name: "Path", type: 1)])
        b.patch(in: list, at: 1, id: 2, builtin: 4025, prototype: "builtin.cubicBezier", name: "Cubic Bezier Curve",
                inputs: [.init(id: 25, tag: 13, name: "", type: 0, value: 1), .init(id: 21, tag: 1, name: "Progress", type: 0, value: 0),
                         .init(id: 22, tag: 10, name: "", type: 0, value: handle), .init(id: 23, tag: 11, name: "", type: 0, value: handle),
                         .init(id: 24, tag: 12, name: "", type: 0, value: 0.2)],
                outputs: [.init(id: 26, tag: 100, name: "Progress", type: 0), .init(id: 27, tag: 101, name: "2D Progress", type: 1)])
        let cables = b.vector(1)
        b.link(b.slot(graph, 10), cables)
        let cable = b.table(4, [0, 1, 2, 3])
        b.link(cables + 4, cable)
        for (index, value) in [UInt64(1), 17, 2, 21].enumerated() { b.number(b.slot(cable, index), value, 8) }
        let map = b.table(1, [0])
        b.link(b.slot(root, 3), map)
        let entries = b.vector(2)
        b.link(b.slot(map, 0), entries)
        let pointEntry = b.table(2, [0, 1])
        b.link(entries + 4, pointEntry)
        b.number(b.slot(pointEntry, 0), 22, 8)
        let point = b.table(4, [0, 2])
        b.link(b.slot(pointEntry, 1), point)
        b.number(b.slot(point, 0), 1, 1)
        b.number(b.slot(point, 2), Double(0.4).bitPattern, 8)
        b.number(b.slot(point, 2) + 8, Double(9).bitPattern, 8)
        let boolEntry = b.table(2, [0, 1])
        b.link(entries + 8, boolEntry)
        b.number(b.slot(boolEntry, 0), 23, 8)
        let flag = b.table(7, [0, 6])
        b.link(b.slot(boolEntry, 1), flag)
        b.number(b.slot(flag, 0), 5, 1)
        return b.data
    }

    @Test func importedCurveAndAnimationReopenAndRunAsOrigami() throws {
        let result = try OrigamiImport.load(Self.document())
        #expect(!result.warnings.contains { $0.contains("not supported") || $0.contains("unsupported") })
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let animation = try #require(document.graph.nodes.first { $0.kind == "origamiCubicBezierAnimation" })
        let curve = try #require(document.graph.nodes.first { $0.kind == "origamiCubicBezier" })
        #expect(animation.inputs == ["value": .number(0.5), "duration": .number(0.4), "x1": .number(Self.handle),
                                     "y1": .number(Self.handle), "x2": .number(0), "y2": .number(1)])
        #expect(curve.inputs == ["progress": .number(0), "x1": .number(0.4), "y1": .number(0), "x2": .number(0.2), "y2": .number(1)])
        #expect(document.graph.connections.contains {
            $0.from == PortRef(node: animation.id, port: "value") && $0.to == PortRef(node: curve.id, port: "progress")
        })

        let runtime = Runtime(document: document)
        func read() -> [Value?] {
            [runtime.outputValue(.init(node: animation.id, port: "value")), runtime.outputValue(.init(node: animation.id, port: "path")),
             runtime.outputValue(.init(node: curve.id, port: "progress")), runtime.outputValue(.init(node: curve.id, port: "point"))]
        }
        // The first frame the animation jumps to its number; the curve reads it the same frame.
        runtime.tick(dt: Self.frame)
        #expect(read() == [.number(0.5), .point(.init(x: 0.5, y: 0.5)),
                           .number(0.77556101520077192), .point(.init(x: 0.35000000000000003, y: 0.5))])
        // The imported patch stays editable: a new number eases from where it was.
        document.graph.update(animation.id) { $0.inputs["value"] = .number(1) }
        runtime.update(document: document)
        #expect(runtime.tick(dt: Self.frame))
        #expect(read() == [.number(0.50000048637750805), .point(.init(x: 0.5, y: 0.5)),
                           .number(0.77556101520077192), .point(.init(x: 0.35000029182664677, y: 0.50000072956626207))])
        runtime.tick(dt: Self.frame)
        #expect(read() == [.number(0.53387164230748618), .point(.init(x: 0.5097941985980099, y: 0.51228985832023211)),
                           .number(0.81501117880865226), .point(.init(x: 0.37107353513034141, y: 0.55072974239337191))])
    }

    @Test func portsWithoutTagsFollowOrigamisOrderAndTextHandlesKeepTheDefault() throws {
        typealias Port = OrigamiGraph.SourcePort
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [
            1: .init(builtin: 4025, prototype: "builtin.cubicBezier", name: "",
                     inputs: [Port(id: 11, name: "Progress", type: 0), Port(id: 12, name: "", type: 0), Port(id: 13, name: "", type: 0),
                              Port(id: 14, name: "", type: 0), Port(id: 15, name: "", type: 0)],
                     outputs: [Port(id: 16, name: "Progress", type: 0), Port(id: 17, name: "2D Progress", type: 1)]),
            2: .init(builtin: 4026, prototype: "builtin.cubicAnimation", name: "Ease",
                     inputs: [Port(id: 21, name: "Number", type: 0), Port(id: 22, name: "Duration", type: 0),
                              Port(id: 23, name: "", type: 0)],
                     outputs: [Port(id: 24, name: "", type: 0), Port(id: 25, name: "Path", type: 1)]),
        ]
        graph.patchOrder = [1, 2]
        graph.values = [12: .number(0.25), 14: .size(.init(width: 0.75, height: 3)), 23: .text("fast")]
        try graph.createNodes()
        try graph.prepareBezier()
        #expect(graph.ports[1] == [11: "progress", 12: "x1", 13: "y1", 14: "x2", 15: "y2", 16: "progress", 17: "point"])
        #expect(graph.ports[2] == [21: "value", 22: "duration", 23: "x1", 24: "value", 25: "path"])
        #expect(graph.nodes[1]?.inputs == ["x1": .number(0.25), "x2": .number(0.75)])
        #expect(graph.nodes[2]?.name == "Ease" && graph.nodes[2]?.inputs["x1"] == nil)
        #expect(graph.warnings.contains { $0.contains("“Ease” has an unsupported x1 value") })
        #expect(!graph.warnings.contains { $0.contains("not supported") })
    }
}
