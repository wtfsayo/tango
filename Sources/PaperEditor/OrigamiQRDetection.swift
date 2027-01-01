nonisolated extension OrigamiGraph {
    static func qrDetectionPort(tag: UInt64, input: Bool) -> String? {
        switch (input, tag) {
        case (true, 1): "enable"
        case (true, 2): "layer"
        case (true, 3): "quality"
        case (false, 100): "detected"
        case (false, 101): "message"
        case (false, 102): "topLeft"
        case (false, 103): "topRight"
        case (false, 104): "bottomLeft"
        case (false, 105): "bottomRight"
        default: nil
        }
    }
}

extension PatchGuide {
    static let origamiQRDetection: [String: PatchGuide] = [
        "origamiQRDetection": PatchGuide(
            "Reads QR codes on this device without starting the camera. Only the first value of each input counts. Each code produces one row, with corners in the parent view’s coordinates.",
            tip: "Use QR Detected to hide an overlay when there’s no code. The patch then returns one row with an empty message and zero corners.",
            inputs: ["enable": "Scan while on. Off clears the results.", "layer": "ID of an image or video view.",
                     "quality": "Detection accuracy: 0 Low or 1 High."],
            outputs: ["detected": "On for each code found.", "message": "Text in the code.",
                      "topLeft": "Top left corner.", "topRight": "Top right corner.",
                      "bottomLeft": "Bottom left corner.", "bottomRight": "Bottom right corner."],
            tags: ["qr", "barcode", "image", "video", "scan"])
    ]
}
