import PaperModel

extension StandardPatches {
    // origami.GridLayout.diamond (spec 7.1, 7.4). The runtime lifts this over Loop’s Index.
    static let origamiGridLayout = PatchDefinition(
        kind: "origamiGridLayout", name: "Grid Layout", category: .loop,
        summary: "Calculates the position and size of each item in a grid of equal columns.",
        inputs: [
            PortSpec("index", "Index", .number),
            PortSpec("columns", "Columns", .number, .number(4)),
            PortSpec("position", "Position", .point, .point(.init(x: 4, y: 2))),
            PortSpec("width", "Width", .number, .number(367)),
            PortSpec("itemHeight", "Item Height", .number, .number(100)),
            PortSpec("padding", "Padding", .number, .number(2)),
        ],
        outputs: [PortSpec("position", "Position", .point), PortSpec("size", "Size", .size)]
    ) { ctx in
        func finite(_ value: Double) -> Double { value.isFinite ? value : 0 }
        let index = ctx.number(0), columns = ctx.number(1), origin = ctx.point(2)
        let width = ctx.number(3), height = ctx.number(4), padding = ctx.number(5)
        // Width and Mod use floating inputs, then pass through Integer wireless relays.
        // Row uses Integer Divide instead: convert both operands before dividing.
        let available = finite(width - finite((columns - 1) * padding))
        let itemWidth = Double(OrigamiAnimation.integer(available / columns))
        let remainder = index - columns * (index / columns).rounded(.down)
        let column = Double(OrigamiAnimation.integer(remainder))
        let count = OrigamiAnimation.integer(columns)
        let dividend = OrigamiAnimation.integer(index)
        // Negate after widening: Int.min / -1 does not fit in an Int.
        let row = count == 0 ? 0 : count == -1 ? -Double(dividend) : Double(dividend / count)
        let x = finite(column * finite(itemWidth + padding))
        let y = finite(row * finite(height + padding))
        ctx.outputs[0] = .point(.init(x: finite(origin.x + x), y: finite(origin.y + y)))
        ctx.outputs[1] = .size(.init(width: itemWidth, height: height))
    }
}
