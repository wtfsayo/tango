import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct OrigamiTapAuthoringTests {
    private let card = Layer(name: "Card", kind: .view, properties: [
        .anchor: .point(.zero), .position: .point(.zero), .size: .size(Size2(width: 160, height: 160)),
    ])
    private let inside = Point2(x: 80, y: 80)
    // Binary fractions let us land exactly on each threshold.
    private let frame = 1.0 / 64

    private func makeStore() -> DocumentStore {
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .size: .size(Size2(width: 375, height: 667)),
        ], children: [card])
        return DocumentStore(package: DocumentPackage(document: PaperModel.Document(screen: screen)))
    }

    private func step(_ runtime: Runtime, _ event: InputEvent) {
        runtime.send(event)
        runtime.tick(dt: frame)
    }

    @Test func reopenedTapSequenceWaitsForTheLastFallingEdge() throws {
        let store = makeStore()
        let taps = try #require(store.addTouchSignal(.tapSequence, for: card.id))
        store.setLiteral(.number(0.125), node: taps.output, port: "delay")
        let runtime = Runtime(document: try PaperModel.Document.decode(from: store.document.encoded()))
        runtime.tick(dt: 0)
        func expectTaps(single: Bool = false, repeated: Bool = false) {
            #expect(runtime.outputValue(.init(node: taps.output, port: "singleTap")) == .pulse(single))
            #expect(runtime.outputValue(.init(node: taps.output, port: "doubleTap")) == .pulse(repeated))
        }
        for count in 1...3 {
            for index in 0..<count {
                step(runtime, .touchDown(inside))
                step(runtime, .touchUp(inside))
                expectTaps()
                runtime.tick(dt: frame) // Tap falls; the delay starts here, not on release.
                expectTaps()
                if index + 1 < count { runtime.tick(dt: 4 * frame) }
            }
            runtime.tick(dt: frame) // The preceding tap’s deadline must not fire.
            expectTaps()
            runtime.tick(dt: 6 * frame)
            expectTaps()
            runtime.tick(dt: frame)
            expectTaps(single: count == 1, repeated: count > 1)
            runtime.tick(dt: frame)
            expectTaps()
        }
    }

    @Test func movingOutAndBackCancelsTapButKeepsDownForTheHold() throws {
        let store = makeStore()
        let taps = try #require(store.addTouchSignal(.tapSequence, for: card.id))
        let hold = try #require(store.addTouchSignal(.delayedHold, for: card.id))
        store.setLiteral(.number(0), node: taps.output, port: "delay")
        store.setLiteral(.number(0.125), node: hold.output, port: "delay")
        let runtime = Runtime(document: try PaperModel.Document.decode(from: store.document.encoded()))
        let held = PortRef(node: hold.output, port: "held")
        let single = PortRef(node: taps.output, port: "singleTap")
        runtime.tick(dt: 0)
        let outside = Point2(x: 250, y: 250)
        step(runtime, .touchDown(outside))
        runtime.tick(dt: 8 * frame)
        #expect(runtime.outputValue(held) == .bool(false))
        step(runtime, .touchUp(outside))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(single) == .pulse(false))

        step(runtime, .touchDown(inside))
        step(runtime, .touchMoved(Point2(x: 86, y: 80)))
        step(runtime, .touchMoved(inside))
        runtime.tick(dt: 5 * frame)
        #expect(runtime.outputValue(held) == .bool(false))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(held) == .bool(true))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(held) == .bool(true))
        step(runtime, .touchUp(inside))
        #expect(runtime.outputValue(held) == .bool(false))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(single) == .pulse(false))

        // Exactly four points still qualifies. Releasing before the hold threshold cancels it.
        step(runtime, .touchDown(inside))
        let edge = Point2(x: 84, y: 80)
        step(runtime, .touchMoved(edge))
        step(runtime, .touchUp(edge))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(single) == .pulse(true))
        runtime.tick(dt: 8 * frame)
        #expect(runtime.outputValue(held) == .bool(false))
    }

    @Test func nestedViewRefsSurviveFailedOperationsWithoutOrphanListeners() throws {
        let store = DocumentStore()
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_view", "kind": "view", "ref": "group"],
            ["op": "add_view", "kind": "view", "ref": "card", "parent": "group"],
            ["op": "add_patch", "kind": "origamiDoubleTap", "view": "card", "ref": "taps", "interaction_ref": "group"],
            ["op": "add_patch", "kind": "origamiLongPress", "view": "card", "ref": "hold", "interaction_ref": "press", "inputs": ["unknown": 1]],
            ["op": "add_patch", "kind": "origamiDoubleTap", "view": "card", "ref": "taps", "interaction_ref": "touch", "inputs": ["delay": 0.125]],
            ["op": "add_patch", "kind": "origamiLongPress", "view": "card", "ref": "hold", "interaction_ref": "press"],
            ["op": "set_inputs", "patch": "hold", "inputs": ["delay": 0.25]],
            ["op": "set_inputs", "patch": "press", "inputs": ["enabled": false]],
            ["op": "set_inputs", "patch": "touch", "inputs": ["enabled": false]],
        ] as [[String: Any]]])
        let reply = try #require(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
        let errors = try #require(reply["errors"] as? [[String: Any]], "\(result.text)")
        #expect(errors.compactMap { $0["index"] as? Int } == [2, 3], "\(result.text)")
        let refs = try #require(reply["created"] as? [String: String])
        let document = try PaperModel.Document.decode(from: store.document.encoded())
        let nested = try #require(document.screen.children.first?.children.first)
        let graph = document.graph
        #expect(graph.nodes.filter { $0.kind == PatchKind.interaction }.count == 2)
        func patch(_ ref: String) throws -> PatchNode {
            try #require(graph.nodes.first { AssistantToolbox.short($0.id) == refs[ref] })
        }
        for (ref, helper, port, delay) in [("taps", "touch", "tap", 0.125), ("hold", "press", "down", 0.25)] {
            let output = try patch(ref), interaction = try patch(helper)
            #expect(graph.nodes.filter { $0.kind == output.kind }.count == 1)
            #expect(output.inputs["delay"] == .number(delay))
            #expect(interaction.layerID == nested.id)
            #expect(interaction.inputs["enabled"] == .bool(false))
            #expect(graph.connection(into: .init(node: output.id, port: port))?.from == .init(node: interaction.id, port: port))
        }
    }
}
