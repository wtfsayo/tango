nonisolated extension OrigamiGraph {
    static func handDetectionPort(tag: UInt64, input: Bool) -> String? {
        switch (input, tag) {
        case (true, 1): "enable"
        case (true, 2): "layer"
        case (true, 3): "maxHands"
        case (true, 4): "positioning"
        case (false, 100): "hands"
        default: nil
        }
    }
}

extension PatchGuide {
    static let origamiHandDetection: [String: PatchGuide] = [
        "origamiHandDetection": PatchGuide(
            "Finds hands on this device without starting the camera. Only the first value of each input counts.",
            tip: "Read fingers[1][0] on a hand for the index fingertip. Each finger lists four points from tip to base.",
            inputs: ["enable": "Scan while on. Off clears the results.", "layer": "ID of an image or video view.",
                     "maxHands": "Find 1 to 16 hands per image. The default is 2.",
                     "positioning": "0 for points in the parent view or 1 for pixels from the image’s top left."],
            outputs: ["hands": "An array of hands, empty if none are found. Each has chirality (0 unknown, 1 left, 2 right), a wrist point and fingers from thumb to little finger. Each point has x and y."],
            tags: ["hand", "joint", "pose", "finger", "gesture", "vision", "tracking"])
    ]
}
