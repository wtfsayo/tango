import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

@Suite struct GestureCoordinationTests {
    let frame = 1.0 / 60

    final class Trace: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [GestureArena.TraceEvent] = []
        func append(_ event: GestureArena.TraceEvent) {
            lock.lock(); defer { lock.unlock() }
            stored.append(event)
        }
        var events: [GestureArena.TraceEvent] {
            lock.lock(); defer { lock.unlock() }
            return stored
        }
    }

    func makeRuntime(_ patches: [PatchNode]) -> Runtime {
        let card = Layer(name: "Card", kind: .view, properties: [
            .size: .size(Size2(width: 300, height: 300)),
        ])
        let nodes = patches.map { patch in
            var patch = patch
            patch.layerID = card.id
            return patch
        }
        let runtime = Runtime(document: Document(screen: Layer(kind: .screen, children: [card]), graph: Graph(nodes: nodes)))
        runtime.tick(dt: frame)
        return runtime
    }

    func output(_ runtime: Runtime, _ node: PatchNode, _ port: String) -> Value {
        runtime.outputValue(PortRef(node: node.id, port: port)) ?? .bool(false)
    }

    func patch(_ kind: String, _ inputs: [String: Value] = [:]) -> PatchNode {
        PatchNode(kind: kind, position: .zero, inputs: inputs)
    }

    @Test func priorityAndSimultaneousGroups() {
        let first = patch(PatchKind.longPress, ["duration": .number(0), "priority": .number(0)])
        let preferred = patch(PatchKind.longPress, ["duration": .number(0), "priority": .number(5)])
        let runtime = makeRuntime([first, preferred])
        runtime.send(.touchDown(Point2(x: 40, y: 40)))
        runtime.tick(dt: frame)
        #expect(output(runtime, preferred, "pressing").boolValue)
        #expect(!output(runtime, first, "pressing").boolValue)

        let a = patch(PatchKind.longPress, ["duration": .number(0), "simultaneousGroup": .text("shared")])
        let b = patch(PatchKind.longPress, ["duration": .number(0), "simultaneousGroup": .text("shared")])
        let together = makeRuntime([a, b])
        together.send(.touchDown(Point2(x: 40, y: 40)))
        together.tick(dt: frame)
        #expect(output(together, a, "pressing").boolValue)
        #expect(output(together, b, "pressing").boolValue)
    }

    @Test func failureDependencyAndCycle() {
        let hold = patch(PatchKind.longPress, ["duration": .number(2)])
        let tap = patch(PatchKind.tap, ["requireFailure": .text(hold.id.uuidString)])
        let runtime = makeRuntime([tap, hold])
        runtime.send(.touchDown(Point2(x: 40, y: 40)))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(Point2(x: 40, y: 40)))
        runtime.tick(dt: frame)
        #expect(output(runtime, tap, "tapped").pulseValue)

        var a = patch(PatchKind.longPress, ["duration": .number(0)])
        var b = patch(PatchKind.longPress, ["duration": .number(0)])
        a.inputs["requireFailure"] = .text(b.id.uuidString)
        b.inputs["requireFailure"] = .text(a.id.uuidString)
        let cyclic = makeRuntime([a, b])
        cyclic.send(.touchDown(Point2(x: 40, y: 40)))
        cyclic.tick(dt: frame)
        #expect(!output(cyclic, a, "pressing").boolValue)
        #expect(!output(cyclic, b, "pressing").boolValue)
        cyclic.send(.touchCancelled(id: 0))
        cyclic.tick(dt: frame)
        cyclic.tick(dt: frame)
        #expect(!cyclic.needsAnotherFrame)
    }

    @Test func lockedPanAndCancellationRegrabTrace() {
        let pan = patch(PatchKind.pan, ["directionalLock": .bool(true)])
        let runtime = makeRuntime([pan])
        let trace = Trace()
        runtime.gestureTrace = { trace.append($0) }
        runtime.send(.touchBegan(id: 9, Point2(x: 40, y: 40)))
        runtime.tick(dt: frame)
        runtime.send(.touchChanged(id: 9, Point2(x: 70, y: 45)))
        runtime.tick(dt: frame)
        runtime.send(.touchChanged(id: 9, Point2(x: 80, y: 90)))
        runtime.tick(dt: frame)
        #expect(output(runtime, pan, "translation").pointValue.y == 0)
        runtime.send(.touchBegan(id: 9, Point2(x: 50, y: 50)))
        runtime.tick(dt: frame)
        #expect(trace.events.contains { $0.action == .cancelled && $0.owner == pan.id && $0.touchID == 9 })
        runtime.send(.touchChanged(id: 9, Point2(x: 80, y: 50)))
        runtime.tick(dt: frame)
        #expect(output(runtime, pan, "panning").boolValue)
        #expect(trace.events.filter { $0.action == .began && $0.owner == pan.id }.count == 2)
    }

    @Test func repeatedViewKeepsItsOwnLockedGesture() {
        var builder = SampleDocuments.Builder(screen: Layer(kind: .screen, children: [
            Layer(name: "Dot", kind: .view, properties: [.size: .size(Size2(width: 60, height: 60))]),
        ]))
        let dot = builder.document.screen.children[0].id
        let loop = builder.add("loop", at: .zero, inputs: ["count": .number(3)])
        let multiply = builder.add("multiply", at: .zero, inputs: ["b": .number(100)])
        let view = builder.view(dot)
        builder.connect(loop, "index", to: multiply, "a")
        builder.connect(multiply, "result", to: view, "x")
        let pan = builder.attach(PatchKind.pan, to: dot, at: .zero)
        let runtime = Runtime(document: builder.document)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        runtime.send(.touchDown(Point2(x: 130, y: 30)))
        runtime.tick(dt: frame)
        runtime.send(.touchMoved(Point2(x: 130, y: 70)))
        runtime.tick(dt: frame)
        #expect(runtime.outputValues(PortRef(node: pan, port: "panning")).map(\.boolValue) == [false, true, false])
    }

    @Test func nestedScrollTransfersAtItsBoundary() {
        var inner = Layer.new(.scrollView, name: "Inner")
        inner.set(.size, .size(Size2(width: 300, height: 120)))
        inner.children = (0..<4).map { _ in
            Layer(kind: .view, properties: [.size: .size(Size2(width: 300, height: 100))])
        }
        var outer = Layer.new(.scrollView, name: "Outer")
        outer.set(.size, .size(Size2(width: 300, height: 300)))
        outer.children = [inner, Layer(kind: .view, properties: [.size: .size(Size2(width: 300, height: 600))])]
        let tap = PatchNode(kind: PatchKind.tap, inputs: ["handoff": .bool(true)], layerID: inner.children[0].id)
        let document = Document(screen: Layer(kind: .screen, children: [outer]), graph: Graph(nodes: [tap]))
        let innerID = document.graph.viewNode(layer: inner.id)!.id
        let outerID = document.graph.viewNode(layer: outer.id)!.id
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        let trace = Trace()
        runtime.gestureTrace = { trace.append($0) }
        runtime.send(.touchDown(Point2(x: 50, y: 50)))
        runtime.tick(dt: frame)
        for step in 1...30 {
            runtime.send(.touchMoved(Point2(x: 50, y: 50 - Double(step) * 20)))
            runtime.tick(dt: frame)
        }
        #expect(trace.events.contains { $0.action == .handoff && $0.owner == innerID && $0.destination == outerID })
        #expect(runtime.outputValue(PortRef(node: outerID, port: "dragging"))?.boolValue == true)
    }

    @Test func panHandsOffToEnclosingScroll() {
        var list = Layer.new(.scrollView, name: "List")
        list.set(.size, .size(Size2(width: 300, height: 300)))
        list.children = (0..<6).map { _ in
            Layer(kind: .view, properties: [.size: .size(Size2(width: 300, height: 100))])
        }
        let pan = PatchNode(kind: PatchKind.pan, position: .zero,
                            inputs: ["direction": .text("Horizontal"), "handoff": .bool(true)],
                            layerID: list.children[0].id)
        let document = Document(screen: Layer(kind: .screen, children: [list]), graph: Graph(nodes: [pan]))
        let scroll = document.graph.viewNode(layer: list.id)!.id
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        let trace = Trace()
        runtime.gestureTrace = { trace.append($0) }
        runtime.send(.touchDown(Point2(x: 100, y: 50)))
        runtime.tick(dt: frame)
        runtime.send(.touchMoved(Point2(x: 130, y: 50)))
        runtime.tick(dt: frame)
        #expect(output(runtime, pan, "panning").boolValue)
        runtime.send(.touchMoved(Point2(x: 130, y: 30)))
        runtime.tick(dt: frame)
        #expect(!output(runtime, pan, "panning").boolValue)
        #expect(runtime.outputValue(PortRef(node: scroll, port: "dragging"))?.boolValue == true)
        #expect(trace.events.contains { $0.action == .handoff && $0.owner == pan.id && $0.destination == scroll && $0.touchID == 0 })
    }
}
