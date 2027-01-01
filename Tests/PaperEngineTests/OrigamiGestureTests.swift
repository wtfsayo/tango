import Testing
import PaperModel
@testable import PaperEngine

/// Origami's Gesture (`GesturePatch.cpp`) as `origamiGesture` runs it, driven by the touches
/// a host sends: one finger followed by identity, a Tap for a lift within 4 pt however long
/// the hold, Translation and Velocity only past that, Velocity in the touched layer's space
/// with y negated, and Enable letting go without a Tap.
@Suite struct OrigamiGestureTests {
    /// A frame whose length is exact in binary, so each velocity is exact too.
    let frame = 1.0 / 64
    static let size = Size2(width: 400, height: 800)

    private func makeCard(_ name: String = "Card", scale: Double? = nil) -> Layer {
        var layer = Layer(name: name, kind: .view, properties: [.size: .size(Size2(width: 100, height: 100))])
        if let scale { layer.set(.scale, .number(scale)) }
        return layer
    }

    private func makeDocument(_ children: [Layer]) -> Document {
        Document(screen: Layer(name: "Screen", kind: .screen, properties: [.size: .size(Self.size)], children: children))
    }

    /// Down, Tap, Position, Velocity and Translation of one row.
    private func read(_ runtime: Runtime, _ gesture: NodeID, row: Int = 0) -> [Value] {
        ["down", "tap", "position", "velocity", "translation"].map { port in
            let rows = runtime.outputValues(PortRef(node: gesture, port: port))
            return rows.indices.contains(row) ? rows[row] : .text("no row \(row)")
        }
    }

    private func state(_ down: Bool, tap: Bool = false, _ position: Point2 = .zero,
                       velocity: Point2 = .zero, translation: Point2 = .zero) -> [Value] {
        [.bool(down), .pulse(tap), .point(position), .point(velocity), .point(translation)]
    }

    private let idle: [Value] = [.bool(false), .pulse(false), .point(.zero), .point(.zero), .point(.zero)]

    @Test func virtualTouchArrivesOneFrameLaterWithItsOwnGlobalCoordinates() {
        let card = makeCard()
        var document = makeDocument([card])
        let gesture = document.graph.add(PatchNode(kind: "origamiGesture", layerID: card.id))
        let anywhere = document.graph.add(PatchNode(kind: "origamiGesture"))
        let point = Point2(x: 30, y: 40)
        let source = document.graph.add(PatchNode(kind: "origamiVirtualTouch", inputs: ["down": .bool(true), "position": .point(point)]))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == idle)
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, Point2(x: -20, y: -10)))
        #expect(read(runtime, anywhere) == state(true, point))
        document.graph.update(source) { $0.inputs["down"] = .bool(false) }
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(read(runtime, anywhere) == state(true, point))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(false, tap: true))
        #expect(read(runtime, anywhere) == state(false, tap: true))
    }

    @Test func secondaryMouseButtonsFollowTheInitialHitWithoutPressingANativeButton() {
        for button: MouseButtons in [.right, .middle] {
            let card = makeCard()
            var document = makeDocument([card])
            let gesture = document.graph.add(PatchNode(kind: "origamiGesture", layerID: card.id))
            let interaction = document.graph.add(PatchNode.interaction(on: card.id))
            let runtime = Runtime(document: document)
            runtime.tick(dt: frame)
            runtime.send(.mouseButtons(button, Point2(x: 30, y: 40)))
            runtime.tick(dt: frame)
            #expect(read(runtime, gesture) == state(true, Point2(x: -20, y: -10)))
            #expect(runtime.outputValue(.init(node: interaction, port: "down")) == .bool(false))
            runtime.send(.mouseButtons(button, Point2(x: 130, y: 40)))
            runtime.tick(dt: frame)
            #expect(read(runtime, gesture) == state(true, Point2(x: 80, y: -10),
                                                   velocity: Point2(x: 6400, y: 0), translation: Point2(x: 100, y: 0)))
            runtime.send(.mouseButtons([], .zero))
            runtime.tick(dt: frame)
            #expect(read(runtime, gesture) == idle)
        }
    }

    @Test func aDragStartsPastFourPointsAndFollowsTheFingerOffTheView() {
        let card = makeCard()
        var document = makeDocument([card])
        let gesture = document.graph.add(PatchNode(kind: "origamiGesture", layerID: card.id))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == idle)

        runtime.send(.touchDown(Point2(x: 30, y: 40)))
        runtime.tick(dt: frame)
        // From the card's centre, (50, 50).
        #expect(read(runtime, gesture) == state(true, Point2(x: -20, y: -10)))

        // Within 4 pt of where it came down, nothing has been dragged.
        runtime.send(.touchMoved(Point2(x: 33, y: 40)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, Point2(x: -17, y: -10)))

        // Past them, Translation is the whole distance at once; Velocity is this frame's move.
        runtime.send(.touchMoved(Point2(x: 35, y: 40)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, Point2(x: -15, y: -10),
                                                 velocity: Point2(x: 128, y: 0), translation: Point2(x: 5, y: 0)))

        // Off the card it keeps following, and Velocity's y has the opposite sign of Translation's.
        runtime.send(.touchMoved(Point2(x: 235, y: 50)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, Point2(x: 185, y: 0),
                                                 velocity: Point2(x: 12800, y: -640), translation: Point2(x: 205, y: 10)))

        // It runs every frame while down, so a finger held still reads no speed.
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, Point2(x: 185, y: 0), translation: Point2(x: 205, y: 10)))

        // Lifted after a drag: no Tap, and every output is zero on that frame.
        runtime.send(.touchUp(Point2(x: 235, y: 50)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == idle)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        #expect(!runtime.needsAnotherFrame)
    }

    /// The 4 pt are measured between frames, with no time limit: a long press taps, and a
    /// move out and back within one frame is never seen.
    @Test func aTapIsALiftWithinFourPointsAsSampledEachFrame() {
        let card = makeCard()
        var document = makeDocument([card])
        let gesture = document.graph.add(PatchNode(kind: "origamiGesture", layerID: card.id))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.send(.touchDown(Point2(x: 50, y: 50)))
        for _ in 0..<128 { runtime.tick(dt: frame) }
        #expect(read(runtime, gesture) == state(true, .zero))

        runtime.send(.touchMoved(Point2(x: 57, y: 50)))
        runtime.send(.touchMoved(Point2(x: 51, y: 50)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, Point2(x: 1, y: 0)))

        runtime.send(.touchUp(Point2(x: 51, y: 50)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(false, tap: true))
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == idle)
    }

    /// Other fingers are ignored while one is followed; when it lifts, one already on the
    /// card takes over in that frame, measured from where it is then.
    @Test func aFingerAlreadyOnTheViewTakesOverWhenTheFollowedOneLifts() {
        let card = makeCard()
        var document = makeDocument([card])
        let gesture = document.graph.add(PatchNode(kind: "origamiGesture", layerID: card.id))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.send(.touchBegan(id: 1, Point2(x: 20, y: 20)))
        runtime.send(.touchBegan(id: 2, Point2(x: 80, y: 80)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, Point2(x: -30, y: -30)))

        runtime.send(.touchChanged(id: 2, Point2(x: 90, y: 80)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, Point2(x: -30, y: -30)))

        runtime.send(.touchEnded(id: 1, Point2(x: 20, y: 20)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, tap: true, Point2(x: 40, y: 30)))

        runtime.send(.touchChanged(id: 2, Point2(x: 100, y: 80)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, Point2(x: 50, y: 30),
                                                 velocity: Point2(x: 640, y: 0), translation: Point2(x: 10, y: 0)))

        runtime.send(.touchEnded(id: 2, Point2(x: 100, y: 80)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == idle)
    }

    /// With no layer it takes a touch anywhere and measures from the prototype's centre; a
    /// layer that is not there catches nothing.
    @Test func noLayerFollowsATouchAnywhereAndAMissingLayerNone() {
        let card = makeCard()
        var document = makeDocument([card])
        let anywhere = document.graph.add(PatchNode(kind: "origamiGesture"))
        let missing = document.graph.add(PatchNode(kind: "origamiGesture", inputs: [OrigamiLayerTarget.port: .text("missing")]))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)

        runtime.send(.touchDown(Point2(x: 10, y: 700)))
        runtime.tick(dt: frame)
        #expect(read(runtime, anywhere) == state(true, Point2(x: -190, y: 300)))
        #expect(read(runtime, missing) == idle)

        runtime.send(.touchMoved(Point2(x: 10, y: 690)))
        runtime.tick(dt: frame)
        #expect(read(runtime, anywhere) == state(true, Point2(x: -190, y: 290),
                                                  velocity: Point2(x: 0, y: 640), translation: Point2(x: 0, y: -10)))
        #expect(read(runtime, missing) == idle)

        runtime.send(.touchUp(Point2(x: 10, y: 690)))
        runtime.tick(dt: frame)
        #expect(read(runtime, anywhere) == idle)
    }

    /// Velocity is the move in the layer the touch came down on, so a card at twice its
    /// size halves it; Translation stays in screen points.
    @Test func velocityIsMeasuredInTheTouchedLayer() {
        let card = makeCard(scale: 2)
        var document = makeDocument([card])
        let gesture = document.graph.add(PatchNode(kind: "origamiGesture", layerID: card.id))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.send(.touchDown(Point2(x: 60, y: 50)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, Point2(x: 5, y: 0)))
        runtime.send(.touchMoved(Point2(x: 68, y: 50)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, Point2(x: 9, y: 0),
                                                 velocity: Point2(x: 256, y: 0), translation: Point2(x: 8, y: 0)))
    }

    /// Enable off lets go without a Tap and zeroes every output. On again while the finger is
    /// still down, it takes that finger again from where it is.
    @Test func turningEnableOffLetsGoWithoutATap() {
        let card = makeCard()
        var document = makeDocument([card])
        let gesture = document.graph.add(PatchNode(kind: "origamiGesture", layerID: card.id))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.send(.touchDown(Point2(x: 30, y: 40)))
        runtime.tick(dt: frame)
        runtime.send(.touchMoved(Point2(x: 40, y: 40)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, Point2(x: -10, y: -10),
                                                 velocity: Point2(x: 640, y: 0), translation: Point2(x: 10, y: 0)))

        document.graph.update(gesture) { $0.inputs["enabled"] = .bool(false) }
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == idle)
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == idle)

        document.graph.update(gesture) { $0.inputs["enabled"] = .bool(true) }
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, Point2(x: -10, y: -10)))
        runtime.send(.touchUp(Point2(x: 40, y: 40)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(false, tap: true))
    }

    /// A finger that lifts and comes down again within one frame is a new touch, though the
    /// host gives it the same id: the old one ends there, without a Tap after a drag.
    @Test func aFingerDownAgainWithinAFrameIsANewTouch() {
        let card = makeCard()
        var document = makeDocument([card])
        let gesture = document.graph.add(PatchNode(kind: "origamiGesture", layerID: card.id))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.send(.touchDown(Point2(x: 30, y: 40)))
        runtime.tick(dt: frame)
        runtime.send(.touchMoved(Point2(x: 40, y: 40)))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(Point2(x: 40, y: 40)))
        runtime.send(.touchDown(Point2(x: 40, y: 40)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, Point2(x: -10, y: -10)))
        runtime.send(.touchUp(Point2(x: 40, y: 40)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(false, tap: true))
    }

    /// One row per copy of a repeated view, each following the touches on its own copy.
    @Test func eachCopyOfARepeatedViewHasItsOwnRow() throws {
        let card = makeCard()
        var document = makeDocument([card])
        let view = try #require(document.graph.viewNode(layer: card.id))
        let places = document.graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .point(.zero), "value1": .point(Point2(x: 200, y: 0)),
        ], valueType: .point, inputCount: 2))
        document.graph.connect(from: .init(node: places, port: "loop"), to: .init(node: view.id, port: "position"))
        let gesture = document.graph.add(PatchNode(kind: "origamiGesture", layerID: card.id))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        #expect(runtime.outputValues(PortRef(node: gesture, port: "down")).count == 2)

        runtime.send(.touchDown(Point2(x: 230, y: 40)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture, row: 0) == idle)
        #expect(read(runtime, gesture, row: 1) == state(true, Point2(x: -20, y: -10)))
    }

    /// As in Origami, the touch lands on the topmost view something observes: a Gesture's
    /// view in front keeps the press from an imported Interaction on the view behind it,
    /// until it is turned off and no longer observes its view.
    @Test func aGesturesViewInFrontTakesThePressFromTheViewBehind() {
        let card = makeCard(), cover = makeCard("Cover")
        var document = makeDocument([card, cover])
        var press = PatchNode(kind: PatchKind.interaction, layerID: card.id)
        press.origamiInteraction = true
        press.observesDescendantTouches = true
        let interaction = document.graph.add(press)
        let gesture = document.graph.add(PatchNode(kind: "origamiGesture", layerID: cover.id))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.send(.touchDown(Point2(x: 50, y: 50)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == state(true, .zero))
        #expect(runtime.outputValue(PortRef(node: interaction, port: "down")) == .bool(false))
        runtime.send(.touchUp(Point2(x: 50, y: 50)))
        runtime.tick(dt: frame)

        document.graph.update(gesture) { $0.inputs["enabled"] = .bool(false) }
        runtime.update(document: document)
        runtime.tick(dt: frame)
        runtime.send(.touchDown(Point2(x: 50, y: 50)))
        runtime.tick(dt: frame)
        #expect(read(runtime, gesture) == idle)
        #expect(runtime.outputValue(PortRef(node: interaction, port: "down")) == .bool(true))
    }

    /// No scroll view takes the Gesture's finger, and one behind its view, not around it,
    /// does not scroll under a drag that starts on that view.
    @Test func aListBehindTheGesturesViewDoesNotScrollUnderItsDrag() throws {
        var list = Layer.new(.scrollView, name: "List")
        list.set(.size, .size(Size2(width: 300, height: 400)))
        list.children = (0..<10).map { index in
            Layer(name: "Row \(index)", kind: .view, properties: [.size: .size(Size2(width: 300, height: 100))])
        }
        let cover = Layer(name: "Cover", kind: .view, properties: [
            .size: .size(Size2(width: 300, height: 100)), .position: .point(Point2(x: 0, y: 200)),
        ])
        var document = makeDocument([list, cover])
        let scroll = try #require(document.graph.viewNode(layer: list.id))
        let gesture = document.graph.add(PatchNode(kind: "origamiGesture", layerID: cover.id))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        func offset() -> Double? { runtime.outputValue(PortRef(node: scroll.id, port: "offset"))?.numberValue }
        func drag(from start: Point2) {
            runtime.send(.touchDown(start))
            runtime.tick(dt: frame)
            for step in 1...4 {
                runtime.send(.touchMoved(Point2(x: start.x, y: start.y - Double(step) * 20)))
                runtime.tick(dt: frame)
            }
        }

        drag(from: Point2(x: 150, y: 250))
        #expect(offset() == 0)
        #expect(read(runtime, gesture) == state(true, Point2(x: 0, y: -80),
                                                 velocity: Point2(x: 0, y: 1280), translation: Point2(x: 0, y: -80)))
        runtime.send(.touchUp(Point2(x: 150, y: 170)))
        runtime.tick(dt: frame)

        drag(from: Point2(x: 150, y: 350))
        #expect(read(runtime, gesture) == idle)
        #expect((offset() ?? 0) < 0)
    }

    /// The row's logic by itself: a takeover on the frame the followed touch goes, and
    /// Position measured in the target when the touch came down inside it.
    @Test func aRowMeasuresInTheTargetItsTouchLandedInside() {
        let outer = ResolvedLayer.Hit(layer: LayerID(), instance: 0)
        let inner = ResolvedLayer.Hit(layer: LayerID(), instance: 0)
        var gesture = OrigamiGesture()
        let touch = OrigamiGesture.Touch(id: 1, location: Point2(x: 10, y: 10), layerLocation: Point2(x: 1, y: 2),
                                         layer: inner, ancestors: [.init(hit: outer, location: Point2(x: 3, y: 4))])
        var output = gesture.step([touch], target: .layer(outer), dt: frame)
        #expect(output.down && output.position == Point2(x: 3, y: 4))
        #expect(gesture.observed == outer)
        // The inner view alone is not the outer one's target.
        var other = OrigamiGesture()
        let missed = other.step([touch], target: .layer(ResolvedLayer.Hit(layer: LayerID(), instance: 0)), dt: frame)
        #expect(!missed.down)
        output = gesture.step([], target: .layer(outer), dt: frame)
        #expect(output == OrigamiGesture.Output(down: false, tap: true))
        output = gesture.step([], target: .layer(outer), dt: frame)
        #expect(output == OrigamiGesture.Output())
        _ = gesture.disable()
        #expect(gesture.observed == nil)
    }
}
