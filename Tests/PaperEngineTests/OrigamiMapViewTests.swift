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

    /// A turn of `rotation` degrees, and the map points a point of the view covers, from the
    /// span of the north-up area around the turned view.
    static func turn(_ rotation: Double, span: Point2) -> (cos: Double, sin: Double, perPoint: Double) {
        let angle = rotation * .pi / 180, c = cos(angle), s = sin(angle)
        return (c, s, span.y / 360 * OrigamiMapProjection.world / (size.width * abs(c) + size.height * abs(s)))
    }

    /// The latitude and longitude under a point of a view turned `rotation` degrees
    /// clockwise, from the region it reports.
    static func coordinate(at point: Point2, center: Point2, span: Point2, rotation: Double) -> Point2 {
        let (c, s, perPoint) = turn(rotation, span: span)
        let dx = point.x - size.width / 2, dy = point.y - size.height / 2
        let x = OrigamiMapProjection.x(longitude: center.y) + (c * dx + s * dy) * perPoint
        let y = OrigamiMapProjection.y(latitude: center.x) + (c * dy - s * dx) * perPoint
        return Point2(x: OrigamiMapProjection.latitude(y: y), y: OrigamiMapProjection.longitude(x: x))
    }

    /// Where a latitude and longitude is in a view turned `rotation` degrees clockwise.
    static func point(of coordinate: Point2, center: Point2, span: Point2, rotation: Double) -> Point2 {
        let (c, s, perPoint) = turn(rotation, span: span)
        let world = OrigamiMapProjection.world
        var dx = OrigamiMapProjection.x(longitude: coordinate.y) - OrigamiMapProjection.x(longitude: center.y)
        dx -= (dx / world).rounded() * world
        let ux = dx / perPoint
        let uy = (OrigamiMapProjection.y(latitude: coordinate.x) - OrigamiMapProjection.y(latitude: center.x)) / perPoint
        return Point2(x: size.width / 2 + c * ux - s * uy, y: size.height / 2 + s * ux + c * uy)
    }

    /// One place on the Earth: longitudes a whole turn apart are the same.
    static func same(_ a: Point2, _ b: Point2, _ tolerance: Double = 1e-9) -> Bool {
        var dy = a.y - b.y
        dy -= (dy / 360).rounded() * 360
        return abs(a.x - b.x) < tolerance && abs(dy) < tolerance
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

    @Test func wheelMovesByTheFullDistanceButPulsesOnlyForVisibleMotion() {
        let map = make()
        let center = map.out("visibleCenter").pointValue
        let span = map.out("visibleSpan").pointValue
        map.runtime.send(.hover(Self.middle))
        map.runtime.send(.scrollWheel(dx: 15, dy: 8))
        map.runtime.send(.scrollWheel(dx: 15, dy: 8))
        map.runtime.tick(dt: frame)
        let moved = map.out("visibleCenter").pointValue
        let expected = Self.coordinate(at: Point2(x: 120, y: 84), center: center, span: span)
        #expect(abs(moved.x - expected.x) < 1e-9 && abs(moved.y - expected.y) < 1e-9)
        #expect(map.out("regionChanged") == .pulse(true))
        map.runtime.send(.scrollWheel(dx: 12, dy: 0, at: .zero))
        map.runtime.tick(dt: frame)
        #expect(map.out("visibleCenter") == .point(moved))
        #expect(map.out("regionChanged") == .pulse(false))

        let polar = map.edit("center", .point(.init(x: 90, y: 0)))
        polar.runtime.tick(dt: frame)
        let limit = polar.out("visibleCenter")
        polar.runtime.send(.scrollWheel(dx: 0, dy: 40, at: Self.middle))
        polar.runtime.tick(dt: frame)
        #expect(polar.out("visibleCenter") == limit)
        #expect(polar.out("regionChanged") == .pulse(false))
    }

    @Test func onlyTheFrontMapMovesWhileMouseStillReadsTheLastEvent() {
        let back = make()
        var front = Layer(kind: .view, properties: [.position: .point(Self.corner), .size: .size(Self.size)])
        let view = PatchNode.view(of: front.id)
        let attached = OrigamiMapView.attach(to: &front, view: view)
        let mouse = PatchNode(kind: "origamiMouse")
        var document = back.document
        document.screen.children.append(front)
        for node in [mouse, view, attached.patch] + attached.nodes { document.graph.add(node) }
        for cable in attached.cables { document.graph.connect(from: cable.from, to: cable.to) }
        let runtime = back.runtime
        runtime.update(document: document)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        let prior = back.out("visibleCenter")
        runtime.send(.scrollWheel(dx: 12, dy: -6, at: Self.middle))
        runtime.send(.scrollWheel(dx: -3, dy: 1, at: Self.middle))
        runtime.tick(dt: frame)
        #expect(back.out("visibleCenter") == prior)
        #expect(back.out("regionChanged") == .pulse(false))
        #expect(runtime.outputValue(.init(node: attached.patch.id, port: "regionChanged")) == .pulse(true))
        #expect(runtime.outputValue(.init(node: mouse.id, port: "scrollVelocity")) == .point(.init(x: -3, y: 1)))
    }

    @Test func wheelFollowsTheFrontInteractiveBranchAfterLiveEdits() {
        let map = make()
        var document = map.document
        let center = map.out("visibleCenter")
        var list = Layer.new(.scrollView)
        list.set(.size, .size(Self.size))
        list.children = [Layer(kind: .view, properties: [.size: .size(Size2(width: 300, height: 600))])]
        document.screen.children.append(list)
        document.normalize()
        func scroll() {
            map.runtime.update(document: document)
            for _ in 0..<4 { map.runtime.tick(dt: frame) }
            map.runtime.send(.scrollWheel(dx: 12, dy: -6, at: Self.middle))
            map.runtime.tick(dt: frame)
        }
        scroll()
        #expect(map.out("visibleCenter") == center)
        #expect(map.out("regionChanged") == .pulse(false))

        document.screen.children[1].set(.enabled, .bool(false))
        scroll()
        #expect(map.out("visibleCenter") != center)
        #expect(map.out("regionChanged") == .pulse(true))
    }

    @Test(arguments: [false, true])
    func aPinchZoomsAboutThePointerAndADoubleTapCentersAndZoomsIn(repeated: Bool) throws {
        var map = make()
        var corner = Self.corner
        if repeated {
            var document = map.document
            let view = try #require(document.graph.viewNode(layer: map.layer))
            corner.y = 350
            let positions = document.graph.add(PatchNode(kind: "loopBuilder",
                inputs: ["value0": .number(Self.corner.y), "value1": .number(corner.y)], valueType: .number, inputCount: 2))
            document.graph.connect(from: .init(node: positions, port: "loop"), to: .init(node: view.id, port: "y"))
            let reopened = try Document.decode(from: document.encoded())
            map = Map(document: reopened, runtime: Runtime(document: reopened), patch: map.patch, layer: map.layer)
            for _ in 0..<4 { map.runtime.tick(dt: frame) }
        }
        func values(_ port: String) -> [Value] { map.runtime.outputValues(.init(node: map.patch, port: port)) }
        let spans = values("visibleSpan"), centers = values("visibleCenter")
        let row = repeated ? 1 : 0
        try #require(spans.count == row + 1 && centers.count == row + 1)
        let span = spans[row].pointValue, center = centers[row].pointValue
        let anchor = Point2(x: 50, y: 50)
        let under = Self.coordinate(at: anchor, center: center, span: span)
        map.runtime.send(.pinchBegan(corner + anchor))
        map.runtime.tick(dt: frame)
        map.runtime.send(.pinchChanged(scale: 2, rotation: 0))
        map.runtime.tick(dt: frame)
        #expect(values("regionChanged") == (repeated ? [.pulse(false), .pulse(true)] : [.pulse(true)]))
        let zoomed = values("visibleSpan")[row].pointValue, moved = values("visibleCenter")[row].pointValue
        if repeated {
            #expect(map.out("visibleCenter") == centers[0])
            #expect(map.out("visibleSpan") == spans[0])
        }
        #expect(abs(zoomed.y - span.y / 2) < 1e-9)
        let still = Self.coordinate(at: anchor, center: moved, span: zoomed)
        #expect(abs(still.y - under.y) < 1e-9 && abs(still.x - under.x) < 1e-9)
        map.runtime.send(.pinchEnded)
        #expect(map.runtime.settle(within: 2))
        _ = map.requests()

        let tapped = Point2(x: 240, y: 30)
        let target = Self.coordinate(at: tapped, center: moved, span: zoomed)
        for _ in 0..<2 {
            map.runtime.send(.touchBegan(id: 0, corner + tapped))
            map.runtime.tick(dt: frame)
            map.runtime.send(.touchEnded(id: 0, corner + tapped))
            map.runtime.tick(dt: frame)
        }
        #expect(map.runtime.settle(within: 2))
        let final = values("visibleCenter")[row].pointValue
        #expect(abs(values("visibleSpan")[row].pointValue.y - zoomed.y / 2) < 1e-9)
        if repeated {
            #expect(map.out("visibleCenter") == centers[0])
            #expect(map.out("visibleSpan") == spans[0])
        }
        #expect(abs(final.y - target.y) < 1e-9 && abs(final.x - target.x) < 1e-9)
        #expect(map.requests().count == 1)
    }

    @Test(arguments: [false, true])
    func aTurningPinchRotatesTheMapAboutTheFingersAndEverythingOnItFollows(repeated: Bool) throws {
        var map = make(["showScale": .bool(true), "userLocationMode": .number(1), "useDeviceLocation": .bool(true)])
        var corner = Self.corner
        if repeated {
            var document = map.document
            let view = try #require(document.graph.viewNode(layer: map.layer))
            corner.y = 350
            let positions = document.graph.add(PatchNode(kind: "loopBuilder",
                inputs: ["value0": .number(Self.corner.y), "value1": .number(corner.y)], valueType: .number, inputCount: 2))
            document.graph.connect(from: .init(node: positions, port: "loop"), to: .init(node: view.id, port: "y"))
            let reopened = try Document.decode(from: document.encoded())
            map = Map(document: reopened, runtime: Runtime(document: reopened), patch: map.patch, layer: map.layer)
            for _ in 0..<4 { map.runtime.tick(dt: frame) }
        }
        let row = repeated ? 1 : 0
        func values(_ port: String) -> [Value] { map.runtime.outputValues(.init(node: map.patch, port: port)) }
        func value(_ port: String) -> Value { values(port)[row] }
        func region() -> (center: Point2, span: Point2, rotation: Double) {
            (value("visibleCenter").pointValue, value("visibleSpan").pointValue, value("rotation").numberValue)
        }
        try #require(values("visibleCenter").count == row + 1)
        let other = (center: values("visibleCenter")[0], span: values("visibleSpan")[0])
        let start = region()
        #expect(start.rotation == 0)
        let fix = Self.coordinate(at: Point2(x: 210, y: 70), center: start.center, span: start.span, rotation: 0)
        Self.locate(map.runtime, fix)
        for _ in 0..<2 { map.runtime.tick(dt: frame) }
        _ = map.requests()

        /// The location dot and the scale agree with the region and the turn the map reports.
        func expectAgreement(sourceLocation: SourceLocation = #_sourceLocation) throws {
            let (center, span, rotation) = region()
            let half = OrigamiMapView.userDotSize / 2
            let dot = Point2(x: value("userX").numberValue + half, y: value("userY").numberValue + half)
            #expect(value("showsUserLocation") == .bool(true), sourceLocation: sourceLocation)
            #expect(Self.near(dot, Self.point(of: fix, center: center, span: span, rotation: rotation), 1e-6),
                    sourceLocation: sourceLocation)
            let copy = Self.copies(of: map.layer, in: map.runtime.resolved)[row]
            let ring = try #require(copy.children.first { $0.name == "User Location" }, sourceLocation: sourceLocation)
            #expect(ring.rotation == 0 && Self.near(ring.origin + Point2(x: half, y: half), dot, 1e-6),
                    "the dot stays upright on the fix", sourceLocation: sourceLocation)
            // The scale measures what a point of the view covers, which a turn doesn't change.
            let perPoint = Self.turn(rotation, span: span).perPoint * 2 * .pi * 6_378_137 * cos(center.x * .pi / 180)
                / OrigamiMapProjection.world
            let meters = value("scaleDistance").numberValue
            #expect(value("showsScale") == .bool(true) && abs(value("scaleWidth").numberValue * perPoint - meters) < 1e-9 * meters,
                    sourceLocation: sourceLocation)
        }
        try expectAgreement()
        let before = Self.turn(0, span: start.span).perPoint
        let anchor = Point2(x: 60, y: 50)
        let under = Self.coordinate(at: anchor, center: start.center, span: start.span, rotation: 0)
        map.runtime.send(.pinchBegan(corner + anchor))
        map.runtime.tick(dt: frame)
        // A trackpad's turn, which the host has already recognized, counts from its first
        // degree, past whole turns and back, about the fingers.
        for (scale, turned, expected) in [(1.0, 4.0, 4.0), (1.5, 35, 35), (1.5, 400, 40), (1.5, -100, 260)] {
            map.runtime.send(.pinchChanged(scale: scale, rotation: turned))
            map.runtime.tick(dt: frame)
            #expect(values("regionChanged") == (repeated ? [.pulse(false), .pulse(true)] : [.pulse(true)]))
            let (center, span, rotation) = region()
            #expect(abs(rotation - expected) < 1e-9)
            #expect(Self.same(Self.coordinate(at: anchor, center: center, span: span, rotation: rotation), under))
            #expect(abs(Self.turn(rotation, span: span).perPoint - before / scale) < 1e-9 * before)
            try expectAgreement()
            if repeated {
                #expect(values("rotation")[0] == .number(0))
                #expect(values("visibleCenter")[0] == other.center && values("visibleSpan")[0] == other.span)
            }
        }
        map.runtime.send(.pinchEnded)
        #expect(map.runtime.settle(within: 2))

        // One picture, north up, of the area around the turned view, at that area's size.
        let requests = map.requests()
        try #require(requests.count == 1)
        let request = requests[0]
        let (center, span, rotation) = region()
        let (c, s, _) = Self.turn(rotation, span: span)
        let around = Size2(width: 300 * abs(c) + 200 * abs(s), height: 300 * abs(s) + 200 * abs(c))
        #expect(abs(request.size.width - around.width) < 1e-6 && abs(request.size.height - around.height) < 1e-6)
        let drawn = OrigamiMapProjection.region(of: request.rect)
        #expect(Self.same(drawn.center, center, 1e-12) && abs(drawn.span.y - span.y) < 1e-12 && abs(drawn.span.x - span.x) < 1e-12)
        map.runtime.pictureMetadata = {
            $0 == request.name ? PictureMetadata(size: Size2(width: around.width * 2, height: around.height * 2), scale: 2) : nil
        }
        map.runtime.setNeedsFrame()
        for _ in 0..<2 { map.runtime.tick(dt: frame) }
        #expect(value("image") == .text(request.name) && value("loading") == .bool(false))
        // It is turned with the map about the middle of the view.
        let shown = try #require(Self.copies(of: map.layer, in: map.runtime.resolved)[row].children.first { $0.name == "Map" })
        #expect(abs(shown.rotation - 260) < 1e-9)
        #expect(abs(shown.size.width - around.width) < 1e-6 && abs(shown.size.height - around.height) < 1e-6)
        #expect(Self.near(shown.origin + Point2(x: shown.size.width / 2, y: shown.size.height / 2), Point2(x: 150, y: 100), 1e-6))

        // A double tap centers on the place tapped and zooms in 2×, keeping the turn.
        let tapped = Point2(x: 240, y: 30)
        let target = Self.coordinate(at: tapped, center: center, span: span, rotation: rotation)
        for _ in 0..<2 {
            map.runtime.send(.touchBegan(id: 0, corner + tapped))
            map.runtime.tick(dt: frame)
            map.runtime.send(.touchEnded(id: 0, corner + tapped))
            map.runtime.tick(dt: frame)
        }
        #expect(map.runtime.settle(within: 2))
        let final = region()
        #expect(Self.same(final.center, target) && abs(final.rotation - 260) < 1e-9)
        #expect(abs(final.span.y - span.y / 2) < 1e-9)
        try expectAgreement()
        #expect(map.requests().count == 1)
    }

    @Test func twoFingersPanZoomAndTurnTheMapAboutThePlaceBetweenThem() throws {
        let map = make()
        _ = map.requests()
        let nodes = map.document.graph.nodes
        let pan = try #require(nodes.first { $0.kind == PatchKind.pan && $0.layerID == map.layer }).id
        let pinch = try #require(nodes.first { $0.kind == PatchKind.pinch && $0.layerID == map.layer }).id
        func gesture(_ node: NodeID, _ port: String) -> Value { map.runtime.outputValue(PortRef(node: node, port: port)) ?? .number(.nan) }
        // The fingers move together, spread apart and turn a sixth of a turn clockwise.
        func fingers(_ t: Double) -> (Point2, Point2, Point2) {
            let middle = Self.middle + Point2(x: 40 * t, y: -30 * t)
            let angle = t * .pi / 3, reach = 50 + 40 * t
            let arm = Point2(x: cos(angle) * reach, y: sin(angle) * reach)
            return (middle - arm, middle + arm, middle)
        }
        let (first, second, _) = fingers(0)
        map.runtime.send(.touchBegan(id: 0, first))
        map.runtime.send(.touchBegan(id: 1, second))
        map.runtime.tick(dt: frame)
        var held: Point2?, scale = 1.0, perPoint = 0.0
        var checked = 0, pulses = 0
        var last = first
        var lastSecond = second
        for step in 1...60 {
            let (a, b, middle) = fingers(Double(step) / 60)
            (last, lastSecond) = (a, b)
            map.runtime.send(.touchChanged(id: 0, a))
            map.runtime.send(.touchChanged(id: 1, b))
            map.runtime.tick(dt: frame)
            if map.out("regionChanged").pulseValue { pulses += 1 }
            // From when the map both pans and pinches, the place between the fingers stays under them.
            guard gesture(pan, "panning").boolValue, gesture(pinch, "pinching").boolValue else { continue }
            let center = map.out("visibleCenter").pointValue, span = map.out("visibleSpan").pointValue
            let rotation = map.out("rotation").numberValue
            let under = Self.coordinate(at: middle - Self.corner, center: center, span: span, rotation: rotation)
            if let held {
                #expect(Self.same(under, held), "step \(step)")
                checked += 1
            } else {
                held = under
                scale = gesture(pinch, "scale").numberValue
                perPoint = Self.turn(rotation, span: span).perPoint
            }
        }
        #expect(checked > 30 && pulses > 30)
        // The map's Pinch counts its turn from the 5° slop since both fingers came down, and
        // the map turns by all of it: the slop is waited for once.
        let turned = gesture(pinch, "rotation").numberValue
        #expect(abs(turned - (60 - GestureMetrics.rotationSlop)) < 1e-6)
        let rotation = map.out("rotation").numberValue
        #expect(abs(rotation - turned) < 1e-9)
        let zoomed = Self.turn(rotation, span: map.out("visibleSpan").pointValue).perPoint
        #expect(abs(zoomed - perPoint * scale / gesture(pinch, "scale").numberValue) < 1e-9 * perPoint)
        #expect(map.requests().isEmpty, "no picture while the fingers move")

        // One finger lifts: the pinch ends, the map doesn't jump, and it follows the finger left.
        let before = map.out("visibleCenter")
        map.runtime.send(.touchEnded(id: 1, lastSecond))
        map.runtime.tick(dt: frame)
        #expect(!gesture(pinch, "pinching").boolValue && gesture(pan, "panning").boolValue)
        #expect(map.out("visibleCenter") == before && map.out("rotation") == .number(rotation))
        let span = map.out("visibleSpan").pointValue
        let under = Self.coordinate(at: last - Self.corner, center: before.pointValue, span: span, rotation: rotation)
        var finger = last
        for step in 1...10 {
            finger = last + Point2(x: 3 * Double(step), y: 4 * Double(step))
            map.runtime.send(.touchChanged(id: 0, finger))
            map.runtime.tick(dt: frame)
            let moved = Self.coordinate(at: finger - Self.corner, center: map.out("visibleCenter").pointValue,
                                        span: map.out("visibleSpan").pointValue, rotation: map.out("rotation").numberValue)
            #expect(Self.same(moved, under), "one finger, step \(step)")
        }

        // Lifted, the map coasts without turning and asks for one picture where it stops.
        map.runtime.send(.touchEnded(id: 0, finger))
        #expect(map.runtime.settle(within: 5))
        #expect(map.out("rotation") == .number(rotation))
        #expect(map.requests().count == 1)
    }

    @Test func aTwistAloneTurnsTheMapFromItsFirstDegreeWithoutZoomingOrMoving() throws {
        let map = make()
        let pinch = try #require(map.document.graph.nodes.first { $0.kind == PatchKind.pinch && $0.layerID == map.layer }).id
        func gesture(_ port: String) -> Value { map.runtime.outputValue(PortRef(node: pinch, port: port)) ?? .number(.nan) }
        // Two fingers 120 points apart turn about the middle of the map, never spreading.
        func fingers(_ degrees: Double) -> (Point2, Point2) {
            let arm = Point2(x: cos(degrees * .pi / 180) * 60, y: sin(degrees * .pi / 180) * 60)
            return (Self.middle - arm, Self.middle + arm)
        }
        let start = fingers(0)
        map.runtime.send(.touchBegan(id: 0, start.0))
        map.runtime.send(.touchBegan(id: 1, start.1))
        map.runtime.tick(dt: frame)
        let center = map.out("visibleCenter").pointValue
        let perPoint = Self.turn(0, span: map.out("visibleSpan").pointValue).perPoint
        var first: Double?
        var last = start
        for step in 1...40 {
            let degrees = 1.5 * Double(step)
            last = fingers(degrees)
            map.runtime.send(.touchChanged(id: 0, last.0))
            map.runtime.send(.touchChanged(id: 1, last.1))
            map.runtime.tick(dt: frame)
            let rotation = map.out("rotation").numberValue
            guard degrees > GestureMetrics.rotationSlop else {
                #expect(!gesture("pinching").boolValue && rotation == 0, "within the slop, step \(step)")
                continue
            }
            #expect(gesture("pinching").boolValue, "a turn alone begins the map's Pinch, step \(step)")
            #expect(abs(gesture("rotation").numberValue - (degrees - GestureMetrics.rotationSlop)) < 1e-6)
            #expect(abs(rotation - (degrees - GestureMetrics.rotationSlop)) < 1e-6)
            if first == nil { first = rotation }
            let span = map.out("visibleSpan").pointValue
            #expect(Self.same(map.out("visibleCenter").pointValue, center), "turned about the fingers, step \(step)")
            #expect(abs(Self.turn(rotation, span: span).perPoint - perPoint) < 1e-9 * perPoint, "no zoom, step \(step)")
        }
        // The frame the Pinch began already turned the map by what it had past the slop.
        #expect(abs((first ?? 0) - 1) < 1e-6)

        // Lifting one finger leaves the map as it is.
        let turned = map.out("rotation"), held = map.out("visibleCenter")
        map.runtime.send(.touchEnded(id: 1, last.1))
        map.runtime.tick(dt: frame)
        #expect(!gesture("pinching").boolValue)
        #expect(map.out("rotation") == turned && map.out("visibleCenter") == held)
        map.runtime.send(.touchEnded(id: 0, last.0))
        #expect(map.runtime.settle(within: 2))
        #expect(map.out("rotation") == turned && map.out("visibleCenter") == held)
    }

    @Test func aMapSavedWithoutTheRotationCableStillZoomsAboutTheFingersAndNeverTurns() throws {
        let map = make()
        var document = map.document
        // As a map imported before it turned: no Pinch Rotation, and nothing reads Map Rotation.
        for cable in document.graph.connections
        where ["pinchRotation", "panTranslation"].contains(cable.to.port) || (cable.from.node == map.patch && cable.from.port == "rotation") {
            document.graph.disconnect(input: cable.to)
        }
        let reopened = try Document.decode(from: document.encoded())
        #expect(!reopened.graph.connections.contains { $0.to.port == "pinchRotation" })
        let runtime = Runtime(document: reopened)
        let old = Map(document: reopened, runtime: runtime, patch: map.patch, layer: map.layer)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        _ = old.requests()
        let center = old.out("visibleCenter").pointValue, span = old.out("visibleSpan").pointValue
        let anchor = Point2(x: 50, y: 50)
        let under = Self.coordinate(at: anchor, center: center, span: span)
        runtime.send(.pinchBegan(Self.corner + anchor))
        runtime.tick(dt: frame)
        runtime.send(.pinchChanged(scale: 2, rotation: 40))
        runtime.tick(dt: frame)
        #expect(old.out("rotation") == .number(0) && old.out("regionChanged") == .pulse(true))
        let zoomed = old.out("visibleSpan").pointValue
        #expect(abs(zoomed.y - span.y / 2) < 1e-9)
        let still = Self.coordinate(at: anchor, center: old.out("visibleCenter").pointValue, span: zoomed)
        #expect(Self.near(still, under))
        runtime.send(.pinchEnded)
        #expect(runtime.settle(within: 2))
        let requests = old.requests()
        try #require(requests.count == 1)
        #expect(requests[0].size == Self.size)
        runtime.pictureMetadata = { $0 == requests[0].name ? PictureMetadata(size: Size2(width: 600, height: 400), scale: 2) : nil }
        runtime.setNeedsFrame()
        for _ in 0..<2 { runtime.tick(dt: frame) }
        let shown = try #require(runtime.resolved.find(map.layer)?.children.first { $0.name == "Map" })
        #expect(shown.rotation == 0 && abs(shown.size.width - 300) < 1e-6 && abs(shown.origin.x) < 1e-6)

        // Its Pinch, cabled to no map's Pinch Rotation, is an ordinary one: a turn alone doesn't begin it.
        let pinch = try #require(reopened.graph.nodes.first { $0.kind == PatchKind.pinch && $0.layerID == map.layer }).id
        runtime.send(.touchBegan(id: 0, Self.middle - Point2(x: 60, y: 0)))
        runtime.send(.touchBegan(id: 1, Self.middle + Point2(x: 60, y: 0)))
        runtime.tick(dt: frame)
        for step in 1...20 {
            let angle = Double(step) * 1.5 * .pi / 180
            let arm = Point2(x: cos(angle) * 60, y: sin(angle) * 60)
            runtime.send(.touchChanged(id: 0, Self.middle - arm))
            runtime.send(.touchChanged(id: 1, Self.middle + arm))
            runtime.tick(dt: frame)
        }
        #expect(runtime.outputValue(PortRef(node: pinch, port: "pinching"))?.boolValue == false)
        #expect(old.out("rotation") == .number(0))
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

    /// The copies of a layer drawn anywhere in `root`, in order.
    static func copies(of id: LayerID, in root: ResolvedLayer) -> [ResolvedLayer] {
        (root.id == id ? [root] : []) + root.children.flatMap { copies(of: id, in: $0) }
    }

    /// The scale a map reports agrees with its own region: its bar stands for the meters a
    /// point covers across the middle of the map, as MKMetersPerMapPointAtLatitude measures.
    func expectScale(_ map: Map, row: Int = 0, sourceLocation: SourceLocation = #_sourceLocation) throws -> Double {
        func value(_ port: String) -> Value { map.runtime.outputValues(.init(node: map.patch, port: port))[row] }
        let center = value("visibleCenter").pointValue, span = value("visibleSpan").pointValue
        let perPoint = span.y / 360 * 2 * .pi * 6_378_137 * cos(center.x * .pi / 180) / Self.size.width
        #expect(value("showsScale") == .bool(true), sourceLocation: sourceLocation)
        let meters = value("scaleDistance").numberValue, width = value("scaleWidth").numberValue
        #expect(abs(width * perPoint - meters) < 1e-9 * meters, sourceLocation: sourceLocation)
        // The longest round distance that fits: the next one (2×, 2.5× or 2× longer) wouldn't.
        #expect(width <= OrigamiMapView.scaleMostWidth + 1e-9 && width > OrigamiMapView.scaleMostWidth / 2.5,
                sourceLocation: sourceLocation)
        #expect(abs(value("scaleSegment").numberValue - width / 2) < 1e-12, sourceLocation: sourceLocation)
        let parts = value("scaleText").textValue.split(separator: " ")
        try #require(parts.count == 2, sourceLocation: sourceLocation)
        let unit = try #require(["m": 1.0, "km": 1000, "ft": 0.3048, "mi": 1609.344][String(parts[1])], sourceLocation: sourceLocation)
        let amount = try #require(Double(String(parts[0])), sourceLocation: sourceLocation)
        #expect(abs(amount * unit - meters) < 1e-9 * meters, sourceLocation: sourceLocation)
        return perPoint
    }

    @Test func showScaleDrawsALegibleScaleThatFollowsEveryZoom() throws {
        let map = make(["showScale": .bool(true)])
        let perPoint = try expectScale(map)
        let plate = try #require(map.runtime.resolved.find(map.layer)?.children.first { $0.name == "Scale" })
        #expect(plate.origin == Point2(x: OrigamiMapView.scaleInset, y: OrigamiMapView.scaleInset))
        #expect(!plate.isEnabled, "the scale takes no touches")
        try #require(plate.children.map(\.name) == ["Scale Text", "Scale Bar"])
        let text = plate.children[0], bar = plate.children[1]
        #expect(text.value(.text) == map.out("scaleText") && text.value(.fontSize) == .number(11))
        #expect(text.size.width > 10 && text.size.height >= 11)
        let width = map.out("scaleWidth").numberValue
        #expect(abs(bar.size.width - width) < 1e-9 && bar.size.height == 4)
        #expect(abs((bar.children.first?.size.width ?? 0) - width / 2) < 1e-9)
        #expect(plate.size.width >= width + 2 * OrigamiMapView.scalePadding && plate.size.height > text.size.height + 4)

        // It changes with the pinch, not once the map settles.
        map.runtime.send(.pinchBegan(Self.middle))
        map.runtime.tick(dt: frame)
        map.runtime.send(.pinchChanged(scale: 2, rotation: 0))
        map.runtime.tick(dt: frame)
        #expect(map.out("regionChanged") == .pulse(true))
        let zoomed = try expectScale(map)
        #expect(abs(zoomed - perPoint / 2) < 1e-9 * perPoint)
        map.runtime.send(.pinchEnded)
        #expect(map.runtime.settle(within: 2))

        // Imperial names miles or feet; the region stays where it is.
        let center = map.out("visibleCenter")
        let imperial = map.edit("scaleUnits", .number(1))
        imperial.runtime.tick(dt: frame)
        _ = try expectScale(imperial)
        #expect(["ft", "mi"].contains(imperial.out("scaleText").textValue.split(separator: " ").last.map(String.init) ?? ""))
        #expect(imperial.out("visibleCenter") == center && imperial.out("regionChanged") == .pulse(false))

        // Off again, the scale leaves the map.
        let off = imperial.edit("showScale", .bool(false))
        off.runtime.tick(dt: frame)
        #expect(off.out("showsScale") == .bool(false) && off.out("scaleText") == .text(""))
        #expect(off.runtime.resolved.find(off.layer)?.children.contains { $0.name == "Scale" } == false)
    }

    @Test func aDefaultOrDisabledMapShowsNoScale() {
        let map = make()
        #expect(map.out("showsScale") == .bool(false) && map.out("scaleWidth") == .number(0))
        #expect(map.runtime.resolved.find(map.layer)?.children.contains { $0.name == "Scale" } == false)
        let disabled = map.edit("showScale", .bool(true)).edit("enable", .bool(false))
        disabled.runtime.tick(dt: frame)
        #expect(disabled.out("showsScale") == .bool(false) && disabled.out("scaleText") == .text(""))
        #expect(disabled.out("scaleDistance") == .number(0))
    }

    @Test func theScaleIsTheLongestRoundDistanceAtTheMiddleLatitude() throws {
        let size = Self.size, world = OrigamiMapProjection.world
        func rect(_ midY: Double, width: Double = 30_000) -> OrigamiMapRect {
            let height = width * size.height / size.width
            return OrigamiMapRect(x: 0, y: midY - height / 2, width: width, height: height)
        }
        // 100 map points per point: 14.93 m a point at the equator, half that at 60°.
        let equator = try #require(OrigamiMapView.scaleBar(of: rect(world / 2), size: size, imperial: false))
        #expect(equator.label == "1 km" && equator.meters == 1000)
        #expect(abs(equator.width - 66.983_242_478_998) < 1e-6)
        let north = try #require(OrigamiMapView.scaleBar(of: rect(OrigamiMapProjection.y(latitude: 60)), size: size, imperial: false))
        #expect(north.label == "500 m" && abs(north.width - equator.width) < 1e-6)
        let feet = try #require(OrigamiMapView.scaleBar(of: rect(world / 2), size: size, imperial: true))
        #expect(feet.label == "2000 ft" && abs(feet.width - 40.832_984_615) < 1e-6)
        // The closest zoom and the whole world.
        #expect(OrigamiMapView.scaleBar(of: rect(world / 2, width: 300), size: size, imperial: false)?.label == "10 m")
        #expect(OrigamiMapView.scaleBar(of: rect(world / 2, width: 300), size: size, imperial: true)?.label == "20 ft")
        #expect(OrigamiMapView.scaleBar(of: rect(world / 2, width: world), size: size, imperial: false)?.label == "10000 km")
        // A map too narrow for a legible bar has none.
        #expect(OrigamiMapView.scaleBar(of: rect(world / 2), size: Size2(width: 50, height: 200), imperial: false) == nil)
        #expect(OrigamiMapView.scaleBar(of: rect(world / 2), size: Size2(width: 52, height: 200), imperial: false) != nil)
    }

    @Test func eachRepeatedMapShowsItsOwnScaleFromAnEditableCableAfterReopening() throws {
        let map = make()
        var document = map.document
        let view = try #require(document.graph.viewNode(layer: map.layer))
        let positions = document.graph.add(PatchNode(kind: "loopBuilder",
            inputs: ["value0": .number(Self.corner.y), "value1": .number(350)], valueType: .number, inputCount: 2))
        document.graph.connect(from: .init(node: positions, port: "loop"), to: .init(node: view.id, port: "y"))
        let shows = document.graph.add(PatchNode(kind: "loopBuilder",
            inputs: ["value0": .bool(false), "value1": .bool(true)], valueType: .bool, inputCount: 2))
        document.graph.connect(from: .init(node: shows, port: "loop"), to: .init(node: map.patch, port: "showScale"))
        var reopened = try Document.decode(from: document.encoded())
        let runtime = Runtime(document: reopened)
        let copy = Map(document: reopened, runtime: runtime, patch: map.patch, layer: map.layer)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        func scales() -> [Bool] {
            Self.copies(of: map.layer, in: runtime.resolved).map { $0.children.contains { $0.name == "Scale" } }
        }
        #expect(runtime.outputValues(.init(node: map.patch, port: "showsScale")) == [.bool(false), .bool(true)])
        #expect(scales() == [false, true])
        _ = try expectScale(copy, row: 1)
        let text = Self.copies(of: map.layer, in: runtime.resolved)[1].children.first { $0.name == "Scale" }?.children.first
        #expect(text?.value(.text) == runtime.outputValues(.init(node: map.patch, port: "scaleText"))[1])

        // The cabled loop stays editable: both maps show their scale.
        let index = try #require(reopened.graph.nodes.firstIndex { $0.id == shows })
        reopened.graph.nodes[index].inputs["value0"] = .bool(true)
        runtime.update(document: reopened)
        for _ in 0..<2 { runtime.tick(dt: frame) }
        #expect(scales() == [true, true])
        _ = try expectScale(copy, row: 0)
        _ = try expectScale(copy, row: 1)
    }

    /// Where the middle of a map's compass is, from the map's top left corner.
    static let compassSpot = Point2(x: size.width - OrigamiMapView.compassInset - OrigamiMapView.compassSize / 2,
                                    y: OrigamiMapView.compassInset + OrigamiMapView.compassSize / 2)

    /// A trackpad pinch about the middle of the map at `corner` that turns it `degrees`.
    func turn(_ runtime: Runtime, at corner: Point2, by degrees: Double) {
        runtime.send(.pinchBegan(corner + Point2(x: Self.size.width / 2, y: Self.size.height / 2)))
        runtime.tick(dt: frame)
        runtime.send(.pinchChanged(scale: 1, rotation: degrees))
        runtime.tick(dt: frame)
        runtime.send(.pinchEnded)
        _ = runtime.settle(within: 2)
    }

    /// `taps` taps at `point`, then, with `rest`, time for them to be no double tap's first.
    func tap(_ runtime: Runtime, at point: Point2, taps: Int = 1, rest: Bool = false) {
        for _ in 0..<taps {
            runtime.send(.touchBegan(id: 0, point))
            runtime.tick(dt: frame)
            runtime.send(.touchEnded(id: 0, point))
            runtime.tick(dt: frame)
        }
        guard rest else { return }
        for _ in 0..<Int((GestureMetrics.doubleTapInterval / frame).rounded(.up)) + 2 { runtime.tick(dt: frame) }
    }

    @Test(arguments: [false, true])
    func theCompassShowsOnlyWhileTheMapIsTurnedAndATapTurnsItBackToNorth(repeated: Bool) throws {
        var map = make()
        var corner = Self.corner
        if repeated {
            var document = map.document
            let view = try #require(document.graph.viewNode(layer: map.layer))
            corner.y = 350
            let positions = document.graph.add(PatchNode(kind: "loopBuilder",
                inputs: ["value0": .number(Self.corner.y), "value1": .number(corner.y)], valueType: .number, inputCount: 2))
            document.graph.connect(from: .init(node: positions, port: "loop"), to: .init(node: view.id, port: "y"))
            let reopened = try Document.decode(from: document.encoded())
            map = Map(document: reopened, runtime: Runtime(document: reopened), patch: map.patch, layer: map.layer)
            for _ in 0..<4 { map.runtime.tick(dt: frame) }
        }
        let row = repeated ? 1 : 0
        let runtime = map.runtime
        func values(_ port: String) -> [Value] { runtime.outputValues(.init(node: map.patch, port: port)) }
        func value(_ port: String) -> Value { values(port)[row] }
        func rotation() -> Double { value("rotation").numberValue }
        func compass() -> ResolvedLayer? {
            Self.copies(of: map.layer, in: runtime.resolved)[row].children.first { $0.name == "Compass" }
        }
        let spot = corner + Self.compassSpot
        try #require(values("showsCompass").count == row + 1)
        #expect(values("showsCompass").allSatisfy { $0 == .bool(false) } && compass() == nil)

        // North up, the compass is hidden and its corner is the map's: a double tap there zooms.
        let span = value("visibleSpan").pointValue
        tap(runtime, at: spot, taps: 2)
        #expect(runtime.settle(within: 2))
        #expect(abs(value("visibleSpan").pointValue.y - span.y / 2) < 1e-9 && rotation() == 0)

        // Turned, it shows in the top right corner, its needle pointing north.
        turn(runtime, at: corner, by: 30)
        #expect(abs(rotation() - 30) < 1e-9 && value("showsCompass") == .bool(true))
        if repeated { #expect(values("showsCompass")[0] == .bool(false) && values("rotation")[0] == .number(0)) }
        let dial = try #require(compass())
        #expect(dial.origin == Point2(x: 252, y: OrigamiMapView.compassInset) && dial.size == Size2(width: 40, height: 40))
        #expect(dial.isEnabled)
        let needle = try #require(dial.children.first { $0.name == "Needle" })
        #expect(abs(needle.rotation - 30) < 1e-9 && needle.children.map(\.name) == ["North", "N"])
        let letter = try #require(needle.children.first { $0.name == "N" })
        #expect(abs(letter.origin.x + letter.size.width / 2 - dial.size.width / 2) < 1e-6)
        #expect(letter.origin.y > 0 && letter.origin.y + letter.size.height < dial.size.height)

        // A drag from the compass still pans the map and leaves it turned.
        let center = value("visibleCenter")
        runtime.send(.touchBegan(id: 0, spot))
        runtime.tick(dt: frame)
        for step in 1...10 {
            runtime.send(.touchChanged(id: 0, spot + Point2(x: -4 * Double(step), y: 3 * Double(step))))
            runtime.tick(dt: frame)
        }
        runtime.send(.touchEnded(id: 0, spot + Point2(x: -40, y: 30)))
        #expect(runtime.settle(within: 5))
        #expect(value("visibleCenter") != center && abs(rotation() - 30) < 1e-9 && compass() != nil)

        // Show Compass off hides it, and its corner takes no tap for it.
        map = map.edit("showCompass", .bool(false))
        runtime.tick(dt: frame)
        #expect(values("showsCompass").allSatisfy { $0 == .bool(false) } && compass() == nil)
        tap(runtime, at: spot, rest: true)
        #expect(runtime.settle(within: 2))
        #expect(abs(rotation() - 30) < 1e-9)
        map = map.edit("showCompass", .bool(true))
        runtime.tick(dt: frame)
        #expect(value("showsCompass") == .bool(true) && compass() != nil)

        /// Taps the compass and reads the turn every frame until the map settles.
        func unturn() -> (turns: [Double], pulses: Int) {
            tap(runtime, at: spot)
            var turns: [Double] = [], pulses = 0
            for _ in 0..<120 {
                runtime.tick(dt: frame)
                turns.append(rotation())
                if value("regionChanged").pulseValue { pulses += 1 }
                if repeated { #expect(values("rotation")[0] == .number(0)) }
            }
            return (turns, pulses)
        }

        // A tap on it turns the map back to north about its middle, over a few frames, keeping the zoom.
        let held = value("visibleCenter").pointValue
        let perPoint = Self.turn(30, span: value("visibleSpan").pointValue).perPoint
        _ = map.requests()
        let back = unturn()
        #expect(back.turns.last == 0 && back.pulses > 0)
        #expect(back.turns.contains { $0 > 0 && $0 < 30 }, "it turns back, not at once")
        #expect(zip(back.turns, back.turns.dropFirst()).allSatisfy { $1 <= $0 }, "counterclockwise, the short way")
        #expect(Self.same(value("visibleCenter").pointValue, held))
        #expect(abs(Self.turn(0, span: value("visibleSpan").pointValue).perPoint - perPoint) < 1e-9 * perPoint)
        #expect(value("showsCompass") == .bool(false) && compass() == nil)
        #expect(runtime.settle(within: 2))
        let requests = map.requests()
        #expect(requests.count == 1 && requests.first?.size == Self.size, "one north-up picture once it stops")

        // From 300° the short way is clockwise, through 360.
        turn(runtime, at: corner, by: -60)
        #expect(abs(rotation() - 300) < 1e-9 && abs((compass()?.children.first?.rotation ?? 0) - 300) < 1e-9)
        let forward = unturn()
        #expect(forward.turns.last == 0 && forward.turns.contains { $0 > 300 && $0 < 360 })
        #expect(forward.turns.allSatisfy { $0 == 0 || $0 >= 300 })

        // A pinch takes over from the compass and leaves the map where it was turned to.
        turn(runtime, at: corner, by: 90)
        tap(runtime, at: spot)
        for _ in 0..<120 where rotation() == 90 { runtime.tick(dt: frame) }
        runtime.send(.pinchBegan(corner + Point2(x: 150, y: 100)))
        runtime.tick(dt: frame)
        runtime.send(.pinchChanged(scale: 1, rotation: 10))
        runtime.tick(dt: frame)
        let stopped = rotation()
        runtime.send(.pinchEnded)
        #expect(runtime.settle(within: 2))
        #expect(stopped > 10 && stopped < 100 && rotation() == stopped && compass() != nil)
    }

    @Test func eachRepeatedMapShowsItsOwnCompassFromAnEditableCableAfterReopening() throws {
        let map = make()
        var document = map.document
        let view = try #require(document.graph.viewNode(layer: map.layer))
        let positions = document.graph.add(PatchNode(kind: "loopBuilder",
            inputs: ["value0": .number(Self.corner.y), "value1": .number(350)], valueType: .number, inputCount: 2))
        document.graph.connect(from: .init(node: positions, port: "loop"), to: .init(node: view.id, port: "y"))
        let shows = document.graph.add(PatchNode(kind: "loopBuilder",
            inputs: ["value0": .bool(false), "value1": .bool(true)], valueType: .bool, inputCount: 2))
        document.graph.connect(from: .init(node: shows, port: "loop"), to: .init(node: map.patch, port: "showCompass"))
        var reopened = try Document.decode(from: document.encoded())
        let runtime = Runtime(document: reopened)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        func values(_ port: String) -> [Value] { runtime.outputValues(.init(node: map.patch, port: port)) }
        func compasses() -> [Bool] {
            Self.copies(of: map.layer, in: runtime.resolved).map { $0.children.contains { $0.name == "Compass" } }
        }
        let corners = [Self.corner, Point2(x: Self.corner.x, y: 350)]
        for corner in corners { turn(runtime, at: corner, by: 30) }
        try #require(values("rotation").count == 2)
        #expect(values("rotation").allSatisfy { abs($0.numberValue - 30) < 1e-9 })
        #expect(values("showsCompass") == [.bool(false), .bool(true)] && compasses() == [false, true])

        // Only the map that shows its compass turns back when its corner is tapped.
        tap(runtime, at: corners[0] + Self.compassSpot, rest: true)
        #expect(runtime.settle(within: 2))
        #expect(abs(values("rotation")[0].numberValue - 30) < 1e-9)
        tap(runtime, at: corners[1] + Self.compassSpot)
        #expect(runtime.settle(within: 2))
        #expect(abs(values("rotation")[0].numberValue - 30) < 1e-9 && values("rotation")[1] == .number(0))
        #expect(compasses() == [false, false])

        // The cabled loop stays editable: the first map's compass shows too.
        let index = try #require(reopened.graph.nodes.firstIndex { $0.id == shows })
        reopened.graph.nodes[index].inputs["value0"] = .bool(true)
        runtime.update(document: reopened)
        for _ in 0..<2 { runtime.tick(dt: frame) }
        #expect(values("showsCompass") == [.bool(true), .bool(false)] && compasses() == [true, false])
        tap(runtime, at: corners[0] + Self.compassSpot)
        #expect(runtime.settle(within: 2))
        #expect(values("rotation") == [.number(0), .number(0)] && compasses() == [false, false])
    }

    /// Sets the device's fix as Tango's location service publishes it.
    static func locate(_ runtime: Runtime, _ fix: Point2?) {
        if let fix {
            runtime.setDevice("location.latitude", .number(fix.x))
            runtime.setDevice("location.longitude", .number(fix.y))
        }
        runtime.setDevice("location.available", .bool(fix != nil))
    }

    static func near(_ a: Point2, _ b: Point2, _ tolerance: Double = 1e-9) -> Bool {
        abs(a.x - b.x) < tolerance && abs(a.y - b.y) < tolerance
    }

    @Test func fractionalMapOptionsDoNotRoundUpOrStartLocationTracking() throws {
        let map = make(["style": .number(1.9), "appearance": .number(0.9),
                        "userLocationMode": .number(0.9), "useDeviceLocation": .bool(true)])
        #expect(map.out("locatingUser") == .bool(false))
        let request = try #require(map.requests().first)
        #expect(request.style == 1 && request.appearance == 0)
    }

    @Test func refusalBeforeTheFirstFixEndsLocatingWithoutRestartingTheRequest() {
        let map = make(["userLocationMode": .number(1), "useDeviceLocation": .bool(true)])
        map.runtime.tick(dt: frame)
        #expect(map.out("locatingUser") == .bool(true))
        map.runtime.setDevice("location.failed", .bool(true))
        map.runtime.tick(dt: frame)
        #expect(map.out("locatingUser") == .bool(false))
        #expect(map.out("userLocationAvailable") == .bool(false) && map.out("userLocation") == .point(.zero))
        #expect(map.runtime.capabilities.contains(.location))
        map.runtime.setDevice("location.failed", .bool(false))
        Self.locate(map.runtime, Self.corner)
        map.runtime.tick(dt: frame)
        #expect(map.out("locatingUser") == .bool(true) && map.out("userLocation") == .point(Self.corner))
    }

    @Test func userLocationAsksForTheDeviceOnlyOnceAllowedAndClearsALostFix() throws {
        var map = make(["userLocationMode": .number(1)])
        let fix = Point2(x: 36.46, y: -92.9)
        Self.locate(map.runtime, fix)
        for _ in 0..<2 { map.runtime.tick(dt: frame) }
        // Show without Use Device Location: no request, and a reading already there is ignored.
        #expect(!map.runtime.capabilities.contains(.location))
        #expect(map.out("locatingUser") == .bool(false) && map.out("userLocationAvailable") == .bool(false))
        #expect(map.out("userLocation") == .point(.zero) && map.out("showsUserLocation") == .bool(false))
        #expect(map.runtime.resolved.find(map.layer)?.children.contains { $0.name == "User Location" } == false)
        let center = map.out("visibleCenter")

        map = map.edit("useDeviceLocation", .bool(true))
        map.runtime.tick(dt: frame)
        #expect(map.runtime.capabilities.contains(.location))
        #expect(map.out("locatingUser") == .bool(true))
        map.runtime.tick(dt: frame)
        #expect(map.out("userLocationAvailable") == .bool(true) && map.out("userLocation") == .point(fix))
        // Show draws the dot on the fix and leaves the region where it is.
        #expect(map.out("visibleCenter") == center && map.out("regionChanged") == .pulse(false))
        let rect = OrigamiMapProjection.fitted(center: OrigamiMapView.defaultCenter, span: OrigamiMapView.defaultSpan, size: Self.size)
        let half = OrigamiMapView.userDotSize / 2
        let expected = Point2(x: (OrigamiMapProjection.x(longitude: fix.y) - rect.x) * Self.size.width / rect.width - half,
                              y: (OrigamiMapProjection.y(latitude: fix.x) - rect.y) * Self.size.height / rect.height - half)
        #expect(Self.near(Point2(x: map.out("userX").numberValue, y: map.out("userY").numberValue), expected, 1e-6))
        let dot = try #require(map.runtime.resolved.find(map.layer)?.children.first { $0.name == "User Location" })
        #expect(Self.near(dot.origin, expected, 1e-6) && !dot.isEnabled)
        #expect(dot.size == Size2(width: OrigamiMapView.userDotSize, height: OrigamiMapView.userDotSize))

        // Refused or lost: no fix is kept, and Locating User stops until the next one.
        Self.locate(map.runtime, nil)
        map.runtime.tick(dt: frame)
        #expect(map.out("locatingUser") == .bool(false) && map.out("userLocationAvailable") == .bool(false))
        #expect(map.out("userLocation") == .point(.zero) && map.out("showsUserLocation") == .bool(false))
        #expect(map.runtime.resolved.find(map.layer)?.children.contains { $0.name == "User Location" } == false)
        #expect(map.runtime.capabilities.contains(.location), "the map still asks")
        let next = Point2(x: 36.47, y: -92.91)
        Self.locate(map.runtime, next)
        map.runtime.tick(dt: frame)
        #expect(map.out("locatingUser") == .bool(true) && map.out("userLocation") == .point(next))
        // A coordinate off the Earth is no fix.
        Self.locate(map.runtime, Point2(x: 91, y: 0))
        map.runtime.tick(dt: frame)
        #expect(map.out("userLocationAvailable") == .bool(false) && map.out("userLocation") == .point(.zero))

        // Off, or a disabled map, stops asking on that frame and clears every user output.
        Self.locate(map.runtime, fix)
        map.runtime.tick(dt: frame)
        map = map.edit("userLocationMode", .number(0))
        map.runtime.tick(dt: frame)
        #expect(!map.runtime.capabilities.contains(.location))
        #expect(map.out("locatingUser") == .bool(false) && map.out("userLocation") == .point(.zero))
        map = map.edit("userLocationMode", .number(1))
        for _ in 0..<2 { map.runtime.tick(dt: frame) }
        #expect(map.out("userLocation") == .point(fix))
        map = map.edit("enable", .bool(false))
        map.runtime.tick(dt: frame)
        #expect(!map.runtime.capabilities.contains(.location))
        #expect(map.out("userLocationAvailable") == .bool(false) && map.out("showsUserLocation") == .bool(false))
        #expect(map.out("userX") == .number(0) && map.out("userLocation") == .point(.zero))
    }

    @Test func followGlidesToEachFixUntilTheMapIsMovedAndSettingTheModeFollowsAgain() {
        var map = make(["userLocationMode": .number(2), "useDeviceLocation": .bool(true)])
        let span = map.out("visibleSpan").pointValue
        #expect(map.runtime.capabilities.contains(.location) && map.out("locatingUser") == .bool(true))
        func follow(to fix: Point2) -> Int {
            Self.locate(map.runtime, fix)
            var pulses = 0
            for _ in 0..<40 {
                map.runtime.tick(dt: frame)
                if map.out("regionChanged").pulseValue { pulses += 1 }
            }
            return pulses
        }
        // Following keeps the zoom and pulses Region Changed as the map glides.
        #expect(follow(to: Point2(x: 40, y: -74)) > 1)
        #expect(Self.near(map.out("visibleCenter").pointValue, Point2(x: 40, y: -74)))
        #expect(abs(map.out("visibleSpan").pointValue.y - span.y) < 1e-9)
        #expect(follow(to: Point2(x: 40.01, y: -74.01)) > 0)
        #expect(Self.near(map.out("visibleCenter").pointValue, Point2(x: 40.01, y: -74.01)))

        // A pan ends following: the dot moves with the next fix, the map doesn't.
        var pulses = 0
        map.runtime.send(.touchBegan(id: 0, Self.middle))
        map.runtime.tick(dt: frame)
        drag(map, from: Self.middle, to: Self.middle + Point2(x: 40, y: 0), frames: 6, pulses: &pulses)
        map.runtime.send(.touchEnded(id: 0, Self.middle + Point2(x: 40, y: 0)))
        #expect(map.runtime.settle(within: 5))
        let panned = map.out("visibleCenter")
        #expect(follow(to: Point2(x: 40.02, y: -74.02)) == 0)
        #expect(map.out("visibleCenter") == panned && map.out("userLocation") == .point(Point2(x: 40.02, y: -74.02)))

        // Setting the mode again follows again; a new Map Center ends it.
        map = map.edit("userLocationMode", .number(3))
        for _ in 0..<40 { map.runtime.tick(dt: frame) }
        #expect(Self.near(map.out("visibleCenter").pointValue, Point2(x: 40.02, y: -74.02)))
        map = map.edit("center", .point(Point2(x: 35, y: -90)))
        map.runtime.tick(dt: frame)
        #expect(follow(to: Point2(x: 40.03, y: -74.03)) == 0)
        #expect(Self.near(map.out("visibleCenter").pointValue, Point2(x: 35, y: -90)))
    }

    @Test func headingTurnsThePictureAndCompassTogetherWithoutChangingTheFix() throws {
        let map = make(["userLocationMode": .number(3), "useDeviceLocation": .bool(true)])
        let runtime = map.runtime
        let fix = Point2(x: 48, y: 2)
        Self.locate(runtime, fix)
        for _ in 0..<40 { runtime.tick(dt: frame) }
        #expect(Self.near(map.out("visibleCenter").pointValue, fix))
        #expect(map.out("rotation") == .number(0), "a host without a compass just follows")
        #expect(runtime.mapHeadingRequested)
        let span = map.out("visibleSpan").pointValue
        _ = map.requests()
        runtime.setDevice("location.heading", .number(90))
        runtime.tick(dt: frame)
        #expect(map.out("regionChanged") == .pulse(true))
        #expect(map.out("rotation") == .number(270))
        #expect(map.out("userLocation") == .point(fix))
        #expect(Self.near(map.out("visibleCenter").pointValue, fix))
        #expect(abs(map.out("visibleSpan").pointValue.y - span.y * 2 / 3) < 1e-8)
        runtime.tick(dt: frame)
        #expect(map.out("regionChanged") == .pulse(false))
        let request = try #require(map.requests().last)
        #expect(abs(request.size.width - 200) < 1e-6 && abs(request.size.height - 300) < 1e-6)
        runtime.pictureMetadata = { $0 == request.name ? PictureMetadata(size: request.size, scale: 1) : nil }
        runtime.setNeedsFrame()
        for _ in 0..<3 { runtime.tick(dt: frame) }
        let layers = try #require(runtime.resolved.find(map.layer)?.children)
        #expect(layers.first { $0.name == "Map" }?.rotation == 270)
        #expect(layers.flatMap(\.children).first { $0.name == "Needle" }?.rotation == 270)
        let dot = try #require(layers.first { $0.name == "User Location" })
        #expect(Self.near(dot.origin, Point2(x: 139, y: 89), 1e-6))
        for invalid in [-1, 360, Double.infinity, Double.nan] {
            runtime.setDevice("location.heading", .number(invalid))
            runtime.tick(dt: frame)
            #expect(map.out("rotation") == .number(270))
        }
        runtime.setDevice("location.heading", .number(0))
        runtime.tick(dt: frame)
        #expect(map.out("rotation") == .number(0) && map.out("showsCompass") == .bool(false))
        #expect(runtime.mapHeadingRequested)
    }

    @Test func compassReturnsToPlainFollowAndPinchTakesOverFromHeading() {
        var map = make(["userLocationMode": .number(3), "useDeviceLocation": .bool(true)])
        let runtime = map.runtime
        runtime.setDevice("location.heading", .number(45))
        Self.locate(runtime, Self.corner)
        for _ in 0..<40 { runtime.tick(dt: frame) }
        #expect(map.out("rotation") == .number(315))
        tap(runtime, at: Self.corner + Self.compassSpot, rest: true)
        for _ in 0..<40 { runtime.tick(dt: frame) }
        #expect(!runtime.mapHeadingRequested && runtime.capabilities.contains(.location))
        let next = Point2(x: 40, y: -74)
        Self.locate(runtime, next)
        runtime.setDevice("location.heading", .number(90))
        for _ in 0..<40 { runtime.tick(dt: frame) }
        #expect(map.out("rotation") == .number(0))
        #expect(Self.near(map.out("visibleCenter").pointValue, next))

        map = map.edit("userLocationMode", .number(2))
        runtime.tick(dt: frame)
        map = map.edit("userLocationMode", .number(3))
        for _ in 0..<40 { runtime.tick(dt: frame) }
        #expect(runtime.mapHeadingRequested && map.out("rotation") == .number(270))
        turn(runtime, at: Self.corner, by: 30)
        #expect(!runtime.mapHeadingRequested)
        runtime.setDevice("location.heading", .number(180))
        Self.locate(runtime, Self.corner)
        for _ in 0..<40 { runtime.tick(dt: frame) }
        #expect(abs(map.out("rotation").numberValue - 300) < 1e-8)
        #expect(Self.near(map.out("visibleCenter").pointValue, next))
    }

    @Test func headingDemandRequiresOptInAndEndsEvenWhenLocationStaysActive() {
        var map = make(["userLocationMode": .number(3)])
        let runtime = map.runtime
        #expect(!runtime.mapHeadingRequested && !runtime.capabilities.contains(.location))
        map = map.edit("useDeviceLocation", .bool(true))
        Self.locate(runtime, Self.corner)
        runtime.setDevice("location.heading", .number(35))
        for _ in 0..<40 { runtime.tick(dt: frame) }
        runtime.tick(dt: frame) // Unchanged inputs and sleeping map.
        #expect(runtime.mapHeadingRequested && map.out("rotation") == .number(325))
        map = map.edit("userLocationMode", .number(2))
        runtime.tick(dt: frame)
        #expect(!runtime.mapHeadingRequested && runtime.capabilities.contains(.location))
        for _ in 0..<40 { runtime.tick(dt: frame) }
        #expect(map.out("rotation") == .number(0))
        map = map.edit("userLocationMode", .number(3))
        runtime.tick(dt: frame)
        #expect(runtime.mapHeadingRequested)
        map = map.edit("enable", .bool(false))
        runtime.tick(dt: frame)
        #expect(!runtime.mapHeadingRequested && !runtime.capabilities.contains(.location))
    }

    @Test func eachRowOfARepeatedMapLocatesByItselfFromAnEditableCableAfterReopening() throws {
        let map = make(["useDeviceLocation": .bool(true)])
        var document = map.document
        let view = try #require(document.graph.viewNode(layer: map.layer))
        let positions = document.graph.add(PatchNode(kind: "loopBuilder",
            inputs: ["value0": .number(Self.corner.y), "value1": .number(350)], valueType: .number, inputCount: 2))
        document.graph.connect(from: .init(node: positions, port: "loop"), to: .init(node: view.id, port: "y"))
        let modes = document.graph.add(PatchNode(kind: "loopBuilder",
            inputs: ["value0": .number(0), "value1": .number(1)], valueType: .number, inputCount: 2))
        document.graph.connect(from: .init(node: modes, port: "loop"), to: .init(node: map.patch, port: "userLocationMode"))
        var reopened = try Document.decode(from: document.encoded())
        let runtime = Runtime(document: reopened)
        let fix = Point2(x: 36.45, y: -92.92)
        Self.locate(runtime, fix)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        func values(_ port: String) -> [Value] { runtime.outputValues(.init(node: map.patch, port: port)) }
        #expect(runtime.capabilities.contains(.location))
        #expect(values("userLocationAvailable") == [.bool(false), .bool(true)])
        #expect(values("userLocation") == [.point(.zero), .point(fix)])
        #expect(Self.copies(of: map.layer, in: runtime.resolved).map { $0.children.contains { $0.name == "User Location" } }
                == [false, true])

        // Only the following row turns; its demand survives unchanged frames even
        // when another row already requested location.
        let index = try #require(reopened.graph.nodes.firstIndex { $0.id == modes })
        reopened.graph.nodes[index].inputs["value0"] = .number(1)
        reopened.graph.nodes[index].inputs["value1"] = .number(3)
        runtime.update(document: reopened)
        runtime.setDevice("location.heading", .number(30))
        for _ in 0..<40 { runtime.tick(dt: frame) }
        #expect(runtime.mapHeadingRequested)
        #expect(values("rotation") == [.number(0), .number(330)])
        reopened.graph.nodes[index].inputs["value1"] = .number(2)
        runtime.update(document: reopened)
        runtime.tick(dt: frame)
        #expect(!runtime.mapHeadingRequested && runtime.capabilities.contains(.location))

        // No row asks any more: location stops on that frame.
        reopened.graph.nodes[index].inputs["value0"] = .number(0)
        reopened.graph.nodes[index].inputs["value1"] = .number(0)
        runtime.update(document: reopened)
        runtime.tick(dt: frame)
        #expect(!runtime.capabilities.contains(.location))
        #expect(values("locatingUser") == [.bool(false), .bool(false)])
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
