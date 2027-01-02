import PaperEngine

extension PatchGuide {
    static let origamiGradient: [String: PatchGuide] = [
        LayerGradient.builderKind: PatchGuide(
            "Builds a linear or radial gradient, as Origami’s Gradient Builder does. Each stop is a JSON object of a hex color (#RGB, #RRGGBB or #RRGGBBAA; anything else is opaque black) and a progress (a number, not clamped; missing is 0). Stops are kept in port order, then loop order, never sorted. A loop of stop objects on one port adds one stop for each; a JSON array adds one black stop at 0; a number or text cabled in adds none. Type, Start, End and Ratio read only their first item, and the patch always outputs one gradient.",
            tip: "Cable Gradient into a view’s Gradient. First Color goes into any color input that takes one color, as Origami does with a gradient there.",
            inputs: [
                "type": "0 is Linear; any other whole number, such as 1, is Radial.",
                "start": "Where the gradient begins, as a fraction of the view’s size (0, 0 is the top-left); the centre of a radial gradient.",
                "end": "Where it ends, as a fraction of the view’s size. For Radial, its distance from Start in points is the radius.",
                "ratio": "Radial only: the gradient’s extent across the Start–End line over its radius. 1 is a circle, 0.5 an ellipse twice as long as it is wide.",
                "colorSpace": "sRGB, or Display P3 for a prototype imported from Origami with its display’s colors: the hex stops are read in that space.",
                "stop": "A stop, such as {\"color\": \"#FF5F6D\", \"progress\": 0.5}. Add stops from the patch’s menu; a new one starts as black at 1.",
            ],
            outputs: [
                "gradient": "The gradient, for a view’s Gradient.",
                "color": "The first stop’s color, or clear with no stops.",
            ],
            tags: ["gradient", "linear gradient", "radial gradient", "color stops", "ramp", "fade", "vignette", "origami"]),
        LayerGradient.pickerKind: PatchGuide(
            "Chooses a gradient or solid color. One option passes through the entire selected loop. A loop of options chooses a value for each row.",
            inputs: [
                "option": "Which value to use, starting at zero. Options outside the range select the nearest end.",
                "value": "A gradient, a color or a hex string such as #FF5F6D.",
            ],
            outputs: [
                "gradient": "The selected gradient, or one stop for a solid color.",
                "color": "The first stop’s color, or clear with no stops.",
            ],
            tags: ["gradient", "color", "option", "picker", "multiplexer", "loop", "origami"]),
        LayerGradient.delayKind: PatchGuide(
            "Returns the previous frame’s gradient. The first frame starts with black for each row.",
            inputs: ["value": "The gradient or solid color to show next frame."],
            outputs: ["gradient": "The previous frame’s full gradient.", "color": "The first stop’s color."],
            tags: ["gradient", "delay", "feedback", "origami"]),
        LayerGradient.sampleKind: PatchGuide(
            "Follows Value while Sample is on. Turn Sample off to hold the last gradient.",
            inputs: [
                "value": "The gradient or solid color to capture.",
                "sample": "Turn on to update the gradient every frame.",
                "reset": "Return to black when Sample is off.",
            ],
            outputs: ["gradient": "The current or held gradient.", "color": "The first stop’s color."],
            tags: ["gradient", "sample", "hold", "freeze", "origami"]),
        LayerGradient.transitionKind: PatchGuide(
            "Blends the colors and positions of matching stops in order. Different shapes or stop counts switch halfway through.",
            inputs: [
                "progress": "0 returns Start and 1 returns End. Values outside that range extend the blend.",
                "start": "The initial gradient or solid color.",
                "end": "The destination gradient or solid color.",
                "colorSpace": "Blend color channels in sRGB or Display P3.",
            ],
            outputs: ["gradient": "The blended gradient.", "color": "The first stop’s color."],
            tags: ["gradient", "transition", "blend", "interpolate", "origami"]),
        LayerGradient.combinerKind: PatchGuide(
            "Set To blends matching stops and switches between different shapes or stop counts halfway through. Offset changes only the colors, and only when the stop counts match.",
            inputs: [
                "progress": "How much of Value to apply. Values beyond 1 extend the change.",
                "value": "The target gradient or the colors to add.",
                "type": "0 for Set To, 1 for Offset.",
                "start": "The gradient or solid color to change.",
                "colorSpace": "Combine color channels in sRGB or Display P3.",
            ],
            outputs: ["gradient": "The combined gradient.", "color": "The first stop’s color."],
            tags: ["gradient", "color", "blend", "offset", "origami"]),
        LayerGradient.relayKind: PatchGuide(
            "Shares a gradient like Origami’s Color Value. Each stop’s color channels stay between 0 and 1 in the chosen color space. Its position and the gradient’s shape stay unchanged.",
            tip: "Cable a Gradient Builder into Value, or enter a hex color for a solid fill.",
            inputs: [
                "value": "A gradient, a color or a hex string such as #FF5F6D.",
                "colorSpace": "The color space in which to limit the color channels.",
            ],
            outputs: [
                "gradient": "The whole gradient, for a view’s Gradient or another Gradient Value.",
                "color": "The first stop’s color, or clear with no stops.",
            ],
            tags: ["gradient", "color", "value", "splitter", "origami"]),
        LayerGradient.fillKind: PatchGuide(
            "Makes the two-color gradient of Origami’s Gradient Fill layer: Start Color at Start Position, End Color at End Position, past both ends flat. Type 1 is a circle centred on Start Position whose radius is the distance to End Position in points; any other type is linear. With both positions equal a radial gradient is solid End Color.",
            tip: "Cable Gradient into a view’s Gradient; a view set to grow in both directions and ignore layout fills its parent, as the Origami layer does.",
            inputs: [
                "type": "1 is Radial; any other value is Linear.",
                "start": "Where Start Color is, as a fraction of the view’s size (0, 0 is the top-left).",
                "end": "Where End Color is reached, as a fraction of the view’s size.",
                "startColor": "The color at Start Position and before it.",
                "endColor": "The color at End Position and beyond it.",
            ],
            outputs: ["gradient": "The gradient, for a view’s Gradient."],
            tags: ["gradient", "gradient fill", "linear gradient", "radial gradient", "two color", "background", "scrim", "origami"]),
    ]
}
