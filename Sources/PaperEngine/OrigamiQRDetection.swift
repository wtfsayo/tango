import Foundation
import PaperModel

extension StandardPatches {
    static let origamiQRDetection = PatchDefinition(
        kind: "origamiQRDetection", name: "QR Code Detection", category: .media,
        summary: "Read QR codes in a view’s picture or video frame on this device.",
        inputs: [PortSpec("enable", "Enable", .bool, .bool(true)),
                 PortSpec(OrigamiLayerTarget.port, "Layer", .text), PortSpec("quality", "Quality", .number, options: ["Low", "High"])],
        outputs: [PortSpec("detected", "QR Detected", .bool), PortSpec("message", "Message", .text),
                  PortSpec("topLeft", "Top Left", .point), PortSpec("topRight", "Top Right", .point),
                  PortSpec("bottomLeft", "Bottom Left", .point), PortSpec("bottomRight", "Bottom Right", .point)])
}

/// QRDetectionPatch (7116) reads one target and produces a loop of codes. The host
/// owns the pictures and detector; only measured pixel coordinates cross into Runtime.
package enum OrigamiQRDetection {
    package struct Code: Sendable {
        let message: String
        let topLeft, topRight, bottomLeft, bottomRight: Point2

        package init(message: String, topLeft: Point2, topRight: Point2, bottomLeft: Point2, bottomRight: Point2) {
            self.message = message
            self.topLeft = topLeft
            self.topRight = topRight
            self.bottomLeft = bottomLeft
            self.bottomRight = bottomRight
        }
    }

    static func rows(_ codes: [Code], projection: OrigamiImageProjection) -> [[Value]] {
        guard !codes.isEmpty else { return empty }
        return codes.map {
            [.bool(true), .text($0.message), .point(projection.point($0.topLeft)), .point(projection.point($0.topRight)),
             .point(projection.point($0.bottomLeft)), .point(projection.point($0.bottomRight))]
        }
    }

    private static let empty: [[Value]] = [[.bool(false), .text(""), .point(.zero), .point(.zero), .point(.zero), .point(.zero)]]
}
