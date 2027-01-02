import Foundation
import Testing
@testable import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiScrollPortImportTests {
    private let frame = 1.0 / 60

    @Test func unlabeledStockDragClipsPositionButReportsFullTravelAndResetsAfterReopening() throws {
        // The binary fixture omits port labels entirely, including the two 64-bit size outputs.
        let data = OrigamiSoundPlayerImportTests.file([
            .init(id: 1, builtin: 0, prototype: "origami.DragSettings", name: "Bounds", inputs: [
                .init(id: 11, tag: 103, type: 1, literal: .point(25, 60), subtype: 1),
                .init(id: 12, tag: 101, type: 5, literal: .bool(true)),
                .init(id: 13, tag: 102, type: 1, literal: .point(-20, -5), subtype: 1),
                .init(id: 14, tag: 105, type: 0, literal: .number(15)),
                .init(id: 15, tag: 104, type: 5, literal: .bool(false)),
            ], outputs: [.init(id: 16, tag: 1001, type: 13)]),
            .init(id: 2, builtin: 0, prototype: "origami.Drag", name: "Drag", inputs: [
                .init(id: 21, tag: 103, type: 1, literal: .point(10, 4), subtype: 1),
                .init(id: 22, tag: 104, type: 13), .init(id: 23, tag: 102, type: 13, subtype: 1),
                .init(id: 24, tag: 106, type: 5, subtype: 1), .init(id: 25, tag: 2, type: 5, literal: .bool(true)),
            ], outputs: [
                .init(id: 26, tag: 16_882_166_443_677_895_069, type: 17),
                .init(id: 27, tag: 101, type: 1, subtype: 1),
                .init(id: 28, tag: 3_119_043_996_259_391_473, type: 17),
            ]),
        ], cables: [((1, 16), (2, 22))])
        var source = OrigamiGraph(data: data, assets: [:])
        var document = try source.load()
        let position = try #require(source.routedOutputs[2]?[27])
        let translation = try #require(source.routedOutputs[2]?[26])
        let velocity = try #require(source.routedOutputs[2]?[28])
        let reset = try #require(source.routedInputs[2]?[24])
        let key = document.graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("r")]))
        document.graph.connect(from: .init(node: key, port: "pressed"), to: reset)
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: frame)
        runtime.send(.touchBegan(id: 1, Point2(x: 80, y: 100)))
        runtime.tick(dt: frame)
        runtime.send(.touchChanged(id: 1, Point2(x: 110, y: 80)))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(position) == .point(Point2(x: 25, y: -5)))
        #expect(runtime.outputValue(translation) == .size(Size2(width: 30, height: -20)))
        #expect(runtime.outputValue(velocity) == .size(Size2(width: 1800, height: 1200)))
        runtime.send(.touchEnded(id: 1, Point2(x: 110, y: 80)))
        runtime.tick(dt: frame)
        runtime.send(.keyDown("r"))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(position) == .point(Point2(x: 10, y: 4)))
    }

    @Test(arguments: [true, false])
    func scrollJumpsAfterReopeningWithRenamedTaggedOrLegacyNamedSettings(tagged: Bool) throws {
        var source = OrigamiGraph(data: OrigamiCabledScrollImportTests.graph(), assets: [:])
        source.patchOrder = [60]
        source.patches[60] = .init(builtin: tagged ? 7503 : 0, prototype: tagged ? "" : "builtin.layer.scroll.settings",
                                   name: "Jump", inputs: [
            .init(id: 601, name: tagged ? "Jump Position X" : "Jump Position Y", defaultValue: .number(-175), type: 0, tag: tagged ? 1031 : 0),
            .init(id: 602, name: tagged ? "" : "Jump to Y", type: 5, subtype: 1, tag: tagged ? 1011 : 0),
            .init(id: 603, name: tagged ? "Page Padding" : "Content Size", defaultValue: .size(Size2(width: 200, height: 2000)), type: 1, tag: tagged ? 1042 : 0),
            .init(id: 604, name: tagged ? "Direction Locking" : "Page Size", defaultValue: .size(Size2(width: 100, height: 150)), type: 1, tag: tagged ? 1041 : 0),
        ], outputs: [.init(id: 605, name: tagged ? "" : "Settings", type: 13, tag: tagged ? 1050 : 0)])
        source.connections = [(60, 605, 52, 524)]
        var document = try source.load()
        for (id, height) in [(UInt64(45), 300.0), (UInt64(46), 1000.0)] {
            let layer = try #require(source.layers[id])
            document.screen.update(layer.id) {
                $0.set(.anchor, .point(.zero))
                $0.set(.position, .point(.zero))
                $0.set(.size, .size(Size2(width: 200, height: height)))
            }
        }
        let scroll = try #require(source.nodes[52])
        let settings = try #require(source.nodes[60])
        let jump = try #require(source.ports[60]?[602])
        let key = document.graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("j")]))
        document.graph.connect(from: .init(node: key, port: "pressed"), to: .init(node: settings.id, port: jump))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        runtime.send(.keyDown("j"))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(.init(node: scroll.id, port: "offsetY")) == .number(-175))
        let output = runtime.outputValue(.init(node: settings.id, port: "settings"))
        guard case let .object(values) = output else { Issue.record("Missing scroll settings"); return }
        #expect(values["PageSize"] == .size(Size2(width: 100, height: 150)))
        #expect(values["ContentSize"] == .size(Size2(width: 200, height: 2000)))
    }
}
