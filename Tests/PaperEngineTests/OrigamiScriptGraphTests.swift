import Testing
import PaperEngine
import PaperModel

@Suite struct OrigamiScriptGraphTests {
    @Test func loopAwareOutputsKeepIndependentRowsThroughCablesAndInspection() throws {
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(3)]))
        var script = PatchNode(kind: PatchKind.javascript, script: """
            var patch = new Patch();
            patch.loopAware = true;
            patch.inputs = [new PatchInput('Index', types.NUMBER)];
            patch.outputs = [new PatchOutput('Left', types.NUMBER), new PatchOutput('Right', types.NUMBER)];
            var frame = 0;
            patch.needsEvaluate = function() { return true; };
            patch.evaluate = function() {
              ++frame;
              var rows = patch.inputs[0].values.map(function(i) { return i + frame; });
              patch.outputs[0].values = frame === 1 ? [] : rows;
              patch.outputs[1].values = frame === 1 ? rows : [];
            };
            return patch;
            """)
        script.origamiScript = OrigamiScript(
            inputs: [.init(id: "index", name: "Index", type: .number, defaultValue: .number(0))],
            outputs: [
                .init(id: "left", name: "Left", type: .number, defaultValue: .number(0)),
                .init(id: "right", name: "Right", type: .number, defaultValue: .number(0)),
            ], expression: false
        )
        let id = graph.add(script)
        let left = PortRef(node: id, port: "left")
        let right = PortRef(node: id, port: "right")
        let count = graph.add(PatchNode(kind: "loopCount"))
        let sum = graph.add(PatchNode(kind: "loopSum"))
        graph.connect(from: .init(node: source, port: "index"), to: .init(node: id, port: "index"))
        graph.connect(from: left, to: .init(node: count, port: "loop"))
        graph.connect(from: right, to: .init(node: sum, port: "loop"))

        let document = try Document.decode(from: Document(graph: graph).encoded())
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(left) == nil)
        #expect(runtime.outputValues(left).isEmpty)
        let empty = try #require(runtime.inspect(running: left, input: false, row: 0))
        #expect(empty.rows == 0)
        #expect(empty.values.isEmpty)
        #expect(runtime.outputValue(right) == .number(1))
        #expect(runtime.outputValues(right) == [1, 2, 3].map(Value.number))
        let last = try #require(runtime.inspect(running: right, input: false, row: 2))
        #expect(last.rows == 3)
        #expect(last.values == [.number(3)])
        #expect(runtime.outputValue(.init(node: count, port: "count")) == .number(0))
        #expect(runtime.outputValue(.init(node: sum, port: "sum")) == .number(6))

        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(left) == [2, 3, 4].map(Value.number))
        #expect(runtime.outputValue(right) == nil)
        #expect(runtime.outputValues(right).isEmpty)
        #expect(runtime.inputValues(.init(node: sum, port: "loop")).isEmpty)
        #expect(runtime.outputValue(.init(node: count, port: "count")) == .number(3))
        #expect(runtime.outputValue(.init(node: sum, port: "sum")) == .number(0))
    }

    @Test func replacingScriptAtSameNodeStartsANewClosure() throws {
        func counter(start: Int) -> String {
            """
            var patch = new Patch();
            patch.inputs = [];
            patch.outputs = [new PatchOutput('Counter', types.NUMBER, 0)];
            var counter = \(start);
            patch.needsEvaluate = function() { return true; };
            patch.evaluate = function() { patch.outputs[0].value = ++counter; };
            return patch;
            """
        }
        var script = PatchNode(kind: PatchKind.javascript, script: counter(start: 0))
        script.origamiScript = OrigamiScript(inputs: [], outputs: [
            .init(id: "counter", name: "Counter", type: .number, defaultValue: .number(0)),
        ], expression: false)
        let output = PortRef(node: script.id, port: "counter")
        var document = try Document.decode(from: Document(graph: Graph(nodes: [script])).encoded())
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(output) == .number(1))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(output) == .number(2))

        document.graph.update(script.id) { $0.script = counter(start: 40) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(output) == .number(41))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(output) == .number(42))
    }
}
