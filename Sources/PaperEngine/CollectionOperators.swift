import Foundation
import PaperModel

// Repeated interfaces and data collections (product spec 7.4).
extension StandardPatches {
    private struct CollectionMutation: Sendable {
        var source: [Value]
        var result: [Value]
    }

    private static func collectionRows(_ values: [Value]) -> [[Value]] {
        values.enumerated().map { [$0.element, .number(Double($0.offset))] }
    }

    private static func mutation(
        _ kind: String, _ name: String, _ summary: String, inputs: [PortSpec],
        apply: @escaping @Sendable (inout [Value], LoopContext) -> Void
    ) -> PatchDefinition {
        PatchDefinition(kind: kind, name: name, category: .loop, summary: summary,
                        inputs: [.generic("loop", "Loop")] + inputs,
                        outputs: [.generic("loop", "Loop"), PortSpec("index", "Index", .number)],
                        genericTypes: loopValue).wholeLoop { ctx in
            let source = Array(ctx.inputs[0].prefix(loopLimit))
            var state = ctx.state(as: CollectionMutation.self) ?? CollectionMutation(source: source, result: source)
            if state.source != source { state = CollectionMutation(source: source, result: source) }
            apply(&state.result, ctx)
            ctx.state = state
            ctx.outputs = collectionRows(state.result)
        }
    }

    static let collectionOperators: [PatchDefinition] = [
        PatchDefinition(kind: "loopDedupe", name: "Loop Dedupe", category: .loop,
                        summary: "Keeps the first occurrence of each value in a loop.",
                        inputs: [.generic("loop", "Loop")],
                        outputs: [.generic("loop", "Loop"), PortSpec("index", "Index", .number)], genericTypes: loopValue).wholeLoop { ctx in
            var seen = Set<Value>()
            ctx.outputs = collectionRows(ctx.inputs[0].prefix(loopLimit).filter { seen.insert($0).inserted })
        },
        PatchDefinition(kind: "loopFilter", name: "Loop Filter", category: .loop,
                        summary: "Keeps or repeats each value according to its include count; one count applies to every value.",
                        inputs: [.generic("loop", "Loop"), PortSpec("include", "Include", .number, .number(1))],
                        outputs: [.generic("loop", "Loop"), PortSpec("index", "Index", .number)], genericTypes: loopValue).wholeLoop { ctx in
            let values = ctx.inputs[0], counts = ctx.inputs[1]
            guard !values.isEmpty, !counts.isEmpty else { ctx.outputs = []; return }
            let count = max(values.count, counts.count)
            var result: [Value] = []
            for i in 0..<min(count, loopLimit) {
                let repeats = min(max(counts[i % counts.count].numberValue.whole, 0), loopLimit - result.count)
                if repeats > 0 { result.append(contentsOf: repeatElement(values[i % values.count], count: repeats)) }
                if result.count == loopLimit { break }
            }
            ctx.outputs = collectionRows(result)
        },
        PatchDefinition(kind: "loopReorder", name: "Loop Reorder", category: .loop,
                        summary: "Selects values in the order given by a loop of indices, skipping invalid indices.",
                        inputs: [.generic("loop", "Loop"), PortSpec("indices", "Indices", .number)],
                        outputs: [.generic("loop", "Loop"), PortSpec("index", "Index", .number)], genericTypes: loopValue).wholeLoop { ctx in
            let values = ctx.inputs[0]
            let result = ctx.inputs[1].prefix(loopLimit).compactMap { value -> Value? in
                let n = value.numberValue
                guard n.isFinite, n >= 0 else { return nil }
                let index = n.whole
                guard values.indices.contains(index) else { return nil }
                return values[index]
            }
            ctx.outputs = collectionRows(result)
        },
        mutation("loopInsert", "Loop Insert", "Inserts a value at an index when Insert pulses.", inputs: [
            .generic("value", "Value"), PortSpec("index", "Index", .number), PortSpec("insert", "Insert", .pulse)
        ]) { values, ctx in
            let index = ctx.first(2)?.numberValue ?? 0
            guard ctx.first(3)?.pulseValue == true, values.count < loopLimit,
                  index.isFinite, index >= 0, index <= Double(values.count), let value = ctx.first(1) else { return }
            values.insert(value, at: index.whole)
        },
        mutation("loopAppend", "Loop Append", "Appends a value when Append pulses.", inputs: [
            .generic("value", "Value"), PortSpec("append", "Append", .pulse)
        ]) { values, ctx in
            if ctx.first(2)?.pulseValue == true, values.count < loopLimit, let value = ctx.first(1) { values.append(value) }
        },
        mutation("loopRemove", "Loop Remove", "Removes the value at an index when Remove pulses.", inputs: [
            PortSpec("index", "Index", .number), PortSpec("remove", "Remove", .pulse)
        ]) { values, ctx in
            let index = ctx.first(1)?.numberValue ?? 0
            guard ctx.first(2)?.pulseValue == true, index.isFinite, index >= 0,
                  values.indices.contains(index.whole) else { return }
            values.remove(at: index.whole)
        },
        mutation("loopRemoveLast", "Loop Remove Last", "Removes the last value when Remove pulses.", inputs: [
            PortSpec("remove", "Remove", .pulse)
        ]) { values, ctx in
            if ctx.first(1)?.pulseValue == true, !values.isEmpty { values.removeLast() }
        },
        PatchDefinition(kind: "loopReverse", name: "Loop Reverse", category: .loop,
                        summary: "Reverses the order of values in a loop.", inputs: [.generic("loop", "Loop")],
                        outputs: [.generic("loop", "Loop"), PortSpec("index", "Index", .number)], genericTypes: loopValue).wholeLoop { ctx in
            ctx.outputs = collectionRows(Array(ctx.inputs[0].prefix(loopLimit).reversed()))
        },
        PatchDefinition(kind: "loopShuffle", name: "Loop Shuffle", category: .loop,
                        summary: "Reorders a loop deterministically using a seed.",
                        inputs: [.generic("loop", "Loop"), PortSpec("seed", "Seed", .number)],
                        outputs: [.generic("loop", "Loop"), PortSpec("index", "Index", .number)], genericTypes: loopValue).wholeLoop { ctx in
            var values = Array(ctx.inputs[0].prefix(loopLimit))
            var seed = UInt64(bitPattern: Int64((ctx.first(1)?.numberValue ?? 0).whole))
            if values.count > 1 {
                for i in stride(from: values.count - 1, through: 1, by: -1) {
                    seed = seed &+ 0x9E3779B97F4A7C15
                    var x = seed
                    x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
                    x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
                    x ^= x >> 31
                    values.swapAt(i, Int(x % UInt64(i + 1)))
                }
            }
            ctx.outputs = collectionRows(values)
        },
        PatchDefinition(kind: "loopSum", name: "Loop Sum", category: .loop,
                        summary: "Adds all numbers in a loop.", inputs: [PortSpec("loop", "Loop", .number)],
                        outputs: [PortSpec("sum", "Sum", .number)]).wholeLoop { ctx in
            let sum = ctx.inputs[0].reduce(0.0) { ($0 + $1.numberValue).clampedFinite }
            ctx.outputs = [[.number(sum)]]
        },
        PatchDefinition(kind: "loopRunningTotal", name: "Running Total", category: .loop,
                        summary: "Outputs the sum of the numbers preceding each loop value.",
                        inputs: [PortSpec("loop", "Loop", .number)], outputs: [PortSpec("total", "Total", .number)]).wholeLoop { ctx in
            var sum = 0.0
            ctx.outputs = ctx.inputs[0].prefix(loopLimit).map { value in
                let previous = sum
                sum = (sum + value.numberValue).clampedFinite
                return [.number(previous)]
            }
        },
        PatchDefinition(kind: "loopToArray", name: "Loop to Array", category: .loop,
                        summary: "Collects loop values into a single array in row order.",
                        inputs: [.generic("loop", "Loop")], outputs: [PortSpec("array", "Array", .array)], genericTypes: loopValue).wholeLoop { ctx in
            ctx.outputs = [[.array(Array(ctx.inputs[0].prefix(loopLimit)))]]
        },
        PatchDefinition(kind: "loopAny", name: "Loop Any", category: .loop,
                        summary: "Reports whether any value in a boolean loop is on.",
                        inputs: [PortSpec("loop", "Loop", .bool)], outputs: [PortSpec("any", "Any", .bool)]).wholeLoop { ctx in
            ctx.outputs = [[.bool(ctx.inputs[0].contains(where: \.boolValue))]]
        },
    ] + origamiLoopPatches
}
