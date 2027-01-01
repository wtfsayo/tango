nonisolated extension OrigamiGraph {
    static func saliencyDetectionPort(tag: UInt64, input: Bool) -> String? {
        switch (input, tag) {
        case (true, 1): "enable"
        case (true, 2): "layer"
        case (true, 3): "type"
        case (false, 100): "detected"
        case (false, 101): "position"
        case (false, 102): "size"
        case (false, 103): "error"
        case (false, 104): "errorDescription"
        default: nil
        }
    }
}

extension PatchGuide {
    static let origamiSaliencyDetection: [String: PatchGuide] = [
        "origamiSaliencyDetection": PatchGuide(
            "Finds regions that stand out in an image or video on this device. Only the first value of each input counts. Position and Size give one rectangle per region.",
            tip: "Use Region Detected to hide an overlay when there’s no region. Position and Size then both return zero.",
            inputs: ["enable": "Scan while on. Off clears the results.", "layer": "ID of an image or video view.",
                     "type": "0 Object Based finds prominent objects. 1 Attention Based predicts where people will look."],
            outputs: ["detected": "On when at least one region stands out.",
                      "position": "Top left corner in the parent view’s coordinates.", "size": "Width and height in points.",
                      "error": "On if detection failed.", "errorDescription": "The detector’s explanation of the failure."],
            tags: ["saliency", "attention", "object", "image", "video"])
    ]
}
