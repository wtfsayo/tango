import Foundation
import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiMediaTests {
    @Test func meterReceivesActualSpectrumAndResolution() {
        var graph = Graph()
        let microphone = graph.add(PatchNode(kind: "microphone"))
        let pack = graph.add(PatchNode(kind: "origamiMicrophone", inputs: ["enable": .bool(true)]))
        let meter = graph.add(PatchNode(kind: "origamiAudioMeter", inputs: ["resolution": .number(3)]))
        for port in ["spectrum", "level", "peak"] {
            graph.connect(from: .init(node: microphone, port: port), to: .init(node: pack, port: port))
        }
        graph.connect(from: .init(node: pack, port: "metering"), to: .init(node: meter, port: "metering"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.setDevice("microphone.spectrum", .array([0.1, 0.3, 0.4, 0.6, 0.8, 1.0].map(Value.number)))
        runtime.setDevice("microphone.level", .number(1))
        runtime.setDevice("microphone.peak", .number(1))
        runtime.tick(dt: 0)
        let bands = runtime.outputValue(.init(node: meter, port: "bands"))!.arrayValue.map(\.numberValue)
        #expect(bands.count == 3)
        #expect(abs(bands[0] - 0.2) < 0.00001)
        #expect(abs(bands[1] - 0.5) < 0.00001)
        #expect(abs(bands[2] - 0.9) < 0.00001)
        #expect(runtime.outputValue(.init(node: meter, port: "volume")) == .number(1))
    }

    @Test func videoScrubHoldsTheLastRequestedSeek() {
        var graph = Graph()
        let mic = graph.add(PatchNode(kind: "microphone"))
        let scrub = graph.add(PatchNode(kind: "origamiVideoScrub"))
        graph.connect(from: .init(node: mic, port: "available"), to: .init(node: scrub, port: "scrub"))
        graph.connect(from: .init(node: mic, port: "level"), to: .init(node: scrub, port: "time"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.setDevice("microphone.available", .bool(true))
        runtime.setDevice("microphone.level", .number(0.4))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: scrub, port: "time")) == .number(0.4))
        runtime.setDevice("microphone.available", .bool(false))
        runtime.setDevice("microphone.level", .number(0.8))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: scrub, port: "time")) == .number(0.4))
    }

    @Test func cameraSamplingFreezesTheCurrentFrame() {
        var graph = Graph()
        let camera = graph.add(PatchNode(kind: "camera"))
        let sample = graph.add(PatchNode(kind: "origamiCameraSample", inputs: [
            "sample": .bool(true), "identity": .text("sample"),
        ]))
        graph.connect(from: .init(node: camera, port: "stream"), to: .init(node: sample, port: "value"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.setDevice("camera.stream", .text("capture:stream:1"))
        runtime.tick(dt: 0)
        let image = runtime.outputValue(.init(node: sample, port: "value"))!.textValue
        #expect(runtime.takeEffects().contains(.freezeImage(source: "capture:stream:1", name: image)))
        runtime.setDevice("camera.stream", .text("capture:stream:2"))
        runtime.tick(dt: 1 / 60)
        let next = runtime.outputValue(.init(node: sample, port: "value"))!.textValue
        #expect(next != image)
        #expect(runtime.takeEffects().contains(.freezeImage(source: "capture:stream:2", name: next)))
    }

    @Test func snapshotRequestsSelectedViewOnlyOnPulse() {
        var graph = Graph()
        let start = graph.add(PatchNode(kind: "startPulse"))
        let layer = UUID().uuidString
        let snapshot = graph.add(PatchNode(kind: "origamiSnapshot", inputs: ["layer": .text(layer), "identity": .text("test")]))
        graph.connect(from: .init(node: start, port: "pulse"), to: .init(node: snapshot, port: "sample"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        let image = runtime.outputValue(.init(node: snapshot, port: "image"))!.textValue
        #expect(runtime.takeEffects().contains(.snapshot(layer: layer, name: image)))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.takeEffects().isEmpty)
    }
}
