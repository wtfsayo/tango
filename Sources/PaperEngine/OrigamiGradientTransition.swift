import PaperModel

extension LayerGradient {
    public static let transitionKind = "origamiGradientTransition"

    public static let combinerKind = "origamiGradientCombiner"

    fileprivate enum Operation { case transition, setTo, offset }

    /// Only TransitionPatch.h bypasses arithmetic at the endpoints and clamps inputs.
    /// CombinerPatch calls GradientColor::interpolate directly, or uses the arithmetic
    /// operators in types.h, which add only RGBA by index, even across different shapes.
    fileprivate static func blend(_ from: Value, _ to: Value, progress: Double, space: OrigamiColorSpace,
                                  operation: Operation) -> [Value] {
        if operation == .transition {
            if abs(progress) < Double.ulpOfOne || progress.isNaN { return colorRow(from) }
            if abs(progress - 1) < Double.ulpOfOne * abs(progress + 1) { return colorRow(to) }
        }

        var a = LayerGradient(from) ?? solid(from)
        let b = LayerGradient(to) ?? solid(to)
        if operation == .offset {
            guard a.stops.count == b.stops.count else { return colorRow(from) }
        } else if a.stops.isEmpty || b.stops.isEmpty || a.shape != b.shape || a.stops.count != b.stops.count {
            // An empty gradient loses even on its own side of the midpoint.
            let useEnd = a.stops.isEmpty || (!b.stops.isEmpty && progress >= 0.5)
            var selected = useEnd ? b : a
            if operation == .transition { _ = selected.clampStops(space: space) }
            return [selected.value, .color(selected.firstColor)]
        }

        func mix(_ x: Double, _ y: Double) -> Double {
            x.addingProduct(y - x, progress).clampedFinite
        }
        func point(_ x: Point2, _ y: Point2) -> Point2 {
            .init(x: mix(x.x, y.x), y: mix(x.y, y.y))
        }
        func channel(_ x: Double, _ y: Double) -> Double {
            switch operation {
            case .transition: mix(x.clampedFinite(0...1), y.clampedFinite(0...1))
            case .setTo: mix(x, y)
            case .offset: (x + y * progress).clampedFinite
            }
        }
        for index in a.stops.indices {
            let x = space.sourceComponents(of: a.stops[index].color)
            let y = space.sourceComponents(of: b.stops[index].color)
            let color = ColorValue(red: channel(x.red, y.red), green: channel(x.green, y.green),
                                   blue: channel(x.blue, y.blue), alpha: channel(x.alpha, y.alpha))
            a.stops[index].color = space.color(fromSource: color)
            if operation != .offset {
                a.stops[index].position = mix(a.stops[index].position, b.stops[index].position)
            }
        }
        if operation != .offset {
            a.start = point(a.start, b.start)
            a.end = point(a.end, b.end)
            a.ratio = mix(a.ratio, b.ratio)
        }
        return [a.value, .color(a.firstColor)]
    }
}

extension StandardPatches {
    static let gradientTransition = PatchDefinition(kind: LayerGradient.transitionKind, name: "Gradient Transition", category: .animation,
        summary: "Blends matching gradients and switches between different shapes or stop counts halfway through.",
        inputs: [PortSpec("progress", "Progress", .number), PortSpec("start", "Start", .json, .color(.black)),
                 PortSpec("end", "End", .json, .color(.white)), colorSpacePort],
        outputs: [PortSpec("gradient", "Gradient", .json), PortSpec("color", "First Color", .color)]
    ) { ctx in
        ctx.outputs = LayerGradient.blend(ctx.inputs[1], ctx.inputs[2], progress: ctx.number(0),
                                          space: OrigamiColorSpace(ctx.inputs[3]), operation: .transition)
    }

    static let gradientCombiner = PatchDefinition(kind: LayerGradient.combinerKind, name: "Gradient Property Combiner", category: .math,
        summary: "Blends a gradient toward a target or adds an offset to each matching stop’s color.",
        inputs: [PortSpec("progress", "Progress", .number), PortSpec("value", "Value", .json, .color(.black)),
                 PortSpec("type", "Type", .number), PortSpec("start", "Start Value", .json, .color(.black)), colorSpacePort],
        outputs: [PortSpec("gradient", "Gradient", .json), PortSpec("color", "First Color", .color)]
    ) { ctx in
        ctx.outputs = LayerGradient.blend(ctx.inputs[3], ctx.inputs[1], progress: ctx.number(0),
                                          space: OrigamiColorSpace(ctx.inputs[4]),
                                          operation: OrigamiAnimation.integer(ctx.number(2)) == 1 ? .offset : .setTo)
    }
}
