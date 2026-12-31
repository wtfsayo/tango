extension PatchGuide {
    static var trackingGuides: [String: PatchGuide] {
        [
            "liveFaceTracking": PatchGuide(
                "Detects the first face in the live camera with on-device Vision. Adding this patch requests camera access while the prototype is visible; nothing is uploaded. Offline previews do not run the camera. Position and Size are normalized to the camera image, not the cropped Camera view.",
                tip: "Use Detected to show a marker and Position to place it after mapping the normalized coordinates into your layout.",
                outputs: ["available": "On while camera analysis is available.", "detected": "On when a face is visible.", "position": "The face's center, from 0 to 1, with the origin at the image's top left.", "size": "The face bounds as a fraction of the image's width and height."],
                tags: ["vision", "face", "camera", "tracking", "detection"]
            ),
            "liveHandTracking": PatchGuide(
                "Detects one hand in the live camera with on-device Vision. Adding this patch requests camera access while the prototype is visible; nothing is uploaded. Offline previews do not run the camera. Points are normalized to the camera image, not the cropped Camera view.",
                tip: "Use Index Tip Detected before following Index Tip; an individual joint can be hidden even when a hand is detected.",
                outputs: ["available": "On while camera analysis is available.", "detected": "On when a hand is visible.", "wrist": "Wrist position from 0 to 1, with the origin at the image's top left.", "indexTip": "Index fingertip position in normalized image coordinates.", "wristDetected": "On when the wrist has sufficient confidence.", "indexTipDetected": "On when the fingertip has sufficient confidence."],
                tags: ["vision", "hand", "finger", "camera", "tracking", "pose"]
            ),
        ]
    }
}
