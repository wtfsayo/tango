import PaperModel

// Spec 7.9: Origami's timing patches, evaluated as Origami evaluates them.
extension PatchGuide {
    static let origamiAnimation: [String: PatchGuide] = [
        "origamiPopAnimation": PatchGuide(
            "A spring tuned with Origami's Bounciness and Speed. It starts on its number, and each frame takes eight small steps toward the latest one; it stops once it is still and within a millionth of it.",
            tip: "Connect a Switch to Number and Value to a Transition to pop a view between two states.",
            inputs: ["value": "Where the spring settles. A point, size or color springs each component.", "bounciness": "Higher overshoots more; 0 does not bounce.", "speed": "Higher arrives sooner."],
            outputs: ["value": "The springing value."], tags: ["pop", "bouncy", "spring", "origami", "physics"]),
        "origamiPopSwitch": PatchGuide(
            "Drags between two stops, then springs to the one chosen by where it was released and how fast it was moving. Moving past either stop slows the drag and picks that stop; Flip, Turn On and Turn Off switch without a drag. Set both stops to the same value to drag freely and return to the start.",
            tip: "Choose Touch → Pop Switch on a view to wire a horizontal swipe. Change Gesture to use another direction or a pinch. Connect Value to the property you want to move.",
            inputs: ["start": "Value when off.", "end": "Value when on. It can be less than Start Value.",
                     "flip": "Switch to the other state.", "turnOn": "Select End Value.", "turnOff": "Select Start Value.",
                     "hold": "Follow the drag while on; releasing chooses a stop.", "drag": "Gesture value; its per-frame change moves Value.",
                     "bounciness": "How much the spring overshoots as Value settles.", "speed": "How quickly the spring settles.",
                     "enabled": "When off, ignore dragging and let the spring settle.",
                     "twoFinger": "When on, a screen-wide two-finger gesture drives Hold without Enable gating it."],
            outputs: ["value": "Current position, including overshoot.", "progress": "Zero at the start and one at the end, unclamped; zero when both stops are equal.",
                      "on": "Whether End Value is the selected stop."], tags: ["pop switch", "snap", "toggle", "swipe", "spring", "origami"]),
        "origamiClassicAnimation": PatchGuide(
            "Eases from where it is to its number over Duration. Any change to an input starts the ease again from the current value, so a number that changes every frame holds it still until the number settles.",
            tip: "Connect a Switch to Number and Value to a view's opacity for a timed fade.",
            inputs: ["value": "Where the ease ends.", "duration": "Seconds; zero or less jumps at once.", "curve": "0 linear; then quadratic, cubic, exponential and sinusoidal, each as in, out and in-out (1 to 12)."],
            outputs: ["value": "The eased value."], tags: ["classic", "easing", "curve", "duration", "origami"]),
        "origamiRepeatingAnimation": PatchGuide(
            "Runs progress from 0 to 1 over Duration and starts over, or runs back down when Mirrored. Turning it off holds the progress; turning it on resumes. Changing Duration or Mirrored, or a Reset pulse, starts again from 0.",
            tip: "Connect Progress to a Transition to pulse a view's scale forever.",
            inputs: ["enabled": "Runs while on.", "duration": "Seconds for one run from 0 to 1.", "curve": "Origami curve number, 0 to 12; 3 is quadratic in-out.", "mirrored": "Alternate between rising and falling.", "reset": "Start again from 0."],
            outputs: ["progress": "Eased progress from 0 to 1."], tags: ["loop", "repeat", "cycle", "oscillate", "origami"]),
        "origamiDelayOne": PatchGuide(
            "Holds the whole input loop for one frame. On the first frame, each row starts at the default for its type.",
            tip: "Subtract the delayed position from the current position to measure movement in one frame.",
            inputs: ["value": "The value to remember."],
            outputs: ["value": "The previous frame’s value and loop length."], tags: ["delay", "previous", "frame", "feedback", "origami"]),
        "origamiWait": PatchGuide(
            "Turns Fired on once Duration has passed. Each Start pulse turns it off and restarts the timer.",
            tip: "Connect Tap to Start and Fired to a view’s visibility to reveal it after the last tap.",
            inputs: ["start": "Start counting again.", "duration": "Seconds from the latest Start. Zero or less fires immediately."],
            outputs: ["fired": "Stays on until the next Start."], tags: ["wait", "timer", "delay", "origami"]),
        "origamiDelay": PatchGuide(
            "Queues each change of its value, the first one included, and passes on the oldest once Duration has gone by since it arrived, one per frame. Style 1 waits only for increases and Style 2 only for decreases; a change it does not wait for passes at once and drops the queue.",
            tip: "Connect a Switch to Value to turn a second view on a moment after the first.",
            inputs: ["value": "The value to pass on.", "duration": "Seconds each change waits; changing it affects changes already queued.", "style": "0 always, 1 when increasing, 2 when decreasing."],
            outputs: ["value": "The delayed value."], tags: ["delay", "queue", "wait", "later", "origami"]),
        "origamiSmoothValue": PatchGuide(
            "Each frame keeps the hysteresis share of its last output and takes the rest from its value, so it follows changes more slowly the closer the hysteresis is to 1. Falling Hysteresis of −1 uses the rising one.",
            tip: "Smooth a microphone's level before it scales a view.",
            inputs: ["value": "The number to follow.", "rising": "Share kept per frame while rising, 0 to 1.", "falling": "Share kept per frame while falling; −1 uses the rising one.", "reset": "While on, follows the value at once."],
            outputs: ["value": "The smoothed number."], tags: ["hysteresis", "filter", "smoothing", "low pass", "origami"]),
        "origamiSpringAnimation": PatchGuide(
            "A spring set by tension, friction and mass, stepped a millisecond at a time. While Gesture Active is on it follows its number exactly; on release it starts with Gesture Velocity.",
            tip: "Hold it with a drag's Down and release it with the drag's velocity.",
            inputs: ["value": "Where the spring settles.", "mass": "Heavier moves more slowly.", "tension": "Stiffness; higher pulls harder.", "friction": "Damping; higher settles with less bounce.", "gestureActive": "Follow the number directly while on.", "gestureVelocity": "Starting speed when the gesture ends."],
            outputs: ["value": "The springing value."], tags: ["spring", "tension", "friction", "mass", "physics", "origami"]),
        "origamiFluidSpring": PatchGuide(
            "The spring starts at Value. Change Value while it moves and it turns toward the new target without losing speed. While Gesture Active is on, it follows Value directly. On release it uses the last velocity recorded during the gesture.",
            tip: "Feed Response and Damping from a Fluid Spring Converter to set it by duration and bounce.",
            inputs: ["value": "Where the spring settles.", "response": "Seconds for one swing. Zero or less jumps to Value.", "damping": "1 is critically damped. Lower values bounce. At 0 the spring keeps oscillating.", "gestureActive": "Follow Value directly while on.", "gestureVelocity": "Units per second. A number drives every component equally. Connect Pan’s Velocity for separate X and Y speeds."],
            outputs: ["value": "The springing value.", "settled": "On at the target, including the first frame. Off while dragging. A spring passing through its target can still have velocity."], tags: ["spring", "swiftui", "response", "damping", "fluid", "origami"]),
        "origamiFluidSpringConverter": PatchGuide(
            "Converts SwiftUI's spring duration and bounce into a response and damping fraction. Bounce runs from −1 to 1: 0 just stops overshooting, above it bounces and below it settles more slowly.",
            tip: "Connect both outputs to a Fluid Spring Animation.",
            inputs: ["duration": "Seconds; the response.", "bounce": "From −1 to 1."],
            outputs: ["response": "Seconds for one swing.", "damping": "Damping fraction."], tags: ["spring", "swiftui", "duration", "bounce", "converter"]),
        "origamiSpringConverter": PatchGuide(
            "Converts a response and damping fraction into the tension and friction of a Tension Spring, and into Pop Animation's bounciness and speed. Zero response gives zeros.",
            tip: "Connect Tension and Friction to a Tension Spring to tune it like a SwiftUI spring.",
            inputs: ["response": "Seconds for one swing.", "dampingFraction": "1 settles without overshoot.", "mass": "Mass of the spring."],
            outputs: ["tension": "Stiffness.", "friction": "Damping.", "bounciness": "Pop Animation's bounciness.", "speed": "Pop Animation's speed."],
            tags: ["spring", "tension", "friction", "converter", "origami"]),
        "origamiBouncyConverter": PatchGuide(
            "Converts Pop Animation's bounciness and speed into the friction and tension of the spring it runs.",
            tip: "Connect Friction and Tension to a Tension Spring to match a Pop Animation.",
            inputs: ["bounciness": "Pop Animation's bounciness.", "speed": "Pop Animation's speed."],
            outputs: ["friction": "Damping of the spring.", "tension": "Stiffness of the spring."], tags: ["pop", "bouncy", "spring", "converter", "origami"]),
    ].merging(origamiBezier) { first, _ in first }.merging(origamiMomentumScrolling) { first, _ in first }
}
