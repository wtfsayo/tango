import PaperModel

extension StandardPatches {
    // Value's String visitors in foundation/value.cpp. A scalar patch runs once per
    // row, so a single text loop can feed both a label and its inclusion count.
    static let origamiTextCasts: [PatchDefinition] = [
        PatchDefinition(kind: "origamiTextCast", name: "Text to Value", category: .data,
            summary: "Reads a number, index, switch or dimension from text using Origami’s rules.",
            inputs: [PortSpec("text", "Text", .text)],
            outputs: [PortSpec("number", "Number", .number), PortSpec("index", "Index", .number),
                      PortSpec("enabled", "Enabled", .bool), PortSpec("mode", "Size Mode", .text, .text("Fixed"))]
        ) { ctx in
            let text = ctx.text(0)
            let parsed = OrigamiJSON.parseDimension(text)
            ctx.outputs[0] = .number(parsed.number)
            ctx.outputs[1] = .number(Double(OrigamiJSON.integer(parsed.number)))
            ctx.outputs[2] = .bool(!text.isEmpty)
            ctx.outputs[3] = .text(parsed.isPercentage ? "Percent" : "Fixed")
        },
        PatchDefinition(kind: "origamiNumberToText", name: "Number to Text (Origami)", category: .data,
            summary: "Keeps Origami’s decimal precision when joining a number with text.",
            inputs: [PortSpec("number", "Number", .number)], outputs: [PortSpec("text", "Text", .text)]
        ) { ctx in
            ctx.outputs[0] = .text(OrigamiJSON.format(ctx.number(0)))
        },
    ]
}
