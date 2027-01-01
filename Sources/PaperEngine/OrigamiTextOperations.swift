import Foundation
import PaperModel

// EvalPatchInstance::maxInputLoopSize and EvalPort::writeLoop have a different
// limit from native loops. A connected empty loop reads as nullValue() (false,
// or "0" when cast to a string), rather than suppressing the downstream patch.
private struct TextRow {
    static let limit = 1_000
    static func count(_ inputs: [[Value]]) -> Int {
        min(limit, inputs.reduce(1) { max($0, $1.count) })
    }

    let inputs: [[Value]]
    let index: Int

    private func value(_ port: Int) -> Value? {
        let values = inputs[port]
        return values.isEmpty ? nil : values[index % min(values.count, Self.limit)]
    }

    func text(_ port: Int) -> String { value(port)?.textValue ?? "0" }
    func number(_ port: Int) -> Double { value(port)?.numberValue ?? 0 }
    func bool(_ port: Int) -> Bool { value(port)?.boolValue ?? false }
}

private extension PatchDefinition {
    func textRows(_ evaluate: @escaping @Sendable (TextRow) -> Value) -> PatchDefinition {
        wholeLoop { ctx in
            let inputs = ctx.inputs
            ctx.outputs = (0..<TextRow.count(inputs)).map { [evaluate(TextRow(inputs: inputs, index: $0))] }
        }
    }
}

extension StandardPatches {
    static let origamiTextOperations: [PatchDefinition] = [
        PatchDefinition(
            kind: "origamiTextSubstring", name: "Trim Text", category: .data,
            summary: "Keeps a run of characters starting at a position in the text.",
            inputs: [PortSpec("text", "Text", .text), PortSpec("position", "Position", .number), PortSpec("length", "Length", .number)],
            outputs: [PortSpec("text", "Text", .text)]
        ).textRows { ctx in
            let start = max(0, OrigamiAnimation.integer(ctx.number(1)))
            let length = max(0, OrigamiAnimation.integer(ctx.number(2)))
            return .text(String(ctx.text(0).dropFirst(start).prefix(length)))
        },
        PatchDefinition(
            kind: "origamiTextPrefix", name: "Text Starts With", category: .data,
            summary: "Checks whether the beginning of the text matches a prefix exactly.",
            inputs: [PortSpec("text", "Text", .text), PortSpec("prefix", "Prefix", .text)],
            outputs: [PortSpec("result", "Result", .bool)]
        ).textRows { ctx in
            let prefix = ctx.text(1).utf8
            return .bool(!prefix.isEmpty && ctx.text(0).utf8.starts(with: prefix))
        },
        PatchDefinition(
            kind: "origamiTextSuffix", name: "Text Ends With", category: .data,
            summary: "Checks whether the end of the text matches a suffix exactly.",
            inputs: [PortSpec("text", "Text", .text), PortSpec("suffix", "Suffix", .text)],
            outputs: [PortSpec("result", "Result", .bool)]
        ).textRows { ctx in
            let suffix = ctx.text(1).utf8
            return .bool(!suffix.isEmpty && ctx.text(0).utf8.reversed().starts(with: suffix.reversed()))
        },
        PatchDefinition(
            kind: "origamiTextTransform", name: "Text Transform", category: .data,
            summary: "Changes letter case to uppercase, lowercase or capitals at the start of lowercase runs.",
            inputs: [PortSpec("text", "Text", .text), PortSpec("transform", "Transform", .number)],
            outputs: [PortSpec("text", "Text", .text)]
        ).textRows { ctx in
            let mode = OrigamiAnimation.integer(ctx.number(1))
            var result = String.UnicodeScalarView()
            var first = true
            for scalar in ctx.text(0).unicodeScalars {
                switch mode {
                case 1: result.append(OrigamiTextCase.lowercase(scalar))
                case 2:
                    let upper = OrigamiTextCase.uppercase(scalar)
                    result.append(first ? upper : scalar)
                    first = upper == scalar
                default: result.append(OrigamiTextCase.uppercase(scalar))
                }
            }
            return .text(String(result))
        },
        PatchDefinition(
            kind: "origamiTextReplace", name: "Text Replace", category: .data,
            summary: "Replaces each match in a string, optionally ignoring letter case.",
            inputs: [PortSpec("text", "Text", .text), PortSpec("find", "Find", .text), PortSpec("replace", "Replace", .text),
                     PortSpec("caseSensitive", "Case Sensitive", .bool, .bool(true))],
            outputs: [PortSpec("text", "Text", .text)]
        ).textRows { ctx in
            .text(replaceText(ctx.text(0), find: ctx.text(1), replacement: ctx.text(2), sensitive: ctx.bool(3)))
        },
        PatchDefinition(
            kind: "origamiTextSplitByToken", name: "Split Text into Loop", category: .loop,
            summary: "Splits text at an exact token and sends each piece to a separate loop row.",
            inputs: [PortSpec("text", "Text", .text), PortSpec("token", "Token", .text)],
            outputs: [PortSpec("text", "Text", .text)]
        ).wholeLoop { ctx in
            // TextSplitByTokensPatch writes just the last input row, cycling shorter loops.
            let last = TextRow(inputs: ctx.inputs, index: TextRow.count(ctx.inputs) - 1)
            ctx.outputs = splitTextLoop(last.text(0), token: last.text(1))
        },
    ]

    // Diamond searches scalar sequences, not canonically equivalent Swift Characters.
    private static func replaceText(_ text: String, find: String, replacement: String, sensitive: Bool) -> String {
        guard !find.isEmpty else { return text }
        let scalars = text.unicodeScalars
        func key(_ scalar: Unicode.Scalar) -> Unicode.Scalar { sensitive ? scalar : OrigamiTextCase.uppercase(scalar) }
        let needle = find.unicodeScalars.map(key)
        let searchable = scalars.lazy.map(key)
        var start = scalars.startIndex
        var result = String.UnicodeScalarView()
        while let match = searchable[start...].firstRange(of: needle) {
            result.append(contentsOf: scalars[start..<match.lowerBound])
            result.append(contentsOf: replacement.unicodeScalars)
            start = match.upperBound
        }
        if start == scalars.startIndex { return text }
        result.append(contentsOf: scalars[start...])
        return String(result)
    }

    private static func splitTextLoop(_ text: String, token: String) -> [[Value]] {
        guard !token.isEmpty, !text.isEmpty else { return [[.text(text)]] }
        var rest = text.unicodeScalars[...]
        var rows: [[Value]] = []
        while !rest.isEmpty, rows.count < TextRow.limit {
            guard let match = rest.firstRange(of: token.unicodeScalars) else {
                rows.append([.text(String(rest))])
                break
            }
            rows.append([.text(String(rest[..<match.lowerBound]))])
            rest = rest[match.upperBound...]
        }
        // split_with_token checks the original suffix even if it overlaps the last match.
        if rows.count < TextRow.limit, text.utf8.reversed().starts(with: token.utf8.reversed()) {
            rows.append([.text("")])
        }
        return rows
    }
}
