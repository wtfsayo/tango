import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct ReplayDeviceTests {
    private func watch(_ nodes: [PatchNode], _ ports: [(PatchNode, String)], _ updates: [(Int, [String: Any])]) throws -> [[Value]] {
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(graph: Graph(nodes: nodes))))
        let stimuli: [[String: Any]] = updates.map { ["frame": $0.0, "device": $0.1] }
        let result = try InteractionReplay.run("watch_values", input: [
            "ports": ports.map { ["node": $0.0.id.uuidString, "port": $0.1] }, "frames": 3, "stimuli": stimuli,
        ], store: store, other: nil)
        let samples = try #require(result["samples"] as? [[String: Any]])
        return try samples.map { sample in
            let reports = try #require(sample["ports"] as? [[String: Any]])
            return try reports.map { report in
                let rows = try #require(report["values"] as? [[String: Any]])
                let row = try #require(rows.first)
                // Persisted Value pulses always decode as off; the live report carries the firing bit.
                if row["type"] as? String == "pulse" { return .pulse(try #require(row["value"] as? Bool)) }
                return try JSONDecoder().decode(Value.self, from: JSONSerialization.data(withJSONObject: row))
            }
        }
    }

    @Test func partialReadingsStayWithTheirSourceUntilUnavailable() throws {
        let phone = PatchNode(kind: "origamiMotion")
        let headphones = PatchNode(kind: "origamiMotion", inputs: ["hardware": .number(1)])
        let frames = try watch([phone, headphones], [
            (phone, "hasAcceleration"), (phone, "acceleration"), (phone, "hasRotationRate"), (phone, "rotationRate"),
            (headphones, "hasAcceleration"), (headphones, "acceleration"), (headphones, "hasRotationRate"),
        ], [
            (0, ["source": "device", "acceleration": [0, 0, 0], "rotationRate": [-1, 0.5, 2]]),
            (1, ["source": "headphones", "acceleration": [3, 4, 5]]),
            (2, ["rotationRate": [Double]()]),
        ])
        let zero: Value = .array([.number(0), .number(0), .number(0)])
        let rate: Value = .array([.number(-1), .number(0.5), .number(2)])
        let acceleration: Value = .array([.number(3), .number(4), .number(5)])
        #expect(frames == [
            [.bool(true), zero, .bool(true), rate, .bool(false), zero, .bool(false)],
            [.bool(true), zero, .bool(true), rate, .bool(true), acceleration, .bool(false)],
            [.bool(true), zero, .bool(false), zero, .bool(true), acceleration, .bool(false)],
        ])
    }

    @Test func buttonsPulseIndependentlyWhileOrientationPersists() throws {
        let info = PatchNode(kind: "origamiDeviceInfo"), browser = PatchNode(kind: "origamiBrowserButtons")
        let device = PatchNode(kind: OrigamiDeviceButtons.kind)
        let frames = try watch([info, browser, device], [
            (info, "orientation"), (browser, "back"), (browser, "forward"), (device, "back"),
        ], [
            (0, ["orientation": 270, "browserBack": true, "browserForward": false]),
            (1, ["browserForward": true, "deviceBack": true]),
        ])
        #expect(frames == [
            [.number(270), .pulse(true), .pulse(false), .pulse(false)],
            [.number(270), .pulse(false), .pulse(true), .pulse(true)],
            [.number(270), .pulse(false), .pulse(false), .pulse(false)],
        ])
    }

    @Test func trackpadPreservesHostValuesAndOrderUntilRelease() throws {
        let pad = PatchNode(kind: "origamiTrackpad")
        let contacts: [[String: Any]] = [0, 9_007_199_254_740_991].map { id in
            ["id": id, "point": ["x": 1, "y": -1], "force": 3.5, "button": "Left"]
        }
        let frames = try watch([pad], [(pad, "touches")], [
            (0, ["trackpad.touches": contacts]), (2, ["trackpad.touches": [Any]()]),
        ])
        let held = Value.array([9_007_199_254_740_991.0, 0].map { id in
            .object(["id": .number(id), "point": .object(["x": .number(1), "y": .number(-1)]),
                     "force": .number(3.5), "button": .text("Left")])
        })
        #expect(frames == [[held], [held], [.array([])]])
    }

    @Test func rejectsMalformedAndOutOfBoundsDeviceUpdates() throws {
        let node = PatchNode(kind: "origamiMotion")
        let contact: [String: Any] = ["id": 1, "point": ["x": 0, "y": 0], "force": 0, "button": "None"]
        var invalid: [[String: Any]] = [
            [:], ["source": "device"], ["source": "watch", "rotationRate": [1, 2, 3]],
            ["source": 1, "acceleration": [1, 2, 3]], ["acceleration": [1, 2]], ["rotationRate": [1, 2, 3, 4]],
            ["acceleration": [true, 0, 0] as [Any]], ["rotationRate": [0, Double.infinity, 0]],
            ["orientation": 45], ["orientation": false], ["browserBack": 1], ["deviceBack": "true"],
            ["browserForward": NSNull()], ["orientation": 90, "unknown": 1], ["trackpad.touches": [contact, contact]],
            ["trackpad.touches": (0...16).map { id in contact.merging(["id": id]) { _, new in new } }],
        ]
        let badFields: [[String: Any]] = [
            ["id": 0.5], ["id": -1], ["id": 9_007_199_254_740_992], ["force": -1], ["button": "Other"],
            ["point": ["x": 0, "y": 0.1]], ["point": ["x": 2, "y": -1]], ["point": ["x": 1, "y": 0, "z": 0]], ["extra": 1],
        ]
        for fields in badFields {
            invalid.append(["trackpad.touches": [contact.merging(fields) { _, new in new }]])
        }
        for payload in invalid {
            #expect(throws: AssistantToolbox.Problem.self) {
                _ = try watch([node], [(node, "acceleration")], [(0, payload)])
            }
        }
    }
}
