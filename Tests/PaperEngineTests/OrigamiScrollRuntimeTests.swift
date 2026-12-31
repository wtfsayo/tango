import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// A Scroll as the Origami importer makes it, run by the Runtime with real touches: the
/// gesture arena hands it a finger, and `OrigamiScroll` moves the content.
@Suite struct OrigamiScrollRuntimeTests {
    let frame = 1.0 / 60.0

    /// A viewport of the given size holding content of another; `modeX` and `modeY` are
    /// Origami's Scroll X and Y (0 off, 1 free, 2 paging).
    func make(
        viewport: (Double, Double) = (200, 700), content: (Double, Double),
        axis: String = "Vertical", modeX: Double = 0, modeY: Double = 1, settings: Value = .object([:])
    ) -> (Runtime, NodeID) {
        let body = Layer(kind: .view, properties: [.size: .size(Size2(width: content.0, height: content.1))])
        var port = Layer(kind: .view, properties: [.size: .size(Size2(width: viewport.0, height: viewport.1))])
        port.children = [body]
        let scroll = PatchNode(kind: "scroll", inputs: [
            "axis": .text(axis), "modeX": .number(modeX), "modeY": .number(modeY), "settings": settings,
            "viewportWidth": .number(viewport.0), "viewportHeight": .number(viewport.1),
            "contentWidth": .number(content.0), "contentHeight": .number(content.1),
        ], layerID: port.id)
        let runtime = Runtime(document: Document(screen: Layer(kind: .screen, children: [port]), graph: Graph(nodes: [scroll])))
        runtime.tick(dt: frame)
        return (runtime, scroll.id)
    }

    func output(_ runtime: Runtime, _ node: NodeID, _ port: String = "offset") -> Value {
        runtime.outputValue(PortRef(node: node, port: port))!
    }

    func offset(_ runtime: Runtime, _ node: NodeID, _ port: String = "offset") -> Double {
        output(runtime, node, port).numberValue
    }

    /// A finger down at `start` that moves by `step` a frame for `frames` frames, and lifts.
    func flick(_ runtime: Runtime, from start: Point2, step: Point2, frames: Int, lift: Bool = true) {
        runtime.send(.touchDown(start))
        runtime.tick(dt: frame)
        var point = start
        for _ in 0..<frames {
            point = Point2(x: point.x + step.x, y: point.y + step.y)
            runtime.send(.touchMoved(point))
            runtime.tick(dt: frame)
        }
        if lift {
            runtime.send(.touchUp(point))
            runtime.tick(dt: frame)
        }
    }

    @Test func theContentFollowsTheFingerFromWhereItLeftTheSlopThenCoastsOnUIKitsDecay() {
        let (runtime, node) = make(content: (200, 20_000))
        // Twelve points a frame, up. The first move leaves the ten point slop by two.
        runtime.send(.touchDown(Point2(x: 100, y: 650)))
        runtime.tick(dt: frame)
        var y = 650.0
        for move in 1...5 {
            y -= 12
            runtime.send(.touchMoved(Point2(x: 100, y: y)))
            runtime.tick(dt: frame)
            #expect(offset(runtime, node) == -2 - 12 * Double(move - 1), "move \(move)")
        }
        #expect(output(runtime, node, "dragging") == .bool(true))
        for _ in 6...20 {
            y -= 12
            runtime.send(.touchMoved(Point2(x: 100, y: y)))
            runtime.tick(dt: frame)
        }
        let released = offset(runtime, node)
        #expect(released == -2 - 12 * 19)
        runtime.send(.touchUp(Point2(x: 100, y: y)))
        runtime.tick(dt: frame)
        #expect(output(runtime, node, "dragging") == .bool(false))
        runtime.advance(seconds: 10)
        // The release speed is the last five frames' 720 points a second. UIKit's decay (0.998
        // a millisecond) carries it on by 0.499 of it, to the nearest half point.
        #expect(abs(offset(runtime, node) - (released - 0.499 * 720)) <= 0.5)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func repeatedScrollUsesTheTouchedRowsModeAndOffset() throws {
        let viewport = Layer(kind: .view, properties: [.size: .size(Size2(width: 120, height: 200))])
        let scroll = PatchNode(kind: "scroll", inputs: [
            "axis": .text("Vertical"), "modeX": .number(0), "viewportWidth": .number(120),
            "viewportHeight": .number(200), "contentWidth": .number(120), "contentHeight": .number(600),
        ], layerID: viewport.id)
        let loop = PatchNode(kind: "loop", inputs: ["count": .number(2)])
        let spacing = PatchNode(kind: "multiply", inputs: ["b": .number(130)])
        var document = Document(screen: Layer(kind: .screen, children: [viewport]), graph: Graph(nodes: [scroll, loop, spacing]))
        let view = try #require(document.graph.viewNode(layer: viewport.id))
        let index = PortRef(node: loop.id, port: "index")
        document.graph.connect(from: index, to: PortRef(node: spacing.id, port: "a"))
        document.graph.connect(from: PortRef(node: spacing.id, port: "result"), to: PortRef(node: view.id, port: "x"))
        // The first copy is off, the second scrolls freely.
        document.graph.connect(from: index, to: PortRef(node: scroll.id, port: "modeY"))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        flick(runtime, from: Point2(x: 170, y: 150), step: Point2(x: 0, y: -12), frames: 5, lift: false)
        #expect(runtime.outputValues(PortRef(node: scroll.id, port: "dragging")) == [.bool(false), .bool(true)])
        #expect(runtime.outputValues(PortRef(node: scroll.id, port: "offsetY")) == [.number(0), .number(-50)])
    }

    @Test func handoffToTheCardStopsTheImportedListAtItsEdge() {
        let list = Layer(kind: .view, properties: [.size: .size(Size2(width: 200, height: 300))])
        let card = Layer(kind: .view, properties: [.size: .size(Size2(width: 300, height: 600))], children: [list])
        let pan = PatchNode(kind: "pan", inputs: ["direction": .text("Vertical"), "handoff": .bool(true)], layerID: card.id)
        let scroll = PatchNode(kind: "scroll", inputs: [
            "modeX": .number(0), "modeY": .number(1),
            "viewportWidth": .number(200), "viewportHeight": .number(300),
            "contentWidth": .number(200), "contentHeight": .number(900),
        ], layerID: list.id)
        let runtime = Runtime(document: Document(screen: Layer(kind: .screen, children: [card]), graph: Graph(nodes: [pan, scroll])))
        runtime.tick(dt: frame)
        flick(runtime, from: Point2(x: 100, y: 200), step: Point2(x: 0, y: -12), frames: 5, lift: false)
        #expect(offset(runtime, scroll.id) == -50)
        for y in stride(from: 152, through: 212, by: 12) {
            runtime.send(.touchMoved(Point2(x: 100, y: Double(y))))
            runtime.tick(dt: frame)
        }
        #expect(output(runtime, pan.id, "panning") == .bool(true))
        #expect(output(runtime, scroll.id, "dragging") == .bool(false))
        for _ in 0..<6 {
            #expect(offset(runtime, scroll.id) == 0)
            #expect(offset(runtime, scroll.id, "velocity") == 0)
            runtime.tick(dt: frame)
        }
    }

    @Test func aPagedScrollTurnsOnePageOnAFlickAndStaysOnAShortDrag() {
        // Three pages of 200.
        let (runtime, node) = make(viewport: (200, 200), content: (600, 200), axis: "Horizontal", modeX: 2, modeY: 0)
        flick(runtime, from: Point2(x: 180, y: 100), step: Point2(x: -10, y: 0), frames: 8)
        runtime.advance(seconds: 4)
        #expect(offset(runtime, node) == -200)
        #expect(output(runtime, node, "pageX") == .number(1))

        // Thirty points the other way, stopped before the finger lifts: back where it was.
        flick(runtime, from: Point2(x: 100, y: 100), step: Point2(x: 3, y: 0), frames: 10, lift: false)
        for _ in 0..<4 {
            runtime.tick(dt: frame)
        }
        runtime.send(.touchUp(Point2(x: 130, y: 100)))
        runtime.tick(dt: frame)
        runtime.advance(seconds: 4)
        #expect(offset(runtime, node) == -200)
        #expect(output(runtime, node, "pageX") == .number(1))

        // Another flick from there reaches the last page, and one more goes no further.
        flick(runtime, from: Point2(x: 180, y: 100), step: Point2(x: -10, y: 0), frames: 8)
        runtime.advance(seconds: 4)
        #expect(offset(runtime, node) == -400)
        flick(runtime, from: Point2(x: 180, y: 100), step: Point2(x: -10, y: 0), frames: 8)
        runtime.advance(seconds: 4)
        #expect(offset(runtime, node) == -400)
        #expect(output(runtime, node, "pageX") == .number(2))
    }

    @Test func aDragThatBeginsSidewaysNeverMovesAScrollThatIsVerticalUnlessLockingIsOff() {
        func drag(_ settings: Value) -> Double {
            let (runtime, node) = make(content: (200, 5000), settings: settings)
            flick(runtime, from: Point2(x: 150, y: 500), step: Point2(x: -14, y: -3), frames: 8, lift: false)
            return offset(runtime, node)
        }
        #expect(drag(.object([:])) == 0)
        #expect(drag(.object(["DirectionalLockEnabled": .bool(true)])) == 0)
        // Free of it, the finger's vertical travel moves the content.
        #expect(drag(.object(["DirectionalLockEnabled": .bool(false)])) < -10)
    }

    @Test func contentShorterThanItsViewportStillBouncesAndReturns() {
        let (runtime, node) = make(content: (200, 300))
        flick(runtime, from: Point2(x: 100, y: 100), step: Point2(x: 0, y: 8), frames: 12, lift: false)
        #expect(offset(runtime, node) > 0)
        runtime.send(.touchUp(Point2(x: 100, y: 196)))
        runtime.tick(dt: frame)
        runtime.advance(seconds: 4)
        #expect(offset(runtime, node) == 0)
    }

    @Test func aJumpThroughTheSettingsGoesThereAtOnceInOriginsOwnCoordinates() {
        // Jump Y held on with an instant style: the content sits at the jump position.
        let settings: Value = .object(["JumpY": .bool(true), "JumpStyleY": .number(1), "JumpPositionY": .number(-300)])
        let (runtime, node) = make(content: (200, 2000), settings: settings)
        runtime.tick(dt: frame)
        #expect(offset(runtime, node) == -300)
    }

    @Test func aTwoAxisScrollMovesBothAxesAndKeepsTheLegacyOffsetOnTheVerticalAxis() {
        let settings: Value = .object(["DirectionalLockEnabled": .bool(false)])
        let (runtime, node) = make(viewport: (200, 200), content: (600, 600), axis: "Vertical", modeX: 1, modeY: 1, settings: settings)
        flick(runtime, from: Point2(x: 180, y: 180), step: Point2(x: -12, y: -12), frames: 8, lift: false)
        let x = offset(runtime, node, "offsetX")
        let y = offset(runtime, node, "offsetY")
        #expect(x < -20 && y < -20)
        #expect(abs(x - y) < 0.01)
        #expect(offset(runtime, node) == y)
        runtime.send(.touchUp(Point2(x: 84, y: 84)))
        runtime.tick(dt: frame)
        runtime.advance(seconds: 4)
        #expect(offset(runtime, node, "offsetX") >= -400 && offset(runtime, node, "offsetX") <= 0)
        #expect(offset(runtime, node, "offsetY") >= -400 && offset(runtime, node, "offsetY") <= 0)
    }

    @Test func twoScrollsSharingSettingsKeepTheirOwnPaddingAndAuthoredSettings() {
        let contentA = Layer(kind: .view, properties: [.size: .size(Size2(width: 600, height: 200))])
        var viewA = Layer(kind: .view, properties: [.position: .point(Point2(x: 0, y: 0)), .size: .size(Size2(width: 200, height: 200))])
        viewA.children = [contentA]
        let contentB = Layer(kind: .view, properties: [.size: .size(Size2(width: 600, height: 200))])
        var viewB = Layer(kind: .view, properties: [.position: .point(Point2(x: 0, y: 300)), .size: .size(Size2(width: 200, height: 200))])
        viewB.children = [contentB]
        let settings = PatchNode(kind: "origamiScrollSettings", inputs: [
            "contentPadding": .size(Size2(width: 40, height: 0)),
        ])
        func scroll(_ view: Layer, padding: Double) -> PatchNode {
            PatchNode(kind: "scroll", inputs: [
                "modeX": .number(2), "modeY": .number(0),
                "viewportWidth": .number(200), "viewportHeight": .number(200),
                "contentWidth": .number(600), "contentHeight": .number(200),
                "contentPadding": .size(Size2(width: padding, height: 0)),
                "contentAnchor": .point(.zero), "localGeometry": .bool(true),
            ], layerID: view.id)
        }
        let scrollA = scroll(viewA, padding: 0)
        let scrollB = scroll(viewB, padding: 100)
        var graph = Graph(nodes: [settings, scrollA, scrollB])
        graph.connect(from: PortRef(node: settings.id, port: "settings"), to: PortRef(node: scrollA.id, port: "settings"))
        graph.connect(from: PortRef(node: settings.id, port: "settings"), to: PortRef(node: scrollB.id, port: "settings"))
        var screen = Layer(kind: .screen, children: [viewA, viewB])
        screen.set(.size, .size(Size2(width: 400, height: 600)))
        let runtime = Runtime(document: Document(screen: screen, graph: graph))
        runtime.tick(dt: frame)
        flick(runtime, from: Point2(x: 180, y: 100), step: Point2(x: -10, y: 0), frames: 8)
        runtime.advance(seconds: 4)
        #expect(offset(runtime, scrollA.id) == -200)
        flick(runtime, from: Point2(x: 180, y: 400), step: Point2(x: -10, y: 0), frames: 8)
        runtime.advance(seconds: 4)
        #expect(offset(runtime, scrollB.id) == -250)
        #expect(runtime.document.graph.nodes.first { $0.id == settings.id }?.inputs["contentPadding"] == .size(Size2(width: 40, height: 0)))
    }

    @Test func theScrollSettingsPatchCarriesTheContentsPaddingAndAnchor() throws {
        let definition = try #require(StandardPatches.origamiScroll.first { $0.kind == "origamiScrollSettings" })
        let ports = PatchRegistry.standard.ports(for: PatchNode(kind: "origamiScrollSettings"))
        var inputs = ports.inputs.map(\.defaultValue)
        let padding = try #require(ports.inputs.firstIndex { $0.id == "contentPadding" })
        let anchor = try #require(ports.inputs.firstIndex { $0.id == "contentAnchor" })
        let jump = try #require(ports.inputs.firstIndex { $0.id == "jumpY" })
        inputs[padding] = .size(Size2(width: 0, height: 40))
        inputs[anchor] = .point(Point2(x: 0.5, y: 0))
        inputs[jump] = .pulse(true)
        var context = EvalContext(inputs: inputs, outputs: [.object([:])], state: nil, dt: frame, time: 0, valueType: .number)
        definition.evaluate(&context)
        guard case let .object(settings) = context.outputs[0] else { Issue.record("not an object"); return }
        #expect(settings["ContentPadding"] == .size(Size2(width: 0, height: 40)))
        #expect(settings["ContentAnchor"] == .point(Point2(x: 0.5, y: 0)))
        #expect(settings["JumpY"] == .bool(true))
        #expect(settings["JumpX"] == .bool(false))
        #expect(settings["DirectionalLockEnabled"] == .bool(true))
    }
}
