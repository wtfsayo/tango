import Foundation
import PaperModel

package enum OrigamiDimensionMode: UInt64, CaseIterable {
    case fixed, auto, grow, percent

    package init(raw: UInt64) {
        self = Self(rawValue: raw) ?? .fixed
    }

    package var text: String {
        switch self {
        case .fixed: "Fixed"
        case .auto: "Auto"
        case .grow: "Grow"
        case .percent: "Percent"
        }
    }
}

// Origami's ComparePatch (Engine/builtins/math_patch.h evaluateEquals, math_operators.h):
// 2 to 100 inputs of one type, each compared with the input above it, on only when every
// pair holds. Equals Exactly (eq_op) takes any type and uses that type's own operator==
// (foundation/types.h); the ordering operators (is_ifb) take Number, Index and Boolean.
extension StandardPatches {
    static let origamiComparisons: [PatchDefinition] = {
        let variable = VariableInputs(standard: 2, range: 2...100)
        let result = { (initial: Bool) in PortSpec("result", "Result", .bool, .bool(initial)) }
        var patches = [
            PatchDefinition(kind: "origamiEqualsExactly", name: "Equals Exactly", category: .logic,
                summary: "On when every input equals the one above it, compared as its own type.",
                inputs: [.generic("value", "Value")], outputs: [result(true)],
                genericTypes: [.number, .bool, .pulse, .text, .color, .point, .size, .array, .json], variableInputs: variable
            ).wholeLoop { ctx in
                let type = ctx.valueType
                OrigamiComparison.evaluate(&ctx, type: type) { a, b, _, _ in OrigamiComparison.same(a, b, type: type) }
            },
            PatchDefinition(kind: "origamiEqualsExactlyIndex", name: "Equals Exactly (Index)", category: .logic,
                summary: "On when every input equals the one above it, as whole numbers.",
                inputs: [PortSpec("value", "Value", .number)], outputs: [result(true)], variableInputs: variable
            ).wholeLoop { ctx in
                OrigamiComparison.evaluate(&ctx, type: .number) { a, b, _, _ in OrigamiComparison.index(a) == OrigamiComparison.index(b) }
            },
            PatchDefinition(kind: "origamiEqualsExactlyDimension", name: "Equals Exactly (Size)", category: .logic,
                summary: "On when every size equals the one above it in both its amount and its sizing mode.",
                inputs: [PortSpec("modes", "Modes", .array, .array([])), .generic("value", "Value")], outputs: [result(true)],
                genericTypes: [.size, .number], variableInputs: variable
            ).wholeLoop { ctx in
                let type = ctx.valueType
                let modes = ctx.inputs[0]
                OrigamiComparison.evaluate(&ctx, type: type, first: 1) { a, b, input, row in
                    let current = modes.isEmpty ? .array([]) : modes[row % modes.count]
                    return OrigamiComparison.sameDimension(a, b, modes: current, previous: input - 2, current: input - 1)
                }
            },
        ]
        let ordered: [(String, String, String, Bool, @Sendable (Double, Double) -> Bool)] = [
            ("origamiGreater", "Greater Than", "greater than", false, { $0 > $1 }),
            ("origamiLess", "Less Than", "less than", false, { $0 < $1 }),
            ("origamiGreaterEqual", "Greater or Equal", "greater than or equal to", true, { $0 >= $1 }),
            ("origamiLessEqual", "Less or Equal", "less than or equal to", true, { $0 <= $1 }),
        ]
        for (kind, name, phrase, initial, holds) in ordered {
            for index in [false, true] {
                patches.append(PatchDefinition(kind: kind + (index ? "Index" : ""), name: name + (index ? " (Index)" : ""),
                    category: .logic, summary: "On when every input is \(phrase) the one below it\(index ? ", as whole numbers" : "").",
                    inputs: [PortSpec("value", "Value", .number)], outputs: [result(initial)], variableInputs: variable
                ).wholeLoop { ctx in
                    OrigamiComparison.evaluate(&ctx, type: .number) { a, b, _, _ in
                        index ? holds(Double(OrigamiComparison.index(a)), Double(OrigamiComparison.index(b)))
                              : holds(a.numberValue, b.numberValue)
                    }
                })
            }
        }
        return patches
    }()
}

enum OrigamiComparison {
    /// One row per index of the longest input; shorter inputs repeat from their start. As
    /// EvalPatchInstance does, there is at least one row and an empty input reads
    /// nullValue() (false) converted to the compared type.
    static func evaluate(_ ctx: inout LoopContext, type: PortType, first: Int = 0,
                         _ holds: (Value, Value, Int, Int) -> Bool) {
        let rows = ctx.inputs.reduce(1) { max($0, $1.count) }
        let inputs = ctx.inputs.indices
        ctx.outputs = (0..<rows).map { row in
            var previous = value(ctx, first, row: row, type: type)
            for input in inputs where input > first {
                let current = value(ctx, input, row: row, type: type)
                guard holds(previous, current, input, row) else { return [.bool(false)] }
                previous = current
            }
            return [.bool(true)]
        }
    }

    static func value(_ ctx: LoopContext, _ input: Int, row: Int, type: PortType) -> Value {
        let loop = ctx.inputs[input]
        if !loop.isEmpty { return loop[row % loop.count] }
        switch type {
        case .text: return .text("0")
        case .color: return .color(.clear)
        case .json: return .bool(false)
        default: return .defaultValue(for: type)
        }
    }

    /// conversion::floatToInteger, as Value's Integer conversion reads a number.
    static func index(_ value: Value) -> Int { OrigamiAnimation.integer(value.numberValue) }

    /// diamond::math::FloatsEqual: equal within the rounding error of their sum.
    static func close(_ a: Double, _ b: Double) -> Bool {
        let difference = abs(a - b)
        return difference < Double.ulpOfOne * abs(a + b) || difference < Double.leastNormalMagnitude
    }

    /// eq_op for the Tango type the patch compares. Number (Float) and JSON (Unstructured's
    /// variant ==) are exact; points, sizes, vectors and colors compare each component with
    /// FloatsEqual; text compares bytes, as std::string does.
    static func same(_ lhs: Value, _ rhs: Value, type: PortType) -> Bool {
        switch (lhs, rhs) {
        case let (.number(a), .number(b)): return a == b
        case let (.point(a), .point(b)): return close(a.x, b.x) && close(a.y, b.y)
        case let (.size(a), .size(b)): return close(a.width, b.width) && close(a.height, b.height)
        case let (.color(a), .color(b)):
            return close(a.red, b.red) && close(a.green, b.green) && close(a.blue, b.blue) && close(a.alpha, b.alpha)
        case let (.array(a), .array(b)) where type == .array: return components(a, b)
        default: return exact(lhs, rhs)
        }
    }

    /// FloatVec3/FloatVec4 (and Spacing pairs of mode and amount): a missing component is
    /// zero, as converting a shorter vector gives.
    private static func components(_ a: [Value], _ b: [Value]) -> Bool {
        (0..<max(a.count, b.count)).allSatisfy { i in
            switch (i < a.count ? a[i] : nil, i < b.count ? b[i] : nil) {
            case let (.array(p)?, .array(q)?): components(p, q)
            case let (.array(p)?, nil): components(p, [])
            case let (nil, .array(q)?): components([], q)
            case let (.number(x)?, .number(y)?): close(x, y)
            case let (.number(x)?, nil), let (nil, .number(x)?): close(x, 0)
            case let (x?, y?): exact(x, y)
            default: false
            }
        }
    }

    private static func exact(_ lhs: Value, _ rhs: Value) -> Bool {
        switch (lhs, rhs) {
        case let (.text(a), .text(b)): return a.utf8.elementsEqual(b.utf8)
        case let (.array(a), .array(b)): return a.count == b.count && zip(a, b).allSatisfy { exact($0, $1) }
        case let (.object(a), .object(b)):
            return a.count == b.count && a.allSatisfy { key, value in b[key].map { exact(value, $0) } ?? false }
        default: return lhs == rhs
        }
    }

    /// Dimension and DimensionVec2 ==: each axis matches only in the same mode (Fixed 0,
    /// Auto 1, Grow 2, Percentage 3) with an amount within FloatsEqual. Modes lists one
    /// entry per compared input, a number or one number per axis; a missing one is Fixed.
    static func sameDimension(_ lhs: Value, _ rhs: Value, modes: Value, previous: Int, current: Int) -> Bool {
        let entries = modes.arrayValue
        func mode(_ input: Int, _ axis: Int) -> Double {
            guard entries.indices.contains(input) else { return 0 }
            let value: Value
            if case let .array(axes) = entries[input] {
                guard axes.indices.contains(axis) else { return 0 }
                value = axes[axis]
            } else {
                value = entries[input]
            }
            if case let .text(label) = value, let mode = OrigamiDimensionMode.allCases.first(where: { $0.text == label }) {
                return Double(mode.rawValue)
            }
            return value.numberValue
        }
        let amounts: [(Double, Double)]
        switch (lhs, rhs) {
        case let (.size(a), .size(b)): amounts = [(a.width, b.width), (a.height, b.height)]
        default: amounts = [(lhs.numberValue, rhs.numberValue)]
        }
        return amounts.indices.allSatisfy { axis in
            mode(previous, axis) == mode(current, axis) && close(amounts[axis].0, amounts[axis].1)
        }
    }
}
