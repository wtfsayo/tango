extension PatchGuide {
    static let origamiSpatial: [String: PatchGuide] = [
        "origamiCornerRadii": PatchGuide(
            "Use one radius for all corners or set a different radius for each corner.",
            inputs: ["value": "One number or four in top-left, top-right, bottom-left, bottom-right order."],
            outputs: ["corners": "The four corner values.", "radius": "Largest positive radius.",
                      "mask": "Rounded corners as bits 1, 2, 4 and 8."], tags: ["origami", "corners", "radius"]),
        "origamiLayerInfo": PatchGuide(
            "Read where an imported view was in the previous layout, one row per copy. The first frame, and a view that was not there, report the defaults.",
            inputs: ["layer": "A view ID from a cable, such as another Layer Info's Parent, reads that view instead of the attached one; empty reads the screen."],
            outputs: ["enabled": "On when the view was in the last layout.",
                      "position": "Top-left a layout parent gave it, or its own position otherwise.",
                      "size": "Its laid-out width and height.",
                      "scale": "X, Y and Z scale; 1, -10000, -10000 (Y and Z follow X) until it is drawn.",
                      "anchor": "Zero in a layout parent, its own anchor otherwise.",
                      "parent": "Parent view ID for Convert Position. Empty for a top-level view or a missing copy."],
            tags: ["origami", "layer info", "layout", "size", "scale", "parent"]),
        "origamiConvertPosition": PatchGuide(
            "Convert a 3D position between the coordinate systems of two views.",
            inputs: ["from": "Source view ID; empty selects the screen.", "position": "Position as X, Y and Z.",
                     "anchor": "Origin in the source view's unit coordinates.", "to": "Destination view ID; empty selects the screen.",
                     "toAnchor": "Origin in the destination view's unit coordinates."],
            outputs: ["position": "Converted X, Y and Z.", "error": "On when a view is missing or its transform is singular."],
            tags: ["origami", "position", "coordinates", "3d"])
    ]
}
