import CoreImage
import Foundation
import PaperEngine
import PaperModel

private actor ImageReader {
    private lazy var faces = OrigamiFaceReader()
    private var detectors: [Bool: CIDetector] = [:]

    func read(_ source: CGImage, kind: OrigamiImageDetection.Kind, settings: Int) -> (OrigamiImageDetection.Features, Size2)? {
        let image: CGImage
        let longest = max(source.width, source.height)
        if longest > 4096 {
            let factor = 4096 / Double(longest)
            let width = max(1, Int(Double(source.width) * factor))
            let height = max(1, Int(Double(source.height) * factor))
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let scaled = context.makeImage() else { return nil }
            image = scaled
        } else {
            image = source
        }
        let features: OrigamiImageDetection.Features = switch kind {
        case .qr: .qr(codes(image, highQuality: settings == 1))
        case .face: .face(faces.read(image, settings: settings))
        case .hand: .hand(OrigamiHandReader.read(image, settings: settings))
        case .saliency: .saliency(OrigamiSaliencyReader.read(image, settings: settings))
        }
        return (features, Size2(width: Double(image.width), height: Double(image.height)))
    }

    private func codes(_ image: CGImage, highQuality: Bool) -> [OrigamiQRDetection.Code] {
        if detectors[highQuality] == nil {
            detectors[highQuality] = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [
                CIDetectorAccuracy: highQuality ? CIDetectorAccuracyHigh : CIDetectorAccuracyLow
            ])
        }
        guard let detector = detectors[highQuality] else { return [] }
        func point(_ p: CGPoint) -> Point2 {
            Point2(x: p.x, y: Double(image.height) - p.y)
        }
        return detector.features(in: CIImage(cgImage: image)).compactMap { feature in
            guard let code = feature as? CIQRCodeFeature else { return nil }
            return OrigamiQRDetection.Code(message: code.messageString ?? "", topLeft: point(code.topLeft),
                topRight: point(code.topRight), bottomLeft: point(code.bottomLeft), bottomRight: point(code.bottomRight))
        }
    }
}

/// One in-flight image per host, with no waiting frames. A changing stream gets
/// the latest available frame at its turn, not a backlog of earlier frames.
final class OrigamiImageScanner {
    private final class Slot {
        let request: OrigamiImageDetection.Request
        let source: String
        weak var image: CGImage?
        var scanned: ContinuousClock.Instant?

        init(_ request: OrigamiImageDetection.Request, source: String, image: CGImage) {
            self.request = request
            self.source = source
            self.image = image
        }
    }

    private lazy var reader = ImageReader()
    private var slots: [NodeID: Slot] = [:]
    private var nextScan: ContinuousClock.Instant?
    private(set) var work: Task<Void, Never>?

    func stop(runtime: Runtime) {
        slots.removeAll()
        for request in runtime.imageDetection.requests.values { request.clear() }
        // Core Image can't cancel a synchronous detection. Keep its slot occupied
        // until it returns, even if the host starts again in the meantime.
    }

    func sync(runtime: Runtime, scale: Double, video: ((LayerID, String) -> CGImage?)? = nil,
              picture: (String) -> CGImage?) {
        let detection = runtime.imageDetection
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
                if slots.removeValue(forKey: node) != nil { request.clear() }
                continue
            }
            let slot: Slot
            if let current = slots[node], current.source == source,
               movie || source != name || current.image === image {
                slot = current
            } else {
                slot = Slot(request, source: source, image: image)
                slots[node] = slot
                request.clear()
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
            let result = await reader.read(image, kind: slot.request.kind, settings: slot.request.settings)
            guard let self else { return }
            work = nil
            guard let runtime, slots[node] === slot, runtime.imageDetection.requests[node] === slot.request else { return }
            if let (features, scanned) = result {
                let pixels = Size2(width: Double(image.width), height: Double(image.height))
                slot.request.apply(features, pixels: pixels, scanned: scanned, screenScale: scale)
            } else {
                slot.request.clear()
            }
            runtime.setNeedsFrame()
            runtime.onWake?()
        }
    }
}
