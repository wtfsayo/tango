extension PatchGuide {
    static let origamiGridLayout: [String: PatchGuide] = [
        "origamiGridLayout": PatchGuide(
            "Items fill each row from left to right. After subtracting the gaps, Grid Layout divides the remaining width into whole points per item. Any leftover space stays at the end of the row.",
            tip: "Connect Loop’s Index to Index. Use Split Point on Position to drive a repeated view’s X and Y.",
            inputs: [
                "index": "Which item to place, starting at 0.",
                "columns": "The number of items in a row. Set this to 0 to place every item at the start with zero width.",
                "position": "The position of the first item.",
                "width": "The width of the entire row, including gaps.",
                "itemHeight": "The height of each item, excluding gaps.",
                "padding": "The gap between neighboring columns and rows.",
            ],
            outputs: [
                "position": "The item’s position relative to the same origin as the first item.",
                "size": "The calculated column width and the supplied item height.",
            ],
            tags: ["loop", "row", "column", "tile", "spacing", "repeat"]
        ),
    ]
}
