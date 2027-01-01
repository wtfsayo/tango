import PaperModel

// Spec 7.9: Origami's cubic Bézier curve and animation, evaluated as Origami evaluates them.
extension PatchGuide {
    static let origamiBezier: [String: PatchGuide] = [
        "origamiCubicBezier": PatchGuide(
            "Reshapes a progress with a cubic Bézier curve from (0, 0) to (1, 1), set by two handles in the order of CSS’s cubic-bezier(x1, y1, x2, y2). Progress is the curve’s height where its X equals the input, found within a millionth, so 0 and 1 land a hair inside the ends; below 0 it is 0 and above 1 it is 1. 2D Progress is the point at curve parameter Progress, unclamped. A handle X outside 0 to 1 can fold the curve back on itself; a handle Y outside 0 to 1 overshoots. Each loop row can have its own curve.",
            tip: "Drive Progress with a Classic Animation from 0 to 1, then connect Progress to a Transition’s Progress for a custom easing.",
            inputs: ["progress": "Horizontal position to read, usually 0 to 1.", "x1": "First handle’s X, leaving (0, 0).",
                     "y1": "First handle’s Y.", "x2": "Second handle’s X, arriving at (1, 1).", "y2": "Second handle’s Y."],
            outputs: ["progress": "The curve’s height at Progress.", "point": "The curve point at parameter Progress, as X and Y."],
            tags: ["cubic bezier", "bezier", "easing", "timing function", "cubic-bezier", "control points", "curve", "origami"]),
        "origamiCubicBezierAnimation": PatchGuide(
            "Eases from where it is to its number over Duration along a cubic Bézier curve. A change to any input, in any loop row, starts every row that is still moving again from where it is now, so a number that changes every frame holds it still until it settles. A new loop row jumps straight to its number.",
            tip: "Connect a Switch to Number and Value to a view’s position for a move with a custom easing.",
            inputs: ["value": "Where the ease ends.", "duration": "Seconds; zero or less jumps at once.",
                     "x1": "First handle’s X, leaving (0, 0).", "y1": "First handle’s Y.",
                     "x2": "Second handle’s X, arriving at (1, 1).", "y2": "Second handle’s Y."],
            outputs: ["value": "The eased value.", "path": "The start-to-number move read at the curve point of the elapsed time, X and Y eased separately."],
            tags: ["cubic bezier", "bezier", "easing", "timing curve", "cubic-bezier", "duration", "animation", "origami"]),
    ]
}
