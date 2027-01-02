import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@MainActor @Suite struct OrigamiPlaybackTagTests {
    private typealias Fixture = OrigamiStructureImportTests

    @Test func sparseVideoInputsSwitchClocksAndKeepTheirStoredValues() throws {
        let data = Fixture.file([
            .init(id: 1, builtin: 7007, name: "Video File", inputs: [
                .init(id: 11, tag: 23, type: 8, literal: .text("stored.mov")),
                .init(id: 12, tag: 146, type: 0, literal: .number(0.25)),
                .init(id: 13, tag: 147, type: 6, literal: .integer(0), name: "Play"),
                .init(id: 14, tag: 1, type: 5, literal: .bool(true)),
                .init(id: 15, tag: 144, type: 0, literal: .number(1), name: "Scrub"),
            ], outputs: [.init(id: 16, tag: 1001, type: 0)]),
            .init(id: 2, builtin: 4001, name: "Source", inputs: [.init(id: 21, tag: 1, type: 11, literal: .text("live.mov"))],
                  outputs: [.init(id: 22, tag: 2, type: 11)]),
            .init(id: 3, builtin: 4001, name: "Mode", inputs: [.init(id: 31, tag: 1, type: 0, literal: .number(1))],
                  outputs: [.init(id: 32, tag: 2, type: 0)]),
            .init(id: 4, builtin: 4001, name: "Level", inputs: [.init(id: 41, tag: 1, type: 0, literal: .number(0.5))],
                  outputs: [.init(id: 42, tag: 2, type: 0)]),
            .init(id: 5, builtin: 4001, name: "Show", inputs: [.init(id: 51, tag: 1, type: 5, literal: .bool(true))],
                  outputs: [.init(id: 52, tag: 2, type: 5)]),
        ], cables: [((2, 22), (1, 11)), ((3, 32), (1, 13)), ((4, 42), (1, 12)), ((4, 42), (1, 15)), ((5, 52), (1, 14))])
        let result = try OrigamiImport.load(data)
        #expect(!result.warnings.contains { $0.contains("omitted") }, "\(result.warnings)")
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let layer = try #require(document.screen.children.first { $0.kind == .video })
        let mode = try #require(document.graph.nodes.first { $0.name == "Mode" })
        let clock = try #require(document.graph.nodes.first { $0.kind == "origamiVideoClock" })
        let runtime = Runtime(document: document)
        runtime.videoPlayerTime = { _ in 1.25 }
        runtime.setVideoDuration(4, for: "live.mov")
        for _ in 0..<5 { runtime.tick(dt: 0.1) }
        let view = try #require(runtime.resolved.find(layer.id))
        #expect(view.value(.video) == .text("live.mov"))
        #expect(view.value(.volume) == .number(0.5))
        #expect(view.value(.playbackRate) == .number(0.5))
        #expect(view.usesPlayerClock)
        #expect(view.playhead?.time == 1.25)
        document.graph.update(mode.id) { $0.inputs["value"] = .number(0) }
        runtime.update(document: document)
        runtime.tick(dt: 0.1)
        #expect(runtime.resolved.find(layer.id)?.usesPlayerClock == false)
        document.graph.disconnect(input: .init(node: clock.id, port: "video"))
        runtime.update(document: document)
        runtime.tick(dt: 0.1)
        #expect(runtime.resolved.find(layer.id)?.value(.video) == .text("stored.mov"))
    }

    @Test(arguments: ["synchronous", "asynchronous", "lottie", "legacy"])
    func renamedControlsAndReadingsSurviveReopening(_ mode: String) throws {
        let lottie = mode == "lottie", legacy = mode == "legacy"
        let file = lottie ? "42.json" : "42.mov"
        let type: UInt64 = lottie ? 27 : 8
        var b = OrigamiFixture.Builder()
        let root = b.file([2, 4]), resources = b.vector(1), info = b.table(9, [0, 1, 8])
        b.link(b.slot(root, 2), resources)
        b.link(resources + 4, info)
        b.number(b.slot(info, 0), 42, 8)
        b.number(b.slot(info, 1), type, 1)
        let filename = b.string(file)
        b.link(b.slot(info, 8), filename)
        var controls: [Fixture.SourcePort] = [
            .init(id: 11, tag: lottie ? 505 : 23, type: type, literal: .integer(42), name: "Play"),
            .init(id: 12, tag: 141, type: 5, literal: .bool(false), name: "Video"),
            .init(id: 13, tag: 144, type: 0, literal: .number(2), name: "Loop"),
            .init(id: 14, tag: 145, type: 5, literal: .bool(false), name: "Rate"),
            .init(id: 15, tag: 142, type: 5, literal: .bool(true), name: "Play"),
            .init(id: 16, tag: 143, type: 0, literal: .number(1), name: "Scrub"),
        ]
        if !lottie {
            controls.append(.init(id: 17, tag: 146, type: 0, literal: .number(0.25)))
            controls.append(.init(id: 18, tag: 147, type: 6, literal: .integer(mode == "asynchronous" ? 1 : 0), name: "Volume"))
        }
        if legacy {
            let names = ["Video", "Play", "Rate", "Loop", "Scrub", "Scrub Time", "Volume", "Playback"]
            for index in controls.indices {
                controls[index].tag = 0
                controls[index].name = names[index]
            }
        }
        let graph = Fixture.body(&b, [
            .init(id: 1, builtin: lottie ? 7021 : 7007, name: "Clip", inputs: controls, outputs: [
                .init(id: 19, tag: 1002, type: 0, name: "Current Time"),
                .init(id: 20, tag: 1001, type: 0, name: "Duration"),
                .init(id: 21, tag: 1004, type: 2, subtype: 2, name: "Current Time"),
            ]),
            .init(id: 2, builtin: 4001, name: "Target", inputs: [.init(id: 22, tag: 1, type: 0, literal: .number(3))],
                  outputs: [.init(id: 23, tag: 2, type: 0)]),
            .init(id: 3, builtin: 4001, name: "Length", inputs: [.init(id: 31, tag: 1, type: 0)],
                  outputs: [.init(id: 32, tag: 2, type: 0)]),
            .init(id: 4, builtin: 4001, name: "Cursor", inputs: [.init(id: 41, tag: 1, type: 0)],
                  outputs: [.init(id: 42, tag: 2, type: 0)]),
        ], cables: [((2, 23), (1, 16)), ((1, 19), (3, 31)), ((1, 20), (4, 41))])
        b.link(b.slot(root, 4), graph)
        let archive = OrigamiFixture.zip([("Clip.diamond/graph", b.data), ("Clip.diamond/resources/" + file, Data([1]))])
        var size: PortRef?
        let result = try OrigamiImport.load(archive, sourceProfile: .sRGB, preview: nil) {
            size = $0.routedOutputs[1]?[21]
        }
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let layer = try #require(document.screen.children.first { $0.kind.hasPlayhead })
        #expect(layer.value(.video) == .text(file))
        #expect(layer.value(.playing) == .bool(false))
        #expect(layer.value(.loops) == .bool(false))
        #expect(layer.value(.playbackRate) == .number(2))
        if !lottie { #expect(layer.value(.volume) == .number(0.25)) }
        let target = try #require(document.graph.nodes.first { $0.name == "Target" })
        let length = try #require(document.graph.nodes.first { $0.name == "Length" })
        let cursor = try #require(document.graph.nodes.first { $0.name == "Cursor" })
        let dimensions = Size2(width: 120, height: 80)
        let runtime = Runtime(document: document)
        runtime.setVideoDuration(8, for: file)
        runtime.setVideoSize(dimensions, for: file)
        for _ in 0..<5 { runtime.tick(dt: 0.1) }
        let naturalSize = try #require(size)
        #expect(runtime.outputValue(naturalSize) == .size(dimensions))
        #expect(runtime.outputValue(.init(node: length.id, port: "value")) == .number(8))
        #expect(runtime.outputValue(.init(node: cursor.id, port: "value")) == .number(3))
        document.graph.update(target.id) { $0.inputs["value"] = .number(5) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: cursor.id, port: "value")) == .number(5))
        #expect(runtime.resolved.find(layer.id)?.playhead?.time == 5)
        let adapter = try #require(document.graph.nodes.first { $0.kind == "origamiVideoClock" || $0.kind == "origamiVideoScrub" })
        let synchronous = mode == "synchronous" || legacy
        #expect(adapter.kind == (synchronous ? "origamiVideoClock" : "origamiVideoScrub"))
        document.graph.disconnect(input: .init(node: adapter.id, port: synchronous ? "scrubTime" : "time"))
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: cursor.id, port: "value")) == .number(1))
    }
}
