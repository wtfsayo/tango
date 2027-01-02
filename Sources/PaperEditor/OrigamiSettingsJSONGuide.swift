extension PatchGuide {
    static let origamiSettingsJSON: [String: PatchGuide] = [
        "origamiSettingsJSON": PatchGuide(
            "Settings JSON uses two fixed keys. A loop on either input gives you one object per item.",
            tip: "Connect the output to Value for Key and enter Bar to read the color channels. Use JSON Object to choose your own keys.",
            inputs: [
                "foo": "The index to store under Foo. Fractional values truncate toward zero.",
                "bar": "The color to store under Bar. X, Y, Z and W hold red, green, blue and alpha, respectively.",
            ],
            outputs: ["json": "An object with a number in Foo and four color channels in Bar."],
            tags: ["origami", "json", "settings", "object", "dictionary", "index", "color", "rgba"]
        ),
    ]
}
