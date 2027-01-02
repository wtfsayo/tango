import PaperModel

extension StandardPatches {
    // origami.ArcTransition.diamond (spec 6.4): the picker changes the Transition’s
    // Start, not its End. Both halves approach Middle with the same parabola.
    static let origamiArcTransition = PatchDefinition(
        kind: "origamiArcTransition", name: "Arc Transition", category: .animation,
        summary: "Maps progress through Start, Middle at 0.5, and End along two parabolic curves.",
        inputs: [
            PortSpec("progress", "Progress", .number),
            PortSpec("start", "Start", .number),
            PortSpec("middle", "Middle", .number),
            PortSpec("end", "End", .number, .number(1)),
        ],
        outputs: [PortSpec("value", "Value", .number)]
    ) { ctx in
        let p = ctx.number(0)
        let endpoint = ctx.inputs[p > 0.5 ? 3 : 1]
        // Multiply returns zero on overflow; finite progress is never clipped.
        let progress = -4 * (p - 1) * p
        ctx.outputs[0] = origamiTransition(endpoint, ctx.inputs[2], progress.isFinite ? progress : 0)
    }
}
