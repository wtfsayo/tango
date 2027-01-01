import PaperModel

extension OrigamiArithmetic {
    package enum Operation: String, CaseIterable, Sendable {
        case add = "origamiAdd", subtract = "origamiSubtract", multiply = "origamiMultiply", divide = "origamiDivide"

        package var name: String {
            switch self {
            case .add: "Add"
            case .subtract: "Subtract"
            case .multiply: "Multiply"
            case .divide: "Divide"
            }
        }

        func apply(_ a: SIMD4<Double>, _ b: SIMD4<Double>) -> SIMD4<Double> {
            switch self {
            case .add: a + b
            case .subtract: a - b
            case .multiply: a * b
            case .divide: a / b
            }
        }
    }

    private func input(_ index: Int) -> Operand {
        inputs.indices.contains(index) ? inputs[index] : evaluation
    }

    func ports(count: Int) -> NodePorts {
        let ports = (0..<count).map { i in
            let operand = input(i)
            return Port(id: "value\(i)", name: "Value \(i)", type: operand.type, defaultValue: operand.zero)
        }
        return NodePorts(inputs: ports, outputs: [Port(id: "result", name: "Result", type: output.type, defaultValue: output.zero)])
    }

    // MathPatch folds in declaration order, cleaning each intermediate result.
    // Short loops wrap; valueAtLoopIndex reads false (numeric zero) for an empty loop.
    func evaluate(_ operation: Operation, loops: [[Value]]) -> [[Value]] {
        let space: OrigamiColorSpace = displayP3 ? .displayP3 : .sRGB
        let count = loops.reduce(1) { max($0, $1.count) }
        return (0..<count).map { row in
            var result = SIMD4<Double>.zero
            for (index, loop) in loops.enumerated() {
                let value = loop.isEmpty ? .number(0) : loop[row % loop.count]
                let operand = input(index)
                var rhs = operand.components(value, space: space)
                // COLOR is a GradientColor, not the legacy VEC4. Its Float
                // conversion tests presence, and it has no VEC2/3 conversion.
                if operand == .color, !loop.isEmpty {
                    switch evaluation {
                    case .number, .index: rhs.x = 1
                    case .point, .vector3: rhs = .zero
                    default: break
                    }
                }
                if evaluation == .index { rhs.x = Double(OrigamiAnimation.integer(rhs.x)) }
                if index == 0 {
                    result = rhs
                } else {
                    result = operation.apply(result, rhs)
                    for i in 0..<4 where !result[i].isFinite { result[i] = 0 }
                    if evaluation == .index { result.x = result.x.rounded(.towardZero) }
                }
            }
            // A generic VEC4 result on a legacy color patch is still four raw
            // channels. Only a declared color socket converts back to sRGB.
            switch evaluation {
            case .number, .index, .spacingAxis: result = .init(repeating: result.x)
            case .point, .size, .spacing: result.z = 0; result.w = 0
            case .vector3: result.w = 0
            case .vector4, .legacyColor, .color: break
            }
            return [output.value(result, space: space)]
        }
    }
}

extension OrigamiArithmetic.Operand {
    package var type: PortType {
        switch self {
        case .number, .index: .number
        case .point: .point
        case .size: .size
        case .vector3, .vector4, .spacingAxis, .spacing: .array
        case .legacyColor, .color: .color
        }
    }

    var zero: Value { self == .color ? .color(.black) : value(.zero, space: .sRGB) }

    func components(_ value: Value, space: OrigamiColorSpace) -> SIMD4<Double> {
        switch value {
        case let .point(p): return .init(p.x, p.y, 0, 0)
        case let .size(s): return .init(s.width, s.height, 0, 0)
        case let .color(c):
            let source = space.sourceComponents(of: c)
            return .init(source.red, source.green, source.blue, source.alpha)
        case let .array(parts):
            if self == .spacingAxis { return .init(repeating: OrigamiSpacing.scalar(value)) }
            if self == .spacing, parts.count == 2 {
                return .init(OrigamiSpacing.scalar(parts[0]), OrigamiSpacing.scalar(parts[1]), 0, 0)
            }
            var vector = SIMD4<Double>.zero
            for i in 0..<min(parts.count, self == .vector3 ? 3 : 4) { vector[i] = parts[i].numberValue }
            return vector
        default: return .init(repeating: value.numberValue)
        }
    }

    func value(_ v: SIMD4<Double>, space: OrigamiColorSpace) -> Value {
        switch self {
        case .number: .number(v.x)
        case .index: .number(Double(OrigamiAnimation.integer(v.x)))
        case .point: .point(.init(x: v.x, y: v.y))
        case .size: .size(.init(width: v.x, height: v.y))
        case .vector3: .array([.number(v.x), .number(v.y), .number(v.z)])
        case .vector4: .array([.number(v.x), .number(v.y), .number(v.z), .number(v.w)])
        case .legacyColor, .color: .color(space.color(fromSource: .init(red: v.x, green: v.y, blue: v.z, alpha: v.w)))
        case .spacingAxis: OrigamiSpacing.axis(amount: v.x)
        case .spacing: .array([OrigamiSpacing.axis(amount: v.x), OrigamiSpacing.axis(amount: v.y)])
        }
    }
}

extension StandardPatches {
    static let origamiArithmetic = OrigamiArithmetic.Operation.allCases.map { operation in
        PatchDefinition(kind: operation.rawValue, name: operation.name + " (Origami)", category: .math,
            summary: "\(operation.name) the inputs in order, component by component.",
            inputs: [PortSpec("value", "Value", .point)], outputs: [PortSpec("result", "Result", .point)],
            variableInputs: VariableInputs(standard: 2, range: 2...100)
        ).wholeLoop { ctx in
            let math = ctx.origamiArithmetic ?? OrigamiArithmetic(inputs: [], evaluation: .point, output: .point, displayP3: false)
            ctx.outputs = math.evaluate(operation, loops: ctx.inputs)
        }
    }
}
