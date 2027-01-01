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
        var screen = Layer(kind: .screen, properties: [.size: .size(.init(width: 320, height: 640))], children: [home])
        var cables: [Connection] = []
        source.attachNavigation(to: screen, cables: &cables)
        let decorations = try #require(source.nestedPushLayers[card.id])
        screen.update(card.id) { $0.children.insert(contentsOf: decorations, at: 0) }
        let background = try #require(decorations.first)
        let shadow = try #require(decorations.last)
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
        #expect(runtime.resolved.find(background.id)?.opacity == 0)
        #expect(runtime.resolved.find(shadow.id)?.opacity == 0)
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
        let edge = try #require(runtime.resolved.find(shadow.id))
        #expect(abs(edge.frame.maxX - push.origin.x) < 0.001)
        let eased = arriving * (2 - arriving)
        #expect(abs(edge.opacity - (1 - eased)) < 0.000001)
        let dim = try #require(runtime.resolved.find(background.id))
        #expect(abs(dim.opacity - 0.1 * eased) < 0.000001)
        #expect(runtime.resolved.find(card.id)?.origin == .zero)
        for _ in 0..<6 { _ = try frame() }
        runtime.press(control: dismiss.id)
        let interrupted = try frame()
        #expect(interrupted > 0 && interrupted < 1)
        let reversing = try #require(runtime.resolved.find(content.id))
        #expect(abs(reversing.origin.x - 320 * (1 - interrupted)) < 0.001)
        let leavingEdge = try #require(runtime.resolved.find(shadow.id))
        #expect(abs(leavingEdge.opacity - interrupted * (2 - interrupted)) < 0.000001)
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

    @MainActor private struct Nested {
        var document: PaperModel.Document
        let runtime: Runtime
        let home: LayerID
        let previous = Layer(name: "Previous", kind: .view)
        let group: LayerID
        let content: LayerID
        let background: LayerID?
        let progress: PortRef
        let presented: PortRef
        let scale: PortRef?
        let start = PatchNode(kind: "value", inputs: ["value": .number(1)], valueType: .number)
        let present = PatchNode(kind: PatchKind.button)
        let dismiss = PatchNode(kind: PatchKind.button)
        let style = PatchNode(kind: "value", inputs: ["value": .number(1)], valueType: .number)
        let enable = PatchNode(kind: "value", inputs: ["value": .bool(true)], valueType: .bool)

        init(_ prototype: String) throws {
            var source = OrigamiGraph(data: Data(), assets: [:])
            var inputs: [OrigamiGraph.SourcePort] = [
                .init(id: 11, name: "Start State", defaultValue: .number(0)),
                .init(id: 12, name: "Present"), .init(id: 13, name: "Dismiss"),
                .init(id: 14, name: "Enable", defaultValue: .bool(true)),
            ]
            var outputs: [OrigamiGraph.SourcePort] = [
                .init(id: 21, name: "Progress", tag: 1001), .init(id: 22, name: "Presented", tag: 1002),
            ]
            var drivers = [start, present, dismiss, enable]
            if prototype == "material.Screen" {
                inputs.append(.init(id: 15, name: "Transition", defaultValue: .number(0)))
                drivers.append(style)
                outputs.append(.init(id: 23, name: "Previous Screen Scale", tag: 1003))
            }
            source.patches[1] = .init(builtin: 7000, prototype: prototype, name: "Card", inputs: inputs, outputs: outputs)
            source.patchOrder = [1]
            source.connections = inputs.map { (2, $0.id + 100, 1, $0.id) }
            try source.createNodes()
            var card = try #require(source.layers[1])
            let chrome = try #require(source.screenContainers[1])
            group = card.id
            content = chrome.sublayer.id
            background = chrome.pushBackground?.id
            card.page = nil
            card.children = [chrome.pushBackground, chrome.sublayer].compactMap { $0 }
            var parent = Layer.newPage(name: "Home")
            parent.children = [previous, card]
            home = parent.id
            let screen = Layer(kind: .screen, properties: [.size: .size(.init(width: 360, height: 640))], children: [parent])
            var cables: [Connection] = []
            source.attachNavigation(to: screen, cables: &cables)
            for (driver, input) in zip(drivers, inputs) {
                let target = try #require(source.routedInputs[1]?[input.id])
                let port = driver.kind == PatchKind.button ? "pressed" : "value"
                cables.append(.init(from: .init(node: driver.id, port: port), to: target))
            }
            progress = try #require(source.routedOutputs[1]?[21])
            presented = try #require(source.routedOutputs[1]?[22])
            scale = source.routedOutputs[1]?[23]
            let previousView = PatchNode.view(of: previous.id)
            if let scale {
                cables.append(.init(from: scale, to: .init(node: previousView.id, port: LayerProperty.scale.rawValue)))
            }
            let graph = Graph(nodes: Array(source.nodes.values) + source.generated + drivers + [previousView], connections: cables)
            let imported = PaperModel.Document(screen: screen, graph: graph)
            document = try PaperModel.Document.decode(from: imported.encoded())
            runtime = Runtime(document: document)
        }

        mutating func change(_ driver: PatchNode, _ value: Value) {
            document.graph.update(driver.id) { $0.inputs["value"] = value }
            runtime.update(document: document)
        }

        func frame(_ showing: Bool) throws -> Double {
            runtime.tick(dt: 1 / 60)
            #expect(runtime.navigation.stack.map(\.page) == [home])
            #expect(runtime.outputValue(presented) == .bool(showing))
            return try #require(runtime.outputValue(progress)?.numberValue)
        }
    }

    @Test func desktopClipsDismissedContentWithoutRemovingItsLayoutSlot() throws {
        var card = try Nested("desktop.Screen")
        let runtime = card.runtime
        runtime.press(control: card.dismiss.id)
        #expect(try card.frame(true) == 1)
        #expect(runtime.resolved.find(card.content)?.origin == .zero)
        card.change(card.start, .number(0))
        #expect(try card.frame(true) == 1)
        runtime.press(control: card.dismiss.id)
        #expect(try card.frame(false) == 0)
        #expect(runtime.resolved.find(card.group)?.size == runtime.resolved.size)
        #expect(runtime.resolved.find(card.content)?.origin == Point2(x: 0, y: 640))
        card.change(card.enable, .bool(false))
        runtime.press(control: card.present.id)
        #expect(try card.frame(true) == 1)
        #expect(runtime.resolved.find(card.group) == nil)
        card.change(card.enable, .bool(true))
        #expect(try card.frame(true) == 1)
        #expect(runtime.resolved.find(card.content)?.origin == .zero)
    }

    @Test func materialSelectsRunningTransitionsAndReversesAfterDelay() throws {
        var card = try Nested("material.Screen")
        let runtime = card.runtime
        let scale = try #require(card.scale)
        let background = try #require(card.background)
        #expect(try card.frame(true) == 1)
        #expect(runtime.outputValue(scale) == .number(0.85))
        #expect(runtime.resolved.find(background)?.opacity == 0.8)
        card.change(card.start, .number(0))
        #expect(try card.frame(false) == 0)
        #expect(runtime.resolved.find(card.content) == nil)
        card.change(card.start, .number(1))
        #expect(try card.frame(true) == 1)

        runtime.press(control: card.dismiss.id)
        for _ in 0..<5 { #expect(try card.frame(false) == 1) }
        for _ in 0..<3 { _ = try card.frame(false) }
        let push = try card.frame(false)
        #expect(push > 0 && push < 1)
        let sliding = try #require(runtime.resolved.find(card.content))
        #expect(abs(sliding.origin.x - 360 * (1 - push)) < 0.001)
        #expect(sliding.origin.y == 0 && sliding.opacity == 1)
        let previous = try #require(runtime.outputValue(scale)?.numberValue)
        #expect(abs(previous - (1 - 0.15 * push)) < 0.0001)
        #expect(runtime.resolved.find(card.previous.id)?.value(.scale) == .number(previous))
        let dim = try #require(runtime.resolved.find(background)?.opacity)
        #expect(abs(dim - 0.8 * push) < 0.0001)

        card.change(card.style, .number(0))
        let modal = try card.frame(false)
        #expect(modal > 0 && modal < 1)
        let fading = try #require(runtime.resolved.find(card.content))
        #expect(fading.origin.x == 0 && abs(fading.origin.y - 100 * (1 - modal)) < 0.001)
        #expect(abs(fading.opacity - modal) < 0.0001)
        #expect(runtime.outputValue(scale) == .number(1))
        #expect(runtime.resolved.find(background)?.opacity == 0)
        card.change(card.style, .number(2))
        #expect(try card.frame(false) == 0)
        #expect(runtime.resolved.find(card.content) == nil)
        runtime.press(control: card.present.id)
        #expect(try card.frame(true) == 1)
        #expect(runtime.resolved.find(card.content)?.origin == .zero)
        card.change(card.start, .number(0))
        card.change(card.enable, .bool(false))
        #expect(try card.frame(true) == 1)
        #expect(runtime.resolved.find(card.group) == nil)
        card.change(card.enable, .bool(true))
        #expect(try card.frame(true) == 1)
        #expect(runtime.resolved.find(card.content)?.opacity == 1)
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
            let backdrop = try #require(frame.children.first { $0.name == "Push Background" })
            #expect(backdrop.opacity == 0.1)
            #expect(backdrop.size == frame.size)
            for (name, expected) in ["Progress": Value.number(1), "Presented": .bool(true), "X Offset": .number(-112.5)] {
                let port = try #require(source.patches[id]?.outputs.first { $0.name == name })
                let route = try #require(source.routedOutputs[id]?[port.id])
                #expect(runtime.outputValue(route) == expected)
            }
        }
    }
}
