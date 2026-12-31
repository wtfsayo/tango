import Foundation
import PaperModel

extension StandardPatches {
    static let origamiPresentation: [PatchDefinition] = [
        PatchDefinition(kind: "splitInsets", name: "Split Insets", category: .math,
            summary: "Separates clockwise insets into four distances.",
            inputs: [PortSpec("edges", "Edges", .array)],
            outputs: [PortSpec("top", "Top", .number), PortSpec("right", "Right", .number),
                      PortSpec("bottom", "Bottom", .number), PortSpec("left", "Left", .number)]) { ctx in
            let edges = ctx.inputs[0].arrayValue
            for i in 0..<4 { ctx.outputs[i] = .number(edges.indices.contains(i) ? edges[i].numberValue : 0) }
        },
        PatchDefinition(kind: "transition3D", name: "3D Transition", category: .animation,
            summary: "Interpolates between two 3D vectors.",
            inputs: [SpatialPatches.number("progress", "Progress"), SpatialPatches.vector("start", "Start"),
                     SpatialPatches.vector("end", "End", .init(repeating: 1))],
            outputs: [SpatialPatches.vector("value", "Value")]) { ctx in
            let start = SpatialPatches.read(ctx.inputs[1]), end = SpatialPatches.read(ctx.inputs[2])
            ctx.outputs[0] = SpatialPatches.pack(start + (end - start) * ctx.number(0))
        },
        PatchDefinition(kind: "edgeInsets", name: "Edges", category: .math,
            summary: "Combines four margins in top, right, bottom, left order.",
            inputs: [PortSpec("top", "Top", .number), PortSpec("right", "Right", .number),
                     PortSpec("bottom", "Bottom", .number), PortSpec("left", "Left", .number)],
            outputs: [PortSpec("edges", "Edges", .array)]) { ctx in ctx.outputs[0] = .array(ctx.inputs) },
        PatchDefinition(kind: "keyboardInfo", name: "Keyboard Height", category: .input,
            summary: "Reports the space covered by the software keyboard in prototype points.",
            outputs: [PortSpec("height", "Height", .number)]).device(nil, outputs: ["keyboard.height"]),
        PatchDefinition(kind: "layoutDirection", name: "Layout Direction", category: .utility,
            summary: "Switches between vertical, horizontal and wrapping layouts.",
            inputs: [PortSpec("direction", "Direction", .number)],
            outputs: [PortSpec("layout", "Layout", .text), PortSpec("axis", "Axis", .text)]) { ctx in
            ctx.outputs[0] = .text(ctx.number(0) == 2 ? "Grid" : "Stack")
            ctx.outputs[1] = .text(ctx.number(0) == 1 ? "Horizontal" : "Vertical")
        },
        PatchDefinition(kind: "materialTint", name: "Material Tint", category: .math,
            summary: "Tints a blurred background light or dark.",
            inputs: [PortSpec("appearance", "Appearance", .number), PortSpec("fade", "Fade", .number, .number(0.5))],
            outputs: [PortSpec("color", "Color", .color)]) { ctx in
            ctx.outputs[0] = .color(ColorValue(white: ctx.number(0) == 2 ? 0 : 1, alpha: ctx.number(1).clampedFinite(0...1)))
        },
        PatchDefinition(kind: "shimmerProgress", name: "Shimmer", category: .animation,
            summary: "Sweeps a highlight across a view when triggered.",
            inputs: [PortSpec("trigger", "Shimmer", .pulse), PortSpec("speed", "Speed", .number, .number(400)),
                     PortSpec("width", "Width", .number, .number(375)), PortSpec("length", "Length", .number, .number(0.5))],
            outputs: [PortSpec("progress", "Progress", .number, .number(-1)), PortSpec("active", "Shimmering", .bool)]) { ctx in
            if ctx.pulse(0) { ctx.state = ctx.time }
            let distance = max(1, ctx.number(2)) * (1 + ctx.number(3).clampedFinite(0...1))
            let progress = ctx.state(as: Double.self).map { (ctx.time - $0) * max(1, ctx.number(1)) / distance } ?? 1
            ctx.outputs[0] = .number(progress < 1 ? progress : -1)
            ctx.outputs[1] = .bool(progress < 1)
            ctx.wantsNextFrame = progress < 1
        },
        PatchDefinition(kind: "elapsedTime", name: "Elapsed Time", category: .data,
            summary: "Formats a video time as minutes and seconds.", inputs: [PortSpec("time", "Time", .number)],
            outputs: [PortSpec("text", "Text", .text)]) { ctx in
            let seconds = max(0, ctx.number(0).whole)
            ctx.outputs[0] = .text(String(format: "%02ld:%02ld", seconds / 60, seconds % 60))
        },
        PatchDefinition(kind: "textStyle", name: "Text Style", category: .data,
            summary: "Styles a range of characters in a text view.",
            inputs: [PortSpec("start", "Range Start", .number), PortSpec("length", "Range Length", .number, .number(1)),
                     PortSpec("font", "Font Name", .text), PortSpec("size", "Font Size", .number, .number(17)),
                     PortSpec("color", "Text Color", .color), PortSpec("background", "Background Color", .color, .color(.clear)),
                     PortSpec("stroke", "Stroke Color", .color), PortSpec("width", "Stroke Width", .number),
                     PortSpec("spacing", "Character Spacing", .number), PortSpec("decoration", "Decoration", .number),
                     PortSpec("transform", "Transform", .number)], outputs: [PortSpec("style", "Style", .array)]) { ctx in
            ctx.outputs[0] = .array([.array(ctx.inputs)])
        },
        PatchDefinition(kind: "textStyles", name: "Text Style Builder", category: .data,
            summary: "Combines range styles in order. Later styles take precedence.",
            inputs: [PortSpec("style", "Style", .array)], outputs: [PortSpec("styles", "Styles", .array)],
            variableInputs: VariableInputs(standard: 3, range: 1...24)) { ctx in
            ctx.outputs[0] = .array(ctx.inputs.flatMap(\.arrayValue))
        },
    ]
}
