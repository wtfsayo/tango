import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@Suite struct ReplayControllerTests {
    private func stimulus(_ frame: Int, _ snapshot: [String: Any]) -> [String: Any] {
        ["frame": frame, "controller": snapshot]
    }

    private func watch(_ graph: Graph, _ ports: [(NodeID, String)], frames: Int = 3,
                       stimuli: [[String: Any]]) throws -> [[Value]] {
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(graph: graph)))
        let result = try InteractionReplay.run("watch_values", input: [
            "ports": ports.map { ["node": $0.0.uuidString, "port": $0.1] },
            "frames": frames, "stimuli": stimuli,
        ], store: store, other: nil)
        let samples = try #require(result["samples"] as? [[String: Any]])
        let decoder = JSONDecoder()
        return try samples.map { sample in
            let reports = try #require(sample["ports"] as? [[String: Any]])
            return try reports.map { report -> Value in
                let rows = try #require(report["values"] as? [[String: Any]])
                let row = try #require(rows.first)
                // Saved Value pulses always decode as off. Replay reports the live edge separately.
                if row["type"] as? String == "pulse" { return .pulse(try #require(row["value"] as? Bool)) }
                return try decoder.decode(Value.self, from: JSONSerialization.data(withJSONObject: row))
            }
        }
    }

    @Test func snapshotsReplaceOneControllerAndDisconnectResetsIt() throws {
        var graph = Graph()
        let first = graph.add(PatchNode(kind: "gameController", inputs: ["enabled": .bool(true)]))
        let last = graph.add(PatchNode(kind: "gameController", inputs: ["enabled": .bool(true), "index": .number(3)]))
        let disabled = graph.add(PatchNode(kind: "gameController"))
        let samples = try watch(graph, [(first, "connected"), (first, "name"), (first, "a"), (first, "leftX"),
                                        (first, "options"), (last, "rightTrigger"), (last, "leftShoulder"),
                                        (disabled, "connected"), (disabled, "options")], stimuli: [
            stimulus(0, ["name": "Arc", "a": true, "leftX": -1, "options": true]),
            stimulus(0, ["index": 3, "rightTrigger": 0.75, "leftShoulder": true]),
            stimulus(1, ["a": true, "options": true]),
            stimulus(1, ["leftX": 0.5]),
            stimulus(2, ["connected": false, "a": true, "options": true]),
        ])
        let expected: [[Value]] = [
            [.bool(true), .text("Arc"), .bool(true), .number(-1), .pulse(true), .number(0.75), .bool(true), .bool(false), .pulse(false)],
            [.bool(true), .text(""), .bool(false), .number(0.5), .pulse(false), .number(0.75), .bool(true), .bool(false), .pulse(false)],
            [.bool(false), .text(""), .bool(false), .number(0), .pulse(false), .number(0.75), .bool(true), .bool(false), .pulse(false)],
        ]
        #expect(samples == expected)
    }

    @Test func motionAndTouchpadPersistButOptionsPulsesOnlyOnce() throws {
        var graph = Graph()
        let pad = graph.add(PatchNode(kind: "gameController", inputs: ["enabled": .bool(true)]))
        let touches = [["point": ["x": -1.0, "y": 0.25]], ["point": ["x": 0.5, "y": -0.75]]]
        let samples = try watch(graph, [(pad, "acceleration"), (pad, "rotationRate"), (pad, "touchpad"), (pad, "options")], stimuli: [
            stimulus(0, ["acceleration": [-2.5, 0, 1], "rotationRate": [0, 2, -3],
                         "touchpad": ["pressed": true, "touches": touches] as [String: Any], "options": true]),
            stimulus(2, ["connected": false]),
        ])
        let touchpad: Value = .object(["pressed": .bool(true), "touches": .array([
            .object(["point": .object(["x": .number(-1), "y": .number(0.25)])]),
            .object(["point": .object(["x": .number(0.5), "y": .number(-0.75)])]),
        ])])
        let motion: [Value] = [.array([.number(-2.5), .number(0), .number(1)]),
                               .array([.number(0), .number(2), .number(-3)]), touchpad]
        let zero: Value = .array([.number(0), .number(0), .number(0)])
        #expect(samples == [motion + [.pulse(true)], motion + [.pulse(false)],
                            [zero, zero, .object(["pressed": .bool(false), "touches": .array([])]), .pulse(false)]])
    }

    @Test func subscriptionsFollowCabledIndexAndEnableWithoutStaleValuesOrPulses() throws {
        var graph = Graph()
        let selector = graph.add(PatchNode(kind: "gameController", inputs: ["enabled": .bool(true), "index": .number(3)]))
        let changing = graph.add(PatchNode(kind: "gameController", inputs: ["enabled": .bool(true)]))
        let gated = graph.add(PatchNode(kind: "gameController"))
        graph.connect(from: PortRef(node: selector, port: "leftTrigger"), to: PortRef(node: changing, port: "index"))
        graph.connect(from: PortRef(node: selector, port: "a"), to: PortRef(node: gated, port: "enabled"))
        let samples = try watch(graph, [(changing, "connected"), (changing, "b"), (gated, "b"), (gated, "options")], stimuli: [
            stimulus(0, ["b": true, "options": true]),
            stimulus(1, ["index": 3, "a": true, "leftTrigger": 1]),
        ])
        #expect(samples == [
            [.bool(true), .bool(true), .bool(false), .pulse(false)],
            [.bool(false), .bool(false), .bool(false), .pulse(false)],
            [.bool(false), .bool(false), .bool(true), .pulse(false)],
        ])
    }

    @Test func rejectsWrongTypesUnknownKeysAndOutOfRangeReadings() throws {
        var graph = Graph()
        let pad = graph.add(PatchNode(kind: "gameController", inputs: ["enabled": .bool(true)]))
        let touch = ["point": ["x": 0.5, "y": 1.0]]
        let invalid: [[String: Any]] = [
            ["index": -1], ["index": 4], ["index": 0.5], ["index": true], ["connected": 1], ["a": 0],
            ["options": "true"], ["leftY": false], ["rightX": 1.01], ["dpadY": -1.01], ["leftTrigger": -0.1],
            ["rightTrigger": 1.1], ["name": String(repeating: "x", count: 129)], ["unknown": true],
            ["acceleration": [1, 2]], ["rotationRate": [1, true, 3] as [Any]], ["acceleration": [0, Double.infinity, 0]],
            ["touchpad": ["pressed": 1]], ["touchpad": ["touches": [touch, touch, touch]]],
            ["touchpad": ["touches": [["point": ["x": 2, "y": 0]]]]], ["touchpad": ["pressed": false, "extra": true]],
            ["touchpad": ["touches": [["point": ["x": 0, "y": 1, "z": 2]]]]],
        ]
        for payload in invalid {
            #expect(throws: AssistantToolbox.Problem.self) {
                try watch(graph, [(pad, "connected")], stimuli: [stimulus(0, payload)])
            }
        }
    }
}
