import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiPopSwitchTouchTests {
    @Test func unlabeledVerticalSwipeAndForceReachTheirOwnCablesAfterReopening() throws {
        let data = OrigamiSoundPlayerImportTests.file([
            .init(id: 1, builtin: 0, prototype: "origami.PopSwitch", name: "Switch", inputs: [
                .init(id: 11, tag: 12, type: 0, literal: .number(100)),
                .init(id: 12, tag: 1, type: 5, literal: .bool(true)),
                .init(id: 13, tag: 10, type: 6, literal: .integer(2), subtype: 2),
                .init(id: 14, tag: 100, type: 13, subtype: 1),
                .init(id: 15, tag: 11, type: 0, literal: .number(0)),
            ], outputs: [.init(id: 16, tag: 112, type: 5), .init(id: 17, tag: 110, type: 0)]),
            .init(id: 2, builtin: 0, prototype: "builtin.layer.interaction", name: "Press", inputs: [
                .init(id: 21, tag: 1, type: 5, literal: .bool(true)), .init(id: 22, tag: 100, type: 13, subtype: 1),
            ], outputs: [.init(id: 23, tag: 1005, type: 0), .init(id: 24, tag: 1010, type: 1, subtype: 1)]),
            .init(id: 3, builtin: 4001, name: "Distance", inputs: [.init(id: 31, tag: 1, type: 0)],
                  outputs: [.init(id: 32, tag: 2, type: 0)]),
            .init(id: 4, builtin: 4001, name: "Pressure", inputs: [.init(id: 41, tag: 1, type: 0)],
                  outputs: [.init(id: 42, tag: 2, type: 0)]),
        ], cables: [((1, 17), (3, 31)), ((2, 23), (4, 41))])
        let imported = try OrigamiImport.load(data)
        let document = try PaperModel.Document.decode(from: imported.package.document.encoded())
        let distance = try #require(document.graph.nodes.first { $0.name == "Distance" })
        let pressure = try #require(document.graph.nodes.first { $0.name == "Pressure" })
        let runtime = Runtime(document: document)
        let frame = 1.0 / 60
        runtime.tick(dt: frame)
        runtime.send(.touchBegan(id: 1, Point2(x: 40, y: 40)))
        runtime.send(.touchForce(id: 1, 4.5))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(.init(node: pressure.id, port: "value")) == .number(4.5))
        runtime.send(.touchChanged(id: 1, Point2(x: 65, y: 100)))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(.init(node: distance.id, port: "value")) == .number(60))
        runtime.send(.touchEnded(id: 1, Point2(x: 65, y: 100)))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(.init(node: pressure.id, port: "value")) == .number(0))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil), arguments: [false, true])
    func stockGestureAndLayerFollowEditsAfterReopening(cabled: Bool) throws {
        let folder = try #require(try OrigamiFixture.stockFolders()["origami.PopSwitch"])
        let (source, imported) = try OrigamiFixture.stock(in: folder, drivingInputs: cabled)
        let pop = try #require(imported.graph.nodes.first { $0.kind == "origamiPopSwitch" })
        let card = Layer(name: "Card", kind: .view, properties: [
            .anchor: .point(.zero), .position: .point(.zero), .size: .size(Size2(width: 150, height: 150)),
            .scale: .number(0.75),
        ])
        let frame = 1.0 / 60
        var document = imported
        document.screen.children.append(card)
        func edit(_ index: Int, _ value: Value) throws {
            let input: PortRef
            if cabled {
                let driver = try #require(source.nodes[OrigamiFixture.stockDriver(index).patch])
                input = .init(node: driver.id, port: "value")
            } else {
                let instance = try #require(source.patches[42])
                let port = instance.inputs[index].id
                if let route = source.routedInputs[42]?[port] {
                    input = route
                } else {
                    input = .init(node: pop.id, port: try #require(source.ports[42]?[port]))
                }
            }
            document.graph.update(input.node) { $0.inputs[input.port] = value }
        }
        func reopen() throws -> Runtime {
            let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
            runtime.tick(dt: frame)
            return runtime
        }
        func value(_ runtime: Runtime) throws -> Double {
            try #require(runtime.outputValue(.init(node: pop.id, port: "value"))?.numberValue)
        }
        try edit(3, .number(0))
        try edit(4, .number(100))
        let inside = Point2(x: 40, y: 40), outside = Point2(x: 200, y: 250)
        let cases: [(Double, String, Point2, Bool, Double)] = [
            (0, "", inside, true, 0),
            (1, "", outside, true, 40),
            (1, "missing", inside, true, 0),
            (1, card.id.uuidString, outside, true, 0),
            (1, card.id.uuidString, inside, false, 0),
            (1, card.id.uuidString, inside, true, 40),
            (2, card.id.uuidString, inside, true, 60),
        ]
        for (gesture, layer, point, enabled, expected) in cases {
            try edit(0, .bool(enabled))
            try edit(1, .text(layer))
            try edit(2, .number(gesture))
            let runtime = try reopen()
            runtime.send(.touchDown(point))
            runtime.tick(dt: frame)
            let moved = point + Point2(x: 40, y: 60)
            runtime.send(.touchMoved(moved))
            runtime.tick(dt: frame)
            #expect(try value(runtime) == expected)
            runtime.send(.touchUp(moved))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(.init(node: pop.id, port: "on")) == .bool(expected > 0))
        }

        // A live retarget releases the old layer while the finger is still down.
        try edit(0, .bool(true))
        try edit(1, .text(card.id.uuidString))
        try edit(2, .number(2))
        let tracking = try reopen()
        tracking.send(.touchDown(inside))
        tracking.tick(dt: frame)
        tracking.send(.touchMoved(Point2(x: 40, y: 90)))
        tracking.tick(dt: frame)
        #expect(try value(tracking) == 50)
        try edit(1, .text("missing"))
        tracking.update(document: try PaperModel.Document.decode(from: document.encoded()))
        tracking.tick(dt: frame)
        #expect(tracking.outputValue(.init(node: pop.id, port: "on")) == .bool(true))

        // Only Down is gated: all four two-finger modes still work outside a disabled target.
        try edit(0, .bool(false))
        let pinches: [(Double, Double)] = [(3, 0.2), (4, -358), (5, 12), (6, 7)]
        for (mode, expected) in pinches {
            try edit(2, .number(mode))
            let runtime = try reopen()
            let arm = Point2(x: 50, y: 0)
            runtime.send(.touchBegan(id: 0, outside - arm))
            runtime.send(.touchBegan(id: 1, outside + arm))
            runtime.tick(dt: frame)
            let angle = 2.0 * Double.pi / 180
            let rotated = Point2(x: cos(angle) * 60, y: sin(angle) * 60)
            let center = outside + Point2(x: 12, y: 7)
            runtime.send(.touchChanged(id: 0, center - rotated))
            runtime.send(.touchChanged(id: 1, center + rotated))
            runtime.tick(dt: frame)
            let actual = try value(runtime)
            #expect(abs(actual - expected) < 1e-6)
        }
    }

    @Test func staticSwipeUsesFirstFingerEvenWhenAnotherFingerHitsTheTarget() throws {
        let card = Layer(name: "Card", kind: .view, properties: [
            .anchor: .point(.zero), .position: .point(.zero), .size: .size(Size2(width: 160, height: 160)),
            .scale: .number(0.75),
        ])
        let screen = Layer(name: "Screen", kind: .screen, children: [card])
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 0, prototype: "origami.PopSwitch", name: "Pop Switch", inputs: [
            .init(id: 11, name: "Layer"), .init(id: 12, name: "Gesture", defaultValue: .number(1)),
            .init(id: 13, name: "Enable", defaultValue: .bool(true)),
        ], outputs: [.init(id: 14, name: "Value")])
        graph.layers[99] = card
        graph.targets[11] = 99
        let pop = PatchNode(kind: "origamiPopSwitch", position: .zero, inputs: ["start": .number(0), "end": .number(100)])
        graph.nodes[1] = pop
        var cables: [Connection] = []
        graph.attachInputs(to: screen, cables: &cables)
        let document = PaperModel.Document(screen: screen, graph: Graph(nodes: [pop] + graph.generated, connections: cables))
        let store = DocumentStore(package: .init(document: try PaperModel.Document.decode(from: document.encoded())))
        let layer = try #require(graph.routedInputs[1]?[11])
        let gesture = try #require(graph.routedInputs[1]?[12])
        let enable = try #require(graph.routedInputs[1]?[13])
        func sample(_ expected: Double) throws {
            let runtime = Runtime(document: try PaperModel.Document.decode(from: store.document.encoded()))
            let frame = 1.0 / 60
            runtime.tick(dt: frame)
            runtime.send(.touchBegan(id: 0, Point2(x: 220, y: 250)))
            runtime.send(.touchBegan(id: 1, Point2(x: 60, y: 60)))
            runtime.tick(dt: frame)
            runtime.send(.touchChanged(id: 0, Point2(x: 250, y: 270)))
            runtime.send(.touchChanged(id: 1, Point2(x: 50, y: 50)))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(.init(node: pop.id, port: "value")) == .number(expected))
        }
        try sample(30)
        store.setLiteral(.number(2), node: gesture.node, port: gesture.port)
        try sample(20)
        store.setLiteral(.text("missing"), node: layer.node, port: layer.port)
        try sample(0)
        store.setLiteral(.text(card.id.uuidString), node: layer.node, port: layer.port)
        try sample(20)
        store.setLiteral(.bool(false), node: enable.node, port: enable.port)
        try sample(0)
        store.setLiteral(.number(5), node: gesture.node, port: gesture.port)
        try sample(10) // Pinch X follows the midpoint, independent of Enable.
        store.setLiteral(.number(0), node: gesture.node, port: gesture.port)
        try sample(0)
    }

    @Test(arguments: [nil, 0, 99] as [UInt64?])
    func secondPressOnChildInterruptsScreenSwitchOnlyForScreenTargets(target: UInt64?) throws {
        let card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(.zero), .anchor: .point(.zero), .size: .size(Size2(width: 200, height: 200)),
        ])
        var page = Layer.newPage(name: "Page")
        page.children = [card]
        let screen = Layer(name: "Screen", kind: .screen, children: [page])
        let tap = PatchNode(kind: PatchKind.interaction, position: .zero, layerID: card.id)
        let pop = PatchNode(kind: "origamiPopSwitch", position: .zero, inputs: ["start": .number(0), "end": .number(100)])
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 0, prototype: "origami.PopSwitch", name: "Pop Switch", inputs: [
            .init(id: 11, name: "Layer"), .init(id: 12, name: "Gesture", defaultValue: .number(1)),
        ], outputs: [.init(id: 13, name: "Value")])
        graph.targets[11] = target
        graph.nodes[1] = pop
        var cables = [Connection(from: .init(node: tap.id, port: "tap"), to: .init(node: pop.id, port: "flip"))]
        graph.attachInputs(to: screen, cables: &cables)
        let drag = graph.generated.first { $0.kind == PatchKind.interaction }
        #expect(drag?.layerID == (target == 99 ? nil : screen.id))
        let runtime = Runtime(document: Document(screen: screen, graph: Graph(nodes: [tap, pop] + graph.generated, connections: cables)))
        let frame = 1.0 / 60
        let center = Point2(x: 80, y: 80)
        let value = PortRef(node: pop.id, port: "value")
        runtime.tick(dt: frame)
        runtime.send(.touchDown(center))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(center))
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        runtime.send(.touchDown(center))
        runtime.tick(dt: frame)
        let interrupted = try #require(runtime.outputValue(value)?.numberValue)
        #expect(interrupted > 0 && interrupted < 100)
        runtime.send(.touchMoved(Point2(x: 78, y: 86)))
        runtime.tick(dt: frame)
        let moved = try #require(runtime.outputValue(value)?.numberValue)
        if target == 99 {
            // An unresolved view must not turn into a screen-wide gesture.
            #expect(moved > interrupted)
        } else {
            #expect(moved == interrupted - 2)
        }
    }
}
