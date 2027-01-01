extension PatchGuide {
    static let origamiTouches: [String: PatchGuide] = [
        "origamiTrackpad": PatchGuide(
            "Lists the fingers on the Mac’s trackpad while the pointer is over the active Viewer. For touches on the prototype’s screen, use Touches instead.",
            tip: "Follow a finger by its id rather than its index. Lifting another finger can change the order.",
            outputs: [
                "touches": "One JSON array, largest id first. Each point runs from 0 to 1 across the pad and 0 to −1 from bottom to top. All fingers share the click force and button (None, Left, Right or Middle) at the last touch event. The array is empty after release and on iPhone.",
            ],
            tags: ["trackpad", "touchpad", "multitouch", "fingers", "force touch", "mac", "origami"]
        ),
        "origamiTouches": PatchGuide(
            "Reports every touch down anywhere on the screen, whatever view it lands on and whatever takes it, as one JSON array in the order the touches came down. It is empty when nothing is down, including the frame after the last touch lifts.",
            tip: "Connect Touches to Value at Index with Index 1, then Value for Key with Key point, to follow a second finger.",
            outputs: [
                "touches": "Each touch has an id, a point measured from the center of the prototype with y increasing downward, and a button (Left for a finger). The Player reports each touch’s force, including 0 on screens without pressure sensing. In the Viewer, held mouse buttons share one force: 1 for a click and up to 6.667 for a deep Force Touch click. A scripted tap without a pressure reading omits force.",
            ],
            tags: ["touches", "multitouch", "multi-touch", "fingers", "touch points", "force", "pressure", "3d touch", "origami"]
        ),
    ]
}
