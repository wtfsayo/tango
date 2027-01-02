import Foundation
import Testing
@testable import PaperEditor

extension AgentServerTests {
    @Test func reopenedPadDistinguishesSingleDoubleAndHeldTouches() throws {
        let mcp = try authored([
            ["op": "add_view", "kind": "view", "name": "Pad", "ref": "pad",
             "properties": ["x": 80, "y": 120, "width": 100, "height": 100]],
            ["op": "add_patch", "kind": "origamiDoubleTap", "view": "pad", "name": "Tap count",
             "inputs": ["delay": 0.125]],
            ["op": "add_patch", "kind": "origamiLongPress", "view": "pad", "name": "Hold", "ref": "hold"],
            ["op": "set_inputs", "patch": "hold", "inputs": ["delay": 0.15]],
        ])
        let tap = ["do": "tap", "view": "Pad"]
        let pair: [[String: Any]] = [tap, ["do": "wait", "seconds": 0.05], tap]
        let hold: [[String: Any]] = [["do": "down", "view": "Pad"], ["do": "wait", "seconds": 0.25], ["do": "up"]]
        func trace(_ port: String, _ steps: [[String: Any]]) throws -> [Bool] {
            let values = try readings(mcp, patch: port == "held" ? "Hold" : "Tap count", port: port, steps: steps, frames: 14)
            return try #require(values as? [Bool])
        }
        #expect(try trace("singleTap", [tap]).count(where: { $0 }) == 1)
        #expect(try !trace("doubleTap", [tap]).contains(true))
        #expect(try trace("doubleTap", pair).count(where: { $0 }) == 1)
        #expect(try !trace("singleTap", pair).contains(true))
        #expect(try !trace("held", pair).contains(true))
        let held = try trace("held", hold)
        #expect(held.first == false && held.contains(true) && held.last == false)
    }

    @Test func reopenedPeekPopRequiresCrossingEachThresholdAndOnlyPopLatches() throws {
        let mcp = try authored([
            ["op": "add_view", "kind": "view", "name": "Card", "ref": "card",
             "properties": ["x": 80, "y": 120, "width": 100, "height": 100]],
            ["op": "add_patch", "kind": "origamiPeekPop", "view": "card", "name": "Preview",
             "inputs": ["peekForce": 2, "popForce": 4]],
        ])
        let steps: [[String: Any]] = [
            ["do": "down", "view": "Card"], ["do": "force", "value": 2], ["do": "force", "value": 3],
            ["do": "force", "value": 4], ["do": "force", "value": 5], ["do": "up"],
        ]
        let peek = try readings(mcp, patch: "Preview", port: "peeking", steps: steps, frames: 2)
        let pop = try readings(mcp, patch: "Preview", port: "popped", steps: steps, frames: 2)
        #expect((peek as? [Bool])?.prefix(5) == [false, false, true, true, true])
        #expect((pop as? [Bool])?.prefix(5) == [false, false, false, false, true])
        #expect(peek.last as? Bool == false)
        #expect(pop.last as? Bool == true)
    }

    @Test(arguments: ["Swipe X", "Swipe Y", "None"])
    func reopenedPopSwitchFollowsOnlyTheSelectedSwipe(_ gesture: String) throws {
        let mcp = try authored([
            ["op": "add_view", "kind": "view", "name": "Handle", "ref": "handle",
             "properties": ["x": 130, "y": 200, "width": 100, "height": 100]],
            ["op": "add_patch", "kind": "origamiPopSwitch", "view": "handle", "gesture_ref": "axis",
             "name": "Latch", "inputs": ["start": 0, "end": 100]],
            ["op": "set_inputs", "patch": "axis", "inputs": ["value": gesture]],
        ])
        for axis in ["Swipe X", "Swipe Y"] {
            let by = axis == "Swipe X" ? ["x": 80, "y": 0] : ["x": 0, "y": 80]
            let drag: [[String: Any]] = [["do": "drag", "view": "Handle", "by": by, "seconds": 0.1]]
            let values = try readings(mcp, patch: "Latch", port: "on", steps: drag, frames: 3)
            #expect(values.first as? Bool == false)
            #expect(values.last as? Bool == (gesture == axis))
        }
    }

    @Test(arguments: [true, false])
    func reopenedClearHitAreaTargetsOnlyItsEnabledBounds(_ enabled: Bool) throws {
        let mcp = try authored([
            ["op": "add_patch", "kind": "origamiHitArea", "ref": "area", "view_ref": "target",
             "inputs": ["position": [100, 120], "size": [80, 60], "setupMode": false, "enable": enabled]],
            ["op": "add_patch", "kind": "interaction", "view": "target", "name": "Hotspot"],
        ])
        for x in [175, 185] {
            let tap: [[String: Any]] = [["do": "tap", "at": ["x": x, "y": 150]]]
            let values = try readings(mcp, patch: "Hotspot", port: "tap", steps: tap, frames: 2)
            let pulses = try #require(values as? [Bool])
            #expect(pulses.contains(true) == (enabled && x == 175))
        }
    }
}
