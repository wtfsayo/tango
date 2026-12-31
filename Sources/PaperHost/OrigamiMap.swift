import CoreGraphics
import Foundation
import MapKit
import PaperModel

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

final class OrigamiMapSnapshots {
    private var requests: [String: (snapshotter: MKMapSnapshotter, token: UUID)] = [:]

    func cancel() {
        for request in requests.values { request.snapshotter.cancel() }
        requests.removeAll()
    }

    func request(id: String, center: Point2, span: Point2, size: Size2, showPOI: Bool,
                 completion: @escaping @MainActor @Sendable (CGImage) -> Void) {
        requests.removeValue(forKey: id)?.snapshotter.cancel()
        guard center.x.isFinite, center.y.isFinite, span.x.isFinite, span.y.isFinite,
              size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: min(90, max(-90, center.x)), longitude: min(180, max(-180, center.y))),
            span: MKCoordinateSpan(latitudeDelta: min(180, max(0.00001, abs(span.x))),
                                   longitudeDelta: min(360, max(0.00001, abs(span.y))))
        )
        options.size = CGSize(width: min(2048, size.width), height: min(2048, size.height))
        options.pointOfInterestFilter = showPOI ? .includingAll : .excludingAll
        let request = MKMapSnapshotter(options: options)
        let token = UUID()
        requests[id] = (request, token)
        request.start(with: .main) { [weak self] snapshot, _ in
            #if canImport(AppKit)
            let image = snapshot?.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            #else
            let image = snapshot?.image.cgImage
            #endif
            MainActor.assumeIsolated {
                guard let self, self.requests[id]?.token == token else { return }
                self.requests[id] = nil
                if let image { completion(image) }
            }
        }
    }
}
