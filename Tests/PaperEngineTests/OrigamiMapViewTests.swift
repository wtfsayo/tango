import Foundation
import Testing
@testable import PaperModel
@testable import PaperEngine

/// An imported Origami Map View (MapViewLayerPatch, builtin 7029) as `OrigamiMapView.attach`
/// builds it: the region follows MapKit's fit and read-back, moves with the view's Pan,
/// Pinch and double Tap, pulses Region Changed only for those, and asks for one picture
/// once the region holds still.
@Suite struct OrigamiMapViewTests {
    let frame = 1.0 / 60.0
    static let size = Size2(width: 300, height: 200)
    static let corner = Point2(x: 20, y: 40)
    /// The middle of the map on the screen.
    static let middle = Point2(x: 170, y: 140)

    struct Map {
        var document: Document
        let runtime: Runtime
        let patch: NodeID
        let layer: LayerID

        func out(_ port: String) -> Value { runtime.outputValue(PortRef(node: patch, port: port)) ?? .number(.nan) }

        func edit(_ port: String, _ value: Value) -> Map {
            var copy = self
            let index = copy.document.graph.nodes.firstIndex { $0.id == patch }!
            copy.document.graph.nodes[index].inputs[port] = value
            runtime.update(document: copy.document)
            return copy
        }

        func requests() -> [OrigamiMapViewRequest] {
            runtime.takeEffects().compactMap { effect in
                if case let .origamiMapView(request) = effect { return request }
                return nil
            }
        }
    }

    func make(_ inputs: [String: Value] = [:]) -> Map {
        var layer = Layer(name: "Map", kind: .view, properties: [.position: .point(Self.corner), .size: .size(Self.size)])
        let view = PatchNode.view(of: layer.id)
        let attached = OrigamiMapView.attach(to: &layer, view: view)
        var patch = attached.patch
        for (port, value) in inputs { patch.inputs[port] = value }
        var graph = Graph(nodes: [view, patch] + attached.nodes, connections: attached.cables)
        graph.origamiFeedback = true
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(Size2(width: 390, height: 844))],
                           children: [layer])
        let document = Document(screen: screen, graph: graph)
        let runtime = Runtime(document: document)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        return Map(document: document, runtime: runtime, patch: patch.id, layer: layer.id)
    }

    /// `ln(tan(π/4 + φ/2))`, the Mercator ordinate of a latitude in degrees.
    static func mercator(_ latitude: Double) -> Double { log(tan(.pi / 4 + latitude * .pi / 360)) }

    /// The longitude and latitude under a point of the view, from the region it reports.
    static func coordinate(at point: Point2, center: Point2, span: Point2) -> Point2 {
        let longitude = center.y - span.y / 2 + point.x / size.width * span.y
        let top = OrigamiMapProjection.y(latitude: center.x) - size.height / 2 * (span.y / 360 * OrigamiMapProjection.world) / size.width
        let y = top + point.y * (span.y / 360 * OrigamiMapProjection.world) / size.width
        return Point2(x: OrigamiMapProjection.latitude(y: y), y: longitude)
    }

    func drag(_ map: Map, from start: Point2, to end: Point2, frames: Int, pulses: inout Int) {
        for step in 1...frames {
            let t = Double(step) / Double(frames)
            map.runtime.send(.touchChanged(id: 0, start + (end - start) * t))
            map.runtime.tick(dt: frame)
            if map.out("regionChanged").pulseValue { pulses += 1 }
        }
    }

    @Test func startsAtMapCenterGrownToTheViewAndAsksForOnePicture() {
        let map = make()
        let center = map.out("visibleCenter").pointValue, span = map.out("visibleSpan").pointValue
        #expect(abs(center.x - 36.4585911) < 1e-9 && abs(center.y - -92.913428) < 1e-9)
        // A 3:2 view shows the whole Map Span's latitude and more longitude than asked for.
        let half = OrigamiMapView.defaultSpan.x / 2
        let expected = 1.5 * (Self.mercator(36.4585911 + half) - Self.mercator(36.4585911 - half)) * 180 / .pi
        #expect(abs(span.x - OrigamiMapView.defaultSpan.x) < 1e-6)
        #expect(abs(span.y - expected) < 1e-9 && span.y > OrigamiMapView.defaultSpan.y)
        #expect(map.out("regionChanged") == .pulse(false))
        #expect(map.out("visible") == .bool(true))
        #expect(map.out("loading") == .bool(true))
        #expect(map.out("locatingUser") == .bool(false) && map.out("userLocation") == .point(.zero))
        let requests = map.requests()
        #expect(requests.count == 1)
        guard let request = requests.first else { return }
        #expect(request.size == Self.size && request.style == 0 && request.showsPointsOfInterest && request.appearance == 0)
        #expect(request.name == map.out("next").textValue && request.name.hasPrefix("ai:mapview:"))
        #expect(abs(request.rect.width / request.rect.height - 1.5) < 1e-12)
        let drawn = OrigamiMapProjection.region(of: request.rect)
        #expect(abs(drawn.center.x - center.x) < 1e-12 && abs(drawn.center.y - center.y) < 1e-12)
        for _ in 0..<5 { map.runtime.tick(dt: frame) }
        #expect(map.requests().isEmpty)
    }

    @Test func aPictureThatArrivesIsShownAndMovesWithAPanUntilTheNextOne() throws {
        let map = make()
        let first = map.out("next").textValue
        map.runtime.pictureMetadata = { $0 == first ? PictureMetadata(size: Size2(width: 600, height: 400), scale: 2) : nil }
        map.runtime.setNeedsFrame()
        for _ in 0..<2 { map.runtime.tick(dt: frame) }
        #expect(map.out("loading") == .bool(false))
        #expect(map.out("image") == .text(first) && map.out("next") == .text(""))
        #expect(abs(map.out("imageX").numberValue) < 1e-6 && abs(map.out("imageY").numberValue) < 1e-6)
        #expect(abs(map.out("imageWidth").numberValue - 300) < 1e-6 && abs(map.out("imageHeight").numberValue - 200) < 1e-6)
        let shown = try #require(map.runtime.resolved.find(map.layer)?.children.first { $0.name == "Map" })
        #expect(shown.value(.image) == .text(first))
        #expect(abs(shown.size.width - 300) < 1e-6 && abs(shown.size.height - 200) < 1e-6)
        #expect(abs(shown.origin.x) < 1e-6 && abs(shown.origin.y) < 1e-6)
        _ = map.requests()

        var pulses = 0
        map.runtime.send(.touchBegan(id: 0, Self.middle))
        map.runtime.tick(dt: frame)
        let began = Point2(x: Self.middle.x + 30, y: Self.middle.y)
        drag(map, from: Self.middle, to: began, frames: 6, pulses: &pulses)
        let before = map.out("visibleCenter").pointValue, span = map.out("visibleSpan").pointValue
        let x = map.out("imageX").numberValue
        pulses = 0
        drag(map, from: began, to: Point2(x: began.x + 60, y: began.y), frames: 12, pulses: &pulses)
        let after = map.out("visibleCenter").pointValue
        // Sixty points right is sixty points of map: a fifth of the view's longitude.
        #expect(abs((after.y - before.y) - (-60.0 / 300 * span.y)) < 1e-9)
        #expect(abs(after.x - before.x) < 1e-12)
        #expect(pulses == 12)
        #expect(abs(map.out("imageX").numberValue - x - 60) < 1e-6)
        #expect(map.requests().isEmpty, "no picture is asked for while the finger moves")

        map.runtime.send(.touchEnded(id: 0, Point2(x: began.x + 60, y: began.y)))
        #expect(map.runtime.settle(within: 5))
        let requests = map.requests()
        #expect(requests.count == 1)
        let settled = map.out("visibleCenter").pointValue
        let drawn = try #require(requests.first.map { OrigamiMapProjection.region(of: $0.rect) })
        #expect(abs(drawn.center.y - settled.y) < 1e-12 && abs(drawn.center.x - settled.x) < 1e-12)
        #expect(map.out("loading") == .bool(true))
        // The last picture stays under the next one while it loads.
        #expect(map.out("image") == .text(first) && map.out("next") == .text(requests[0].name))
    }

    @Test func aPinchZoomsAboutThePointerAndADoubleTapCentersAndZoomsIn() {
        let map = make()
        let span = map.out("visibleSpan").pointValue, center = map.out("visibleCenter").pointValue
        let anchor = Point2(x: 50, y: 50)
        let under = Self.coordinate(at: anchor, center: center, span: span)
        map.runtime.send(.pinchBegan(Self.corner + anchor))
        map.runtime.tick(dt: frame)
        map.runtime.send(.pinchChanged(scale: 2, rotation: 0))
        map.runtime.tick(dt: frame)
        #expect(map.out("regionChanged") == .pulse(true))
        let zoomed = map.out("visibleSpan").pointValue, moved = map.out("visibleCenter").pointValue
        #expect(abs(zoomed.y - span.y / 2) < 1e-9)
        let still = Self.coordinate(at: anchor, center: moved, span: zoomed)
        #expect(abs(still.y - under.y) < 1e-9 && abs(still.x - under.x) < 1e-9)
        map.runtime.send(.pinchEnded)
        #expect(map.runtime.settle(within: 2))
        _ = map.requests()

        let tapped = Point2(x: 240, y: 30)
        let target = Self.coordinate(at: tapped, center: moved, span: zoomed)
        for _ in 0..<2 {
            map.runtime.send(.touchBegan(id: 0, Self.corner + tapped))
            map.runtime.tick(dt: frame)
            map.runtime.send(.touchEnded(id: 0, Self.corner + tapped))
            map.runtime.tick(dt: frame)
        }
        #expect(map.runtime.settle(within: 2))
        let final = map.out("visibleCenter").pointValue
        #expect(abs(map.out("visibleSpan").pointValue.y - zoomed.y / 2) < 1e-9)
        #expect(abs(final.y - target.y) < 1e-9 && abs(final.x - target.x) < 1e-9)
        #expect(map.requests().count == 1)
    }

    @Test func mapCenterAppliesOnlyWhenItChangesAndEnableStartsOver() {
        var map = make()
        var pulses = 0
        map.runtime.send(.touchBegan(id: 0, Self.middle))
        map.runtime.tick(dt: frame)
        drag(map, from: Self.middle, to: Point2(x: 100, y: 100), frames: 10, pulses: &pulses)
        map.runtime.send(.touchEnded(id: 0, Point2(x: 100, y: 100)))
        #expect(map.runtime.settle(within: 5))
        let panned = map.out("visibleCenter").pointValue
        #expect(pulses > 0 && abs(panned.y - -92.913428) > 1e-3)

        // The value it already holds: nothing snaps back.
        map = map.edit("center", .point(OrigamiMapView.defaultCenter))
        map.runtime.tick(dt: frame)
        #expect(map.out("visibleCenter").pointValue == panned)

        map = map.edit("center", .point(Point2(x: 40, y: -74)))
        map.runtime.tick(dt: frame)
        var center = map.out("visibleCenter").pointValue
        #expect(abs(center.x - 40) < 1e-9 && abs(center.y - -74) < 1e-9)
        #expect(map.out("regionChanged") == .pulse(false))

        map = map.edit("enable", .bool(false))
        map.runtime.tick(dt: frame)
        #expect(map.out("visible") == .bool(false) && map.out("loading") == .bool(false))
        #expect(map.out("visibleCenter") == .point(.zero) && map.out("visibleSpan") == .point(.zero))
        #expect(map.out("image") == .text("") && map.out("next") == .text(""))

        map = map.edit("enable", .bool(true))
        for _ in 0..<4 {
            map.runtime.tick(dt: frame)
            #expect(map.out("regionChanged") == .pulse(false))
        }
        center = map.out("visibleCenter").pointValue
        #expect(abs(center.x - 40) < 1e-9 && abs(center.y - -74) < 1e-9)
    }

    @Test func aRegionDrivenEveryFrameIsDrawnOnlyOnceItStopsAndAFailedPictureKeepsTheLastOne() {
        let map = make()
        let first = map.out("next").textValue
        map.runtime.pictureMetadata = { $0 == first ? PictureMetadata(size: Size2(width: 300, height: 200), scale: 1) : nil }
        map.runtime.setNeedsFrame()
        for _ in 0..<2 { map.runtime.tick(dt: frame) }
        _ = map.requests()
        var edited = map
        for step in 1...6 {
            edited = edited.edit("center", .point(Point2(x: 36 + Double(step) * 0.01, y: -92)))
            edited.runtime.tick(dt: frame)
            #expect(edited.requests().isEmpty)
        }
        edited.runtime.tick(dt: frame)
        let requests = edited.requests()
        #expect(requests.count == 1)
        let failed = edited.out("next").textValue
        edited.runtime.pictureMetadata = { name in
            if name == first { return PictureMetadata(size: Size2(width: 300, height: 200), scale: 1) }
            return name == failed ? PictureMetadata(size: OrigamiMapViewRequest.unavailableSize, scale: 1) : nil
        }
        edited.runtime.setNeedsFrame()
        for _ in 0..<2 { edited.runtime.tick(dt: frame) }
        #expect(edited.out("loading") == .bool(false))
        #expect(edited.out("image") == .text(first) && edited.out("next") == .text(""))
        for _ in 0..<12 { edited.runtime.tick(dt: frame) }
        #expect(edited.requests().isEmpty)
        // Satellite asks again for the same region.
        edited = edited.edit("style", .number(2))
        edited.runtime.tick(dt: frame)
        let satellite = edited.requests()
        #expect(satellite.count == 1 && satellite.first?.style == 2 && satellite.first?.rect == requests.first?.rect)
    }

    @Test func projectionClampsAsDRMapViewDoes() {
        #expect(OrigamiMapProjection.validCenter(Point2(x: 120, y: 200)) == Point2(x: 90, y: 180))
        #expect(OrigamiMapProjection.validCenter(Point2(x: .nan, y: 3)) == .zero)
        #expect(OrigamiMapProjection.validSpan(Point2(x: .infinity, y: 1)) == Point2(x: 180, y: 360))
        #expect(OrigamiMapProjection.validSpan(Point2(x: -1, y: 400)) == Point2(x: 0, y: 360))
        // A span of nothing zooms in only to one map point per point; the whole world fits.
        let close = OrigamiMapProjection.fitted(center: .zero, span: .zero, size: Self.size)
        #expect(close.width == 300 && close.height == 200)
        let world = OrigamiMapProjection.fitted(center: .zero, span: Point2(x: 180, y: 360), size: Self.size)
        #expect(abs(world.width - OrigamiMapProjection.world) < 1e-3 && world.y >= 0)
        let region = OrigamiMapProjection.region(of: world)
        #expect(abs(region.span.y - 360) < 1e-9 && abs(region.center.y) < 1e-9)
    }
}
