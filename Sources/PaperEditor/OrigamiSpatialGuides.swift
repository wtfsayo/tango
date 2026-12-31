extension PatchGuide {
    static let origamiSpatial: [String: PatchGuide] = [
        "origamiConvertPosition": PatchGuide(
            "Convert a 3D position between the coordinate systems of two views.",
            inputs: ["from": "Source view ID; empty selects the screen.", "position": "Position as X, Y and Z.",
                     "anchor": "Origin in the source view's unit coordinates.", "to": "Destination view ID; empty selects the screen.",
                     "toAnchor": "Origin in the destination view's unit coordinates."],
            outputs: ["position": "Converted X, Y and Z.", "error": "On when a view is missing or its transform is singular."],
            tags: ["origami", "position", "coordinates", "3d"])
    ]
}
