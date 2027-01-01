extension PatchGuide {
    static let origamiTextCasts: [String: PatchGuide] = [
        "origamiTextCast": PatchGuide(
            "Reads each row of text separately. For example, “25%” gives 0.25 and sets Size Mode to Percent. Empty text gives 0. Other text that isn’t a number gives 1.",
            tip: "Connect Index to Include on a Loop Filter to skip empty labels and repeat rows with numeric counts.",
            inputs: ["text": "The text to read."],
            outputs: ["number": "The number, with percentages divided by 100.",
                      "index": "A whole number. Origami rounds away small errors before dropping the fraction.",
                      "enabled": "On for any nonempty text, including “0” and “false”.",
                      "mode": "Percent for a percentage, Fixed otherwise."],
            tags: ["origami", "convert", "boolean", "percentage", "dimension"]),
        "origamiNumberToText": PatchGuide(
            "Writes up to five decimal places, or four for numbers with a magnitude of 1,000 or more. Drops trailing zeros.",
            tip: "Use Join Text to add a percent sign to a measurement.",
            inputs: ["number": "The number to write."],
            outputs: ["text": "The number as text, without a unit."],
            tags: ["origami", "format", "decimal", "convert"]),
    ]
}
