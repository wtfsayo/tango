import Foundation
import Testing
@testable import PaperModel
@testable import PaperEngine

/// Origami's Virtual Touch (`VirtualTouchPatch.cpp`, `VirtualTouchUtils.cpp` and the virtual
/// half of `EvalClientState.cpp`): the touches a patch makes on one frame land on the next
/// as fingers, hit tested like them, beside the host's own fingers, and lift on the frame
/// after the patch stops making them.
@Suite struct OrigamiVirtualTouchTests {
    let frame = 1.0 / 60.0
    static let size = Size2(width: 400, height: 800)
    static let center = Point2(x: 200, y: 400)

    /// A 300 × 200 card whose top-left corner is at (45, `y`).
    static func card(_ name: String, y: Double) -> Layer {
        Layer(name: name, kind: .view, properties: [
            .position: .point(Point2(x: 45, y: y)), .size: .size(Size2(width: 300, height: 200)),
        ])
    }

    /// An Interaction as the importer makes one from Origami's builtin 7500.
    static func interaction(on layer: Layer) -> PatchNode {
        var node = PatchNode.interaction(on: layer.id)
        node.origamiInteraction = true
        node.observesDescendantTouches = true
        return node
    }

    static func virtualTouch(down: Bool, at point: Point2, force: Double = 0) -> PatchNode {
        PatchNode(kind: "origamiVirtualTouch", inputs: ["down": .bool(down), "position": .point(point), "force": .number(force)])
    }

    /// A prototype whose patches' stored values are edited as it runs, as the inspector does.
    struct Prototype {
        var document: Document
        let runtime: Runtime
        let frame = 1.0 / 60.0

        init(_ layers: [Layer], _ nodes: [PatchNode], connect: [(PortRef, PortRef)] = []) {
            var graph = Graph(nodes: nodes)
            for (from, to) in connect { graph.connect(from: from, to: to) }
            document = Document(
                screen: Layer(name: "Screen", kind: .screen, properties: [.size: .size(OrigamiVirtualTouchTests.size)], children: layers),
                graph: graph)
            runtime = Runtime(document: document)
        }

        init(reopening graph: Graph) throws {
            document = try PaperModel.Document.decode(from: PaperModel.Document(graph: graph).encoded())
            runtime = Runtime(document: document)
        }

        mutating func set(_ node: PatchNode, _ port: String, _ value: Value) {
            let index = document.graph.nodes.firstIndex { $0.id == node.id }!
            document.graph.nodes[index].inputs[port] = value
            runtime.update(document: document)
        }

        func tick() { runtime.tick(dt: frame) }

        func out(_ node: PatchNode, _ port: String) -> Value? { runtime.outputValue(PortRef(node: node.id, port: port)) }

        /// Touches' entries, each as its fields.
        func listed(_ touches: PatchNode) -> [[String: Value]] {
            out(touches, "touches")?.arrayValue.map { entry in
                if case let .object(fields) = entry { fields } else { [:] }
            } ?? []
        }
    }

    static func entry(_ fields: [String: Value]) -> (id: Double, point: Point2, force: Value?, button: String) {
        let point = fields["point"].map { value -> Point2 in
            guard case let .object(xy) = value else { return Point2(x: .nan, y: .nan) }
            return Point2(x: xy["x"]?.numberValue ?? .nan, y: xy["y"]?.numberValue ?? .nan)
        } ?? Point2(x: .nan, y: .nan)
        return (fields["id"]?.numberValue ?? .nan, point, fields["force"], fields["button"]?.textValue ?? "")
    }

    @Test func aTouchLandsOnTheNextFrameAndLiftsTheFrameAfterDownTurnsOff() throws {
        let card = Self.card("Card", y: 300)
        let interaction = Self.interaction(on: card)
        let touches = PatchNode(kind: "origamiTouches")
        let point = Point2(x: 100, y: 350)
        let virtual = Self.virtualTouch(down: true, at: point)
        var prototype = Prototype([card], [interaction, touches, virtual])

        // Made on the first frame, it is not on the screen yet; a frame is asked for.
        prototype.tick()
        #expect(prototype.out(interaction, "down") == .bool(false))
        #expect(prototype.listed(touches).isEmpty)
        #expect(prototype.runtime.needsAnotherFrame)

        // On the second it is down on the card, and listed from the top-left corner.
        prototype.tick()
        #expect(prototype.out(interaction, "down") == .bool(true))
        let first = try #require(prototype.listed(touches).first.map(Self.entry))
        #expect(prototype.listed(touches).count == 1)
        #expect(first.point == point && first.force == .number(0) && first.button == "None")
        #expect(OrigamiVirtualTouches.owns(Int(first.id)))

        // It lands where a finger at the same point would, in the card's own coordinates.
        let finger = Prototype([card], [interaction, touches])
        finger.tick()
        finger.runtime.send(.touchBegan(id: 0, point))
        finger.tick()
        #expect(finger.out(interaction, "down") == .bool(true))
        #expect(prototype.out(interaction, "position") == finger.out(interaction, "position"))
        finger.runtime.send(.touchEnded(id: 0, point))
        finger.tick()

        // Held, it is the same touch every frame.
        prototype.tick()
        #expect(prototype.listed(touches).map { Self.entry($0).id } == [first.id])

        // Down off: the touch made on the frame before still lands, then lifts as a tap.
        prototype.set(virtual, "down", .bool(false))
        prototype.tick()
        #expect(prototype.out(interaction, "down") == .bool(true))
        #expect(prototype.out(interaction, "tap") == .pulse(false))
        prototype.tick()
        #expect(prototype.out(interaction, "down") == .bool(false))
        #expect(prototype.out(interaction, "tap") == .pulse(true))
        #expect(prototype.listed(touches).isEmpty)

        // Nothing is left to run once the tap has been waited out.
        prototype.runtime.advance(seconds: 1)
        #expect(!prototype.runtime.needsAnotherFrame)
    }

    @Test func eachLoopRowIsItsOwnFingerWithAStableIdentity() throws {
        let card = Self.card("Card", y: 300)
        let interaction = Self.interaction(on: card)
        let touches = PatchNode(kind: "origamiTouches")
        let inside = Point2(x: 100, y: 350), outside = Point2(x: 380, y: 50)
        let places = PatchNode(kind: "loopBuilder", inputs: ["value0": .point(inside), "value1": .point(outside)],
                               valueType: .point, inputCount: 2)
        let forces = PatchNode(kind: "loopBuilder", inputs: ["value0": .number(-2), "value1": .number(7.5)],
                               valueType: .number, inputCount: 2)
        let virtual = Self.virtualTouch(down: true, at: .zero)
        var prototype = Prototype([card], [interaction, touches, places, forces, virtual], connect: [
            (PortRef(node: places.id, port: "loop"), PortRef(node: virtual.id, port: "position")),
            (PortRef(node: forces.id, port: "loop"), PortRef(node: virtual.id, port: "force")),
        ])
        prototype.tick()
        prototype.tick()

        // One Down for two rows presses two fingers, in row order. The one outside every view
        // is still listed; force is passed on as given, negative and above 1.
        let both = prototype.listed(touches).map(Self.entry)
        #expect(both.map { $0.point } == [inside, outside])
        #expect(both.map { $0.force } == [.number(-2), .number(7.5)])
        #expect(Set(both.map { $0.id }).count == 2)
        #expect(prototype.out(interaction, "down") == .bool(true))
        #expect(prototype.out(interaction, "force") == .number(-2))

        // Moving a row drags its finger: the same ids, the new point.
        let dragged = Point2(x: 160, y: 380)
        prototype.set(places, "value0", .point(dragged))
        prototype.tick()
        prototype.tick()
        let moved = prototype.listed(touches).map(Self.entry)
        #expect(moved.map { $0.id } == both.map { $0.id })
        #expect(moved.map { $0.point } == [dragged, outside])
        #expect(prototype.out(interaction, "down") == .bool(true))

        // Down off for the first row only lifts that finger; the other keeps its id.
        let downs = PatchNode(kind: "loopBuilder", inputs: ["value0": .bool(false), "value1": .bool(true)],
                              valueType: .bool, inputCount: 2)
        prototype.document.graph.add(downs)
        prototype.document.graph.connect(from: PortRef(node: downs.id, port: "loop"), to: PortRef(node: virtual.id, port: "down"))
        prototype.runtime.update(document: prototype.document)
        prototype.tick()
        prototype.tick()
        #expect(prototype.listed(touches).map { Self.entry($0).id } == [both[1].id])
        #expect(prototype.out(interaction, "down") == .bool(false))
    }

    private func repeatedBody(_ members: [PatchNode], driver: PatchNode, touches: PatchNode) -> Graph {
        let body = UUID()
        var input = PatchNode(kind: PatchKind.componentInput, inputs: ["loops": .text(PatchKind.repeatComponent)],
                              valueType: .number)
        input.origamiBodies = [body]
        var graph = Graph(nodes: [driver, input, touches])
        graph.connect(from: .init(node: driver.id, port: "index"), to: .init(node: input.id, port: "value"))
        for var member in members {
            member.origamiBodies = [body]
            graph.add(member)
        }
        return graph
    }

    @Test func literalTouchesBelongToTheirCopiesUntilTheCopyOrPatchLeaves() throws {
        let driver = PatchNode(kind: "origamiLoop", inputs: ["count": .number(2)])
        let touches = PatchNode(kind: "origamiTouches")
        let point = Point2(x: 30, y: 40)
        let virtual = Self.virtualTouch(down: true, at: point)
        var prototype = try Prototype(reopening: repeatedBody([virtual], driver: driver, touches: touches))
        func ids() -> [Double] { prototype.listed(touches).map { Self.entry($0).id } }

        prototype.tick()
        #expect(ids().isEmpty && prototype.runtime.needsAnotherFrame)
        prototype.runtime.send(.touchBegan(id: 7, .zero))
        prototype.tick()
        let original = ids()
        try #require(original.count == 3 && Set(original).count == 3)
        #expect(original[0] == 7)
        #expect(prototype.listed(touches).dropFirst().map { Self.entry($0).point } == [point, point])

        prototype.set(driver, "count", .number(1))
        prototype.tick()
        #expect(ids() == original)
        prototype.set(driver, "count", .number(2))
        prototype.tick()
        #expect(ids() == [7, original[1]])
        prototype.tick()
        let regrown = ids()
        try #require(regrown.count == 3)
        #expect(regrown[1] == original[1] && !original.contains(regrown[2]))

        prototype.document.graph.nodes.removeAll { $0.id == virtual.id }
        prototype.runtime.update(document: prototype.document)
        prototype.tick()
        #expect(ids() == regrown && prototype.runtime.needsAnotherFrame)
        prototype.tick()
        #expect(ids() == [7])
        prototype.runtime.send(.touchEnded(id: 7, .zero))
        prototype.tick()
        prototype.runtime.settle(within: 1)
        #expect(ids().isEmpty)
        #expect(!prototype.runtime.needsAnotherFrame)
    }

    @Test func shorteningAnInnerLoopDoesNotRenumberLaterCopies() throws {
        let driver = PatchNode(kind: "origamiLoop", inputs: ["count": .number(2)])
        let loop = PatchNode(kind: "origamiLoop", inputs: ["count": .number(3)])
        let touches = PatchNode(kind: "origamiTouches")
        let virtual = Self.virtualTouch(down: true, at: .zero)
        var graph = repeatedBody([loop, virtual], driver: driver, touches: touches)
        graph.connect(from: .init(node: loop.id, port: "index"), to: .init(node: virtual.id, port: "force"))
        var prototype = try Prototype(reopening: graph)
        prototype.tick()
        prototype.tick()
        let original = prototype.listed(touches).map(Self.entry)
        try #require(original.count == 6)
        #expect(original.compactMap { $0.force } == [0, 1, 2, 0, 1, 2].map(Value.number))
        let ids = original.map { $0.id }
        #expect(Set(ids).count == 6)

        prototype.set(loop, "count", .number(1))
        prototype.tick()
        prototype.tick()
        #expect(prototype.listed(touches).map { Self.entry($0).id } == [ids[0], ids[3]])
        prototype.set(loop, "count", .number(0))
        prototype.tick()
        prototype.tick()
        #expect(prototype.listed(touches).isEmpty)
    }

    @Test func copiesShareARowBudgetButSeparatePatchesDoNot() {
        var touches = OrigamiVirtualTouches()
        let node = NodeID(), other = NodeID()
        let limit = StandardPatches.origamiLoopLimit
        let forces = (0..<limit).map { Value.number(Double($0)) }
        for _ in 0..<2 {
            touches.add(node: node, copy: 1, downs: [.bool(false)], positions: [.point(.zero)], forces: [.number(0)])
            for copy in 2...3 {
                touches.add(node: node, copy: copy, downs: [.bool(true)], positions: [.point(.zero)], forces: forces)
            }
            touches.add(node: other, copy: 1, downs: [.bool(true)], positions: [.point(.zero)], forces: [.number(-1)])
            _ = touches.step()
            #expect(touches.current.map(\.force) == (0..<(limit - 1)).map(Double.init) + [-1])
            #expect(Set(touches.current.map(\.id)).count == limit)
        }
    }

    @Test func twoPatchesPressTogetherAndLiftApart() throws {
        let top = Self.card("Top", y: 50), bottom = Self.card("Bottom", y: 500)
        let topInteraction = Self.interaction(on: top), bottomInteraction = Self.interaction(on: bottom)
        let touches = PatchNode(kind: "origamiTouches")
        let upper = Self.virtualTouch(down: true, at: Point2(x: 100, y: 100))
        let lower = Self.virtualTouch(down: true, at: Point2(x: 100, y: 600))
        var prototype = Prototype([top, bottom], [topInteraction, bottomInteraction, touches, upper, lower])
        prototype.tick()
        prototype.tick()
        #expect(prototype.out(topInteraction, "down") == .bool(true))
        #expect(prototype.out(bottomInteraction, "down") == .bool(true))
        let ids = prototype.listed(touches).map { Self.entry($0).id }
        #expect(ids.count == 2 && Set(ids).count == 2)

        prototype.set(upper, "down", .bool(false))
        prototype.tick()
        prototype.tick()
        #expect(prototype.out(topInteraction, "down") == .bool(false))
        #expect(prototype.out(topInteraction, "tap") == .pulse(true))
        #expect(prototype.out(bottomInteraction, "down") == .bool(true))
        #expect(prototype.listed(touches).map { Self.entry($0).id } == [ids[1]])
    }

    /// Hit tested as a finger is: a view without a touch patch lets it through to the card
    /// behind, and of two cards with Interactions only the front one hears it.
    @Test func itLandsOnTheFrontmostListeningView() {
        let back = Self.card("Back", y: 300), front = Self.card("Front", y: 300)
        let cover = Layer(name: "Cover", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 0)), .size: .size(Self.size),
        ])
        let backInteraction = Self.interaction(on: back), frontInteraction = Self.interaction(on: front)
        let virtual = Self.virtualTouch(down: true, at: Point2(x: 100, y: 350))
        let prototype = Prototype([back, front, cover], [backInteraction, frontInteraction, virtual])
        prototype.tick()
        prototype.tick()
        #expect(prototype.out(frontInteraction, "down") == .bool(true))
        #expect(prototype.out(backInteraction, "down") == .bool(false))
    }

    /// The host's fingers keep their place, first and measured from the center, with the
    /// virtual touches after them, and each lifts without the other.
    @Test func hostFingersAndVirtualTouchesWorkSideBySide() throws {
        let top = Self.card("Top", y: 50), bottom = Self.card("Bottom", y: 500)
        let topInteraction = Self.interaction(on: top), bottomInteraction = Self.interaction(on: bottom)
        let touches = PatchNode(kind: "origamiTouches")
        let virtualPoint = Point2(x: 100, y: 100), fingerPoint = Point2(x: 120, y: 620)
        let virtual = Self.virtualTouch(down: true, at: virtualPoint)
        var prototype = Prototype([top, bottom], [topInteraction, bottomInteraction, touches, virtual])
        prototype.tick()
        prototype.runtime.send(.touchBegan(id: 0, fingerPoint))
        prototype.tick()
        let listed = prototype.listed(touches).map(Self.entry)
        #expect(listed.count == 2)
        #expect(listed.first?.id == 0 && listed.first?.point == fingerPoint - Self.center && listed.first?.button == "Left")
        #expect(listed.last?.point == virtualPoint && listed.last?.button == "None")
        #expect(prototype.out(topInteraction, "down") == .bool(true))
        #expect(prototype.out(bottomInteraction, "down") == .bool(true))

        prototype.set(virtual, "down", .bool(false))
        prototype.tick()
        prototype.tick()
        #expect(prototype.out(topInteraction, "down") == .bool(false))
        #expect(prototype.out(bottomInteraction, "down") == .bool(true))
        #expect(prototype.listed(touches).map { Self.entry($0).id } == [0])

        prototype.runtime.send(.touchEnded(id: 0, fingerPoint))
        prototype.tick()
        #expect(prototype.out(bottomInteraction, "tap") == .pulse(true))
        #expect(prototype.listed(touches).isEmpty)
    }

    /// A virtual touch only touches: it focuses no field, so the host is never asked for a
    /// keyboard, and a finger still focuses one while it is held.
    @Test func itNeverFocusesATextFieldButLeavesFingersTo() {
        let field = Layer(name: "Name", kind: .textField, properties: [.position: .point(Point2(x: 20, y: 100))])
        let card = Self.card("Card", y: 500)
        let virtual = Self.virtualTouch(down: true, at: Point2(x: 100, y: 120))
        var prototype = Prototype([field, card], [Self.interaction(on: card), virtual])
        prototype.tick()
        prototype.tick()
        prototype.set(virtual, "down", .bool(false))
        prototype.tick()
        prototype.tick()
        #expect(!prototype.runtime.isEditingText)

        // Held on the card, it does not keep a finger from focusing the field.
        prototype.set(virtual, "position", .point(Point2(x: 100, y: 600)))
        prototype.set(virtual, "down", .bool(true))
        prototype.tick()
        prototype.tick()
        prototype.runtime.send(.touchDown(Point2(x: 100, y: 120)))
        prototype.tick()
        prototype.runtime.send(.touchUp(Point2(x: 100, y: 120)))
        prototype.tick()
        #expect(prototype.runtime.isEditingText)
    }

    /// Restarting drops the touches the graph made before it: none lands on the new run,
    /// and one still held there is made again, with the same identity, a frame later.
    @Test func aRestartStartsWithoutTheTouchesMadeBeforeIt() throws {
        let card = Self.card("Card", y: 300)
        let interaction = Self.interaction(on: card)
        let touches = PatchNode(kind: "origamiTouches")
        let virtual = Self.virtualTouch(down: true, at: Point2(x: 100, y: 350))
        var prototype = Prototype([card], [interaction, touches, virtual])
        prototype.tick()
        prototype.tick()
        let before = try #require(prototype.listed(touches).first.map { Self.entry($0).id })

        // Still held when it restarts: the first frame has no touch, the second makes it again.
        prototype.runtime.restart()
        prototype.tick()
        #expect(prototype.listed(touches).isEmpty)
        #expect(prototype.out(interaction, "down") == .bool(false))
        prototype.tick()
        #expect(prototype.listed(touches).map { Self.entry($0).id } == [before])
        #expect(prototype.out(interaction, "down") == .bool(true))

        // Made on the last frame before a restart and never again: it never lands.
        prototype.set(virtual, "down", .bool(false))
        prototype.runtime.restart()
        for _ in 0..<3 {
            prototype.tick()
            #expect(prototype.listed(touches).isEmpty)
            #expect(prototype.out(interaction, "down") == .bool(false))
            #expect(prototype.out(interaction, "tap") == .pulse(false))
        }
        prototype.runtime.advance(seconds: 1)
        #expect(!prototype.runtime.needsAnotherFrame)
    }

    @Test func stepsTurnEachFrameIntoFingerChanges() throws {
        var touches = OrigamiVirtualTouches()
        let node = NodeID()
        #expect(touches.step().isEmpty && !touches.needsFrame)

        touches.add(node: node, downs: [.bool(true)], positions: [.point(Point2(x: 1, y: 2))], forces: [.number(0.5)])
        #expect(touches.needsFrame && touches.current.isEmpty)
        let began = touches.step()
        let id = try #require(touches.current.first?.id)
        #expect(OrigamiVirtualTouches.owns(id))
        #expect(began == [.began(id: id, Point2(x: 1, y: 2)), .pressed(id: id, 0.5)])

        // Made again moved and pressed harder: the same finger.
        touches.add(node: node, downs: [.bool(true)], positions: [.point(Point2(x: 3, y: 2))], forces: [.number(1)])
        #expect(touches.step() == [.moved(id: id, Point2(x: 3, y: 2)), .pressed(id: id, 1)])

        // Not made: it lifts where it was, and nothing is left to run.
        #expect(touches.step() == [.ended(id: id, Point2(x: 3, y: 2))])
        #expect(!touches.needsFrame)

        // An empty loop makes no rows, and Down off makes no touch.
        touches.add(node: node, downs: [], positions: [.point(.zero)], forces: [.number(0)])
        touches.add(node: node, downs: [.bool(false)], positions: [.point(.zero)], forces: [.number(0)])
        #expect(!touches.needsFrame)
    }
}
