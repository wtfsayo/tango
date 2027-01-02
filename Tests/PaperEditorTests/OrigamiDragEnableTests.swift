import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// `origami.Drag`'s Enable goes to its Gesture (`GesturePatch.cpp`). Off, the layer is no
/// touch target (`clearObservedLayerPath`), the touch is let go as if lifted, Velocity and
/// Translation read zero and Position stays. On again, the Gesture takes the first touch
/// still down whose layers include its own (`Touch::doesHit`, fixed where the touch came
/// down), or any touch with no layer, and measures it from there. Each copy of a repeated
/// layer has its own Gesture and Enable.
@MainActor
@Suite struct OrigamiDragEnableTests {
    private typealias Port = OrigamiGraph.SourcePort
    private let frame = 1.0 / 60

    private struct Imported {
        var screen: Layer
        var square: Layer
        var interaction: PatchNode
        var nodes: [PatchNode]
        var cables: [Connection]
        var position: PortRef
        var translation: PortRef
        /// Where the import sends a cable into Enable: the Drag Position and its Interaction.
        var enable: [PortRef]
        /// The Interaction's Layer, when the file cables it.
        var layer: PortRef?
    }

    /// A Drag on an 80 pt square at (20, 20), over an optional full-screen view behind it,
    /// imported as a file would be.
    private func imported(target: UInt64? = 99, enabled: Bool = true, wiredLayer: Bool = false,
                          behind: Layer? = nil, tagged: Bool = false) throws -> Imported {
        let square = Layer(name: "Square", kind: .view, properties: [
            .position: .point(Point2(x: 20, y: 20)),
            .size: .size(Size2(width: 80, height: 80)),
        ])
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(Size2(width: 375, height: 667))],
                           children: (behind.map { [$0] } ?? []) + [square])
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.layers[99] = square
        graph.patches[1] = .init(builtin: 0, prototype: "origami.Drag", name: "Drag", inputs: [
            Port(id: 11, name: tagged ? "Layer" : "Enable", defaultValue: .bool(enabled), type: 5, tag: tagged ? 2 : 0),
            Port(id: 12, name: tagged ? "Enable" : "Layer", type: 13, tag: tagged ? 102 : 0),
            Port(id: 13, name: "Start", defaultValue: .point(.zero), type: 1),
            Port(id: 14, name: "Reset", defaultValue: .pulse(false), type: 5),
            Port(id: 15, name: "Settings", type: 13),
        ], outputs: [
            Port(id: 21, name: "Position", type: 1),
            Port(id: 22, name: "Velocity", type: 17),
            Port(id: 23, name: "Translation", type: 17),
        ])
        graph.patchOrder = [1]
        graph.targets[12] = target
        if wiredLayer { graph.connections.append((2, 31, 1, 12)) }
        try graph.createNodes()
        var cables: [Connection] = []
        graph.attachInputs(to: screen, cables: &cables)
        try graph.connectScroll(screen: screen, cables: &cables)
        let interaction = try #require(graph.nodes[1])
        let enable = [try #require(graph.routedInputs[1]?[11]),
                      PortRef(node: interaction.id, port: try #require(graph.ports[1]?[11]))]
        var layer: PortRef?
        if wiredLayer { layer = PortRef(node: interaction.id, port: try #require(graph.ports[1]?[12])) }
        return Imported(screen: screen, square: square, interaction: interaction, nodes: [interaction] + graph.generated,
                        cables: cables, position: try #require(graph.routedOutputs[1]?[21]),
                        translation: try #require(graph.routedOutputs[1]?[23]), enable: enable, layer: layer)
    }

    /// The document saved and opened again.
    private func reopen(_ document: PaperModel.Document) throws -> Runtime {
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: frame)
        return runtime
    }

    /// The Drag with a key's Down cabled into its Enable, `extra` patches and `cables` beside it.
    private func keyed(_ drag: Imported, extra: [PatchNode] = [], cables extraCables: [Connection] = []) -> PaperModel.Document {
        let key = PatchNode(kind: "keyboard", inputs: ["key": .text("a")])
        let cables = drag.enable.map { Connection(from: .init(node: key.id, port: "down"), to: $0) }
        return PaperModel.Document(screen: drag.screen, graph: Graph(nodes: [key] + extra + drag.nodes,
                                                                     connections: drag.cables + cables + extraCables))
    }

    private func step(_ runtime: Runtime, _ event: InputEvent? = nil) {
        if let event { runtime.send(event) }
        runtime.tick(dt: frame)
    }

    private func down(_ runtime: Runtime, _ node: PatchNode) -> [Bool] {
        runtime.outputValues(.init(node: node.id, port: "down")).map(\.boolValue)
    }

    @Test(arguments: [true, false])
    func aTurnedOffDragLeavesTheFingerToTheViewBehindAndItsPositionAtStart(tagged: Bool) throws {
        for enabled in [false, true] {
            let back = Layer(name: "Back", kind: .view, properties: [.size: .size(Size2(width: 375, height: 667))])
            let drag = try imported(enabled: enabled, behind: back, tagged: tagged)
            let behind = PatchNode.interaction(on: back.id)
            let runtime = try reopen(PaperModel.Document(
                screen: drag.screen, graph: Graph(nodes: [behind] + drag.nodes, connections: drag.cables)))
            step(runtime, .touchBegan(id: 1, Point2(x: 40, y: 40)))
            step(runtime, .touchChanged(id: 1, Point2(x: 60, y: 50)))
            #expect(down(runtime, drag.interaction) == [enabled])
            // Only a Drag that is on is a touch target in front of the view behind it.
            #expect(down(runtime, behind) == [!enabled])
            #expect(runtime.outputValue(drag.position) == .point(enabled ? Point2(x: 20, y: 10) : .zero))
            #expect(runtime.outputValue(drag.translation) == .size(enabled ? Size2(width: 20, height: 10) : .zero))
        }
    }

    @Test func turningEnableOffMidDragLetsGoAndOnAgainTakesTheHeldFingerFromWhereItIs() throws {
        let drag = try imported()
        let runtime = try reopen(keyed(drag))
        step(runtime, .keyDown("a"))
        step(runtime, .touchBegan(id: 1, Point2(x: 40, y: 40)))
        step(runtime, .touchChanged(id: 1, Point2(x: 60, y: 50)))
        #expect(runtime.outputValue(drag.position) == .point(Point2(x: 20, y: 10)))
        #expect(runtime.outputValue(drag.translation) == .size(Size2(width: 20, height: 10)))

        // Off: released, Translation zero, and the held finger no longer moves Position.
        step(runtime, .keyUp("a"))
        #expect(down(runtime, drag.interaction) == [false])
        #expect(runtime.outputValue(drag.translation) == .size(.zero))
        step(runtime, .touchChanged(id: 1, Point2(x: 100, y: 90)))
        #expect(runtime.outputValue(drag.position) == .point(Point2(x: 20, y: 10)))

        // On again: the finger still down on the square is taken, with no jump for the
        // distance it went while off.
        step(runtime, .keyDown("a"))
        #expect(down(runtime, drag.interaction) == [true])
        #expect(runtime.outputValue(drag.position) == .point(Point2(x: 20, y: 10)))
        // Translation and its 4 pt slop count from where it was taken, not where it landed.
        step(runtime, .touchChanged(id: 1, Point2(x: 103, y: 90)))
        #expect(runtime.outputValue(drag.position) == .point(Point2(x: 23, y: 10)))
        #expect(runtime.outputValue(drag.translation) == .size(.zero))
        step(runtime, .touchChanged(id: 1, Point2(x: 110, y: 90)))
        #expect(runtime.outputValue(drag.position) == .point(Point2(x: 30, y: 10)))
        #expect(runtime.outputValue(drag.translation) == .size(Size2(width: 10, height: 0)))
        step(runtime, .touchEnded(id: 1, Point2(x: 110, y: 90)))
        #expect(down(runtime, drag.interaction) == [false])
        #expect(runtime.outputValue(drag.position) == .point(Point2(x: 30, y: 10)))
        #expect(runtime.outputValue(drag.translation) == .size(.zero))

        // A finger that lifted while off is gone: turning on again takes nothing.
        step(runtime, .touchBegan(id: 2, Point2(x: 40, y: 40)))
        step(runtime, .keyUp("a"))
        step(runtime, .touchEnded(id: 2, Point2(x: 40, y: 40)))
        step(runtime, .keyDown("a"))
        #expect(down(runtime, drag.interaction) == [false])
        #expect(runtime.outputValue(drag.position) == .point(Point2(x: 30, y: 10)))
    }

    @Test func aFingerThatCameDownWhileOffIsTakenOnlyWhereItsLayersIncludeTheDrags() throws {
        // Another listener makes the square a touch target, as a Long Press that turns the
        // Drag on does: the finger held on it is taken once the Drag is on.
        let drag = try imported()
        var press = PatchNode.interaction(on: drag.square.id)
        press.origamiInteraction = true
        press.observesDescendantTouches = true
        let runtime = try reopen(keyed(drag, extra: [press]))
        step(runtime, .touchBegan(id: 1, Point2(x: 40, y: 40)))
        #expect(down(runtime, press) == [true])
        #expect(down(runtime, drag.interaction) == [false])
        step(runtime, .keyDown("a"))
        #expect(down(runtime, drag.interaction) == [true])
        step(runtime, .touchChanged(id: 1, Point2(x: 50, y: 45)))
        #expect(runtime.outputValue(drag.position) == .point(Point2(x: 10, y: 5)))

        // With nothing else listening, the square was no touch target where it came down.
        let lone = try imported()
        let alone = try reopen(keyed(lone))
        step(alone, .touchBegan(id: 1, Point2(x: 40, y: 40)))
        step(alone, .keyDown("a"))
        #expect(down(alone, lone.interaction) == [false])
        step(alone, .touchChanged(id: 1, Point2(x: 50, y: 45)))
        #expect(alone.outputValue(lone.position) == .point(.zero))

        // With no layer, any finger is the Drag's once it is on.
        let screenDrag = try imported(target: 0)
        let anywhere = try reopen(keyed(screenDrag))
        step(anywhere, .touchBegan(id: 1, Point2(x: 200, y: 300)))
        step(anywhere, .keyDown("a"))
        #expect(down(anywhere, screenDrag.interaction) == [true])
        step(anywhere, .touchChanged(id: 1, Point2(x: 215, y: 320)))
        #expect(anywhere.outputValue(screenDrag.position) == .point(Point2(x: 15, y: 20)))
    }

    @Test func eachCopyOfARepeatedSquareTurnsOffAndTakesItsFingerBackByItself() throws {
        let drag = try imported()
        let key = PatchNode(kind: "keyboard", inputs: ["key": .text("a")])
        // Copy 0 follows the key; copy 1 is always on.
        let enabled = PatchNode(kind: "loopBuilder", inputs: ["value0": .bool(false), "value1": .bool(true)],
                                valueType: .bool, inputCount: 2)
        let xs = PatchNode(kind: "loopBuilder", inputs: ["value0": .number(0), "value1": .number(100)],
                           valueType: .number, inputCount: 2)
        var document = PaperModel.Document(screen: drag.screen, graph: Graph(
            nodes: [key, enabled, xs] + drag.nodes,
            connections: drag.cables + drag.enable.map { Connection(from: .init(node: enabled.id, port: "loop"), to: $0) }
                + [Connection(from: .init(node: key.id, port: "down"), to: .init(node: enabled.id, port: "value0"))]))
        let view = try #require(document.graph.viewNode(layer: drag.square.id))
        document.graph.connect(from: .init(node: xs.id, port: "loop"), to: .init(node: view.id, port: "x"))
        let runtime = try reopen(document)
        step(runtime, .keyDown("a"))
        step(runtime, .touchBegan(id: 1, Point2(x: 40, y: 40)))
        step(runtime, .touchChanged(id: 1, Point2(x: 60, y: 50)))
        #expect(runtime.outputValues(drag.position) == [.point(Point2(x: 20, y: 10)), .point(.zero)])

        // Copy 0 off: it lets go, and copy 1 still takes its own finger.
        step(runtime, .keyUp("a"))
        step(runtime, .touchBegan(id: 2, Point2(x: 140, y: 40)))
        step(runtime, .touchChanged(id: 2, Point2(x: 150, y: 40)))
        #expect(down(runtime, drag.interaction) == [false, true])
        #expect(runtime.outputValues(drag.position) == [.point(Point2(x: 20, y: 10)), .point(Point2(x: 10, y: 0))])

        // Copy 0 on again takes back its own finger, not copy 1's.
        step(runtime, .keyDown("a"))
        #expect(down(runtime, drag.interaction) == [true, true])
        step(runtime, .touchChanged(id: 1, Point2(x: 70, y: 50)))
        #expect(runtime.outputValues(drag.position) == [.point(Point2(x: 30, y: 10)), .point(Point2(x: 10, y: 0))])
    }

    @Test func aCabledLayerTurnsOffAndOnAndOneNamingNoViewTakesNoFinger() throws {
        for names in [true, false] {
            let drag = try imported(target: 0, wiredLayer: true)
            let layer = try #require(drag.layer)
            let name = PatchNode(kind: "value", inputs: ["value": .text(names ? drag.square.id.uuidString : UUID().uuidString)],
                                 valueType: .text)
            let runtime = try reopen(keyed(drag, extra: [name],
                                           cables: [Connection(from: .init(node: name.id, port: "value"), to: layer)]))
            step(runtime, .keyDown("a"))
            step(runtime, .touchBegan(id: 1, Point2(x: 40, y: 40)))
            step(runtime, .touchChanged(id: 1, Point2(x: 60, y: 50)))
            #expect(runtime.outputValue(drag.position) == .point(names ? Point2(x: 20, y: 10) : .zero))
            step(runtime, .keyUp("a"))
            #expect(down(runtime, drag.interaction).allSatisfy { !$0 })
            step(runtime, .touchChanged(id: 1, Point2(x: 100, y: 90)))
            step(runtime, .keyDown("a"))
            #expect(down(runtime, drag.interaction).contains(true) == names)
            step(runtime, .touchChanged(id: 1, Point2(x: 110, y: 90)))
            #expect(runtime.outputValue(drag.position) == .point(names ? Point2(x: 30, y: 10) : .zero))
        }
    }
}
