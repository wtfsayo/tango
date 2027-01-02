import PaperModel

// Repeated interfaces and data collections (spec 7.4). Origami caps each port at
// 1,000 rows, including the retained output that the next pulse will mutate.
extension StandardPatches {
    static let origamiLoopLimit = 1_000
    private static let origamiLoopTypes = loopValue + [.array, .pulse]
    private static let origamiLoopOutputs: [PortSpec] = [.generic("loop", "Loop"), PortSpec("index", "Index", .number)]

    static let origamiLoopPatches: [PatchDefinition] = [
        PatchDefinition(kind: "origamiLoop", name: "Loop (Origami)", category: .loop,
            summary: "Counts from zero, up to 1,000 rows.",
            inputs: [PortSpec("count", "Count", .number, .number(5))], outputs: [PortSpec("index", "Index", .number)]
        ).wholeLoop { ctx in
            let count = OrigamiAnimation.integer(ctx.first(0)?.numberValue ?? 0)
            ctx.outputs = (0..<min(max(0, count), origamiLoopLimit)).map { [.number(Double($0))] }
        },
        PatchDefinition(kind: "origamiLoopCount", name: "Loop Count (Origami)", category: .loop,
            summary: "Counts up to 1,000 rows, including repeated values.",
            inputs: [.generic("loop", "Loop")], outputs: [PortSpec("count", "Count", .number)], genericTypes: origamiLoopTypes
        ).wholeLoop { ctx in
            ctx.outputs = [[.number(Double(min(ctx.inputs[0].count, origamiLoopLimit)))]]
        },
        PatchDefinition(kind: "origamiLoopOverArray", name: "Loop Over Array (Origami)", category: .loop,
            summary: "Reads every array in order and restarts the index for each array.",
            inputs: [PortSpec("array", "Array", .json, .array([]))],
            outputs: [PortSpec("value", "Items", .json), PortSpec("index", "Index", .number)]
        ).wholeLoop { ctx in
            ctx.outputs.removeAll(keepingCapacity: true)
            for input in ctx.inputs[0].prefix(origamiLoopLimit) {
                for (index, item) in input.arrayValue.prefix(origamiLoopLimit - ctx.outputs.count).enumerated() {
                    ctx.outputs.append([item, .number(Double(index))])
                }
                if ctx.outputs.count == origamiLoopLimit { break }
            }
        },
        PatchDefinition(kind: "origamiLoopToArray", name: "Loop to Array (Origami)", category: .loop,
            summary: "Collects loop items as JSON, storing vectors by component name.",
            inputs: [.generic("loop", "Loop")], outputs: [PortSpec("array", "Array", .array)], genericTypes: loopValue + [.array]
        ).wholeLoop { ctx in
            let space: OrigamiColorSpace = ctx.origamiArithmetic?.displayP3 == true ? .displayP3 : .sRGB
            let items = ctx.inputs[0].prefix(origamiLoopLimit).map { value -> Value in
                if let operand = ctx.origamiArithmetic?.evaluation, operand.type == ctx.valueType,
                   operand == .vector3 || operand == .vector4 || operand == .legacyColor {
                    let v = operand.components(value, space: space)
                    var result: [String: Value] = ["X": .number(v.x), "Y": .number(v.y), "Z": .number(v.z)]
                    if operand != .vector3 { result["W"] = .number(v.w) }
                    return .object(result)
                }
                return OrigamiJSON.stored(value)
            }
            ctx.outputs = [[.array(items)]]
        },
        PatchDefinition(kind: "origamiLoopAny", name: "Any (Origami)", category: .loop,
            summary: "Checks successive groups of rows for a true value. A group of −1 takes all remaining rows.",
            inputs: [PortSpec("loop", "Loop", .bool), PortSpec("grouping", "Grouping", .number, .number(-1))],
            outputs: [PortSpec("any", "Any", .bool)]
        ).wholeLoop { ctx in
            let rows = ctx.inputs[0].prefix(origamiLoopLimit)
            ctx.outputs.removeAll(keepingCapacity: true)
            var start = 0
            for group in ctx.inputs[1].prefix(origamiLoopLimit) {
                guard start < rows.count else { break }
                let count = OrigamiAnimation.integer(group.numberValue)
                // Diamond compares an unsigned end index to the input length.
                let end = count == -1 || count < -start ? rows.count : start + min(rows.count - start, count)
                let any = end > start && rows[start..<end].contains(where: \.boolValue)
                ctx.outputs.append([.bool(any)])
                start = max(start, end)
            }
            if ctx.outputs.isEmpty { ctx.outputs = [[.bool(false)]] }
        },
        origamiTotal(running: true),
        origamiTotal(running: false),
        PatchDefinition(kind: "origamiLoopSelect", name: "Loop Select (Origami)", category: .loop,
            summary: "Picks one row per index. Indices wrap in both directions, and an empty input supplies default values.",
            inputs: [.generic("loop", "Input"), PortSpec("indices", "Index Loop", .number)],
            outputs: origamiLoopOutputs, genericTypes: origamiLoopTypes
        ).wholeLoop { ctx in
            let values = ctx.inputs[0].prefix(origamiLoopLimit)
            let indices = ctx.inputs[1].prefix(origamiLoopLimit)
            if values.isEmpty {
                let operand = ctx.origamiArithmetic?.evaluation
                let fallback = ctx.valueType == .json ? OrigamiJSON.undefined : Value.defaultValue(for: ctx.valueType)
                let zero = operand?.type == ctx.valueType ? operand?.zero ?? fallback : fallback
                ctx.outputs = indices.indices.map { [zero, .number(Double($0))] }
            } else {
                ctx.outputs = indices.enumerated().map { row, value in
                    let offset = OrigamiAnimation.integer(value.numberValue) % values.count
                    return [values[offset < 0 ? offset + values.count : offset], .number(Double(row))]
                }
            }
        },
        PatchDefinition(kind: "loopJoin", name: "Loop Join", category: .loop,
            summary: "Joins whole loops in input order and numbers the result from zero.",
            inputs: [.generic("loop", "Loop")], outputs: origamiLoopOutputs,
            genericTypes: origamiLoopTypes, variableInputs: VariableInputs(standard: 2, range: 1...100)
        ).wholeLoop { ctx in
            ctx.outputs = ctx.inputs.joined().prefix(origamiLoopLimit).enumerated().map {
                [$0.element, .number(Double($0.offset))]
            }
        },
        PatchDefinition(kind: "origamiLoopFilter", name: "Loop Filter", category: .loop,
            summary: "Repeats each input row according to its include count. Extra counts do not add rows.",
            inputs: [.generic("loop", "Input"), PortSpec("include", "Include", .number, .number(1))],
            outputs: origamiLoopOutputs, genericTypes: origamiLoopTypes
        ).wholeLoop { ctx in
            let counts = ctx.inputs[1]
            ctx.outputs.removeAll(keepingCapacity: true)
            guard !counts.isEmpty else { return }
            for (index, value) in ctx.inputs[0].enumerated() {
                let count = OrigamiAnimation.integer(counts[index % counts.count].numberValue)
                guard count > 0 else { continue }
                for _ in 0..<min(count, origamiLoopLimit - ctx.outputs.count) {
                    ctx.outputs.append([value, .number(Double(ctx.outputs.count))])
                }
                if ctx.outputs.count == origamiLoopLimit { break }
            }
        },
        PatchDefinition(kind: "origamiLoopReverse", name: "Loop Reverse (Origami)", category: .loop,
            summary: "Reverses the order of the input rows.",
            inputs: [.generic("loop", "Loop")], outputs: [.generic("loop", "Loop")], genericTypes: origamiLoopTypes
        ).wholeLoop { ctx in
            ctx.outputs = ctx.inputs[0].prefix(origamiLoopLimit).reversed().map { [$0] }
        },
        PatchDefinition(kind: "origamiLoopDedupe", name: "Loop Dedupe (Origami)", category: .loop,
            summary: "Keeps the first row for each distinct value.",
            inputs: [.generic("loop", "Loop")], outputs: origamiLoopOutputs, genericTypes: origamiLoopTypes
        ).wholeLoop { ctx in
            var seen = Set<Value>()
            ctx.outputs.removeAll(keepingCapacity: true)
            for value in ctx.inputs[0].prefix(origamiLoopLimit) where seen.insert(value).inserted {
                ctx.outputs.append([value, .number(Double(ctx.outputs.count))])
            }
        },
        origamiMutation(.append, "Insert at End", "Appends every incoming item on each pulse."),
        origamiMutation(.insert, "Insert", "Inserts every incoming item before the selected row or appends them past the end."),
        origamiMutation(.shuffle, "Shuffle", "Shuffles the retained rows only when Shuffle pulses."),
        origamiMutation(.removeLast, "Remove Last", "Removes the final item on each pulse."),
        origamiMutation(.remove, "Remove", "Removes one item on each pulse. Negative indices count from the end."),
        origamiMutation(.replace, "Replace", "Replaces one item with every value in the incoming loop on each pulse."),
    ]

    private static func origamiTotal(running: Bool) -> PatchDefinition {
        PatchDefinition(kind: running ? "origamiLoopRunningTotal" : "origamiLoopSum",
            name: running ? "Running Total (Origami)" : "Loop Sum (Origami)", category: .loop,
            summary: running ? "Totals preceding rows, returning zero for an empty input." : "Adds the rows of a loop or joins their text.",
            inputs: [.generic("loop", "Input")], outputs: [running ? .generic("total", "Total") : .generic("sum", "Sum")],
            genericTypes: blendable + (running ? [.array] : [.array, .text])
        ).wholeLoop { ctx in
            let values = ctx.inputs[0].prefix(origamiLoopLimit)
            if ctx.valueType == .text {
                ctx.outputs = [[.text(values.lazy.map(\.textValue).joined())]]
                return
            }
            let operand: OrigamiArithmetic.Operand
            if let saved = ctx.origamiArithmetic?.evaluation, saved.type == ctx.valueType {
                operand = saved
            } else {
                switch ctx.valueType {
                case .point: operand = .point
                case .size: operand = .size
                case .color: operand = .color
                case .array: operand = values.first?.arrayValue.count == 3 ? .vector3 : .vector4
                default: operand = .number
                }
            }
            let space: OrigamiColorSpace = ctx.origamiArithmetic?.displayP3 == true ? .displayP3 : .sRGB
            var sum = SIMD4<Double>.zero
            ctx.outputs.removeAll(keepingCapacity: true)
            for value in values {
                if running { ctx.outputs.append([operand.value(sum, space: space)]) }
                if operand == .index {
                    sum.x += Double(OrigamiAnimation.integer(value.numberValue))
                } else {
                    sum += operand.components(value, space: space)
                    for axis in 0..<4 where !sum[axis].isFinite { sum[axis] = 0 }
                }
            }
            if !running || values.isEmpty { ctx.outputs.append([operand.value(sum, space: space)]) }
        }
    }

    private enum LoopMutation: String, Sendable {
        case append = "origamiLoopAppend"
        case insert = "origamiLoopInsert"
        case shuffle = "origamiLoopShuffle"
        case removeLast = "origamiLoopRemoveLast"
        case remove = "origamiLoopRemove"
        case replace = "loopReplace"
    }

    private static func origamiMutation(_ operation: LoopMutation, _ label: String, _ summary: String) -> PatchDefinition {
        var inputs: [PortSpec] = [.generic("loop", "Loop")]
        let inserting = operation == .insert || operation == .append
        if inserting || operation == .replace { inputs.append(.generic("value", "Value")) }
        let indexSlot = inputs.count
        if operation == .insert || operation == .replace || operation == .remove {
            inputs.append(PortSpec("index", "Index", .number))
        }
        let triggerSlot = inputs.count
        let trigger: String = switch operation {
        case .insert: "insert"
        case .append: "append"
        case .shuffle: "shuffle"
        case .remove, .removeLast: "remove"
        case .replace: "replace"
        }
        inputs.append(PortSpec(trigger, label, .pulse))
        let name = operation == .replace ? "Loop Replace" : "Loop \(label) (Origami)"
        return PatchDefinition(kind: operation.rawValue, name: name, category: .loop, summary: summary, inputs: inputs,
            outputs: origamiLoopOutputs, genericTypes: origamiLoopTypes
        ).wholeLoop { ctx in
            let source = ctx.inputs[0].prefix(origamiLoopLimit)
            // Index and the pulse are scalar controls, but Value owns its entire loop.
            if ctx.state(as: ArraySlice<Value>.self) != source {
                ctx.state = source
                ctx.outputs = source.enumerated().map { [$0.element, .number(Double($0.offset))] }
            }
            guard ctx.first(triggerSlot)?.pulseValue == true else { return }
            let count = ctx.outputs.count
            if operation == .removeLast {
                _ = ctx.outputs.popLast()
                return
            }
            if operation == .shuffle {
                ctx.outputs.shuffle()
                for row in ctx.outputs.indices { ctx.outputs[row][1] = .number(Double(row)) }
                return
            }
            var position = count
            if operation != .append, count > 0 {
                let raw = ctx.first(indexSlot)?.numberValue ?? 0
                guard raw.isFinite else { return }
                let index = OrigamiAnimation.integer(raw)
                // Unlike Select, a negative multiple of count lands at the end.
                position = index < 0 ? count + index % count : min(index, count)
            }
            guard inserting || position < count else { return }
            let replacement: ArraySlice<Value> = operation == .remove ? [] : ctx.inputs[1].prefix(origamiLoopLimit - position)
            if inserting && replacement.isEmpty { return }
            if !inserting && replacement.count == 1 {
                ctx.outputs[position][0] = replacement[0]
                return
            }
            let end = inserting ? position : position + 1
            ctx.outputs.replaceSubrange(position..<end, with: replacement.lazy.map { [$0, Value.number(0)] })
            ctx.outputs.removeLast(max(0, ctx.outputs.count - origamiLoopLimit))
            for row in position..<ctx.outputs.count { ctx.outputs[row][1] = .number(Double(row)) }
        }
    }
}
