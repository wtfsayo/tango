import Foundation
import Testing
@testable import PaperEditor

extension AgentServerTests {
    private func animatedCard(_ kind: String, inputs: [String: Double]) throws -> Authored {
        try authored([
            ["op": "add_view", "kind": "view", "name": "Card", "ref": "card",
             "properties": ["x": 40, "y": 120, "width": 180, "height": 100]],
            ["op": "add_patch", "kind": "interaction", "view": "card", "ref": "press"],
            ["op": "add_patch", "kind": "if", "type": "number", "ref": "target",
             "inputs": ["then": 160, "else": 40]],
            ["op": "add_patch", "kind": kind, "type": "number", "name": "Slide", "ref": "slide", "inputs": inputs],
            ["op": "connect", "from": "press", "output": "down", "to": "target", "input": "condition"],
            ["op": "connect", "from": "target", "output": "value", "to": "slide", "input": "value"],
            ["op": "connect", "from": "slide", "output": "value", "to": "card", "input": "x"],
            // Measure the card after layout, not just the animator's requested position.
            ["op": "add_patch", "kind": "subtract", "name": "Travel", "ref": "travel", "inputs": ["b": 40]],
            ["op": "connect", "from": "card", "output": "frameX", "to": "travel", "input": "a"],
        ])
    }

    private var shortPress: [[String: Any]] {
        [["do": "down", "view": "Card"], ["do": "wait", "seconds": 0.05], ["do": "up"]]
    }

    @Test func reopenedAnimatedCardClassicReversesFromItsCurrentPosition() throws {
        let mcp = try animatedCard("origamiClassicAnimation", inputs: ["duration": 0.2, "curve": 0])
        defer { withExtendedLifetime(mcp.store) {} }
        let travel = try #require(try readings(mcp, patch: "Travel", port: "result", steps: shortPress, frames: 16) as? [Double])
        // Three elapsed frames cover a quarter of the 120-point slide. The return
        // takes the full duration again, this time covering just those 30 points.
        let peak = try #require(travel.max())
        #expect(abs(peak - 30) < 0.001)
        let turn = try #require(travel.lastIndex(of: peak))
        let halfwayHome = try #require(travel.dropFirst(turn + 6).first)
        #expect(abs(halfwayHome - 15) < 0.001)
        #expect(travel.first == 0 && travel.last == 0)

        let graph = try report(mcp.server, "get_document")
        let patches = try #require(graph["patches"] as? [[String: Any]])
        func id(_ title: String) throws -> String {
            try #require(patches.first { $0["title"] as? String == title }?["id"] as? String)
        }
        let variant = try report(mcp.server, "create_variation", ["title": "Slower slide"])
        let slower = try #require(variant["variation"] as? String)
        let edit: [[String: Any]] = [["op": "set_inputs", "patch": try id("Slide"), "inputs": ["duration": 0.4]]]
        _ = try report(mcp.server, "edit_document", ["variation": slower, "operations": edit])
        let comparison = try report(mcp.server, "compare_motion", [
            "steps": shortPress, "frames": 28, "ports": [["node": try id("Travel"), "port": "result"]], "other": slower,
        ])
        func speeds(_ side: String) throws -> (outward: Double, returning: Double) {
            let trace = try #require(comparison[side] as? [String: Any])
            let metric = try #require((trace["motion"] as? [[String: Any]])?.first)
            let velocity = try #require(metric["velocity"] as? [Double])
            return (try #require(velocity.max()), try #require(velocity.min()))
        }
        let original = try speeds("first"), slow = try speeds("second")
        // Twice the duration halves outward speed and travel before release,
        // so the shorter return at the slower timing takes a quarter of the speed.
        #expect(abs(original.outward - 600) < 0.01)
        #expect(abs(slow.outward - 300) < 0.01)
        #expect(abs(original.returning + 150) < 0.01)
        #expect(abs(slow.returning + 37.5) < 0.01)
    }

    @Test func reopenedAnimatedCardFluidSpringCarriesMomentumAcrossRelease() throws {
        let mcp = try animatedCard("origamiFluidSpring", inputs: ["response": 0.4, "damping": 1])
        let travel = try #require(try readings(mcp, patch: "Travel", port: "result", steps: shortPress, frames: 100) as? [Double])
        // Down plus three held ticks. Frame X reports that last held position one tick later.
        let release = try #require(travel.dropFirst(4).first)
        let peak = try #require(travel.max())
        #expect(release > 0 && peak < 120)
        #expect(peak > release + 3)
        let turn = try #require(travel.firstIndex(of: peak))
        let returning = travel[turn...]
        #expect(zip(returning, returning.dropFirst()).allSatisfy { $0 >= $1 })
        #expect(returning.contains { $0 > 0 && $0 < release / 2 })
        #expect(travel.last == 0)
    }
}
