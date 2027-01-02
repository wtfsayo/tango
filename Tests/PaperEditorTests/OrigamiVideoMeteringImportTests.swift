import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@MainActor @Suite struct OrigamiVideoMeteringImportTests {
    private typealias Fixture = OrigamiStructureImportTests

    @Test(arguments: ["synchronous", "asynchronous", "legacy"])
    func videoFileMetersTheAttachedPlayerAfterReopening(_ mode: String) throws {
        let legacy = mode == "legacy"
        let data = Fixture.file([
            .init(id: 1, builtin: 7007, name: "Clip", inputs: [
                .init(id: 11, tag: 23, type: 8, literal: .text("clip.mov")),
                .init(id: 12, tag: 141, type: 5, literal: .bool(true)),
                .init(id: 13, tag: 147, type: 6, literal: .integer(mode == "synchronous" ? 0 : 1)),
            ], outputs: [.init(id: 14, tag: legacy ? 0 : 1005, type: 24, subtype: 1, name: legacy ? "Metering" : "Renamed")]),
            .init(id: 2, builtin: 7111, name: "Meter", inputs: [
                .init(id: 21, tag: 1, type: 24, subtype: 1),
                .init(id: 22, tag: 3, type: 6, literal: .integer(1)),
            ], outputs: [.init(id: 23, tag: 11, type: 0)]),
            .init(id: 3, builtin: 4001, name: "Level", inputs: [.init(id: 31, tag: 1, type: 0)],
                  outputs: [.init(id: 32, tag: 2, type: 0)]),
        ], cables: [((1, 14), (2, 21)), ((2, 23), (3, 31))])
        let imported = try OrigamiImport.load(data)
        var document = try DocumentPackage(fileWrapper: imported.package.fileWrapper()).document
        let layer = try #require(document.screen.children.first { $0.kind == .video })
        let meter = try #require(document.graph.nodes.first { $0.kind == OrigamiAudioMetering.kind })
        let level = try #require(document.graph.nodes.first { $0.name == "Level" })
        let output = PortRef(node: level.id, port: "value")
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.videoMeteringRequests.count == 1)
        let requested = try #require(runtime.videoMeteringRequests.first)
        #expect(requested.layer == layer.id && requested.instance == 0)
        #expect(!runtime.capabilities.contains(.microphone))
        #expect(runtime.soundMeteringRequests.isEmpty)
        #expect(runtime.outputValue(output) == .number(0))

        runtime.videoMetering = { hit in
            hit == requested ? AudioMeteringInfo(peakPowerLevel: -2, averagePowerLevel: -12, fft: [-8]) : nil
        }
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(output) == .number(-12))
        #expect(runtime.outputValue(.init(node: meter.id, port: "peak")) == .number(-2))
        #expect(runtime.outputValue(.init(node: meter.id, port: "bands")) == .array([.number(-8), .number(-8), .number(-8)]))

        document.graph.disconnect(input: .init(node: meter.id, port: "metering"))
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.videoMeteringRequests.isEmpty)
        #expect(runtime.outputValue(output) == .number(0))
    }

    @Test(arguments: [UInt64(7012), UInt64(7021)])
    func streamAndLottieDoNotPublishMetering(_ builtin: UInt64) throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        let layer = Layer(kind: builtin == 7012 ? .video : .lottie)
        graph.patches[1] = .init(builtin: builtin, prototype: "", name: "Clip", inputs: [], outputs: [
            .init(id: 11, name: "Metering", type: 24, subtype: 1, tag: 1005),
        ])
        graph.patchOrder = [1]
        graph.layers[1] = layer
        graph.nodes[1] = PatchNode(kind: PatchKind.view, layerID: layer.id)
        graph.connections = [(1, 11, 2, 21)]
        var cables: [Connection] = []
        try graph.connectMedia(screen: Layer(kind: .screen, children: [layer]), cables: &cables)
        #expect(graph.routedOutputs[1]?[11] == nil)
    }
}
