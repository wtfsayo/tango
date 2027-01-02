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

    /// A nested ios.Screen filling a 375 × 667 Home, imported and reopened: buttons cable
    /// its Present and Dismiss, a value its Transition, and another its Edge Swipe when
    /// `cabled`; otherwise Edge Swipe is what the file stores.
    @MainActor private struct EdgeCard {
        static let frame = 1.0 / 60
        var document: PaperModel.Document
        let runtime: Runtime
        let home: LayerID
        let content: LayerID
        let shadow: LayerID
        let progress: PortRef
        let presented: PortRef
        let offset: PortRef
        let present = PatchNode(kind: PatchKind.button)
        let dismiss = PatchNode(kind: PatchKind.button)
        let transition = PatchNode(kind: "value", inputs: ["value": .number(0)], valueType: .number)
        let edgeSwipe = PatchNode(kind: "value", inputs: ["value": .bool(true)], valueType: .bool)

        init(stored: Bool? = nil, cabled: Bool = false) throws {
            var source = OrigamiGraph(data: Data(), assets: [:])
            source.patches[1] = .init(builtin: 7000, prototype: "ios.Screen", name: "Card", inputs: [
                .init(id: 11, name: "Start State", defaultValue: .number(0)),
                .init(id: 12, name: "Present"), .init(id: 13, name: "Dismiss"),
                .init(id: 14, name: "Transition", defaultValue: .number(0)),
                .init(id: 15, name: "Edge Swipe", defaultValue: .bool(true)),
                .init(id: 16, name: "Enable", defaultValue: .bool(true)),
            ], outputs: [
                .init(id: 21, name: "Progress", tag: 1001), .init(id: 22, name: "Presented", tag: 1002),
                .init(id: 23, name: "X Offset", tag: 1003),
            ])
            source.patchOrder = [1]
            var drivers: [(PatchNode, UInt64)] = [(present, 12), (dismiss, 13), (transition, 14)]
            if cabled { drivers.append((edgeSwipe, 15)) }
            source.connections = drivers.map { (2, $0.1 + 100, 1, $0.1) }
            if let stored { source.values[15] = .bool(stored) }
            try source.createNodes()
            var card = try #require(source.layers[1])
            let chrome = try #require(source.screenContainers[1])
            content = chrome.sublayer.id
            card.page = nil
            card.children = [chrome.sublayer]
            var page = Layer.newPage(name: "Home")
            page.children = [card]
            home = page.id
            var screen = Layer(kind: .screen, properties: [.size: .size(.init(width: 375, height: 667))], children: [page])
            var cables: [Connection] = []
            source.attachNavigation(to: screen, cables: &cables)
            let decorations = try #require(source.nestedPushLayers[card.id])
            shadow = try #require(decorations.last?.id)
            screen.update(card.id) { $0.children.insert(contentsOf: decorations, at: 0) }
            for (driver, input) in drivers {
                let target = try #require(source.routedInputs[1]?[input])
                let port = driver.kind == PatchKind.button ? "pressed" : "value"
                cables.append(.init(from: .init(node: driver.id, port: port), to: target))
            }
            progress = try #require(source.routedOutputs[1]?[21])
            presented = try #require(source.routedOutputs[1]?[22])
            offset = try #require(source.routedOutputs[1]?[23])
            let graph = Graph(nodes: Array(source.nodes.values) + source.generated + drivers.map { $0.0 }, connections: cables)
            document = try PaperModel.Document.decode(from: PaperModel.Document(screen: screen, graph: graph).encoded())
            runtime = Runtime(document: document)
            runtime.tick(dt: Self.frame)
        }

        struct Sample {
            var progress: Double
            var presented: Bool
            var offset: Double
            /// Where the content is in the card, nil while the card is not drawn.
            var contentX: Double?
        }

        func tick() {
            runtime.tick(dt: Self.frame)
            // The card never enters the device's stack: Home stays the only screen on it.
            #expect(runtime.navigation.stack.map(\.page) == [home])
        }

        func press(_ button: PatchNode) {
            runtime.press(control: button.id)
            tick()
        }

        func rest() {
            var frames = 0
            while runtime.needsAnotherFrame, frames < 600 {
                tick()
                frames += 1
            }
        }

        mutating func change(_ driver: PatchNode, _ value: Value) {
            document.graph.update(driver.id) { $0.inputs["value"] = value }
            runtime.update(document: document)
        }

        /// Presented by its button, and at rest.
        func presentAndRest() {
            press(present)
            rest()
            for _ in 0..<4 { tick() }
            let at = sample()
            #expect(at.progress == 1 && at.presented && at.contentX == 0)
        }

        func sample() -> Sample {
            Sample(progress: runtime.outputValue(progress)?.numberValue ?? .nan,
                   presented: runtime.outputValue(presented)?.boolValue ?? false,
                   offset: runtime.outputValue(offset)?.numberValue ?? .nan,
                   contentX: runtime.resolved.find(content)?.origin.x)
        }

        var shadowOpacity: Double? { runtime.resolved.find(shadow)?.opacity }

        /// Down at `xs[0]`, one move a frame through the rest, up where the last move was on
        /// the frame after it, then `after` still frames: one sample a frame from the down.
        func swipe(_ xs: [Double], after: Int, y: Double = 335) -> [Sample] {
            var samples: [Sample] = []
            runtime.send(.touchBegan(id: 1, Point2(x: xs[0], y: y)))
            tick()
            samples.append(sample())
            for x in xs.dropFirst() {
                runtime.send(.touchChanged(id: 1, Point2(x: x, y: y)))
                tick()
                samples.append(sample())
            }
            runtime.send(.touchEnded(id: 1, Point2(x: xs[xs.count - 1], y: y)))
            tick()
            samples.append(sample())
            for _ in 0..<after {
                tick()
                samples.append(sample())
            }
            return samples
        }

        static func expectTrajectory(_ samples: [Sample], progress: [Double], presented: String, contentX: [Double?]) {
            #expect(samples.count == progress.count)
            for (index, sample) in samples.enumerated() where index < progress.count {
                #expect(abs(sample.progress - progress[index]) < 1e-9, "Progress, frame \(index)")
                #expect(abs(sample.offset - -0.3 * (375 * progress[index])) < 1e-7, "X Offset, frame \(index)")
                let on = presented[presented.index(presented.startIndex, offsetBy: index)] == "T"
                #expect(sample.presented == on, "Presented, frame \(index)")
                if let x = contentX[index] {
                    #expect(sample.contentX.map { abs($0 - x) < 1e-4 } == true, "content, frame \(index)")
                } else {
                    #expect(sample.contentX == nil, "drawn, frame \(index)")
                }
            }
        }
    }

    /// Origami's edge59 capture, the same as a screen on the device's stack: a drag past
    /// half way glides off at 0.6 of the gap a frame, Presented turns off the frame after
    /// the finger lifts, and the card is gone once Progress is under 0.001.
    @Test func nestedEdgeSwipePastHalfWayDismissesAfterReopening() throws {
        let card = try EdgeCard()
        card.presentAndRest()
        let samples = card.swipe([6, 10, 18, 30, 45, 69, 92, 120, 149, 171, 189, 205, 222], after: 15)
        EdgeCard.expectTrajectory(samples, progress: [
            1.0, 1.0, 0.9786666666666667, 0.9466666666666667, 0.9066666666666666, 0.8426666666666667,
            0.7813333333333333, 0.7066666666666667, 0.6293333333333333, 0.5706666666666667, 0.5226666666666666,
            0.48, 0.43466666666666665, 0.30489650760908793, 0.18293790456545275, 0.10976274273927174,
            0.06585764564356304, 0.03951458738613792, 0.02370875243168272, 0.014225251459009693,
            0.008535150875405786, 0.005121090525243441, 0.0030726543151460345, 0.0018435925890876205,
            0.001106155553452633, 0.0006636933320716404, 0.0003982159992430449, 0.00023892959954582694,
            0.00014335775972752648,
        ], presented: "TTTTTTTTTTTTTTFFFFFFFFFFFFFFF", contentX: [
            0, 0, 8, 20, 35, 59, 82, 110, 139, 161, 179, 195, 212, 260.66382, 306.39828, 333.83896, 350.30338,
            360.18204, 366.10922, 369.66553, 371.79932, 373.07959, 373.84775, 374.30865, 374.58521,
            nil, nil, nil, nil,
        ])
        card.rest()
        #expect(card.sample().progress == 0 && !card.sample().presented && card.sample().contentX == nil)
        // Present brings it back, and the drag is over.
        card.press(card.present)
        card.rest()
        #expect(card.sample().progress == 1 && card.sample().presented && card.sample().contentX == 0)
    }

    /// flick59: let go at a fifth of the way, moving 20 points a frame: twelve frames of
    /// that movement carry it past half way, so it goes.
    @Test func nestedEdgeFlickShortOfHalfWayStillDismisses() throws {
        let card = try EdgeCard()
        card.presentAndRest()
        let samples = card.swipe([4, 6, 13, 24, 38, 58, 78], after: 16)
        EdgeCard.expectTrajectory(samples, progress: [
            1.0, 1.0, 0.9813333333333333, 0.952, 0.9146666666666666, 0.8613333333333333, 0.808, 0.523510272,
            0.31410616319999995, 0.18846369791999995, 0.11307821875200004, 0.06784693125120005,
            0.04070815875072003, 0.02442489525043205, 0.01465493715025923, 0.008792962290155628,
            0.005275777374093347, 0.003165466424456099, 0.0018992798546737504, 0.00113956791280422,
            0.0006837407476825016, 0.0004102444486094707, 0.0002461466691656824, 0.00014768800149947008,
        ], presented: "TTTTTTTTFFFFFFFFFFFFFFFF", contentX: [
            0, 0, 7, 18, 32, 52, 72, 178.68365, 257.21017, 304.32611, 332.59567, 349.5574, 359.73444,
            365.84067, 369.50439, 371.70264, 373.02158, 373.81296, 374.28778, 374.57266, nil, nil, nil, nil,
        ])
    }

    /// cancel59: held still a fifth of the way across and let go, it lands home at once and
    /// stays Presented. Dismissed by Dragging stays on until the next Present, so the edge
    /// shadow reads as leaving, fully shown; Present hands Progress back to the Push spring.
    /// The next swipe drags from where the finger is, and the shadow reads as arriving
    /// (hidden) until the stock Dragging, the And of Delayed Down, turns Dismissed by
    /// Dragging on at its second swiping frame.
    @Test func nestedEdgeSwipeLetGoShortOfHalfWayReturnsUntilPresented() throws {
        let card = try EdgeCard()
        card.presentAndRest()
        #expect(card.shadowOpacity == 0)
        let samples = card.swipe([12, 15, 24, 39, 64, 73, 78, 80, 80, 80, 80, 80], after: 2)
        EdgeCard.expectTrajectory(samples, progress: [
            1.0, 1.0, 0.976, 0.936, 0.8693333333333333, 0.8453333333333334, 0.832, 0.8266666666666667,
            0.8266666666666667, 0.8266666666666667, 0.8266666666666667, 0.8266666666666667, 1.0, 1.0, 1.0,
        ], presented: "TTTTTTTTTTTTTTT", contentX: [0, 0, 9, 24, 49, 58, 63, 65, 65, 65, 65, 65, 0, 0, 0])
        card.rest()
        #expect(card.sample().progress == 1 && card.sample().presented)
        #expect(card.shadowOpacity == 1)
        card.press(card.present)
        #expect(card.sample().progress == 1 && card.sample().presented && card.sample().contentX == 0)
        #expect(card.shadowOpacity == 0)

        card.runtime.send(.touchBegan(id: 1, Point2(x: 6, y: 335)))
        card.tick()
        card.runtime.send(.touchChanged(id: 1, Point2(x: 10, y: 335)))
        card.tick()
        #expect(card.sample().progress == 1)
        #expect(card.shadowOpacity == 0)
        card.runtime.send(.touchChanged(id: 1, Point2(x: 18, y: 335)))
        card.tick()
        let dragged = card.sample().progress
        #expect(abs(dragged - (1 - 8.0 / 375)) < 1e-12)
        let leaving = try #require(card.shadowOpacity)
        #expect(abs(leaving - dragged * (2 - dragged)) < 1e-6)
        card.runtime.send(.touchEnded(id: 1, Point2(x: 18, y: 335)))
        card.tick()
    }

    /// Dismiss mid-drag: Presented and the content's Interaction turn off, the drag ends,
    /// and Progress follows the Push spring again from where it rests.
    @Test func nestedDismissMidDragHandsProgressBackToThePushSpring() throws {
        let card = try EdgeCard()
        card.presentAndRest()
        card.runtime.send(.touchBegan(id: 1, Point2(x: 6, y: 335)))
        card.tick()
        for x in [10.0, 60, 120] {
            card.runtime.send(.touchChanged(id: 1, Point2(x: x, y: 335)))
            card.tick()
        }
        #expect(abs(card.sample().progress - (1 - 110.0 / 375)) < 1e-12)
        #expect(card.sample().contentX.map { abs($0 - 110) < 1e-9 } == true)
        card.press(card.dismiss)
        let after = card.sample()
        #expect(!after.presented)
        // The Push spring leaves from rest at 1, one step in.
        #expect(after.progress < 1 && after.progress > 0.9)
        // Still held, the finger moves the card no more.
        card.runtime.send(.touchChanged(id: 1, Point2(x: 200, y: 335)))
        card.tick()
        #expect(card.sample().progress < after.progress)
        card.runtime.send(.touchEnded(id: 1, Point2(x: 200, y: 335)))
        card.rest()
        #expect(card.sample().progress == 0 && card.sample().contentX == nil)
    }

    /// Edge Swipe stored off locks the swipe; cabled, it locks and unlocks live; a Modal
    /// Transition never swipes. Each drags nothing, and the card stays where it is.
    @Test func nestedEdgeSwipeFollowsStoredAndCabledEnableAndTransition() throws {
        func locked(_ card: EdgeCard) {
            let samples = card.swipe([6, 10, 100, 250, 300], after: 3)
            #expect(samples.allSatisfy { $0.progress == 1 && $0.presented && $0.contentX == 0 })
        }
        let stored = try EdgeCard(stored: false)
        stored.presentAndRest()
        locked(stored)

        var cabled = try EdgeCard(stored: false, cabled: true)
        cabled.presentAndRest()
        cabled.change(cabled.edgeSwipe, .bool(false))
        locked(cabled)
        cabled.change(cabled.edgeSwipe, .bool(true))
        let unlocked = cabled.swipe([6, 10, 18], after: 0)
        #expect(abs(unlocked[2].progress - (1 - 8.0 / 375)) < 1e-12)
        cabled.rest()

        var modal = try EdgeCard()
        modal.change(modal.transition, .number(1))
        modal.presentAndRest()
        locked(modal)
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
            let edge = try #require(frame.children.first { $0.name == "Push Gradient" })
            #expect(edge.opacity == 0)
            #expect(edge.origin.x == -10 && edge.size == Size2(width: 10, height: frame.size.height))
            #expect(frame.children.map(\.name) == ["Push Background", "Push Gradient", "Sublayer Placeholder"])
            for (name, expected) in ["Progress": Value.number(1), "Presented": .bool(true), "X Offset": .number(-112.5)] {
                let port = try #require(source.patches[id]?.outputs.first { $0.name == name })
                let route = try #require(source.routedOutputs[id]?[port.id])
                #expect(runtime.outputValue(route) == expected)
            }
        }
    }
}
