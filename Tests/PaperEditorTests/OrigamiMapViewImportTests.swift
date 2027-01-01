import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Map View layer (MapViewLayerPatch, builtin 7029, builtin.layer.mapView): the
/// layer stays an editable view, its map ports and outputs reach the `origamiMapView`
/// patch beside it, it survives saving and reopening, and what Tango's map can't do is named.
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

    private func imported(values: [UInt64: Value]) throws -> (OrigamiGraph, PaperModel.Document) {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [1: Self.mapPatch()]
        graph.patchOrder = [1]
        graph.values = values
        try graph.createNodes()
        var cables: [Connection] = []
        graph.prepareMapViews(cables: &cables)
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
        #expect(layer.children.map(\.name) == ["Map", "Map (Loading)"])
        #expect(layer.children.allSatisfy { $0.kind == .image && $0.value(.contentMode) == .text("Stretch") })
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
        let (graph, _) = try imported(values: [
            16: .array([.object(["id": .text("a"), "latitude": .number(1), "longitude": .number(2)])]),
            19: .bool(true), 21: .number(2),
        ])
        let warning = try #require(graph.warnings.first { $0.contains("doesn’t show") })
        #expect(warning.contains("Annotations") && warning.contains("Show Scale") && warning.contains("User Location"))
        #expect(!graph.warnings.contains { $0.contains("was not imported") }, "\(graph.warnings)")
    }
}
