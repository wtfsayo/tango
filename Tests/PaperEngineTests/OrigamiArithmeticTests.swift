import Testing
import PaperModel
import PaperEngine

@Suite struct OrigamiArithmeticTests {
    @Test func shortLoopsWrapEmptyInputsSupplyZeroAndVectorsRemainOneItem() throws {
        let empty = PatchNode(kind: "loop", inputs: ["count": .number(0)])
        let long = PatchNode(kind: "loop", inputs: ["count": .number(3)])
        let short = PatchNode(kind: "loopBuilder", inputs: ["value0": .number(2), "value1": .number(8)], inputCount: 2)
        var add = PatchNode(kind: "origamiAdd", inputs: ["value0": .array([.number(1), .number(-2), .number(4)])], inputCount: 4)
        add.origamiArithmetic = .init(inputs: [.vector3, .number, .number, .number], evaluation: .vector3, output: .vector3, displayP3: false)
        var allEmpty = PatchNode(kind: "origamiAdd")
        allEmpty.origamiArithmetic = .init(inputs: [.number, .number], evaluation: .vector3, output: .vector3, displayP3: false)
        var graph = Graph(nodes: [empty, long, short, add, allEmpty])
        for input in ["value0", "value1"] {
            graph.connect(from: .init(node: empty.id, port: "index"), to: .init(node: allEmpty.id, port: input))
        }
        graph.connect(from: .init(node: long.id, port: "index"), to: .init(node: add.id, port: "value1"))
        graph.connect(from: .init(node: short.id, port: "loop"), to: .init(node: add.id, port: "value2"))
        graph.connect(from: .init(node: empty.id, port: "index"), to: .init(node: add.id, port: "value3"))
        let document = try Document.decode(from: Document(graph: graph).encoded())
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: allEmpty.id, port: "result")) == [.array([.number(0), .number(0), .number(0)])])
        #expect(runtime.outputValues(.init(node: add.id, port: "result")) == [
            .array([.number(3), .number(0), .number(6)]), .array([.number(10), .number(7), .number(13)]),
            .array([.number(5), .number(2), .number(8)])])
    }

    @Test func overflowResetsOneComponentBeforeAddingTheNextInput() {
        var add = PatchNode(kind: "origamiAdd", inputs: [
            "value0": .size(.init(width: 1e308, height: 4)), "value1": .point(.init(x: 1e308, y: 8)), "value2": .number(2)
        ], inputCount: 3)
        add.origamiArithmetic = .init(inputs: [.size, .point, .number], evaluation: .size, output: .point, displayP3: false)
        let runtime = Runtime(document: Document(graph: Graph(nodes: [add])))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: add.id, port: "result")) == .point(.init(x: 2, y: 14)))
    }
}
