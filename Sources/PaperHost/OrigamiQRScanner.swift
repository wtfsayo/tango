import CoreImage
import Foundation
import PaperEngine
import PaperModel

/// The same Core Image detector and accuracy choices as DRDetector. Its context
/// and detectors stay on a worker, never on the host's display thread.
private actor QRReader {
    private var detectors: [Bool: CIDetector] = [:]

    func read(_ image: CGImage, highQuality: Bool) -> [OrigamiQRDetection.Code] {
        if detectors[highQuality] == nil {
            detectors[highQuality] = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [
                CIDetectorAccuracy: highQuality ? CIDetectorAccuracyHigh : CIDetectorAccuracyLow
            ])
        }
        guard let detector = detectors[highQuality] else { return [] }
        // Bound detector work for oversized assets; return original, top-down pixels.
        let scale = min(1, 4096 / CGFloat(max(image.width, image.height)))
        var input = CIImage(cgImage: image)
        if scale < 1 { input = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) }
        func point(_ p: CGPoint) -> Point2 {
            Point2(x: p.x / scale, y: Double(image.height) - p.y / scale)
        }
        return detector.features(in: input).compactMap { feature in
            guard let code = feature as? CIQRCodeFeature else { return nil }
            return OrigamiQRDetection.Code(message: code.messageString ?? "", topLeft: point(code.topLeft),
                topRight: point(code.topRight), bottomLeft: point(code.bottomLeft), bottomRight: point(code.bottomRight))
        }
    }
}

/// One in-flight image per host, with no waiting frames. A changing stream gets
/// the latest available frame at its turn, not a backlog of earlier frames.
final class OrigamiQRScanner {
    private final class Slot {
        let request: OrigamiQRDetection.Request
        let source: String
        weak var image: CGImage?
        var scanned: ContinuousClock.Instant?

        init(_ request: OrigamiQRDetection.Request, source: String, image: CGImage) {
            self.request = request
            self.source = source
            self.image = image
        }
    }

    private lazy var reader = QRReader()
    private var slots: [NodeID: Slot] = [:]
    private var nextScan: ContinuousClock.Instant?
    private(set) var work: Task<Void, Never>?

    func stop(runtime: Runtime) {
        slots.removeAll()
        for request in runtime.qrDetection.requests.values { request.apply([], pixels: .zero, screenScale: 1) }
        // Core Image can't cancel a synchronous detection. Keep its slot occupied
        // until it returns, even if the host starts again in the meantime.
    }

    func sync(runtime: Runtime, scale: Double, video: ((LayerID, String) -> CGImage?)? = nil,
              picture: (String) -> CGImage?) {
        let detection = runtime.qrDetection
        for (node, slot) in slots where detection.requests[node] !== slot.request { slots[node] = nil }
        guard !detection.requests.isEmpty else { return }
        let now = ContinuousClock.now
        let ready = work == nil && (nextScan.map { now >= $0 } ?? true)
        var candidate: (node: NodeID, slot: Slot, image: CGImage)?
        for (node, request) in detection.requests {
            let layer = runtime.resolved.find(request.layer)
            let movie = layer?.kind == .video
            let name = layer?.value(movie ? .video : .image).textValue ?? ""
            // A live camera gives each frame a different name. Its last completed
            // reading stays valid while the next frame is being scanned.
            let source = name.hasPrefix("capture:stream:") ? "capture:stream:" : name
            // Don't ask a player to copy a native video frame we'd only discard.
            if movie, source == name, !ready, slots[node]?.source == source { continue }
            guard layer?.kind == .image || movie, !name.isEmpty,
                  let image = (movie ? video?(request.layer, name) : nil) ?? picture(name) else {
                if slots.removeValue(forKey: node) != nil { request.apply([], pixels: .zero, screenScale: scale) }
                continue
            }
            let slot: Slot
            if let current = slots[node], current.source == source,
               movie || source != name || current.image === image {
                slot = current
            } else {
                slot = Slot(request, source: source, image: image)
                slots[node] = slot
                request.apply([], pixels: .zero, screenScale: scale)
            }
            guard ready, slot.scanned == nil || slot.image !== image else { continue }
            // Prefer an unserved patch, then the least recently served one.
            if let prior = candidate {
                guard let last = prior.slot.scanned, slot.scanned.map({ $0 < last }) ?? true else { continue }
            }
            candidate = (node, slot, image)
        }
        guard let (node, slot, image) = candidate else { return }
        slot.scanned = now
        slot.image = image
        nextScan = now.advanced(by: .milliseconds(100))
        work = Task { [weak self, weak runtime, reader] in
            let codes = await reader.read(image, highQuality: slot.request.highQuality)
            guard let self else { return }
            work = nil
            guard let runtime, slots[node] === slot, runtime.qrDetection.requests[node] === slot.request else { return }
            slot.request.apply(codes, pixels: Size2(width: Double(image.width), height: Double(image.height)), screenScale: scale)
            runtime.setNeedsFrame()
            runtime.onWake?()
        }
    }
}
