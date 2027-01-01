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
        // Origami positions it at 57.499999999999986 in the mask's parent, which it keeps
        // for the same reason; Tango's mask group holds it at −5.0000000000000142, where
        // the float −5 would move it, so it keeps the position it was given.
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
        #expect(inner.origin == Point2(x: -5.0000000000000142, y: -4.9999999999999716))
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
}
