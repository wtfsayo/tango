import PaperModel

extension StandardPatches {
    // origami.SettingsJSON.diamond (spec 6.1, 7.4). Both published inputs loop the
    // component. Its output taps the second Set Value for Key, before the spare writer.
    static let origamiSettingsJSON = PatchDefinition(
        kind: "origamiSettingsJSON", name: "Settings JSON", category: .data,
        summary: "Packs a whole number and a color into a JSON object under the keys Foo and Bar.",
        inputs: [PortSpec("foo", "Foo", .number, .number(1)), PortSpec("bar", "Bar", .color, .color(.white))],
        outputs: [PortSpec("json", "", .json, .object(["Foo": .number(1)]))]
    ) { ctx in
        ctx.outputs[0] = .object([
            "Foo": ScalarMath.operand(ctx.inputs[0], true),
            "Bar": OrigamiJSON.vectorColor(ctx.inputs[1].colorValue),
        ])
    }
}
