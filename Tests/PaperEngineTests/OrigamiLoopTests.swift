import Testing
import PaperEngine
import PaperModel

@Suite struct OrigamiLoopTests {
    @Test func importedLimitsTruncateTheTailAfterAnInsertionWithoutChangingNativeLoops() {
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "origamiLoop", inputs: ["count": .number(1_500)]))
        let native = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(1_500)]))
        let count = graph.add(PatchNode(kind: "origamiLoopCount"))
        let insert = graph.add(PatchNode(kind: "origamiLoopInsert", inputs: ["index": .number(-1), "value": .number(27)]))
        let pulse = graph.add(PatchNode(kind: "startPulse"))
        graph.connect(from: .init(node: native, port: "index"), to: .init(node: count, port: "loop"))
        graph.connect(from: .init(node: source, port: "index"), to: .init(node: insert, port: "loop"))
        graph.connect(from: .init(node: pulse, port: "pulse"), to: .init(node: insert, port: "insert"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: source, port: "index")).last == .number(999))
        #expect(runtime.outputValues(.init(node: native, port: "index")).last == .number(1_499))
        #expect(runtime.outputValues(.init(node: count, port: "count")) == [.number(1_000)])
        let rows = runtime.outputValues(.init(node: insert, port: "loop"))
        #expect(rows.count == 1_000)
        #expect(rows.suffix(2) == [.number(998), .number(27)])
    }

    @Test func selectionWrapsButInsertingPastTheEndAppends() throws {
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "origamiLoop", inputs: ["count": .number(3)]))
        let indices = graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .number(-3), "value1": .number(-4), "value2": .number(4), "value3": .number(6),
        ], inputCount: 4))
        let select = graph.add(PatchNode(kind: "origamiLoopSelect"))
        graph.connect(from: .init(node: source, port: "index"), to: .init(node: select, port: "loop"))
        graph.connect(from: .init(node: indices, port: "loop"), to: .init(node: select, port: "indices"))
        let pulse = graph.add(PatchNode(kind: "origamiRepeatingPulse", inputs: ["interval": .number(0.001)]))
        let insertions = [-3.0, 4.0].map { index in
            let id = graph.add(PatchNode(kind: "origamiLoopInsert", inputs: ["index": .number(index)]))
            graph.connect(from: .init(node: source, port: "index"), to: .init(node: id, port: "loop"))
            graph.connect(from: .init(node: indices, port: "loop"), to: .init(node: id, port: "value"))
            graph.connect(from: .init(node: pulse, port: "pulse"), to: .init(node: id, port: "insert"))
            return id
        }
        var document = Document(graph: graph)
        let runtime = Runtime(document: try Document.decode(from: document.encoded()))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(.init(node: select, port: "loop")) == [0, 2, 1, 0].map(Value.number))
        #expect(runtime.outputValues(.init(node: select, port: "index")) == [0, 1, 2, 3].map(Value.number))
        for id in insertions {
            #expect(runtime.outputValues(.init(node: id, port: "loop")) == [0, 1, 2, -3, -4, 4, 6].map(Value.number))
        }
        runtime.tick(dt: 1 / 60)
        for id in insertions {
            #expect(runtime.outputValues(.init(node: id, port: "loop")) == [0, 1, 2, -3, -3, -4, 4, 6, -4, 4, 6].map(Value.number))
        }
        document.graph.update(source) { $0.inputs["count"] = .number(0) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        for id in insertions {
            #expect(runtime.outputValues(.init(node: id, port: "loop")) == [-3, -4, 4, 6].map(Value.number))
        }
    }

    @Test func largeIndicesWrapWithoutCollapsingAndLargeGroupsConsumeTheRemainder() throws {
        var graph = Graph()
        let rows = graph.add(PatchNode(kind: "origamiLoop", inputs: ["count": .number(3)]))
        let select = graph.add(PatchNode(kind: "origamiLoopSelect", inputs: ["indices": .number(2e15)]))
        let groups = graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .number(1), "value1": .number(1e30),
        ], inputCount: 2))
        let any = graph.add(PatchNode(kind: "origamiLoopAny"))
        for target in [select, any] {
            graph.connect(from: .init(node: rows, port: "index"), to: .init(node: target, port: "loop"))
        }
        graph.connect(from: .init(node: groups, port: "loop"), to: .init(node: any, port: "grouping"))
        let runtime = Runtime(document: try Document.decode(from: Document(graph: graph).encoded()))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: select, port: "loop")) == [.number(2)])
        #expect(runtime.outputValues(.init(node: any, port: "any")) == [.bool(false), .bool(true)])
    }

    @Test func emptyIndexLoopsSelectNothingAndGroupsStopAtTheLastRow() {
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "origamiLoop", inputs: ["count": .number(3)]))
        let empty = graph.add(PatchNode(kind: "origamiLoop", inputs: ["count": .number(0)]))
        let groups = graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .number(0), "value1": .number(1), "value2": .number(-1), "value3": .number(2),
        ], inputCount: 4))
        let select = graph.add(PatchNode(kind: "origamiLoopSelect"))
        let any = graph.add(PatchNode(kind: "origamiLoopAny"))
        let ungrouped = graph.add(PatchNode(kind: "origamiLoopAny"))
        for id in [select, any, ungrouped] {
            graph.connect(from: .init(node: source, port: "index"), to: .init(node: id, port: "loop"))
        }
        graph.connect(from: .init(node: empty, port: "index"), to: .init(node: select, port: "indices"))
        graph.connect(from: .init(node: empty, port: "index"), to: .init(node: ungrouped, port: "grouping"))
        graph.connect(from: .init(node: groups, port: "loop"), to: .init(node: any, port: "grouping"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: select, port: "loop")).isEmpty)
        #expect(runtime.outputValues(.init(node: select, port: "index")).isEmpty)
        #expect(runtime.outputValues(.init(node: any, port: "any")) == [false, false, true].map(Value.bool))
        #expect(runtime.outputValues(.init(node: ungrouped, port: "any")) == [.bool(false)])
    }

    @Test func arrayRowsRestartTheirIndicesAndVectorTotalsKeepBothAxes() throws {
        var graph = Graph()
        let arrays = graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .array([.number(4), .text("hi")]), "value1": .array([]), "value2": .text("skip"),
            "value3": .array([.object(["x": .number(1)])]),
        ], valueType: .json, inputCount: 4))
        let items = graph.add(PatchNode(kind: "origamiLoopOverArray"))
        graph.connect(from: .init(node: arrays, port: "loop"), to: .init(node: items, port: "array"))
        let points = graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .point(.init(x: 1, y: 4)), "value1": .point(.init(x: -3, y: 5)),
        ], valueType: .point, inputCount: 2))
        let total = graph.add(PatchNode(kind: "origamiLoopRunningTotal", valueType: .point))
        let sum = graph.add(PatchNode(kind: "origamiLoopSum", valueType: .point))
        let json = graph.add(PatchNode(kind: "origamiLoopToArray", valueType: .point))
        for id in [total, sum, json] {
            graph.connect(from: .init(node: points, port: "loop"), to: .init(node: id, port: "loop"))
        }
        var document = Document(graph: graph)
        document.graph.update(points) { $0.inputs["value0"] = .point(.init(x: 2, y: 4)) }
        let runtime = Runtime(document: try Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: items, port: "value")) == [.number(4), .text("hi"), .object(["x": .number(1)])])
        #expect(runtime.outputValues(.init(node: items, port: "index")) == [0, 1, 0].map(Value.number))
        #expect(runtime.outputValues(.init(node: total, port: "total")) == [.point(.zero), .point(.init(x: 2, y: 4))])
        #expect(runtime.outputValues(.init(node: sum, port: "sum")) == [.point(.init(x: -1, y: 9))])
        #expect(runtime.outputValues(.init(node: json, port: "array")) == [.array([
            .object(["X": .number(2), "Y": .number(4)]), .object(["X": .number(-3), "Y": .number(5)]),
        ])])
    }

    @Test func repeatedPulsesUseTheCurrentLengthAndOnlyTheFirstIndex() {
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(3)]))
        let indices = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .number(-1), "value1": .number(0)], inputCount: 2))
        let pulse = graph.add(PatchNode(kind: "origamiRepeatingPulse", inputs: ["interval": .number(0.001)]))
        let remove = graph.add(PatchNode(kind: "origamiLoopRemove"))
        let last = graph.add(PatchNode(kind: "origamiLoopRemoveLast"))
        let replace = graph.add(PatchNode(kind: "loopReplace"))
        let empty = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(0)]))
        graph.connect(from: .init(node: empty, port: "index"), to: .init(node: replace, port: "value"))
        for id in [remove, replace] {
            graph.connect(from: .init(node: indices, port: "loop"), to: .init(node: id, port: "index"))
        }
        for id in [remove, last, replace] {
            graph.connect(from: .init(node: source, port: "index"), to: .init(node: id, port: "loop"))
            graph.connect(from: .init(node: pulse, port: "pulse"), to: .init(node: id, port: id == replace ? "replace" : "remove"))
        }
        let runtime = Runtime(document: Document(graph: graph))
        var document = runtime.document
        for count in [2, 1, 0, 0] {
            runtime.tick(dt: 1 / 60)
            let rows = (0..<count).map { Value.number(Double($0)) }
            #expect(runtime.outputValues(.init(node: last, port: "loop")) == rows)
            // With one item left, −1 is an exact negative multiple and no longer selects a row.
            let indexed = count == 0 ? [Value.number(0)] : rows
            for id in [remove, replace] {
                #expect(runtime.outputValues(.init(node: id, port: "loop")) == indexed)
                #expect(runtime.outputValues(.init(node: id, port: "index")) == indexed)
            }
        }
        document.graph.update(indices) { $0.inputs["value0"] = .number(0) }
        runtime.update(document: document)
        for _ in 0..<2 {
            runtime.tick(dt: 1 / 60)
            for id in [remove, replace] {
                #expect(runtime.outputValues(.init(node: id, port: "loop")).isEmpty)
                #expect(runtime.outputValues(.init(node: id, port: "index")).isEmpty)
            }
        }
    }

    @Test func exactNegativeMultiplesAndPositiveOverflowAreInvalidButOtherNegativeIndicesWrap() {
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(3)]))
        let pulse = graph.add(PatchNode(kind: "startPulse"))
        let cases: [(Double, [Double])] = [(-6, [0, 1, 2]), (-3, [0, 1, 2]), (3, [0, 1, 2]), (1e100, [0, 1, 2]),
                                           (-4, [0, 1, 9]), (-2, [0, 9, 2]), (1.9, [0, 9, 2])]
        let replacements = cases.map { index, _ in
            let id = graph.add(PatchNode(kind: "loopReplace", inputs: ["index": .number(index), "value": .number(9)]))
            graph.connect(from: .init(node: source, port: "index"), to: .init(node: id, port: "loop"))
            graph.connect(from: .init(node: pulse, port: "pulse"), to: .init(node: id, port: "replace"))
            return id
        }
        let native = graph.add(PatchNode(kind: "loopRemove", inputs: ["index": .number(-1)]))
        graph.connect(from: .init(node: source, port: "index"), to: .init(node: native, port: "loop"))
        graph.connect(from: .init(node: pulse, port: "pulse"), to: .init(node: native, port: "remove"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 1 / 60)
        for (node, test) in zip(replacements, cases) {
            #expect(runtime.outputValues(.init(node: node, port: "loop")) == test.1.map(Value.number))
        }
        #expect(runtime.outputValues(.init(node: native, port: "loop")) == [0, 1, 2].map(Value.number))
    }

    @Test func aPulseInAnotherRowCannotReplaceAndAnEmptyIndexSelectsZero() {
        var graph = Graph()
        let flags = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .bool(false), "value1": .bool(true)],
                                        valueType: .bool, inputCount: 2))
        let pulse = graph.add(PatchNode(kind: "origamiPulse"))
        let empty = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(0)]))
        let source = graph.add(PatchNode(kind: "loopJoin", inputs: ["loop0": .text("a"), "loop1": .text("b")], valueType: .text))
        let replace = graph.add(PatchNode(kind: "loopReplace", inputs: ["value": .text("x")], valueType: .text))
        graph.connect(from: .init(node: flags, port: "loop"), to: .init(node: pulse, port: "value"))
        graph.connect(from: .init(node: pulse, port: "turnedOn"), to: .init(node: replace, port: "replace"))
        graph.connect(from: .init(node: empty, port: "index"), to: .init(node: replace, port: "index"))
        graph.connect(from: .init(node: source, port: "loop"), to: .init(node: replace, port: "loop"))
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        let result = PortRef(node: replace, port: "loop")
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(result) == [.text("a"), .text("b")])
        document.graph.update(flags) { $0.inputs["value0"] = .bool(true) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(result) == [.text("x"), .text("b")])
        document.graph.update(replace) { $0.inputs["value"] = .text("y") }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(result) == [.text("x"), .text("b")])
    }

    @Test func joinSkipsEmptyCablesKeepsLiteralRowsAndCapsTheCombinedResult() {
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(0)]))
        let join = graph.add(PatchNode(kind: "loopJoin", inputs: ["loop1": .number(7)], inputCount: 3))
        let single = graph.add(PatchNode(kind: "loopJoin", inputCount: 1))
        for target in [PortRef(node: join, port: "loop0"), .init(node: join, port: "loop2"), .init(node: single, port: "loop0")] {
            graph.connect(from: .init(node: source, port: "index"), to: target)
        }
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(.init(node: join, port: "loop")) == [.number(7)])
        #expect(runtime.outputValues(.init(node: single, port: "loop")).isEmpty)
        #expect(runtime.outputValues(.init(node: single, port: "index")).isEmpty)
        document.graph.update(source) { $0.inputs["count"] = .number(700) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        let result = runtime.outputValues(.init(node: join, port: "loop"))
        #expect(result.count == 1_000)
        #expect(result.last == .number(298))
        #expect(runtime.outputValues(.init(node: join, port: "index")).last == .number(999))
    }
}
