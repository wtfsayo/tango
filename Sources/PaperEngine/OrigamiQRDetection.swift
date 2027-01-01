import Foundation
import PaperModel

extension StandardPatches {
    static let origamiQRDetection = PatchDefinition(
        kind: "origamiQRDetection", name: "QR Code Detection", category: .media,
        summary: "Read QR codes in a view’s picture or video frame on this device.",
        inputs: [PortSpec("enable", "Enable", .bool, .bool(true)),
                 PortSpec(OrigamiLayerTarget.port, "Layer", .text), PortSpec("quality", "Quality", .number)],
        outputs: [PortSpec("detected", "QR Detected", .bool), PortSpec("message", "Message", .text),
                  PortSpec("topLeft", "Top Left", .point), PortSpec("topRight", "Top Right", .point),
                  PortSpec("bottomLeft", "Bottom Left", .point), PortSpec("bottomRight", "Bottom Right", .point)])
}

/// QRDetectionPatch (7116) reads one target and produces a loop of codes. The host
/// owns the pictures and detector; only measured pixel coordinates cross into Runtime.
package final class OrigamiQRDetection {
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

    /// Identity lasts only as long as this selection is continuously active. A late
    /// answer cannot repopulate a disabled, removed, retargeted or restarted patch.
    package final class Request {
        package let layer: LayerID
        package let highQuality: Bool
        private var codes: [Code] = []
        private var pixels = Size2.zero
        private var screenScale = 1.0
        private var projected: (origin: Point2, stream: Size2, rows: [[Value]])?

        init(layer: LayerID, highQuality: Bool) {
            self.layer = layer
            self.highQuality = highQuality
        }

        package func apply(_ codes: [Code], pixels: Size2, screenScale: Double) {
            self.codes = codes
            self.pixels = pixels
            self.screenScale = screenScale
            projected = nil
        }

        fileprivate func rows(in root: ResolvedLayer) -> [[Value]] {
            guard !codes.isEmpty, let view = root.find(layer) else { return OrigamiQRDetection.empty }
            // image_detection_patches_utils::positioningAdjustment. Use the latest
            // layout even when the picture itself hasn't changed. As in Origami,
            // stretch ignores scale, and rotation and pivot don't enter this mapping.
            var size = view.size
            if size.width == 0 && size.height == 0 {
                let scale = screenScale > 0 ? screenScale : 1
                size = Size2(width: pixels.width / scale, height: pixels.height / scale)
            } else if size.width == 0 {
                size.width = pixels.width / pixels.height * size.height
            } else if size.height == 0 {
                size.height = pixels.height / pixels.width * size.width
            }
            let mode = view.value(.contentMode).textValue
            let stream: Size2
            switch mode {
            case "Stretch": stream = size
            case "Fit", "Fill":
                let x = size.width / pixels.width, y = size.height / pixels.height
                let scale = (mode == "Fit" ? min(x, y) : max(x, y)) * view.scale
                stream = Size2(width: pixels.width * scale, height: pixels.height * scale)
            default: stream = .zero
            }
            let origin = view.origin
            let centered = mode == "Fit" || mode == "Fill"
            let x = origin.x + (view.size.width - size.width) * view.anchor.x + (centered ? (size.width - stream.width) / 2 : 0)
            let y = origin.y + (view.size.height - size.height) * view.anchor.y + (centered ? (size.height - stream.height) / 2 : 0)
            let offset = Point2(x: x, y: y)
            if let projected, projected.origin == offset, projected.stream == stream { return projected.rows }
            let sx = stream.width / pixels.width, sy = stream.height / pixels.height
            func point(_ p: Point2) -> Value {
                .point(Point2(x: (x + p.x * sx).clampedFinite, y: (y + p.y * sy).clampedFinite))
            }
            let rows: [[Value]] = codes.map {
                [.bool(true), .text($0.message), point($0.topLeft), point($0.topRight), point($0.bottomLeft), point($0.bottomRight)]
            }
            projected = (offset, stream, rows)
            return rows
        }
    }

    private static let empty: [[Value]] = [[.bool(false), .text(""), .point(.zero), .point(.zero), .point(.zero), .point(.zero)]]
    private var previous: [NodeID: Request] = [:]
    package private(set) var requests: [NodeID: Request] = [:]
    package private(set) var isEnabled = false

    func beginFrame() {
        isEnabled = false
        guard !previous.isEmpty || !requests.isEmpty else { return }
        swap(&previous, &requests)
        requests.removeAll(keepingCapacity: true)
    }

    func reset() {
        previous.removeAll()
        requests.removeAll()
        isEnabled = false
    }

    func rows(node: NodeID, inputs: [[Value]], in root: ResolvedLayer) -> [[Value]] {
        guard inputs[0].first?.boolValue == true else { return Self.empty }
        isEnabled = true
        guard let target = inputs[1].first, let layer = UUID(uuidString: target.textValue) else { return Self.empty }
        let high = OrigamiAnimation.integer(inputs[2].first?.numberValue ?? 0) == 1
        let request: Request
        if let prior = previous[node], prior.layer == layer, prior.highQuality == high {
            request = prior
        } else {
            request = Request(layer: layer, highQuality: high)
        }
        requests[node] = request
        return request.rows(in: root)
    }
}
