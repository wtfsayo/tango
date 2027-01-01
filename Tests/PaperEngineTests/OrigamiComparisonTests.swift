import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiComparisonTests {
    private func results(_ nodes: [PatchNode], connect: (inout Graph) -> Void = { _ in }) -> [[Value]] {
        var graph = Graph(nodes: nodes)
        connect(&graph)
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        return nodes.map { runtime.outputValues(.init(node: $0.id, port: "result")) }
    }

    @Test func equalsExactlyUsesEachTypesOwnEquality() {
        let sum = 0.1 + 0.2
        let number = PatchNode(kind: "origamiEqualsExactly", inputs: ["value0": .number(sum), "value1": .number(0.3)], valueType: .number)
        let point = PatchNode(kind: "origamiEqualsExactly", inputs: ["value0": .point(.init(x: sum, y: 0)), "value1": .point(.init(x: 0.3, y: 0))], valueType: .point)
        let size = PatchNode(kind: "origamiEqualsExactly", inputs: ["value0": .size(.init(width: 100, height: 200)), "value1": .size(.init(width: 100, height: 300))], valueType: .size)
        let vector = PatchNode(kind: "origamiEqualsExactly", inputs: [
            "value0": .array([.number(1), .number(2), .number(3)]), "value1": .array([.number(1), .number(2), .number(3.0.nextUp)]),
        ], valueType: .array)
        let color = PatchNode(kind: "origamiEqualsExactly", inputs: [
            "value0": .color(.init(red: 1, green: 0, blue: 0, alpha: 1)), "value1": .color(.init(red: 1, green: 0, blue: 0, alpha: 0.5)),
        ], valueType: .color)
        let text = PatchNode(kind: "origamiEqualsExactly", inputs: ["value0": .text("caf\u{E9}"), "value1": .text("cafe\u{301}")], valueType: .text)
        let json = PatchNode(kind: "origamiEqualsExactly", inputs: ["value0": .object(["a": .number(1)]), "value1": .object(["a": .text("1")])], valueType: .json)
        let chain = PatchNode(kind: "origamiEqualsExactly", inputs: ["value0": .number(3), "value1": .number(3), "value2": .number(3)], valueType: .number, inputCount: 3)
        let broken = PatchNode(kind: "origamiEqualsExactly", inputs: ["value0": .number(3), "value1": .number(4), "value2": .number(3)], valueType: .number, inputCount: 3)
        #expect(results([number, point, size, vector, color, text, json, chain, broken])
                == [[.bool(false)], [.bool(true)], [.bool(false)], [.bool(true)], [.bool(false)], [.bool(false)], [.bool(false)], [.bool(true)], [.bool(false)]])
    }

    @Test func nanSignalsNeverEqualThemselves() throws {
        // Document normalization drops nonfinite literals. Only a live signal can carry NaN.
        let evaluate = try #require(PatchRegistry.standard.definition("origamiEqualsExactly")?.evaluateLoop)
        var context = LoopContext(inputs: [[.number(.nan)], [.number(.nan)]], outputs: [], state: nil,
                                  dt: 0, time: 0, valueType: .number)
        evaluate(&context)
        #expect(context.outputs == [[.bool(false)]])
    }

    @Test func loopedInputsRepeatTheShorterOne() {
        let loop = PatchNode(kind: "loopBuilder", inputs: ["value0": .number(1), "value1": .number(2), "value2": .number(3)])
        let equals = PatchNode(kind: "origamiEqualsExactly", inputs: ["value1": .number(2)], valueType: .number)
        let result = results([loop, equals]) { graph in
            graph.connect(from: .init(node: loop.id, port: "loop"), to: .init(node: equals.id, port: "value0"))
        }
        #expect(result[1] == [.bool(false), .bool(true), .bool(false)])
    }

    @Test func indexVariantsCompareWholeNumbers() {
        let truncated = PatchNode(kind: "origamiEqualsExactlyIndex", inputs: ["value0": .number(2.1), "value1": .number(2.7)])
        let rounded = PatchNode(kind: "origamiEqualsExactlyIndex", inputs: ["value0": .number(2.999999), "value1": .number(3)])
        let short = PatchNode(kind: "origamiEqualsExactlyIndex", inputs: ["value0": .number(2.99999), "value1": .number(3)])
        let greater = PatchNode(kind: "origamiGreaterIndex", inputs: ["value0": .number(2.7), "value1": .number(2)])
        let atLeast = PatchNode(kind: "origamiGreaterEqualIndex", inputs: ["value0": .number(2.7), "value1": .number(2)])
        #expect(results([truncated, rounded, short, greater, atLeast]) == [[.bool(true)], [.bool(true)], [.bool(false)], [.bool(false)], [.bool(true)]])
    }

    @Test func orderingChainsCompareEachInputWithTheOneAboveIt() {
        func node(_ kind: String, _ values: [Double]) -> PatchNode {
            PatchNode(kind: kind, inputs: Dictionary(uniqueKeysWithValues: values.enumerated().map { ("value\($0)", Value.number($1)) }),
                      inputCount: values.count)
        }
        let nodes = [
            node("origamiGreater", [3, 2, 1]), node("origamiGreater", [3, 2, 4]), node("origamiLess", [1, 2, 3]),
            node("origamiLess", [3, 4, 2]), node("origamiGreaterEqual", [3, 3, 1]), node("origamiLessEqual", [1, 1, 0]),
        ]
        #expect(results(nodes) == [[.bool(true)], [.bool(false)], [.bool(true)], [.bool(false)], [.bool(true)], [.bool(false)]])
        #expect(results([PatchNode(kind: "origamiGreater"), PatchNode(kind: "origamiLessEqual")]) == [[.bool(false)], [.bool(true)]])
    }

    @Test func dimensionsMatchOnlyInTheSameMode() {
        let sizes: [String: Value] = ["value0": .size(.init(width: 0, height: 50)), "value1": .size(.init(width: 0, height: 50))]
        var differing = PatchNode(kind: "origamiEqualsExactlyDimension", inputs: sizes, valueType: .size)
        differing.inputs["modes"] = .array([.array([.number(1), .number(0)]), .array([.number(0), .number(0)])])
        var same = PatchNode(kind: "origamiEqualsExactlyDimension", inputs: sizes, valueType: .size)
        same.inputs["modes"] = .array([.array([.number(3), .number(0)]), .array([.number(3), .number(0)])])
        var axis = PatchNode(kind: "origamiEqualsExactlyDimension", inputs: ["value0": .number(1), "value1": .number(1)], valueType: .number)
        axis.inputs["modes"] = .array([.number(2)])
        #expect(results([differing, same, axis]) == [[.bool(false)], [.bool(true)], [.bool(false)]])
    }
}
