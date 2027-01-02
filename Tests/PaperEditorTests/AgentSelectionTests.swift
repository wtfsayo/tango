import Foundation
import Testing
@testable import PaperEditor

extension AgentServerTests {
    @Test func reopenedTabIndicatorFollowsTapsAndPrioritizesTheLowerOption() throws {
        let tabs = ["Day", "Week", "Month"]
        var operations: [[String: Any]] = [
            ["op": "add_view", "kind": "view", "name": "Indicator", "ref": "marker",
             "properties": ["y": 180, "width": 80, "height": 4]],
            ["op": "add_patch", "kind": "origamiOptionSwitch", "ref": "selection"],
            ["op": "add_patch", "kind": "origamiOptionPicker", "ref": "position", "type": "number",
             "inputs": ["value0": 30, "value1": 140, "value2": 250]],
            ["op": "connect", "from": "selection", "output": "option", "to": "position", "input": "option"],
            ["op": "connect", "from": "position", "output": "value", "to": "marker", "input": "x"],
            ["op": "add_view", "kind": "view", "name": "Both", "ref": "bothButton",
             "properties": ["x": 140, "y": 240, "width": 80, "height": 48]],
            ["op": "add_patch", "kind": "interaction", "view": "bothButton", "ref": "bothTap"],
        ]
        for (index, tab) in tabs.enumerated() {
            operations += [
                ["op": "add_view", "kind": "view", "name": tab, "ref": "tab\(index)",
                 "properties": ["x": 30 + 110 * index, "y": 120, "width": 80, "height": 48]],
                ["op": "add_patch", "kind": "interaction", "view": "tab\(index)", "ref": "tap\(index)"],
            ]
        }
        operations.append(["op": "connect", "from": "tap0", "output": "tap", "to": "selection", "input": "set0"])
        // One tap requests Month and Week in the same frame, in reverse priority order.
        for index in [2, 1] {
            operations += [
                ["op": "add_patch", "kind": "mergePulses", "ref": "request\(index)", "input_count": 2,
                 "name": "\(tabs[index]) request"],
                ["op": "connect", "from": "tap\(index)", "output": "tap", "to": "request\(index)", "input": "pulse0"],
                ["op": "connect", "from": "bothTap", "output": "tap", "to": "request\(index)", "input": "pulse1"],
                ["op": "connect", "from": "request\(index)", "output": "pulse", "to": "selection", "input": "set\(index)"],
            ]
        }
        let mcp = try authored(operations)
        defer { withExtendedLifetime(mcp.store) {} }
        let both = [["do": "tap", "view": "Both"]]
        let week = try readings(mcp, patch: "Week request", port: "pulse", steps: both, frames: 3)
        let month = try readings(mcp, patch: "Month request", port: "pulse", steps: both, frames: 3)
        let pulses = try #require(week as? [Bool])
        #expect(pulses.count(where: { $0 }) == 1)
        #expect(month as? [Bool] == pulses)
        var steps: [[String: Any]] = []
        for (target, expected) in [("Month", "Month"), ("Week", "Week"), ("Day", "Day"), ("Both", "Week"), ("Month", "Month")] {
            steps.append(["do": "tap", "view": target])
            let replay = try report(mcp.server, "gesture_trace", ["steps": steps, "frames": 3])
            let tree = try #require(replay["tree"] as? [[String: Any]])
            func x(_ name: String) throws -> Int {
                try #require(tree.first { $0["name"] as? String == name }?["x"] as? Int)
            }
            let expectedX = try x(expected)
            #expect(try x("Indicator") == expectedX, "After tapping \(target)")
        }
    }
}
