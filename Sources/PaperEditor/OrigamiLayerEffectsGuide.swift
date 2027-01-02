import PaperEngine

extension PatchGuide {
    private static func effect(_ kind: LayerEffect.Kind, _ details: String, input: String? = nil, tags: [String]) -> (String, PatchGuide) {
        var inputs: [String: String] = [:]
        if let control = kind.control, let input { inputs[control.id] = input }
        if kind == .blur {
            inputs["hardEdges"] = "Keeps the blur inside the view’s picture: its edge colors carry on past the edges instead of fading into clear."
        }
        return (kind.patchKind, PatchGuide(
            details,
            tip: "Cable Layer Effect into a view’s Effects, or into a Layer Effect Combiner to apply it with others in turn.",
            inputs: inputs,
            outputs: ["effect": "A chain of one effect, for a view’s Effects."],
            tags: tags + ["layer effect", "filter", "origami"]))
    }

    static let origamiLayerEffects: [String: PatchGuide] = Dictionary(uniqueKeysWithValues: [
        effect(.blur, "Blurs the view’s picture, the views in it included, as Origami’s Blur Effect does: a Gaussian blur whose Radius, in points, is held to 0…100. Without Hard Edges the blur fades into clear past the view’s edges.",
               input: "How far the blur spreads, in points, from 0 to 100.", tags: ["blur", "gaussian blur", "soften", "defocus"]),
        effect(.brightness, "Brightens or darkens the view’s picture, as Origami’s Brightness Effect does: Core Image’s Color Controls with a Brightness held to −1…1, where 0 leaves it as it is.",
               input: "Added to every color, from −1 (black) to 1; 0 changes nothing.", tags: ["brightness", "lighten", "darken", "exposure"]),
        effect(.contrast, "Changes the view’s picture’s contrast, as Origami’s Contrast Effect does: Core Image’s Color Controls with a Contrast held to 0.25…4, where 1 leaves it as it is.",
               input: "From 0.25 (flat) to 4 (harsh); 1 changes nothing.", tags: ["contrast", "punch", "flatten"]),
        effect(.saturation, "Makes the view’s picture’s colors richer or grayer, as Origami’s Saturation Effect does: Core Image’s Color Controls with a Saturation held to 0…2, where 0 is gray and 1 leaves it as it is.",
               input: "From 0 (gray) to 2 (twice as rich); 1 changes nothing.", tags: ["saturation", "grayscale", "desaturate", "vibrance"]),
        effect(.hueRotate, "Turns every color of the view’s picture round the color wheel, as Origami’s Hue-Rotate Effect does. The angle is in degrees and, as in Origami, one below 0 turns nothing.",
               input: "How far round the color wheel, in degrees, from 0 to 360.", tags: ["hue", "hue rotate", "hue adjust", "tint", "color shift"]),
        effect(.invert, "Inverts the colors of the view’s picture, as Origami’s Invert Effect does: white becomes black and red becomes cyan.",
               tags: ["invert", "negative", "color invert"]),
        effect(.sepia, "Tones the view’s picture brown like an old photograph, as Origami’s Sepia Effect does, by an Intensity held to 0…1.",
               input: "How strongly, from 0 (as it is) to 1.", tags: ["sepia", "vintage", "old photo", "tone"]),
        (LayerEffect.combinerKind, PatchGuide(
            "Joins layer effects into one chain, as Origami’s Layer Effect Combiner does: every effect of its first input, then of the next, and so on. A view draws them in that order, so a Blur before an Invert is not the same as after it.",
            tip: "Cable effect patches into its inputs in the order they should apply, and Layer Effects into a view’s Effects. Add inputs from the patch’s menu.",
            inputs: ["effects": "Effects to apply after those of the inputs before it."],
            outputs: ["effects": "Every effect of its inputs, in order, for a view’s Effects."],
            tags: ["layer effect", "combine", "effect stack", "chain", "filter", "origami"])),
    ] + LayerEffect.Diamond.all.map { effect in
        (effect.patchKind, PatchGuide(
            effect.drawing == nil
                ? "Builds an editable \(effect.name) value. Tango saves it in the chain but skips it when drawing the view."
                : "Applies \(effect.name) to the view and its children. Tango uses Core Image, so the result may look different in Origami.",
            tip: effect.drawing?.imageKey != nil || effect.drawing == .luminanceCurveMap || effect.drawing == .distanceField
                ? effect.summary : "Cable Layer Effect into a view’s Effects or a Layer Effect Combiner.",
            inputs: Dictionary(uniqueKeysWithValues: effect.inputs.map { ($0.port.id, $0.help) }),
            outputs: ["effect": "A chain containing the \(effect.filter) filter and its settings."],
            tags: ["layer effect", "filter", "origami", effect.filter.lowercased()]))
    })
}
