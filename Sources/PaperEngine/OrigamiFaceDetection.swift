import Foundation
import PaperModel

extension StandardPatches {
    // FaceDetectionPatch::prototypePatch: tags 1–5 in, 100–110 out, same defaults.
    static let origamiFaceDetection = PatchDefinition(
        kind: "origamiFaceDetection", name: "Face Detection", category: .media,
        summary: "Find faces, eyes and mouths in a view’s picture or video frame on this device.",
        inputs: [PortSpec("enable", "Enable", .bool, .bool(true)),
                 PortSpec(OrigamiLayerTarget.port, "Layer", .text),
                 PortSpec("maxFaces", "Max Faces", .number, .number(10)),
                 PortSpec("quality", "Quality", .number, options: ["Low", "High"]),
                 PortSpec("positioning", "Positioning", .number, options: ["Relative", "Absolute"])],
        outputs: [PortSpec("detected", "Face Detected", .bool), PortSpec("position", "Face Position", .point),
                  PortSpec("size", "Face Size", .size), PortSpec("angle", "Face Angle", .number),
                  PortSpec("leftEyeDetected", "Left Eye Detected", .bool), PortSpec("leftEye", "Left Eye Position", .point),
                  PortSpec("rightEyeDetected", "Right Eye Detected", .bool), PortSpec("rightEye", "Right Eye Position", .point),
                  PortSpec("mouthDetected", "Mouth Detected", .bool), PortSpec("mouth", "Mouth Position", .point),
                  PortSpec("trackingID", "Tracking ID", .number)])
}

/// FaceDetectionPatch (7106) reads one target and produces a loop of faces, as
/// engine::Face (foundation/face.h) holds them: image pixels, y down from the top left.
package enum OrigamiFaceDetection {
    package struct Feature: Sendable, Equatable {
        /// The tracker's ID + 1 on High, else the face's index + 1; 0 is IDInvalid.
        package let identifier: Int
        /// Top-left corner of the face's box.
        package let position: Point2
        package let size: Size2
        package let angle: Double?
        package let leftEye, rightEye, mouth: Point2?

        package init(identifier: Int, position: Point2, size: Size2, angle: Double?,
                     leftEye: Point2?, rightEye: Point2?, mouth: Point2?) {
            self.identifier = identifier
            self.position = position
            self.size = size
            self.angle = angle
            self.leftEye = leftEye
            self.rightEye = rightEye
            self.mouth = mouth
        }
    }

    /// ImageDetectorQuality: 1 is HIGH (accuracy high with tracking), anything else LOW.
    /// Max Faces only trims the detector's list, so the scan needs nothing else.
    static func settings(_ inputs: [[Value]]) -> Int {
        OrigamiAnimation.integer(inputs[3].first?.numberValue ?? 0) == 1 ? 1 : 0
    }

    static let empty: [[Value]] = [[.bool(false), .point(.zero), .size(.zero), .number(0), .bool(false), .point(.zero),
                                    .bool(false), .point(.zero), .bool(false), .point(.zero), .number(0)]]

    static func rows(_ features: [Feature], inputs: [[Value]], projection: OrigamiImageProjection) -> [[Value]] {
        guard inputs[0].first?.boolValue == true, !features.isEmpty else { return empty }
        let maxFaces = OrigamiAnimation.integer(inputs[2].first?.numberValue ?? 0)
        // FaceDetectionPatch::evaluate clears the faces only for a negative Max Faces.
        // Max Faces 0 keeps them, and the count's lower bound of 1 reports the first.
        guard maxFaces >= 0 else { return empty }
        let count = max(1, min(maxFaces, features.count))
        // The patch only builds a PositioningAdjustment when its `l` is set, and
        // nothing sets it: Relative and Absolute both report image pixels.
        func point(_ p: Point2?) -> Value { .point(p.map { projection.absolute($0) } ?? .zero) }
        return features.prefix(count).map { face in
            let size = projection.absolute(Point2(x: face.size.width, y: face.size.height))
            return [.bool(face.identifier != 0), point(face.position), .size(Size2(width: size.x, height: size.y)),
                    .number(face.angle ?? 0), .bool(face.leftEye != nil), point(face.leftEye),
                    .bool(face.rightEye != nil), point(face.rightEye), .bool(face.mouth != nil), point(face.mouth),
                    .number(Double(face.identifier))]
        }
    }
}
