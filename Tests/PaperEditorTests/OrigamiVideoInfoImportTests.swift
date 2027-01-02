import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiVideoInfoImportTests {
    @Test func taggedReaderFollowsTheCableThenReturnsToItsSavedVideo() throws {
        let result = try OrigamiImport.load(Self.file())
        #expect(!result.warnings.contains { $0.contains("could not be represented") })
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        func patch(_ name: String) throws -> PatchNode { try #require(document.graph.nodes.first { $0.name == name }) }
        let first = try #require(document.screen.flattened.first { $0.name == "First" })
        let second = try #require(document.screen.flattened.first { $0.name == "Second" })
        let pick = try patch("Pick"), reader = try patch("Reader"), missing = try patch("Missing")
        let duration = PortRef(node: try patch("Length").id, port: "value")
        let time = PortRef(node: try patch("Cursor").id, port: "value")
        let unknown = PortRef(node: try patch("Unknown").id, port: "value")
        for layer in [first, second] {
            document.screen.update(layer.id) {
                $0.set(.video, .text(layer.name))
                $0.set(.playing, .bool(false))
            }
        }
        let runtime = Runtime(document: document)
        runtime.setVideoDuration(8, for: "First")
        runtime.setVideoDuration(19, for: "Second")
        var playerTime = 3.0
        runtime.videoPlayerTime = { $0.id == first.id ? 1 : playerTime }
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(duration) == .number(0))
        #expect(runtime.outputValue(time) == .number(0))
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: 0)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(duration) == .number(19))
        #expect(runtime.outputValue(time) == .number(3))
        #expect(runtime.outputValue(unknown) == .number(0))
        playerTime = 6
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(time) == .number(6))

        document.graph.update(pick.id) { $0.inputs["value"] = .text(first.id.uuidString) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(duration) == .number(8))
        #expect(runtime.outputValue(time) == .number(1))
        for target in ["missing", document.screen.id.uuidString, ""] {
            document.graph.update(pick.id) { $0.inputs["value"] = .text(target) }
            runtime.update(document: document)
            runtime.tick(dt: 0)
            #expect(runtime.outputValue(duration) == .number(0))
            #expect(runtime.outputValue(time) == .number(0))
        }
        document.graph.disconnect(input: .init(node: reader.id, port: "layer"))
        document.graph.update(pick.id) { $0.inputs["value"] = .text(second.id.uuidString) }
        document.graph.connect(from: .init(node: pick.id, port: "value"), to: .init(node: missing.id, port: "layer"))
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(duration) == .number(8))
        #expect(runtime.outputValue(time) == .number(1))
        #expect(runtime.outputValue(unknown) == .number(19))
        document.graph.disconnect(input: .init(node: missing.id, port: "layer"))
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(unknown) == .number(0))
    }

    @Test func editingTheStoredLayerWorksBeforeAndAfterDisconnecting() throws {
        var document = try OrigamiImport.load(Self.file()).package.document
        let first = try #require(document.screen.flattened.first { $0.name == "First" })
        let second = try #require(document.screen.flattened.first { $0.name == "Second" })
        let reader = try #require(document.graph.nodes.first { $0.name == "Reader" })
        let unbound = try #require(document.graph.nodes.first { $0.name == "Missing" })
        let pick = try #require(document.graph.nodes.first { $0.name == "Pick" })
        #expect(reader.layerID == nil && reader.inputs["layer"] == .text(first.id.uuidString))
        let layer = PortRef(node: reader.id, port: "layer")
        document.graph.disconnect(input: layer)
        for video in [first, second] {
            document.screen.update(video.id) {
                $0.set(.video, .text(video.name))
                $0.set(.playing, .bool(false))
            }
        }
        document = try PaperModel.Document.decode(from: document.encoded())
        let runtime = Runtime(document: document)
        runtime.setVideoDuration(8, for: "First")
        runtime.setVideoDuration(19, for: "Second")
        func duration(_ node: PatchNode) -> Value? {
            runtime.outputValue(.init(node: node.id, port: "duration"))
        }
        func update() {
            runtime.update(document: document)
            runtime.tick(dt: 0)
        }
        for _ in 0..<3 { runtime.tick(dt: 0) }
        #expect(duration(reader) == .number(8))
        #expect(duration(unbound) == .number(0))
        document.graph.update(reader.id) { $0.inputs["layer"] = .text(second.id.uuidString) }
        document.graph.update(unbound.id) { $0.inputs["layer"] = .text(first.id.uuidString) }
        update()
        #expect(duration(reader) == .number(19))
        #expect(duration(unbound) == .number(8))
        document.graph.update(reader.id) { $0.inputs["layer"] = .text("") }
        document.graph.update(unbound.id) { $0.inputs["layer"] = nil }
        update()
        #expect(duration(reader) == .number(0))
        #expect(duration(unbound) == .number(0))
        document.graph.connect(from: .init(node: pick.id, port: "value"), to: layer)
        update()
        #expect(duration(reader) == .number(19))
        document.graph.update(reader.id) { $0.inputs["layer"] = .text(first.id.uuidString) }
        update()
        #expect(duration(reader) == .number(19))
        document.graph.disconnect(input: layer)
        update()
        #expect(duration(reader) == .number(8))
        #expect(runtime.cabledLayers(of: reader.id) == nil)

        // A duplicated reader follows the duplicated layer, not its original.
        var copy = try #require(document.graph.nodes.first { $0.id == reader.id })
        copy.id = UUID()
        copy.remapLayerInputs { $0 == first.id ? second.id : nil }
        document.graph.add(copy)
        update()
        #expect(duration(copy) == .number(19))
        #expect(duration(reader) == .number(8))
    }

    @Test func aPausedReaderSchedulesItsFirstReadingAndChangesOnlyAfterLayout() throws {
        var clip = Layer.new(.video)
        clip.set(.video, .text("clip.mov"))
        clip.set(.playing, .bool(false))
        clip.set(.time, .number(2))
        let info = PatchNode(kind: "origamiVideoInfo", inputs: ["layer": .text(clip.id.uuidString)])
        let time = PortRef(node: info.id, port: "time"), duration = PortRef(node: info.id, port: "duration")
        var document = PaperModel.Document(screen: Layer(kind: .screen, children: [clip]), graph: Graph(nodes: [info]))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.setVideoDuration(12, for: "clip.mov")
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(duration) == .number(0))
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(duration) == .number(12))
        #expect(runtime.outputValue(time) == .number(2))
        #expect(!runtime.needsAnotherFrame)
        document.screen.update(clip.id) { $0.set(.time, .number(5)) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(time) == .number(2))
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(time) == .number(5))
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func eachRowReadsItsOwnCopyAndMissingCopiesStayUnknown() throws {
        var document = try OrigamiImport.load(Self.file()).package.document
        let first = try #require(document.screen.flattened.first { $0.name == "First" })
        let second = try #require(document.screen.flattened.first { $0.name == "Second" })
        let reader = try #require(document.graph.nodes.first { $0.name == "Reader" })
        let time = PortRef(node: reader.id, port: "time")
        let length = PortRef(node: reader.id, port: "duration")
        let layer = PortRef(node: reader.id, port: "layer")
        let positions = document.graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .number(0), "value1": .number(10), "value2": .number(20)], valueType: .number, inputCount: 3))
        for video in [first, second] {
            document.screen.update(video.id) {
                $0.set(.video, .text(video.name))
                $0.set(.playing, .bool(false))
            }
            let view = try #require(document.graph.viewNode(layer: video.id))
            document.graph.connect(from: .init(node: positions, port: "loop"), to: .init(node: view.id, port: "x"))
        }
        let names = document.graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .text(first.id.uuidString), "value1": .text(second.id.uuidString)], valueType: .text, inputCount: 2))
        document.graph.connect(from: .init(node: names, port: "loop"), to: layer)
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.setVideoDuration(8, for: "First")
        runtime.setVideoDuration(19, for: "Second")
        runtime.videoPlayerTime = { Double($0.instance) + ($0.id == first.id ? 1 : 10) }
        for _ in 0..<3 { runtime.tick(dt: 0) }
        #expect(runtime.outputValues(time) == [.number(1), .number(11), .number(3)])
        #expect(runtime.outputValues(length) == [.number(8), .number(19), .number(8)])
        let secondView = try #require(document.graph.viewNode(layer: second.id))
        document.graph.disconnect(input: .init(node: secondView.id, port: "x"))
        runtime.update(document: document)
        runtime.tick(dt: 0)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(time) == [.number(1), .number(0), .number(3)])
        document.graph.disconnect(input: layer)
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(time) == [.number(1), .number(2), .number(3)])
    }

    /// Layer literals: Pick names Second, Reader stores First, Missing names a removed view.
    /// The tags on Reader deliberately disagree with its output labels.
    private static func file() -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file([3, 4]), graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let map = b.table(1, [0]), entries = b.vector(3)
        b.link(b.slot(root, 3), map)
        b.link(b.slot(map, 0), entries)
        let targets: [(UInt64, UInt64)] = [(30, 2), (40, 1), (50, 99)]
        for (index, target) in targets.enumerated() {
            let entry = b.table(2, [0, 1]), value = b.table(11, [0, 10]), object = b.table(5, [0, 4])
            b.link(entries + 4 + 4 * index, entry)
            b.number(b.slot(entry, 0), target.0, 8)
            b.link(b.slot(entry, 1), value)
            b.number(b.slot(value, 0), 13, 1)
            b.link(b.slot(value, 10), object)
            b.number(b.slot(object, 0), 4, 1)
            b.number(b.slot(object, 4), target.1, 8)
        }
        typealias Port = (UInt64, String, UInt64, UInt64)
        let patches: [(UInt64, String, [Port], [Port])] = [
            (7007, "First", [], []), (7007, "Second", [], []),
            (4001, "Pick", [(30, "Value", 13, 1)], [(31, "Value", 13, 2)]),
            (7101, "Reader", [(40, "Target", 13, 100)], [(41, "Duration", 0, 1001), (42, "Current Time", 0, 1002)]),
            (0, "Missing", [(50, "Layer", 13, 0)], [(51, "Duration", 0, 0)]),
            (4001, "Length", [(60, "Value", 0, 1)], [(61, "Value", 0, 2)]),
            (4001, "Cursor", [(70, "Value", 0, 1)], [(71, "Value", 0, 2)]),
            (4001, "Unknown", [(80, "Value", 0, 1)], [(81, "Value", 0, 2)]),
        ]
        let list = b.vector(patches.count)
        b.link(b.slot(graph, 9), list)
        for (index, patch) in patches.enumerated() {
            let node = b.table(11, patch.0 == 0 ? [0, 1, 2, 4, 5, 6] : [0, 1, 4, 5, 6])
            b.link(list + 4 + 4 * index, node)
            b.number(b.slot(node, 0), UInt64(index + 1), 8)
            b.number(b.slot(node, 1), patch.0, 2)
            if patch.0 == 0 {
                let prototype = b.string("builtin.layer.videoInfo")
                b.link(b.slot(node, 2), prototype)
            }
            let title = b.string(patch.1)
            b.link(b.slot(node, 4), title)
            for (slot, ports) in [(5, patch.2), (6, patch.3)] {
                let vector = b.vector(ports.count)
                b.link(b.slot(node, slot), vector)
                for (offset, spec) in ports.enumerated() {
                    let port = b.table(5, [0, 1, 2, 3])
                    b.link(vector + 4 + 4 * offset, port)
                    b.number(b.slot(port, 0), spec.0, 8)
                    b.number(b.slot(port, 1), spec.3, 8)
                    let label = b.string(spec.1), info = OrigamiFixture.typeInfo(&b, type: spec.2, subtype: spec.2 == 13 ? 1 : 0)
                    b.link(b.slot(port, 2), label)
                    b.link(b.slot(port, 3), info)
                }
            }
        }
        let wires = b.vector(4)
        b.link(b.slot(graph, 10), wires)
        OrigamiFixture.cable(&b, vector: wires, index: 0, from: (3, 31), to: (4, 40))
        OrigamiFixture.cable(&b, vector: wires, index: 1, from: (4, 42), to: (6, 60))
        OrigamiFixture.cable(&b, vector: wires, index: 2, from: (4, 41), to: (7, 70))
        OrigamiFixture.cable(&b, vector: wires, index: 3, from: (5, 51), to: (8, 80))
        return b.data
    }
}
