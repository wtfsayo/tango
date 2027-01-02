import Testing
@testable import PaperEditor

extension AgentServerTests {
    @Test func reopenedUnlockedScrollHidesAndRevealsTheBarOnReversal() throws {
        let mcp = try authored([
            ["op": "add_view", "kind": "view", "name": "Viewport", "ref": "port",
             "properties": ["x": 0, "y": 0, "width": 300, "height": 360]],
            ["op": "add_view", "kind": "view", "name": "Content", "parent": "port", "ref": "body",
             "properties": ["x": 0, "y": 0, "width": 800, "height": 960]],
            ["op": "add_patch", "kind": "scroll", "name": "Pan content", "view": "body", "ref": "pan",
             "settings_ref": "options", "inputs": ["modeX": "Free", "modeY": "Free"]],
            ["op": "set_inputs", "patch": "options", "inputs": ["directionLocking": false]],
            ["op": "add_patch", "kind": "origamiScrollaway", "name": "Bar visibility", "ref": "bar",
             "inside": "port", "inputs": ["offset": 30, "bottom": -600, "top": 0]],
            ["op": "connect", "from": "pan", "output": "offsetY", "to": "bar", "input": "position"],
        ])
        // With direction locking still on, the mostly horizontal stroke would leave the bar visible.
        let steps: [[String: Any]] = [
            ["do": "down", "at": ["x": 260, "y": 280]],
            ["do": "move", "to": ["x": 80, "y": 160], "seconds": 0.2],
            ["do": "move", "to": ["x": 80, "y": 250], "seconds": 0.15],
            ["do": "up"],
        ]
        let x = try #require(try readings(mcp, patch: "Pan content", port: "offsetX", steps: steps) as? [Double])
        #expect(x.contains { $0 < -100 })
        let bar = try #require(try readings(mcp, patch: "Bar visibility", port: "progress", steps: steps) as? [Double])
        #expect(bar.first == 1)
        #expect(bar.contains(0))
        #expect(bar.last == 1)
    }

    @Test func reopenedDragClipsBothAxesAndHoldsTheCornerAfterRelease() throws {
        let mcp = try authored([
            ["op": "add_view", "kind": "view", "name": "Card", "ref": "card",
             "properties": ["x": 80, "y": 150, "width": 80, "height": 80]],
            ["op": "add_patch", "kind": "origamiDragPosition", "name": "Card origin", "view": "card", "ref": "drag"],
            ["op": "add_patch", "kind": "origamiDragSettings", "ref": "limits",
             "inputs": ["clip": true, "min": ["x": 20, "y": 100], "max": ["x": 140, "y": 240]] as [String: Any]],
            ["op": "connect", "from": "limits", "output": "settings", "to": "drag", "input": "settings"],
        ])
        let steps: [[String: Any]] = [
            ["do": "drag", "view": "Card", "by": ["x": 150, "y": -120], "seconds": 0.2],
        ]
        let samples = try readings(mcp, patch: "Card origin", port: "position", steps: steps, frames: 2)
        let points = try #require(samples as? [[String: Double]])
        #expect(points.first == ["x": 80, "y": 150])
        #expect(points.allSatisfy { point in
            guard let x = point["x"], let y = point["y"] else { return false }
            return (80...140).contains(x) && (100...150).contains(y)
        })
        #expect(points.last == ["x": 140, "y": 100])
    }
}
