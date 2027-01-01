import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiNestedScreenTests {
    @Test func startStateAndEnableAreIndependentAfterReopening() throws {
        var source = OrigamiGraph(data: Data(), assets: [:])
        var card = Layer.newPage(name: "Card")
        source.layers[1] = card
        source.nodes[1] = .view(of: card.id)
        source.patchOrder = [1]
        source.patches[1] = .init(builtin: 7000, prototype: "ios.Screen", name: card.name, inputs: [
            .init(id: 11, name: "Start State", defaultValue: .number(1)),
            .init(id: 12, name: "Enable", defaultValue: .bool(true)),
        ], outputs: [
            .init(id: 13, name: "Progress"), .init(id: 14, name: "Presented"), .init(id: 15, name: "X Offset"),
        ])
        source.values[11] = .number(0)
        card.page = nil
        let container = Layer(name: "Strip", kind: .view, properties: [.size: .size(.init(width: 900, height: 600))], children: [card])
        let screen = Layer(name: "Device", kind: .screen, children: [container])
        var cables: [Connection] = []
        source.attachNavigation(to: screen, cables: &cables)
        let progress = try #require(source.routedOutputs[1]?[13])
        let presented = try #require(source.routedOutputs[1]?[14])
        let offset = try #require(source.routedOutputs[1]?[15])
        let enable = try #require(source.routedInputs[1]?[12])
        let graph = Graph(nodes: Array(source.nodes.values) + source.generated, connections: cables)
        var document = PaperModel.Document(screen: screen, graph: graph)
        let dismissed = Runtime(document: document)
        dismissed.tick(dt: 1 / 60)
        #expect(dismissed.outputValue(progress) == .number(0))
        #expect(dismissed.outputValue(presented) == .bool(false))
        #expect(dismissed.outputValue(offset) == .number(0))
        #expect(dismissed.resolved.find(card.id) == nil)

        document.graph.update(presented.node) { $0.inputs["value"] = .bool(true) }
        document.graph.update(enable.node) { $0.inputs[enable.port] = .bool(false) }
        document.screen.set(.size, .size(.init(width: 420, height: 800)))
        let reopened = try PaperModel.Document.decode(from: document.encoded())
        let disabled = Runtime(document: reopened)
        disabled.tick(dt: 1 / 60)
        #expect(disabled.outputValue(progress) == .number(1))
        #expect(disabled.outputValue(presented) == .bool(true))
        #expect(disabled.outputValue(offset) == .number(-126))
        #expect(disabled.resolved.find(card.id) == nil)

        document.graph.update(enable.node) { $0.inputs[enable.port] = .bool(true) }
        document.screen.set(.size, .size(.init(width: 320, height: 640)))
        let resized = Runtime(document: document)
        resized.tick(dt: 1 / 60)
        #expect(resized.outputValue(offset) == .number(-96))
        #expect(resized.resolved.find(card.id)?.size == resized.resolved.size)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"] != nil))
    func swipeableScreensKeepTheirFramesAndOutputRoutes() throws {
        let path = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"])
        let file = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("Navigation_Swipeable.origami")
        var imported: OrigamiGraph?
        let result = try OrigamiImport.load(Data(contentsOf: file), sourceProfile: .displayP3, preview: nil) { imported = $0 }
        let source = try #require(imported)
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        #expect(document.screen.pages.count == 1)
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        for index in 1...3 {
            let id = try #require(source.patchOrder.first { source.patches[$0]?.name == "Artboard \(index)" })
            let layer = try #require(source.layers[id])
            let frame = try #require(runtime.resolved.find(layer.id))
            #expect(frame.size == runtime.resolved.size)
            #expect(frame.origin == Point2(x: Double(index - 1) * 375, y: 24))
            for (name, expected) in ["Progress": Value.number(1), "Presented": .bool(true), "X Offset": .number(-112.5)] {
                let port = try #require(source.patches[id]?.outputs.first { $0.name == name })
                let route = try #require(source.routedOutputs[id]?[port.id])
                #expect(runtime.outputValue(route) == expected)
            }
        }
    }
}
