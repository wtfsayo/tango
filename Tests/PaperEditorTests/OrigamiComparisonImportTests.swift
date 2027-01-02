import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@Suite struct OrigamiComparisonImportTests {
    private enum Literal {
        case number(Double), size(UInt64, Double, UInt64, Double), vector([Double]), color([Double])
    }
    private typealias Port = (id: UInt64, type: UInt64, literal: Literal?)

    /// Sizes from a cable and from constants, colors, 3D points, sizing modes and a
    /// three-input Greater Than, as COMPARE_EQ and COMPARE_GT store them.
    private static func file(picker: Bool = false) -> Data {
        var b = OrigamiFixture.Builder()
        let file = b.file()
        let root = b.table(11, [9, 10])
        b.link(b.slot(file, 4), root)
        let children = b.vector(picker ? 9 : 7)
        b.link(b.slot(root, 9), children)
        let cables = b.vector(picker ? 4 : 2)
        b.link(b.slot(root, 10), cables)
        func literal(_ value: Literal) -> Int {
            switch value {
            case let .number(n): return OrigamiFixture.numberValue(&b, n)
            case let .size(widthMode, width, heightMode, height):
                return OrigamiFixture.sizeTable(&b, widthMode: widthMode, width: width, heightMode: heightMode, height: height)
            case let .vector(components), let .color(components):
                let color = components.count == 4
                let table = b.table(8, [0, color ? 4 : 3])
                b.number(b.slot(table, 0), color ? 30 : 2, 1)
                for (i, component) in components.enumerated() {
                    b.number(b.slot(table, (color ? 4 : 3) + i), component.bitPattern, 8)
                }
                return table
            }
        }
        func add(_ index: Int, _ id: UInt64, _ builtin: UInt64, _ name: String, inputs: [Port], output: Port) {
            let patch = b.table(7, [0, 1, 4, 5, 6])
            b.link(children + 4 + index * 4, patch)
            b.number(b.slot(patch, 0), id, 8)
            b.number(b.slot(patch, 1), builtin, 2)
            let label = b.string(name)
            b.link(b.slot(patch, 4), label)
            for (slot, ports, tag) in [(5, inputs, UInt64(0)), (6, [output], UInt64(1))] {
                let vector = b.vector(ports.count)
                b.link(b.slot(patch, slot), vector)
                for (i, port) in ports.enumerated() {
                    let table = b.table(5, port.literal == nil ? [0, 1, 3] : [0, 1, 3, 4])
                    b.link(vector + 4 + i * 4, table)
                    b.number(b.slot(table, 0), port.id, 8)
                    b.number(b.slot(table, 1), tag, 8)
                    let info = OrigamiFixture.typeInfo(&b, type: port.type)
                    b.link(b.slot(table, 3), info)
                    if let value = port.literal {
                        let table4 = literal(value)
                        b.link(b.slot(table, 4), table4)
                    }
                }
            }
        }
        let red: Literal = .color([1, 0, 0, 1])
        add(0, 1, 4001, "Measured", inputs: [(11, 17, .size(0, 100, 0, 200))], output: (12, 17, nil))
        add(1, 2, 3000, "Same Size", inputs: [(21, 17, nil), (22, 17, .size(0, 100, 0, 200))], output: (23, 5, nil))
        add(2, 3, 3000, "Taller", inputs: [(31, 17, nil), (32, 17, .size(0, 100, 0, 300))], output: (33, 5, nil))
        add(3, 4, 3000, "All Red", inputs: [(41, 30, red), (42, 30, red), (43, 30, red)], output: (44, 5, nil))
        add(4, 5, 3000, "Same Point", inputs: [(51, 2, .vector([1, 2, 3])), (52, 2, .vector([1, 2, 3.0.nextUp]))], output: (53, 5, nil))
        add(5, 6, 3000, "Auto Width", inputs: [(61, 17, .size(1, 0, 0, 50)), (62, 17, .size(0, 0, 0, 50))], output: (63, 5, nil))
        add(6, 7, 3001, "Descending", inputs: [(71, 0, .number(3)), (72, 0, .number(2)), (73, 0, .number(1))], output: (74, 5, nil))
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (1, 12), to: (2, 21))
        OrigamiFixture.cable(&b, vector: cables, index: 1, from: (1, 12), to: (3, 31))
        if picker {
            add(7, 8, 4001, "Choice", inputs: [(81, 0, .number(0))], output: (82, 0, nil))
            add(8, 9, 4000, "Pick", inputs: [(91, 6, .number(0)), (92, 17, .size(0, 100, 0, 200)),
                                            (93, 17, .size(0, 100, 3, 200))], output: (94, 17, nil))
            OrigamiFixture.cable(&b, vector: cables, index: 2, from: (8, 82), to: (9, 91))
            OrigamiFixture.cable(&b, vector: cables, index: 3, from: (9, 94), to: (1, 11))
        }
        return b.data
    }

    private func results(_ document: PaperModel.Document) throws -> [String: Value?] {
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        var results: [String: Value?] = [:]
        for node in document.graph.nodes where node.kind.hasPrefix("origami") {
            results[node.name ?? ""] = runtime.outputValue(.init(node: node.id, port: "result"))
        }
        return results
    }

    @Test func typedEqualsComparesEveryComponentAfterReopeningAndEditing() throws {
        let imported = try OrigamiImport.load(Self.file())
        var document = try DocumentPackage(fileWrapper: imported.package.fileWrapper()).document
        let kinds = Dictionary(uniqueKeysWithValues: document.graph.nodes.compactMap { node in node.name.map { ($0, node.kind) } })
        #expect(kinds["Same Size"] == "origamiEqualsExactly")
        #expect(kinds["Auto Width"] == "origamiEqualsExactlyDimension")
        #expect(kinds["Descending"] == "origamiGreater")
        #expect(document.graph.nodes.first { $0.name == "All Red" }?.inputCount == 3)
        // The cabled size reaches both comparisons whole; only the height differs.
        #expect(try results(document) == ["Same Size": .bool(true), "Taller": .bool(false), "All Red": .bool(true),
                                          "Same Point": .bool(true), "Auto Width": .bool(false), "Descending": .bool(true)])

        func edit(_ name: String, _ change: (inout PatchNode) -> Void) throws {
            let index = try #require(document.graph.nodes.firstIndex { $0.name == name })
            change(&document.graph.nodes[index])
        }
        try edit("Taller") { $0.inputs["value1"] = .size(.init(width: 100, height: 200)) }
        try edit("Same Size") { $0.inputs["value1"] = .size(.init(width: 101, height: 200)) }
        try edit("Auto Width") { $0.inputs["modes"] = .array([.array([.number(0), .number(0)]), .array([.number(0), .number(0)])]) }
        try edit("All Red") { $0.inputs["value2"] = .color(.init(red: 1, green: 0, blue: 0, alpha: 0.5)) }
        try edit("Descending") {
            $0.inputCount = 4
            $0.inputs["value3"] = .number(5)
        }
        #expect(try results(document) == ["Same Size": .bool(false), "Taller": .bool(true), "All Red": .bool(false),
                                          "Same Point": .bool(true), "Auto Width": .bool(true), "Descending": .bool(false)])
    }

    @MainActor @Test func pickerChangesOnlyHeightModeThroughBindingAfterReopen() throws {
        let imported = try OrigamiImport.load(Self.file(picker: true))
        #expect(!imported.warnings.contains { $0.contains("sizing mode") || $0.contains("omitted") }, "\(imported.warnings)")
        let store = DocumentStore(package: try DocumentPackage(fileWrapper: imported.package.fileWrapper()))
        let choice = try #require(store.document.graph.nodes.first { $0.name == "Choice" })
        let same = try #require(store.document.graph.nodes.first { $0.name == "Same Size" })
        let runtime = Runtime(document: store.document)
        for index in [0, 1, 0] {
            store.setLiteral(.number(Double(index)), node: choice.id, port: "value")
            runtime.update(document: try PaperModel.Document.decode(from: store.document.encoded()))
            runtime.tick(dt: 1 / 60)
            #expect(runtime.inputValues(.init(node: same.id, port: "value0")) == [.size(.init(width: 100, height: 200))])
            #expect(runtime.outputValue(.init(node: same.id, port: "result")) == .bool(index == 0))
        }
    }

    @Test func numericEqualityIsExactAndIndexOrderingUsesWholeNumbers() throws {
        typealias SourcePort = OrigamiGraph.SourcePort
        var source = OrigamiGraph(data: Data(), assets: [:])
        source.patchOrder = [1, 2]
        source.patches[1] = .init(builtin: 3000, prototype: "builtin.compare.eq", name: "",
            inputs: [SourcePort(id: 11, name: "", type: 0), SourcePort(id: 12, name: "", type: 0)], outputs: [SourcePort(id: 13, name: "", type: 5, tag: 1)])
        source.patches[2] = .init(builtin: 3002, prototype: "builtin.compare.lt", name: "",
            inputs: [SourcePort(id: 21, name: "", type: 6), SourcePort(id: 22, name: "", type: 6)], outputs: [SourcePort(id: 23, name: "", type: 5, tag: 1)])
        source.values = [11: .number(2), 12: .number(2.0.nextUp), 21: .number(2), 22: .number(2.7)]
        try source.createNodes()
        let equal = try #require(source.nodes[1])
        let less = try #require(source.nodes[2])
        let document = PaperModel.Document(graph: Graph(nodes: [equal, less]))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: equal.id, port: "result")) == .bool(false))
        #expect(runtime.outputValue(.init(node: less.id, port: "result")) == .bool(false))
    }
}
