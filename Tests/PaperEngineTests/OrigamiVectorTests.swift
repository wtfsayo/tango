import Testing
import PaperModel
import PaperEngine

@Suite struct OrigamiVectorTests {
    @Test func unequalLoopsRepeatWholeAxesAndEmptyInputsSupplyZero() {
        var graph = Graph()
        let x = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(2)]))
        let w = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(3)]))
        let empty = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(0)]))
        let point = graph.add(PatchNode(kind: "origamiMakeVec4", inputs: ["y": .number(-9)]))
        let split = graph.add(PatchNode(kind: "origamiGetVec4"))
        for (node, axis) in [(x, "x"), (empty, "z"), (w, "w")] {
            graph.connect(from: .init(node: node, port: "index"), to: .init(node: point, port: axis))
        }
        graph.connect(from: .init(node: point, port: "vector"), to: .init(node: split, port: "vector"))
        let a = graph.add(PatchNode(kind: "origamiSpacingAxis", inputs: ["mode": .text("Around")]))
        let b = graph.add(PatchNode(kind: "origamiSpacingAxis", inputs: ["mode": .text("Between")]))
        let pair = graph.add(PatchNode(kind: "origamiMakeSpacingVec2"))
        let read = graph.add(PatchNode(kind: "origamiGetSpacingVec2"))
        for (source, axis, name) in [(x, a, "x"), (w, b, "y")] {
            graph.connect(from: .init(node: source, port: "index"), to: .init(node: axis, port: "amount"))
            graph.connect(from: .init(node: axis, port: "axis"), to: .init(node: pair, port: name))
        }
        graph.connect(from: .init(node: pair, port: "spacing"), to: .init(node: read, port: "spacing"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: split, port: "x")) == [.number(0), .number(1), .number(0)])
        #expect(runtime.outputValues(.init(node: split, port: "y")) == Array(repeating: .number(-9), count: 3))
        #expect(runtime.outputValues(.init(node: split, port: "z")) == Array(repeating: .number(0), count: 3))
        #expect(runtime.outputValues(.init(node: split, port: "w")) == [.number(0), .number(1), .number(2)])
        #expect(runtime.outputValues(.init(node: read, port: "x")) == [0.0, 1, 0].map { Value.array([.number(2), .number($0)]) })
        #expect(runtime.outputValues(.init(node: read, port: "y")) == [0.0, 1, 2].map { Value.array([.number(1), .number($0)]) })
    }

    @Test func anEmptyLoopUnpacksToNothingButBuildsOneFixedPair() {
        var graph = Graph()
        let empty = graph.add(PatchNode(kind: "loopOverArray", valueType: .json))
        let make = graph.add(PatchNode(kind: "origamiMakeSpacingVec2"))
        let spacing = graph.add(PatchNode(kind: "origamiGetSpacingVec2"))
        let corners = graph.add(PatchNode(kind: "origamiGetCorners"))
        for (id, input) in [(spacing, "spacing"), (corners, "vector"), (make, "x"), (make, "y")] {
            graph.connect(from: .init(node: empty, port: "value"), to: .init(node: id, port: input))
        }
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: spacing, port: "y")).isEmpty)
        #expect(runtime.outputValues(.init(node: corners, port: "br")).isEmpty)
        let zero = Value.array([.number(0), .number(0)])
        #expect(runtime.outputValues(.init(node: make, port: "spacing")) == [.array([zero, zero])])
    }
}
