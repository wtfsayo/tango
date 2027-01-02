import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// The Edge Swipe patch a person adds from the Patch Library: it reads the first touch and
/// the screen's width by itself and drags with an imported ios.Screen's steps, so its
/// Progress is 1 − that screen's Dragging Progress (`OrigamiEdgeSwipeTests`).
@Suite struct EdgeSwipePatchTests {
    let frame = 1.0 / 60.0
    let size = Size2(width: 375, height: 667)

    struct Made {
        var document: Document
        var runtime: Runtime
        var swipe: NodeID
        /// An Interaction on a view that covers the screen.
        var card: NodeID
    }

    /// An Edge Swipe whose Enable is off while D is held and whose Reset is R, over a view
    /// with an Interaction that covers the screen. No pages: no navigation takes the touch.
    func make() -> Made {
        let cover = Layer(name: "Card", kind: .view, properties: [.position: .point(.zero), .size: .size(size)])
        let card = PatchNode.interaction(on: cover.id)
        let hold = PatchNode(kind: "keyboard", inputs: ["key": .text("d")])
        let off = PatchNode(kind: "not")
        let reset = PatchNode(kind: "keyboard", inputs: ["key": .text("r")])
        let swipe = PatchNode(kind: StandardPatches.edgeSwipe.kind)
        var graph = Graph(nodes: [card, hold, off, reset, swipe])
        graph.connect(from: PortRef(node: hold.id, port: "down"), to: PortRef(node: off.id, port: "value"))
        graph.connect(from: PortRef(node: off.id, port: "result"), to: PortRef(node: swipe.id, port: "enabled"))
        graph.connect(from: PortRef(node: reset.id, port: "pressed"), to: PortRef(node: swipe.id, port: "reset"))
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(size)], children: [cover])
        let document = Document(screen: screen, graph: graph)
        return Made(document: document, runtime: start(document), swipe: swipe.id, card: card.id)
    }

    func start(_ document: Document) -> Runtime {
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        return runtime
    }

    struct Sample: Equatable {
        var progress: Double
        var offset: Double
        var dragging: Bool
        var completed: Bool
        var cancelled: Bool
    }

    func sample(_ runtime: Runtime, _ swipe: NodeID) -> Sample {
        func out(_ port: String) -> Value { runtime.outputValue(PortRef(node: swipe, port: port)) ?? .number(.nan) }
        return Sample(progress: out("progress").numberValue, offset: out("offset").numberValue,
                      dragging: out("dragging").boolValue, completed: out("completed").pulseValue,
                      cancelled: out("cancelled").pulseValue)
    }

    /// Down at `xs[0]`, one move a frame through the rest, up where the last move was on
    /// the frame after it, then `after` still frames: one sample a frame from the down.
    func swipe(_ made: Made, _ xs: [Double], after: Int, id: Int = 1, runtime: Runtime? = nil) -> [Sample] {
        let runtime = runtime ?? made.runtime
        let y = 335.0
        var samples: [Sample] = []
        runtime.send(.touchBegan(id: id, Point2(x: xs[0], y: y)))
        runtime.tick(dt: frame)
        samples.append(sample(runtime, made.swipe))
        for x in xs.dropFirst() {
            runtime.send(.touchChanged(id: id, Point2(x: x, y: y)))
            runtime.tick(dt: frame)
            samples.append(sample(runtime, made.swipe))
        }
        runtime.send(.touchEnded(id: id, Point2(x: xs[xs.count - 1], y: y)))
        runtime.tick(dt: frame)
        samples.append(sample(runtime, made.swipe))
        for _ in 0..<after {
            runtime.tick(dt: frame)
            samples.append(sample(runtime, made.swipe))
        }
        return samples
    }

    func rest(_ runtime: Runtime) {
        var frames = 0
        while runtime.needsAnotherFrame, frames < 600 {
            runtime.tick(dt: frame)
            frames += 1
        }
    }

    func press(_ runtime: Runtime, _ key: String) {
        runtime.send(.keyDown(key))
        runtime.tick(dt: frame)
        runtime.send(.keyUp(key))
        runtime.tick(dt: frame)
    }

    /// An imported screen's Dragging Progress, frame by frame from the down (edge59 and
    /// cancel59 in `OrigamiEdgeSwipeTests`).
    let pastHalfWay: [Double] = [
        1.0, 1.0, 0.9786666666666667, 0.9466666666666667, 0.9066666666666666, 0.8426666666666667,
        0.7813333333333333, 0.7066666666666667, 0.6293333333333333, 0.5706666666666667, 0.5226666666666666,
        0.48, 0.43466666666666665, 0.30489650760908793, 0.18293790456545275, 0.10976274273927174,
    ]
    let pastHalfWayXs: [Double] = [6, 10, 18, 30, 45, 69, 92, 120, 149, 171, 189, 205, 222]

    @Test func theLibraryOffersItAndNotTheImportedScreensSwipe() {
        let library = PatchRegistry.standard.library.map(\.kind)
        #expect(library.contains(StandardPatches.edgeSwipe.kind))
        #expect(!library.contains(StandardPatches.origamiScreenEdgeSwipe.kind))
        let ports = PatchRegistry.standard.ports(for: PatchNode(kind: StandardPatches.edgeSwipe.kind))
        #expect(ports.inputs.map(\.id) == ["enabled", "reset"])
        #expect(ports.inputs[0].defaultValue == .bool(true))
        #expect(ports.outputs.map(\.id) == ["progress", "offset", "dragging", "completed", "cancelled"])
    }

    @Test func aSwipePastHalfWayFollowsTheFingerGlidesAcrossAndCompletes() {
        let made = make()
        let samples = swipe(made, pastHalfWayXs, after: 2)
        #expect(samples.count == pastHalfWay.count)
        for (index, sample) in samples.enumerated() {
            #expect(abs(sample.progress - (1 - pastHalfWay[index])) < 1e-9, "Progress, frame \(index)")
            #expect(abs(sample.offset - 375 * sample.progress) < 1e-9, "Offset, frame \(index)")
        }
        // The first move only starts the swipe; Dragging is on from there until the lift.
        #expect(!samples[0].dragging && samples[1...12].allSatisfy(\.dragging) && !samples[13].dragging)
        #expect(samples.map(\.completed) == Array(repeating: false, count: 13) + [true, false, false])
        #expect(samples.allSatisfy { !$0.cancelled })
        rest(made.runtime)
        #expect(sample(made.runtime, made.swipe) == Sample(progress: 1, offset: 375, dragging: false, completed: false, cancelled: false))
    }

    /// flick59: a fifth of the way across, but moving fast enough to carry past half way.
    @Test func aFlickShortOfHalfWayStillCompletes() {
        let made = make()
        let samples = swipe(made, [4, 6, 13, 24, 38, 58, 78], after: 0)
        #expect(abs(samples[7].progress - (1 - 0.523510272)) < 1e-9)
        #expect(samples[7].completed && !samples[7].cancelled)
    }

    /// cancel59: held still short of half way and let go, it lands back at once.
    @Test func aDragLetGoShortOfHalfWayLandsBackAndCancels() {
        let made = make()
        let samples = swipe(made, [12, 15, 24, 39, 64, 73, 78, 80, 80, 80, 80, 80], after: 2)
        #expect(abs(samples[11].progress - (1 - 0.8266666666666667)) < 1e-9 && samples[11].dragging)
        #expect(samples[12] == Sample(progress: 0, offset: 0, dragging: false, completed: false, cancelled: true))
        #expect(samples[13...].allSatisfy { $0 == Sample(progress: 0, offset: 0, dragging: false, completed: false, cancelled: false) })
        // And the next swipe drags again, from where its finger is.
        let again = swipe(made, [6, 10, 18], after: 0, id: 2)
        #expect(abs(again[2].progress - 8.0 / 375) < 1e-12)
    }

    /// A swipe needs a frame nearer the left edge than 30 points followed by a move right.
    @Test func aTouchAwayFromTheEdgeIsNotASwipe() {
        let made = make()
        let samples = swipe(made, [30, 60, 120, 200, 280], after: 1)
        #expect(samples.allSatisfy { $0 == Sample(progress: 0, offset: 0, dragging: false, completed: false, cancelled: false) })
        let leftward = swipe(made, [20, 12, 4], after: 1, id: 2)
        #expect(leftward.allSatisfy { $0.progress == 0 && !$0.dragging })
    }

    /// The patch only watches: the view under the finger still has the touch.
    @Test func theSwipeDoesNotTakeTheTouch() {
        let made = make()
        let runtime = made.runtime
        runtime.send(.touchBegan(id: 1, Point2(x: 6, y: 335)))
        runtime.tick(dt: frame)
        for x in [10.0, 60, 120] {
            runtime.send(.touchChanged(id: 1, Point2(x: x, y: 335)))
            runtime.tick(dt: frame)
        }
        #expect(sample(runtime, made.swipe).dragging)
        #expect(runtime.outputValue(PortRef(node: made.card, port: "down"))?.boolValue == true)
    }

    @Test func enableOffMidDragCancelsItUntilTheFingerLifts() {
        let made = make()
        let runtime = made.runtime
        runtime.send(.touchBegan(id: 1, Point2(x: 6, y: 335)))
        runtime.tick(dt: frame)
        for x in [10.0, 60, 250] {
            runtime.send(.touchChanged(id: 1, Point2(x: x, y: 335)))
            runtime.tick(dt: frame)
        }
        #expect(abs(sample(runtime, made.swipe).progress - 240.0 / 375) < 1e-12)
        // Past half way, but switched off: it ends where it began, not as a let-go.
        runtime.send(.keyDown("d"))
        runtime.tick(dt: frame)
        #expect(sample(runtime, made.swipe) == Sample(progress: 0, offset: 0, dragging: false, completed: false, cancelled: true))
        runtime.send(.touchChanged(id: 1, Point2(x: 300, y: 335)))
        runtime.tick(dt: frame)
        // On again, the same finger drags nothing, and lifting it completes nothing.
        runtime.send(.keyUp("d"))
        runtime.tick(dt: frame)
        runtime.send(.touchChanged(id: 1, Point2(x: 320, y: 335)))
        runtime.tick(dt: frame)
        #expect(sample(runtime, made.swipe) == Sample(progress: 0, offset: 0, dragging: false, completed: false, cancelled: false))
        runtime.send(.touchEnded(id: 1, Point2(x: 320, y: 335)))
        runtime.tick(dt: frame)
        #expect(sample(runtime, made.swipe) == Sample(progress: 0, offset: 0, dragging: false, completed: false, cancelled: false))
        rest(runtime)
        #expect(sample(runtime, made.swipe).progress == 0)
        // A new finger swipes again.
        let again = swipe(made, [6, 10, 18], after: 0, id: 2)
        #expect(abs(again[2].progress - 8.0 / 375) < 1e-12)
    }

    @Test func enableOffStartsNoSwipe() {
        let made = make()
        made.runtime.send(.keyDown("d"))
        made.runtime.tick(dt: frame)
        let samples = swipe(made, pastHalfWayXs, after: 3)
        #expect(samples.allSatisfy { $0 == Sample(progress: 0, offset: 0, dragging: false, completed: false, cancelled: false) })
    }

    @Test func aCompletedSwipeHoldsUntilReset() {
        let made = make()
        _ = swipe(made, pastHalfWayXs, after: 0)
        rest(made.runtime)
        #expect(sample(made.runtime, made.swipe).progress == 1)
        // A second swipe does nothing until Reset.
        let held = swipe(made, pastHalfWayXs, after: 1, id: 2)
        #expect(held.allSatisfy { $0.progress == 1 && !$0.dragging && !$0.completed && !$0.cancelled })
        made.runtime.send(.keyDown("r"))
        made.runtime.tick(dt: frame)
        #expect(sample(made.runtime, made.swipe) == Sample(progress: 0, offset: 0, dragging: false, completed: false, cancelled: false))
        made.runtime.send(.keyUp("r"))
        rest(made.runtime)
        let samples = swipe(made, pastHalfWayXs, after: 0, id: 3)
        for (index, sample) in samples.enumerated() {
            #expect(abs(sample.progress - (1 - pastHalfWay[index])) < 1e-9, "Progress, frame \(index)")
        }
        #expect(samples[13].completed)
    }

    @Test func resetMidDragCancelsIt() {
        let made = make()
        let runtime = made.runtime
        runtime.send(.touchBegan(id: 1, Point2(x: 6, y: 335)))
        runtime.tick(dt: frame)
        for x in [10.0, 60] {
            runtime.send(.touchChanged(id: 1, Point2(x: x, y: 335)))
            runtime.tick(dt: frame)
        }
        #expect(sample(runtime, made.swipe).dragging)
        runtime.send(.keyDown("r"))
        runtime.tick(dt: frame)
        #expect(sample(runtime, made.swipe) == Sample(progress: 0, offset: 0, dragging: false, completed: false, cancelled: true))
        runtime.send(.touchChanged(id: 1, Point2(x: 200, y: 335)))
        runtime.tick(dt: frame)
        #expect(sample(runtime, made.swipe).progress == 0)
    }

    @Test func aShorterResetLoopWrapsWithoutCancellingOtherDrags() {
        var graph = Graph()
        let enabled = graph.add(PatchNode(kind: "loopOverArray", inputs: [
            "array": .array([true, true, false, true, true].map(Value.bool))
        ], valueType: .bool))
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("r")]))
        let resets = graph.add(PatchNode(kind: "loopBuilder", valueType: .pulse, inputCount: 2))
        let edge = graph.add(PatchNode(kind: "edgeSwipe"))
        graph.connect(from: .init(node: key, port: "pressed"), to: .init(node: resets, port: "value0"))
        graph.connect(from: .init(node: resets, port: "loop"), to: .init(node: edge, port: "reset"))
        graph.connect(from: .init(node: enabled, port: "value"), to: .init(node: edge, port: "enabled"))
        let runtime = start(Document(screen: Layer(kind: .screen, properties: [.size: .size(size)]), graph: graph))
        func values(_ port: String) -> [Value] { runtime.outputValues(.init(node: edge, port: port)) }
        func send(_ event: InputEvent) {
            runtime.send(event)
            runtime.tick(dt: frame)
        }

        send(.touchBegan(id: 1, .init(x: 6, y: 335)))
        send(.touchChanged(id: 1, .init(x: 10, y: 335)))
        send(.touchChanged(id: 1, .init(x: 250, y: 335)))
        #expect(values("dragging") == [true, true, false, true, true].map(Value.bool))
        send(.keyDown("r"))
        #expect(values("cancelled") == [true, false, false, false, true].map(Value.pulse))
        #expect(values("offset") == [0, 240, 0, 240, 0].map(Value.number))
        send(.keyUp("r"))
        #expect(values("cancelled") == Array(repeating: .pulse(false), count: 5))
        send(.touchEnded(id: 1, .init(x: 250, y: 335)))
        #expect(values("completed") == [false, true, false, true, false].map(Value.pulse))
        rest(runtime)
        #expect(!runtime.needsAnotherFrame)
        #expect(values("completed") == Array(repeating: .pulse(false), count: 5))
        #expect(values("progress") == [0, 1, 0, 1, 0].map(Value.number))
    }

    @Test func shrinkingAndEmptyingDiscardOnlyDepartedSwipes() {
        var graph = Graph()
        let enabled = graph.add(PatchNode(kind: "loopOverArray", inputs: [
            "array": .array([.bool(true), .bool(true)])
        ], valueType: .bool))
        let edge = graph.add(PatchNode(kind: "edgeSwipe"))
        graph.connect(from: .init(node: enabled, port: "value"), to: .init(node: edge, port: "enabled"))
        var document = Document(screen: Layer(kind: .screen, properties: [.size: .size(size)]), graph: graph)
        let runtime = start(document)
        func progress() -> [Value] { runtime.outputValues(.init(node: edge, port: "progress")) }
        func resize(_ count: Int) {
            document.graph.update(enabled) { $0.inputs["array"] = .array(Array(repeating: .bool(true), count: count)) }
            runtime.update(document: document)
            runtime.tick(dt: frame)
        }
        for (index, x) in pastHalfWayXs.enumerated() {
            let point = Point2(x: x, y: 335)
            runtime.send(index == 0 ? .touchBegan(id: 1, point) : .touchChanged(id: 1, point))
            runtime.tick(dt: frame)
        }
        runtime.send(.touchEnded(id: 1, .init(x: 222, y: 335)))
        runtime.tick(dt: frame)
        rest(runtime)
        #expect(progress() == [.number(1), .number(1)])
        resize(1)
        #expect(progress() == [.number(1)])
        resize(2)
        #expect(progress() == [.number(1), .number(0)])
        resize(0)
        #expect(progress().isEmpty)
        resize(2)
        #expect(progress() == [.number(0), .number(0)])
    }

    @Test func reopenedCopiesEachRunTheirOwnInnerResetLoop() throws {
        let body = UUID()
        var graph = Graph()
        let enabled = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .bool(false), "value1": .bool(true)],
                                          valueType: .bool, inputCount: 2))
        let input = graph.add(PatchNode(kind: PatchKind.componentInput, inputs: ["loops": .text(PatchKind.repeatComponent)],
                                        valueType: .bool))
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("r")]))
        let resets = graph.add(PatchNode(kind: "loopBuilder", valueType: .pulse, inputCount: 2))
        let edge = graph.add(PatchNode(kind: "edgeSwipe"))
        for id in [input, resets, edge] { graph.update(id) { $0.origamiBodies = [body] } }
        graph.connect(from: .init(node: enabled, port: "loop"), to: .init(node: input, port: "value"))
        graph.connect(from: .init(node: input, port: "value"), to: .init(node: edge, port: "enabled"))
        graph.connect(from: .init(node: key, port: "pressed"), to: .init(node: resets, port: "value1"))
        graph.connect(from: .init(node: resets, port: "loop"), to: .init(node: edge, port: "reset"))
        let document = Document(screen: Layer(kind: .screen, properties: [.size: .size(size)]), graph: graph)
        let runtime = start(try Document.decode(from: document.encoded()))
        func values(_ port: String) -> [Value] { runtime.outputValues(.init(node: edge, port: port)) }
        runtime.send(.touchBegan(id: 1, .init(x: 6, y: 335)))
        runtime.tick(dt: frame)
        runtime.send(.touchChanged(id: 1, .init(x: 10, y: 335)))
        runtime.tick(dt: frame)
        #expect(values("dragging") == [false, false, true, true].map(Value.bool))
        runtime.send(.touchChanged(id: 1, .init(x: 250, y: 335)))
        runtime.tick(dt: frame)
        runtime.send(.touchEnded(id: 1, .init(x: 250, y: 335)))
        runtime.tick(dt: frame)
        #expect(values("completed") == [false, false, true, true].map(Value.pulse))
        press(runtime, "r")
        rest(runtime)
        #expect(values("progress") == [0, 0, 1, 0].map(Value.number))
    }

    @Test func restartStartsItOverMidDragAndAfterCompleting() {
        let made = make()
        let runtime = made.runtime
        runtime.send(.touchBegan(id: 1, Point2(x: 6, y: 335)))
        runtime.tick(dt: frame)
        for x in [10.0, 60, 120] {
            runtime.send(.touchChanged(id: 1, Point2(x: x, y: 335)))
            runtime.tick(dt: frame)
        }
        #expect(sample(runtime, made.swipe).dragging)
        runtime.restart()
        runtime.tick(dt: frame)
        #expect(sample(runtime, made.swipe) == Sample(progress: 0, offset: 0, dragging: false, completed: false, cancelled: false))

        _ = swipe(made, pastHalfWayXs, after: 0, id: 2)
        rest(runtime)
        #expect(sample(runtime, made.swipe).progress == 1)
        runtime.restart()
        runtime.tick(dt: frame)
        #expect(sample(runtime, made.swipe).progress == 0)
        // No Reset needed after a restart.
        let samples = swipe(made, pastHalfWayXs, after: 0, id: 3)
        #expect(abs(samples[2].progress - 8.0 / 375) < 1e-12 && samples[13].completed)
    }

    @Test func aSavedAndReopenedDocumentSwipesTheSame() throws {
        let made = make()
        let reopened = try JSONDecoder().decode(Document.self, from: JSONEncoder().encode(made.document))
        #expect(reopened == made.document)
        let runtime = start(reopened)
        let samples = swipe(made, pastHalfWayXs, after: 2, runtime: runtime)
        for (index, sample) in samples.enumerated() {
            #expect(abs(sample.progress - (1 - pastHalfWay[index])) < 1e-9, "Progress, frame \(index)")
        }
        #expect(samples[13].completed)
        rest(runtime)
        #expect(sample(runtime, made.swipe).progress == 1)
    }
}
