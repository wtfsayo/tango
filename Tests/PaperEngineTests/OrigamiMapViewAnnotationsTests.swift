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

        func flags(_ port: String) -> [Bool] { runtime.outputValues(PortRef(node: pins, port: port)).map(\.boolValue) }

        /// The middle of the pin with `id`, in the map's points.
        func middle(of id: String) -> Point2? {
            guard let row = ids().firstIndex(of: id), drawn().indices.contains(row) else { return nil }
            let pin = drawn()[row]
            return Point2(x: pin.origin.x + pin.size.width / 2, y: pin.origin.y + pin.size.height / 2)
        }

        /// A tap at `point` in the map's points, then time for a double tap to be ruled out.
        func tap(at point: Point2, taps: Int = 1) {
            for _ in 0..<taps {
                runtime.send(.touchBegan(id: 0, OrigamiMapViewAnnotationsTests.corner + point))
                runtime.tick(dt: 1.0 / 60.0)
                runtime.send(.touchEnded(id: 0, OrigamiMapViewAnnotationsTests.corner + point))
                runtime.tick(dt: 1.0 / 60.0)
            }
            _ = runtime.settle(within: 2)
        }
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

    @Test func tappingAPinSelectsItAndShowsItsCalloutUntilTheMapIsTapped() throws {
        let map = make(.array([
            Self.pin("middle", Self.center.x, Self.center.y, ["title": .text("Middle"), "subtitle": .text("Here")]),
            Self.pin("northEast", Self.center.x + 0.01, Self.center.y + 0.02, ["subtitle": .text("Only a subtitle")]),
            Self.pin("plain", Self.center.x, Self.center.y - 0.02),
        ]))
        try #require(map.ids() == ["middle", "northEast", "plain"])
        #expect(map.flags("selected") == [false, false, false])
        #expect(map.drawn().allSatisfy { !$0.children.contains { $0.name == "Callout" } })
        let span = map.out("visibleSpan")

        // A tap on a pin selects it, draws it over the others and doesn't zoom.
        map.tap(at: try #require(map.middle(of: "middle")))
        #expect(map.ids() == ["northEast", "plain", "middle"])
        #expect(map.flags("selected") == [false, false, true])
        #expect(map.flags("showsCallout") == [false, false, true])
        #expect(map.out("visibleSpan") == span)
        var pin = try #require(map.drawn().last)
        #expect(pin.children.map(\.name) == ["Marker", "Callout"])
        let callout = pin.children[1]
        // Its callout points at the top middle of the pin, the bubble above it.
        #expect(callout.origin == Point2(x: OrigamiMapPins.markerSize.width / 2, y: -OrigamiMapPins.calloutGap))
        let bubble = try #require(callout.children.first)
        #expect(bubble.children.map { $0.value(.text) } == [.text("Middle"), .text("Here")])
        #expect(bubble.size.width > 24 && bubble.size.height > 16)
        #expect(abs(bubble.origin.x + bubble.size.width / 2) < 1e-6 && abs(bubble.origin.y + bubble.size.height) < 1e-6)

        // A tap on the callout is the callout's: the pin stays selected.
        let onBubble = pin.origin + callout.origin + bubble.origin + Point2(x: bubble.size.width / 2, y: bubble.size.height / 2)
        map.tap(at: onBubble)
        #expect(map.flags("selected") == [false, false, true])

        // Another pin takes the selection; one with only a subtitle shows just that.
        map.tap(at: try #require(map.middle(of: "northEast")))
        #expect(map.ids() == ["middle", "plain", "northEast"])
        #expect(map.flags("selected") == [false, false, true])
        pin = try #require(map.drawn().last)
        let texts = pin.children.first { $0.name == "Callout" }?.children.first?.children
        #expect(texts?.map(\.name) == ["Subtitle"] && texts?.first?.value(.text) == .text("Only a subtitle"))

        // A pin with neither is selected with no callout, as canShowCallout is off.
        map.tap(at: try #require(map.middle(of: "plain")))
        #expect(map.ids() == ["middle", "northEast", "plain"])
        #expect(map.flags("selected") == [false, false, true] && map.flags("showsCallout") == [false, false, false])
        #expect(map.drawn().last?.children.map(\.name) == ["Marker"])

        // A tap on the map away from the pins deselects, and the pins go back in order.
        map.tap(at: Point2(x: 150, y: 185))
        #expect(map.ids() == ["middle", "northEast", "plain"])
        #expect(map.flags("selected") == [false, false, false])
        #expect(map.out("visibleSpan") == span)

        // A double tap on the map zooms and deselects, as a double click's first click does.
        map.tap(at: try #require(map.middle(of: "middle")))
        #expect(map.flags("selected") == [false, false, true])
        map.tap(at: Point2(x: 150, y: 185), taps: 2)
        #expect(abs(map.out("visibleSpan").pointValue.y - span.pointValue.y / 2) < 1e-9)
        #expect(!map.flags("selected").contains(true))
    }

    @Test func aPanFromAPinMovesTheMapAndSelectsNothing() throws {
        let map = make(.array([Self.pin("middle", Self.center.x, Self.center.y, ["title": .text("Middle")])]))
        let start = try #require(map.middle(of: "middle"))
        let center = map.out("visibleCenter")
        map.runtime.send(.touchBegan(id: 0, Self.corner + start))
        map.runtime.tick(dt: frame)
        for step in 1...10 {
            map.runtime.send(.touchChanged(id: 0, Self.corner + start + Point2(x: Double(step) * 4, y: 0)))
            map.runtime.tick(dt: frame)
        }
        map.runtime.send(.touchEnded(id: 0, Self.corner + start + Point2(x: 40, y: 0)))
        #expect(map.runtime.settle(within: 5))
        #expect(map.out("visibleCenter") != center)
        #expect(map.flags("selected") == [false])
    }

    @Test func theScaleOverAPinLeavesThePinAndTheMapTheirTouches() throws {
        // A pin whose point is 30 points in and 36 down, its marker under the scale's plate.
        let rect = OrigamiMapProjection.fitted(center: Self.center, span: OrigamiMapView.defaultSpan, size: Self.size)
        let perPoint = rect.width / Self.size.width
        let pin = Self.pin("corner", OrigamiMapProjection.latitude(y: rect.y + 36 * perPoint),
                           OrigamiMapProjection.longitude(x: rect.x + 30 * perPoint))
        let map = make(.array([pin]), map: ["showScale": .bool(true)])
        try #require(map.ids() == ["corner"] && map.out("showsScale") == .bool(true))
        let children = try #require(map.runtime.resolved.find(map.layer)?.children)
        #expect(children.map(\.name).suffix(2) == ["Pin", "Scale"], "the scale is drawn over the pins")
        let plate = try #require(children.last)
        func covers(_ point: Point2) -> Bool {
            point.x > plate.origin.x && point.x < plate.origin.x + plate.size.width
                && point.y > plate.origin.y && point.y < plate.origin.y + plate.size.height
        }
        let middle = try #require(map.middle(of: "corner"))
        try #require(covers(middle))
        let span = map.out("visibleSpan")
        map.tap(at: middle)
        #expect(map.flags("selected") == [true])
        #expect(map.out("visibleSpan") == span)

        // Scrolling over the plate, away from the pin, still moves the map.
        let beside = Point2(x: plate.origin.x + plate.size.width - 3, y: plate.origin.y + 3)
        try #require(covers(beside) && abs(beside.x - middle.x) > OrigamiMapPins.markerSize.width / 2)
        let center = map.out("visibleCenter")
        map.runtime.send(.scrollWheel(dx: 0, dy: 10, at: Self.corner + beside))
        map.runtime.tick(dt: frame)
        #expect(map.out("visibleCenter") != center)
        #expect(map.out("regionChanged") == .pulse(true))
    }

    @Test func theCompassTakesATapFromAPinUnderItOnlyWhileItShows() throws {
        var map = make(.array([]))
        let spot = OrigamiMapViewTests.compassSpot
        /// A pin whose marker's middle is under the compass: its point half a marker lower.
        func pinUnderTheCompass() -> Map {
            let coordinate = OrigamiMapViewTests.coordinate(
                at: spot + Point2(x: 0, y: OrigamiMapPins.markerSize.height / 2), center: map.out("visibleCenter").pointValue,
                span: map.out("visibleSpan").pointValue, rotation: map.out("rotation").numberValue)
            let edited = map.edit(map.pins, "annotations", .array([Self.pin("under", coordinate.x, coordinate.y)]))
            edited.runtime.tick(dt: frame)
            return edited
        }

        // North up, the compass is hidden: a tap there selects the pin.
        map = pinUnderTheCompass()
        let middle = try #require(map.middle(of: "under"))
        #expect(abs(middle.x - spot.x) < 1e-6 && abs(middle.y - spot.y) < 1e-6)
        #expect(map.out("showsCompass") == .bool(false))
        map.tap(at: spot)
        #expect(map.flags("selected") == [true])
        map.tap(at: Point2(x: 40, y: 185))
        #expect(map.flags("selected") == [false])

        func turnMap() {
            map.runtime.send(.pinchBegan(Self.corner + Point2(x: 150, y: 100)))
            map.runtime.tick(dt: frame)
            map.runtime.send(.pinchChanged(scale: 1, rotation: 30))
            map.runtime.tick(dt: frame)
            map.runtime.send(.pinchEnded)
            #expect(map.runtime.settle(within: 2))
        }
        turnMap()
        map = pinUnderTheCompass()
        let turned = try #require(map.middle(of: "under"))
        #expect(abs(turned.x - spot.x) < 1e-6 && abs(turned.y - spot.y) < 1e-6)
        let children = try #require(map.runtime.resolved.find(map.layer)?.children)
        #expect(children.map(\.name).suffix(2) == ["Pin", "Compass"])
        map.tap(at: spot)
        #expect(map.out("rotation") == .number(0) && map.out("showsCompass") == .bool(false))
        // Turning north puts the pin above the viewport. Bring it back before reading its selection.
        #expect(map.ids().isEmpty)
        turnMap()
        #expect(map.ids() == ["under"])
        #expect(map.flags("selected") == [false])
    }

    @Test func annotationsKeepTheSelectionOnlyWhileTheyHoldItsID() throws {
        let map = make(.array([Self.pin("middle", Self.center.x, Self.center.y, ["title": .text("Old")]),
                               Self.pin("other", Self.center.x, Self.center.y - 0.02)]))
        map.tap(at: try #require(map.middle(of: "middle")))
        try #require(map.flags("selected") == [false, true])

        // The same id with new content stays selected, as reconcileAnnotations selects it again.
        var edited = map.edit(map.pins, "annotations", .array([
            Self.pin("middle", Self.center.x, Self.center.y, ["title": .text("New")]),
            Self.pin("other", Self.center.x, Self.center.y - 0.02),
        ]))
        edited.runtime.tick(dt: frame)
        #expect(edited.ids() == ["other", "middle"] && edited.flags("selected") == [false, true])
        let title = edited.drawn().last?.children.first { $0.name == "Callout" }?.children.first?.children.first
        #expect(title?.value(.text) == .text("New"))

        // Without it, nothing is selected, and it comes back unselected.
        edited = edited.edit(map.pins, "annotations", .array([Self.pin("other", Self.center.x, Self.center.y - 0.02)]))
        edited.runtime.tick(dt: frame)
        #expect(edited.flags("selected") == [false])
        edited = edited.edit(map.pins, "annotations", .array([
            Self.pin("middle", Self.center.x, Self.center.y, ["title": .text("New")]),
            Self.pin("other", Self.center.x, Self.center.y - 0.02),
        ]))
        edited.runtime.tick(dt: frame)
        #expect(edited.ids() == ["middle", "other"] && edited.flags("selected") == [false, false])
    }

    @Test(arguments: [false, true])
    func eachRepeatedMapSelectsOnlyItsOwnPins(inComponent: Bool) throws {
        let map = make(.array([
            Self.pin("middle", Self.center.x, Self.center.y, ["title": .text("M")]),
            Self.pin("west", Self.center.x, Self.center.y - 0.02, ["title": .text("W")]),
        ]))
        var document = map.document
        let view = try #require(document.graph.viewNode(layer: map.layer))
        let body = UUID()
        if inComponent {
            for index in document.graph.nodes.indices { document.graph.nodes[index].origamiBodies = [body] }
        }
        let positions = document.graph.add(PatchNode(kind: "loopBuilder",
            inputs: ["value0": .number(Self.corner.y), "value1": .number(350)], valueType: .number, inputCount: 2))
        var source = PortRef(node: positions, port: "loop")
        if inComponent {
            var input = PatchNode(kind: PatchKind.componentInput, inputs: ["loops": .text(PatchKind.repeatComponent)],
                                  valueType: .number, layerID: map.layer)
            input.origamiBodies = [body]
            document.graph.nodes.append(input)
            document.graph.connect(from: source, to: .init(node: input.id, port: "value"))
            source = PortRef(node: input.id, port: "value")
        }
        document.graph.connect(from: source, to: .init(node: view.id, port: "y"))
        let runtime = Runtime(document: try Document.decode(from: document.encoded()))
        for _ in 0..<4 { runtime.tick(dt: frame) }
        func maps() -> [ResolvedLayer] { runtime.resolved.children.filter { $0.id == map.layer } }
        func ids() -> [String] { runtime.outputValues(.init(node: map.pins, port: "id")).map(\.textValue) }
        func selected() -> [Bool] { runtime.outputValues(.init(node: map.pins, port: "selected")).map(\.boolValue) }
        func tap(map index: Int, pin name: String? = nil) throws {
            let drawn = maps()[index]
            var point = drawn.origin + Point2(x: 150, y: 185)
            if let name {
                let pin = try #require(drawn.children.filter { $0.name == "Pin" }.first { pin in
                    runtime.outputValues(.init(node: map.pins, port: "id"))[pin.instance].textValue == name
                })
                point = drawn.origin + pin.origin + Point2(x: pin.size.width / 2, y: pin.size.height / 2)
            }
            runtime.send(.touchBegan(id: 0, point))
            runtime.tick(dt: frame)
            runtime.send(.touchEnded(id: 0, point))
            runtime.tick(dt: frame)
            _ = runtime.settle(within: 2)
        }
        try #require(maps().count == 2 && ids() == ["middle", "west", "middle", "west"])

        try tap(map: 1, pin: "middle")
        #expect(ids() == ["middle", "west", "west", "middle"])
        #expect(selected() == [false, false, false, true])
        let callouts = maps().map { $0.children.filter { $0.name == "Pin" }.map { $0.children.contains { $0.name == "Callout" } } }
        #expect(callouts == [[false, false], [false, true]])

        try tap(map: 0, pin: "west")
        #expect(ids() == ["middle", "west", "west", "middle"])
        #expect(selected() == [false, true, false, true])

        // A tap away on one map deselects only that map's pin.
        try tap(map: 1)
        #expect(ids() == ["middle", "west", "middle", "west"])
        #expect(selected() == [false, true, false, false])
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

    @Test(arguments: [false, true])
    func eachRepeatedMapZoomsOnlyItsOwnPins(inComponent: Bool) throws {
        let map = make(.array([
            Self.pin("middle", Self.center.x, Self.center.y),
            Self.pin("east", Self.center.x, Self.center.y + 0.01, ["image": .text("picture.png")]),
        ]))
        var document = map.document
        let view = try #require(document.graph.viewNode(layer: map.layer))
        let body = UUID()
        if inComponent {
            for index in document.graph.nodes.indices { document.graph.nodes[index].origamiBodies = [body] }
        }
        let positions = document.graph.add(PatchNode(kind: "loopBuilder",
            inputs: ["value0": .number(Self.corner.y), "value1": .number(350)], valueType: .number, inputCount: 2))
        var source = PortRef(node: positions, port: "loop")
        if inComponent {
            var input = PatchNode(kind: PatchKind.componentInput, inputs: ["loops": .text(PatchKind.repeatComponent)],
                                  valueType: .number, layerID: map.layer)
            input.origamiBodies = [body]
            document.graph.nodes.append(input)
            document.graph.connect(from: source, to: .init(node: input.id, port: "value"))
            source = PortRef(node: input.id, port: "value")
        }
        document.graph.connect(from: source, to: .init(node: view.id, port: "y"))
        let runtime = Runtime(document: try Document.decode(from: document.encoded()))
        for _ in 0..<4 { runtime.tick(dt: frame) }
        func drawn() -> [[ResolvedLayer]] {
            runtime.resolved.children.filter { $0.id == map.layer }.map { $0.children.filter { $0.name == "Pin" } }
        }
        let before = drawn()
        try #require(before.map(\.count) == [2, 2])
        #expect(before.map { $0.map(\.instance) } == [[0, 1], [2, 3]])
        for group in before { #expect(group.map { $0.children.map(\.name) } == [["Marker"], ["Pin Image"]]) }
        runtime.send(.pinchBegan(Point2(x: Self.corner.x + 150, y: 450)))
        runtime.tick(dt: frame)
        runtime.send(.pinchChanged(scale: 2, rotation: 0))
        runtime.tick(dt: frame)
        let after = drawn()
        try #require(after.map(\.count) == [2, 2])
        #expect(after[0].map(\.origin) == before[0].map(\.origin))
        let distance = before[1][1].origin.x + 32 - 150
        #expect(distance > 1)
        #expect(abs(after[1][1].origin.x + 32 - 150 - 2 * distance) < 1e-6)
    }

    @Test func eachRepeatedMapTurnsOnlyItsOwnPinsAboutItsMiddleAndKeepsThemUpright() throws {
        let map = make(.array([
            Self.pin("middle", Self.center.x, Self.center.y),
            Self.pin("east", Self.center.x, Self.center.y + 0.01, ["image": .text("picture.png")]),
        ]))
        var document = map.document
        let view = try #require(document.graph.viewNode(layer: map.layer))
        let positions = document.graph.add(PatchNode(kind: "loopBuilder",
            inputs: ["value0": .number(Self.corner.y), "value1": .number(350)], valueType: .number, inputCount: 2))
        document.graph.connect(from: .init(node: positions, port: "loop"), to: .init(node: view.id, port: "y"))
        let runtime = Runtime(document: try Document.decode(from: document.encoded()))
        for _ in 0..<4 { runtime.tick(dt: frame) }
        func drawn() -> [[ResolvedLayer]] {
            runtime.resolved.children.filter { $0.id == map.layer }.map { $0.children.filter { $0.name == "Pin" } }
        }
        func values(_ port: String) -> [Value] { runtime.outputValues(.init(node: map.patch, port: port)) }
        let before = drawn(), centers = values("visibleCenter")
        try #require(before.map(\.count) == [2, 2] && centers.count == 2)
        // The second map's Pinch, a trackpad's, a quarter turn about its middle.
        runtime.send(.pinchBegan(Point2(x: Self.corner.x + 150, y: 450)))
        runtime.tick(dt: frame)
        runtime.send(.pinchChanged(scale: 1, rotation: 90))
        runtime.tick(dt: frame)
        #expect(values("rotation") == [.number(0), .number(90)])
        #expect(values("visibleCenter")[0] == centers[0])
        #expect(OrigamiMapViewTests.same(values("visibleCenter")[1].pointValue, centers[1].pointValue), "a centered pinch keeps the middle")
        let after = drawn()
        try #require(after.map(\.count) == [2, 2])
        #expect(after[0].map(\.origin) == before[0].map(\.origin))
        // The middle pin stays; the picture pin, centered on its coordinate, is a quarter turn clockwise.
        let offset = before[1][1].origin.x + 32 - 150
        #expect(offset > 1)
        #expect(abs(after[1][0].origin.x - 135) < 1e-6 && abs(after[1][0].origin.y - 70) < 1e-6)
        #expect(abs(after[1][1].origin.x + 32 - 150) < 1e-6 && abs(after[1][1].origin.y + 32 - 100 - offset) < 1e-6)
        #expect(after.joined().allSatisfy { $0.rotation == 0 && $0.children.allSatisfy { $0.rotation == 0 } })
    }

    @Test func pinsTurnWithTheMapAndFollowItAcrossTheAntimeridianUnderTheFinger() throws {
        let east = Point2(x: 10, y: -179.98)
        let map = make(.array([Self.pin("east", east.x, east.y, ["title": .text("East")])]),
                       map: ["center": .point(Point2(x: 10, y: 179.995))])
        let pan = try #require(map.document.graph.nodes.first { $0.kind == PatchKind.pan && $0.layerID == map.layer }).id
        func region() -> (center: Point2, span: Point2, rotation: Double) {
            (map.out("visibleCenter").pointValue, map.out("visibleSpan").pointValue, map.out("rotation").numberValue)
        }
        /// The marker's point, its bottom middle, is on the pin's coordinate, and it stays upright.
        func expectPin(sourceLocation: SourceLocation = #_sourceLocation) throws {
            let (center, span, rotation) = region()
            let pin = try #require(map.drawn().first, sourceLocation: sourceLocation)
            let expected = OrigamiMapViewTests.point(of: east, center: center, span: span, rotation: rotation)
            #expect(abs(pin.origin.x + 15 - expected.x) < 1e-6 && abs(pin.origin.y + 30 - expected.y) < 1e-6,
                    sourceLocation: sourceLocation)
            #expect(pin.rotation == 0 && pin.children.allSatisfy { $0.rotation == 0 }, sourceLocation: sourceLocation)
        }
        try #require(map.ids() == ["east"])
        try expectPin()
        let start = region().center
        map.runtime.send(.pinchBegan(Self.corner + Point2(x: 150, y: 100)))
        map.runtime.tick(dt: frame)
        map.runtime.send(.pinchChanged(scale: 1, rotation: 95))
        map.runtime.tick(dt: frame)
        map.runtime.send(.pinchEnded)
        #expect(map.runtime.settle(within: 2))
        #expect(abs(region().rotation - 95) < 1e-9 && OrigamiMapViewTests.same(region().center, start))
        try #require(map.ids() == ["east"])
        try expectPin()

        // Dragged up, the turned map moves east under the finger, across the 180th meridian.
        let from = Self.corner + Point2(x: 150, y: 160)
        map.runtime.send(.touchBegan(id: 0, from))
        map.runtime.tick(dt: frame)
        var held: Point2?
        for step in 1...12 {
            let finger = from + Point2(x: 0, y: -10 * Double(step))
            map.runtime.send(.touchChanged(id: 0, finger))
            map.runtime.tick(dt: frame)
            guard map.runtime.outputValue(PortRef(node: pan, port: "panning"))?.boolValue == true else { continue }
            let (center, span, rotation) = region()
            let under = OrigamiMapViewTests.coordinate(at: finger - Self.corner, center: center, span: span, rotation: rotation)
            if let held { #expect(OrigamiMapViewTests.same(under, held), "step \(step)") } else { held = under }
            #expect((-180...180).contains(center.y))
            try expectPin()
        }
        #expect(held != nil)
        #expect(region().center.y < 0, "the middle is east of the 180th meridian")
        // Held still before lifting, so it doesn't coast, then a tap on the pin selects it.
        let last = from + Point2(x: 0, y: -120)
        for _ in 0..<20 {
            map.runtime.send(.touchChanged(id: 0, last))
            map.runtime.tick(dt: frame)
        }
        map.runtime.send(.touchEnded(id: 0, last))
        #expect(map.runtime.settle(within: 5))
        try expectPin()
        map.tap(at: try #require(map.middle(of: "east")))
        #expect(map.flags("selected") == [true] && map.flags("showsCallout") == [true])
        #expect(abs(region().rotation - 95) < 1e-9)
    }

    @Test func annotationLoopRepeatsTheMapAndShorterSetsWrap() throws {
        var map = make(.array([]))
        let first = Value.array([Self.pin("first", Self.center.x, Self.center.y)])
        let other = Value.array([Self.pin("second", Self.center.x, Self.center.y),
                                 Self.pin("third", Self.center.x, Self.center.y)])
        let sets = map.document.graph.add(PatchNode(kind: "loopOverArray",
            inputs: ["array": .array([first, other])], valueType: .json))
        map.document.graph.connect(from: .init(node: sets, port: "value"), to: .init(node: map.pins, port: "annotations"))
        map.runtime.update(document: map.document)
        for _ in 0..<4 { map.runtime.tick(dt: frame) }
        func counts() -> [Int] {
            map.runtime.resolved.children.filter { $0.id == map.layer }.map { $0.children.filter { $0.name == "Pin" }.count }
        }
        #expect(counts() == [1, 2])
        let view = try #require(map.document.graph.viewNode(layer: map.layer))
        let positions = map.document.graph.add(PatchNode(kind: "loopBuilder",
            inputs: ["value0": .number(20), "value1": .number(270), "value2": .number(520)], valueType: .number, inputCount: 3))
        map.document.graph.connect(from: .init(node: positions, port: "loop"), to: .init(node: view.id, port: "y"))
        map.runtime.update(document: map.document)
        for _ in 0..<4 { map.runtime.tick(dt: frame) }
        #expect(counts() == [1, 2, 1])
        #expect(map.ids() == ["first", "second", "third", "first"])
    }

    @Test func annotationsAreScopedEvenAcrossEmptyMapsAndEdits() throws {
        var map = make(.array([]))
        let first = Value.array([Self.pin("same", Self.center.x, Self.center.y)])
        let last = Value.array([Self.pin("same", 0, 0, ["image": .text("last.png")]), Self.pin("other", 0, 0)])
        let sets = map.document.graph.add(PatchNode(kind: "loopOverArray",
            inputs: ["array": .array([first, .array([]), last])], valueType: .json))
        let centers = map.document.graph.add(PatchNode(kind: "loopBuilder",
            inputs: ["value0": .point(Self.center), "value1": .point(Self.center), "value2": .point(.zero)],
            valueType: .point, inputCount: 3))
        map.document.graph.connect(from: .init(node: sets, port: "value"), to: .init(node: map.pins, port: "annotations"))
        map.document.graph.connect(from: .init(node: centers, port: "loop"), to: .init(node: map.patch, port: "center"))
        let runtime = Runtime(document: try Document.decode(from: map.document.encoded()))
        for _ in 0..<4 { runtime.tick(dt: frame) }
        func drawn() -> [[ResolvedLayer]] {
            runtime.resolved.children.filter { $0.id == map.layer }.map { $0.children.filter { $0.name == "Pin" } }
        }
        let before = drawn()
        try #require(before.map(\.count) == [1, 0, 2])
        #expect(before[2][0].children.first?.value(.image) == .text("last.png"))
        #expect(abs(before[2][1].origin.x - 135) < 1e-6)
        let many = Value.array((0..<110).map { Self.pin("pin\($0)", Self.center.x, Self.center.y) })
        map.document.graph.update(sets) { $0.inputs["array"] = .array([.array([]), many, last]) }
        runtime.update(document: map.document)
        runtime.tick(dt: frame)
        let after = drawn()
        try #require(after.map(\.count) == [0, OrigamiMapPins.mostPins, 2])
        #expect(after[2][0].children.first?.value(.image) == .text("last.png"))
        let ids = runtime.outputValues(.init(node: map.pins, port: "id")).map(\.textValue)
        #expect(Array(ids.suffix(3)) == ["pin99", "same", "other"])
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
