import Foundation
import PaperModel
import Testing
@testable import PaperEngine

@Suite struct OrigamiVideoMeteringTests {
    @Test(arguments: [false, true])
    func eachVideoCopyRequestsAndHoldsItsOwnLevels(insideComponent: Bool) throws {
        let video = Layer(kind: .video, properties: [.video: .text("clip.mov")])
        var doc = PaperModel.Document(screen: Layer(kind: .screen, children: [video]))
        let view = try #require(doc.graph.viewNode(layer: video.id))
        let driver = doc.graph.add(PatchNode(kind: "origamiLoop", inputs: ["count": .number(2)]))
        let reader = doc.graph.add(PatchNode(kind: OrigamiVideoMetering.kind, layerID: video.id))
        let meter = doc.graph.add(PatchNode(kind: OrigamiAudioMetering.kind, inputs: ["format": .number(1)]))
        let volume = PortRef(node: meter, port: "volume")
        let peak = PortRef(node: meter, port: "peak")
        var index = PortRef(node: driver, port: "index")
        if insideComponent {
            let body = UUID()
            let input = doc.graph.add(PatchNode(kind: PatchKind.componentInput,
                                                inputs: ["loops": .text(PatchKind.repeatComponent)], valueType: .number))
            for id in [input, reader, meter] { doc.graph.update(id) { $0.origamiBodies = [body] } }
            doc.graph.connect(from: index, to: .init(node: input, port: "value"))
            index = .init(node: input, port: "value")
        }
        doc.graph.connect(from: index, to: .init(node: view.id, port: "x"))
        doc.graph.connect(from: .init(node: reader, port: "metering"), to: .init(node: meter, port: "metering"))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: doc.encoded()))
        let first = ResolvedLayer.Hit(layer: video.id, instance: 0)
        let second = ResolvedLayer.Hit(layer: video.id, instance: 1)
        for _ in 0..<2 { runtime.tick(dt: 0) }
        #expect(runtime.videoMeteringRequests == [first, second])
        #expect(runtime.outputValues(volume) == [.number(0), .number(0)])
        #expect(runtime.needsAnotherFrame)
        runtime.videoMetering = { hit in
            if hit == first { return .init(peakPowerLevel: -6, averagePowerLevel: -18) }
            if hit == second { return .init(peakPowerLevel: nil, averagePowerLevel: -35) }
            return nil
        }
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(volume) == [.number(-18), .number(-35)])
        #expect(runtime.outputValues(peak) == [.number(-6), .number(0)])
        runtime.videoMetering = { hit in hit == second ? .init(peakPowerLevel: 0, averagePowerLevel: -10) : nil }
        for _ in 0..<3 {
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValues(volume) == [.number(-18), .number(-10)])
        }
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(volume) == [.number(0), .number(-10)])
        #expect(runtime.videoMeteringRequests == [first, second])

        doc.graph.update(driver) { $0.inputs["count"] = .number(1) }
        runtime.update(document: doc)
        for _ in 0..<2 { runtime.tick(dt: 1 / 60) }
        #expect(runtime.videoMeteringRequests == [first])
        #expect(runtime.outputValues(volume) == [.number(0)])
        runtime.restart()
        #expect(runtime.videoMeteringRequests.isEmpty)
    }

    @Test func anUnconnectedVideoReaderDoesNotRequestOrPoll() {
        let video = Layer(kind: .video, properties: [.playing: .bool(false)])
        let reader = PatchNode(kind: OrigamiVideoMetering.kind, layerID: video.id)
        let doc = PaperModel.Document(screen: Layer(kind: .screen, children: [video]), graph: Graph(nodes: [reader]))
        let runtime = Runtime(document: doc)
        runtime.videoMetering = { _ in Issue.record("An unconnected reader polled the host"); return nil }
        for _ in 0..<3 { runtime.tick(dt: 0) }
        #expect(runtime.videoMeteringRequests.isEmpty)
        #expect(!runtime.needsAnotherFrame)
    }
}
