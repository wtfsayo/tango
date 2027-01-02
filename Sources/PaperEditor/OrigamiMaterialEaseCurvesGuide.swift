extension PatchGuide {
    static let origamiMaterialEaseCurves: [String: PatchGuide] = [
        "origamiMaterial2EaseCurves": PatchGuide(
            "Starts at Number, then eases to each new target. Changing Type or Duration during a move starts the new curve from the current value.",
            tip: "Connect a Switch to Number and Progress to a Transition. Try Decelerate for a view entering the screen.",
            inputs: ["number": "The target value.", "duration": "Seconds per move. Zero or less jumps to the target.",
                     "type": "Choose Standard, Decelerate, Accelerate or Emphasized."],
            outputs: ["progress": "The eased number, in the same units as the target."],
            tags: ["android", "material design", "easing", "cubic bezier", "origami"]),
        "origamiMaterial3EaseCurves": PatchGuide(
            "Starts at Number, then eases to each new target. Choose the duration and curve independently. A different time or curve restarts the move from the current value.",
            tip: "Try Emphasized Decelerate for both Duration and Easing to bring a panel into view over 0.4 seconds.",
            inputs: ["number": "The target value.", "duration": "A Material timing preset from 0.05 to 1 second.",
                     "easing": "Choose Linear or a Standard, Emphasized or Legacy curve."],
            outputs: ["progress": "The eased number, in the same units as the target.",
                      "path": "The point on the Bézier curve at the elapsed fraction of the move, scaled from the starting number to the target on both axes."],
            tags: ["android", "material design", "easing", "cubic bezier", "origami"]),
    ]
}
