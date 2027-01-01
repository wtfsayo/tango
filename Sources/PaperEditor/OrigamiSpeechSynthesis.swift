nonisolated extension OrigamiGraph {
    static func speechSynthesisPort(tag: UInt64, input: Bool) -> String? {
        switch (input, tag) {
        case (true, 1): "text"
        case (true, 2): "play"
        case (true, 3): "reset"
        case (true, 4): "language"
        case (false, 20): "currentText"
        case (false, 21): "rangeStart"
        case (false, 22): "rangeLength"
        default: nil
        }
    }
}

extension PatchGuide {
    static let origamiSpeechSynthesis: [String: PatchGuide] = [
        "origamiSpeechSynthesis": PatchGuide(
            "Reads text aloud with a system voice while the player is visible and sound is on. Text stays on this device. Up to 16 voices can play or pause at once. Extra rows don’t queue.",
            tip: "To hear it again after it ends, turn Play off and on or send a Reset pulse.",
            inputs: ["text": "Words to read. Changing the text starts over.",
                     "play": "Turn on to start or resume. Turn off to pause.",
                     "reset": "Return to the beginning. If Play is on, start again immediately.",
                     "language": "Choose a language for the system voice. Default (0) uses the device’s language."],
            outputs: ["currentText": "Word or phrase the voice is speaking.",
                      "rangeStart": "Offset from the start of Text in UTF-16 units, starting at zero.",
                      "rangeLength": "Length of the spoken segment in UTF-16 units. Zero when it ends."],
            tags: ["speech", "synthesis", "tts", "voice", "speak", "audio", "read", "aloud", "origami"])
    ]
}
