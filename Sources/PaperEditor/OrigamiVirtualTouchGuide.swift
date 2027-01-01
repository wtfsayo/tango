extension PatchGuide {
    static let origamiVirtualTouch: [String: PatchGuide] = [
        "origamiVirtualTouch": PatchGuide(
            "Touches the prototype from the patch graph. While Down is on, a touch is held at Position and lands like a finger: on the frontmost view there with an Interaction or another touch patch, which reports it as it would a finger's, and in Touches’ list after the fingers. A touch made on one frame arrives on the next, and lifts on the frame after Down turns off. Each row of a loop with Down on is its own finger, and several Virtual Touch patches press together. It only touches the prototype: it never moves the pointer, types, focuses a text field or reaches another app.",
            tip: "Drive Down and Position from a Timeline or a Transition to make a prototype tap through its own flow, or hold Down while animating Position to drag a card.",
            inputs: [
                "down": "Holds a touch for this row while on. Turning it off lifts the touch a frame later; a row with Down off makes no touch at all.",
                "position": "Where the touch lands, in points from the prototype’s top-left corner. Touches lists it exactly so, where a finger is measured from the center; views measure it in their own coordinates, as they do a finger.",
                "force": "How hard it presses, passed on as given, negative and above 1 included. 0 by default.",
            ],
            tags: ["virtual touch", "simulated touch", "synthetic touch", "fake tap", "automate", "autoplay", "demo", "test", "programmatic tap", "multi-touch", "press", "origami"]
        ),
    ]
}
