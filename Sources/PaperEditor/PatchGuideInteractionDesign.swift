import PaperModel

// Spec 6.4 and 7.4: motion and repeated-interface building blocks.
extension PatchGuide {
    static let interactionDesign: [String: PatchGuide] = [
        "optionRoute": PatchGuide(
            "Routes the selected value to one destination. Connect the same Option to several routes with different indices to make an option sender.",
            tip: "For each tab, set Index to its tab number, Value to its active color and Default to its resting color.",
            inputs: ["option": "Current selection.", "index": "The selection this route accepts.", "value": "Sent when selected.", "default": "Sent otherwise."],
            outputs: ["value": "The selected or default value."], tags: ["option sender", "demultiplexer", "tabs", "selection"]),
        "startPulse": PatchGuide(
            "Fires on the first frame of a fresh run.", tip: "Connect it to Start on a Stopwatch to time the prototype.",
            outputs: ["pulse": "One pulse at startup."], tags: ["initialize", "startup", "launch"]),
        "repeatingPulse": PatchGuide(
            "Fires immediately and repeats on the prototype clock, at most once per frame.",
            tip: "Connect Pulse to Increase on a Counter to advance slides automatically.",
            inputs: ["interval": "Seconds between pulses. Zero stops the timer."],
            outputs: ["pulse": "One pulse for each interval."], tags: ["clock", "timer", "frequency", "repeat"]),
        "stopwatch": PatchGuide(
            "Counts seconds while running. Start resumes the previous reading; Reset clears it without changing whether it runs.",
            tip: "Connect a press to Start and its release to Stop to measure how long it lasted.",
            inputs: ["start": "Begin or resume counting.", "stop": "Pause at the current reading.", "reset": "Clear elapsed time."],
            outputs: ["time": "Seconds counted."], tags: ["time", "timer", "duration", "elapsed"]),
        "mergePulses": PatchGuide(
            "Combines up to 24 events into one pulse per frame.", tip: "Connect each tab’s Tap to reset a shared timer.",
            inputs: ["pulse": "An event that should trigger the shared action."],
            outputs: ["pulse": "Fires when any input fires."], tags: ["or", "combine", "events", "either"]),
        "fluidSpring": PatchGuide(
            "Converts a duration and bounce into the response and damping used by Spring Animation. Bounce is translated to damping, not a separate animation.",
            tip: "Connect Response and Damping to a Spring Animation to tune a sheet's motion with Duration and Bounce.",
            inputs: ["duration": "Spring response in seconds, at least 0.01.", "bounce": "More bounce reduces damping; the resulting damping is kept between 0.05 and 2."],
            outputs: ["response": "Spring response in seconds.", "damping": "Spring damping ratio."],
            tags: ["spring", "duration", "bounce", "physics", "parameters"]),
        "motionVelocity": PatchGuide(
            "Measures how quickly a number changes between frames. The first reading is zero; after a change it returns to zero when the value stops.",
            tip: "Measure a changing position and use Velocity to inform a release.",
            inputs: ["value": "The number to measure."], outputs: ["velocity": "Change in value units per second."],
            tags: ["speed", "derivative", "rate", "movement"]),
        "smoothValue": PatchGuide(
            "Follows a changing number with exponential smoothing. Time is a time constant, not a fixed animation duration; zero follows immediately.",
            tip: "Smooth a noisy sensor reading before connecting it to a view.",
            inputs: ["value": "The target number.", "time": "Time constant in seconds; about 63% of the remaining distance is covered in this time."],
            outputs: ["value": "The smoothed number."], tags: ["filter", "lag", "low pass", "smoothing"]),
        "motionDecay": PatchGuide(
            "A Start pulse begins coasting from Position at Velocity, slowing exponentially until it stops. Changing the inputs alone does not restart it.",
            tip: "On Pan Ended, start a decay with the current position and release velocity.",
            inputs: ["position": "Starting position when Start pulses.", "velocity": "Starting speed in units per second.", "start": "A pulse starts or restarts the coast.", "rate": "Exponential decay rate per second; larger values stop sooner."],
            outputs: ["value": "Current position.", "velocity": "Current speed in units per second.", "moving": "On while the coast is moving."],
            tags: ["inertia", "coast", "friction", "fling", "deceleration"]),
        "rubberBand": PatchGuide(
            "Passes values inside the bounds unchanged and compresses values beyond them. Reversed bounds are accepted.",
            tip: "Put a drag through Rubber Band before drawing overscroll on a sheet.",
            inputs: ["value": "The unrestricted position.", "minimum": "One boundary.", "maximum": "The other boundary.", "dimension": "Resistance distance; larger values allow more movement beyond the boundary."],
            outputs: ["value": "Position with overscroll compressed."], tags: ["overscroll", "resistance", "elastic", "bounds", "drag"]),
        "magneticAttraction": PatchGuide(
            "Pulls a value toward a target when it is within Range. Attraction fades to zero at the edge of the range; Strength is limited to 0–1.",
            tip: "Use it to attract a dragged object toward an alignment guide.",
            inputs: ["value": "Position before attraction.", "target": "Position to attract toward.", "range": "Distance from Target within which attraction applies.", "strength": "Attraction strength from 0 to 1."],
            outputs: ["value": "Position after attraction."], tags: ["magnet", "snap", "alignment", "proximity"]),
        "motionHysteresis": PatchGuide(
            "Remembers an on/off state between two thresholds, preventing a noisy value near a boundary from switching repeatedly. It starts off.",
            tip: "Use separate thresholds to show and hide a compact header while scrolling.",
            inputs: ["value": "The value to compare.", "lower": "The off threshold; bounds may be supplied in either order.", "upper": "The on threshold."],
            outputs: ["on": "Turns on at or above the upper threshold and off at or below the lower threshold."],
            tags: ["threshold", "deadband", "schmitt trigger", "stability", "flicker"]),
        "detentSnap": PatchGuide(
            "Chooses the detent nearest the position projected using release velocity. With no detents it returns Value. Only the first 1,024 detents are considered.",
            tip: "Choose a sheet's resting position, then feed Target into a Spring Animation.",
            inputs: ["value": "Current position.", "velocity": "Release speed in units per second.", "projection": "Seconds of velocity to project, limited to 0–10.", "points": "Array of candidate positions."],
            outputs: ["target": "Nearest candidate to the projected position, or Value when none is available."],
            tags: ["snap", "sheet", "release", "projection", "resting point"]),
        "approximatelyEqual": PatchGuide(
            "Compares two numbers using an inclusive distance rather than exact equality.",
            tip: "Use a tolerance of 10 to detect when a drag comes within 10 points of a stop.",
            inputs: ["a": "The measured number.", "b": "The number to compare against.", "tolerance": "Maximum absolute difference."],
            outputs: ["result": "On while the difference is within tolerance."], tags: ["near", "equal", "threshold"]),
        "springSwitch": PatchGuide(
            "Slides between two stops. On release, it looks 180 ms ahead to choose a stop and springs there. Set both stops to the same value to drag freely and spring back.",
            tip: "Connect Interaction Down to Hold and the X part of Drag to Drag. Connect a reset button’s Tap to Turn Off.",
            inputs: ["start": "Value when off.", "end": "Value when on. It can be less than Start Value.",
                     "flip": "Toggle the destination.", "turnOn": "Select End Value.", "turnOff": "Select Start Value.",
                     "hold": "Follow the drag until release.", "drag": "Distance along one axis since the grab.",
                     "response": "Spring period in seconds.", "damping": "Damping ratio. Lower values bounce more.",
                     "enabled": "When off, ignore new input and let the spring settle."],
            outputs: ["value": "Current position.", "progress": "Zero at the start and one at the end, including any overshoot.",
                      "on": "Whether End Value is the destination."], tags: ["pop switch", "snap", "toggle", "swipe", "spring"]),
        "momentum": PatchGuide(
            "Follows Drag while held without jumping, including when caught mid-flight. On release it coasts, or springs to the detent nearest the velocity-projected position when detents are supplied.",
            tip: "Connect Pan’s Panning to Hold and its vertical translation and velocity to Drag and Release Velocity. Connect Moving back to Pan’s Moving input to catch the sheet at touch-down.",
            inputs: ["initial": "Starting position on first evaluation.", "hold": "On while dragging.", "drag": "Drag translation along one axis.", "releaseVelocity": "Release speed in units per second.", "rate": "Exponential decay rate while coasting without detents.", "detents": "Array of resting positions; empty permits a coast.", "projection": "Seconds of release velocity used to select a detent.", "response": "Detent spring response in seconds.", "damping": "Detent spring damping ratio."],
            outputs: ["value": "Current position.", "velocity": "Current speed in units per second.", "moving": "On while coasting or settling after release."],
            tags: ["drag", "inertia", "throw", "fling", "snap", "sheet"]),
        "stagger": PatchGuide(
            "Maps shared progress to a delayed progress for each index. Progress is clamped to 0–1 and the index to the count; the mapping also works in reverse.",
            tip: "Connect a Loop's Index and a shared Timeline to stagger repeated cards.",
            inputs: ["progress": "Shared progress from 0 to 1.", "index": "Zero-based item index.", "count": "Number of items, limited to 1–4096.", "delay": "Relative delay between consecutive items, from 0 to 1."],
            outputs: ["progress": "This item's progress from 0 to 1."], tags: ["cascade", "delay", "sequence", "repeated", "entrance"]),
        "sequence": PatchGuide(
            "Divides shared progress into equal consecutive steps and reports one step's local progress. Reversing the input reverses the sequence.",
            tip: "Use separate indices to animate a title and its controls in order.",
            inputs: ["progress": "Shared progress from 0 to 1.", "index": "Zero-based step index.", "count": "Number of steps, limited to 1–4096."],
            outputs: ["progress": "Progress through the selected step from 0 to 1."], tags: ["stages", "steps", "timeline", "choreography"]),
        "timeline": PatchGuide(
            "Plays normalized progress forward or backward, pauses at an endpoint, and can be scrubbed. Reset takes precedence over scrubbing and playback.",
            tip: "Connect Progress to several Transitions for coordinated motion; use a slider and Scrubbing to preview it.",
            inputs: ["playing": "On to play while not scrubbing.", "duration": "Seconds for a full traversal at speed 1.", "speed": "Playback multiplier; negative plays backward, zero pauses.", "scrubbing": "On to hold progress at Seek.", "seek": "Scrub position from 0 to 1.", "reset": "A pulse returns progress to zero."],
            outputs: ["progress": "Current position from 0 to 1.", "playing": "On while playback is advancing toward an endpoint.", "ended": "Pulses upon reaching either endpoint during playback."], tags: ["playhead", "scrub", "seek", "playback", "animation"]),
        "repeatAnimation": PatchGuide(
            "Repeats a normalized progress while Running is on. Reset returns it to zero, and turning Running off holds its position.",
            tip: "Connect Progress to a Transition for a repeating motion, and turn Running off when it is not visible.",
            inputs: ["running": "On to advance and repeat.", "duration": "Seconds per cycle.", "reset": "A pulse resets progress to zero."],
            outputs: ["progress": "Position in the current cycle, from 0 up to 1.", "cycle": "Pulses when one or more cycles complete in a frame."], tags: ["loop", "cycle", "repeat", "animation", "periodic"]),
        "path2D": PatchGuide(
            "Samples a cubic Bézier curve between Start and End, shaped by two control points. The tangent is a unit vector; a stationary tangent gives zero and angle zero.",
            tip: "Connect Timeline Progress to move a view along a curve and Angle to its rotation.",
            inputs: ["progress": "Curve parameter, clamped to 0–1.", "start": "Starting point.", "control1": "First control point.", "control2": "Second control point.", "end": "Ending point."],
            outputs: ["position": "Point on the curve.", "tangent": "Unit direction along the curve, or zero.", "angle": "Tangent angle in degrees."], tags: ["bezier", "curve", "path", "trajectory", "motion path"]),
        "sharedGeometry": PatchGuide(
            "Interpolates position and size between two frames using normalized progress. It produces both point and size values and their separate components.",
            tip: "Drive a single overlay view between a card's and a detail's geometry with an animated progress.",
            inputs: ["progress": "Interpolation progress, clamped to 0–1.", "fromPosition": "Starting position.", "fromSize": "Starting size.", "toPosition": "Ending position.", "toSize": "Ending size."],
            outputs: ["position": "Interpolated position.", "size": "Interpolated size.", "x": "Interpolated horizontal position.", "y": "Interpolated vertical position.", "width": "Interpolated width.", "height": "Interpolated height."], tags: ["shared element", "morph", "frame", "bounds", "transition"]),
        "loopDedupe": PatchGuide("Keeps the first occurrence of each value, preserving its order.", tip: "Remove repeated tags before displaying a list.", inputs: ["loop": "Values to deduplicate."], outputs: ["loop": "Distinct values in first-seen order.", "index": "Zero-based index in the result."], tags: ["unique", "distinct", "duplicates", "collection"]),
        "loopFilter": PatchGuide("Keeps, removes or repeats each loop value according to its Include count. Shorter inputs repeat cyclically; output is bounded by the loop limit.", tip: "Connect a comparison to Include to show only matching rows.", inputs: ["loop": "Values to select.", "include": "Count for each value: zero removes it, one keeps it, larger counts repeat it."], outputs: ["loop": "Selected values.", "index": "Zero-based index in the result."], tags: ["select", "where", "filter", "repeat", "collection"]),
        "loopReorder": PatchGuide("Selects values by a loop of zero-based indices, in the order supplied. Invalid indices are skipped; indices can repeat.", tip: "Use an index loop to arrange items in a chosen order.", inputs: ["loop": "Values to select from.", "indices": "Zero-based indices in the desired order."], outputs: ["loop": "Selected values in index order.", "index": "Zero-based index in the result."], tags: ["reorder", "permutation", "indices", "collection"]),
        "loopInsert": PatchGuide("A pulse inserts a value into a retained result. When the source loop changes, the result resets to that source. Invalid indices and inserts beyond the loop limit do nothing.", tip: "Insert an item at a selected row when a button is tapped.", inputs: ["loop": "Source values.", "value": "Value to insert.", "index": "Zero-based insertion position, including the end.", "insert": "A pulse inserts the value."], outputs: ["loop": "Current result.", "index": "Zero-based result index."], tags: ["insert", "add", "list", "collection"]),
        "loopAppend": PatchGuide("A pulse adds a value to the retained result. A changed source loop resets the result; the loop limit bounds its size.", tip: "Append a new item when a button is tapped.", inputs: ["loop": "Source values.", "value": "Value to append.", "append": "A pulse appends the value."], outputs: ["loop": "Current result.", "index": "Zero-based result index."], tags: ["append", "add", "list", "collection"]),
        "loopRemove": PatchGuide("A pulse removes the indexed value from the retained result. Invalid indices do nothing; a changed source loop resets the result.", tip: "Connect a row's selected index and a delete pulse to remove it.", inputs: ["loop": "Source values.", "index": "Zero-based index to remove.", "remove": "A pulse removes the indexed value."], outputs: ["loop": "Current result.", "index": "Zero-based result index."], tags: ["delete", "remove", "list", "collection"]),
        "loopRemoveLast": PatchGuide("A pulse removes the final value from the retained result. Removing from an empty result does nothing; a changed source loop resets the result.", tip: "Connect an undo-like button to remove the last entry.", inputs: ["loop": "Source values.", "remove": "A pulse removes the last value."], outputs: ["loop": "Current result.", "index": "Zero-based result index."], tags: ["pop", "remove", "last", "list"]),
        "loopReverse": PatchGuide("Outputs the values in the opposite order.", tip: "Reverse a list before displaying the newest item first.", inputs: ["loop": "Values to reverse."], outputs: ["loop": "Values in reverse order.", "index": "Zero-based result index."], tags: ["reverse", "order", "list", "collection"]),
        "loopShuffle": PatchGuide("Reorders values deterministically: the same source and seed produce the same order.", tip: "Use a seed to try different arrangements without changing the source.", inputs: ["loop": "Values to shuffle.", "seed": "Whole-number seed for the ordering."], outputs: ["loop": "Shuffled values.", "index": "Zero-based result index."], tags: ["random", "shuffle", "seed", "order"]),
        "loopSum": PatchGuide("Adds the numbers in a loop, returning zero for an empty loop.", tip: "Sum item prices to display a total.", inputs: ["loop": "Numbers to add."], outputs: ["sum": "Sum of the numbers."], tags: ["sum", "total", "reduce", "aggregate"]),
        "loopRunningTotal": PatchGuide("For each number, reports the sum of all preceding values. The first result is zero.", tip: "Use preceding widths as offsets for repeated items.", inputs: ["loop": "Numbers to accumulate."], outputs: ["total": "Sum before this item."], tags: ["prefix sum", "cumulative", "accumulate", "offset"]),
        "loopToArray": PatchGuide("Collects a loop's values into one array in row order, up to the loop limit.", tip: "Collect detent positions into an array for Momentum.", inputs: ["loop": "Values to collect."], outputs: ["array": "One array containing the values."], tags: ["array", "collect", "list", "convert"]),
        "loopAny": PatchGuide("Reports whether any value in a boolean loop is on. An empty loop is off.", tip: "Show a warning if any repeated field is invalid.", inputs: ["loop": "Boolean values to inspect."], outputs: ["any": "On if at least one value is on."], tags: ["any", "some", "boolean", "reduce", "exists"]),
    ]
}
