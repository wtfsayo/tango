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

    @Test func nestedPresentationUsesLiveSpringsWithoutNavigating() throws {
        var source = OrigamiGraph(data: Data(), assets: [:])
        source.patchOrder = [1]
        source.patches[1] = .init(builtin: 7000, prototype: "ios.Screen", name: "Card", inputs: [
            .init(id: 11, name: "Start State", defaultValue: .number(0)),
            .init(id: 12, name: "Present"), .init(id: 13, name: "Dismiss"),
            .init(id: 14, name: "Transition", defaultValue: .number(2)),
            .init(id: 15, name: "Enable", defaultValue: .bool(true)),
        ], outputs: [
            .init(id: 21, name: "Progress"), .init(id: 22, name: "Presented"), .init(id: 23, name: "X Offset"),
        ])
        source.connections = [(2, 31, 1, 11), (3, 32, 1, 12), (4, 33, 1, 13), (5, 34, 1, 14), (6, 35, 1, 15)]
        try source.createNodes()
        var card = try #require(source.layers[1])
        card.page = nil
        let content = try #require(source.screenContainers[1]?.sublayer)
        card.children = [content]
        var home = Layer.newPage(name: "Home")
        home.children = [card]
        let screen = Layer(kind: .screen, properties: [.size: .size(.init(width: 320, height: 640))], children: [home])
        var cables: [Connection] = []
        source.attachNavigation(to: screen, cables: &cables)
        let start = PatchNode(kind: "value", inputs: ["value": .bool(true)], valueType: .bool)
        let present = PatchNode(kind: PatchKind.button)
        let dismiss = PatchNode(kind: PatchKind.button)
        let style = PatchNode(kind: "value", inputs: ["value": .number(1)], valueType: .number)
        let enable = PatchNode(kind: "value", inputs: ["value": .bool(true)], valueType: .bool)
        let controls = [start, present, dismiss, style, enable]
        for (index, node) in controls.enumerated() {
            let target = try #require(source.routedInputs[1]?[UInt64(11 + index)])
            cables.append(.init(from: .init(node: node.id, port: node.kind == PatchKind.button ? "pressed" : "value"), to: target))
        }
        let progress = try #require(source.routedOutputs[1]?[21])
        let presented = try #require(source.routedOutputs[1]?[22])
        let offset = try #require(source.routedOutputs[1]?[23])
        let graph = Graph(nodes: Array(source.nodes.values) + source.generated + controls, connections: cables)
        let imported = PaperModel.Document(screen: screen, graph: graph)
        var document = try PaperModel.Document.decode(from: imported.encoded())
        let runtime = Runtime(document: document)
        func change(_ node: PatchNode, _ value: Value) {
            document.graph.update(node.id) { $0.inputs["value"] = value }
            runtime.update(document: document)
        }
        func frame() throws -> Double {
            runtime.tick(dt: 1 / 60)
            #expect(runtime.navigation.stack.map(\.page) == [home.id])
            let p = try #require(runtime.outputValue(progress)?.numberValue)
            #expect(runtime.outputValue(offset) == .number(-0.3 * (320 * p)))
            return p
        }

        // Start State wins on launch and isn't read again.
        runtime.press(control: dismiss.id)
        #expect(try frame() == 1)
        change(start, .bool(false))
        #expect(try frame() == 1)
        #expect(runtime.outputValue(presented) == .bool(true))
        runtime.press(control: dismiss.id)
        let leaving = try frame()
        #expect(runtime.outputValue(presented) == .bool(false))
        #expect(leaving > 0 && leaving < 1)
        let modal = try #require(runtime.resolved.find(content.id))
        #expect(modal.origin.x == 0)
        #expect(abs(modal.origin.y - 640 * (1 - leaving)) < 0.001)

        // The modal spring finishes faster, but Push's threshold gates both.
        var sawTail = false
        for _ in 0..<60 {
            let p = try frame()
            if p < 0.001 && runtime.resolved.find(card.id) != nil { sawTail = true }
        }
        #expect(sawTail)
        #expect(runtime.resolved.find(card.id) == nil)

        change(style, .number(0))
        runtime.press(control: present.id)
        let arriving = try frame()
        #expect(arriving > 0 && arriving < 1)
        #expect(runtime.outputValue(presented) == .bool(true))
        let push = try #require(runtime.resolved.find(content.id))
        #expect(push.origin.y == 0)
        #expect(abs(push.origin.x - 1.4 * 320 * (1 - arriving)) < 0.001)
        #expect(runtime.resolved.find(card.id)?.origin == .zero)
        for _ in 0..<6 { _ = try frame() }
        runtime.press(control: dismiss.id)
        let interrupted = try frame()
        #expect(interrupted > 0 && interrupted < 1)
        let reversing = try #require(runtime.resolved.find(content.id))
        #expect(abs(reversing.origin.x - 320 * (1 - interrupted)) < 0.001)
        change(enable, .bool(false))
        runtime.press(control: present.id)
        let returning = try frame()
        #expect(returning > 0 && returning < 1)
        #expect(runtime.outputValue(presented) == .bool(true))
        #expect(runtime.resolved.find(card.id) == nil)
        change(enable, .bool(true))
        change(style, .number(2))
        #expect(try frame() == 1)
        #expect(runtime.resolved.find(content.id)?.origin == .zero)
        runtime.press(control: dismiss.id)
        #expect(try frame() == 0)
        #expect(runtime.resolved.find(card.id) == nil)
        change(style, .number(1))
        let resumed = try frame()
        #expect(resumed > 0 && resumed < 1)
        #expect(runtime.resolved.find(card.id) != nil)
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
