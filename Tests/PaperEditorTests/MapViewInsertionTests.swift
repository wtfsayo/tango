import AppKit
import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// A Map View added from the Patch Library or by an agent's add_patch comes with its map, as
/// an imported one does (`OrigamiMapView.attach`): an editable view holding the map, its
/// gestures and every cable, in one undo step, asking for no location, and it runs, survives
/// reopening, and stays independent of another map.
@MainActor
@Suite struct MapViewInsertionTests {
    private let frame = 1.0 / 60.0

    private func makeStore() -> (DocumentStore, UndoManager) {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        return (store, undo)
    }

    private func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    /// The map view the Map View patch drives: the view its Width comes from.
    private func mapLayer(of patch: NodeID, in document: PaperModel.Document) -> Layer? {
        guard let cable = document.graph.connection(into: PortRef(node: patch, port: "width")),
              let view = document.graph.node(cable.from.node), view.kind == PatchKind.view,
              let layer = view.layerID else { return nil }
        return document.layer(layer)
    }

    private func requests(_ runtime: Runtime) -> [OrigamiMapViewRequest] {
        runtime.takeEffects().compactMap { effect in
            if case let .origamiMapView(request) = effect { return request }
            return nil
        }
    }

    @Test func aMapViewFromTheLibraryComesWiredAndEditableInOneUndoStep() throws {
        let (store, undo) = makeStore()
        let before = store.fullDocument
        var id: NodeID!
        step(undo) { id = store.addPatch(OrigamiMapView.kind, at: Point2(x: 240, y: 120)) }
        let document = store.document
        let patch = try #require(document.graph.node(id))
        #expect(patch.kind == OrigamiMapView.kind && patch.position == Point2(x: 240, y: 120))
        #expect(store.selectedNodes == [id])
        #expect(store.levelGraph.nodes.contains { $0.id == id }, "the patch shows where it was added")
        #expect(patch.inputs["identity"] == .text(id.uuidString))
        #expect(patch.inputs["useDeviceLocation"] == .bool(false))
        #expect(patch.inputs["scaleUnits"] == .number(OrigamiGraph.mapScaleUnits(.current)))

        let map = try #require(mapLayer(of: id, in: document))
        #expect(document.screen.children.map(\.id) == [map.id])
        #expect(map.name == "Map View" && map.kind == .view && map.value(.clips) == .bool(true))
        #expect(map.value(.size) == .size(Size2(width: 300, height: 300)))
        #expect(map.children.map(\.name) == ["Map", "Map (Loading)", "Pin", "User Location", "Scale", "Compass"])
        #expect(document.graph.connection(into: PortRef(node: document.graph.viewNode(layer: map.id)!.id,
                                                      port: LayerProperty.visible.rawValue))?.from
                == PortRef(node: id, port: "visible"))
        for (kind, port) in [(PatchKind.pan, "panning"), (PatchKind.pinch, "pinching"), (PatchKind.tap, "doubleTap")] {
            let cable = try #require(document.graph.connection(into: PortRef(node: id, port: port)))
            let source = try #require(document.graph.node(cable.from.node))
            #expect(source.kind == kind && source.layerID == map.id)
        }
        // The helpers bound to no view are kept inside the map; those bound to one go with it.
        let pins = try #require(document.graph.nodes.first { $0.kind == OrigamiMapPins.kind })
        let free = document.graph.nodes.filter { $0.id != id && $0.layerID == nil }
        #expect(free.count == 5 && free.contains { $0.id == pins.id })
        #expect(free.allSatisfy { $0.home == map.id })
        #expect(!store.levelGraph.nodes.contains { $0.id == pins.id })

        // Its pins and ports stay editable, one undo step each.
        step(undo) { store.setLiteral(.bool(true), node: id, port: "showScale") }
        #expect(store.document.graph.node(id)?.inputs["showScale"] == .bool(true))
        undo.undo()

        undo.undo()
        #expect(store.fullDocument == before)
        undo.redo()
        #expect(store.document.graph.node(id)?.kind == OrigamiMapView.kind)
        #expect(mapLayer(of: id, in: store.document)?.id == map.id)
    }

    @Test func anAddedMapPansZoomsShowsPinsAndSurvivesReopening() throws {
        let (store, undo) = makeStore()
        var id: NodeID!
        step(undo) { id = store.addPatch(OrigamiMapView.kind) }
        let pins = try #require(store.document.graph.nodes.first { $0.kind == OrigamiMapPins.kind })
        let pin = Value.object(["id": .text("here"), "latitude": .number(OrigamiMapView.defaultCenter.x),
                                "longitude": .number(OrigamiMapView.defaultCenter.y)])
        step(undo) { store.setLiteral(.array([pin]), node: pins.id, port: "annotations") }
        let map = try #require(mapLayer(of: id, in: store.document))

        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(reopened.graph.connections.count == store.document.graph.connections.count)
        let runtime = Runtime(document: reopened, registry: store.runtimeRegistry)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        func out(_ port: String) -> Value? { runtime.outputValue(PortRef(node: id, port: port)) }
        #expect(!runtime.capabilities.contains(.location), "a new map reads no location")
        #expect(out("locatingUser") == .bool(false))
        let center = try #require(out("visibleCenter")?.pointValue)
        #expect(abs(center.x - OrigamiMapView.defaultCenter.x) < 1e-9 && abs(center.y - OrigamiMapView.defaultCenter.y) < 1e-9)
        let asked = requests(runtime)
        #expect(asked.count == 1 && asked.first?.size == Size2(width: 300, height: 300))
        #expect(runtime.outputValues(PortRef(node: pins.id, port: "id")).map(\.textValue) == ["here"])
        #expect(runtime.resolved.find(map.id)?.children.contains { $0.name == "Pin" } == true)

        let drawn = try #require(runtime.resolved.find(map.id))
        let middle = Point2(x: drawn.origin.x + 150, y: drawn.origin.y + 150)
        // Scrolling pans it.
        runtime.send(.scrollWheel(dx: 0, dy: 12, at: middle))
        runtime.tick(dt: frame)
        let scrolled = try #require(out("visibleCenter")?.pointValue)
        #expect(scrolled.x > center.x && out("regionChanged") == .pulse(true))
        runtime.tick(dt: frame)

        // A pinch about the middle zooms in.
        let span = try #require(out("visibleSpan")?.pointValue)
        runtime.send(.pinchBegan(middle))
        runtime.tick(dt: frame)
        runtime.send(.pinchChanged(scale: 2, rotation: 0))
        runtime.tick(dt: frame)
        runtime.send(.pinchEnded)
        runtime.tick(dt: frame)
        let zoomed = try #require(out("visibleSpan")?.pointValue)
        #expect(zoomed.x < span.x * 0.75 && out("rotation") == .number(0))
        _ = runtime.settle(within: 2)

        // A drag pans it too.
        let start = try #require(out("visibleCenter")?.pointValue)
        runtime.send(.touchBegan(id: 0, middle))
        runtime.tick(dt: frame)
        for step in 1...20 {
            runtime.send(.touchChanged(id: 0, Point2(x: middle.x, y: middle.y + Double(step) * 4)))
            runtime.tick(dt: frame)
        }
        runtime.send(.touchEnded(id: 0, Point2(x: middle.x, y: middle.y + 80)))
        runtime.tick(dt: frame)
        let dragged = try #require(out("visibleCenter")?.pointValue)
        #expect(dragged.x > start.x)
    }

    @Test func twoAddedMapsAreIndependent() throws {
        let (store, undo) = makeStore()
        var first: NodeID!, second: NodeID!
        step(undo) { first = store.addPatch(OrigamiMapView.kind) }
        step(undo) { second = store.addPatch(OrigamiMapView.kind) }
        let a = try #require(mapLayer(of: first, in: store.document)), b = try #require(mapLayer(of: second, in: store.document))
        #expect(a.id != b.id && [a.name, b.name] == ["Map View", "Map View 2"])
        // Side by side rather than one over the other, so a scroll reaches one of them.
        step(undo) {
            store.apply("Move") { document in
                _ = document.screen.update(b.id) { layer in layer.set(.position, .point(Point2(x: 45, y: 540))) }
            }
        }
        let document = store.document
        #expect(document.graph.node(first)?.inputs["identity"] != document.graph.node(second)?.inputs["identity"])
        #expect(document.graph.nodes.filter { $0.kind == OrigamiMapPins.kind }.count == 2)
        #expect(Set(document.graph.nodes.filter { $0.kind == PatchKind.pan }.compactMap(\.layerID)) == [a.id, b.id])
        // No helper is shared: every cable into one map's patch comes from its own parts.
        for (patch, layer) in [(first!, a), (second!, b)] {
            let sources = document.graph.connections.filter { $0.to.node == patch }.compactMap { document.graph.node($0.from.node) }
            #expect(!sources.isEmpty && sources.allSatisfy { node in
                node.home == layer.id || node.layerID.map { $0 == layer.id || layer.find($0) != nil } == true
            })
        }

        let runtime = Runtime(document: document, registry: store.runtimeRegistry)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        let asked = requests(runtime)
        #expect(asked.count == 2 && Set(asked.map(\.map)).count == 2)
        func center(_ id: NodeID) -> Point2? { runtime.outputValue(PortRef(node: id, port: "visibleCenter"))?.pointValue }
        let before = (try #require(center(first)), try #require(center(second)))
        // A scroll over the second moves only the second.
        let drawn = try #require(runtime.resolved.find(b.id))
        runtime.send(.scrollWheel(dx: 0, dy: 12, at: Point2(x: drawn.origin.x + 150, y: drawn.origin.y + 150)))
        runtime.tick(dt: frame)
        #expect(center(first) == before.0)
        #expect(try #require(center(second)).x > before.1.x)
    }

    @Test func aMapViewGoesInsideTheOpenContainer() throws {
        let (store, undo) = makeStore()
        var container: LayerID!
        step(undo) { container = store.addLayer(.view, frame: CGRect(x: 20, y: 40, width: 200, height: 150)) }
        store.open(container)
        var id: NodeID!
        step(undo) { id = store.addPatch(OrigamiMapView.kind) }
        let document = store.document
        let map = try #require(mapLayer(of: id, in: document))
        #expect(document.layer(container)?.children.map(\.id) == [map.id])
        // No larger than what it is in.
        #expect(map.value(.size) == .size(Size2(width: 200, height: 150)))
        #expect(map.value(.position) == .point(.zero))
        #expect(store.levelGraph.nodes.contains { $0.id == id })
        #expect(store.levelGraph.nodes.contains { $0.kind == PatchKind.view && $0.layerID == map.id })
        #expect(document.graph.nodes.filter { $0.kind == OrigamiMapPins.kind }.allSatisfy { $0.home == map.id })

        let runtime = Runtime(document: document, registry: store.runtimeRegistry)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        #expect(requests(runtime).first?.size == Size2(width: 200, height: 150))

        undo.undo()
        #expect(store.document.graph.node(id) == nil && store.document.layer(map.id) == nil)
        #expect(store.document.layer(container)?.children.isEmpty == true)
    }

    @Test func anAgentsAddPatchBuildsTheSameMapAndKeepsItsPatchEditable() throws {
        let store = DocumentStore()
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_patch", "kind": OrigamiMapView.kind, "ref": "map", "view_ref": "surface"],
            ["op": "set_properties", "view": "surface", "properties": ["opacity": 0.75]],
            ["op": "set_inputs", "patch": "map", "inputs": ["showScale": true]],
            ["op": "add_view", "kind": "ellipse", "ref": "dot"],
            ["op": "connect", "from": "map", "output": "loading", "to": "dot", "input": "visible"],
        ] as [[String: Any]]])
        let answer = try #require(try JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
        #expect((answer["errors"] as? [[String: Any]] ?? []).isEmpty, "\(result.text)")
        let made = try #require((answer["created"] as? [String: String])?["map"])
        let patch = try #require(store.document.graph.nodes.first { AssistantToolbox.short($0.id) == made })
        #expect(patch.kind == OrigamiMapView.kind && patch.inputs["showScale"] == .bool(true))
        #expect(patch.inputs["useDeviceLocation"] == .bool(false))
        let map = try #require(mapLayer(of: patch.id, in: store.document))
        #expect(map.value(.opacity) == .number(0.75))
        #expect(map.children.map(\.name).contains("Compass"))
        #expect(store.document.graph.connection(into: PortRef(node: patch.id, port: "panning")) != nil)
        let dot = try #require(store.document.screen.children.first { $0.kind == .ellipse })
        let dotView = try #require(store.document.graph.viewNode(layer: dot.id))
        #expect(store.document.graph.connection(into: PortRef(node: dotView.id, port: LayerProperty.visible.rawValue))?.from
                == PortRef(node: patch.id, port: "loading"))
        #expect(store.levelGraph.nodes.contains { $0.id == patch.id })
    }
}
