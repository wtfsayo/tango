import CoreImage
import Foundation
import PaperEngine
import PaperModel

/// DRImageDetector's `_detectFacesOnImage` with DRDetector's face detectors: Core Image,
/// Low or High accuracy (High also tracks), no per-image options.
nonisolated final class OrigamiFaceReader {
    // Owned by one ImageReader actor. Tracking never crosses between Viewers.
    private lazy var context = CIContext(options: nil)
    private var detectors: [Bool: CIDetector] = [:]

    func read(_ image: CGImage, settings: Int) -> [OrigamiFaceDetection.Feature] {
        let high = settings == 1
        if detectors[high] == nil {
            var options: [String: Any] = [CIDetectorAccuracy: high ? CIDetectorAccuracyHigh : CIDetectorAccuracyLow]
            if high { options[CIDetectorTracking] = true }
            detectors[high] = CIDetector(ofType: CIDetectorTypeFace, context: context, options: options)
        }
        guard let detector = detectors[high] else { return [] }
        let input = CIImage(cgImage: image)
        let extent = input.extent
        // _pointToFloatVec2WithExtent: y down from the top; only the Mac subtracts
        // the extent's x origin (always 0 for a whole picture).
        func point(_ p: CGPoint) -> Point2 {
            #if os(macOS)
            Point2(x: p.x - extent.origin.x, y: extent.size.height - p.y)
            #else
            Point2(x: p.x, y: extent.size.height - p.y)
            #endif
        }
        return detector.features(in: input).compactMap { $0 as? CIFaceFeature }.enumerated().map { index, feature in
            let bounds = feature.bounds
            // The box's bottom-left corner, y flipped, then shifted up by its height.
            let corner = point(bounds.origin)
            let angle: Double?
            if feature.hasFaceAngle {
                #if os(macOS)
                angle = Double(-feature.faceAngle)
                #else
                angle = Double(feature.faceAngle)
                #endif
            } else {
                angle = nil
            }
            // Shift identifier by 1 so that 0 means the face is invalid, in ID's
            // unsigned arithmetic (a tracking ID of -1 becomes 0).
            return OrigamiFaceDetection.Feature(
                identifier: (feature.hasTrackingID ? Int(feature.trackingID) : index) &+ 1,
                position: Point2(x: corner.x, y: corner.y - bounds.size.height),
                size: Size2(width: bounds.size.width, height: bounds.size.height),
                angle: angle,
                leftEye: feature.hasLeftEyePosition ? point(feature.leftEyePosition) : nil,
                rightEye: feature.hasRightEyePosition ? point(feature.rightEyePosition) : nil,
                mouth: feature.hasMouthPosition ? point(feature.mouthPosition) : nil)
        }
    }
}
