import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@Suite struct OrigamiArithmeticImportTests {
    @Test func colorVariantKeepsANumericFactorAndAlphaAfterEditing() throws {
        var document = try OrigamiImport.load(Self.fixture(), sourceProfile: .sRGB).package.document
        let index = try #require(document.graph.nodes.firstIndex { $0.kind == "origamiMultiply" })
        let result = PortRef(node: document.graph.nodes[index].id, port: "result")
        let before = Runtime(document: document)
        before.tick(dt: 0)
        #expect(before.outputValue(result) == .color(.init(red: 0.125, green: 0.25, blue: 0.5, alpha: 0.375)))
        document.graph.nodes[index].inputs["value1"] = .number(2)
        before.update(document: document)
        before.tick(dt: 0)
        #expect(before.outputValue(result) == .color(.init(red: 0.5, green: 1, blue: 2, alpha: 1.5)))
        document = try PaperModel.Document.decode(from: document.encoded())
        let node = try #require(document.graph.node(result.node))
        let ports = PatchRegistry.standard.ports(for: node)
        #expect(ports.inputs.map(\.type) == [.color, .number])
        #expect(ports.outputs.first?.type == .color)
        let after = Runtime(document: document)
        after.tick(dt: 0)
        #expect(after.outputValue(result) == .color(.init(red: 0.5, green: 1, blue: 2, alpha: 1.5)))
    }

    @Test func legacyColorInputsWriteRawSourceComponentsToAnUnsubtypedResult() throws {
        let document = try OrigamiImport.load(Self.fixture(legacy: true)).package.document
        let node = try #require(document.graph.nodes.first { $0.kind == "origamiMultiply" })
        let ports = PatchRegistry.standard.ports(for: node)
        #expect(ports.inputs.map(\.type) == [.color, .color])
        #expect(ports.outputs.first?.type == .array)
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: node.id, port: "result")) == .array([.number(0.125), .number(0.125), .number(1), .number(0.375)]))
    }

    @Test func unmarkedMathUsesLastInputWidthAndCleansEachDivision() throws {
        typealias Port = OrigamiGraph.SourcePort
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1, 2, 3]
        let a = Port(id: 1, name: "A", defaultValue: .array([.number(24), .number(8), .number(18), .number(6)]), type: 3)
        let b = Port(id: 2, name: "B", defaultValue: .array([.number(2), .number(0), .number(3), .number(2)]), type: 3)
        let c = Port(id: 3, name: "C", defaultValue: .array([.number(3), .number(4), .number(2)]), type: 2)
        let output = Port(id: 4, name: "Product", type: 3, tag: 1)
        graph.patches[1] = .init(builtin: 1003, prototype: "builtin.math.div", name: "", inputs: [a, b, c], outputs: [output])
        var marked = output
        marked.isVariant = true
        graph.patches[2] = .init(builtin: 1001, prototype: "builtin.math.sub", name: "", inputs: [a, b, c], outputs: [marked])
        graph.patches[3] = .init(builtin: 1001, prototype: "builtin.math.sub", name: "", inputs: [a, b, c], outputs: [output])
        try graph.createNodes()
        let divide = try #require(graph.nodes[1]), subtract = try #require(graph.nodes[2]), unmarked = try #require(graph.nodes[3])
        let runtime = Runtime(document: PaperModel.Document(graph: Graph(nodes: [divide, subtract, unmarked])))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: divide.id, port: "result")) == .array([.number(4), .number(0), .number(3), .number(0)]))
        #expect(runtime.outputValue(.init(node: subtract.id, port: "result")) == .array([.number(19), .number(4), .number(13), .number(4)]))
        #expect(runtime.outputValue(.init(node: unmarked.id, port: "result")) == .array([.number(19), .number(4), .number(13), .number(0)]))
    }

    /// origami.GridLayout divides Index by Columns as Integers for the row: Index 5 in four
    /// columns is row 1, not 1.25. Integer operands drop their fractions first, and each
    /// quotient truncates toward zero, as math_operators.h's div_op does.
    @Test func integerMathTruncatesOperandsAndQuotients() throws {
        typealias Port = OrigamiGraph.SourcePort
        func port(_ id: UInt64, _ value: Double? = nil) -> Port {
            Port(id: id, name: "", defaultValue: value.map(Value.number), type: 6)
        }
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1, 2, 3]
        graph.patches[1] = .init(builtin: 1003, prototype: "builtin.math.div", name: "Row",
                                 inputs: [port(11, 5), port(12, 4)], outputs: [port(13)])
        graph.patches[2] = .init(builtin: 1003, prototype: "builtin.math.div", name: "",
                                 inputs: [port(21, -7), port(22, 2)], outputs: [port(23)])
        graph.patches[3] = .init(builtin: 1001, prototype: "builtin.math.sub", name: "",
                                 inputs: [port(31, 10.8), port(32, 2.5), port(33, 3)], outputs: [port(34)])
        try graph.createNodes()
        let row = try #require(graph.nodes[1]), negative = try #require(graph.nodes[2]), difference = try #require(graph.nodes[3])
        #expect([row.kind, negative.kind, difference.kind] == ["origamiDivide", "origamiDivide", "origamiSubtract"])
        let document = try PaperModel.Document.decode(from: PaperModel.Document(graph: Graph(nodes: [row, negative, difference])).encoded())
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: row.id, port: "result")) == .number(1))
        #expect(runtime.outputValue(.init(node: negative.id, port: "result")) == .number(-3))
        #expect(runtime.outputValue(.init(node: difference.id, port: "result")) == .number(5))
    }

    private static func fixture(legacy: Bool = false) -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file(), graph = b.table(10, [9]), nodes = b.vector(1), patch = b.table(7, [0, 1, 2, 5, 6])
        b.link(b.slot(root, 4), graph)
        b.link(b.slot(graph, 9), nodes)
        b.link(nodes + 4, patch)
        b.number(b.slot(patch, 0), 1, 8)
        b.number(b.slot(patch, 1), 1002, 2)
        let prototype = b.string("builtin.math.mul")
        b.link(b.slot(patch, 2), prototype)
        let inputs = b.vector(2), outputs = b.vector(1)
        b.link(b.slot(patch, 5), inputs)
        b.link(b.slot(patch, 6), outputs)
        for i in 0...2 {
            let marked = i == 0 && !legacy
            let p = b.table(6, i == 2 ? [0, 1, 3] : marked ? [0, 3, 4, 5] : [0, 3, 4])
            b.link(i == 2 ? outputs + 4 : inputs + 4 * (i + 1), p)
            b.number(b.slot(p, 0), UInt64(i + 11), 8)
            let info = OrigamiFixture.typeInfo(&b, type: legacy ? 3 : i == 1 ? 0 : 30, subtype: legacy && i != 2 ? 4 : 0)
            b.link(b.slot(p, 3), info)
            if i == 2 { b.number(b.slot(p, 1), 1, 8); continue }
            if i == 1 && !legacy {
                let value = OrigamiFixture.numberValue(&b, 0.5)
                b.link(b.slot(p, 4), value)
            } else {
                let value = b.table(8, [0, 4])
                b.link(b.slot(p, 4), value)
                b.number(b.slot(value, 0), 3, 1)
                let channels = i == 0 ? [0.25, 0.5, 1, 0.75] : [0.5, 0.25, 1, 0.5]
                for (j, n) in channels.enumerated() { b.number(b.slot(value, 4 + j), n.bitPattern, 8) }
            }
            if marked {
                let editor = b.table(2, [1]), entries = b.vector(1), entry = b.table(2, [0, 1])
                b.link(b.slot(p, 5), editor)
                b.link(b.slot(editor, 1), entries)
                b.link(entries + 4, entry)
                let key = b.string("isVariant"), flag = b.table(8, [0, 7])
                b.link(b.slot(entry, 0), key)
                b.link(b.slot(entry, 1), flag)
                b.number(b.slot(flag, 0), 8, 1)
                b.number(b.slot(flag, 7), 1, 1)
            }
        }
        return b.data
    }
}
