import CoreGraphics
import Foundation
import MapKit
import PaperEngine
import PaperModel

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// The pictures imported Map Views show (`OrigamiMapViewRequest`), drawn by
/// `MKMapSnapshotter` as Origami's DRMapView draws its previews: the same map rect, size,
/// style, points of interest and appearance. One request per map is in flight; a newer one
/// cancels it. A host that sends no requests (a snapshot, a test) and a request MapKit
/// fails keep a picture of `OrigamiMapViewRequest.unavailableSize` instead, so the map
/// stops loading and keeps showing what it drew before.
final class OrigamiMapViewPictures {
    private var requests: [String: (snapshotter: MKMapSnapshotter, token: UUID)] = [:]

    /// One transparent pixel.
    static let unavailable: CGImage? = {
        let side = Int(OrigamiMapViewRequest.unavailableSize.width)
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        return context.makeImage()
    }()

    func cancel() {
        for request in requests.values { request.snapshotter.cancel() }
        requests.removeAll()
    }

    func request(_ request: OrigamiMapViewRequest, fetches: Bool,
                 keep: @escaping @MainActor @Sendable (CGImage) -> Void) {
        requests.removeValue(forKey: request.map)?.snapshotter.cancel()
        let rect = request.rect, size = request.size
        guard fetches, [rect.x, rect.y, rect.width, rect.height, size.width, size.height].allSatisfy(\.isFinite),
              rect.width > 0, rect.height > 0, size.width > 0, size.height > 0 else {
            if let unavailable = Self.unavailable { keep(unavailable) }
            return
        }
        let options = MKMapSnapshotter.Options()
        options.mapRect = MKMapRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
        // MKMapSnapshotter draws at most 2048 points a side; a larger map keeps its shape.
        let fit = min(1, 2048 / max(size.width, size.height))
        options.size = CGSize(width: size.width * fit, height: size.height * fit)
        options.preferredConfiguration = Self.configuration(style: request.style, showsPointsOfInterest: request.showsPointsOfInterest)
        #if canImport(AppKit)
        options.appearance = NSAppearance(named: Self.isDark(request.appearance) ? .darkAqua : .aqua)
        #else
        let dark = Self.isDark(request.appearance)
        options.traitCollection = UITraitCollection.current.modifyingTraits { $0.userInterfaceStyle = dark ? .dark : .light }
        #endif
        let snapshotter = MKMapSnapshotter(options: options)
        let token = UUID()
        requests[request.map] = (snapshotter, token)
        snapshotter.start(with: .main) { [weak self] snapshot, _ in
            #if canImport(AppKit)
            let image = snapshot?.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            #else
            let image = snapshot?.image.cgImage
            #endif
            MainActor.assumeIsolated {
                guard let self, self.requests[request.map]?.token == token else { return }
                self.requests[request.map] = nil
                if let picture = image ?? Self.unavailable { keep(picture) }
            }
        }
    }

    /// DRMapView's `updateMapStyle`: Standard and Hybrid filter points of interest;
    /// Satellite is built without a filter.
    static func configuration(style: Int, showsPointsOfInterest: Bool) -> MKMapConfiguration {
        let filter: MKPointOfInterestFilter = showsPointsOfInterest ? .includingAll : .excludingAll
        switch style {
        case 1:
            let configuration = MKHybridMapConfiguration()
            configuration.pointOfInterestFilter = filter
            return configuration
        case 2:
            return MKImageryMapConfiguration()
        default:
            let configuration = MKStandardMapConfiguration()
            configuration.pointOfInterestFilter = filter
            return configuration
        }
    }

    /// DRMapView's `updateAppearance`: Light and Dark force the look; Default (and any
    /// other value) follows the app's appearance on a Mac and the system's on iPhone.
    static func isDark(_ appearance: Int) -> Bool {
        switch appearance {
        case 1: return false
        case 2: return true
        default:
            #if canImport(AppKit)
            let current = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
            return current.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            #else
            return UITraitCollection.current.userInterfaceStyle == .dark
            #endif
        }
    }
}
