import CoreGraphics
import Foundation
import PaperEngine
import PaperModel
import Vision

enum OrigamiSaliencyReader {
    nonisolated static func read(_ image: CGImage, settings: Int) -> [OrigamiSaliencyDetection.Feature] {
        let request: VNImageBasedRequest
        switch settings {
        case 0: request = VNGenerateObjectnessBasedSaliencyImageRequest()
        case 1: request = VNGenerateAttentionBasedSaliencyImageRequest()
        default: return [.init(error: "Unknown error.")]
        }
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return [.init(error: (error as NSError).description)]
        }
        guard let observation = request.results?.last as? VNSaliencyImageObservation,
              let objects = observation.salientObjects else { return [] }
        return objects.map { region($0.boundingBox, width: image.width, height: image.height) }
    }

    /// Vision measures from the bottom left. Origami uses the rectangle’s top left in pixels.
    nonisolated static func region(_ normalized: CGRect, width: Int, height: Int) -> OrigamiSaliencyDetection.Feature {
        let rect = VNImageRectForNormalizedRect(normalized, width, height)
        return .init(position: Point2(x: rect.minX, y: Double(height) - rect.maxY),
                     size: Point2(x: rect.width, y: rect.height))
    }
}
