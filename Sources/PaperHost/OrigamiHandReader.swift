import CoreGraphics
import PaperEngine
import PaperModel
import Vision

enum OrigamiHandReader {
    nonisolated static func read(_ image: CGImage, settings: Int) -> [OrigamiHandDetection.Feature] {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = settings
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        guard let hands = request.results else { return [] }
        return hands.map { hand in
            feature(chirality: hand.chirality) { name in
                guard let point = try? hand.recognizedPoint(name) else { return .zero }
                return pixel(point.location, confidence: point.confidence, width: image.width, height: image.height)
            }
        }
    }

    // DRImageDetector keeps a zero pixel for an uncertain joint, even when other
    // joints in the same finger are visible. Relative positioning applies later.
    nonisolated static func pixel(_ location: CGPoint, confidence: Float, width: Int, height: Int) -> Point2 {
        guard Double(confidence) >= 0.01 else { return .zero }
        let p = VNImagePointForNormalizedPoint(location, width, height)
        return Point2(x: p.x, y: Double(height) - p.y)
    }

    nonisolated static func feature(chirality: VNChirality, joint: (VNHumanHandPoseObservation.JointName) -> Point2)
        -> OrigamiHandDetection.Feature {
        let side: OrigamiHandDetection.Feature.Chirality = switch chirality {
        case .left: .left
        case .right: .right
        default: .unknown
        }
        return .init(chirality: side, wrist: joint(.wrist), fingers: [
            [joint(.thumbTip), joint(.thumbIP), joint(.thumbMP), joint(.thumbCMC)],
            [joint(.indexTip), joint(.indexDIP), joint(.indexPIP), joint(.indexMCP)],
            [joint(.middleTip), joint(.middleDIP), joint(.middlePIP), joint(.middleMCP)],
            [joint(.ringTip), joint(.ringDIP), joint(.ringPIP), joint(.ringMCP)],
            [joint(.littleTip), joint(.littleDIP), joint(.littlePIP), joint(.littleMCP)]
        ])
    }
}
