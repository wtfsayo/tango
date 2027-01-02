extension PatchGuide {
    static let origamiVirtualTouch: [String: PatchGuide] = [
        "origamiVirtualTouch": PatchGuide(
            "The frontmost view with an Interaction or another touch patch receives the touch. Touches lists it after real fingers. Each loop row with Down on acts as a separate finger, and several Virtual Touch patches can press together. Virtual touches don’t move the pointer, focus a text field or send input to other apps.",
            tip: "Add an Interaction to a card. Set Position to a point inside the card, then turn Down on and off to trigger Tap. To drag instead, change Position while Down is on.",
            inputs: [
                "down": "Off by default. Turn it on to hold a touch and off to lift it. Both changes take effect one frame later.",
                "position": "Where the touch lands, in points from the prototype’s top-left corner. Touches reports this position unchanged, unlike a real finger’s position measured from the center.",
                "force": "How hard it presses, passed on as given, negative and above 1 included. 0 by default.",
            ],
            tags: ["virtual touch", "simulated touch", "synthetic touch", "fake tap", "automate", "autoplay", "demo", "test", "programmatic tap", "multi-touch", "press", "origami"]
        ),
    ]
}
