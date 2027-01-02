import Foundation
import PaperModel

/// Maps detector pixels into the parent view. As in Diamond, stretch ignores
/// scale, and rotation and pivot don't enter the positioning adjustment.
struct OrigamiImageProjection: Equatable {
    var origin: Point2
    var scale: Point2
    var originalScale = Point2(x: 1, y: 1)

    func point(_ p: Point2) -> Point2 {
        Point2(x: (origin.x + p.x * scale.x).clampedFinite, y: (origin.y + p.y * scale.y).clampedFinite)
    }

    func size(_ p: Point2) -> Point2 {
        Point2(x: (p.x * scale.x).clampedFinite, y: (p.y * scale.y).clampedFinite)
    }

    func absolute(_ p: Point2) -> Point2 {
        Point2(x: p.x * originalScale.x, y: p.y * originalScale.y)
    }
}

extension OrigamiImageProjection {
    init(view: ResolvedLayer, pixels: Size2, scanned: Size2, screenScale: Double) {
        var size = view.size
        if size.width == 0 && size.height == 0 {
            let density = screenScale > 0 ? screenScale : 1
            size = Size2(width: pixels.width / density, height: pixels.height / density)
        } else if size.width == 0 {
            size.width = pixels.width / pixels.height * size.height
        } else if size.height == 0 {
            size.height = pixels.height / pixels.width * size.width
        }
        let mode = view.value(.contentMode).textValue
        var stream = Size2.zero
        origin = view.origin
        origin.x += (view.size.width - size.width) * view.anchor.x
        origin.y += (view.size.height - size.height) * view.anchor.y
        if mode == "Stretch" {
            stream = size
        } else if mode == "Fit" || mode == "Fill" {
            let x = size.width / pixels.width, y = size.height / pixels.height
            // The side the stream fills is scaled along its own axis.
            let byHeight = mode == "Fit" ? y <= x : y > x
            let factor = byHeight ? y * view.scaleY : x * view.scale
            stream = Size2(width: pixels.width * factor, height: pixels.height * factor)
            origin.x += (size.width - stream.width) / 2
            origin.y += (size.height - stream.height) / 2
        }
        scale = Point2(x: stream.width / scanned.width, y: stream.height / scanned.height)
        originalScale = Point2(x: pixels.width / scanned.width, y: pixels.height / scanned.height)
    }
}

package final class OrigamiImageDetection {
    package enum Kind: String, Sendable {
        case qr = "origamiQRDetection"
        case face = "origamiFaceDetection"
        case hand = "origamiHandDetection"
        case saliency = "origamiSaliencyDetection"

        func settings(_ inputs: [[Value]]) -> Int {
            switch self {
            case .qr: OrigamiAnimation.integer(inputs[2].first?.numberValue ?? 0) == 1 ? 1 : 0
            case .face: OrigamiFaceDetection.settings(inputs)
            case .hand: OrigamiHandDetection.settings(inputs)
            case .saliency: OrigamiSaliencyDetection.settings(inputs)
            }
        }

        var empty: Features {
            switch self {
            case .qr: .qr([])
            case .face: .face([])
            case .hand: .hand([])
            case .saliency: .saliency([])
            }
        }
    }

    package enum Features: Sendable {
        case qr([OrigamiQRDetection.Code])
        case face([OrigamiFaceDetection.Feature])
        case hand([OrigamiHandDetection.Feature])
        case saliency([OrigamiSaliencyDetection.Feature])

        func outputs(_ inputs: [[Value]], projection: OrigamiImageProjection) -> [[Value]] {
            switch self {
            case .qr(let codes): return OrigamiQRDetection.rows(codes, projection: projection)
            case .face(let faces): return OrigamiFaceDetection.rows(faces, inputs: inputs, projection: projection)
            case .hand(let hands): return OrigamiHandDetection.rows(hands, inputs: inputs, projection: projection)
            case .saliency(let regions): return OrigamiSaliencyDetection.columns(regions, projection: projection)
            }
        }
    }

    /// A request's identity lasts exactly as long as its selection stays active.
    package final class Request {
        package let kind: Kind
        package let layer: LayerID
        package let settings: Int
        private var result: (features: Features, pixels: Size2, scanned: Size2, screenScale: Double)?
        private var cache: (projection: OrigamiImageProjection, options: [Value?], outputs: [[Value]])?

        init(kind: Kind, layer: LayerID, settings: Int) {
            self.kind = kind
            self.layer = layer
            self.settings = settings
        }

        package func clear() {
            result = nil
            cache = nil
        }

        package func apply(_ features: Features, pixels: Size2, scanned: Size2, screenScale: Double) {
            result = (features, pixels, scanned, screenScale)
            cache = nil
        }

        func outputs(_ inputs: [[Value]], in root: ResolvedLayer) -> [[Value]] {
            guard let result, let view = root.find(layer) else { return kind.empty.outputs(inputs, projection: .identity) }
            let projection = OrigamiImageProjection(view: view, pixels: result.pixels, scanned: result.scanned, screenScale: result.screenScale)
            let options = inputs.dropFirst(2)
            if let cache, cache.projection == projection, options.elementsEqual(cache.options, by: { $0.first == $1 }) {
                return cache.outputs
            }
            let outputs = result.features.outputs(inputs, projection: projection)
            cache = (projection, options.map(\.first), outputs)
            return outputs
        }
    }

    private var previous: [NodeID: Request] = [:]
    package private(set) var requests: [NodeID: Request] = [:]
    private(set) var isEnabled = false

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

    func evaluate(_ kind: Kind, node: NodeID, inputs: [[Value]], in root: ResolvedLayer) -> [[Value]] {
        guard inputs[0].first?.boolValue == true else { return kind.empty.outputs(inputs, projection: .identity) }
        isEnabled = true
        guard let target = inputs[1].first, let layer = UUID(uuidString: target.textValue) else {
            return kind.empty.outputs(inputs, projection: .identity)
        }
        let settings = kind.settings(inputs)
        let request: Request
        if let prior = previous[node], prior.kind == kind, prior.layer == layer, prior.settings == settings {
            request = prior
        } else {
            request = Request(kind: kind, layer: layer, settings: settings)
        }
        requests[node] = request
        return request.outputs(inputs, in: root)
    }
}

private extension OrigamiImageProjection {
    static let identity = Self(origin: .zero, scale: Point2(x: 1, y: 1))
}
