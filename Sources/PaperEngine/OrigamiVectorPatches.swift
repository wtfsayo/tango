import PaperModel

/// Keep each spacing's mode and stored distance together. A pair is two such
/// arrays, never two loop rows. Only a numeric consumer drops the mode.
package enum OrigamiSpacing {
    package static func axis(mode: UInt64 = 0, amount: Double = 0) -> Value {
        .array([.number(Double(mode)), .number(amount)])
    }

    package static let zero = axis()
    package static let zeroPair = Value.array([zero, zero])

    package static func pair(_ value: Value) -> Value {
        switch value {
        case let .array(parts) where parts.count == 2 && parts[0].type == .array: return value
        case let .array(parts) where parts.count == 2: return .array([value, value])
        case let .array(parts) where parts.count >= 3:
            return .array([axis(amount: parts[0].numberValue), axis(amount: parts[1].numberValue)])
        case let .point(p): return .array([axis(amount: p.x), axis(amount: p.y)])
        case let .size(s): return .array([axis(amount: s.width), axis(amount: s.height)])
        default:
            let fixed = axis(amount: value.numberValue)
            return .array([fixed, fixed])
        }
    }

    package static func distribution(_ axis: Value, alignment: Double) -> String {
        switch axis.arrayValue.first?.numberValue {
        case 1: "Space Between"
        case 2: "Space Evenly"
        default: alignment < 1.0 / 3 ? "Start" : alignment > 2.0 / 3 ? "End" : "Center"
        }
    }

    package static func scalar(_ axis: Value) -> Double {
        let fields = axis.arrayValue
        return fields.count == 2 && fields[0].numberValue == 0 ? fields[1].numberValue : 0
    }
}

/// The FloatVec4 conversion used by the make/get patches. A scalar repeats;
/// a shorter vector gains zero coordinates rather than repeating X.
package enum OrigamiVec4 {
    package static func read(_ value: Value) -> Value {
        switch value {
        case let .array(parts) where parts.count == 4: return value
        case let .array(parts):
            return .array((0..<4).map { $0 < parts.count ? .number(parts[$0].numberValue) : .number(0) })
        case let .color(c): return .array([c.red, c.green, c.blue, c.alpha].map(Value.number))
        case let .point(p): return .array([.number(p.x), .number(p.y), .number(0), .number(0)])
        case let .size(s): return .array([.number(s.width), .number(s.height), .number(0), .number(0)])
        default: return .array(Array(repeating: .number(value.converted(to: .number).numberValue), count: 4))
        }
    }
}

extension StandardPatches {
    // Unlike ordinary Tango loop lifting, a builder reads zero from an empty
    // input and writes at least one row. Unpack follows its single input exactly.
    private static func vectorBuilder(_ kind: String, _ name: String, _ inputs: [PortSpec], _ output: PortSpec,
                                      empty: Value = .number(0)) -> PatchDefinition {
        PatchDefinition(kind: kind, name: name, category: .math,
            summary: "Combines \(inputs.map(\.name).joined(separator: ", ")) in source order.",
            inputs: inputs, outputs: [output]).wholeLoop { ctx in
                let rows = ctx.inputs.reduce(1) { max($0, $1.count) }
                ctx.outputs = (0..<rows).map { row in
                    [.array(ctx.inputs.map { $0.isEmpty ? empty : $0[row % $0.count] })]
                }
            }
    }

    static let origamiVectors: [PatchDefinition] = {
        let vector = PortSpec("vector", "Vector", .array, .array(Array(repeating: .number(0), count: 4)))
        let spacing = PortSpec("spacing", "Spacing", .array, OrigamiSpacing.zeroPair)
        let axes = [PortSpec("x", "X", .array, OrigamiSpacing.zero), PortSpec("y", "Y", .array, OrigamiSpacing.zero)]
        var patches: [PatchDefinition] = []
        for (suffix, name, labels) in [("Vec4", "Point 4D", ["X", "Y", "Z", "W"]),
                                       ("Edges", "Edges", ["T", "R", "B", "L"]),
                                       ("Corners", "Corner Radius", ["TL", "TR", "BL", "BR"])] {
            let components = labels.map { PortSpec($0.lowercased(), $0, .number) }
            patches.append(vectorBuilder("origamiMake" + suffix, name, components, vector))
            patches.append(PatchDefinition(kind: "origamiGet" + suffix, name: name + " Unpack", category: .math,
                summary: "Separates \(name) into \(labels.joined(separator: ", ")).",
                inputs: [vector], outputs: components) { ctx in
                    let values = ctx.inputs[0].arrayValue
                    for i in 0..<4 { ctx.outputs[i] = i < values.count ? .number(values[i].numberValue) : .number(0) }
                })
        }
        patches.append(PatchDefinition(kind: "origamiGetSize", name: "Size Unpack", category: .math,
            summary: "Reads the width and height of a size.", inputs: [PortSpec("size", "Size", .size)],
            outputs: [PortSpec("width", "W", .number), PortSpec("height", "H", .number)]) { ctx in
                let size = ctx.inputs[0].sizeValue
                ctx.outputs[0] = .number(size.width)
                ctx.outputs[1] = .number(size.height)
            })
        patches.append(PatchDefinition(kind: "origamiVectorValue", name: "Vector Value", category: .math,
            summary: "Converts a number, point, size or vector to four coordinates.",
            inputs: [PortSpec("value", "Value", .json, .number(0))],
            outputs: [vector, PortSpec("point", "Point", .point)]) { ctx in
                let vector = OrigamiVec4.read(ctx.inputs[0])
                ctx.outputs[0] = vector
                ctx.outputs[1] = .point(.init(x: vector.arrayValue[0].numberValue, y: vector.arrayValue[1].numberValue))
            })
        patches.append(vectorBuilder("origamiMakeSpacingVec2", "Spacing", axes, spacing, empty: OrigamiSpacing.zero))
        patches.append(PatchDefinition(kind: "origamiGetSpacingVec2", name: "Spacing Unpack", category: .utility,
            summary: "Separates horizontal and vertical spacing, including each distribution mode.",
            inputs: [spacing], outputs: axes) { ctx in
                let pair = ctx.inputs[0].arrayValue
                for i in 0..<2 { ctx.outputs[i] = i < pair.count && pair[i].type == .array ? pair[i] : OrigamiSpacing.zero }
            })
        patches.append(PatchDefinition(kind: "origamiSpacingAxis", name: "Spacing Axis", category: .utility,
            summary: "Sets a distance and a distribution mode for one axis.",
            inputs: [PortSpec("amount", "Distance", .number), PortSpec("mode", "Mode", .text, .text("Fixed"), options: ["Fixed", "Between", "Around"])],
            outputs: [PortSpec("axis", "Axis", .array, OrigamiSpacing.zero)]) { ctx in
                let mode = ctx.inputs[1].textValue
                ctx.outputs[0] = OrigamiSpacing.axis(mode: mode == "Between" ? 1 : mode == "Around" ? 2 : 0, amount: ctx.number(0))
            })
        patches.append(PatchDefinition(kind: "origamiSpacingLayout", name: "Spacing Layout", category: .utility,
            summary: "Reads a spacing value along a stack’s current axis.",
            inputs: [PortSpec("value", "Value", .json, OrigamiSpacing.zeroPair),
                     PortSpec("axis", "Axis", .text, .text("Horizontal"), options: ["Horizontal", "Vertical"]),
                     PortSpec("alignment", "Alignment", .point)],
            outputs: [PortSpec("amount", "Distance", .number), PortSpec("distribution", "Distribution", .text),
                      PortSpec("size", "Size", .size), spacing, PortSpec("selected", "Selected", .array, OrigamiSpacing.zero),
                      PortSpec("crossAlignment", "Cross Alignment", .text)]) { ctx in
                let value = OrigamiSpacing.pair(ctx.inputs[0]), pair = value.arrayValue
                let vertical = ctx.inputs[1].textValue == "Vertical"
                let axis = pair[vertical ? 1 : 0]
                ctx.outputs[0] = .number(OrigamiSpacing.scalar(axis))
                ctx.outputs[1] = .text(OrigamiSpacing.distribution(axis, alignment: vertical ? ctx.point(2).y : ctx.point(2).x))
                ctx.outputs[2] = .size(.init(width: OrigamiSpacing.scalar(pair[0]), height: OrigamiSpacing.scalar(pair[1])))
                ctx.outputs[3] = value
                ctx.outputs[4] = axis
                ctx.outputs[5] = .text(OrigamiSpacing.distribution(OrigamiSpacing.zero, alignment: vertical ? ctx.point(2).x : ctx.point(2).y))
            })
        return patches
    }()
}
