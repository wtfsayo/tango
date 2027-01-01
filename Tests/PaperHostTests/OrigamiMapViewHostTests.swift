import CoreGraphics
import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperHost

/// The pictures an imported Map View asks for (`OrigamiMapViewPictures`): a host that sends
/// no requests, as a snapshot's does, never reaches MapKit's servers; it keeps a blank
/// picture at once, so the map stops loading.
@MainActor
@Suite struct OrigamiMapViewHostTests {
    @Test func aHostThatSendsNoRequestsEndsTheLoadWithABlankPicture() throws {
        var layer = Layer(name: "Map", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 0)), .size: .size(Size2(width: 300, height: 200)),
        ])
        let view = PatchNode.view(of: layer.id)
        let attached = OrigamiMapView.attach(to: &layer, view: view)
        var graph = Graph(nodes: [view, attached.patch] + attached.nodes, connections: attached.cables)
        graph.origamiFeedback = true
        let screen = Layer(name: "Screen", kind: .screen, children: [layer])
        let host = PrototypeHost(package: DocumentPackage(document: Document(screen: screen, graph: graph)), sendsRequests: false)
        func out(_ port: String) -> Value? { host.runtime.outputValue(PortRef(node: attached.patch.id, port: port)) }
        var name = ""
        for _ in 0..<6 {
            host.tick(frames: 1, of: 1 / 60)
            if let next = out("next")?.textValue, !next.isEmpty { name = next }
        }
        #expect(name.hasPrefix("ai:mapview:"))
        let blank = try #require(host.pictures.kept(named: name))
        #expect(blank.width == 1 && blank.height == 1)
        #expect(out("loading") == .bool(false))
        #expect(out("image") == .text("") && out("next") == .text(""))
        #expect(out("visibleSpan")?.pointValue.x ?? 0 > 0)
    }

    @MainActor final class Kept { var images: [CGImage] = [] }

    @Test func offlineRequestsKeepABlankPictureAtOnce() {
        let pictures = OrigamiMapViewPictures()
        let kept = Kept()
        let request = OrigamiMapViewRequest(map: "m", name: "ai:mapview:m:1",
                                            rect: OrigamiMapRect(x: 0, y: 0, width: 300, height: 200),
                                            size: Size2(width: 300, height: 200), style: 0,
                                            showsPointsOfInterest: true, appearance: 0)
        pictures.request(request, fetches: false) { kept.images.append($0) }
        #expect(kept.images.count == 1 && kept.images.first?.width == 1)
    }
}
