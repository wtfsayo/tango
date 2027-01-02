extension PatchGuide {
    static let origamiComparisons: [String: PatchGuide] = {
        let tags = ["compare", "comparison", "condition", "check"]
        let result = ["result": "On when every input holds against the one above it."]
        var guides = [
            "origamiEqualsExactly": PatchGuide(
                "On when every input equals the one above it. Numbers and JSON must match exactly, so 0.1 + 0.2 does not equal 0.3. Points, sizes, vectors and colors compare each component and allow only rounding error. Text is case-sensitive.",
                tip: "Compare a size from Layer Info with a fixed size to know when a view has reached it.",
                inputs: ["value": "Values to compare, each with the one above it."], outputs: result,
                tags: tags + ["==", "equals", "same", "match", "all equal"]),
            "origamiEqualsExactlyIndex": PatchGuide(
                "On when every input equals the one above it as a whole number. 2.1 and 2.7 both become 2, while 2.999999 rounds to 3.",
                inputs: ["value": "Values to compare, each with the one above it."], outputs: result,
                tags: tags + ["==", "equals", "index", "integer"]),
            "origamiEqualsExactlyDimension": PatchGuide(
                "On when every size equals the one above it in both its amount and its sizing mode. A fixed 100 does not equal 100 percent.",
                inputs: ["modes": "One mode per value, or a pair for width and height. Use Fixed (0), Auto (1), Grow (2) or Percent (3). Missing entries are Fixed. A cable can change the modes for each loop row.",
                         "value": "Sizes to compare, each with the one above it."], outputs: result,
                tags: tags + ["==", "equals", "size", "dimension", "auto", "grow"]),
        ]
        let ordered = [("origamiGreater", "greater than", ">"), ("origamiLess", "less than", "<"),
                       ("origamiGreaterEqual", "greater than or equal to", ">="), ("origamiLessEqual", "less than or equal to", "<=")]
        for (kind, phrase, symbol) in ordered {
            for index in [false, true] {
                let conversion = index ? " Each input is converted to a whole number first." : ""
                guides[kind + (index ? "Index" : "")] = PatchGuide(
                    "On when every input is \(phrase) the one below it. For example, 3, 2, 1 holds for greater than but 3, 2, 4 does not." + conversion,
                    inputs: ["value": "Values to compare in order."], outputs: result, tags: tags + [symbol, phrase])
            }
        }
        return guides
    }()
}
