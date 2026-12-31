import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

@Suite struct ParticleEmitterTests {
    let registry = PatchRegistry.standard

    func values(_ runtime: Runtime, _ node: NodeID, _ port: String) -> [Value] {
        runtime.outputValues(PortRef(node: node, port: port))
    }

    @Test func burstRepeatsViewsAndFinishesWithoutIdleWork() {
        let box = Layer(name: "Particle", kind: .view)
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen, children: [box]))
        let key = b.add("keyboard", at: .zero, inputs: ["key": .text("a")])
        let emitter = b.add("particleEmitter", at: .zero, inputs: ["burstCount": .number(3), "lifetime": .number(1), "speed": .number(0), "x": .number(20)])
        let point = b.add("makePoint", at: .zero)
        let position = b.property(.position, of: box.id, at: .zero)
        b.connect(key, "pressed", to: emitter, "burst")
        b.connect(emitter, "x", to: point, "x")
        b.connect(emitter, "y", to: point, "y")
        b.connect(point, "point", to: position, "value")
        let runtime = Runtime(document: b.document, registry: registry)
        runtime.tick(dt: 0)
        #expect(values(runtime, emitter, "x").isEmpty)
        #expect(!runtime.needsAnotherFrame)
        runtime.send(.keyDown("a")); runtime.tick(dt: 0)
        #expect(values(runtime, emitter, "x") == [.number(20), .number(20), .number(20)])
        #expect(runtime.resolved.children.filter { $0.id == box.id }.count == 3)
        runtime.tick(dt: 0.5)
        #expect(values(runtime, emitter, "opacity") == [.number(0.5), .number(0.5), .number(0.5)])
        runtime.tick(dt: 0.5)
        #expect(values(runtime, emitter, "x").isEmpty)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func seededContinuousEmissionAndLiveGravity() {
        var graph = Graph()
        let a = graph.add(PatchNode(kind: "particleEmitter", inputs: ["enabled": .bool(true), "rate": .number(2), "lifetime": .number(4), "seed": .number(42), "shape": .text("Rectangle"), "width": .number(40), "height": .number(20), "speedVariation": .number(15), "gravityY": .number(10)]))
        let b = graph.add(PatchNode(kind: "particleEmitter", inputs: ["enabled": .bool(true), "rate": .number(2), "lifetime": .number(4), "seed": .number(42), "shape": .text("Rectangle"), "width": .number(40), "height": .number(20), "speedVariation": .number(15), "gravityY": .number(10)]))
        let runtime = Runtime(document: Document(graph: graph), registry: registry)
        runtime.tick(dt: 1)
        for port in ["x", "y", "size", "opacity", "progress", "id"] {
            #expect(values(runtime, a, port) == values(runtime, b, port))
        }
        #expect(values(runtime, a, "progress") == [.number(0.125), .number(0)])
        var edited = Document(graph: graph)
        edited.graph.update(a) { $0.inputs["enabled"] = .bool(false); $0.inputs["gravityY"] = .number(30) }
        edited.graph.update(b) { $0.inputs["enabled"] = .bool(false) }
        runtime.update(document: edited)
        runtime.tick(dt: 1)
        let ay = values(runtime, a, "y").map(\.numberValue)
        let by = values(runtime, b, "y").map(\.numberValue)
        #expect(ay.count == 2 && by.count == 2)
        #expect(zip(ay, by).allSatisfy { abs(($0 - $1) - 10) < 0.0001 })
        runtime.tick(dt: 4)
        #expect(values(runtime, a, "x").isEmpty)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func continuousBirthsArePlacedWithinTheFrame() {
        var graph = Graph()
        let emitter = graph.add(PatchNode(kind: "particleEmitter", inputs: [
            "enabled": .bool(true), "rate": .number(4), "lifetime": .number(3),
            "speed": .number(20), "angle": .number(0), "spread": .number(0),
            "gravityY": .number(10)
        ]))
        let document = Document(graph: graph)
        let whole = Runtime(document: document, registry: registry)
        let split = Runtime(document: document, registry: registry)
        whole.tick(dt: 1)
        for _ in 0..<4 { split.tick(dt: 0.25) }
        for port in ["x", "y", "progress", "opacity", "size"] {
            let a = values(whole, emitter, port).map(\.numberValue)
            let b = values(split, emitter, port).map(\.numberValue)
            #expect(a.count == 4 && b.count == 4)
            #expect(zip(a, b).allSatisfy { abs($0 - $1) < 0.000001 })
        }
    }

    @Test func burstIsBoundedAndResetReplaysSeed() {
        var graph = Graph()
        let burst = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("a")]))
        let reset = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("b")]))
        let emitter = graph.add(PatchNode(kind: "particleEmitter", inputs: ["burstCount": .number(1e100), "lifetime": .number(2), "shape": .text("Ellipse"), "width": .number(100), "height": .number(100)]))
        graph.connect(from: PortRef(node: burst, port: "pressed"), to: PortRef(node: emitter, port: "burst"))
        graph.connect(from: PortRef(node: reset, port: "pressed"), to: PortRef(node: emitter, port: "reset"))
        let runtime = Runtime(document: Document(graph: graph), registry: registry)
        runtime.tick(dt: 0)
        runtime.send(.keyDown("a")); runtime.tick(dt: 0)
        let first = values(runtime, emitter, "x")
        #expect(first.count == 512)
        runtime.send(.keyUp("a")); runtime.send(.keyDown("b")); runtime.tick(dt: 0)
        #expect(values(runtime, emitter, "x").isEmpty)
        runtime.send(.keyUp("b")); runtime.send(.keyDown("a")); runtime.tick(dt: 0)
        #expect(values(runtime, emitter, "x") == first)
    }
}
