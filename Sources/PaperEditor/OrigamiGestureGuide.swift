extension PatchGuide {
    static let origamiGesture: [String: PatchGuide] = [
        "origamiGesture": PatchGuide(
            "Follows one touch from press to release: the first that lands on the attached view or anything inside it, or with no view the first anywhere. It keeps following that finger after it slides off the view and ignores other fingers until it lifts; a finger already on the view then takes over in the same frame. Turning Enable off lets go of the touch without a Tap and stops the view catching touches for this patch.",
            tip: "Add Translation to a card’s resting position so it follows the finger, and hold Velocity from the frame before release to throw it with a spring.",
            inputs: [
                "layer": "The view whose touches are followed, by its ID; a cable picks it each frame. Empty follows a touch anywhere.",
                "enabled": "When off, every output is off or zero and the view stops catching touches for this patch.",
            ],
            outputs: [
                "down": "On while the followed touch is held, even after it leaves the view.",
                "tap": "Fires for one frame when the touch lifts without having moved more than 4 points from where it came down, however long it was held.",
                "position": "Where the touch is, from the centre of the view, or of the prototype with no view; zero when not down.",
                "velocity": "Points a second the touch moved since the last frame, in the view it came down on, with the vertical sign flipped; zero until it moves more than 4 points and on release.",
                "translation": "How far the touch is from where it came down, in screen points; zero until it moves more than 4 points, then the full distance, and zero on release.",
            ],
            tags: ["gesture", "touch", "tap", "press", "drag", "pan", "swipe", "fling", "throw", "velocity", "translation", "origami"]
        ),
    ]
}
