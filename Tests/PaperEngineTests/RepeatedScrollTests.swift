import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// A scroll view a loop repeats (spec 7.1): every copy scrolls by itself, follows only the
/// finger on it, and keeps its own offset until the loop lets it go.
@Suite struct RepeatedScrollTests {
    let frame = 1.0 / 60.0

    struct Lists {
        let runtime: Runtime
        let list: LayerID
        let view: NodeID
        let loop: NodeID
        let width: NodeID
        let document: Document
    }

    /// Copies of a 120×200 vertical list of six 100-point rows, side by side, 130 points apart.
    func makeLists(_ count: Int = 3) -> Lists {
        var list = Layer.new(.scrollView, name: "List")
        list.set(.size, .size(Size2(width: 120, height: 200)))
        list.children = (0..<6).map { _ in
            Layer(kind: .view, properties: [.size: .size(Size2(width: 120, height: 100))])
        }
        var document = Document(screen: Layer(kind: .screen, children: [list]))
        let view = document.graph.viewNode(layer: list.id)!.id
        let loop = PatchNode(kind: "loop", inputs: ["count": .number(Double(count))])
        let times = PatchNode(kind: "multiply", inputs: ["b": .number(130)])
        let point = PatchNode(kind: "makePoint", inputs: ["y": .number(0)])
        // Something reads the copies' frames, so their frame outputs are filled.
        let width = PatchNode(kind: "multiply", inputs: ["b": .number(1)])
        for node in [loop, times, point, width] { document.graph.add(node) }
        document.graph.connect(from: PortRef(node: loop.id, port: "index"), to: PortRef(node: times.id, port: "a"))
        document.graph.connect(from: PortRef(node: times.id, port: "result"), to: PortRef(node: point.id, port: "x"))
        document.graph.connect(from: PortRef(node: point.id, port: "point"), to: PortRef(node: view, port: "position"))
        document.graph.connect(from: PortRef(node: view, port: ViewOutput.x.id), to: PortRef(node: width.id, port: "a"))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        return Lists(runtime: runtime, list: list.id, view: view, loop: loop.id, width: width.id, document: document)
    }

    func values(_ runtime: Runtime, _ node: NodeID, _ port: String) -> [Value] {
        runtime.outputValues(PortRef(node: node, port: port))
    }

    func offsets(_ lists: Lists) -> [Double] { values(lists.runtime, lists.view, "offset").map(\.numberValue) }
    func dragging(_ lists: Lists) -> [Bool] { values(lists.runtime, lists.view, "dragging").map(\.boolValue) }

    /// Every copy of a layer in the laid-out tree, by instance.
    func copies(_ runtime: Runtime, _ id: LayerID) -> [ResolvedLayer] {
        var found: [ResolvedLayer] = []
        func walk(_ layer: ResolvedLayer) {
            if layer.id == id { found.append(layer) }
            layer.children.forEach(walk)
        }
        walk(runtime.resolved)
        return found.sorted { $0.instance < $1.instance }
    }

    /// A point on copy `instance` of a layer, in the middle of where it can be touched.
    func point(on id: LayerID, instance: Int, in runtime: Runtime, width: Double = 400, height: Double = 600) -> Point2? {
        var inside: [Point2] = []
        for x in stride(from: 5.0, to: width, by: 10) {
            for y in stride(from: 5.0, to: height, by: 10) {
                let point = Point2(x: x, y: y)
                if runtime.resolved.hits(at: point).contains(ResolvedLayer.Hit(layer: id, instance: instance)) {
                    inside.append(point)
                }
            }
        }
        return inside.isEmpty ? nil : inside[inside.count / 2]
    }

    /// Puts a finger down at `start` and moves it `by` points up in six frames, leaving it down.
    func pull(_ runtime: Runtime, at start: Point2, by distance: Double) {
        runtime.send(.touchBegan(id: 0, start)); runtime.tick(dt: frame)
        for step in 1...6 {
            runtime.send(.touchChanged(id: 0, Point2(x: start.x, y: start.y - distance * Double(step) / 6)))
            runtime.tick(dt: frame)
        }
    }

    /// Holds the finger still until the content has stopped following it, so nothing
    /// coasts, then lifts it and lets everything come to rest.
    func release(_ runtime: Runtime, at point: Point2) {
        for _ in 0..<12 { runtime.tick(dt: frame) }
        runtime.send(.touchEnded(id: 0, point)); runtime.tick(dt: frame)
        runtime.settle(within: 10)
    }

    @Test func draggingOneCopyScrollsOnlyThatCopy() throws {
        let lists = makeLists()
        let runtime = lists.runtime
        let start = try #require(point(on: lists.list, instance: 1, in: runtime))
        pull(runtime, at: start, by: 100)

        #expect(dragging(lists) == [false, true, false])
        let pulled = offsets(lists)
        #expect(pulled.count == 3)
        #expect(pulled[0] == 0 && pulled[2] == 0)
        #expect(pulled[1] < -50)
        // Each copy lays out its own content at its own offset.
        let shown = copies(runtime, lists.list)
        #expect(shown.map { $0.value(.contentOffset).numberValue } == pulled)
        let firstRows = shown.map { $0.children[0].frame.minY }
        #expect(abs((firstRows[1] - firstRows[0]) - pulled[1]) < 0.001)
        #expect(firstRows[2] == firstRows[0])
        // Frame outputs report each copy's frame without taking the offsets of the first.
        #expect(values(runtime, lists.view, ViewOutput.x.id).map(\.numberValue) == [0, 130, 260])

        release(runtime, at: Point2(x: start.x, y: start.y - 100))
        let rested = offsets(lists)
        #expect(dragging(lists) == [false, false, false])
        #expect(rested[0] == 0 && rested[2] == 0)
        let low = 200 - copies(runtime, lists.list)[1].contentLength
        #expect(rested[1] < -50 && rested[1] >= low)
        #expect(copies(runtime, lists.list).map { $0.value(.contentOffset).numberValue } == rested)

        // Another copy scrolls from its own rest, leaving the first where it came to rest.
        let other = try #require(point(on: lists.list, instance: 2, in: runtime))
        pull(runtime, at: other, by: 40)
        #expect(dragging(lists) == [false, false, true])
        release(runtime, at: Point2(x: other.x, y: other.y - 40))
        let both = offsets(lists)
        #expect(both[0] == 0)
        #expect(both[1] == rested[1])
        #expect(both[2] < -10 && both[2] > rested[1])
    }

    @Test func aCancelledDragEndsOnlyItsCopy() throws {
        let lists = makeLists()
        let runtime = lists.runtime
        let first = try #require(point(on: lists.list, instance: 1, in: runtime))
        pull(runtime, at: first, by: 80)
        release(runtime, at: Point2(x: first.x, y: first.y - 80))
        let kept = offsets(lists)[1]
        #expect(kept < -40)

        let second = try #require(point(on: lists.list, instance: 2, in: runtime))
        pull(runtime, at: second, by: 60)
        #expect(dragging(lists) == [false, false, true])
        runtime.send(.touchCancelled(id: 0)); runtime.tick(dt: frame)
        #expect(dragging(lists) == [false, false, false])
        runtime.settle(within: 10)
        let after = offsets(lists)
        let low = 200 - copies(runtime, lists.list)[2].contentLength
        #expect(after[0] == 0)
        #expect(after[1] == kept)
        #expect(after[2] <= 0 && after[2] >= low)

        // The next finger on that copy starts from where it stopped, not where the cancelled one left off.
        pull(runtime, at: second, by: 30)
        #expect(offsets(lists)[2] < after[2])
        #expect(offsets(lists)[1] == kept)
        release(runtime, at: Point2(x: second.x, y: second.y - 30))
    }

    @Test func shrinkingTheLoopLetsGoOfTheLostCopies() throws {
        let lists = makeLists()
        let runtime = lists.runtime
        let one = try #require(point(on: lists.list, instance: 1, in: runtime))
        pull(runtime, at: one, by: 90)
        release(runtime, at: Point2(x: one.x, y: one.y - 90))
        let two = try #require(point(on: lists.list, instance: 2, in: runtime))
        pull(runtime, at: two, by: 50)
        release(runtime, at: Point2(x: two.x, y: two.y - 50))
        let before = offsets(lists)
        #expect(before[1] < before[2] && before[2] < 0)

        var edited = lists.document
        edited.graph.update(lists.loop) { $0.inputs["count"] = .number(2) }
        runtime.update(document: edited)
        runtime.settle(within: 1)
        #expect(copies(runtime, lists.list).count == 2)
        #expect(offsets(lists) == [0, before[1]])
        #expect(copies(runtime, lists.list).map { $0.value(.contentOffset).numberValue } == [0, before[1]])

        // A copy that comes back starts at rest.
        edited.graph.update(lists.loop) { $0.inputs["count"] = .number(3) }
        runtime.update(document: edited)
        runtime.settle(within: 1)
        #expect(copies(runtime, lists.list).count == 3)
        #expect(offsets(lists) == [0, before[1], 0])
        #expect(copies(runtime, lists.list).map { $0.value(.contentOffset).numberValue } == [0, before[1], 0])
    }

    @Test func eachCopyAnswersForItsOwnEndInsideAnEnclosingScroll() throws {
        var inner = Layer.new(.scrollView, name: "Inner")
        inner.set(.size, .size(Size2(width: 300, height: 150)))
        inner.children = (0..<3).map { _ in
            Layer(kind: .view, properties: [.size: .size(Size2(width: 300, height: 100))])
        }
        var outer = Layer.new(.scrollView, name: "Outer")
        outer.set(.size, .size(Size2(width: 300, height: 400)))
        outer.children = [inner, Layer(kind: .view, properties: [.size: .size(Size2(width: 300, height: 600))])]
        var document = Document(screen: Layer(kind: .screen, children: [outer]))
        let innerView = document.graph.viewNode(layer: inner.id)!.id
        let outerView = document.graph.viewNode(layer: outer.id)!.id
        // Two copies of the inner list, stacked in the outer one.
        let loop = PatchNode(kind: "loop", inputs: ["count": .number(2)])
        let place = PatchNode(kind: "makePoint", inputs: ["x": .number(0)])
        document.graph.add(loop)
        document.graph.add(place)
        document.graph.connect(from: PortRef(node: loop.id, port: "index"), to: PortRef(node: place.id, port: "y"))
        document.graph.connect(from: PortRef(node: place.id, port: "point"), to: PortRef(node: innerView, port: "position"))
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        func innerOut(_ port: String) -> [Value] { values(runtime, innerView, port) }
        func outerOut(_ port: String) -> Value? { runtime.outputValue(PortRef(node: outerView, port: port)) }

        // The second copy is scrolled to its end.
        let second = try #require(point(on: inner.id, instance: 1, in: runtime))
        pull(runtime, at: second, by: 250)
        #expect(innerOut("dragging").map(\.boolValue) == [false, true])
        release(runtime, at: Point2(x: second.x, y: second.y - 250))
        let end = innerOut("offset").map(\.numberValue)
        let innerLow = 150 - copies(runtime, inner.id)[1].contentLength
        #expect(innerLow < -100)
        #expect(end[0] == 0)
        #expect(abs(end[1] - innerLow) < 0.5)
        #expect(outerOut("offset")?.numberValue == 0)

        // Pulled on again, it has nowhere to go: the enclosing scroll takes the finger.
        pull(runtime, at: second, by: 60)
        #expect(innerOut("dragging").map(\.boolValue) == [false, false])
        #expect(outerOut("dragging")?.boolValue == true)
        release(runtime, at: Point2(x: second.x, y: second.y - 60))
        #expect(innerOut("offset").map(\.numberValue) == end)
        let scrolled = try #require(outerOut("offset")?.numberValue)
        #expect(scrolled < -20)

        // The first copy, still at its start, takes the same pull itself.
        let first = try #require(point(on: inner.id, instance: 0, in: runtime))
        pull(runtime, at: first, by: 60)
        #expect(innerOut("dragging").map(\.boolValue) == [true, false])
        #expect(outerOut("dragging")?.boolValue == false)
        release(runtime, at: Point2(x: first.x, y: first.y - 60))
        #expect(innerOut("offset").map(\.numberValue)[0] < -20)
        #expect(innerOut("offset").map(\.numberValue)[1] == end[1])
        #expect(outerOut("offset")?.numberValue == scrolled)
    }
}
