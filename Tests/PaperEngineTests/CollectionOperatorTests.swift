import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

@Suite struct CollectionOperatorTests {
    typealias Builder = SampleDocuments.Builder

    var registry: PatchRegistry {
        PatchRegistry(StandardPatches.all + StandardPatches.collectionOperators + [
            PatchDefinition(kind: "testCollectionPulse", name: "Test Pulse", category: .loop,
                            summary: "Emits a pulse while enabled.", inputs: [PortSpec("on", "On", .bool)],
                            outputs: [PortSpec("pulse", "Pulse", .pulse)]) { ctx in
                ctx.outputs[0] = .pulse(ctx.bool(0))
            }
        ])
    }

    func output(_ runtime: Runtime, _ node: NodeID, _ port: String) -> [Value] {
        runtime.outputValues(PortRef(node: node, port: port))
    }

    @Test func dedupeReverseAndArrayPreserveOrderAndEmptyLoops() {
        var b = Builder(screen: Layer(kind: .screen))
        let source = b.add("loopOverArray", at: .zero, type: .text, inputs: ["array": .array([.text("b"), .text("a"), .text("b"), .text("c")])])
        let unique = b.add("loopDedupe", at: .zero, type: .text)
        let reverse = b.add("loopReverse", at: .zero, type: .text)
        let array = b.add("loopToArray", at: .zero, type: .text)
        b.connect(source, "value", to: unique, "loop")
        b.connect(unique, "loop", to: reverse, "loop")
        b.connect(reverse, "loop", to: array, "loop")
        let runtime = Runtime(document: b.document, registry: registry)
        runtime.tick(dt: 1 / 60)
        #expect(output(runtime, unique, "loop") == [.text("b"), .text("a"), .text("c")])
        #expect(output(runtime, reverse, "index") == [.number(0), .number(1), .number(2)])
        #expect(output(runtime, array, "array") == [.array([.text("c"), .text("a"), .text("b")])])
        var document = b.document
        document.graph.update(source) { $0.inputs["array"] = .array([]) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(output(runtime, unique, "loop").isEmpty)
        #expect(output(runtime, array, "array") == [.array([])])
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func filterAndReorderHandleRepeatsAndInvalidIndices() {
        var b = Builder(screen: Layer(kind: .screen))
        let source = b.add("loopOverArray", at: .zero, type: .text, inputs: ["array": .array([.text("a"), .text("b"), .text("c")])])
        let counts = b.add("loopOverArray", at: .zero, type: .number, inputs: ["array": .array([.number(0), .number(2), .number(1)])])
        let indices = b.add("loopOverArray", at: .zero, type: .number, inputs: ["array": .array([.number(2), .number(-1), .number(0), .number(9), .number(2)])])
        let filter = b.add("loopFilter", at: .zero, type: .text)
        let reorder = b.add("loopReorder", at: .zero, type: .text)
        b.connect(source, "value", to: filter, "loop")
        b.connect(counts, "value", to: filter, "include")
        b.connect(source, "value", to: reorder, "loop")
        b.connect(indices, "value", to: reorder, "indices")
        let runtime = Runtime(document: b.document, registry: registry)
        runtime.tick(dt: 1 / 60)
        #expect(output(runtime, filter, "loop") == [.text("b"), .text("b"), .text("c")])
        #expect(output(runtime, reorder, "loop") == [.text("c"), .text("a"), .text("c")])
        #expect(output(runtime, reorder, "index") == [.number(0), .number(1), .number(2)])
    }

    @Test func totalsAnyAndShuffleUseWholeLoop() {
        var b = Builder(screen: Layer(kind: .screen))
        let source = b.add("loopOverArray", at: .zero, type: .number, inputs: ["array": .array([.number(1), .number(3), .number(5)])])
        let sum = b.add("loopSum", at: .zero)
        let running = b.add("loopRunningTotal", at: .zero)
        let any = b.add("loopAny", at: .zero)
        let shuffle = b.add("loopShuffle", at: .zero, type: .number, inputs: ["seed": .number(123)])
        let shuffle2 = b.add("loopShuffle", at: .zero, type: .number, inputs: ["seed": .number(123)])
        for (node, port) in [(sum, "loop"), (running, "loop"), (any, "loop"), (shuffle, "loop"), (shuffle2, "loop")] {
            b.connect(source, "value", to: node, port)
        }
        let runtime = Runtime(document: b.document, registry: registry)
        runtime.tick(dt: 1 / 60)
        #expect(output(runtime, sum, "sum") == [.number(9)])
        #expect(output(runtime, running, "total") == [.number(0), .number(1), .number(4)])
        #expect(output(runtime, any, "any") == [.bool(true)])
        #expect(output(runtime, shuffle, "loop") == output(runtime, shuffle2, "loop"))
        #expect(Set(output(runtime, shuffle, "loop")) == Set([.number(1), .number(3), .number(5)]))
        var document = b.document
        document.graph.update(source) { $0.inputs["array"] = .array([]) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(output(runtime, sum, "sum") == [.number(0)])
        #expect(output(runtime, any, "any") == [.bool(false)])
        #expect(output(runtime, running, "total").isEmpty)
    }

    @Test func appendAndRemoveLastHandleEmptyLoops() {
        var b = Builder(screen: Layer(kind: .screen))
        let source = b.add("loopOverArray", at: .zero, type: .text, inputs: ["array": .array([])])
        let pulse = b.add("testCollectionPulse", at: .zero)
        let append = b.add("loopAppend", at: .zero, type: .text, inputs: ["value": .text("new")])
        let remove = b.add("loopRemoveLast", at: .zero, type: .text)
        b.connect(source, "value", to: append, "loop")
        b.connect(pulse, "pulse", to: append, "append")
        b.connect(source, "value", to: remove, "loop")
        b.connect(pulse, "pulse", to: remove, "remove")
        let runtime = Runtime(document: b.document, registry: registry)
        runtime.tick(dt: 1 / 60)
        var document = b.document
        document.graph.update(pulse) { $0.inputs["on"] = .bool(true) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(output(runtime, append, "loop") == [.text("new")])
        #expect(output(runtime, remove, "loop").isEmpty)
    }

    @Test func mutationsHoldResultsAndIgnoreInvalidIndices() {
        var b = Builder(screen: Layer(kind: .screen))
        let source = b.add("loopOverArray", at: .zero, type: .text, inputs: ["array": .array([.text("a"), .text("b")])])
        let pulse = b.add("testCollectionPulse", at: .zero)
        let insert = b.add("loopInsert", at: .zero, type: .text, inputs: ["value": .text("x"), "index": .number(1)])
        let remove = b.add("loopRemove", at: .zero, type: .text, inputs: ["index": .number(99)])
        b.connect(source, "value", to: insert, "loop")
        b.connect(pulse, "pulse", to: insert, "insert")
        b.connect(insert, "loop", to: remove, "loop")
        b.connect(pulse, "pulse", to: remove, "remove")
        let runtime = Runtime(document: b.document, registry: registry)
        runtime.tick(dt: 1 / 60)
        var document = b.document
        document.graph.update(pulse) { $0.inputs["on"] = .bool(true) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(output(runtime, remove, "loop") == [.text("a"), .text("x"), .text("b")])
        document.graph.update(pulse) { $0.inputs["on"] = .bool(false) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(output(runtime, insert, "loop") == [.text("a"), .text("x"), .text("b")])
        #expect(output(runtime, remove, "loop") == [.text("a"), .text("x"), .text("b")])
    }
}
