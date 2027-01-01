import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@Suite struct OrigamiScalarSignalsImportTests {
    @Test func scalarNetworkRunsThroughImportedCablesAfterPackageReopen() throws {
        var b = OrigamiFixture.Builder()
        let file = b.file()
        let root = b.table(11, [9, 10])
        b.link(b.slot(file, 4), root)
        let children = b.vector(9)
        b.link(b.slot(root, 9), children)
        let cables = b.vector(6)
        b.link(b.slot(root, 10), cables)
        typealias Port = (id: UInt64, tag: UInt64, type: UInt64, value: Value?)
        func add(_ id: UInt64, _ builtin: UInt64, inputs: [Port], outputs: [Port]) {
            let patch = b.table(7, [0, 1, 5, 6])
            b.link(children + Int(id) * 4, patch)
            b.number(b.slot(patch, 0), id, 8)
            b.number(b.slot(patch, 1), builtin, 2)
            for (slot, ports) in [(5, inputs), (6, outputs)] {
                let vector = b.vector(ports.count)
                b.link(b.slot(patch, slot), vector)
                for (index, port) in ports.enumerated() {
                    let table = b.table(5, port.value == nil ? [0, 1, 3] : [0, 1, 3, 4])
                    b.link(vector + 4 + index * 4, table)
                    b.number(b.slot(table, 0), port.id, 8)
                    b.number(b.slot(table, 1), port.tag, 8)
                    let info = OrigamiFixture.typeInfo(&b, type: port.type)
                    b.link(b.slot(table, 3), info)
                    guard let value = port.value else { continue }
                    let literal: Int
                    switch value {
                    case let .text(text):
                        literal = b.table(9, [0, 8])
                        b.number(b.slot(literal, 0), 11, 1)
                        let string = b.string(text)
                        b.link(b.slot(literal, 8), string)
                    case let .array(components):
                        literal = b.table(6, [0, 3])
                        b.number(b.slot(literal, 0), 2, 1)
                        for (i, component) in components.enumerated() {
                            b.number(b.slot(literal, 3 + i), component.numberValue.bitPattern, 8)
                        }
                    default: literal = OrigamiFixture.numberValue(&b, value.numberValue)
                    }
                    b.link(b.slot(table, 4), literal)
                }
            }
        }
        add(1, 10008, inputs: [(11, 0, 0, .number(2)), (12, 0, 0, .number(3)), (13, 0, 0, .number(4))], outputs: [(14, 0, 0, nil)])
        add(2, 1015, inputs: [(21, 0, 0, nil), (22, 0, 0, .number(3)), (23, 0, 0, .number(2))], outputs: [(24, 1, 0, nil)])
        add(3, 1016, inputs: [(31, 0, 0, nil)], outputs: [(32, 1, 0, nil)])
        add(4, 4037, inputs: [(41, 10, 0, nil), (42, 0, 0, .number(8)), (43, 0, 0, .number(27)), (44, 0, 0, .number(27))],
            outputs: [(45, 100, 5, nil), (46, 101, 6, nil)])
        add(5, 4024, inputs: [(51, 10, 0, nil), (52, 0, 0, .number(8)), (53, 0, 0, .number(27))],
            outputs: [(54, 101, 6, nil), (55, 100, 5, nil)])
        add(6, 4019, inputs: [(61, 1, 0, nil), (62, 2, 11, .text("Idle")), (63, 3, 11, .text("Selected"))], outputs: [(64, 100, 11, nil)])
        add(7, 1011, inputs: [(71, 0, 2, .array([.number(2), .number(3), .number(6)]))], outputs: [(72, 1, 0, nil)])
        add(8, 1013, inputs: [(81, 11, 0, .number(-90))], outputs: [(82, 101, 0, nil)])
        add(9, 1014, inputs: [(91, 11, 0, nil)], outputs: [(92, 101, 0, nil)])
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (1, 14), to: (2, 21))
        OrigamiFixture.cable(&b, vector: cables, index: 1, from: (2, 24), to: (3, 31))
        OrigamiFixture.cable(&b, vector: cables, index: 2, from: (3, 32), to: (4, 41))
        OrigamiFixture.cable(&b, vector: cables, index: 3, from: (3, 32), to: (5, 51))
        OrigamiFixture.cable(&b, vector: cables, index: 4, from: (4, 45), to: (6, 61))
        OrigamiFixture.cable(&b, vector: cables, index: 5, from: (7, 72), to: (9, 91))

        let imported = try OrigamiImport.load(b.data)
        let package = try DocumentPackage(fileWrapper: imported.package.fileWrapper())
        let runtime = Runtime(document: package.document)
        runtime.tick(dt: 0)
        func values(_ kind: String, _ output: String) throws -> [Value] {
            let node = try #require(package.document.graph.nodes.first { $0.kind == kind })
            return runtime.outputValues(.init(node: node.id, port: output))
        }
        #expect(try values("origamiPower", "result") == [.number(64), .number(729), .number(4096)])
        #expect(try values("origamiSquareRoot", "result") == [.number(8), .number(27), .number(64)])
        #expect(try values("origamiOptionEquals", "option") == [.number(0), .number(1), .number(-1)])
        #expect(try values("origamiOptionEqualsLegacy", "option") == [.number(0), .number(1), .number(2)])
        #expect(try values("origamiCombinerBasic", "value") == [.text("Selected"), .text("Selected"), .text("Idle")])
        #expect(try values("origamiLength", "length") == [.number(7)])
        #expect(try values("origamiSine", "sine") == [.number(-1)])
        let cosines = try values("origamiCosine", "cosine")
        let cosine = try #require(cosines.first)
        #expect(abs(cosine.numberValue - 0.992546151641322) < 1e-14)
    }

    /// origami.GridLayout divides what its Width leaves after the padding by Columns as Floats,
    /// 361 ÷ 4 = 90.25, and hands it to each item through an Integer wireless Broadcaster and
    /// Receiver named Item Width, which write it as 90 (splitter.h evaluateType). Every column
    /// then steps by 90 + Padding. A Float relay keeps the fraction, and an Integer one
    /// truncates toward zero, as floatToInteger does.
    @Test func integerRelaysPassWholeNumbersToTheirConsumersAfterReopening() throws {
        typealias Patch = OrigamiStructureImportTests.SourcePatch
        typealias Port = OrigamiStructureImportTests.SourcePort
        func relay(_ id: UInt64, _ name: String, type: UInt64) -> Patch {
            Patch(id: id, builtin: 4001, name: name, inputs: [Port(id: id * 10 + 1, tag: 1, type: type)],
                  outputs: [Port(id: id * 10 + 2, tag: 2, type: type)])
        }
        let data = OrigamiStructureImportTests.file([
            Patch(id: 1, builtin: 1003, name: "Width per Column",
                  inputs: [Port(id: 11, tag: 0, type: 0, literal: .number(361)), Port(id: 12, tag: 0, type: 0, literal: .number(4))],
                  outputs: [Port(id: 13, tag: 1, type: 0)]),
            relay(2, "Item Width", type: 6),
            relay(3, "Wireless Receiver", type: 6),
            Patch(id: 4, builtin: 1000, name: "Column Step",
                  inputs: [Port(id: 41, tag: 0, type: 0), Port(id: 42, tag: 0, type: 0, literal: .number(2))],
                  outputs: [Port(id: 43, tag: 1, type: 0)]),
            relay(5, "Fractional Width", type: 0),
            Patch(id: 6, builtin: 1001, name: "Negative",
                  inputs: [Port(id: 61, tag: 0, type: 0), Port(id: 62, tag: 0, type: 0, literal: .number(2.5))],
                  outputs: [Port(id: 63, tag: 1, type: 0)]),
            relay(7, "Offset", type: 6),
        ], cables: [((1, 13), (2, 21)), ((2, 22), (3, 31)), ((3, 32), (4, 41)), ((1, 13), (5, 51)), ((6, 63), (7, 71))])

        let imported = try OrigamiImport.load(data)
        #expect(!imported.warnings.contains { $0.contains("omitted") || $0.contains("not supported") }, "\(imported.warnings)")
        let document = try DocumentPackage(fileWrapper: imported.package.fileWrapper()).document
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        func output(_ name: String, _ port: String = "value") throws -> Value? {
            let node = try #require(document.graph.nodes.first { $0.name == name })
            return runtime.outputValue(.init(node: node.id, port: port))
        }
        #expect(try output("Fractional Width") == .number(90.25))
        #expect(try output("Item Width") == .number(90))
        #expect(try output("Wireless Receiver") == .number(90))
        #expect(try output("Column Step", "result") == .number(92))
        #expect(try output("Offset") == .number(-2))
    }

    @Test func dimensionAndSpacingLiteralsAreEvaluatedInTheirOwnUnits() throws {
        typealias Port = OrigamiGraph.SourcePort
        var b = OrigamiFixture.Builder()
        let size = OrigamiFixture.sizeTable(&b, widthMode: 3, width: 0.25, heightMode: 2, height: 25)
        let spacing = b.table(16, [0, 15])
        b.number(b.slot(spacing, 0), 20, 1)
        let axes = b.table(2, [0, 1])
        b.link(b.slot(spacing, 15), axes)
        let x = OrigamiFixture.dimensionTable(&b, mode: 0, value: -12)
        let y = OrigamiFixture.dimensionTable(&b, mode: 1, value: 5)
        b.link(b.slot(axes, 0), x)
        b.link(b.slot(axes, 1), y)
        var source = OrigamiGraph(data: b.data, assets: [:])
        source.patchOrder = [1, 2]
        source.patches[1] = .init(builtin: 1016, prototype: "builtin.math.sqrt", name: "",
            inputs: [Port(id: 11, name: "", defaultTable: size, type: 17)], outputs: [Port(id: 12, name: "", type: 17)])
        source.patches[2] = .init(builtin: 1011, prototype: "builtin.math.length", name: "",
            inputs: [Port(id: 21, name: "", defaultTable: spacing, type: 20)], outputs: [Port(id: 22, name: "", type: 0)])
        try source.createNodes()
        let root = try #require(source.nodes[1])
        let length = try #require(source.nodes[2])
        let runtime = Runtime(document: PaperModel.Document(graph: Graph(nodes: [root, length])))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: root.id, port: "result")) == .size(.init(width: 0.5, height: 0)))
        #expect(runtime.outputValue(.init(node: length.id, port: "length")) == .number(12))
    }

    @Test func indexChoicesAndPowerKeepIntegerConversionOnLiveInputs() throws {
        typealias Port = OrigamiGraph.SourcePort
        var source = OrigamiGraph(data: Data(), assets: [:])
        source.patchOrder = [1, 2]
        source.patches[1] = .init(builtin: 1015, prototype: "builtin.math.pow", name: "Power",
            inputs: [Port(id: 11, name: "", type: 6), Port(id: 12, name: "", type: 6)], outputs: [Port(id: 13, name: "", type: 6)])
        source.patches[2] = .init(builtin: 4037, prototype: "builtin.optionEquals2", name: "Option Equals",
            inputs: [Port(id: 21, name: "Value", type: 6, tag: 10), Port(id: 22, name: "First", type: 6), Port(id: 23, name: "Second", type: 6)],
            outputs: [Port(id: 24, name: "Option", type: 6, tag: 101), Port(id: 25, name: "Equals", type: 5, tag: 100)])
        source.values = [12: .number(-1), 22: .number(2), 23: .number(3)]
        try source.createNodes()
        let power = try #require(source.nodes[1])
        let lookup = try #require(source.nodes[2])
        let loop = PatchNode(kind: "loopBuilder", inputs: ["value0": .number(2.7), "value1": .number(2.999999), "value2": .number(-1.2)])
        var graph = Graph(nodes: [loop, power, lookup])
        let destinations: [(UInt64, UInt64)] = [(1, 11), (2, 21)]
        for (patch, port) in destinations {
            let node = try #require(source.nodes[patch])
            let input = try #require(source.ports[patch]?[port])
            graph.connect(from: .init(node: loop.id, port: "loop"), to: .init(node: node.id, port: input))
        }
        let document = PaperModel.Document(graph: graph)
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: power.id, port: "result")) == [.number(0), .number(0), .number(-1)])
        #expect(runtime.outputValues(.init(node: lookup.id, port: "option")) == [.number(0), .number(1), .number(-1)])
    }
}
