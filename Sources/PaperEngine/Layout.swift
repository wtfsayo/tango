import CoreText
import Foundation
import PaperModel
import Synchronization

/// Layout. A stack places its children in a row or column along its axis; a grid places
/// them in equal columns. Each child's width and height sizing say whether it keeps its
/// size (Fixed), takes the space that is left (Grow), or fits its content (Auto).
extension ResolvedLayer {
    private enum Axis { case horizontal, vertical }

    /// Cross-axis lengths collected from a stack's or wrap line's children: a child
    /// growing across an imported axis stretches instead of sizing the container, so
    /// only the fixed children set it unless every child grows.
    private struct CrossSizes {
        private var fixed = 0.0
        private var grow = 0.0
        private var hasFixed = false

        mutating func include(_ size: Double, grows: Bool) {
            if grows {
                grow = max(grow, size)
            } else {
                hasFixed = true
                fixed = max(fixed, size)
            }
        }

        var size: Double { hasFixed ? fixed : grow }
    }

    private var arrangement: Axis? {
        switch value(.layout).textValue {
        case "Stack": value(.axis).textValue == "Horizontal" ? .horizontal : .vertical
        // What a cable may still bring from a document made before stacks had an axis.
        case "Horizontal": .horizontal
        case "Vertical": .vertical
        default: nil
        }
    }

    /// The container's padding along an axis: before its content, and after it.
    private func padding(_ axis: Axis) -> (start: Double, end: Double) {
        axis == .horizontal
            ? (value(.paddingLeft).numberValue, value(.paddingRight).numberValue)
            : (value(.paddingTop).numberValue, value(.paddingBottom).numberValue)
    }

    /// Whether this is a scroll view: a stack whose content moves by its content offset.
    public var scrolls: Bool { arrangement != nil && value(.scrolls).boolValue }

    private func mode(_ property: LayerProperty) -> String {
        kind == .screen || isPage ? "Fixed" : value(property).textValue
    }

    var takesPartInLayout: Bool { !isPage && !value(.absolute).boolValue }
    var arrangesChildren: Bool { arrangement != nil || isGrid || wraps }

    /// The order an imported stack or wrap lays its arranged children out in, or nil
    /// when they keep their own order. Origami stores children back to front (the last
    /// is painted on top) but hands them to Yoga in reverse, so an imported stack lays
    /// its layers out from the last to the first. The copies a loop makes of one layer
    /// stay in their own order (instance 0 first, as Origami's loop puts them in its
    /// reversed list), and the children array itself is never reordered: paint order and
    /// hits keep their order. Native views get nil and no list is made for them.
    private var reversedLayoutFlow: [Int]? {
        guard origamiTransform && (arrangement != nil || wraps) else { return nil }
        var groups: [[Int]] = []
        for index in children.indices where children[index].takesPartInLayout {
            if let last = groups.last, children[last[0]].id == children[index].id {
                groups[groups.count - 1].append(index)
            } else {
                groups.append([index])
            }
        }
        return groups.reversed().flatMap { $0 }
    }

    private func margin(_ axis: Axis) -> (start: Double, end: Double) {
        let edges = value(.margin).arrayValue
        guard edges.count == 4 else { return (0, 0) }
        return axis == .horizontal ? (edges[3].numberValue, edges[1].numberValue) : (edges[0].numberValue, edges[2].numberValue)
    }

    /// The main-axis basis of an imported child that grows along a stack's axis:
    /// Origami sets its main length to zero and lets Yoga grow it from there, but
    /// Yoga keeps a node's padding inside its box, so padding that applies to a
    /// layout-enabled child is its flex basis. Native layers and layers with no
    /// arrangement have no such basis.
    private func growBasis(of child: ResolvedLayer, along axis: Axis) -> Double {
        guard origamiTransform, child.arrangement != nil || child.wraps || child.isGrid else { return 0 }
        let padding = child.padding(axis)
        return padding.start + padding.end
    }

    /// A screen fills the device whatever the root does with its other children. Where it
    /// is told to be (by the runtime, while it moves in or out) counts from the corner.
    private mutating func placePages(in size: Size2) {
        guard kind == .screen else { return }
        for index in children.indices where children[index].isPage {
            let offset = children[index].overrides[.position]?.pointValue ?? .zero
            let anchor = children[index].anchor
            children[index].overrides[.size] = .size(size)
            children[index].overrides[.position] = .point(Point2(
                x: (offset.x + children[index].value(.pageOffsetX).numberValue + anchor.x * size.width).clampedFinite,
                y: (offset.y + anchor.y * size.height).clampedFinite
            ))
        }
    }

    /// A child that is not arranged (in a plain view, or set absolute) counts its position
    /// from its anchor's point on this view, so (0.5, 1) with a position of zero sits at the
    /// middle of the bottom edge however big this view is. Arranged children and screens
    /// are given their place, so theirs counts from the corner.
    /// Counts free children's anchors on a size this view is given after layout (a morph
    /// blending it from another screen's).
    mutating func reanchorFreeChildren(in size: Size2) { anchorFreeChildren(in: size) }

    private mutating func anchorFreeChildren(in size: Size2) {
        let arranged = arrangesChildren
        for index in children.indices {
            let child = children[index]
            let free = !child.isPage && (!arranged || !child.takesPartInLayout)
            let anchor = child.anchor
            children[index].anchorOffset = free
                ? Point2(x: (anchor.x * size.width).clampedFinite, y: (anchor.y * size.height).clampedFinite)
                : .zero
        }
    }

    /// Yoga stores lengths as floats. Keep finite Tango values outside that range finite.
    private static func yogaFloat(_ length: Double) -> Double {
        abs(length) <= Double(Float.greatestFiniteMagnitude) ? Double(Float(length)) : length
    }

    /// Origami's `math::FloatsEqual` on doubles, which `FloatVec2`/`FloatVec3` compare with.
    private static func origamiEqual(_ a: Double, _ b: Double) -> Bool {
        let difference = abs(a - b)
        return difference < Double.ulpOfOne * abs(a + b) || difference < Double.leastNormalMagnitude
    }

    /// RenderStateBuilder.copyLayoutFromYoga replaces the entire pair only when
    /// at least one component differs according to Origami's `FloatsEqual`.
    private static func yogaCopy(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        let (floatX, floatY) = (yogaFloat(x), yogaFloat(y))
        return origamiEqual(x, floatX) && origamiEqual(y, floatY) ? (x, y) : (floatX, floatY)
    }

    private mutating func copyYogaPosition() {
        let position = self.position
        let kept = Self.yogaCopy(position.x, position.y)
        if kept.x != position.x || kept.y != position.y {
            overrides[.position] = .point(Point2(x: kept.x, y: kept.y))
        }
    }

    /// The tree with layout applied: sizes and positions of arranged layers are final.
    public func laidOut() -> ResolvedLayer {
        var copy = self
        copy.layout(width: nil, height: nil, known: nil, at: 0)
        return copy
    }

    /// The size a view wants (`preferredSize()`), worked out once for a whole subtree before
    /// it is laid out, and how many views that subtree holds. Kept in the order `flattened`
    /// walks: a view, then each child's subtree in turn, so a child's entry follows the one
    /// before it by that one's count. Without it every stack asked each child's wanted size,
    /// which asked its children's, again for every stack the child is in.
    private struct Wanted {
        var size: Size2
        var count: Int
    }

    /// Appends the wanted sizes of this subtree, the children's before the view's own.
    private func wanted(into list: inout [Wanted], stretch: LayerProperty? = nil) {
        let slot = list.count
        list.append(Wanted(size: .zero, count: 0))
        // Yoga leaves a stretched stack's cross dimension unset. Its contents and
        // padding, not the saved Grow number, size an Auto parent before stretching.
        var cross: LayerProperty?
        if origamiTransform, let axis = arrangement ?? (wraps ? wrapAxis : nil) {
            let dimension: LayerProperty = axis == .horizontal ? .heightMode : .widthMode
            if dimension == stretch || mode(dimension) == "Auto" { cross = dimension }
        }
        for child in children {
            let measure = cross.flatMap { dimension in
                child.takesPartInLayout && child.arrangement != nil && child.mode(dimension) == "Grow" ? dimension : nil
            }
            child.wanted(into: &list, stretch: measure)
        }
        list[slot] = Wanted(size: preferredSize(known: list, at: slot, stretch: stretch), count: list.count - slot)
    }

    /// The size this layer wants before any space is handed out by its parent. `known`
    /// holds the wanted sizes of its subtree from before it was touched (`Wanted`), with
    /// this layer's at `slot`; without it the children are asked.
    private func preferredSize(width assigned: Double? = nil, known: [Wanted]? = nil, at slot: Int = 0,
                               stretch: LayerProperty? = nil) -> Size2 {
        let stored = size
        var width = assigned ?? stored.width
        var height = stored.height
        let autoWidth = assigned == nil && (stretch == .widthMode || mode(.widthMode) == "Auto")
        let autoHeight = stretch == .heightMode || mode(.heightMode) == "Auto"
        guard autoWidth || autoHeight else { return Size2(width: width, height: height) }

        if kind == .text {
            let measured = TextMeasurer.measure(
                value(.text).textValue,
                fontSize: value(.fontSize).numberValue,
                weight: value(.fontWeight).numberValue,
                family: value(.fontFamily).textValue,
                italic: value(.italic).boolValue,
                styles: value(.textStyles).arrayValue,
                // A single-line label never wraps; it is cut short with an ellipsis instead.
                maxWidth: autoWidth || value(.singleLine).boolValue ? nil : width, origami: origamiTransform
            )
            if autoWidth { width = measured.width }
            if autoHeight { height = measured.height }
        } else if value(.fitShape).boolValue {
            let bounds = origamiShapePath(value(.shapePath)).boundingBoxOfPath
            if autoWidth { width = bounds.width }
            if autoHeight { height = bounds.height }
        } else if wraps {
            let axis = wrapAxis
            let mainAuto = axis == .horizontal ? autoWidth : autoHeight
            let mainLength = axis == .horizontal ? width : height
            let plan = wrapPlan(axis: axis, mainLimit: mainAuto ? .greatestFiniteMagnitude : mainLength, known: known, at: slot)
            if axis == .horizontal {
                if autoWidth { width = plan.main }
                if autoHeight { height = plan.cross }
            } else {
                if autoHeight { height = plan.main }
                if autoWidth { width = plan.cross }
            }
        } else if isGrid {
            if autoHeight {
                var copy = self
                height = copy.layoutGrid(width: width, height: height, place: false, known: known, at: slot)
            }
        } else if let axis = arrangement {
            let cross: Axis = axis == .horizontal ? .vertical : .horizontal
            let (mainPadding, crossPadding) = (padding(axis), padding(cross))
            let spacing = value(.spacing).numberValue
            var flowCount = 0
            var main = 0.0
            var crossSizes = CrossSizes()
            var childSlot = slot + 1
            let crossMode: LayerProperty = cross == .horizontal ? .widthMode : .heightMode
            for child in children {
                defer { if let known { childSlot += known[childSlot].count } }
                guard child.takesPartInLayout else { continue }
                flowCount += 1
                let wanted = known?[childSlot].size ?? child.preferredSize()
                let growsOnMain = child.mode(axis == .horizontal ? .widthMode : .heightMode) == "Grow"
                let along = child.margin(axis), across = child.margin(cross)
                main += along.start + along.end + (growsOnMain
                    ? growBasis(of: child, along: axis)
                    : (axis == .horizontal ? wanted.width : wanted.height))
                crossSizes.include(
                    across.start + across.end + (axis == .horizontal ? wanted.height : wanted.width),
                    grows: origamiTransform && child.mode(crossMode) == "Grow"
                )
            }
            // Huge children or spacing overflow, and infinity less infinity is not a number.
            main = (main + spacing * Double(max(flowCount - 1, 0)) + mainPadding.start + mainPadding.end).clampedFinite
            let crossLength = (crossSizes.size + crossPadding.start + crossPadding.end).clampedFinite
            if autoWidth { width = axis == .horizontal ? main : crossLength }
            if autoHeight { height = axis == .horizontal ? crossLength : main }
        }
        return Size2(width: width.clampedFinite, height: height.clampedFinite)
    }

    private var wraps: Bool { value(.layout).textValue == "Wrap" }
    /// A wrap runs its children along the axis it names: across in rows, down in columns.
    private var wrapAxis: Axis { value(.axis).textValue == "Vertical" ? .vertical : .horizontal }

    private struct Line {
        var range: Range<Int>
        /// Indices in layout order when that is not the ascending range: an imported wrap
        /// lays its layers out reversed, with each loop's copies still in their own order.
        var order: [Int]? = nil
        var main = 0.0
        var cross = CrossSizes()
        var growers = 0
        var count = 0

        var isEmpty: Bool { order?.isEmpty ?? range.isEmpty }

        func forEachIndex(_ body: (Int) -> Void) {
            if let order { order.forEach(body) } else { range.forEach(body) }
        }
    }

    private struct WrapPlan {
        var lines: [Line] = []
        var main = 0.0
        var cross = 0.0
    }

    /// How the children break into lines along `axis` in a main length of `mainLimit`.
    private func wrapPlan(axis: Axis, mainLimit: Double, known: [Wanted]?, at slot: Int) -> WrapPlan {
        let crossAxis: Axis = axis == .horizontal ? .vertical : .horizontal
        let along = padding(axis), across = padding(crossAxis)
        let room = max(0, mainLimit - along.start - along.end)
        let gap = value(.spacing).numberValue
        let mainMode: LayerProperty = axis == .horizontal ? .widthMode : .heightMode
        let crossMode: LayerProperty = axis == .horizontal ? .heightMode : .widthMode
        var plan = WrapPlan()
        var next = slot + 1
        var line = Line(range: 0..<0)
        if let order = reversedLayoutFlow {
            let slots = childSlots(known: known, at: slot) ?? []
            line = Line(range: 0..<0, order: [])
            for index in order {
                let child = children[index]
                let size = known.map { $0[slots[index]].size } ?? child.preferredSize()
                let mainMargin = child.margin(axis), crossMargin = child.margin(crossAxis)
                let grows = child.mode(mainMode) == "Grow"
                let mainSize = axis == .horizontal ? size.width : size.height
                let crossSize = axis == .horizontal ? size.height : size.width
                let length = mainMargin.start + mainMargin.end + (grows ? 0 : mainSize)
                if !line.isEmpty, line.main + gap + length > room {
                    plan.lines.append(line)
                    line = Line(range: 0..<0, order: [])
                }
                let first = line.isEmpty
                line.main += (first ? 0 : gap) + length
                line.range = first ? index..<(index + 1)
                    : min(line.range.lowerBound, index)..<max(line.range.upperBound, index + 1)
                line.order?.append(index)
                line.count += 1
                if grows { line.growers += 1 }
                line.cross.include(
                    crossMargin.start + crossSize + crossMargin.end,
                    grows: origamiTransform && child.mode(crossMode) == "Grow"
                )
            }
            if !line.isEmpty { plan.lines.append(line) }
        } else {
            for index in children.indices {
                defer { if let known { next += known[next].count } }
                let child = children[index]
                guard child.takesPartInLayout else { continue }
                let size = known?[next].size ?? child.preferredSize()
                let mainMargin = child.margin(axis), crossMargin = child.margin(crossAxis)
                let grows = child.mode(mainMode) == "Grow"
                let mainSize = axis == .horizontal ? size.width : size.height
                let crossSize = axis == .horizontal ? size.height : size.width
                let length = mainMargin.start + mainMargin.end + (grows ? 0 : mainSize)
                if !line.range.isEmpty, line.main + gap + length > room {
                    plan.lines.append(line)
                    line = Line(range: index..<index)
                }
                line.main += (line.range.isEmpty ? 0 : gap) + length
                line.range = line.range.lowerBound..<(index + 1)
                line.count += 1
                if grows { line.growers += 1 }
                line.cross.include(
                    crossMargin.start + crossSize + crossMargin.end,
                    grows: origamiTransform && child.mode(crossMode) == "Grow"
                )
            }
            if !line.range.isEmpty { plan.lines.append(line) }
        }
        plan.main = ((plan.lines.lazy.map(\.main).max() ?? 0) + along.start + along.end).clampedFinite
        plan.cross = (plan.lines.reduce(across.start + across.end) { $0 + $1.cross.size }
            + gap * Double(max(0, plan.lines.count - 1))).clampedFinite
        return plan
    }

    private mutating func layoutWrapped(axis: Axis, in size: Size2, known: [Wanted], at slot: Int, slots: [Int]) {
        let crossAxis: Axis = axis == .horizontal ? .vertical : .horizontal
        let mainLimit = axis == .horizontal ? size.width : size.height
        let crossLimit = axis == .horizontal ? size.height : size.width
        let along = padding(axis), across = padding(crossAxis)
        let gap = value(.spacing).numberValue
        let alignment = value(.alignment).textValue
        let mainMode: LayerProperty = axis == .horizontal ? .widthMode : .heightMode
        let crossMode: LayerProperty = axis == .horizontal ? .heightMode : .widthMode
        var plan = wrapPlan(axis: axis, mainLimit: mainLimit, known: known, at: slot)

        // Lay children out at their final main sizes first: a child that grows and fits
        // its content can be taller (or wider) than it wanted before it was given its share.
        for lineIndex in plan.lines.indices {
            let line = plan.lines[lineIndex]
            let free = (mainLimit - along.start - along.end - line.main).clampedFinite
            let grow = line.growers > 0 ? max(0, free) / Double(line.growers) : 0
            var cross = CrossSizes()
            line.forEachIndex { index in
                guard children[index].takesPartInLayout else { return }
                let main = children[index].mode(mainMode) == "Grow" ? grow : nil
                if axis == .horizontal {
                    children[index].layout(width: main, height: nil, known: known, at: slots[index])
                } else {
                    children[index].layout(width: nil, height: main, known: known, at: slots[index])
                }
                let margin = children[index].margin(crossAxis)
                let placed = axis == .horizontal ? children[index].size.height : children[index].size.width
                cross.include(
                    margin.start + placed + margin.end,
                    grows: origamiTransform && children[index].mode(crossMode) == "Grow"
                )
            }
            plan.lines[lineIndex].cross = cross
        }

        let totalCross = (plan.lines.reduce(across.start + across.end) { $0 + $1.cross.size } + gap * Double(max(0, plan.lines.count - 1))).clampedFinite
        let extra = (crossLimit - totalCross).clampedFinite
        var lineStart = across.start + (alignment == "End" ? extra : alignment == "Center" ? extra / 2 : 0)
        for line in plan.lines {
            let free = (mainLimit - along.start - along.end - line.main).clampedFinite
            let grow = line.growers > 0 ? max(0, free) / Double(line.growers) : 0
            let offset = distribution(free: line.growers == 0 ? free : 0, count: line.count)
            var cursor = along.start + offset.start
            line.forEachIndex { index in
                guard children[index].takesPartInLayout else { return }
                let mainMargin = children[index].margin(axis)
                let crossMargin = children[index].margin(crossAxis)
                let room = max(0, line.cross.size - crossMargin.start - crossMargin.end)
                let main = children[index].mode(mainMode) == "Grow" ? grow : nil
                if children[index].mode(crossMode) == "Grow" {
                    if axis == .horizontal {
                        children[index].layout(width: main, height: room, known: known, at: slots[index])
                    } else {
                        children[index].layout(width: room, height: main, known: known, at: slots[index])
                    }
                }
                cursor += mainMargin.start
                cursor += children[index].placeInStack(axis, cursor: cursor, cross: lineStart + crossMargin.start,
                                                       room: room, alignment: alignment) + mainMargin.end + gap + offset.gap
            }
            lineStart += line.cross.size + gap
        }
        for index in children.indices where !children[index].takesPartInLayout {
            layoutFreeChild(index, in: size, known: known, at: slots[index])
        }
    }

    private func distribution(free: Double, count: Int) -> (start: Double, gap: Double) {
        switch value(.distribution).textValue {
        case "Center": return (free / 2, 0)
        case "End": return (free, 0)
        case "Space Between" where count > 1: return (0, max(0, free) / Double(count - 1))
        case "Space Evenly" where count > 0:
            let gap = max(0, free) / Double(count + 1)
            return (gap, gap)
        default: return (0, 0)
        }
    }

    private var isGrid: Bool { value(.layout).textValue == "Grid" }
    private var columnCount: Int { min(max(value(.columns).numberValue.whole, 1), 1000) }

    /// Where each child's wanted size is in `known`, when there is one.
    private func childSlots(known: [Wanted]?, at slot: Int) -> [Int]? {
        guard let known else { return nil }
        var slots: [Int] = []
        slots.reserveCapacity(children.count)
        var next = slot + 1
        for _ in children.indices {
            slots.append(next)
            next += known[next].count
        }
        return slots
    }

    /// Grid: children fill rows of equal-width cells, left to right, top to bottom. A row
    /// is as tall as its tallest child. Returns the height the rows need.
    @discardableResult
    private mutating func layoutGrid(width: Double, height: Double, place: Bool, known: [Wanted]?, at slot: Int) -> Double {
        let verticalPadding = self.padding(.vertical)
        let padding = self.padding(.horizontal)
        let spacing = value(.spacing).numberValue
        let alignment = value(.alignment).textValue
        let columns = columnCount
        let cell = ((width - padding.start - padding.end - spacing * Double(columns - 1)) / Double(columns))
            .clampedFinite(0...Double.greatestFiniteMagnitude)
        let flow = children.indices.filter { children[$0].takesPartInLayout }
        let slots = childSlots(known: known, at: slot)
        var y = verticalPadding.start
        var row = 0
        while row * columns < flow.count {
            let members = flow[(row * columns)..<min((row + 1) * columns, flow.count)]
            var rowHeight = 0.0
            for index in members {
                let grows = children[index].mode(.widthMode) == "Grow"
                if place {
                    children[index].layout(width: grows ? cell : nil, height: nil, known: known, at: slots?[index] ?? 0)
                    rowHeight = max(rowHeight, children[index].size.height)
                } else if !grows, let known, let slots {
                    rowHeight = max(rowHeight, known[slots[index]].size.height)
                } else {
                    rowHeight = max(rowHeight, children[index].preferredSize(
                        width: grows ? cell : nil, known: known, at: slots?[index] ?? 0
                    ).height)
                }
            }
            if place {
                for (column, index) in members.enumerated() {
                    let placed = children[index].size
                    if children[index].mode(.heightMode) == "Grow", placed.height != rowHeight {
                        // Laid out once already, so what it wants is asked again.
                        children[index].layout(width: placed.width, height: rowHeight, known: nil, at: 0)
                    }
                    let size = children[index].size
                    let free = (cell - size.width).clampedFinite
                    let inset = alignment == "Center" ? free / 2 : alignment == "End" ? free : 0
                    var origin = Point2(x: padding.start + Double(column) * (cell + spacing) + inset, y: y)
                    if children[index].origamiTransform {
                        origin = Point2(x: Self.yogaFloat(origin.x), y: Self.yogaFloat(origin.y))
                    }
                    let anchor = children[index].anchor
                    children[index].overrides[.position] = .point(Point2(
                        x: (origin.x + anchor.x * size.width).clampedFinite, y: (origin.y + anchor.y * size.height).clampedFinite
                    ))
                }
            }
            y = (y + rowHeight + spacing).clampedFinite
            row += 1
        }
        if place {
            for index in children.indices where !children[index].takesPartInLayout {
                layoutFreeChild(index, in: Size2(width: width, height: height), known: known, at: slots?[index] ?? 0)
            }
        }
        return ((row > 0 ? y - spacing : y) + verticalPadding.end).clampedFinite
    }

    /// The wanted sizes a child is laid out with: none for a page, which `placePages` has
    /// just given a place and a size, so what it wants is asked again.
    private func memo(_ known: [Wanted]?, for index: Int) -> [Wanted]? {
        children[index].isPage ? nil : known
    }

    /// Lays out a child outside its parent's arrangement. An imported absolute child
    /// growing on an axis fills its parent's padding box on that axis, as Origami's
    /// Yoga does for an absolute 100% size: the parent's padding is part of that box
    /// and the child's own margins are cleared. Native layers keep their stored size.
    private mutating func layoutFreeChild(
        _ index: Int, in parent: Size2, known: [Wanted]?, at slot: Int, growWithMask: Bool = false
    ) {
        let child = children[index]
        let fills = growWithMask || (child.origamiTransform && child.value(.absolute).boolValue)
        let growsHeight = fills && child.mode(.heightMode) == "Grow"
        // Origami sets width to 100% for absolute Grow height, then copies the
        // parent's height only after Yoga has laid out the child's descendants.
        let lateHeight = growsHeight && !growWithMask && arrangesChildren
        let growsWidth = fills && (child.mode(.widthMode) == "Grow" || (lateHeight && child.mode(.widthMode) == "Auto"))
        children[index].layout(width: growsWidth ? parent.width : nil, height: growsHeight && !lateHeight ? parent.height : nil,
                               known: memo(known, for: index), at: slot)
        if lateHeight, children[index].size.height != parent.height {
            let size = Size2(width: children[index].size.width, height: parent.height)
            children[index].overrides[.size] = .size(size)
            children[index].anchorFreeChildren(in: size)
        }
        // A mask group is Tango's own: Origami configures the masked layers in the group's
        // parent, where their position is not this one, so what it keeps is not known here.
        if child.origamiTransform, !isMaskGroup { children[index].copyYogaPosition() }
    }

    /// Lays this layer and its children out. `known` holds the wanted sizes of its subtree
    /// as it is now (`Wanted`), with this layer's at `slot`; when there is none (the root,
    /// or a view that was moved or laid out once already) they are worked out here.
    private mutating func layout(width: Double?, height: Double?, known: [Wanted]?, at slot: Int) {
        guard let known else {
            var list: [Wanted] = []
            wanted(into: &list)
            layout(width: width, height: height, known: list, at: 0)
            return
        }
        var size = width == nil ? known[slot].size : preferredSize(width: width, known: known, at: slot)
        if let height { size.height = height }
        // A column wrap that fills a height it was given breaks into as many columns as
        // that height needs, so its Auto width is only known once the height is.
        if wraps, wrapAxis == .vertical, width == nil, mode(.widthMode) == "Auto",
           height != nil || mode(.heightMode) == "Grow" {
            size.width = wrapPlan(axis: .vertical, mainLimit: size.height, known: known, at: slot).cross
        }
        size = Size2(width: size.width.clampedFinite, height: size.height.clampedFinite)
        if origamiTransform {
            let kept = Self.yogaCopy(size.width, size.height)
            size = Size2(width: kept.x, height: kept.y)
        }
        if size != self.size { overrides[.size] = .size(size) }
        placePages(in: size)
        anchorFreeChildren(in: size)

        if isGrid {
            layoutGrid(width: size.width, height: size.height, place: true, known: known, at: slot)
            return
        }

        let slots = childSlots(known: known, at: slot) ?? []
        if wraps {
            layoutWrapped(axis: wrapAxis, in: size, known: known, at: slot, slots: slots)
            return
        }
        guard let axis = arrangement else {
            for index in children.indices {
                layoutFreeChild(index, in: size, known: known, at: slots[index], growWithMask: isMaskGroup)
            }
            return
        }

        let order = reversedLayoutFlow
        let plan = stackPlan(axis, size: size, slots: slots, known: known, order: order)
        var cursor = plan.start
        func place(_ index: Int) {
            let along = children[index].margin(axis)
            let across = children[index].margin(axis == .horizontal ? .vertical : .horizontal)
            let room = (plan.crossLength - across.start - across.end).clampedFinite
            let main = children[index].mode(axis == .horizontal ? .widthMode : .heightMode) == "Grow"
                ? plan.grow + growBasis(of: children[index], along: axis) : nil
            let crossMode = children[index].mode(axis == .horizontal ? .heightMode : .widthMode)
            let constrained = axis == .vertical && children[index].wraps && crossMode == "Auto" && known[slots[index]].size.width > room
            let cross = crossMode == "Grow" || constrained ? max(room, 0) : nil
            children[index].layout(width: axis == .horizontal ? main : cross, height: axis == .horizontal ? cross : main,
                                   known: known, at: slots[index])
            let start = cursor + along.start
            let length = children[index].placeInStack(axis, cursor: start, cross: plan.crossStart + across.start,
                                                      room: room, alignment: plan.alignment)
            if plan.justifiesGrowth {
                // Yoga adds the gap to mainDim before the child's dimension with margins.
                let margins = Self.yogaFloat(along.start + along.end)
                cursor = Self.yogaFloat(Self.yogaFloat(cursor + plan.spacing) + Self.yogaFloat(length + margins))
            } else {
                cursor = start + (length + along.end + plan.spacing)
            }
        }
        if let order {
            for index in order { place(index) }
        } else {
            for index in children.indices where children[index].takesPartInLayout { place(index) }
        }
        for index in children.indices where !children[index].takesPartInLayout {
            layoutFreeChild(index, in: size, known: known, at: slots[index])
        }
    }

    // Keep measurement temporaries off the recursive layout stack.
    private struct StackPlan {
        let start, spacing, grow, crossStart, crossLength: Double
        let alignment: String
        let justifiesGrowth: Bool
    }

    private mutating func stackPlan(_ axis: Axis, size: Size2, slots: [Int], known: [Wanted], order: [Int]?) -> StackPlan {
        let mainPadding = padding(axis)
        let crossPadding = padding(axis == .horizontal ? .vertical : .horizontal)
        var spacing = value(.spacing).numberValue
        let alignment = value(.alignment).textValue
        let mainMode: LayerProperty = axis == .horizontal ? .widthMode : .heightMode
        let mainLength = axis == .horizontal ? size.width : size.height
        let crossLength = ((axis == .horizontal ? size.height : size.width) - crossPadding.start - crossPadding.end).clampedFinite

        var flowCount = 0
        var fixedTotal = 0.0
        var growCount = 0
        for index in children.indices where children[index].takesPartInLayout {
            flowCount += 1
            let margins = children[index].margin(axis)
            fixedTotal += margins.start + margins.end
            if children[index].mode(mainMode) == "Grow" {
                growCount += 1
                fixedTotal += growBasis(of: children[index], along: axis)
            } else {
                let child = children[index]
                let wanted = known[slots[index]].size
                if axis == .vertical, child.wraps, child.mode(.heightMode) == "Auto" {
                    let horizontal = child.margin(.horizontal)
                    let room = max(0, crossLength - horizontal.start - horizontal.end)
                    let mode = child.mode(.widthMode)
                    let width = mode == "Grow" ? room : mode == "Auto" ? min(wanted.width, room) : wanted.width
                    fixedTotal += child.preferredSize(width: width, known: known, at: slots[index]).height
                } else if axis == .vertical, origamiTransform, child.kind == .text,
                          child.mode(.widthMode) == "Grow", child.mode(.heightMode) == "Auto" {
                    // A Grow-width text is given the stack's inner width by `place`, so
                    // its Auto height must be measured at that width, not its stored one.
                    let horizontal = child.margin(.horizontal)
                    let width = max(0, crossLength - horizontal.start - horizontal.end)
                    fixedTotal += width != wanted.width
                        ? child.preferredSize(width: width, known: known, at: slots[index]).height
                        : wanted.height
                } else {
                    fixedTotal += axis == .horizontal ? wanted.width : wanted.height
                }
            }
        }
        let free = (mainLength - mainPadding.start - mainPadding.end - spacing * Double(max(flowCount - 1, 0)) - fixedTotal).clampedFinite
        let growLength = growCount > 0 ? (free / Double(growCount)).clampedFinite(0...Double.greatestFiniteMagnitude) : 0
        // How long the content is, for a scroll view to know how far it can move.
        contentLength = (growCount > 0 ? max(mainLength, mainLength - free) : mainLength - free).clampedFinite

        // Yoga's distributeFreeSpaceSecondPass sums the actual growth in flow order.
        // Adding a share to a padding basis and subtracting it again can lose bits.
        // resolveFlexibleLength leaves that difference for justifyMainAxis.
        let grow = origamiTransform ? Self.yogaFloat(growLength) : growLength
        var remaining = growCount == 0 ? free : 0
        if let order, grow > 0, !value(.scrolls).boolValue, value(.distribution).textValue != "Start" {
            let share = Float(grow)
            var distributed: Float = 0
            for index in order where children[index].mode(mainMode) == "Grow" {
                let basis = Float(growBasis(of: children[index], along: axis))
                distributed += (basis + share) - basis
            }
            let residual = Float(free) - distributed
            if residual.isFinite { remaining = Double(residual) }
        }

        // Origami's Yoga also centers or ends content longer than its stack:
        // an imported stack starts it at the negative free space (half of it for Center,
        // all for End), so a centered oversized child overflows both sides as in Origami.
        // Native stacks and scroll containers keep starting their content at the padding.
        var cursor = mainPadding.start
        var justifiesGrowth = false
        if remaining > 0 || (remaining < 0 && origamiTransform && !value(.scrolls).boolValue) {
            let offset = distribution(free: remaining, count: flowCount)
            justifiesGrowth = growCount > 0 && (offset.start != 0 || offset.gap != 0)
            if justifiesGrowth {
                cursor = Self.yogaFloat(cursor + Self.yogaFloat(offset.start))
                spacing = Self.yogaFloat(spacing + Self.yogaFloat(offset.gap))
            } else {
                cursor += offset.start
                spacing += offset.gap
            }
        }
        if value(.scrolls).boolValue { cursor += value(.contentOffset).numberValue }
        return StackPlan(start: cursor, spacing: spacing, grow: grow, crossStart: crossPadding.start,
                         crossLength: crossLength, alignment: alignment, justifiesGrowth: justifiesGrowth)
    }

    private mutating func placeInStack(_ axis: Axis, cursor: Double, cross: Double, room: Double, alignment: String) -> Double {
        let placed = size
        let childCross = axis == .horizontal ? placed.height : placed.width
        let offset: Double
        switch alignment {
        case "Center": offset = cross + (room - childCross) / 2
        case "End": offset = cross + room - childCross
        default: offset = cross
        }
        var origin = axis == .horizontal ? Point2(x: cursor, y: offset) : Point2(x: offset, y: cursor)
        // An arranged imported layer is configured at (0, 0) and takes Yoga's left and top,
        // floats Origami always keeps (see `yogaCopy`).
        if origamiTransform { origin = Point2(x: Self.yogaFloat(origin.x), y: Self.yogaFloat(origin.y)) }
        let anchor = self.anchor
        overrides[.position] = .point(Point2(
            x: (origin.x + anchor.x * placed.width).clampedFinite, y: (origin.y + anchor.y * placed.height).clampedFinite
        ))
        return axis == .horizontal ? placed.width : placed.height
    }
}

/// Measures text the way the renderer draws it, in the font `FontBook` gives both.
public enum TextMeasurer {
    /// The font at a size and a weight from 100 to 900, in the same nine steps the
    /// renderer draws with, so text takes the room it is drawn in.
    public static func font(size: Double, weight: Double, family: String = "", italic: Bool = false) -> CTFont {
        FontBook.font(family: family, size: size, weight: weight, italic: italic)
    }

    /// Core Text's weight for a font weight, the values AppKit and UIKit name ultraLight to black.
    public static func weightTrait(_ weight: Double) -> Double {
        switch weight {
        case ..<150: -0.8
        case ..<250: -0.6
        case ..<350: -0.4
        case ..<450: 0
        case ..<550: 0.23
        case ..<650: 0.3
        case ..<750: 0.4
        case ..<850: 0.56
        default: 0.62
        }
    }

    /// What was asked for, and so what the answer depends on. The fonts known to Core Text
    /// are part of it: a family whose file has arrived measures differently from then on.
    private struct Asked: Hashable {
        var text: String
        var fontSize: Double
        var weight: Double
        var family: String
        var italic: Bool
        var styles: [Value]
        var maxWidth: Double?
        var fonts: Int
        var origamiGlyph: Bool
    }

    /// Sizes already measured. Layout asks for every text's size every frame, and setting
    /// type is by far the dearest thing it does, so a text is set once and remembered.
    private static let measured = Mutex<[Asked: Size2]>([:])
    /// The most sizes kept; past it they are all let go, since text that changes every
    /// frame (a counter, an answer being written) would otherwise fill it for ever.
    static let mostKept = 4096
    /// How many sizes are kept now.
    static var kept: Int {
        measured.withLock(\.count)
    }

    public static func measure(
        _ text: String, fontSize: Double, weight: Double, family: String = "", italic: Bool = false,
        styles: [Value] = [], maxWidth: Double?, origami: Bool = false
    ) -> Size2 {
        let glyph = origami && family.isEmpty && text.unicodeScalars.first?.properties.generalCategory == .privateUse
            && text.unicodeScalars.dropFirst().isEmpty
        let asked = Asked(
            text: text, fontSize: fontSize, weight: weight, family: family, italic: italic, styles: styles, maxWidth: maxWidth,
            fonts: FontBook.generation, origamiGlyph: glyph
        )
        if let known = measured.withLock({ $0[asked] }) { return known }
        let size = set(asked)
        measured.withLock { cache in
            if cache.count >= mostKept { cache.removeAll(keepingCapacity: true) }
            cache[asked] = size
        }
        return size
    }

    /// Sets the text with Core Text and reads its size: what `measure` remembers.
    private static func set(_ asked: Asked) -> Size2 {
        let font = font(size: asked.fontSize, weight: asked.weight, family: asked.family, italic: asked.italic)
        let text = asked.text.isEmpty ? " " : asked.text
        let maxWidth = asked.maxWidth
        let attributed = asked.styles.isEmpty
            ? NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            : styledText(text, styles: asked.styles, font: font)
        if asked.origamiGlyph { return OrigamiGlyphText.size(attributed, font: font) }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let limit = CGSize(width: maxWidth.map { max($0, 1) } ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let fitted = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil, limit, nil)
        // Text of several lines is as tall as every line with its leading, the last one
        // included: the size Core Text suggests leaves that leading off, and a text layer
        // given only that drops its last line and runs its words off the edge of the one
        // before (`TextMeasurerTests`).
        // One line already fits the size suggested, and stays as it was measured; only
        // taller text is broken into lines to count them, which costs a second layout.
        let lineHeight = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        guard fitted.height > lineHeight * 1.5 else { return Size2(width: ceil(fitted.width), height: ceil(fitted.height)) }
        let frame = CTFramesetterCreateFrame(
            framesetter, CFRange(location: 0, length: 0),
            CGPath(rect: CGRect(x: 0, y: 0, width: min(limit.width, 1_000_000), height: 1_000_000), transform: nil), nil
        )
        let lines = max((CTFrameGetLines(frame) as? [CTLine])?.count ?? 1, 1)
        return Size2(width: ceil(fitted.width), height: max(ceil(fitted.height), ceil(Double(lines) * lineHeight)))
    }
}
