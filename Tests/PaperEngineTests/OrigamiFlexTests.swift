import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Imported Origami stacks and wraps follow Yoga's cross-axis sizing: a child growing
/// across the axis stretches to the container instead of setting an Auto container's
/// cross size over a fixed sibling. Native Tango layers keep their own sizing.
@Suite struct OrigamiFlexTests {
    private func box(
        _ width: Double, _ height: Double, _ extra: [LayerProperty: Value] = [:], origami: Bool = true
    ) -> Layer {
        var layer = Layer(
            kind: .view,
            properties: [.size: .size(Size2(width: width, height: height))].merging(extra) { _, new in new }
        )
        if origami { layer.origamiTransform = true }
        return layer
    }

    private func laid(
        _ layer: Layer, overrides: [LayerID: [LayerProperty: Value]] = [:]
    ) -> ResolvedLayer {
        ResolvedLayer(Layer(kind: .screen, children: [layer]), overrides: overrides).laidOut().children[0]
    }

    @Test func importedStackSizesAutoHeightByItsFixedChildNotACrossGrowChild() {
        // Loop_Choose's List Cell: a horizontal stack 315 wide, Auto high, with a
        // height-Grow item (authored 100, 6 top and bottom margin) and a fixed 70 item.
        // The growing item stretches to 70 − 12 = 58; it does not make the cell 112 high.
        var cell = Layer(kind: .view, properties: [
            .layout: .text("Stack"), .axis: .text("Horizontal"), .spacing: .number(12),
            .size: .size(Size2(width: 315, height: 0)),
            .widthMode: .text("Fixed"), .heightMode: .text("Auto"),
            .alignment: .text("Start"),
        ])
        cell.origamiTransform = true
        cell.children = [
            box(100, 100, [
                .widthMode: .text("Grow"), .heightMode: .text("Grow"),
                .margin: .array([.number(6), .number(0), .number(6), .number(0)]),
            ]),
            box(70, 70),
        ]
        let laidCell = laid(cell)
        #expect(laidCell.size == Size2(width: 315, height: 70))
        let grow = laidCell.children[0]
        let fixed = laidCell.children[1]
        #expect(grow.size == Size2(width: 233, height: 58))
        #expect(grow.origin == Point2(x: 82, y: 6))
        #expect(fixed.size == Size2(width: 70, height: 70))
        #expect(fixed.origin == .zero)
    }

    @Test func importedWrapSizesAutoHeightByItsFixedChildNotACrossGrowChild() {
        // The same sizing across a wrap row: the fixed 70 item sets the Auto row height,
        // and the height-Grow item stretches into what remains after its margins.
        var wrap = Layer(kind: .view, properties: [
            .layout: .text("Wrap"), .axis: .text("Horizontal"), .spacing: .number(0),
            .size: .size(Size2(width: 300, height: 0)),
            .widthMode: .text("Fixed"), .heightMode: .text("Auto"),
            .alignment: .text("Start"),
        ])
        wrap.origamiTransform = true
        wrap.children = [
            box(100, 100, [
                .widthMode: .text("Fixed"), .heightMode: .text("Grow"),
                .margin: .array([.number(6), .number(0), .number(6), .number(0)]),
            ]),
            box(70, 70),
        ]
        let laidWrap = laid(wrap)
        #expect(laidWrap.size == Size2(width: 300, height: 70))
        let grow = laidWrap.children[0]
        let fixed = laidWrap.children[1]
        #expect(grow.size == Size2(width: 100, height: 58))
        #expect(grow.origin == Point2(x: 70, y: 6))
        #expect(fixed.size == Size2(width: 70, height: 70))
        #expect(fixed.origin == .zero)
    }

    @Test func stretchedStacksSizeAnAutoRowFromContentAndPadding() {
        let stack: [LayerProperty: Value] = [
            .layout: .text("Stack"), .axis: .text("Horizontal"), .heightMode: .text("Grow"),
        ]
        var row = box(315, 224, [.layout: .text("Stack"), .axis: .text("Horizontal"), .heightMode: .text("Auto")])
        let title = box(194, 112, stack)
        var actions = box(121, 40, stack)
        actions.set(.paddingTop, .number(30))
        actions.set(.paddingBottom, .number(30))
        actions.children = [box(42, 42), box(42, 42)]
        row.children = [title, actions]
        let result = laid(row)
        #expect(result.size.height == 102)
        #expect(result.children.map(\.size.height) == [102, 102])
        #expect(result.children[1].children[0].origin.y == 30)
    }

    @Test func importedContainerWithOnlyCrossGrowChildrenKeepsTheirWantedCrossSize() {
        // An Auto-width, Fixed-height column whose only child grows across it. With no
        // fixed sibling to size the column, the child's wanted width still sets it.
        var column = Layer(kind: .view, properties: [
            .layout: .text("Stack"), .axis: .text("Vertical"),
            .size: .size(Size2(width: 0, height: 100)),
            .widthMode: .text("Auto"), .heightMode: .text("Fixed"),
        ])
        column.origamiTransform = true
        column.children = [box(102, 50, [.widthMode: .text("Grow"), .heightMode: .text("Grow")])]
        let laidColumn = laid(column)
        #expect(laidColumn.size.width == 102)
        #expect(laidColumn.children[0].size.width == 102)

        // The wrap counterpart likewise keeps an all-growing row's authored height.
        var wrap = Layer(kind: .view, properties: [
            .layout: .text("Wrap"), .axis: .text("Horizontal"),
            .size: .size(Size2(width: 300, height: 0)),
            .widthMode: .text("Fixed"), .heightMode: .text("Auto"),
        ])
        wrap.origamiTransform = true
        wrap.children = [
            box(100, 100, [
                .heightMode: .text("Grow"),
                .margin: .array([.number(6), .number(0), .number(6), .number(0)]),
            ]),
        ]
        let laidWrap = laid(wrap)
        #expect(laidWrap.size.height == 112)
        #expect(laidWrap.children[0].size.height == 100)
    }

    @Test func importedAbsoluteGrowHeightIsAppliedAfterChildLayout() {
        var frame = box(320, 576, [.layout: .text("Stack"), .axis: .text("Vertical")])
        var card = box(0, 0, [
            .widthMode: .text("Auto"), .heightMode: .text("Grow"), .absolute: .bool(true),
            .layout: .text("Stack"), .axis: .text("Vertical"),
        ])
        card.children = [box(102, 581, [.widthMode: .text("Grow"), .heightMode: .text("Grow")])]
        frame.children = [card]
        let grown = laid(frame).children[0]
        #expect(grown.size == Size2(width: 320, height: 576))
        #expect(grown.children[0].size == Size2(width: 320, height: 0))

        card.set(.widthMode, .text("Fixed"))
        card.set(.size, .size(Size2(width: 102, height: 581)))
        frame.children = [card]
        let fixed = laid(frame).children[0]
        #expect(fixed.size == Size2(width: 102, height: 576))
        #expect(fixed.children[0].size == Size2(width: 102, height: 581))
    }

    @Test func nestedAbsoluteGrowUsesFinalHeightButArrangedChildrenKeepMeasuredHeight() {
        var frame = box(160, 210, [.layout: .text("Stack")])
        var overlay = box(160, 90, [
            .layout: .text("Stack"), .axis: .text("Vertical"),
            .absolute: .bool(true), .heightMode: .text("Grow"),
        ])
        overlay.children = [
            box(80, 10, [.heightMode: .text("Grow")]),
            box(80, 10, [.heightMode: .text("Grow"), .absolute: .bool(true)]),
        ]
        frame.children = [overlay]
        let placed = laid(frame).children[0]
        #expect(placed.children[0].size.height == 90)
        #expect(placed.children[1].size.height == 210)
    }

    @Test func nativeStackStillCountsItsCrossGrowChildWhenSizingAuto() {
        // Native documents keep Tango's own cross-axis sizing: without origamiTransform,
        // the growing child's wanted 100 plus its 12 margin still sets the Auto height.
        var cell = Layer(kind: .view, properties: [
            .layout: .text("Stack"), .axis: .text("Horizontal"), .spacing: .number(12),
            .size: .size(Size2(width: 315, height: 0)),
            .widthMode: .text("Fixed"), .heightMode: .text("Auto"),
            .alignment: .text("Start"),
        ])
        cell.children = [
            box(100, 100, [
                .widthMode: .text("Grow"), .heightMode: .text("Grow"),
                .margin: .array([.number(6), .number(0), .number(6), .number(0)]),
            ], origami: false),
            box(70, 70, origami: false),
        ]
        let laidCell = laid(cell)
        #expect(laidCell.size.height == 112)
        #expect(laidCell.children[0].size.height == 100)
    }

    @Test func importedVerticalStackCentersAutoHeightTextAtItsGrownWidth() {
        // Logic_Sample: the Instruction column is 375×221.67 and centers its SAMPLE
        // text. The text is Auto high and Grow wide, so it measures one line at 375
        // rather than at the cached 0-width height when the column centers it.
        var text = Layer(kind: .text, properties: [
            .text: .text("SAMPLE"), .fontSize: .number(80), .fontWeight: .number(600),
            .fontFamily: .text("SF Pro Rounded"),
            .size: .size(Size2(width: 0, height: 0)),
            .widthMode: .text("Grow"), .heightMode: .text("Auto"),
        ])
        text.origamiTransform = true
        var column = Layer(kind: .view, properties: [
            .layout: .text("Stack"), .axis: .text("Vertical"),
            .size: .size(Size2(width: 375, height: 221.66666666666666)),
            .widthMode: .text("Fixed"), .heightMode: .text("Fixed"),
            .alignment: .text("Center"), .distribution: .text("Center"),
        ])
        column.origamiTransform = true
        column.children = [text]
        let laidColumn = laid(column)
        let height = TextMeasurer.measure(
            "SAMPLE", fontSize: 80, weight: 600, family: "SF Pro Rounded", maxWidth: 375, origami: true
        ).height
        // DTFontLineHeight gives SF Pro Rounded lines 1.25 times its size, as the
        // reference's 100-point SAMPLE is.
        #expect(height == 100)
        let placed = laidColumn.children[0]
        #expect(placed.size == Size2(width: 375, height: height))
        #expect(abs(placed.origin.x) < 1e-6)
        #expect(abs(placed.origin.y - (laidColumn.size.height - height) / 2) < 1e-6)
    }

    @Test func importedAbsoluteGrowChildFillsItsParentOnTheGrowingAxis() {
        // Navigation_Sticky Header: a header 111×86 with Grow width and Fixed height
        // inside a 375-wide stack. The stale zero width a cable brings on the first
        // tick must not win: Grow width is the parent's padding box, margins cleared.
        var parent = Layer(kind: .view, properties: [
            .layout: .text("Stack"), .axis: .text("Vertical"),
            .size: .size(Size2(width: 375, height: 667)),
            .widthMode: .text("Fixed"), .heightMode: .text("Fixed"),
            .paddingLeft: .number(20), .paddingRight: .number(12),
            .paddingTop: .number(24), .paddingBottom: .number(20),
        ])
        parent.origamiTransform = true
        let header = box(111, 86, [
            .widthMode: .text("Grow"), .heightMode: .text("Fixed"),
            .absolute: .bool(true),
            .margin: .array([.number(10), .number(8), .number(10), .number(8)]),
        ])
        parent.children = [header]
        let laidParent = laid(parent, overrides: [
            header.id: [.size: .size(Size2(width: 0, height: 86))],
        ])
        let placed = laidParent.children[0]
        #expect(placed.size == Size2(width: 375, height: 86))
    }

    @Test func maskedFillUsesTheParentWithoutChangingTheMasksStackSlot() {
        var parent = box(140, 100, [
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"),
            .distribution: .text("Start"), .spacing: .number(10), .paddingLeft: .number(15),
        ])
        var group = box(40, 40, origami: false)
        group.maskGroup = true
        let mask = box(40, 40, [.anchor: .point(Point2(x: 0.5, y: 0.5))])
        let fill = box(0, 0, [
            .absolute: .bool(true), .widthMode: .text("Grow"), .heightMode: .text("Grow"),
        ])
        group.children = [mask, fill]
        parent.children = [box(20, 20), group]

        let result = laid(parent)
        let wrapper = result.children[1]
        #expect(wrapper.origin == .zero)
        #expect(wrapper.size == parent.value(.size).sizeValue)
        #expect(wrapper.children[0].origin == Point2(x: 15, y: 30))
        #expect(wrapper.children[0].size == Size2(width: 40, height: 40))
        #expect(wrapper.children[1].origin == .zero)
        #expect(wrapper.children[1].size == Size2(width: 140, height: 100))
        #expect(result.children[0].origin == Point2(x: 65, y: 40))
        let repeated = result.laidOut()
        #expect(repeated.children[0].origin == result.children[0].origin)
        #expect(repeated.children[1].children[0].origin == wrapper.children[0].origin)

        let resized = laid(parent, overrides: [parent.id: [.size: .size(Size2(width: 200, height: 160))]])
        #expect(resized.children[1].children[0].origin == Point2(x: 15, y: 60))
        #expect(resized.children[1].children[1].size == Size2(width: 200, height: 160))
    }

    @Test func lateHeightReanchorsTheMaskAndSizesItsFillWithoutMovingTheSlotTwice() {
        var frame = box(260, 360, [.layout: .text("Stack")])
        var face = box(140, 200, [
            .absolute: .bool(true), .widthMode: .text("Grow"), .heightMode: .text("Grow"),
        ])
        let center = Point2(x: 0.5, y: 0.5)
        var wrapper = box(60, 40, [
            .anchor: .point(center), .position: .point(Point2(x: 4, y: -8)),
        ], origami: false)
        wrapper.maskGroup = true
        wrapper.children = [
            box(60, 40, [.anchor: .point(center)]),
            box(0, 0, [.absolute: .bool(true), .widthMode: .text("Grow"), .heightMode: .text("Grow")]),
        ]
        face.children = [wrapper]
        frame.children = [face]

        var result = laid(frame)
        let group = result.children[0].children[0]
        #expect(group.size == Size2(width: 260, height: 360))
        #expect(group.children[0].origin == Point2(x: 104, y: 152))
        #expect(group.children[1].size == group.size)

        result.overrides[.size] = .size(Size2(width: 180, height: 120))
        let resized = result.laidOut().children[0].children[0]
        #expect(resized.origin == .zero)
        #expect(resized.size == Size2(width: 180, height: 120))
        #expect(resized.children[0].origin == Point2(x: 64, y: 32))
        #expect(resized.children[1].size == resized.size)
    }

    @Test func importedAbsoluteGrowVisualEffectFillsAFreeParent() {
        // An imported Visual Effect is absolute and grows on both axes inside a view
        // with no arrangement. It fills that parent, stale zero size overridden.
        var parent = Layer(kind: .view, properties: [
            .size: .size(Size2(width: 200, height: 100)),
            .widthMode: .text("Fixed"), .heightMode: .text("Fixed"),
            .paddingLeft: .number(10), .paddingRight: .number(10),
        ])
        parent.origamiTransform = true
        let effect = box(0, 0, [
            .widthMode: .text("Grow"), .heightMode: .text("Grow"),
            .absolute: .bool(true), .position: .point(.zero),
        ])
        parent.children = [effect]
        let laidParent = laid(parent, overrides: [
            effect.id: [.size: .size(.zero)],
        ])
        #expect(laidParent.children[0].size == Size2(width: 200, height: 100))
    }

    @Test func importedAbsoluteGrowChildFillsItsWrapParent() {
        var wrap = Layer(kind: .view, properties: [
            .layout: .text("Wrap"), .axis: .text("Horizontal"),
            .size: .size(Size2(width: 300, height: 200)),
            .widthMode: .text("Fixed"), .heightMode: .text("Fixed"),
        ])
        wrap.origamiTransform = true
        let child = box(50, 40, [
            .widthMode: .text("Grow"), .heightMode: .text("Fixed"),
            .absolute: .bool(true),
        ])
        wrap.children = [box(60, 20), child]
        let laidWrap = laid(wrap, overrides: [
            child.id: [.size: .size(Size2(width: 0, height: 40))],
        ])
        #expect(laidWrap.children[1].size == Size2(width: 300, height: 40))
    }

    @Test func importedHeaderInsideAnAbsoluteGrownScrollViewGetsTheScrollViewWidth() {
        // Navigation_Sticky Header: Bounds → absolute Grow-width, Auto-height Scroll
        // View → absolute Grow-width header. The scroll view takes Bounds' width, and
        // the header takes the scroll view's laid-out width, not its stored 2250.
        var bounds = Layer(kind: .view, properties: [
            .layout: .text("Stack"), .axis: .text("Vertical"),
            .size: .size(Size2(width: 375, height: 667)),
            .widthMode: .text("Fixed"), .heightMode: .text("Fixed"),
        ])
        bounds.origamiTransform = true
        var scroll = Layer(kind: .view, properties: [
            .layout: .text("Stack"), .axis: .text("Vertical"),
            .size: .size(Size2(width: 2250, height: 375)),
            .widthMode: .text("Grow"), .heightMode: .text("Auto"),
            .absolute: .bool(true),
            .paddingTop: .number(24), .paddingBottom: .number(20),
        ])
        scroll.origamiTransform = true
        let header = box(111, 86, [
            .widthMode: .text("Grow"), .heightMode: .text("Fixed"),
            .absolute: .bool(true),
        ])
        scroll.children = [box(335, 335), header]
        bounds.children = [scroll]
        let laidBounds = laid(bounds, overrides: [
            scroll.id: [.size: .size(Size2(width: 0, height: 375))],
            header.id: [.size: .size(Size2(width: 0, height: 86))],
        ])
        let placedScroll = laidBounds.children[0]
        #expect(placedScroll.size == Size2(width: 375, height: 335 + 24 + 20))
        #expect(placedScroll.children[1].size == Size2(width: 375, height: 86))
    }

    @Test func absoluteFixedNativeAndScrollContentSizingStayPut() {
        // An imported absolute child with Fixed sizing keeps its stored size.
        var imported = Layer(kind: .view, properties: [
            .layout: .text("Stack"), .axis: .text("Vertical"),
            .size: .size(Size2(width: 375, height: 667)),
            .widthMode: .text("Fixed"), .heightMode: .text("Fixed"),
        ])
        imported.origamiTransform = true
        imported.children = [box(111, 86, [.absolute: .bool(true)])]
        #expect(laid(imported).children[0].size == Size2(width: 111, height: 86))

        // A native absolute Grow child keeps Tango's stored size, not its parent's.
        var native = Layer(kind: .view, properties: [
            .layout: .text("Stack"), .axis: .text("Vertical"),
            .size: .size(Size2(width: 375, height: 667)),
            .widthMode: .text("Fixed"), .heightMode: .text("Fixed"),
        ])
        native.children = [box(111, 86, [
            .widthMode: .text("Grow"), .heightMode: .text("Fixed"), .absolute: .bool(true),
        ], origami: false)]
        #expect(laid(native).children[0].size == Size2(width: 111, height: 86))

        // An absolute Grow overlay does not grow a scroll view's content length.
        var list = Layer(kind: .view, properties: [
            .layout: .text("Stack"), .axis: .text("Vertical"),
            .size: .size(Size2(width: 300, height: 200)),
            .widthMode: .text("Fixed"), .heightMode: .text("Fixed"),
            .scrolls: .bool(true),
        ])
        list.origamiTransform = true
        let overlay = box(0, 0, [
            .widthMode: .text("Grow"), .heightMode: .text("Grow"),
            .absolute: .bool(true),
        ])
        list.children = [box(300, 100), box(300, 100), overlay]
        let laidList = laid(list, overrides: [
            overlay.id: [.size: .size(.zero)],
        ])
        #expect(laidList.contentLength == 200)
        #expect(laidList.children[2].size == Size2(width: 300, height: 200))
    }

    @Test func importedVerticalStackGrowsFromPaddingBasis() {
        // Logic_Sample: three Grow-height columns in a 667-tall stack. Controls has
        // 60 top and bottom padding, so Yoga's flex basis is 120 before free space is
        // split three ways; its 2pt bottom margin also comes out of the free space.
        var stack = Layer(kind: .view, properties: [
            .layout: .text("Stack"), .axis: .text("Vertical"),
            .size: .size(Size2(width: 375, height: 667)),
            .widthMode: .text("Fixed"), .heightMode: .text("Fixed"),
        ])
        stack.origamiTransform = true
        func column(_ name: String, padding: Double = 0, marginBottom: Double = 0) -> Layer {
            var layer = Layer(kind: .view, properties: [
                .layout: .text("Stack"), .axis: .text("Vertical"),
                .size: .size(Size2(width: 0, height: 0)),
                .widthMode: .text("Grow"), .heightMode: .text("Grow"),
                .paddingTop: .number(padding), .paddingBottom: .number(padding),
                .margin: .array([.number(0), .number(0), .number(marginBottom), .number(0)]),
            ])
            layer.name = name
            layer.origamiTransform = true
            return layer
        }
        stack.children = [
            column("Instruction"),
            column("Controls", padding: 60, marginBottom: 2),
            column("Card"),
        ]
        let laidStack = laid(stack)
        let share = Float(667 - 2 - 120) / 3
        let instruction = laidStack.children[0]
        let controls = laidStack.children[1]
        let card = laidStack.children[2]
        #expect(instruction.size.height == Double(share))
        #expect(controls.size.height == Double(120 + share))
        #expect(card.size.height == Double(share))
        #expect(card.origin.y == 0)
        #expect(controls.origin.y == Double(share))
        #expect(instruction.origin.y == Double(share + (120 + share) + 2))
    }

    @Test func importedHorizontalStackGrowsFromPaddingBasis() {
        var stack = Layer(kind: .view, properties: [
            .layout: .text("Stack"), .axis: .text("Horizontal"),
            .size: .size(Size2(width: 300, height: 100)),
            .widthMode: .text("Fixed"), .heightMode: .text("Fixed"),
        ])
        stack.origamiTransform = true
        func row(_ name: String, padding: Double) -> Layer {
            var layer = Layer(kind: .view, properties: [
                .layout: .text("Stack"), .axis: .text("Vertical"),
                .size: .size(Size2(width: 0, height: 20)),
                .widthMode: .text("Grow"), .heightMode: .text("Fixed"),
                .paddingLeft: .number(padding), .paddingRight: .number(padding),
            ])
            layer.name = name
            layer.origamiTransform = true
            return layer
        }
        stack.children = [row("Padded", padding: 15), row("Plain", padding: 0)]
        let laidStack = laid(stack)
        let share = (300.0 - 30.0) / 2.0
        let padded = laidStack.children[0]
        let plain = laidStack.children[1]
        #expect(abs(padded.size.width - (30.0 + share)) < 1e-9)
        #expect(abs(plain.size.width - share) < 1e-9)
        #expect(abs(plain.origin.x) < 1e-9)
        #expect(abs(padded.origin.x - share) < 1e-9)
    }

    @Test func importedGrowBasisIgnoresPaddingWhereLayoutIsOff() {
        // Origami sets Yoga padding only on a layer whose layout is enabled, so a
        // plain view's padding is not a basis; a stack's padding is.
        var stack = Layer(kind: .view, properties: [
            .layout: .text("Stack"), .axis: .text("Horizontal"),
            .size: .size(Size2(width: 300, height: 100)),
            .widthMode: .text("Fixed"), .heightMode: .text("Fixed"),
        ])
        stack.origamiTransform = true
        let plain = box(0, 20, [
            .widthMode: .text("Grow"), .heightMode: .text("Fixed"),
            .paddingLeft: .number(15), .paddingRight: .number(15),
        ])
        let padded = box(0, 20, [
            .layout: .text("Stack"), .axis: .text("Vertical"),
            .widthMode: .text("Grow"), .heightMode: .text("Fixed"),
            .paddingLeft: .number(15), .paddingRight: .number(15),
        ])
        stack.children = [plain, padded]
        let laidStack = laid(stack)
        let share = (300.0 - 30.0) / 2.0
        #expect(abs(laidStack.children[0].size.width - share) < 1e-9)
        #expect(abs(laidStack.children[1].size.width - (30.0 + share)) < 1e-9)
    }

    @Test func nativeStackDoesNotUsePaddingBasis() {
        var stack = Layer(kind: .view, properties: [
            .layout: .text("Stack"), .axis: .text("Vertical"),
            .size: .size(Size2(width: 375, height: 667)),
            .widthMode: .text("Fixed"), .heightMode: .text("Fixed"),
        ])
        stack.children = (0..<3).map { index in
            box(0, 0, [
                .layout: .text("Stack"), .axis: .text("Vertical"),
                .widthMode: .text("Grow"), .heightMode: .text("Grow"),
                .paddingTop: .number(index == 1 ? 60 : 0),
                .paddingBottom: .number(index == 1 ? 60 : 0),
            ], origami: false)
        }
        let laidStack = laid(stack)
        #expect(laidStack.children.allSatisfy { abs($0.size.height - 667.0 / 3.0) < 1e-9 })
    }
}
