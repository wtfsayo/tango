import Foundation
import Testing
@testable import PaperModel
@testable import PaperEngine

/// An imported Origami Map View's Annotations (MapViewLayerPatch tag 12004): read as
/// DRMapViewAnnotation.mm reads them, drawn as views that follow the region every frame
/// with no picture of the map, at most `OrigamiMapPins.mostPins` at once, fed by a literal
/// or a cable, and kept through saving and reopening.
@Suite struct OrigamiMapViewAnnotationsTests {
    let frame = 1.0 / 60.0
    static let size = Size2(width: 300, height: 200)
    static let corner = Point2(x: 20, y: 40)
    static let center = OrigamiMapView.defaultCenter

    struct Map {
        var document: Document
        let runtime: Runtime
        let patch: NodeID
        let pins: NodeID
        let layer: LayerID

        func out(_ port: String) -> Value { runtime.outputValue(PortRef(node: patch, port: port)) ?? .number(.nan) }

        func edit(_ node: NodeID, _ port: String, _ value: Value) -> Map {
            var copy = self
            let index = copy.document.graph.nodes.firstIndex { $0.id == node }!
            copy.document.graph.nodes[index].inputs[port] = value
            runtime.update(document: copy.document)
            return copy
        }

        /// The pins drawn in the map, in row order.
        func drawn() -> [ResolvedLayer] {
            runtime.resolved.find(layer)?.children.filter { $0.name == "Pin" } ?? []
        }

        func ids() -> [String] { runtime.outputValues(PortRef(node: pins, port: "id")).map(\.textValue) }
    }

    func make(_ annotations: Value, pictures: [String: Value] = [:], map inputs: [String: Value] = [:]) -> Map {
        var layer = Layer(name: "Map", kind: .view, properties: [.position: .point(Self.corner), .size: .size(Self.size)])
        let view = PatchNode.view(of: layer.id)
        let attached = OrigamiMapView.attach(to: &layer, view: view)
        var patch = attached.patch
        for (port, value) in inputs { patch.inputs[port] = value }
        var nodes = attached.nodes
        let index = nodes.firstIndex { $0.kind == OrigamiMapPins.kind }!
        nodes[index].inputs["annotations"] = annotations
        nodes[index].inputs["pictures"] = .object(pictures)
        var graph = Graph(nodes: [view, patch] + nodes, connections: attached.cables)
        graph.origamiFeedback = true
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(Size2(width: 390, height: 844))],
                           children: [layer])
        let document = Document(screen: screen, graph: graph)
        let runtime = Runtime(document: document)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        return Map(document: document, runtime: runtime, patch: patch.id, pins: nodes[index].id, layer: layer.id)
    }

    static func pin(_ id: String, _ latitude: Double, _ longitude: Double, _ extra: [String: Value] = [:]) -> Value {
        .object(["id": .text(id), "latitude": .number(latitude), "longitude": .number(longitude)].merging(extra) { $1 })
    }

    /// Where a coordinate is in the view, from the region the map reports.
    static func point(latitude: Double, longitude: Double, center: Point2, span: Point2) -> Point2 {
        let perPoint = span.y / 360 * OrigamiMapProjection.world / size.width
        return Point2(x: size.width / 2 + (longitude - center.y) / span.y * size.width,
                      y: size.height / 2 + (OrigamiMapProjection.y(latitude: latitude) - OrigamiMapProjection.y(latitude: center.x)) / perPoint)
    }

    @Test func annotationsAreReadAsOrigamiReadsThem() {
        let entries: [Value] = [
            Self.pin("a", 1, 2, ["title": .text("A"), "subtitle": .text("first")]),
            Self.pin("a", 3, 4),                                   // a repeated id
            .text("not an object"),
            Self.pin("", 1, 2),                                    // an empty id
            .object(["id": .number(7), "latitude": .number(1), "longitude": .number(2)]),
            .object(["id": .text("text"), "latitude": .text("1"), "longitude": .number(2)]),
            .object(["id": .text("bool"), "latitude": .bool(true), "longitude": .number(2)]),
            .object(["id": .text("missing"), "latitude": .number(1)]),
            Self.pin("nan", .nan, 2),
            Self.pin("badTitle", 1, 2, ["title": .number(3)]),
            Self.pin("badSubtitle", 1, 2, ["subtitle": .object([:])]),
            Self.pin("emptyImage", 1, 2, ["image": .text("")]),
            Self.pin("badImage", 1, 2, ["image": .object(["type": .number(7), "id": .text("0")])]),
            // Skipped entries leave their id free.
            Self.pin("badTitle", 5, 6),
            Self.pin("clamped", 120, -200, ["image": .text("photo.png"), "title": .text("")]),
            Self.pin("cut\0off", 0, 0),
            Self.pin("cut", 9, 9),                                 // the same id once read up to its NUL
            Self.pin("e\u{301}", 0, 1),
            Self.pin("\u{e9}", 0, 2),                              // the same letter, other code units
        ]
        let parsed = OrigamiMapAnnotation.parse(.array(entries))
        #expect(parsed.map(\.identifier) == ["a", "badTitle", "clamped", "cut", "e\u{301}", "\u{e9}"])
        #expect(parsed[0] == OrigamiMapAnnotation(identifier: "a", latitude: 1, longitude: 2, title: "A", subtitle: "first"))
        #expect(parsed[1].latitude == 5 && parsed[1].title == nil && parsed[1].image == nil)
        #expect(parsed[2].latitude == 90 && parsed[2].longitude == -180 && parsed[2].image == "photo.png" && parsed[2].title == "")
        #expect(parsed[3].latitude == 0)
        #expect(OrigamiMapAnnotation.parse(.object(["id": .text("a")])).isEmpty)
        #expect(OrigamiMapAnnotation.parse(.text(#"[{"id":"a","latitude":1,"longitude":2}]"#)).isEmpty)
    }

    @Test func pinsSitOnTheirCoordinatesAndFollowPansAndZooms() throws {
        let east = Self.center.y + 0.02, north = Self.center.x + 0.01
        let map = make(.array([Self.pin("middle", Self.center.x, Self.center.y),
                               Self.pin("northEast", north, east, ["title": .text("NE")]),
                               Self.pin("far", 0, 0)]))
        var center = map.out("visibleCenter").pointValue, span = map.out("visibleSpan").pointValue
        #expect(map.ids() == ["middle", "northEast"], "a pin out of view has no row")
        var pins = map.drawn()
        try #require(pins.count == 2)
        // A marker's point is its bottom middle.
        #expect(abs(pins[0].origin.x - (150 - 15)) < 1e-6 && abs(pins[0].origin.y - (100 - 30)) < 1e-6)
        #expect(pins[0].size == OrigamiMapPins.markerSize)
        #expect(pins[0].children.map(\.name) == ["Marker"])
        var expected = Self.point(latitude: north, longitude: east, center: center, span: span)
        #expect(abs(pins[1].origin.x - (expected.x - 15)) < 1e-6 && abs(pins[1].origin.y - (expected.y - 30)) < 1e-6)
        #expect(map.runtime.outputValues(PortRef(node: map.pins, port: "title")).map(\.textValue) == ["", "NE"])

        // A pinch about the middle pin's point doubles every pin's distance from it.
        let tip = Point2(x: pins[1].origin.x + 15, y: pins[1].origin.y + 30)
        map.runtime.send(.pinchBegan(Self.corner + Point2(x: 150, y: 100)))
        map.runtime.tick(dt: frame)
        map.runtime.send(.pinchChanged(scale: 2, rotation: 0))
        map.runtime.tick(dt: frame)
        #expect(abs(map.out("visibleSpan").pointValue.y - span.y / 2) < 1e-9)
        pins = map.drawn()
        try #require(pins.count == 2)
        #expect(abs(pins[0].origin.x - 135) < 1e-6 && abs(pins[0].origin.y - 70) < 1e-6)
        #expect(abs(pins[1].origin.x + 15 - (150 + 2 * (tip.x - 150))) < 1e-6)
        #expect(abs(pins[1].origin.y + 30 - (100 + 2 * (tip.y - 100))) < 1e-6)
        map.runtime.send(.pinchEnded)
        #expect(map.runtime.settle(within: 2))

        // A pan moves every pin with the map, frame by frame.
        let start = Self.corner + Point2(x: 30, y: 180)
        map.runtime.send(.touchBegan(id: 0, start))
        map.runtime.tick(dt: frame)
        for step in 1...10 {
            map.runtime.send(.touchChanged(id: 0, start + Point2(x: Double(step) * 4, y: -Double(step) * 2)))
            map.runtime.tick(dt: frame)
            center = map.out("visibleCenter").pointValue
            span = map.out("visibleSpan").pointValue
            expected = Self.point(latitude: Self.center.x, longitude: Self.center.y, center: center, span: span)
            pins = map.drawn()
            try #require(!pins.isEmpty)
            #expect(abs(pins[0].origin.x - (expected.x - 15)) < 1e-6 && abs(pins[0].origin.y - (expected.y - 30)) < 1e-6)
        }
        #expect(map.drawn()[0].origin.x > 135 && map.drawn()[0].origin.y < 70, "the pan moved the map right and up")
        map.runtime.send(.touchEnded(id: 0, start + Point2(x: 40, y: -20)))
        #expect(map.runtime.settle(within: 5))

        // A new Map Center brings other pins into view and takes these out.
        let moved = map.edit(map.patch, "center", .point(Point2(x: 0, y: 0.001)))
        moved.runtime.tick(dt: frame)
        #expect(moved.ids() == ["far"])
        center = moved.out("visibleCenter").pointValue
        span = moved.out("visibleSpan").pointValue
        expected = Self.point(latitude: 0, longitude: 0, center: center, span: span)
        let far = try #require(moved.drawn().first)
        #expect(abs(far.origin.x - (expected.x - 15)) < 1e-6 && abs(far.origin.y - (expected.y - 30)) < 1e-6)
    }

    @Test func picturesAreFittedInSixtyFourPointsAndCentered() throws {
        let map = make(.array([Self.pin("photo", Self.center.x, Self.center.y, ["image": .text("photo.png")]),
                               Self.pin("small", Self.center.x, Self.center.y, ["image": .text("small.png")]),
                               Self.pin("unknown", Self.center.x, Self.center.y, ["image": .text("other.png")])]),
                       pictures: ["photo.png": .array([.number(256), .number(128), .number(2)]),
                                  "small.png": .array([.number(20), .number(30), .number(1)])])
        let pins = map.drawn()
        try #require(pins.count == 3)
        let sizes = pins.map(\.size)
        #expect(sizes == [Size2(width: 64, height: 32), Size2(width: 20, height: 30), Size2(width: 64, height: 64)])
        for pin in pins {
            #expect(abs(pin.origin.x + pin.size.width / 2 - 150) < 1e-6 && abs(pin.origin.y + pin.size.height / 2 - 100) < 1e-6)
            #expect(pin.children.map(\.name) == ["Pin Image"])
        }
        let image = try #require(pins[0].children.first)
        #expect(image.value(.image) == .text("photo.png") && image.size == Size2(width: 64, height: 32))
        #expect(map.runtime.outputValues(PortRef(node: map.pins, port: "showsMarker")) == [.bool(false), .bool(false), .bool(false)])
    }

    @Test func atMostAHundredPinsInViewAreDrawn() {
        var entries = (0..<5).map { Self.pin("away\($0)", -40, 100) }
        entries += (0..<150).map { Self.pin("near\($0)", Self.center.x, Self.center.y) }
        let map = make(.array(entries))
        #expect(map.drawn().count == OrigamiMapPins.mostPins)
        let ids = map.ids()
        #expect(ids.first == "near0" && ids.last == "near99")
    }

    @Test func pinsAcrossTheAntimeridianSitOnTheNearSide() throws {
        let map = make(.array([Self.pin("west", 0, -179.99), Self.pin("east", 0, 179.99)]),
                       map: ["center": .point(Point2(x: 0, y: 179.995)), "span": .point(Point2(x: 0.05, y: 0.05))])
        let center = map.out("visibleCenter").pointValue, span = map.out("visibleSpan").pointValue
        let pins = map.drawn()
        try #require(pins.count == 2)
        // Across the 180th meridian, -179.99 is 0.015 degrees east of the middle.
        let west = Self.size.width / 2 + 0.015 / span.y * Self.size.width
        let east = Self.size.width / 2 - 0.005 / span.y * Self.size.width
        #expect(abs(center.y - 179.995) < 1e-6)
        #expect(abs(pins[0].origin.x + 15 - west) < 1e-3 && abs(pins[1].origin.x + 15 - east) < 1e-3)
    }

    @Test func aCableFeedsAnnotationsAndEditsAndReopeningKeepThePins() throws {
        var map = make(.array([]))
        #expect(map.drawn().isEmpty)
        let parse = PatchNode(kind: "parseJSON", inputs: [
            "text": .text(#"[{"id":"one","latitude":36.4585911,"longitude":-92.913428},{"id":"one","latitude":0,"longitude":0}]"#),
        ])
        map.document.graph.nodes.append(parse)
        map.document.graph.connect(from: PortRef(node: parse.id, port: "json"), to: PortRef(node: map.pins, port: "annotations"))
        map.runtime.update(document: map.document)
        for _ in 0..<2 { map.runtime.tick(dt: frame) }
        #expect(map.ids() == ["one"])

        map = map.edit(parse.id, "text", .text(#"[{"id":"two","latitude":36.4585911,"longitude":-92.913428,"image":"pin.png"},{"id":"three","latitude":36.46,"longitude":-92.913428}]"#))
        map.runtime.tick(dt: frame)
        #expect(map.ids() == ["two", "three"])
        #expect(map.drawn().map { $0.children.map(\.name) } == [["Pin Image"], ["Marker"]])

        let reopened = try Document.decode(from: map.document.encoded())
        let runtime = Runtime(document: reopened)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        let pins = runtime.resolved.find(map.layer)?.children.filter { $0.name == "Pin" } ?? []
        #expect(runtime.outputValues(PortRef(node: map.pins, port: "id")).map(\.textValue) == ["two", "three"])
        try #require(pins.count == 2)
        #expect(abs(pins[0].origin.x - (150 - 32)) < 1e-6 && abs(pins[0].origin.y - (100 - 32)) < 1e-6)

        // With the cable gone, the literal edited in the inspector is what shows.
        var literal = reopened
        literal.graph.disconnect(input: PortRef(node: map.pins, port: "annotations"))
        let index = literal.graph.nodes.firstIndex { $0.id == map.pins }!
        literal.graph.nodes[index].inputs["annotations"] = .array([Self.pin("four", Self.center.x, Self.center.y)])
        runtime.update(document: literal)
        runtime.tick(dt: frame)
        #expect(runtime.outputValues(PortRef(node: map.pins, port: "id")).map(\.textValue) == ["four"])
    }
}
