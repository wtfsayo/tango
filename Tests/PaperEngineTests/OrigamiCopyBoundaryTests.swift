import Foundation
import Testing
import PaperEngine
import PaperModel

@Suite struct OrigamiCopyBoundaryTests {
    private func repeatingInput(in body: UUID, layer: LayerID? = nil) -> PatchNode {
        var input = PatchNode(kind: PatchKind.componentInput, inputs: ["loops": .text(PatchKind.repeatComponent)],
                              valueType: .number, layerID: layer)
        input.origamiBodies = [body]
        return input
    }

    @Test func aLoopInsideTheSameBodyDoesNotMultiplyOuterCopiesOnLaterTicks() throws {
        let body = UUID()
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "origamiLoop", inputs: ["count": .number(2)]))
        let outer = graph.add(repeatingInput(in: body))
        let loop = graph.add(PatchNode(kind: "origamiLoop", inputs: ["count": .number(3)]))
        graph.update(loop) { $0.origamiBodies = [body] }
        let inner = graph.add(repeatingInput(in: body))
        graph.connect(from: .init(node: source, port: "index"), to: .init(node: outer, port: "value"))
        graph.connect(from: .init(node: loop, port: "index"), to: .init(node: inner, port: "value"))

        let document = PaperModel.Document(graph: graph)
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        for _ in 0..<3 {
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValues(.init(node: outer, port: "value")) == [.number(0), .number(1)])
            #expect(runtime.outputValues(.init(node: loop, port: "index")) == [0, 1, 2, 0, 1, 2].map(Value.number))
        }
    }

    @Test func splitChildRunsReadTheRepeatDriverOfTheirOwnParentCopy() throws {
        let parent = UUID(), child = UUID()
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "origamiLoop", inputs: ["count": .number(3)]))
        let outer = graph.add(repeatingInput(in: parent))
        let inner = graph.add(repeatingInput(in: child))
        graph.update(inner) { $0.origamiBodies = [parent, child] }
        graph.connect(from: .init(node: source, port: "index"), to: .init(node: outer, port: "value"))
        graph.connect(from: .init(node: outer, port: "value"), to: .init(node: inner, port: "value"))

        // An unrelated patch splits the child into two runs. The second run still
        // needs the parent's scalar, not the three joined rows.
        graph.add(PatchNode(kind: "time"))
        let copy = graph.add(PatchNode(kind: "value", valueType: .number))
        graph.update(copy) { $0.origamiBodies = [parent, child] }
        graph.connect(from: .init(node: inner, port: "value"), to: .init(node: copy, port: "value"))

        let document = PaperModel.Document(graph: graph)
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        for _ in 0..<3 {
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValues(.init(node: copy, port: "value")) == [0, 1, 2].map(Value.number))
        }
    }

    @Test func joinedRowsKeepTheFirstThousandInCopyOrder() throws {
        let body = UUID()
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "origamiLoop", inputs: ["count": .number(3)]))
        let input = graph.add(repeatingInput(in: body))
        let loop = graph.add(PatchNode(kind: "origamiLoop", inputs: ["count": .number(400)]))
        let point = graph.add(PatchNode(kind: "makePoint"))
        for id in [loop, point] { graph.update(id) { $0.origamiBodies = [body] } }
        graph.connect(from: .init(node: source, port: "index"), to: .init(node: input, port: "value"))
        graph.connect(from: .init(node: input, port: "value"), to: .init(node: point, port: "x"))
        graph.connect(from: .init(node: loop, port: "index"), to: .init(node: point, port: "y"))

        let document = PaperModel.Document(graph: graph)
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        let rows = runtime.outputValues(.init(node: point, port: "point"))
        #expect(rows.count == 1_000)
        #expect(rows.enumerated().allSatisfy { index, value in
            value == .point(Point2(x: Double(index / 400), y: Double(index % 400)))
        })
    }

    @Test func anEmptyLoopKeepsOneLayerCopyWithoutInventingAnInputRow() throws {
        let box = Layer(name: "Box", kind: .view)
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "origamiLoop", inputs: ["count": .number(2)]))
        let input = graph.add(repeatingInput(in: UUID(), layer: box.id))
        graph.connect(from: .init(node: source, port: "index"), to: .init(node: input, port: "value"))

        let document = PaperModel.Document(screen: Layer(kind: .screen, children: [box]), graph: graph)
        var reopened = try PaperModel.Document.decode(from: document.encoded())
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        #expect(runtime.resolved.instanceCounts()[box.id] == 2)

        reopened.graph.update(source) { $0.inputs["count"] = .number(0) }
        runtime.update(document: reopened)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(.init(node: input, port: "value")).isEmpty)
        #expect(runtime.resolved.instanceCounts()[box.id] == 1)
    }
}
