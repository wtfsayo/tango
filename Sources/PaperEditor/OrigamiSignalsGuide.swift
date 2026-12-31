extension PatchGuide {
    static let origamiSignals: [String: PatchGuide] = [
        "origamiSample": PatchGuide("Follows the input until Sample turns off.", inputs: ["value": "Signal to track.", "sample": "Track while on.", "reset": "Restore the default while not sampling."], outputs: ["value": "Last sampled value."], tags: ["hold", "sample"]),
        "origamiDelta": PatchGuide("Subtracts the last frame’s value from the current one.", inputs: ["value": "Number to track."], outputs: ["velocity": "Change per frame, initially zero."], tags: ["velocity", "delta"]),
        "origamiSwitch": PatchGuide("Flip takes priority over Turn On, and Turn On over Turn Off.", inputs: ["flip": "Toggle the current choice.", "turnOn": "Set the choice.", "turnOff": "Clear the choice."], outputs: ["on": "Current choice."], tags: ["switch", "priority"]),
        "origamiRandom": PatchGuide("Samples a value in a range.", inputs: ["randomize": "Draw a new sample on a pulse.", "start": "First endpoint.", "end": "Second endpoint."], outputs: ["value": "Held until the next pulse."], tags: ["random", "sample"]),
        "origamiRound": PatchGuide("Rounds to a chosen decimal place.", inputs: ["value": "Number to round.", "places": "0 for integers, −1 for tens."], outputs: ["rounded": "Nearest value.", "down": "Toward negative infinity.", "up": "Toward positive infinity."], tags: ["floor", "ceil", "round"]),
        "origamiReverseProgress": PatchGuide("Reverses the direction of a transition.", inputs: ["progress": "Original progress."], outputs: ["progress": "One minus the input."], tags: ["reverse", "progress"]),
        "origamiArctangent": PatchGuide("Finds the direction of a vector.", inputs: ["x": "Horizontal component.", "y": "Vertical component."], outputs: ["angle": "Degrees from the positive X axis."], tags: ["atan2", "angle"]),
        "origamiPulseOnChange": PatchGuide("Detects changes after the first evaluation.", inputs: ["value": "Value to watch."], outputs: ["changed": "Pulses on each change."], tags: ["pulse", "change"]),
        "origamiCurve": PatchGuide("Applies an easing curve to progress.", inputs: ["progress": "Linear progress.", "curve": "0 for linear. Each group of three selects in, out or both for quadratic, cubic, exponential and sine curves."], outputs: ["progress": "Eased progress."], tags: ["easing", "curve"]),
        "origamiUnpackDPad": PatchGuide("Splits a directional pad into held directions.", inputs: ["dpad": "Horizontal and vertical axes."], outputs: ["up": "Positive Y.", "right": "Positive X.", "down": "Negative Y.", "left": "Negative X."], tags: ["gamepad", "controller"]),
        "origamiMouse": PatchGuide("Tracks the pointer across the screen.", outputs: ["position": "Pointer location in prototype points."], tags: ["mouse", "pointer"]),
        "origamiSingleTouch": PatchGuide("Tracks the first active touch.", outputs: ["down": "On while touching.", "location": "Touch location in prototype points."], tags: ["touch", "position"]),
        "origamiMouseCursor": PatchGuide("Sets the desktop pointer when Set pulses.", inputs: ["cursor": "0 hides, 1 uses an image, 2 restores the arrow.", "image": "Cursor image asset.", "set": "Apply the selection.", "size": "Display size of the custom cursor."], tags: ["mouse", "cursor"]),
    ]
}
