import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct OrigamiHitAreaTests {
    private let frame = 1.0 / 60

    private func reopen(_ document: PaperModel.Document) throws -> Runtime {
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: frame)
        return runtime
    }

    @Test func theViewAndBindingsUndoTogetherAndDuplicateIndependently() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let before = store.fullDocument
        undo.beginUndoGrouping()
        let patch = store.addPatch(OrigamiHitArea.kind, at: .init(x: 240, y: 120))
        undo.endUndoGrouping()
        let layer = try #require(store.document.graph.node(patch)?.layerID)
        #expect(store.selectedNodes == [patch])
        #expect(store.document.graph.node(patch)?.position == Point2(x: 240, y: 120))
        undo.undo()
        #expect(store.fullDocument == before)
        undo.redo()
        let original = try reopen(store.document)
        let rect = try #require(original.resolved.find(layer))
        #expect(rect.origin == .zero)
        #expect(rect.size == Size2(width: 50, height: 50))
        #expect(rect.value(.fill) == .color(.init(red: 0.803838, green: 0.237746, blue: 0.145987, alpha: 0.5)))
        undo.beginUndoGrouping()
        let copy = store.duplicateView(layer)
        undo.endUndoGrouping()
        let second = try #require(copy)
        let other = try #require(store.document.graph.nodes.first { $0.layerID == second && $0.kind == OrigamiHitArea.kind })
        undo.beginUndoGrouping()
        store.setLiteral(.point(.init(x: 90, y: 20)), node: other.id, port: "position")
        store.setLiteral(.bool(false), node: other.id, port: "setupMode")
        undo.endUndoGrouping()
        let runtime = try reopen(store.document)
        #expect(runtime.resolved.find(layer)?.origin == .zero)
        #expect(runtime.resolved.find(layer)?.value(.fill) == rect.value(.fill))
        #expect(runtime.resolved.find(second)?.origin == Point2(x: 90, y: 20))
        #expect(runtime.resolved.find(second)?.value(.fill) == .color(.clear))
    }

    @Test func clearAreaOnlyTakesTouchesWhenTargetedAndEnabled() throws {
        let store = DocumentStore()
        let back = store.addPatch(OrigamiHitArea.kind)
        let backLayer = try #require(store.document.graph.node(back)?.layerID)
        let behind = store.addInteraction(for: backLayer)
        let front = store.addPatch(OrigamiHitArea.kind)
        let frontLayer = try #require(store.document.graph.node(front)?.layerID)
        store.setLiteral(.bool(false), node: front, port: "setupMode")
        let point = Point2(x: 25, y: 25)
        func tap(_ runtime: Runtime, expected: NodeID, blocked: NodeID? = nil) {
            runtime.send(.touchDown(point))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(.init(node: expected, port: "down")) == .bool(true))
            runtime.send(.touchUp(point))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(.init(node: expected, port: "tap")) == .pulse(true))
            if let blocked { #expect(runtime.outputValue(.init(node: blocked, port: "tap")) == .pulse(false)) }
        }
        tap(try reopen(store.document), expected: behind)
        let target = store.addInteraction(for: frontLayer)
        let runtime = try reopen(store.document)
        tap(runtime, expected: target, blocked: behind)
        store.setLiteral(.bool(false), node: front, port: "enable")
        runtime.update(document: store.document)
        runtime.tick(dt: frame)
        #expect(runtime.resolved.find(frontLayer) == nil)
        tap(runtime, expected: behind, blocked: target)
    }

    @Test func agentInsidePlacesTheViewInTheRequestedLayout() throws {
        let store = DocumentStore()
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_view", "kind": "stack", "ref": "holder"],
            ["op": "add_patch", "kind": OrigamiHitArea.kind, "inside": "holder", "ref": "area", "view_ref": "target",
             "inputs": ["positionType": "Relative"]],
            ["op": "add_patch", "kind": "interaction", "view": "target", "ref": "touch"],
        ] as [[String: Any]]])
        let holder = try #require(store.document.screen.children.first, "\(result.text)")
        let area = try #require(holder.children.first, "\(result.text)")
        let patch = try #require(store.document.graph.nodes.first { $0.kind == OrigamiHitArea.kind })
        #expect(patch.layerID == area.id)
        #expect(store.document.graph.nodes.contains { $0.kind == "interaction" && $0.layerID == area.id })
        let relative = try reopen(store.document)
        #expect(relative.resolved.find(area.id)?.value(.absolute) == .bool(false))
        store.setLiteral(.number(1), node: patch.id, port: "positionType")
        store.setLiteral(.point(.init(x: 7, y: 11)), node: patch.id, port: "position")
        store.setLiteral(.point(.init(x: 1, y: 1)), node: patch.id, port: "anchor")
        let absolute = try reopen(store.document)
        let room = try #require(absolute.resolved.find(holder.id)?.size)
        #expect(absolute.resolved.find(area.id)?.origin == Point2(x: room.width - 43, y: room.height - 39))
    }

    @Test func aViewRefCannotShadowThePatchOrAnotherViewInTheBatch() throws {
        for ref in ["area", "holder", "screen"] {
            let store = DocumentStore()
            let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
                ["op": "add_view", "kind": "stack", "ref": "holder"],
                ["op": "add_patch", "kind": OrigamiHitArea.kind, "ref": "area", "view_ref": ref],
            ]])
            let reply = try #require(try JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
            let errors = try #require(reply["errors"] as? [[String: Any]])
            #expect(errors.compactMap { $0["index"] as? Int } == [1])
            #expect(!store.document.graph.nodes.contains { $0.kind == OrigamiHitArea.kind })
            #expect(store.document.screen.children.count == 1)
        }
    }

    @Test func aFailedInsertionLeavesTheViewRefAvailableForRetry() throws {
        let store = DocumentStore()
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_patch", "kind": OrigamiHitArea.kind, "ref": "bad", "view_ref": "target", "inputs": ["unknown": true]],
            ["op": "add_patch", "kind": OrigamiHitArea.kind, "ref": "good", "view_ref": "target"],
            ["op": "add_patch", "kind": "interaction", "view": "target"],
        ] as [[String: Any]]])
        let reply = try #require(try JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
        let made = try #require(reply["created"] as? [String: String])
        #expect(Set(made.keys) == ["good", "target"])
        let area = try #require(store.document.screen.children.first)
        #expect(made["target"] == AssistantToolbox.short(area.id))
        #expect(store.document.graph.nodes.contains { $0.kind == "interaction" && $0.layerID == area.id })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
    func matchesReopenedStockLayerWithPublishedDrivers() throws {
        let folder = try #require(try OrigamiFixture.stockFolders()["origami.HitArea"])
        let (source, imported) = try OrigamiFixture.stock(in: folder, drivingInputs: true)
        let published = try #require(source.rootPatches[42])
        #expect(published.outputs.isEmpty)
        let stockLayer = try #require(source.layers[42]?.id)
        let store = DocumentStore()
        let patch = store.addPatch(OrigamiHitArea.kind)
        let nativeLayer = try #require(store.document.graph.node(patch)?.layerID)
        let ports = ["enable", "position", "positionType", "size", "anchor", "setupMode"]
        var stock = imported
        func compare(enabled: Bool = true) throws {
            let expected = try reopen(stock), actual = try reopen(store.document)
            if !enabled {
                #expect(expected.resolved.find(stockLayer) == nil)
                #expect(actual.resolved.find(nativeLayer) == nil)
                return
            }
            let a = try #require(expected.resolved.find(stockLayer))
            let b = try #require(actual.resolved.find(nativeLayer))
            for property in [LayerProperty.position, .size, .anchor, .absolute, .fill] {
                #expect(a.value(property) == b.value(property), "\(property)")
            }
            for point in [Point2(x: 4, y: 4), Point2(x: 45, y: 32), Point2(x: 111, y: 33)] {
                #expect(expected.resolved.hitTest(point).contains(stockLayer) == actual.resolved.hitTest(point).contains(nativeLayer))
            }
        }
        try compare()
        func edit(_ index: Int, _ value: Value) throws {
            let driver = try #require(source.nodes[OrigamiFixture.stockDriver(index).patch])
            var input = value
            if index == 1 {
                let p = value.pointValue
                input = .array([.number(p.x), .number(p.y), .number(0)])
            }
            stock.graph.update(driver.id) { $0.inputs["value"] = input }
            store.setLiteral(value, node: patch, port: ports[index])
        }
        try edit(1, .point(.init(x: 35, y: 25)))
        try edit(2, .number(0))
        try edit(3, .size(.init(width: 70, height: 40)))
        try edit(5, .bool(false))
        try compare()
        try edit(4, .point(.init(x: 0.5, y: 1)))
        try compare()
        try edit(0, .bool(false))
        try compare(enabled: false)
    }
}
