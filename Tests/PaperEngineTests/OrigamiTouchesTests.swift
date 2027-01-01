import Testing
import PaperModel
@testable import PaperEngine

/// Origami's Touches (`TouchesPatch.cpp`): every touch on the screen as one JSON array of
/// `{id, point, force, button}`, in touch-down order, measured from the screen center.
@Suite struct OrigamiTouchesTests {
    let frame = 1.0 / 60.0
    static let size = Size2(width: 400, height: 800)
    let center = Point2(x: 200, y: 400)

    private func runtime(_ children: [Layer] = [], patches: [PatchNode] = []) -> (Runtime, PatchNode) {
        let touches = PatchNode(kind: "origamiTouches")
        var document = Document(screen: Layer(name: "Screen", kind: .screen, properties: [.size: .size(Self.size)], children: children))
        document.graph.add(touches)
        for patch in patches { document.graph.add(patch) }
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        return (runtime, touches)
    }

    private func touches(_ runtime: Runtime, _ node: PatchNode) -> Value? {
        runtime.outputValue(.init(node: node.id, port: "touches"))
    }

    private func entry(_ id: Int, _ point: Point2, _ button: String = "Left", force: Double? = nil) -> Value {
        var fields: [String: Value] = [
            "id": .number(Double(id)),
            "point": .object(["x": .number(point.x - center.x), "y": .number(point.y - center.y)]),
            "button": .text(button),
        ]
        if let force { fields["force"] = .number(force) }
        return .object(fields)
    }

    @Test func twoFingersMoveAndLiftInTheOrderTheyCameDown() {
        let (runtime, node) = runtime()
        #expect(touches(runtime, node) == .array([]))

        let first = Point2(x: 50, y: 100), second = Point2(x: 300, y: 700)
        runtime.send(.touchBegan(id: 7, first))
        runtime.send(.touchBegan(id: 3, second))
        runtime.tick(dt: frame)
        // The later finger is second, whatever its id.
        #expect(touches(runtime, node) == .array([entry(7, first), entry(3, second)]))
        // Negative above and left of the center; no force, as nothing measured it.
        #expect(touches(runtime, node) == .array([
            .object(["id": .number(7), "point": .object(["x": .number(-150), "y": .number(-300)]), "button": .text("Left")]),
            .object(["id": .number(3), "point": .object(["x": .number(100), "y": .number(300)]), "button": .text("Left")]),
        ]))

        let moved = Point2(x: 320, y: 650)
        runtime.send(.touchChanged(id: 3, moved))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(7, first), entry(3, moved)]))

        // The first lifts: the second keeps its id and becomes the first entry.
        runtime.send(.touchEnded(id: 7, first))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(3, moved)]))

        // A finger down again takes the end of the list.
        runtime.send(.touchBegan(id: 7, first))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(3, moved), entry(7, first)]))

        // A cancelled touch lifts as an ended one does; the list empties, not holding the last point.
        runtime.send(.touchCancelled(id: 3))
        runtime.send(.touchEnded(id: 7, first))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([]))
    }

    @Test func aTouchThatLiftsBeforeAFrameIsShownForOneFrame() {
        let (runtime, node) = runtime()
        let point = Point2(x: 10, y: 20)
        runtime.send(.touchDown(point))
        runtime.send(.touchUp(point))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(0, point)]))
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([]))
        runtime.tick(dt: frame)
        #expect(!runtime.needsAnotherFrame)

        // Cancelled before a frame, the same.
        runtime.send(.touchBegan(id: 4, point))
        runtime.send(.touchCancelled(id: 4))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(4, point)]))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([]))
    }

    /// No view takes a touch from it: a scroll view that takes the finger from the row's
    /// Interaction leaves it in the list, and the Interaction works as it did.
    @Test func aScrollViewThatTakesTheFingerLeavesItInTheList() {
        var list = Layer.new(.scrollView, name: "List")
        list.set(.size, .size(Size2(width: 300, height: 400)))
        list.children = (0..<10).map { index in
            Layer(name: "Row \(index)", kind: .view, properties: [.size: .size(Size2(width: 300, height: 100))])
        }
        let press = PatchNode(kind: PatchKind.interaction, position: .zero, layerID: list.children[2].id)
        let (runtime, node) = runtime([list], patches: [press])
        let start = Point2(x: 150, y: 250)
        runtime.send(.touchDown(start))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(.init(node: press.id, port: "down")) == .bool(true))
        #expect(touches(runtime, node) == .array([entry(0, start)]))
        var point = start
        for step in 1...8 {
            point = Point2(x: 150, y: 250 - Double(step) * 15)
            runtime.send(.touchMoved(point))
            runtime.tick(dt: frame)
        }
        #expect(runtime.outputValue(.init(node: press.id, port: "down")) == .bool(false))
        #expect(touches(runtime, node) == .array([entry(0, point)]))
        runtime.send(.touchUp(point))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([]))
    }

    /// The Viewer's left button is finger 0 and is listed once; the right and middle buttons,
    /// which touch nothing, are listed as Origami's Mac viewer lists held buttons.
    @Test func desktopButtonsAreListedOnceEach() {
        let (runtime, node) = runtime()
        let point = Point2(x: 240, y: 380)
        runtime.send(.touchBegan(id: 0, point))
        runtime.send(.mouseButtons(.left, point))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(0, point)]))
        runtime.send(.mouseButtons([.left, .right], point))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(0, point), entry(1, point, "Right")]))
        runtime.send(.touchEnded(id: 0, point))
        runtime.send(.mouseButtons(.right, point))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(1, point, "Right")]))
        runtime.send(.mouseButtons([], point))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([]))

        // A host that presses the left button without a finger still shows the press.
        runtime.send(.mouseButtons([.left, .middle], point))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(1, point), entry(1, point, "Middle")]))
    }

    /// Each finger carries the force its host measured, changes with it, and loses it when
    /// it lifts or is cancelled; a finger nothing measured has no force key.
    @Test func eachFingerCarriesItsOwnMeasuredForce() {
        let (runtime, node) = runtime()
        let first = Point2(x: 50, y: 100), second = Point2(x: 300, y: 700)
        runtime.send(.touchBegan(id: 7, first))
        runtime.send(.touchForce(id: 7, 0.5))
        runtime.send(.touchBegan(id: 3, second))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(7, first, force: 0.5), entry(3, second)]))

        // Pressed harder, without moving, and the other measured for the first time.
        runtime.send(.touchForce(id: 7, 6.667))
        runtime.send(.touchForce(id: 3, 2))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(7, first, force: 6.667), entry(3, second, force: 2)]))

        // A move keeps the force; a force for a finger that is not down adds nothing.
        let moved = Point2(x: 60, y: 110)
        runtime.send(.touchChanged(id: 7, moved))
        runtime.send(.touchForce(id: 9, 4))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(7, moved, force: 6.667), entry(3, second, force: 2)]))

        // Cancelled, the finger goes with its force; the same id down again starts unmeasured.
        runtime.send(.touchCancelled(id: 7))
        runtime.tick(dt: frame)
        runtime.send(.touchForce(id: 7, 3))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(3, second, force: 2)]))
        runtime.send(.touchBegan(id: 7, first))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(3, second, force: 2), entry(7, first)]))

        // A force that is not a number is kept finite, and none is below zero.
        runtime.send(.touchForce(id: 7, .nan))
        runtime.send(.touchForce(id: 3, -1))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(3, second, force: 0), entry(7, first, force: 0)]))
        runtime.send(.touchForce(id: 7, .infinity))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(3, second, force: 0), entry(7, first, force: .greatestFiniteMagnitude)]))

        runtime.send(.touchEnded(id: 3, second))
        runtime.send(.touchEnded(id: 7, first))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([]))
    }

    /// A touch that lifts in the frame it came down is shown for that frame with its force.
    @Test func aTouchThatLiftsBeforeAFrameKeepsItsForceForThatFrame() {
        let (runtime, node) = runtime()
        let point = Point2(x: 10, y: 20)
        runtime.send(.touchBegan(id: 2, point))
        runtime.send(.touchForce(id: 2, 1.5))
        runtime.send(.touchEnded(id: 2, point))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(2, point, force: 1.5)]))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([]))
    }

    /// Held buttons share the mouse's one pressure, as in Origami's Mac viewer; a press
    /// from nothing held starts unmeasured, and letting go of every button forgets it.
    @Test func heldButtonsShareTheMousePressure() {
        let (runtime, node) = runtime()
        let point = Point2(x: 240, y: 380)
        // With nothing held the pressure is not kept.
        runtime.send(.mouseForce(2))
        runtime.send(.mouseButtons(.right, point))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(1, point, "Right")]))

        runtime.send(.mouseForce(1))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(1, point, "Right", force: 1)]))

        // The left button with its finger: the finger has its own force, the buttons theirs.
        runtime.send(.touchBegan(id: 0, point))
        runtime.send(.touchForce(id: 0, 3))
        runtime.send(.mouseButtons([.left, .right, .middle], point))
        runtime.send(.mouseForce(3))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([
            entry(0, point, force: 3), entry(1, point, "Right", force: 3), entry(1, point, "Middle", force: 3),
        ]))

        // A button lifting keeps the press, not its pressure: the Viewer sends 0 then.
        runtime.send(.touchEnded(id: 0, point))
        runtime.send(.mouseButtons(.middle, point))
        runtime.send(.mouseForce(0))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(1, point, "Middle", force: 0)]))

        // All up, then a new press: it has no pressure until one comes.
        runtime.send(.mouseButtons([], point))
        runtime.tick(dt: frame)
        runtime.send(.mouseButtons(.left, point))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(1, point)]))
        runtime.send(.mouseForce(1))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(1, point, force: 1)]))

        // A restart forgets it.
        runtime.restart()
        runtime.send(.mouseButtons(.right, point))
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([entry(1, point, "Right")]))
    }

    @Test func restartAndNonFinitePoints() {
        let (runtime, node) = runtime()
        runtime.send(.touchBegan(id: 2, Point2(x: .nan, y: .infinity)))
        runtime.tick(dt: frame)
        guard case let .array(items)? = touches(runtime, node), case let .object(touch)? = items.first,
              case let .object(point)? = touch["point"] else {
            Issue.record("No touch was listed.")
            return
        }
        #expect(point.values.allSatisfy { $0.numberValue.isFinite })
        runtime.restart()
        runtime.tick(dt: frame)
        #expect(touches(runtime, node) == .array([]))
    }
}
