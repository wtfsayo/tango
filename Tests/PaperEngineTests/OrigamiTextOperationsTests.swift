import Testing
import PaperEngine
import PaperModel

@Suite struct OrigamiTextOperationsTests {
    private func output(_ kind: String, _ inputs: [String: Value], port: String = "text") -> [Value] {
        let node = PatchNode(kind: kind, inputs: inputs)
        let runtime = Runtime(document: PaperModel.Document(screen: Layer(kind: .screen), graph: Graph(nodes: [node])))
        runtime.tick(dt: 0)
        return runtime.outputValues(.init(node: node.id, port: port))
    }

    @Test func trimUsesGraphemesAndTruncatesIndexInputs() {
        let text = Value.text("Ae\u{301}\u{1F1EB}\u{1F1F7}Z")
        func trim(_ position: Double, _ length: Double) -> [Value] {
            output("origamiTextSubstring", ["text": text, "position": .number(position), "length": .number(length)])
        }
        #expect(trim(1.9, 2.9) == [.text("é\u{1F1EB}\u{1F1F7}")])
        #expect(trim(-2, 1) == [.text("A")])
        #expect(trim(3, 1e15) == [.text("Z")])
        #expect(trim(1e15, 1) == [.text("")])
        #expect(trim(0, -1) == [.text("")])
        #expect(output("origamiTextSubstring", ["text": text]) == [.text("")])
    }

    @Test func comparisonsRequireNonemptyExactBytes() {
        let text = Value.text("e\u{301}")
        func starts(_ prefix: String) -> [Value] {
            output("origamiTextPrefix", ["text": text, "prefix": .text(prefix)], port: "result")
        }
        func ends(_ suffix: String) -> [Value] {
            output("origamiTextSuffix", ["text": text, "suffix": .text(suffix)], port: "result")
        }
        #expect(starts("") == [.bool(false)])
        #expect(ends("") == [.bool(false)])
        #expect(starts("é") == [.bool(false)])
        #expect(ends("é") == [.bool(false)])
        #expect(starts("e") == [.bool(true)])
        #expect(ends("\u{301}") == [.bool(true)])
    }

    @Test func transformUsesSingleScalarMappingsAndLowercaseRuns() {
        #expect(output("origamiTextTransform", ["text": .text("straße")]) == [.text("STRAẞE")])
        #expect(output("origamiTextTransform", ["text": .text("AςΣẞ"), "transform": .number(1)]) == [.text("aσσß")])
        #expect(output("origamiTextTransform", ["text": .text("McDonald 3abc"), "transform": .number(2)]) == [.text("MCDOnald 3Abc")])
        #expect(output("origamiTextTransform", ["text": .text("abc"), "transform": .number(9)]) == [.text("ABC")])
    }

    @Test func replaceSkipsInsertedTextAndDoesNotNormalizeOrExpand() {
        #expect(output("origamiTextReplace", ["text": .text("aA"), "find": .text("a"), "replace": .text("aa")]) == [.text("aaA")])
        #expect(output("origamiTextReplace", ["text": .text("aA"), "replace": .text("x")]) == [.text("aA")])
        #expect(output("origamiTextReplace", ["text": .text("ßẞSS"), "find": .text("ß"), "caseSensitive": .bool(false)]) == [.text("SS")])
        #expect(output("origamiTextReplace", ["text": .text("e\u{301}é"), "find": .text("é")]) == [.text("é")])
    }

    @Test func splitPreservesEmptyRowsAndWhitespaceWithoutChangingNativeArrays() {
        func split(_ text: String, _ token: String) -> [Value] {
            output("origamiTextSplitByToken", ["text": .text(text), "token": .text(token)])
        }
        #expect(split("", ",") == [.text("")])
        #expect(split("a,b", "") == [.text("a,b")])
        #expect(split(":: a ::::b::", "::") == ["", " a ", "", "b", ""].map(Value.text))
        #expect(split("aaa", "aa") == ["", "a", ""].map(Value.text))
        #expect(split("e\u{301}é", "é") == [.text("é"), .text("")])
        #expect(output("splitText", ["text": .text(" a , b ")], port: "array") == [.array([.text("a"), .text("b")])])
        #expect(output("splitText", ["text": .text("ab"), "separator": .text("")], port: "array") == [.array([.text("a"), .text("b")])])
    }

    @Test func emptySourceLoopsSupplyZeroAndLongSplitsStopAtTheOrigamiLimit() {
        var graph = Graph()
        let empty = graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([])], valueType: .text))
        let transform = graph.add(PatchNode(kind: "origamiTextTransform", inputs: ["text": .text("backup")]))
        graph.connect(from: .init(node: empty, port: "value"), to: .init(node: transform, port: "text"))
        let runtime = Runtime(document: PaperModel.Document(screen: Layer(kind: .screen), graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: transform, port: "text")) == [.text("0")])
        let text = String(repeating: "a,", count: 1_000) + "b"
        let rows = output("origamiTextSplitByToken", ["text": .text(text), "token": .text(",")])
        #expect(rows == Array(repeating: Value.text("a"), count: 1_000))
    }

    @Test func splitUsesOnlyTheLastRowCyclingShorterInputs() {
        var graph = Graph()
        let texts = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .text("a/b"), "value1": .text("c/d"), "value2": .text("e/f")], valueType: .text, inputCount: 3))
        let tokens = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .text("/"), "value1": .text("-")], valueType: .text, inputCount: 2))
        let split = graph.add(PatchNode(kind: "origamiTextSplitByToken"))
        graph.connect(from: .init(node: texts, port: "loop"), to: .init(node: split, port: "text"))
        graph.connect(from: .init(node: tokens, port: "loop"), to: .init(node: split, port: "token"))
        let runtime = Runtime(document: PaperModel.Document(screen: Layer(kind: .screen), graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: split, port: "text")) == [.text("e"), .text("f")])
    }
}
