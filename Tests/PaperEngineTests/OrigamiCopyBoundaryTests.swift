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

    @Test func eachCopyOwnsItsDetectorVoiceAndSoundUntilItLeavesTheLoop() throws {
        let body = UUID()
        let picture = Layer(kind: .image, properties: [.size: .size(Size2(width: 100, height: 100)), .contentMode: .text("Stretch")])
        var graph = Graph()
        let driver = graph.add(PatchNode(kind: "origamiLoop", inputs: ["count": .number(2)]))
        let input = graph.add(repeatingInput(in: body))
        let scan = graph.add(PatchNode(kind: "origamiSaliencyDetection", inputs: ["layer": .text(picture.id.uuidString)]))
        let speech = graph.add(PatchNode(kind: "origamiSpeechSynthesis", inputs: ["text": .text("First second")]))
        let audio = graph.add(PatchNode(kind: OrigamiSoundPlayback.kind, inputs: ["sound": .text("tone.wav")]))
        for id in [scan, speech, audio] { graph.update(id) { $0.origamiBodies = [body] } }
        graph.connect(from: .init(node: driver, port: "index"), to: .init(node: input, port: "value"))
        graph.connect(from: .init(node: input, port: "value"), to: .init(node: scan, port: "type"))
        graph.connect(from: .init(node: input, port: "value"), to: .init(node: speech, port: "language"))
        var doc = PaperModel.Document(screen: Layer(kind: .screen, children: [picture]), graph: graph)
        let runtime = Runtime(document: try PaperModel.Document.decode(from: doc.encoded()))
        runtime.tick(dt: 0)
        let requests = runtime.imageDetection.requests.values.sorted { $0.settings < $1.settings }
        try #require(requests.map(\.settings) == [0, 1])
        let pixels = Size2(width: 200, height: 200)
        let region = OrigamiSaliencyDetection.Feature(position: .zero, size: .init(x: 50, y: 12))
        requests[0].apply(.saliency([region, region]), pixels: pixels, scanned: pixels, screenScale: 1)
        requests[1].apply(.saliency([.init(error: "Unavailable")]), pixels: pixels, scanned: pixels, screenScale: 1)
        let voices = runtime.speechSynthesis.order.compactMap { runtime.speechSynthesis.requests[$0] }
        try #require(voices.count == 2)
        voices[0].highlight(NSRange(location: 0, length: 5))
        voices[1].highlight(NSRange(location: 6, length: 6))
        let players = runtime.soundPlayback.map(\.player)
        try #require(players.count == 2 && players[0] != players[1])
        runtime.setSoundStatus([players[1]: .init(currentTime: 2, duration: 4, playing: true)])
        runtime.tick(dt: 0)
        func values(_ id: NodeID, _ port: String) -> [Value] { runtime.outputValues(.init(node: id, port: port)) }
        #expect(values(scan, "size") == [.point(.init(x: 25, y: 6)), .point(.init(x: 25, y: 6)), .point(.zero)])
        #expect(values(scan, "detected") == [.bool(true), .bool(false)])
        #expect(values(scan, "errorDescription") == [.text(""), .text("Unavailable")])
        #expect(values(speech, "currentText") == [.text("First"), .text("second")])
        #expect(values(audio, "currentTime") == [.number(0), .number(2)])

        for count in [1.0, 2.0] {
            doc.graph.update(driver) { $0.inputs["count"] = .number(count) }
            runtime.update(document: doc)
            runtime.tick(dt: 0)
            #expect(runtime.soundPlayback.first?.player == players[0])
            #expect(!runtime.soundPlayback.contains { $0.player == players[1] })
            #expect(runtime.imageDetection.requests.values.contains { $0 === requests[0] })
            #expect(!runtime.imageDetection.requests.values.contains { $0 === requests[1] })
        }
        #expect(values(scan, "error") == [.bool(false), .bool(false)])
        #expect(values(speech, "currentText") == [.text("First"), .text("")])
        #expect(values(audio, "currentTime") == [.number(0), .number(0)])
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
