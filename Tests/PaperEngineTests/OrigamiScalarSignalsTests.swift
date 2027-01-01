import Testing
import PaperModel
import PaperEngine

@Suite struct OrigamiScalarSignalsTests {
    @Test func powerResetsInvalidComponentsBeforeTheNextExponent() {
        let power = PatchNode(kind: "origamiPower", inputs: [
            "value0": .array([.number(-4), .number(0), .number(1e300), .number(3)]),
            "value1": .array([.number(0.5), .number(-1), .number(2), .number(2)]),
            "value2": .array([.number(0), .number(2), .number(0), .number(2)]),
        ], valueType: .array, inputCount: 3)
        let runtime = Runtime(document: Document(graph: Graph(nodes: [power])))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: power.id, port: "result")) == .array([.number(1), .number(0), .number(1), .number(81)]))
    }

    @Test func rootsAndLengthsPreserveTypedComponentsAndZeroOnOverflow() {
        let point = PatchNode(kind: "origamiSquareRoot", inputs: ["value": .point(.init(x: -1, y: 9))], valueType: .point)
        let size = PatchNode(kind: "origamiSquareRoot", inputs: ["value": .size(.init(width: 16, height: 0.25))], valueType: .size)
        let vector = PatchNode(kind: "origamiSquareRoot", inputs: ["value": .array([.number(16), .number(-4), .number(9)])], valueType: .array)
        let color = PatchNode(kind: "origamiLength", inputs: ["value": .color(.init(white: 1))], valueType: .color)
        let huge = PatchNode(kind: "origamiLength", inputs: ["value": .point(.init(x: 1e308, y: 1))], valueType: .point)
        let index = PatchNode(kind: "origamiSquareRootIndex", inputs: ["value": .number(15)])
        let runtime = Runtime(document: Document(graph: Graph(nodes: [point, size, vector, color, huge, index])))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: point.id, port: "result")) == .point(.init(x: 0, y: 3)))
        #expect(runtime.outputValue(.init(node: size.id, port: "result")) == .size(.init(width: 4, height: 0.5)))
        #expect(runtime.outputValue(.init(node: vector.id, port: "result")) == .array([.number(4), .number(0), .number(3)]))
        #expect(runtime.outputValue(.init(node: color.id, port: "length")) == .number(2))
        #expect(runtime.outputValue(.init(node: huge.id, port: "length")) == .number(0))
        #expect(runtime.outputValue(.init(node: index.id, port: "result")) == .number(3))
    }

    @Test func emptyLoopsStayEmptyForUnaryMathButWrapWithDefaultsForMultiInputSignals() {
        let empty = PatchNode(kind: "loop", inputs: ["count": .number(0)])
        let degrees = PatchNode(kind: "loopBuilder", inputs: ["value0": .number(0), "value1": .number(90), "value2": .number(-90)])
        let short = PatchNode(kind: "loopBuilder", inputs: ["value0": .number(0.4999), "value1": .number(0.5)], inputCount: 2)
        let sine = PatchNode(kind: "origamiSine")
        let cosine = PatchNode(kind: "origamiCosine")
        let combiner = PatchNode(kind: "origamiCombinerBasic", inputs: ["start": .number(-1)])
        let power = PatchNode(kind: "origamiPower")
        let lookup = PatchNode(kind: "origamiOptionEquals", inputs: ["choice1": .number(-90)], inputCount: 2)
        var graph = Graph(nodes: [empty, degrees, short, sine, cosine, combiner, power, lookup])
        let zero = PortRef(node: empty.id, port: "index")
        let angles = PortRef(node: degrees.id, port: "loop")
        graph.connect(from: angles, to: .init(node: sine.id, port: "angle"))
        graph.connect(from: zero, to: .init(node: cosine.id, port: "angle"))
        graph.connect(from: .init(node: short.id, port: "loop"), to: .init(node: combiner.id, port: "progress"))
        graph.connect(from: angles, to: .init(node: combiner.id, port: "value"))
        graph.connect(from: angles, to: .init(node: power.id, port: "value0"))
        graph.connect(from: zero, to: .init(node: power.id, port: "value1"))
        graph.connect(from: angles, to: .init(node: lookup.id, port: "value"))
        graph.connect(from: zero, to: .init(node: lookup.id, port: "choice0"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: sine.id, port: "sine")) == [.number(0), .number(1), .number(-1)])
        #expect(runtime.outputValues(.init(node: cosine.id, port: "cosine")).isEmpty)
        #expect(runtime.outputValues(.init(node: combiner.id, port: "value")) == [.number(-1), .number(90), .number(-1)])
        #expect(runtime.outputValues(.init(node: power.id, port: "result")) == [.number(1), .number(1), .number(1)])
        #expect(runtime.outputValues(.init(node: lookup.id, port: "option")) == [.number(0), .number(-1), .number(1)])
        #expect(runtime.outputValues(.init(node: lookup.id, port: "equals")) == [.bool(true), .bool(false), .bool(true)])
    }

    @Test func optionEqualsComparesTypedValuesAndIncludesTheHundredthChoice() {
        let text = PatchNode(kind: "origamiOptionEquals", inputs: ["value": .text("é"), "choice0": .text("e\u{301}"), "choice99": .text("é")], valueType: .text, inputCount: 100)
        let point = PatchNode(kind: "origamiOptionEquals", inputs: [
            "value": .point(.init(x: 0.1 + 0.2, y: 1)), "choice0": .point(.init(x: 0.3001, y: 1)),
            "choice1": .point(.init(x: 0.3, y: 1)), "choice2": .point(.init(x: 0.3, y: 1)),
        ], valueType: .point)
        let runtime = Runtime(document: Document(graph: Graph(nodes: [text, point])))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: text.id, port: "option")) == .number(99))
        #expect(runtime.outputValue(.init(node: point.id, port: "option")) == .number(1))
    }
}
