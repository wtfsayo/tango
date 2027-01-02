import Testing
import PaperModel
@testable import PaperEngine

/// Origami lays every layer out through Yoga, which holds lengths as 32-bit floats, and
/// copies Yoga's frame back over the configured doubles unless Origami's `FloatsEqual`
/// cannot tell them apart (RenderStateBuilder.cpp `copyLayoutFromYoga`). Imported layers
/// are laid out to the same values; native Tango layers keep their doubles.
@Suite struct OrigamiYogaPrecisionTests {
    private func view(_ size: Size2, _ extra: [LayerProperty: Value] = [:], origami: Bool) -> Layer {
        var layer = Layer(kind: .view, properties: [.size: .size(size)].merging(extra) { _, new in new })
        layer.origamiTransform = origami
        return layer
    }

    private func laid(_ layer: Layer) -> ResolvedLayer {
        ResolvedLayer(Layer(kind: .screen, children: [layer])).laidOut().children[0]
    }

    @Test(arguments: [true, false])
    func freeChildPositionIsYogasFloat(origami: Bool) {
        // Navigation_Vertical Page, frame 40: the Scroll patch puts the absolute Scroll View
        // at y −551.65986633300781; Origami draws it at the float −551.65985107421875.
        var bounds = view(Size2(width: 375, height: 667), [.layout: .text("Stack"), .axis: .text("Vertical")], origami: origami)
        bounds.children = [view(Size2(width: 335, height: 1892), [
            .absolute: .bool(true), .position: .point(Point2(x: 20, y: -551.65986633300781)),
        ], origami: origami)]
        let scroll = laid(bounds).children[0]
        #expect(scroll.origin == Point2(x: 20, y: origami ? -551.65985107421875 : -551.65986633300781))
    }

    @Test(arguments: [true, false])
    func sizeIsYogasFloatAndChildrenAnchorOnIt(origami: Bool) {
        // Loop_Expand, frame 54: the expanding Fullscreen is driven to 374.00000055999988 by
        // 664.70222350897745 and Origami keeps Yoga's 374 by 664.70220947265625, so the
        // centered Card inside it sits at (112, 257.35110473632812).
        let center: [LayerProperty: Value] = [.anchor: .point(Point2(x: 0.5, y: 0.5))]
        var page = view(Size2(width: 375, height: 667), origami: origami)
        var fullscreen = view(Size2(width: 374.00000055999988, height: 664.70222350897745), center, origami: origami)
        fullscreen.children = [view(Size2(width: 150, height: 150), center, origami: origami)]
        page.children = [fullscreen]
        let laidFullscreen = laid(page).children[0]
        let card = laidFullscreen.children[0]
        if origami {
            #expect(laidFullscreen.size == Size2(width: 374, height: 664.70220947265625))
            #expect(card.origin == Point2(x: 112, y: 257.35110473632812))
        } else {
            #expect(laidFullscreen.size == Size2(width: 374.00000055999988, height: 664.70222350897745))
            #expect(card.origin == Point2(x: 112.00000027999994, y: 257.35111175448873))
        }
    }

    @Test func pairOrigamiCannotTellFromItsFloatsKeepsItsDoubles() {
        // Layer_Dial's InnerDial, masked by the Dial: 200.00000000000003 is within FloatsEqual
        // of Yoga's 200, so Origami never writes the float back and draws the stored width.
        // The mask wrapper expands to the parent. Rounding the local offset to
        // −5 first would put the dial at exactly 57.5 instead of the authored origin.
        var dialMask = view(Size2(width: 190, height: 190), [.position: .point(Point2(x: 62.5, y: 188.5))], origami: true)
        dialMask.maskGroup = true
        dialMask.children = [
            view(Size2(width: 190, height: 190), origami: true),
            view(Size2(width: 200.00000000000003, height: 200), [
                .position: .point(Point2(x: -5.0000000000000142, y: -4.9999999999999716)),
            ], origami: true),
        ]
        let inner = laid(dialMask).children[1]
        #expect(inner.size == Size2(width: 200.00000000000003, height: 200))
        #expect(inner.origin == Point2(x: 57.499999999999986, y: 183.50000000000003))
    }

    @Test func evenlySpacedGrowChildrenShareTheRemainderAfterFlexing() {
        var stack = view(Size2(width: 100, height: 220), [
            .layout: .text("Stack"), .axis: .text("Vertical"), .distribution: .text("Space Evenly"),
            .heightMode: .text("Fixed"), .spacing: .number(0),
        ], origami: true)
        stack.children = [0.0, 60.0, 0.0].map { padding in
            view(.zero, [
                .layout: .text("Stack"), .heightMode: .text("Grow"),
                .paddingTop: .number(padding), .paddingBottom: .number(padding),
            ], origami: true)
        }
        // Of the 100 points available, the three rounded growth deltas consume
        // 99.99998474121094. Yoga splits the rest across four gaps.
        let children = laid(stack).children
        #expect(children[2].origin.y == 0.000003814697265625)
        #expect(children[1].origin.y == 33.33333969116211)
        #expect(children[0].origin.y == 186.6666717529297)
    }

    @Test(arguments: [true, false])
    func arrangedChildOriginIsYogasFloat(origami: Bool) {
        // Yoga places a stack's child at its padding as a float: 0.1 becomes 0.100000001490116.
        var stack = view(Size2(width: 100, height: 100), [
            .layout: .text("Stack"), .axis: .text("Vertical"), .alignment: .text("Start"), .paddingTop: .number(0.1),
        ], origami: origami)
        stack.children = [view(Size2(width: 10, height: 10), origami: origami)]
        let child = laid(stack).children[0]
        #expect(child.origin == Point2(x: 0, y: origami ? Double(Float(0.1)) : 0.1))
    }

    @Test(arguments: [
        // Layer_List, frame 58: the first Cell collapses through 63.36, Yoga's
        // 63.36000061035156, and the 567 Frame less the float sum halves to 86.82000732421875
        // where the doubles give 86.82 (the float 86.81999969482422).
        ([63.36, 66, 66, 66, 66, 66], 393.3599853515625, 86.82000732421875),
        // Frame 124: 42.239999 is Yoga's 42.23999786376953; 198 plus that float ties and
        // rounds to even, where the sum of doubles rounds up to 240.24000549316406.
        ([0, 0, 42.239999, 66, 66, 66], 240.239990234375, 163.3800048828125),
    ])
    func stackSumsAndCentersInYogasFloats(cells: [Double], height: Double, top: Double) {
        // Layer_List: a Frame centers an Auto-high Group of six Cells. Yoga sums the
        // Cells' float heights in layout order (the last Cell first), and the Frame's free
        // space is its 567 less that float, halved.
        func frame(origami: Bool) -> ResolvedLayer {
            var group = view(Size2(width: 315, height: 0), [
                .layout: .text("Stack"), .axis: .text("Vertical"), .heightMode: .text("Auto"),
            ], origami: origami)
            group.children = cells.map { view(Size2(width: 315, height: $0), origami: origami) }
            var frame = view(Size2(width: 315, height: 567), [
                .layout: .text("Stack"), .axis: .text("Vertical"), .distribution: .text("Center"),
            ], origami: origami)
            frame.children = [group]
            return laid(frame).children[0]
        }
        let imported = frame(origami: true)
        #expect(imported.size.height == height)
        #expect(imported.origin.y == top)

        // A native stack keeps adding its doubles.
        let native = frame(origami: false)
        #expect(native.size.height == native.children.map(\.size.height).reduce(0, +))
        #expect(native.origin.y == (567 - native.size.height) / 2)
    }

    @Test(arguments: [true, false])
    func stretchedCellUsesTheSameMarginForItsOriginAndWidth(origami: Bool) {
        // Loop_Delay, frame 23. The incoming patch retains the double.
        let left = -76.87028152339414
        var stack = view(Size2(width: 315, height: 600), [
            .layout: .text("Stack"), .axis: .text("Vertical"),
        ], origami: origami)
        stack.children = [view(Size2(width: 100, height: 126.75), [
            .widthMode: .text("Grow"), .margin: .array([.number(0), .number(0), .number(0), .number(left)]),
        ], origami: origami)]
        let cell = laid(stack).children[0]
        #expect(cell.origin.x == (origami ? -76.87028503417969 : left))
        #expect(cell.size.width == (origami ? 391.87030029296875 : 315 - left))
    }

    @Test(arguments: [true, false])
    func rowPlacesChildrenAcrossAsYogaAligns(origami: Bool) {
        // Layer_List's Cell at frame 96, collapsed to 30.50666618347168: a row aligned End
        // holds a Grow-high Group with 25 top and bottom margins and a 40 Switch with 12.
        // Origami stretches the Group (YGAlignStretch), so Yoga keeps it at its 25 margin
        // with no height left rather than ending it; it ends the Switch in floats, at
        // −21.493331909179688 where the exact end is −21.49333381652832.
        let height = 30.50666618347168
        var cell = view(Size2(width: 315, height: height), [
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("End"), .spacing: .number(20),
            .paddingLeft: .number(20), .paddingRight: .number(20),
        ], origami: origami)
        cell.children = [
            view(Size2(width: 164, height: 44), [
                .widthMode: .text("Grow"), .heightMode: .text("Grow"),
                .margin: .array([.number(25), .number(10), .number(25), .number(0)]),
            ], origami: origami),
            view(Size2(width: 40, height: 40), [
                .margin: .array([.number(12), .number(0), .number(12), .number(0)]),
            ], origami: origami),
        ]
        let children = laid(cell).children
        #expect(children[0].size.height == 0)
        #expect(children[0].origin.y == (origami ? 25 : height - 25))
        #expect(children[1].origin.y == (origami ? -21.493331909179688 : height - 52))
    }

    @Test(arguments: [true, false])
    func stackIsNeverNarrowerThanItsPadding(origami: Bool) {
        // Layer_Swipe Menu, frame 65: the swipe cables Actions (a row with 12 right and 30
        // top and bottom padding) to 0.2715. Yoga's flex basis and boundAxis keep it at its
        // 12 of padding, so the growing Title takes 303 and the two 42 buttons, ended in no
        // inner room, sit at −42 and −96. Native Tango keeps the cabled width.
        var cell = view(Size2(width: 315, height: 102), [.layout: .text("Stack"), .axis: .text("Horizontal")], origami: origami)
        var actions = view(Size2(width: 0.2715, height: 102), [
            .layout: .text("Stack"), .axis: .text("Horizontal"), .distribution: .text("End"), .spacing: .number(12),
            .paddingTop: .number(30), .paddingRight: .number(12), .paddingBottom: .number(30), .paddingLeft: .number(0),
        ], origami: origami)
        actions.children = [view(Size2(width: 42, height: 42), origami: origami), view(Size2(width: 42, height: 42), origami: origami)]
        cell.children = [actions, view(Size2(width: 0, height: 102), [.widthMode: .text("Grow")], origami: origami)]
        let children = laid(cell).children
        let (placedActions, title) = (children[0], children[1])
        if origami {
            #expect(placedActions.size == Size2(width: 12, height: 102))
            #expect(placedActions.origin == Point2(x: 303, y: 0))
            #expect(title.size.width == 303)
            #expect(placedActions.children.map(\.origin) == [Point2(x: -42, y: 30), Point2(x: -96, y: 30)])
        } else {
            #expect(placedActions.size.width == 0.2715)
            #expect(title.size.width == 315 - 0.2715)
        }

        // Frame 11: Actions cabled to 117.41509, Yoga's 117.41509246826172. The Title's
        // share is the float 315 less that, a tie that rounds to even.
        if origami {
            var wide = actions
            wide.set(.size, .size(Size2(width: 117.41509, height: 102)))
            cell.children[0] = wide
            #expect(laid(cell).children[1].size.width == 197.58489990234375)
        }
    }
}
