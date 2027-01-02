extension PatchGuide {
    static let origamiIOSSystemColors: [String: PatchGuide] = [
        "origamiIOSSystemColors": PatchGuide(
            "Choose a named color from Origami’s iOS palette. Fills and labels include transparency, so the background shows through.",
            tip: "To follow the device, connect Appearance from Origami Device Info to Appearance here.",
            inputs: [
                "color": "The system color to use, such as Blue, Primary Fill or Secondary Label.",
                "appearance": "Light or Dark. The choice stays fixed unless you connect a cable.",
            ],
            outputs: ["color": "The selected color, including its opacity."],
            tags: ["ios", "palette", "dark mode", "light mode", "appearance", "fill", "label", "gray"]
        ),
    ]
}
