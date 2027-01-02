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

        // No row asks any more: location stops on that frame.
        let index = try #require(reopened.graph.nodes.firstIndex { $0.id == modes })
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
