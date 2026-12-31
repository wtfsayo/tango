import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// A list in a card that a Pan drags: the list scrolls, and at its end hands the touch out to
/// the card's Pan, which drives Momentum. A card still moving is caught where the finger lands.
@Suite struct GestureHandoffTests {
    typealias Bench = GestureArenaTests.Bench
    typealias Trace = GestureCoordinationTests.Trace
    let frame = 1.0 / 60
    let card = ResolvedLayer.Hit(layer: LayerID(), instance: 0)
    let list = ResolvedLayer.Hit(layer: LayerID(), instance: 0)
    let listID = UUID()
    let cardID = UUID()

    func point(_ x: Double, _ y: Double) -> Point2 { Point2(x: x, y: y) }

    /// The list (owner 9) and the card's Pan (owner 1), innermost first.
    func sheet(direction: GestureArena.PanDirection = .vertical, handoff: Bool = true, inCard: Bool = true,
               moving: Bool = false) -> [GestureArena.Candidate] {
        var scrolling = GestureArena.Coordination()
        scrolling.handoff = handoff
        var panning = scrolling
        panning.moving = moving
        return [
            .init(owner: 9, hit: list, kind: .scroll(horizontal: false, moving: false), identity: listID,
                  coordination: scrolling, enclosing: inCard ? [card.layer] : []),
            .init(owner: 1, hit: card, kind: .pan(direction: direction, minFingers: 1, maxFingers: 0), identity: cardID,
                  coordination: panning),
        ]
    }

    /// The list at its top: it cannot go where a finger moving down would take it.
    static func atTop(_ key: GestureArena.Key, _ along: Double) -> Bool { !(key.owner == 9 && along > 0) }

    func pan(_ bench: Bench) -> GestureArena.Reading? { bench.arena.reading(owner: 1, hit: card) }
    func scroll(_ bench: Bench) -> GestureArena.Reading? { bench.arena.reading(owner: 9, hit: list) }

    // MARK: The arena

    @Test func aListAtItsEndFromTheStartLeavesTheDragToTheCard() throws {
        var bench = Bench()
        bench.down(0, 150, 100, sheet())
        bench.move([0: point(150, 160)], canScroll: Self.atTop)
        let pan = try #require(pan(bench))
        #expect(pan.isActive)
        #expect(scroll(bench)?.isActive != true)
        // Measured from where it left the slop, as any Pan is.
        #expect(abs(pan.translation.y - 50) < 0.001)

        // Up the list can go: it is the list's.
        bench = Bench()
        bench.down(0, 150, 200, sheet())
        bench.move([0: point(150, 140)], canScroll: Self.atTop)
        #expect(scroll(bench)?.isActive == true)
        #expect(self.pan(bench)?.isActive != true)
    }

    @Test func withoutHandoffOrAnAncestorOrTheRightDirectionTheListKeepsItsEnd() {
        for candidates in [sheet(handoff: false), sheet(inCard: false), sheet(direction: .horizontal)] {
            var bench = Bench()
            bench.down(0, 150, 100, candidates)
            bench.move([0: point(150, 160)], canScroll: Self.atTop)
            #expect(scroll(bench)?.isActive == true)
            #expect(pan(bench)?.isActive != true)
        }
    }

    @Test func aListReachingItsEndHandsTheRestOfTheDragToTheCard() throws {
        var bench = Bench()
        let trace = Trace()
        bench.arena.trace = { trace.append($0) }
        bench.down(0, 150, 100, sheet())
        bench.move([0: point(150, 160)])
        #expect(scroll(bench)?.isActive == true)
        #expect(pan(bench)?.isActive != true)

        // It reaches its top: all of the next frame's move is the card's.
        bench.move([0: point(150, 172)], frames: 1, canScroll: Self.atTop)
        let list = try #require(scroll(bench))
        let card = try #require(pan(bench))
        #expect(!list.isActive && list.ended && list.handedOff)
        #expect(card.isActive && card.began)
        #expect(abs(card.translation.y - 12) < 0.001)
        #expect(trace.events.contains { $0.action == .handoff && $0.owner == listID && $0.destination == cardID && $0.touchID == 0 })

        // One owner a frame, the card from here on, and nothing hands it back inward.
        for step in 1...6 {
            let y = 172 + Double(step) * 20 * (step > 3 ? -1 : 1)
            bench.move([0: point(150, y)], frames: 1, canScroll: { _, _ in true })
            #expect(pan(bench)?.isActive == true)
            #expect(scroll(bench)?.isActive != true)
        }
        bench.move([0: point(150, 232)], frames: 3, canScroll: Self.atTop)
        #expect(abs((pan(bench)?.translation.y ?? 0) - 72) < 0.001)
        bench.up(0)
        let thrown = try #require(pan(bench))
        #expect(thrown.ended)
        // Let go at the speed it was moving.
        #expect(thrown.velocity.y > 500)
    }

    @Test func atItsEndTheListKeepsWhatNoPanAroundItWillTake() {
        // Sideways only, and a Pan on the list's own view: neither is around the list along its way.
        let own = GestureArena.Candidate(owner: 1, hit: list, kind: .pan(direction: .vertical, minFingers: 1, maxFingers: 0))
        for candidates in [sheet(direction: .horizontal), [sheet()[0], own]] {
            var bench = Bench()
            bench.down(0, 150, 100, candidates)
            bench.move([0: point(150, 160)])
            bench.move([0: point(150, 200)], frames: 2, canScroll: Self.atTop)
            #expect(scroll(bench)?.isActive == true)
            #expect(bench.arena.reading(owner: 1, hit: candidates[1].hit)?.isActive != true)
        }
    }

    @Test func aCancelledHandoffThrowsNothingAndTheNextTouchRegrabs() throws {
        var bench = Bench()
        let trace = Trace()
        bench.arena.trace = { trace.append($0) }
        bench.down(0, 150, 100, sheet())
        bench.move([0: point(150, 160)], canScroll: Self.atTop)
        #expect(pan(bench)?.isActive == true)
        bench.tick { arena, _ in arena.cancel(id: 0) }
        let cancelled = try #require(pan(bench))
        #expect(cancelled.ended && cancelled.velocity == .zero)
        #expect(trace.events.contains { $0.action == .cancelled && $0.owner == cardID })

        bench.tick()
        bench.down(0, 150, 100, sheet())
        bench.move([0: point(150, 160)], canScroll: Self.atTop)
        #expect(pan(bench)?.isActive == true)
        #expect(trace.events.filter { $0.action == .began && $0.owner == cardID }.count == 2)
    }

    @Test func aMovingPanIsCaughtWhereTheFingerLands() throws {
        var catching = GestureArena.Coordination()
        catching.moving = true
        let tap = GestureArena.Candidate(owner: 2, hit: card, kind: .tap(taps: 1, fingers: 1))
        let held = GestureArena.Candidate(owner: 1, hit: card, kind: .pan(direction: .vertical, minFingers: 1, maxFingers: 0),
                                          coordination: catching)
        var bench = Bench()
        bench.down(0, 150, 100, [tap, held])
        let caught = try #require(pan(bench))
        #expect(caught.isActive && caught.began && caught.translation == .zero && caught.velocity == .zero)
        bench.wait(0.2)
        #expect(pan(bench)?.translation == .zero)
        bench.up(0)
        #expect(pan(bench)?.ended == true && pan(bench)?.velocity == .zero)
        #expect(bench.arena.reading(owner: 2, hit: card)?.recognized != true)

        // Held, then reversed: it follows from where it was caught, with no slop taken off.
        bench = Bench()
        bench.down(0, 150, 100, [held])
        bench.move([0: point(150, 130)], frames: 3)
        bench.move([0: point(150, 80)], frames: 5)
        #expect(pan(bench)?.isActive == true)
        #expect(abs((pan(bench)?.translation.y ?? 0) + 20) < 0.001)
        #expect((pan(bench)?.velocity.y ?? 0) < 0)

        // Not moving, it waits for the slop as ever.
        var resting = held
        resting.coordination.moving = false
        bench = Bench()
        bench.down(0, 150, 100, [resting])
        #expect(pan(bench)?.isActive != true)
    }

    @Test func aCaughtPanDraggedTheWayItDoesNotGoLetsGo() throws {
        var catching = GestureArena.Coordination()
        catching.moving = true
        let across = GestureArena.Candidate(owner: 3, hit: list, kind: .pan(direction: .horizontal, minFingers: 1, maxFingers: 0))
        let held = GestureArena.Candidate(owner: 1, hit: card, kind: .pan(direction: .vertical, minFingers: 1, maxFingers: 0),
                                          coordination: catching)
        var bench = Bench()
        bench.down(0, 150, 100, [across, held])
        #expect(pan(bench)?.isActive == true)
        #expect(bench.arena.reading(owner: 3, hit: list)?.isActive != true)
        bench.move([0: point(190, 100)])
        let released = try #require(pan(bench))
        #expect(!released.isActive && released.velocity == .zero)
        let sideways = try #require(bench.arena.reading(owner: 3, hit: list))
        #expect(sideways.isActive)
        #expect(abs(sideways.translation.x - 30) < 0.001)

        // Too few fingers for it: not caught.
        var two = held
        two.kind = .pan(direction: .vertical, minFingers: 2, maxFingers: 0)
        bench = Bench()
        bench.down(0, 150, 100, [two])
        #expect(pan(bench)?.isActive != true)
    }

    @Test func aCoastingListInsideIsCaughtBeforeTheCardAndHandsItsTopOn() throws {
        var candidates = sheet(moving: true)
        candidates[0].kind = .scroll(horizontal: false, moving: true)
        var bench = Bench()
        bench.down(0, 150, 100, candidates)
        #expect(scroll(bench)?.isActive == true)
        #expect(pan(bench)?.isActive != true)
        // Pulled back down on the finger that caught it: the list to its top, then the card.
        bench.move([0: point(150, 130)], frames: 3)
        #expect(scroll(bench)?.isActive == true)
        #expect(pan(bench)?.isActive != true)
        bench.move([0: point(150, 145)], frames: 1, canScroll: Self.atTop)
        let card = try #require(pan(bench))
        #expect(card.isActive && abs(card.translation.y - 15) < 0.001)
        #expect(scroll(bench)?.isActive == false)
    }

    // MARK: Release speed

    @Test func theLastMoveBeforeTheFingerLiftsCounts() throws {
        let any = [GestureArena.Candidate(owner: 1, hit: card, kind: .pan(direction: .any, minFingers: 1, maxFingers: 0))]
        var bench = Bench()
        bench.down(0, 100, 100, any)
        bench.move([0: point(100, 112)], frames: 12)
        let slow = try #require(pan(bench)).velocity.y
        #expect(slow < 100)
        // Moved and lifted in one frame.
        bench.tick { arena, time in
            arena.move(id: 0, to: Point2(x: 100, y: 142))
            arena.end(id: 0, at: Point2(x: 100, y: 142), time: time)
        }
        let flung = try #require(pan(bench))
        #expect(flung.ended && flung.velocity.y > 600)

        // Held still before lifting: nothing left to throw with.
        bench = Bench()
        bench.down(0, 100, 100, any)
        bench.move([0: point(100, 220)], frames: 6)
        #expect((pan(bench)?.velocity.y ?? 0) > 1000)
        bench.wait(10 * frame)
        bench.up(0)
        #expect(abs(pan(bench)?.velocity.y ?? .infinity) < 10)
    }

    @Test func aMoveInAFrameWithNoTimeIsMeasuredInTheNext() throws {
        var arena = GestureArena()
        arena.begin(id: 0, at: .zero, time: 0, candidates: [])
        arena.move(id: 0, to: Point2(x: 0, y: 20))
        arena.advance(time: 0, dt: 0)
        arena.advance(time: frame, dt: frame)
        let touch = try #require(arena.touch(0))
        // Twenty points over one frame, counted for half.
        #expect(abs(touch.velocity.y - 600) < 0.001)
    }

    // MARK: A real graph

    struct Card {
        let runtime: Runtime
        let card: LayerID, list: LayerID
        let pan: NodeID, motion: NodeID, listView: NodeID

        func value(_ node: NodeID, _ port: String) -> Value {
            runtime.outputValue(PortRef(node: node, port: port)) ?? .number(.nan)
        }
        var position: Double { value(motion, "value").numberValue }
        var offset: Double { value(listView, "offset").numberValue }
        var top: Double { runtime.resolvedLayer(card).map { Double($0.frame.minY) } ?? .nan }
    }

    /// A 600-point card with a 300-point list of six rows at its top. A vertical Pan with
    /// Handoff on the card drives Momentum with detents at 0 and 300; Momentum's Moving goes
    /// back into the Pan's, so a moving card is caught.
    func makeCard() -> Card {
        var list = Layer.new(.scrollView, name: "List")
        list.set(.size, .size(Size2(width: 300, height: 300)))
        list.children = (0..<6).map { _ in Layer(kind: .view, properties: [.size: .size(Size2(width: 300, height: 100))]) }
        let card = Layer(name: "Card", kind: .view, properties: [.size: .size(Size2(width: 300, height: 600))], children: [list])
        var document = Document(screen: Layer(kind: .screen, children: [card]))
        var graph = document.graph
        // First of all the patches, so ordering them from the first cannot put the Pan ahead
        // of Momentum by luck: the cable back from Momentum would otherwise put it behind.
        let panNode = PatchNode(kind: PatchKind.pan, inputs: ["direction": .text("Vertical"), "handoff": .bool(true)],
                                layerID: card.id)
        graph.nodes.insert(panNode, at: 0)
        let pan = panNode.id
        let travel = graph.add(PatchNode(kind: "splitPoint"))
        let speed = graph.add(PatchNode(kind: "splitPoint"))
        let motion = graph.add(PatchNode(kind: "momentum", inputs: ["detents": .array([.number(0), .number(300)])]))
        let cardView = graph.viewNode(layer: card.id)?.id ?? graph.add(.view(of: card.id))
        func cable(_ from: NodeID, _ output: String, _ to: NodeID, _ input: String) {
            graph.connect(from: PortRef(node: from, port: output), to: PortRef(node: to, port: input))
        }
        cable(motion, "moving", pan, "moving")
        cable(pan, "translation", travel, "point")
        cable(travel, "y", motion, "drag")
        cable(pan, "velocity", speed, "point")
        cable(speed, "y", motion, "releaseVelocity")
        cable(pan, "panning", motion, "hold")
        cable(motion, "value", cardView, "y")
        document.graph = graph
        let listView = document.graph.viewNode(layer: list.id)!.id
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        return Card(runtime: runtime, card: card.id, list: list.id, pan: pan, motion: motion, listView: listView)
    }

    @Test func aCardWithAListIsDraggedFromTheListsTopThrownCaughtReversedAndThrownBack() throws {
        let sheet = makeCard()
        let runtime = sheet.runtime
        // Down from the list's top: the list cannot go that way, so the card does.
        runtime.send(.touchDown(Point2(x: 150, y: 50)))
        runtime.tick(dt: frame)
        var previous = sheet.position
        var followed = 0
        for step in 1...10 {
            runtime.send(.touchMoved(Point2(x: 150, y: 50 + Double(step) * 10)))
            runtime.tick(dt: frame)
            #expect(sheet.value(sheet.listView, "dragging").boolValue == false)
            #expect(sheet.offset == 0)
            // Once it holds the card, the card moves as far as the finger, in the same frame.
            if sheet.value(sheet.pan, "panning").boolValue, step > 2 {
                #expect(abs(sheet.position - previous - 10) < 0.001)
                followed += 1
            }
            #expect(abs(sheet.top - sheet.position) < 0.001)
            previous = sheet.position
        }
        #expect(followed == 8)
        runtime.send(.touchUp(Point2(x: 150, y: 150)))
        runtime.tick(dt: frame)
        let thrown = sheet.value(sheet.motion, "velocity").numberValue
        #expect(thrown > 400)
        #expect(sheet.value(sheet.motion, "moving").boolValue)

        // Caught while it springs toward 300, and held still: it stops where it is.
        runtime.advance(seconds: 0.1)
        let caughtAt = sheet.position
        #expect(caughtAt > 80 && caughtAt < 300)
        let finger = caughtAt + 100
        runtime.send(.touchDown(Point2(x: 150, y: finger)))
        runtime.tick(dt: frame)
        #expect(sheet.value(sheet.pan, "panning").boolValue)
        let held = sheet.position
        #expect(abs(held - caughtAt) < 30)
        for _ in 0..<6 {
            runtime.tick(dt: frame)
            #expect(sheet.position == held)
        }
        // Reversed: it follows the finger up from where it was held, no slop taken off.
        for step in 1...8 {
            runtime.send(.touchMoved(Point2(x: 150, y: finger - Double(step) * 15)))
            runtime.tick(dt: frame)
            #expect(abs(sheet.position - (held - Double(step) * 15)) < 0.001)
            #expect(sheet.offset == 0)
        }
        // Thrown up, it settles on the top detent.
        runtime.send(.touchUp(Point2(x: 150, y: finger - 120)))
        runtime.tick(dt: frame)
        #expect(sheet.value(sheet.motion, "velocity").numberValue < -400)
        #expect(runtime.settle(within: 4))
        #expect(sheet.position == 0)
        #expect(sheet.offset == 0)
    }

    @Test func aCoastingListIsCaughtPulledBackToItsTopAndHandsTheRestToTheCard() throws {
        let sheet = makeCard()
        let runtime = sheet.runtime
        // Flicked up, the list coasts on after the finger lifts.
        runtime.send(.touchDown(Point2(x: 150, y: 250)))
        runtime.tick(dt: frame)
        for step in 1...8 {
            runtime.send(.touchMoved(Point2(x: 150, y: 250 - Double(step) * 5)))
            runtime.tick(dt: frame)
        }
        runtime.send(.touchUp(Point2(x: 150, y: 210)))
        runtime.tick(dt: frame)
        runtime.advance(seconds: 0.05)
        #expect(abs(sheet.value(sheet.listView, "velocity").numberValue) > Runtime.caughtScrollSpeed)
        #expect(sheet.position == 0)

        // Caught: the list stops under the finger.
        runtime.send(.touchDown(Point2(x: 150, y: 150)))
        runtime.tick(dt: frame)
        let stopped = sheet.offset
        #expect(stopped < -30)
        runtime.tick(dt: frame)
        #expect(sheet.offset == stopped)
        #expect(sheet.value(sheet.listView, "dragging").boolValue)

        // Pulled down on the same finger: the list returns to its top, then the card follows.
        var y = 150.0
        var handedAt: Double?
        for _ in 0..<40 {
            y += 10
            runtime.send(.touchMoved(Point2(x: 150, y: y)))
            runtime.tick(dt: frame)
            let listDrags = sheet.value(sheet.listView, "dragging").boolValue
            let cardDrags = sheet.value(sheet.pan, "panning").boolValue
            #expect(listDrags != cardDrags)
            if cardDrags, handedAt == nil { handedAt = sheet.offset }
            if handedAt == nil {
                #expect(sheet.position == 0)
            } else {
                // Pinned at its top while the card moves: the rows do not slide under the finger.
                #expect(sheet.offset == 0)
            }
        }
        #expect(handedAt == 0)
        #expect(sheet.position > 200)
        runtime.send(.touchUp(Point2(x: 150, y: y)))
        runtime.tick(dt: frame)
        #expect(runtime.settle(within: 4))
        #expect(sheet.position == 300)
        #expect(sheet.offset == 0)
    }

    @Test func aCardsListScrollsThenHandsItsTopToTheCard() throws {
        let sheet = makeCard()
        let runtime = sheet.runtime
        let trace = Trace()
        runtime.gestureTrace = { trace.append($0) }
        runtime.send(.touchDown(Point2(x: 150, y: 250)))
        runtime.tick(dt: frame)
        // Up: the list scrolls, and the card stays.
        for step in 1...10 {
            runtime.send(.touchMoved(Point2(x: 150, y: 250 - Double(step) * 10)))
            runtime.tick(dt: frame)
            #expect(sheet.position == 0)
        }
        #expect(sheet.value(sheet.listView, "dragging").boolValue)
        #expect(abs(sheet.offset + 90) < 0.001)
        // Back down: the list returns to its top, then the card takes the rest of the drag.
        var owners: [Bool] = []
        for step in 1...14 {
            runtime.send(.touchMoved(Point2(x: 150, y: 150 + Double(step) * 10)))
            runtime.tick(dt: frame)
            let listDrags = sheet.value(sheet.listView, "dragging").boolValue
            let cardDrags = sheet.value(sheet.pan, "panning").boolValue
            #expect(!(listDrags && cardDrags))
            owners.append(cardDrags)
            // Back at its top, the list stays there: it does not coast on past it.
            if step >= 9 { #expect(sheet.offset == 0) }
        }
        // The list is back at its top after nine frames; the tenth is the card's.
        #expect(owners.firstIndex(of: true) == 9)
        #expect(owners.suffix(5).allSatisfy { $0 })
        // Momentum holds the card where it was grabbed, then follows the four frames since.
        #expect(abs(sheet.position - 40) < 0.001)
        #expect(trace.events.contains { $0.action == .handoff && $0.owner == sheet.listView && $0.destination == sheet.pan })
        runtime.send(.touchUp(Point2(x: 150, y: 290)))
        runtime.tick(dt: frame)
        #expect(sheet.value(sheet.motion, "velocity").numberValue > 400)
        #expect(runtime.settle(within: 4))
        #expect(sheet.position == 300)
        #expect(sheet.offset == 0)
    }
}
