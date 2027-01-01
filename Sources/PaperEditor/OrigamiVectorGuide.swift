extension PatchGuide {
    static let origamiVectors: [String: PatchGuide] = {
        var guides: [String: PatchGuide] = [:]
        for (suffix, order, components) in [
            ("Vec4", "X, Y, Z, W", ["x": "First coordinate.", "y": "Second coordinate.", "z": "Third coordinate.", "w": "Fourth coordinate."]),
            ("Edges", "top, right, bottom, left", ["t": "Top edge.", "r": "Right edge.", "b": "Bottom edge.", "l": "Left edge."]),
            ("Corners", "top left, top right, bottom left, bottom right", ["tl": "Top left radius.", "tr": "Top right radius.", "bl": "Bottom left radius.", "br": "Bottom right radius."]),
        ] {
            let vector = ["vector": "Four numbers in this order: \(order)."]
            let tags = ["origami", "vector", "vec4", "point", "edges", "radius"]
            guides["origamiMake" + suffix] = PatchGuide("Packs four numbers into one array per loop item. Shorter inputs repeat and empty inputs supply zero.",
                inputs: components, outputs: vector, tags: tags)
            guides["origamiGet" + suffix] = PatchGuide("Reads \(order) from each array without clamping or replacing any values.",
                inputs: vector, outputs: components, tags: tags)
        }
        guides["origamiGetSize"] = PatchGuide("Unpacks a size into its two measurements.",
            inputs: ["size": "The size to read."], outputs: ["width": "Width in points.", "height": "Height in points."],
            tags: ["origami", "size", "split"])
        guides["origamiVectorValue"] = PatchGuide("Repeats a single number on all four axes. A shorter vector gains zeroes on its missing axes.",
            inputs: ["value": "Number, point, size or vector."], outputs: ["vector": "X, Y, Z and W.", "point": "X and Y only."],
            tags: ["origami", "vec4", "convert"])
        let axes = ["x": "Horizontal spacing, including its mode.", "y": "Vertical spacing, including its mode."]
        let pair = ["spacing": "A pair of spacing values, horizontal first."]
        let tags = ["origami", "spacing", "gap", "layout"]
        guides["origamiSpacingAxis"] = PatchGuide("Builds one axis for Spacing. Between and Around keep the distance for later but read as zero points.",
            inputs: ["amount": "Gap in points. A negative gap overlaps items.", "mode": "Fixed, Between or Around."],
            outputs: ["axis": "The mode and distance together."], tags: tags)
        guides["origamiMakeSpacingVec2"] = PatchGuide("Combines two Spacing Axis values. Each item in a loop keeps both modes and distances.",
            tip: "Connect the result to Spacing Layout to drive a stack.", inputs: axes, outputs: pair, tags: tags)
        guides["origamiGetSpacingVec2"] = PatchGuide("Reads each axis of a spacing pair. Connect either output to another Spacing patch to swap axes.",
            inputs: pair, outputs: axes, tags: tags)
        guides["origamiSpacingLayout"] = PatchGuide("Reads the active axis for a stack. Between spreads items apart. Around also leaves an equal gap at each end.",
            inputs: ["value": "A spacing pair, one axis, a point, a size or a fixed distance.", "axis": "Horizontal reads X. Vertical reads Y.",
                     "alignment": "X and Y anchors from 0 at the start to 1 at the end. Between and Around override the anchor along the stack."],
            outputs: ["amount": "Gap in points, zero for distributed items.", "distribution": "Connect to the stack’s Distribution.",
                      "size": "Fixed distances as width and height.", "spacing": "Both axes, repeating a single value if needed.",
                      "selected": "Selected axis with its mode and distance.",
                      "crossAlignment": "Connect to the stack’s Alignment. Horizontal stacks use Y, vertical stacks use X."], tags: tags)
        return guides
    }()
}
