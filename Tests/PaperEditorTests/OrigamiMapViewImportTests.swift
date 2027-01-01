import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Map View layer (MapViewLayerPatch, builtin 7029, builtin.layer.mapView): the
/// layer stays an editable view, its map ports and outputs reach the `origamiMapView`
/// patch beside it, its Annotations the `origamiMapPins` patch (image references becoming
/// the document's pictures), it survives saving and reopening, and what Tango's map can't
/// do is named.
@MainActor
@Suite struct OrigamiMapViewImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    /// MapViewLayerPatch's ports with their `LayerPorts` tags and the patch's output tags.
    private static func mapPatch() -> OrigamiGraph.SourcePatch {
        .init(builtin: 7029, prototype: "builtin.layer.mapView", name: "Stores", inputs: [
            Port(id: 11, name: "Enable", defaultValue: .bool(true), type: 5, tag: 1),
            Port(id: 12, name: "Position", defaultValue: .point(.zero), type: 2, tag: 2),
            Port(id: 13, name: "Size", defaultValue: .size(.init(width: 300, height: 300)), type: 17, tag: 3),
            Port(id: 14, name: "Map Center", defaultValue: .point(OrigamiMapView.defaultCenter), type: 1, subtype: 14, tag: 12000),
            Port(id: 15, name: "Map Span", defaultValue: .point(OrigamiMapView.defaultSpan), type: 1, subtype: 15, tag: 12001),
            Port(id: 16, name: "Annotations", defaultValue: .array([]), type: 13, tag: 12004),
            Port(id: 17, name: "Map Style", defaultValue: .number(0), type: 6, subtype: 2, tag: 12005),
            Port(id: 18, name: "Show POI", defaultValue: .bool(true), type: 5, tag: 12002),
            Port(id: 19, name: "Show Scale", defaultValue: .bool(false), type: 5, tag: 12006),
            Port(id: 20, name: "Show Compass", defaultValue: .bool(true), type: 5, tag: 12007),
            Port(id: 21, name: "User Location", defaultValue: .number(0), type: 6, subtype: 2, tag: 12008),
            Port(id: 22, name: "Appearance", defaultValue: .number(0), type: 6, subtype: 2, tag: 12003),
        ], outputs: [
            Port(id: 31, name: "Loading", type: 5, tag: 2001),
            Port(id: 32, name: "Region Changed", type: 5, subtype: 1, tag: 2002),
            Port(id: 33, name: "Visible Map Center", type: 1, subtype: 14, tag: 2003),
            Port(id: 34, name: "Visible Map Span", type: 1, subtype: 15, tag: 2004),
            Port(id: 35, name: "Locating User", type: 5, tag: 2005),
            Port(id: 36, name: "User Location Available", type: 5, tag: 2006),
            Port(id: 37, name: "User Location", type: 1, subtype: 14, tag: 2007),
        ])
    }

    private func imported(values: [UInt64: Value], data: Data = Data(), patch: OrigamiGraph.SourcePatch? = nil,
                          prepare: (inout OrigamiGraph) -> Void = { _ in },
                          pictures: [UInt64: OrigamiImageResource] = [:]) throws -> (OrigamiGraph, PaperModel.Document) {
        var graph = OrigamiGraph(data: data, assets: [:])
        graph.patches = [1: patch ?? Self.mapPatch()]
        graph.patchOrder = [1]
        graph.values = values
        prepare(&graph)
        try graph.createNodes()
        var cables: [Connection] = []
        try graph.prepareMapViews(cables: &cables, pictures: pictures)
        let layer = try #require(graph.layers[1])
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(.init(width: 390, height: 844))],
                           children: [layer])
        var patches = Graph(nodes: Array(graph.nodes.values) + graph.generated, connections: cables)
        patches.origamiFeedback = true
        return (graph, PaperModel.Document(screen: screen, graph: patches))
    }

    @Test func mapPortsReachTheMapPatchAndSurviveReopening() throws {
        let (graph, document) = try imported(values: [
            13: .size(.init(width: 320, height: 240)), 14: .point(.init(x: 37.7749, y: -122.4194)),
            15: .point(.init(x: 0.05, y: 0.05)), 17: .number(1), 18: .bool(false), 20: .bool(false), 22: .number(2),
        ])
        let layer = try #require(graph.layers[1])
        #expect(layer.kind == .view && layer.value(.clips) == .bool(true))
        #expect(layer.children.map(\.name) == ["Map", "Map (Loading)", "Pin"])
        #expect(layer.children.prefix(2).allSatisfy { $0.kind == .image && $0.value(.contentMode) == .text("Stretch") })
        #expect(layer.children.last?.children.map(\.name) == ["Marker", "Pin Image"])
        let patch = try #require(graph.generated.first { $0.kind == OrigamiMapView.kind })
        #expect(patch.inputs["center"] == .point(.init(x: 37.7749, y: -122.4194)))
        #expect(patch.inputs["style"] == .number(1) && patch.inputs["showPOI"] == .bool(false) && patch.inputs["appearance"] == .number(2))
        for (port, name) in [(11 as UInt64, "enable"), (14, "center"), (15, "span"), (17, "style"), (18, "showPOI"), (22, "appearance")] {
            #expect(graph.routedInputs[1]?[port] == PortRef(node: patch.id, port: name))
        }
        for (port, name) in [(31 as UInt64, "loading"), (32, "regionChanged"), (33, "visibleCenter"), (34, "visibleSpan"),
                             (35, "locatingUser"), (36, "userLocationAvailable"), (37, "userLocation")] {
            #expect(graph.routedOutputs[1]?[port] == PortRef(node: patch.id, port: name))
        }
        #expect(!graph.warnings.contains { $0.contains("was not imported") || $0.contains("approximated") }, "\(graph.warnings)")
        #expect(graph.warnings.contains { $0.contains("Rotating, tilting") })
        #expect(!graph.warnings.contains { $0.contains("doesn’t show") }, "\(graph.warnings)")

        let reopened = try PaperModel.Document.decode(from: document.encoded())
        let runtime = Runtime(document: reopened)
        for _ in 0..<4 { runtime.tick(dt: 1 / 60) }
        let center = try #require(runtime.outputValue(PortRef(node: patch.id, port: "visibleCenter"))?.pointValue)
        #expect(abs(center.x - 37.7749) < 1e-9 && abs(center.y - -122.4194) < 1e-9)
        let requests = runtime.takeEffects().compactMap { effect -> OrigamiMapViewRequest? in
            if case let .origamiMapView(request) = effect { return request }
            return nil
        }
        #expect(requests.count == 1)
        #expect(requests.first?.style == 1 && requests.first?.showsPointsOfInterest == false && requests.first?.appearance == 2)
        #expect(requests.first?.size == Size2(width: 320, height: 240))

        // A pan on the reopened view moves the region and pulses Region Changed.
        let drawn = try #require(runtime.resolved.find(layer.id))
        let start = Point2(x: drawn.origin.x + 160, y: drawn.origin.y + 120)
        runtime.send(.touchBegan(id: 0, start))
        runtime.tick(dt: 1 / 60)
        var pulses = 0
        for step in 1...20 {
            runtime.send(.touchChanged(id: 0, Point2(x: start.x, y: start.y + Double(step) * 4)))
            runtime.tick(dt: 1 / 60)
            if runtime.outputValue(PortRef(node: patch.id, port: "regionChanged"))?.pulseValue == true { pulses += 1 }
        }
        let panned = try #require(runtime.outputValue(PortRef(node: patch.id, port: "visibleCenter"))?.pointValue)
        #expect(pulses > 0 && panned.x > center.x && abs(panned.y - center.y) < 1e-9)
    }

    @Test func unsupportedMapFeaturesAreNamed() throws {
        let pins = Value.array([.object(["id": .text("a"), "latitude": .number(1), "longitude": .number(2)])])
        let (graph, _) = try imported(values: [16: pins, 19: .bool(true), 21: .number(2)])
        let warning = try #require(graph.warnings.first { $0.contains("doesn’t show") })
        #expect(!warning.contains("Annotations") && warning.contains("Show Scale") && warning.contains("User Location"))
        #expect(graph.warnings.contains { $0.contains("draws its pins (Annotations) itself") && $0.contains("at most 100 pins") })
        #expect(!graph.warnings.contains { $0.contains("was not imported") }, "\(graph.warnings)")
        let patch = try #require(graph.generated.first { $0.kind == OrigamiMapPins.kind })
        #expect(patch.inputs["annotations"] == pins)
        #expect(graph.routedInputs[1]?[16] == PortRef(node: patch.id, port: "annotations"))
    }

    /// An `UnstructuredF` (schemas/unstructured.fbs), with the RESOURCE_REFERENCE an image
    /// becomes in JSON: a `ResourceReferenceF` of `type` (IMAGE when nil) and `id`.
    indirect enum Constant {
        case float(Double), int(Int64), id(UInt64), string(String)
        case resource(type: UInt64?, id: UInt64)
        case map([(String, Constant)]), array([Constant])
    }

    static func write(_ b: inout OrigamiFixture.Builder, _ constant: Constant) -> Int {
        func scalar(_ type: UInt64, _ slot: Int, _ bits: UInt64, _ width: Int) -> Int {
            let t = b.table(8, [0, slot])
            b.number(b.slot(t, 0), type, 1)
            b.number(b.slot(t, slot), bits, width)
            return t
        }
        switch constant {
        case let .float(value): return scalar(3, 3, value.bitPattern, 8)
        case let .int(value): return scalar(4, 4, UInt64(bitPattern: value), 8)
        case let .id(value): return scalar(5, 4, value, 8)
        case let .string(text):
            let t = b.table(8, [0, 5])
            b.number(b.slot(t, 0), 6, 1)
            let s = b.string(text)
            b.link(b.slot(t, 5), s)
            return t
        case let .resource(type, id):
            let t = b.table(8, [0, 6])
            b.number(b.slot(t, 0), 7, 1)
            let r = b.table(2, (type == nil ? [] : [0]) + [1])
            if let type { b.number(b.slot(r, 0), type, 1) }
            b.number(b.slot(r, 1), id, 8)
            b.link(b.slot(t, 6), r)
            return t
        case let .map(entries):
            let t = b.table(8, [0, 1])
            b.number(b.slot(t, 0), 1, 1)
            let vector = b.vector(entries.count)
            b.link(b.slot(t, 1), vector)
            for (index, (key, value)) in entries.enumerated() {
                let entry = b.table(2, [0, 1])
                b.link(vector + 4 + index * 4, entry)
                let s = b.string(key)
                b.link(b.slot(entry, 0), s)
                let v = write(&b, value)
                b.link(b.slot(entry, 1), v)
            }
            return t
        case let .array(items):
            let t = b.table(8, [0, 2])
            b.number(b.slot(t, 0), 2, 1)
            let array = b.table(1, [0])
            b.link(b.slot(t, 2), array)
            let vector = b.vector(items.count)
            b.link(b.slot(array, 0), vector)
            for (index, item) in items.enumerated() {
                let v = write(&b, item)
                b.link(vector + 4 + index * 4, v)
            }
            return t
        }
    }

    @Test func storedAnnotationsKeepTheirPicturesAndNameWhatDiffersFromOrigami() throws {
        func pin(_ id: Constant, latitude: Constant = .float(36.4585911), _ extra: [(String, Constant)] = []) -> Constant {
            .map([("id", id), ("latitude", latitude), ("longitude", .int(-93))] + extra)
        }
        var b = OrigamiFixture.Builder()
        let value = b.table(11, [0, 10])
        b.number(b.slot(value, 0), 13, 1)
        let inner = Self.write(&b, .array([
            pin(.string("photo"), [("image", .resource(type: nil, id: 42)), ("title", .string("Photo"))]),
            pin(.string("gone"), [("image", .resource(type: nil, id: 43))]),
            pin(.string("video"), [("image", .resource(type: 9, id: 42))]),
            pin(.string("none"), [("image", .resource(type: nil, id: 0))]),
            pin(.string("named"), [("image", .string("42.png"))]),
            pin(.id(7)),
            pin(.string("infinite"), latitude: .float(.infinity)),
            pin(.string("photo")),
            pin(.string("plain")),
        ]))
        b.link(b.slot(value, 10), inner)
        var patch = Self.mapPatch()
        patch.inputs[5] = Port(id: 16, name: "Annotations", defaultValue: nil, defaultTable: value, type: 13, tag: 12004)
        let (graph, document) = try imported(
            values: [13: .size(.init(width: 300, height: 200)), 14: .point(.init(x: 36.4585911, y: -93))],
            data: b.data, patch: patch, prepare: { $0.resourceNames[42] = "42.png" },
            pictures: [42: OrigamiImageResource(type: 7, size: Size2(width: 256, height: 128), scale: 2, name: "pin.png"),
                       43: OrigamiImageResource(type: 7, size: Size2(width: 10, height: 10), scale: 1, name: "lost.png")])
        let pins = try #require(graph.generated.first { $0.kind == OrigamiMapPins.kind })
        let items = try #require(pins.inputs["annotations"]).arrayValue
        try #require(items.count == 9)
        func field(_ index: Int, _ key: String) -> Value? {
            if case let .object(fields) = items[index] { return fields[key] }
            return nil
        }
        #expect(field(0, "image") == .text("42.png") && field(0, "title") == .text("Photo"))
        #expect(field(1, "image") == nil && field(1, "id") == .text("gone"), "a picture that isn’t there leaves a marker")
        #expect(field(2, "image") == .object(["type": .number(9), "id": .text("42")]))
        #expect(field(3, "image") == .object(["type": .number(7), "id": .text("0")]))
        #expect(pins.inputs["pictures"] == .object(["42.png": .array([.number(256), .number(128), .number(2), .text("pin.png")])]))
        #expect(OrigamiMapAnnotation.parse(.array(items)).map(\.identifier) == ["photo", "gone", "named", "7", "infinite", "plain"])
        #expect(graph.warnings.contains { $0.contains("pictures of pins “gone”") })
        let differs = try #require(graph.warnings.first { $0.contains("that Origami skips") })
        #expect(differs.contains("“named”, “7”, “infinite”"))
        #expect(!graph.warnings.contains { $0.contains("that Origami shows") }, "\(graph.warnings)")

        // Saved and reopened, the pin with a picture shows it at most 64 points wide.
        let reopened = try PaperModel.Document.decode(from: document.encoded())
        let runtime = Runtime(document: reopened)
        for _ in 0..<4 { runtime.tick(dt: 1 / 60) }
        #expect(runtime.outputValues(PortRef(node: pins.id, port: "id")).map(\.textValue) == ["photo", "gone", "named", "7", "plain"])
        let layer = try #require(graph.layers[1])
        let drawn = runtime.resolved.find(layer.id)?.children.filter { $0.name == "Pin" } ?? []
        try #require(drawn.count == 5)
        #expect(drawn[0].size == Size2(width: 64, height: 32) && drawn[0].children.first?.value(.image) == .text("42.png"))
        #expect(drawn[1].children.map(\.name) == ["Marker"])
    }
}
