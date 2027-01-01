import Foundation
import PaperModel

// Origami's Index is a distinct arithmetic type. Keep those variants separate so
// both fractional cables and intermediate results are converted after reopening.
extension StandardPatches {
    static let origamiScalarSignals: [PatchDefinition] = [
        PatchDefinition(kind: "origamiSine", name: "Sine", category: .math,
            summary: "Returns the sine of an angle in degrees.", inputs: [PortSpec("angle", "Angle", .number)],
            outputs: [PortSpec("sine", "Sine", .number)]
        ) { ctx in ctx.outputs[0] = ScalarMath.finite(sin(ctx.number(0) * .pi / 180)) },
        PatchDefinition(kind: "origamiCosine", name: "Cosine", category: .math,
            summary: "Returns the cosine of an angle in degrees.", inputs: [PortSpec("angle", "Angle", .number)],
            outputs: [PortSpec("cosine", "Cosine", .number, .number(1))]
        ) { ctx in ctx.outputs[0] = ScalarMath.finite(cos(ctx.number(0) * .pi / 180)) },
        // An Integer Splitter: a wireless Broadcaster or Receiver, a Value or a group port.
        // BaseSplitterPatch::evaluateType writes each row it cannot pass as is through
        // Value::asType(INTEGER), floatToInteger (splitter.h, value.cpp ToIntegerVisitor).
        PatchDefinition(kind: "origamiValueIndex", name: "Value (Index)", category: .utility,
            summary: "Passes a value on as a whole number.", inputs: [PortSpec("value", "Value", .number)],
            outputs: [PortSpec("value", "Value", .number)]
        ) { ctx in ctx.outputs[0] = ScalarMath.operand(ctx.inputs[0], true) },
    ] + scalarVariants(index: false) + scalarVariants(index: true)

    private static func scalarVariants(index: Bool) -> [PatchDefinition] {
        let suffix = index ? "Index" : ""
        let label = index ? " (Index)" : ""
        let math: [PortType] = index ? [.number] : blendable + [.array]
        let values = index ? [PortType.number] : loopValue + [.array, .pulse]
        return [
            PatchDefinition(kind: "origamiLength" + suffix, name: "Length" + label, category: .math,
                summary: "Measures distance from zero across all components.", inputs: [.generic("value", "Value")],
                outputs: [PortSpec("length", "Length", .number)], genericTypes: math
            ) { ctx in ctx.outputs[0] = ScalarMath.finite(ScalarMath.length(ScalarMath.operand(ctx.inputs[0], index))) },
            PatchDefinition(kind: "origamiSquareRoot" + suffix, name: "Square Root" + label, category: .math,
                summary: "Takes the square root of each component, using zero for negative values.",
                inputs: [.generic("value", "Value")], outputs: [.generic("result", "Result")], genericTypes: math
            ) { ctx in
                let value = ScalarMath.operand(ctx.inputs[0], index)
                ctx.outputs[0] = ScalarMath.components(value, value) { a, _ in
                    let root = max(0, a).squareRoot()
                    guard root.isFinite else { return 0 }
                    return index ? root.rounded(.towardZero) : root
                }
            },
            PatchDefinition(kind: "origamiPower" + suffix, name: "Power" + label, category: .math,
                summary: "Raises the first input to each successive power, from left to right.",
                inputs: [.generic("value", "Value")], outputs: [.generic("result", "Result", .number(1))],
                genericTypes: math, variableInputs: VariableInputs(standard: 2, range: 2...100)
            ).wholeLoop { ctx in
                ctx.outputs = (0..<ctx.scalarCount).map { row in
                    var result = ScalarMath.operand(ctx.scalar(0, row), index)
                    for input in ctx.inputs.indices.dropFirst() {
                        let exponent = ScalarMath.operand(ctx.scalar(input, row), index)
                        result = ScalarMath.components(result, exponent) { a, b in
                            let power = pow(a, b)
                            guard power.isFinite else { return 0 }
                            return index ? power.rounded(.towardZero) : power
                        }
                    }
                    return [result]
                }
            },
            PatchDefinition(kind: "origamiCombinerBasic" + suffix, name: "Layer Property Combiner" + label, category: .utility,
                summary: "Switches from Start to Value when Progress reaches halfway.",
                inputs: [PortSpec("progress", "Progress", .number), .generic("value", "Value"), .generic("start", "Start")],
                outputs: [.generic("value", "Value")], genericTypes: values
            ).wholeLoop { ctx in
                ctx.outputs = (0..<ctx.scalarCount).map { row in
                    let selected = ctx.scalar(0, row, type: .number).numberValue >= 0.5 ? 1 : 2
                    return [ScalarMath.operand(ctx.scalar(selected, row), index)]
                }
            },
        ] + [false, true].map { legacy -> PatchDefinition in
            let version = legacy ? "Legacy" : ""
            return PatchDefinition(kind: "origamiOptionEquals" + version + suffix,
                name: "Option Equals" + (legacy ? " (Legacy)" : "") + label, category: .state,
                summary: "Finds the first matching option. A miss returns " + (legacy ? "the option count." : "−1."),
                inputs: [.generic("value", "Value"), .generic("choice", "Choice")],
                outputs: [PortSpec("option", "Option", .number), PortSpec("equals", "Equals", .bool)],
                genericTypes: values, variableInputs: VariableInputs(standard: 3, range: 2...100)
            ).wholeLoop { ctx in
                ctx.outputs = (0..<ctx.scalarCount).map { row in
                    let value = ScalarMath.operand(ctx.scalar(0, row), index)
                    for input in ctx.inputs.indices.dropFirst() {
                        let option = ScalarMath.operand(ctx.scalar(input, row), index)
                        if index ? value == option : ScalarMath.equal(value, option) {
                            return [.number(Double(input - 1)), .bool(true)]
                        }
                    }
                    return [.number(legacy ? Double(ctx.inputs.count - 1) : -1), .bool(false)]
                }
            }
        }
    }
}

// Multi-input patches use EvalPatchInstance's minimum of one row. An empty
// input reads nullValue() (false) rather than cancelling all the other rows.
private extension LoopContext {
    var scalarCount: Int { inputs.reduce(1) { max($0, $1.count) } }

    func scalar(_ input: Int, _ row: Int, type: PortType? = nil) -> Value {
        let loop = inputs[input]
        if !loop.isEmpty { return loop[row % loop.count] }
        switch type ?? valueType {
        case .text: return .text("0")
        case .color: return .color(.clear)
        case .json: return .bool(false)
        default: return .defaultValue(for: type ?? valueType)
        }
    }
}

enum ScalarMath {
    static func operand(_ value: Value, _ index: Bool) -> Value {
        index ? .number(Double(OrigamiAnimation.integer(value.numberValue))) : value
    }

    static func finite(_ number: Double) -> Value { .number(number.isFinite ? number : 0) }

    static func length(_ value: Value) -> Double {
        switch value {
        case let .point(p): return sqrt(p.x * p.x + p.y * p.y)
        case let .size(s): return sqrt(s.width * s.width + s.height * s.height)
        case let .color(c): return sqrt(c.red * c.red + c.green * c.green + c.blue * c.blue + c.alpha * c.alpha)
        case let .array(v): return sqrt(v.reduce(0.0) { $0 + $1.numberValue * $1.numberValue })
        default: return abs(value.numberValue)
        }
    }

    static func components(_ lhs: Value, _ rhs: Value, _ apply: (Double, Double) -> Double) -> Value {
        switch (lhs, rhs) {
        case let (.point(a), .point(b)):
            return .point(.init(x: apply(a.x, b.x), y: apply(a.y, b.y)))
        case let (.size(a), .size(b)):
            return .size(.init(width: apply(a.width, b.width), height: apply(a.height, b.height)))
        case let (.color(a), .color(b)):
            return .color(.init(red: apply(a.red, b.red), green: apply(a.green, b.green),
                                blue: apply(a.blue, b.blue), alpha: apply(a.alpha, b.alpha)))
        case let (.array(a), .array(b)):
            return .array((0..<max(a.count, b.count)).map { i in
                .number(apply(i < a.count ? a[i].numberValue : 0, i < b.count ? b[i].numberValue : 0))
            })
        default: return .number(apply(lhs.numberValue, rhs.numberValue))
        }
    }

    // diamond::math::FloatsEqual uses relative machine epsilon, not a user tolerance.
    static func equal(_ lhs: Value, _ rhs: Value) -> Bool {
        func close(_ a: Double, _ b: Double) -> Bool {
            let difference = abs(a - b)
            return difference < Double.ulpOfOne * abs(a + b) || difference < Double.leastNormalMagnitude
        }
        switch (lhs, rhs) {
        case let (.number(a), .number(b)): return close(a, b)
        case let (.point(a), .point(b)): return close(a.x, b.x) && close(a.y, b.y)
        case let (.size(a), .size(b)): return close(a.width, b.width) && close(a.height, b.height)
        case let (.color(a), .color(b)):
            return close(a.red, b.red) && close(a.green, b.green) && close(a.blue, b.blue) && close(a.alpha, b.alpha)
        case let (.text(a), .text(b)): return a.utf8.elementsEqual(b.utf8)
        case let (.array(a), .array(b)): return a.elementsEqual(b, by: equal)
        default: return lhs == rhs
        }
    }
}
