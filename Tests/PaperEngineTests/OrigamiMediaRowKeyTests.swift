import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Origami keeps a Snapshot's request per loop index, and captures the layer its Layer loop
/// names at that index (SnapshotPatch.cpp). Rows, component copies and patches that share one
/// Identity literal ask for their own pictures and requests.
@Suite struct OrigamiMediaRowKeyTests {
    private func reopened(_ document: Document) throws -> Document {
        try JSONDecoder().decode(Document.self, from: JSONEncoder().encode(document))
    }

    private func requests(_ effects: [DeviceEffect]) -> [(layer: String, instance: Int, request: UUID)] {
        effects.compactMap { effect in
            guard case let .snapshot(layer, instance, request) = effect else { return nil }
            return (layer, instance, request)
        }
    }

    @Test func snapshotRowsAndCopiesCaptureTheirOwnRepetition() throws {
        let card = UUID().uuidString
        let targets = [card, card, ""]
        for repeated in [false, true] {
            var graph = Graph()
            let layers = graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array(targets.map(Value.text))], valueType: .text))
            let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("s")]))
            let snapshot = graph.add(PatchNode(kind: "origamiSnapshot", inputs: ["identity": .text("shared")]))
            var from = PortRef(node: layers, port: "value")
            if repeated {
                let body = UUID()
                graph.update(snapshot) { $0.origamiBodies = [body] }
                var input = PatchNode(kind: PatchKind.componentInput, inputs: ["loops": .text(PatchKind.repeatComponent)], valueType: .text)
                input.origamiBodies = [body]
                let boundary = graph.add(input)
                graph.connect(from: from, to: .init(node: boundary, port: "value"))
                from = .init(node: boundary, port: "value")
            }
            graph.connect(from: from, to: .init(node: snapshot, port: "layer"))
            graph.connect(from: .init(node: key, port: "pressed"), to: .init(node: snapshot, port: "sample"))
            var document = try reopened(Document(graph: graph))
            let runtime = Runtime(document: document)
            let image = PortRef(node: snapshot, port: "image")
            runtime.tick(dt: 0)
            #expect(runtime.takeEffects().isEmpty)

            func sample() -> [UUID] {
                runtime.send(.keyDown("s"))
                runtime.tick(dt: 1 / 60)
                let asked = requests(runtime.takeEffects())
                runtime.send(.keyUp("s"))
                runtime.tick(dt: 1 / 60)
                return asked.map(\.request)
            }
            func answer(_ asked: [UUID]) {
                for request in asked { runtime.receiveSnapshot(request, succeeded: true) }
                runtime.tick(dt: 1 / 60)
            }

            // Each row asks for its own repetition; the empty Layer is the root.
            runtime.send(.keyDown("s"))
            runtime.tick(dt: 1 / 60)
            let asked = requests(runtime.takeEffects())
            #expect(asked.map(\.layer) == targets && asked.map(\.instance) == [0, 1, 2], "repeated: \(repeated)")
            runtime.send(.keyUp("s"))
            runtime.tick(dt: 1 / 60)
            let first = asked.map(\.request)
            #expect(Set(first).count == 3)
            #expect(runtime.outputValues(image) == Array(repeating: Value.text(""), count: 3))
            answer(first)
            #expect(runtime.outputValues(image) == first.map { .text(OrigamiSnapshot.name(for: $0)) }, "repeated: \(repeated)")

            // Rows dropped while they wait let their late answers go; the row that stays takes
            // its own. Made again, a row asks anew and never names a picture an earlier row had.
            let pending = sample()
            #expect(runtime.outputValues(image) == first.map { .text(OrigamiSnapshot.name(for: $0)) })
            document.graph.update(layers) { $0.inputs["array"] = .array([Value.text(card)]) }
            runtime.update(document: try reopened(document))
            runtime.tick(dt: 1 / 60)
            answer(pending)
            #expect(runtime.outputValues(image) == [.text(OrigamiSnapshot.name(for: pending[0]))], "repeated: \(repeated)")
            #expect(Set(runtime.takeDroppedSnapshots()) == Set(pending.dropFirst().map(OrigamiSnapshot.name(for:))), "repeated: \(repeated)")
            document.graph.update(layers) { $0.inputs["array"] = .array(targets.map(Value.text)) }
            runtime.update(document: try reopened(document))
            runtime.tick(dt: 1 / 60)
            let again = sample()
            answer(again)
            let names = runtime.outputValues(image).map(\.textValue)
            #expect(names == again.map(OrigamiSnapshot.name(for:)))
            #expect(Set(first + pending + again).count == 9, "repeated: \(repeated)")

            // A restart forgets what waited, and its answers go too.
            let restarted = sample()
            runtime.restart()
            runtime.tick(dt: 0)
            answer(restarted)
            #expect(runtime.outputValues(image) == Array(repeating: Value.text(""), count: 3))
            #expect(Set(runtime.takeDroppedSnapshots()) == Set(restarted.map(OrigamiSnapshot.name(for:))))
        }
    }

    /// Two Snapshots with the same Identity (two instances of one component keep the literal
    /// the import gave their definition) never share a picture.
    @Test func snapshotsSharingAnIdentityNameTheirOwnPictures() {
        var graph = Graph()
        let start = graph.add(PatchNode(kind: "startPulse"))
        let snapshots = (0..<2).map { _ in
            graph.add(PatchNode(kind: "origamiSnapshot", inputs: ["identity": .text("shared")]))
        }
        for snapshot in snapshots {
            graph.connect(from: .init(node: start, port: "pulse"), to: .init(node: snapshot, port: "sample"))
        }
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        let asked = requests(runtime.takeEffects())
        #expect(asked.count == 2 && asked.allSatisfy { $0.layer.isEmpty && $0.instance == 0 })
        for request in asked { runtime.receiveSnapshot(request.request, succeeded: true) }
        runtime.tick(dt: 1 / 60)
        let names = snapshots.map { runtime.outputValue(.init(node: $0, port: "image"))!.textValue }
        #expect(names[0] != names[1])
        #expect(Set(names) == Set(asked.map { OrigamiSnapshot.name(for: $0.request) }))
    }

    /// Sample Camera and the static Map name each row's picture, and a Map row's request, by
    /// its own path: one row's request never cancels another's, nor a twin patch's.
    @Test func sampleCameraAndMapRowsKeepTheirOwnKeys() {
        var graph = Graph()
        let streams = ["capture:stream:1", "capture:stream:2"]
        let frames = graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array(streams.map(Value.text))], valueType: .text))
        let sample = graph.add(PatchNode(kind: "origamiCameraSample", inputs: ["sample": .bool(true), "identity": .text("shared")]))
        graph.connect(from: .init(node: frames, port: "value"), to: .init(node: sample, port: "value"))
        let widths = graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([100, 200].map(Value.number))], valueType: .number))
        let map = graph.add(PatchNode(kind: "origamiMap", inputs: ["identity": .text("shared")]))
        graph.connect(from: .init(node: widths, port: "value"), to: .init(node: map, port: "width"))
        let twin = graph.add(PatchNode(kind: "origamiMap", inputs: ["identity": .text("shared")]))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)

        let held = runtime.outputValues(.init(node: sample, port: "value")).map(\.textValue)
        #expect(held.count == 2 && held[0] != held[1])
        #expect(held.allSatisfy { ResolvedLayer.isCameraFrame($0) })
        let effects = runtime.takeEffects()
        for (stream, name) in zip(streams, held) {
            #expect(effects.contains(.freezeImage(source: stream, name: name)))
        }
        var requests: [(id: String, name: String, width: Double)] = []
        for case let .mapSnapshot(id, name, _, _, size, _) in effects { requests.append((id, name, size.width)) }
        let pictures = runtime.outputValues(.init(node: map, port: "image")).map(\.textValue)
            + runtime.outputValues(.init(node: twin, port: "image")).map(\.textValue)
        #expect(Set(requests.map(\.name)) == Set(pictures))
        #expect(requests.map(\.width).sorted() == [100, 200, 300])
        #expect(Set(requests.map(\.id)).count == 3 && Set(pictures).count == 3)
        runtime.restart()
        runtime.tick(dt: 0)
        let fresh = runtime.outputValues(.init(node: sample, port: "value"))
            + runtime.outputValues(.init(node: map, port: "image"))
            + runtime.outputValues(.init(node: twin, port: "image"))
        #expect(fresh.count == 5 && fresh.allSatisfy { !$0.textValue.isEmpty })
        #expect(Set(fresh.map(\.textValue)).isDisjoint(with: held + pictures))
    }
}
