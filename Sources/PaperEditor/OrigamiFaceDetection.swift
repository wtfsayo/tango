nonisolated extension OrigamiGraph {
    /// FaceDetectionPatch::Ports.
    static func faceDetectionPort(tag: UInt64, input: Bool) -> String? {
        switch (input, tag) {
        case (true, 1): "enable"
        case (true, 2): "layer"
        case (true, 3): "maxFaces"
        case (true, 4): "quality"
        case (true, 5): "positioning"
        case (false, 100): "detected"
        case (false, 101): "position"
        case (false, 102): "size"
        case (false, 103): "angle"
        case (false, 104): "leftEyeDetected"
        case (false, 105): "leftEye"
        case (false, 106): "rightEyeDetected"
        case (false, 107): "rightEye"
        case (false, 108): "mouthDetected"
        case (false, 109): "mouth"
        case (false, 110): "trackingID"
        default: nil
        }
    }
}

extension PatchGuide {
    static let origamiFaceDetection: [String: PatchGuide] = [
        "origamiFaceDetection": PatchGuide(
            "Finds faces, eyes and mouths in a view’s picture on this device without starting the camera. Only the first value of each input counts. Each face produces one row, in the picture’s own pixels measured from its top-left corner.",
            tip: "Check Face Detected before using a face: with no face the patch returns one row of false, zeros and Tracking ID 0. Add half of Face Size to Face Position for the face’s center.",
            inputs: ["enable": "Scan while on. Off clears the results.", "layer": "ID of an image or video view.",
                     "maxFaces": "Most faces reported, in the detector’s order. 0 still reports the first face.",
                     "quality": "Detection accuracy: 0 Low or 1 High. High also tracks faces between scans.",
                     "positioning": "0 Relative or 1 Absolute. Has no effect, as in Origami: positions stay in picture pixels."],
            outputs: ["detected": "On for each face found.", "position": "Top-left corner of the face’s box.",
                      "size": "Width and height of the face’s box.",
                      "angle": "The face’s tilt in degrees, as the detector reports it. 0 when it gives none.",
                      "leftEyeDetected": "Whether a left eye was found.", "leftEye": "Left eye point, or zero.",
                      "rightEyeDetected": "Whether a right eye was found.", "rightEye": "Right eye point, or zero.",
                      "mouthDetected": "Whether a mouth was found.", "mouth": "Mouth point, or zero.",
                      "trackingID": "The tracker’s ID + 1 on High, else the face’s place in the list + 1. 0 with no face."],
            tags: ["face", "eyes", "mouth", "image", "video", "camera", "detect", "vision"])
    ]
}
