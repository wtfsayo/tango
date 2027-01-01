extension PatchGuide {
    static let origamiScalarSignals: [String: PatchGuide] = {
        var guides = [
            "origamiSine": PatchGuide("Finds the sine of an angle.", inputs: ["angle": "Angle in degrees."],
                outputs: ["sine": "Vertical component of a unit vector."], tags: ["sin", "angle", "degrees"]),
            "origamiCosine": PatchGuide("Finds the cosine of an angle.", inputs: ["angle": "Angle in degrees."],
                outputs: ["cosine": "Horizontal component of a unit vector."], tags: ["cos", "angle", "degrees"]),
            "origamiValueIndex": PatchGuide(
                "Passes a value on as a whole number, as an Origami Value, group port or wireless Broadcaster and Receiver of Index type does. 90.25 becomes 90 and −2.5 becomes −2, while 2.999999 rounds to 3.",
                inputs: ["value": "Value to pass on."], outputs: ["value": "The value as a whole number."],
                tags: ["index", "integer", "whole number", "truncate"]),
        ]
        for suffix in ["", "Index"] {
            let conversion = suffix.isEmpty ? "" : " Index inputs are converted to whole numbers before evaluation."
            guides["origamiLength" + suffix] = PatchGuide("Measures distance from zero, including every component." + conversion,
                inputs: ["value": "Value to measure."], outputs: ["length": "Absolute value or vector length."], tags: ["distance", "magnitude"])
            guides["origamiSquareRoot" + suffix] = PatchGuide("Takes the square root of each component. Negative components give zero." + conversion,
                inputs: ["value": "Value to take the root of."], outputs: ["result": "Nonnegative square root."], tags: ["sqrt", "root", "√"])
            guides["origamiPower" + suffix] = PatchGuide("Raises the first value to each power in order. For example, 2, 3, 2 gives 64." + conversion,
                inputs: ["value": "Base first, then one or more exponents."], outputs: ["result": "Final power. Each invalid step becomes zero."], tags: ["pow", "exponent", "square", "cube"])
            guides["origamiCombinerBasic" + suffix] = PatchGuide("Switches a view property halfway through a transition instead of blending it." + conversion,
                inputs: ["progress": "Progress from 0 to 1.", "start": "Value below 0.5.", "value": "Value at or above 0.5."],
                outputs: ["value": "Selected property value."], tags: ["switch", "progress", "property", "combiner"])
            for legacy in [false, true] {
                let miss = legacy ? "the number of choices" : "−1"
                guides["origamiOptionEquals" + (legacy ? "Legacy" : "") + suffix] = PatchGuide("Finds the first matching choice, counting from zero." + conversion,
                    inputs: ["value": "Value to look up.", "choice": "Choices to compare in order."],
                    outputs: ["option": "First matching index, or \(miss) if none matches.", "equals": "On when a choice matches."], tags: ["match", "compare", "option", "index"])
            }
        }
        return guides
    }()
}
