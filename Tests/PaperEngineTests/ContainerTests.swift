import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Stacks, grids and scroll views (spec 7.1): the containers a UI engineer already knows.
@Suite struct ContainerTests {
    func box(_ width: Double, _ height: Double, _ extra: [LayerProperty: Value] = [:]) -> Layer {
        Layer(kind: .view, properties: [.size: .size(Size2(width: width, height: height))].merging(extra) { _, new in new })
    }

    /// A 300×100 horizontal stack of three 40×20 boxes.
    func row(_ settings: [LayerProperty: Value]) -> ResolvedLayer {
        var stack = Layer.new(.stack)
        stack.set(.axis, .text("Horizontal"))
        stack.set(.size, .size(Size2(width: 300, height: 100)))
        for (property, value) in settings { stack.set(property, value) }
        stack.children = [box(40, 20), box(40, 20), box(40, 20)]
        return ResolvedLayer(Layer(kind: .screen, children: [stack])).laidOut().children[0]
    }

    @Test func aStackIsAViewWithAnAxisAndAGridOneWithColumns() {
        #expect(Layer.new(.stack).type == .stack)
        #expect(Layer.new(.grid).type == .grid)
        #expect(Layer.new(.scrollView).type == .scrollView)
        #expect(Layer.new(.view).type == .view)
        #expect(Layer.new(.stack).kind == .view)
        // Each shows its own settings and not the others'.
        #expect(Layer.new(.stack).applicable.contains(.distribution))
        #expect(!Layer.new(.stack).applicable.contains(.columns))
        #expect(Layer.new(.grid).applicable.contains(.columns))
        #expect(!Layer.new(.view).applicable.contains(.spacing))
        #expect(Layer.new(.scrollView).applicable.contains(.pageSize))
        // Position and size are four numbers.
        #expect(Layer.new(.view).inputs.prefix(4).map(\.id) == ["x", "y", "width", "height"])
    }

    @Test func distributionHandsOutTheSpaceTheChildrenLeave() {
        func xs(_ distribution: String) -> [Double] {
            row([.distribution: .text(distribution), .spacing: .number(10), .paddingHorizontal: .number(20)]).children.map(\.position.x)
        }
        // 300 wide, 20 padding each side, three 40s and two gaps of 10: 120 left over.
        #expect(xs("Start") == [20, 70, 120])
        #expect(xs("Center") == [80, 130, 180])
        #expect(xs("End") == [140, 190, 240])
        #expect(xs("Space Between") == [20, 130, 240])
        #expect(xs("Space Evenly") == [50, 130, 210])
    }

    @Test func wrappingMeasuresTheConstrainedRowsBeforeDistributingTheirParent() {
        var flow = box(0, 0, [.layout: .text("Wrap"), .axis: .text("Horizontal"),
                              .widthMode: .text("Auto"), .heightMode: .text("Auto"),
                              .spacing: .number(10), .alignment: .text("Center"), .distribution: .text("Center")])
        flow.children = [box(40, 20), box(600, 500, [.absolute: .bool(true)]), box(50, 40), box(70, 30)]
        var stack = box(100, 200, [.layout: .text("Stack"), .distribution: .text("Center")])
        stack.children = [flow, box(100, 20)]
        let laid = ResolvedLayer(stack).laidOut()
        let rows = laid.children[0]
        #expect(rows.size == Size2(width: 100, height: 80))
        #expect(rows.origin.y == 50)
        #expect(rows.children[0].origin == Point2(x: 0, y: 10))
        #expect(rows.children[2].origin == Point2(x: 50, y: 0))
        #expect(rows.children[3].origin == Point2(x: 15, y: 50))
        #expect(laid.children[1].origin.y == 130)
    }

    @Test func wrapMatchesTheOrigamiGalleryRows() {
        // Loop_Index: six 150 cards in a 375×667 wrap with 20 padding on three sides.
        var cards = box(375, 667, [.layout: .text("Wrap"), .axis: .text("Horizontal"), .spacing: .number(20),
                                    .paddingLeft: .number(20), .paddingRight: .number(20),
                                    .paddingTop: .number(0), .paddingBottom: .number(20),
                                    .alignment: .text("Center"), .distribution: .text("Center")])
        cards.children = (0..<6).map { _ in box(150, 150) }
        let laidCards = ResolvedLayer(cards).laidOut()
        #expect(laidCards.children.map(\.origin) == [
            Point2(x: 27.5, y: 78.5), Point2(x: 197.5, y: 78.5),
            Point2(x: 27.5, y: 248.5), Point2(x: 197.5, y: 248.5),
            Point2(x: 27.5, y: 418.5), Point2(x: 197.5, y: 418.5),
        ])

        // Navigation_Grid: four 140 tiles in a 375-wide wrap, padding top 20, sides 10,
        // bottom 30; rows centered, children aligned to the top of each row.
        var grid = box(375, 323.5, [.layout: .text("Wrap"), .axis: .text("Horizontal"), .spacing: .number(20),
                                     .paddingTop: .number(20), .paddingRight: .number(10), .paddingBottom: .number(30),
                                     .paddingLeft: .number(10), .alignment: .text("Start"), .distribution: .text("Center")])
        grid.children = (0..<4).map { _ in box(140, 140) }
        let laidGrid = ResolvedLayer(grid).laidOut()
        #expect(laidGrid.children.map(\.origin) == [
            Point2(x: 37.5, y: 20), Point2(x: 197.5, y: 20),
            Point2(x: 37.5, y: 180), Point2(x: 197.5, y: 180),
        ])
        // Its intrinsic height adds both paddings, both rows and the row gap.
        grid.set(.heightMode, .text("Auto"))
        #expect(ResolvedLayer(grid).laidOut().size == Size2(width: 375, height: 350))
    }

    @Test func wrapFitsAnAutoWidthIntoTheVerticalStackItSitsIn() {
        // Logic_Math: three 100 options, 20 apart with 20 side padding, in a wrap whose
        // Auto width (380) is wider than its 375 parent, so it takes 375 and wraps 2 + 1.
        var wrap = box(0, 0, [.layout: .text("Wrap"), .axis: .text("Horizontal"),
                              .widthMode: .text("Auto"), .heightMode: .text("Grow"), .spacing: .number(20),
                              .paddingLeft: .number(20), .paddingRight: .number(20),
                              .alignment: .text("Center"), .distribution: .text("Center")])
        wrap.children = (0..<3).map { _ in box(100, 100) }
        var stack = box(375, 400, [.layout: .text("Stack"), .axis: .text("Vertical"), .alignment: .text("Center")])
        stack.children = [wrap]
        let laid = ResolvedLayer(stack).laidOut().children[0]
        #expect(laid.size == Size2(width: 375, height: 400))
        #expect(laid.children.map(\.origin) == [
            Point2(x: 77.5, y: 90), Point2(x: 197.5, y: 90), Point2(x: 137.5, y: 210),
        ])
    }

    @Test func wrapSpacesAndAlignsEachRowByItsOwnWidthAndHeight() {
        // Rows are [40, 40, 40] and [200]; the first row is 40 tall, the second 60.
        // Space Evenly spreads each row's own leftover space; Center aligns rows and items.
        var flow = box(300, 200, [.layout: .text("Wrap"), .axis: .text("Horizontal"), .spacing: .number(0),
                                  .alignment: .text("Center"), .distribution: .text("Space Evenly")])
        flow.children = [box(40, 20), box(40, 40), box(40, 20), box(200, 60)]
        let laid = ResolvedLayer(flow).laidOut()
        #expect(laid.children.map(\.origin) == [
            Point2(x: 45, y: 60), Point2(x: 130, y: 50), Point2(x: 215, y: 60), Point2(x: 50, y: 90),
        ])

        // Overflow falls back to the start rather than pushing content out the front.
        var tight = box(100, 100, [.layout: .text("Wrap"), .axis: .text("Horizontal"),
                                   .distribution: .text("Space Evenly")])
        tight.children = [box(150, 20)]
        #expect(ResolvedLayer(tight).laidOut().children[0].origin == .zero)

        // A single item on an evenly spaced row sits in the middle.
        var single = box(300, 100, [.layout: .text("Wrap"), .axis: .text("Horizontal"),
                                    .distribution: .text("Space Evenly")])
        single.children = [box(40, 20)]
        #expect(ResolvedLayer(single).laidOut().children[0].origin == Point2(x: 130, y: 0))
    }

    @Test func wrapGrowsChildrenAcrossTheirRowAndRemeasuresTheirHeight() {
        // A Grow child shares what its row has left after fixed widths, margins and gaps.
        var flow = box(300, 100, [.layout: .text("Wrap"), .axis: .text("Horizontal"), .spacing: .number(10),
                                  .paddingLeft: .number(10), .paddingRight: .number(10),
                                  .alignment: .text("Center"), .distribution: .text("Center")])
        flow.children = [box(100, 40), box(40, 60, [.widthMode: .text("Grow")]), box(100, 30)]
        let laid = ResolvedLayer(flow).laidOut()
        #expect(laid.children.map(\.origin) == [Point2(x: 10, y: 30), Point2(x: 120, y: 20), Point2(x: 190, y: 35)])
        #expect(laid.children[1].size == Size2(width: 60, height: 60))

        // A growing nested wrap gets narrower than it wanted, so it wraps to two rows and
        // the outer row grows to hold its real height instead of its first wish.
        var inner = box(200, 0, [.layout: .text("Wrap"), .axis: .text("Horizontal"),
                                 .widthMode: .text("Grow"), .heightMode: .text("Auto"), .spacing: .number(10)])
        inner.children = [box(60, 20), box(60, 30)]
        var outer = box(200, 100, [.layout: .text("Wrap"), .axis: .text("Horizontal"), .alignment: .text("Center")])
        outer.children = [box(100, 20), inner]
        let nested = ResolvedLayer(outer).laidOut()
        #expect(nested.children[0].origin == Point2(x: 0, y: 40))
        #expect(nested.children[1].origin == Point2(x: 100, y: 20))
        #expect(nested.children[1].size == Size2(width: 100, height: 60))

        // A Grow height stretches to the row's tallest fixed child.
        var stretch = box(200, 100, [.layout: .text("Wrap"), .axis: .text("Horizontal"), .alignment: .text("Center")])
        stretch.children = [box(100, 20), box(50, 10, [.heightMode: .text("Grow")])]
        let stretched = ResolvedLayer(stretch).laidOut()
        #expect(stretched.children[1].size == Size2(width: 50, height: 20))
        #expect(stretched.children[1].origin == Point2(x: 100, y: 40))
    }

    @Test func wrapLeavesOutAbsoluteAndHiddenChildren() {
        var flow = box(200, 100, [.layout: .text("Wrap"), .axis: .text("Horizontal"), .spacing: .number(10)])
        flow.children = [
            box(80, 20), box(500, 500, [.absolute: .bool(true)]), box(80, 20),
            box(80, 20, [.visible: .bool(false)]), box(80, 20),
        ]
        let laid = ResolvedLayer(flow).laidOut()
        #expect(laid.children.count == 4)
        #expect(laid.children[1].size == Size2(width: 500, height: 500))
        #expect(laid.children[1].origin == .zero)
        #expect(laid.children[2].origin == Point2(x: 90, y: 0))
        #expect(laid.children[3].origin == Point2(x: 0, y: 30))
    }

    @Test func verticalWrapFillsColumnsDownTheHeight() {
        // Three 100-tall children in a 300-tall wrap: two fit in the first column, the
        // third starts a new one to the right. Center aligns each child across its column.
        var columns = box(100, 300, [.layout: .text("Wrap"), .axis: .text("Vertical"), .spacing: .number(10),
                                     .alignment: .text("Center")])
        columns.children = [box(40, 100), box(30, 100), box(50, 100)]
        let laid = ResolvedLayer(columns).laidOut()
        #expect(laid.children.map(\.origin) == [Point2(x: 0, y: 0), Point2(x: 5, y: 110), Point2(x: 50, y: 0)])

        // With Auto height nothing constrains it, so all three stack in one column; both
        // paddings and both gaps count towards the intrinsic size.
        var fitted = box(0, 0, [.layout: .text("Wrap"), .axis: .text("Vertical"),
                                .widthMode: .text("Auto"), .heightMode: .text("Auto"), .spacing: .number(10),
                                .paddingTop: .number(7), .paddingBottom: .number(9),
                                .paddingLeft: .number(5), .paddingRight: .number(5)])
        fitted.children = [box(40, 100), box(30, 100), box(50, 100)]
        let tall = ResolvedLayer(fitted).laidOut()
        #expect(tall.size == Size2(width: 60, height: 336))
        #expect(tall.children.map(\.origin) == [Point2(x: 5, y: 7), Point2(x: 5, y: 117), Point2(x: 5, y: 227)])
    }

    @Test func aChildThatGrowsTakesTheSpaceBeforeDistributionDoes() {
        var stack = Layer.new(.stack)
        stack.set(.axis, .text("Horizontal"))
        stack.set(.size, .size(Size2(width: 300, height: 100)))
        stack.set(.distribution, .text("End"))
        stack.children = [box(40, 20), box(40, 20, [.widthMode: .text("Grow")]), box(40, 20)]
        let laid = ResolvedLayer(Layer(kind: .screen, children: [stack])).laidOut().children[0]
        #expect(laid.children.map(\.position.x) == [0, 40, 260])
        #expect(laid.children[1].size.width == 220)
    }

    @Test func paddingIsSetForEachDirection() {
        let laid = row([.paddingHorizontal: .number(30), .paddingVertical: .number(8), .alignment: .text("End")])
        #expect(laid.children[0].position == Point2(x: 30, y: 100 - 8 - 20))

        // A stack that fits its content adds both paddings.
        var stack = Layer.new(.stack)
        stack.set(.paddingHorizontal, .number(30))
        stack.set(.paddingVertical, .number(8))
        stack.set(.widthMode, .text("Auto"))
        stack.set(.heightMode, .text("Auto"))
        stack.children = [box(40, 20), box(60, 20)]
        let fitted = ResolvedLayer(Layer(kind: .screen, children: [stack])).laidOut().children[0]
        #expect(fitted.size == Size2(width: 60 + 60, height: 40 + 16))

        var grid = Layer.new(.grid)
        grid.set(.size, .size(Size2(width: 220, height: 10)))
        grid.set(.paddingHorizontal, .number(10))
        grid.set(.paddingVertical, .number(4))
        grid.set(.heightMode, .text("Auto"))
        grid.children = (0..<4).map { _ in box(100, 30, [.widthMode: .text("Grow")]) }
        let cells = ResolvedLayer(Layer(kind: .screen, children: [grid])).laidOut().children[0]
        #expect(cells.children.map(\.position) == [
            Point2(x: 10, y: 4), Point2(x: 110, y: 4), Point2(x: 10, y: 34), Point2(x: 110, y: 34),
        ])
        #expect(cells.size.height == 68)
    }

    // MARK: Scroll view

    /// A scroll view 200 tall holding five 100-tall rows, and its patch.
    func scrolling(axis: String = "Vertical", page: Double = 0) -> (Runtime, list: LayerID, patch: NodeID, rows: [LayerID]) {
        var list = Layer.new(.scrollView, name: "List")
        list.set(.axis, .text(axis))
        list.set(.size, .size(Size2(width: 200, height: 200)))
        list.set(.pageSize, .number(page))
        list.children = (0..<5).map { _ in box(100, 100) }
        let document = Document(screen: Layer(kind: .screen, children: [list]))
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        return (runtime, list.id, document.graph.viewNode(layer: list.id)!.id, list.children.map(\.id))
    }

    func drag(_ runtime: Runtime, from: Point2, to: Point2) {
        runtime.send(.touchDown(from))
        runtime.tick(dt: 1 / 60)
        for step in 1...6 {
            let t = Double(step) / 6
            runtime.send(.touchMoved(Point2(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)))
            runtime.tick(dt: 1 / 60)
        }
        runtime.send(.touchUp(to))
        runtime.tick(dt: 1 / 60)
    }

    @Test func aScrollViewMovesItsContentAndReportsTheOffset() {
        let (runtime, list, patch, rows) = scrolling()
        func offset() -> Double { runtime.outputValue(PortRef(node: patch, port: "offset"))!.numberValue }
        #expect(runtime.resolved.find(list)?.contentLength == 500)
        #expect(offset() == 0)

        runtime.send(.touchDown(Point2(x: 50, y: 150)))
        runtime.tick(dt: 1 / 60)
        runtime.send(.touchMoved(Point2(x: 50, y: 90)))
        runtime.tick(dt: 1 / 60)
        // It follows from where the finger left the slop, ten points on: nothing jumps.
        #expect(offset() == -50)
        #expect(runtime.outputValue(PortRef(node: patch, port: "dragging")) == .bool(true))
        // The rows moved; the scroll view did not.
        #expect(runtime.resolved.find(rows[0])?.position.y == -50)
        #expect(runtime.resolved.find(rows[1])?.position.y == 50)
        #expect(runtime.resolved.find(list)?.position == .zero)
        runtime.send(.touchUp(Point2(x: 50, y: 90)))

        // However hard it is flung it stops where the content ends: 200 − 500.
        for _ in 0..<5 { drag(runtime, from: Point2(x: 50, y: 190), to: Point2(x: 50, y: 10)) }
        runtime.advance(seconds: 6)
        #expect(abs(offset() + 300) < 1e-6)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func contentThatFitsDoesNotScroll() {
        var list = Layer.new(.scrollView)
        list.set(.size, .size(Size2(width: 200, height: 400)))
        list.children = [box(100, 100)]
        let document = Document(screen: Layer(kind: .screen, children: [list]))
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        drag(runtime, from: Point2(x: 50, y: 300), to: Point2(x: 50, y: 100))
        runtime.advance(seconds: 3)
        let patch = document.graph.viewNode(layer: list.id)!.id
        #expect(runtime.outputValue(PortRef(node: patch, port: "offset")) == .number(0))
    }

    @Test func aHorizontalScrollViewWithAPageSizeStopsOnPages() {
        let (runtime, _, patch, rows) = scrolling(axis: "Horizontal", page: 100)
        func offset() -> Double { runtime.outputValue(PortRef(node: patch, port: "offset"))!.numberValue }
        drag(runtime, from: Point2(x: 180, y: 50), to: Point2(x: 110, y: 50))
        runtime.advance(seconds: 3)
        // The flick carries it on, and it comes to rest on a whole page.
        #expect(offset() < 0 && offset() >= -300)
        #expect(offset().truncatingRemainder(dividingBy: 100) == 0)
        #expect(runtime.resolved.find(rows[0])?.position.x == offset())
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func aDeepNestOfStacksThatFitTheirContentIsSizedFromTheInsideOut() {
        // Each level fits what is in it: a box it places, one placed by nobody (absolute),
        // and the next level. Every stack's wanted size is asked once a layout, however
        // deep, and children past one that is left out of the flow are still found.
        let depth = 120
        var level = box(10, 10)
        for index in 0..<depth {
            var stack = Layer.new(.stack)
            stack.set(.axis, .text(index % 2 == 0 ? "Vertical" : "Horizontal"))
            stack.set(.widthMode, .text("Auto"))
            stack.set(.heightMode, .text("Auto"))
            stack.set(.paddingHorizontal, .number(1))
            stack.set(.paddingVertical, .number(1))
            stack.set(.spacing, .number(0))
            stack.children = [box(500, 500, [.absolute: .bool(true)]), level, box(2, 2)]
            level = stack
        }
        let clock = ContinuousClock()
        var laid = ResolvedLayer(Layer(kind: .screen, children: [level])).laidOut().children[0]
        let elapsed = clock.measure { _ = ResolvedLayer(Layer(kind: .screen, children: [level])).laidOut() }
        #expect(elapsed < .seconds(2))
        // Working outwards by hand: a level adds its box (2) along its axis, takes the larger
        // across, and a point of padding on each side.
        var size = Size2(width: 10, height: 10)
        var sizes: [Size2] = []
        for index in 0..<depth {
            size = index % 2 == 0
                ? Size2(width: max(size.width, 2) + 2, height: size.height + 2 + 2)
                : Size2(width: size.width + 2 + 2, height: max(size.height, 2) + 2)
            sizes.append(size)
        }
        for expected in sizes.reversed() {
            #expect(laid.size == expected)
            #expect(laid.children[0].size == Size2(width: 500, height: 500))
            laid = laid.children[1]
        }
        #expect(laid.size == Size2(width: 10, height: 10))
    }

    @Test func aPlainStacksPatchHasNoScrolling() {
        var stack = Layer.new(.stack)
        stack.set(.size, .size(Size2(width: 200, height: 200)))
        stack.children = (0..<5).map { _ in box(100, 100) }
        let document = Document(screen: Layer(kind: .screen, children: [stack]))
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        drag(runtime, from: Point2(x: 50, y: 190), to: Point2(x: 50, y: 10))
        #expect(runtime.resolved.find(stack.children[0].id)?.position.y == 0)
    }
}
