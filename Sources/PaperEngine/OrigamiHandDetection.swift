import PaperModel

extension StandardPatches {
    static let origamiHandDetection = PatchDefinition(
        kind: "origamiHandDetection", name: "Hand Joint Detection", category: .media,
        summary: "Find wrists and finger joints in a view’s picture or video frame on this device.",
        inputs: [PortSpec("enable", "Enable", .bool, .bool(true)),
                 PortSpec(OrigamiLayerTarget.port, "Layer", .text),
                 PortSpec("maxHands", "Max Hands", .number, .number(2)),
                 PortSpec("positioning", "Positioning", .number, .number(0), options: ["Relative", "Absolute"])],
        outputs: [PortSpec("hands", "Hands", .json, .array([]))])
}

/// HandJointDetectionPatch (7125) returns one JSON array, not one loop row per hand.
package enum OrigamiHandDetection {
    package struct Feature: Sendable {
        package enum Chirality: Int, Sendable { case unknown = 0, left = 1, right = 2 }
        package let chirality: Chirality
        package let wrist: Point2
        /// Thumb to little finger, each from tip to base.
        package let fingers: [[Point2]]

        package init(chirality: Chirality, wrist: Point2, fingers: [[Point2]]) {
            self.chirality = chirality
            self.wrist = wrist
            self.fingers = fingers
        }
    }

    static func settings(_ inputs: [[Value]]) -> Int {
        let count = OrigamiAnimation.integer(inputs[2].first?.numberValue ?? 2)
        return min(16, max(1, count))
    }

    static func rows(_ features: [Feature], inputs: [[Value]], projection: OrigamiImageProjection) -> [[Value]] {
        guard !features.isEmpty else { return [[.array([])]] }
        let relative = OrigamiAnimation.integer(inputs[3].first?.numberValue ?? 0) == 0
        func joint(_ pixel: Point2) -> Value {
            let point = relative ? projection.point(pixel) : projection.absolute(pixel)
            return .object(["x": .number(point.x), "y": .number(point.y)])
        }
        let hands = features.prefix(settings(inputs)).map { hand in
            Value.object(["chirality": .number(Double(hand.chirality.rawValue)),
                          "wrist": joint(hand.wrist),
                          "fingers": .array(hand.fingers.map { .array($0.map(joint)) })])
        }
        return [[.array(hands)]]
    }
}
