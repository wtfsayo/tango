import PaperEngine
import PaperModel

/// Origami's Pop Switch reads swipe distance from Global First Touch. Only Down
/// comes from the target Interaction. Two-finger modes ignore its Enable gate.
nonisolated enum PopSwitchWiring {
    static let gestures = ["None", "Swipe X", "Swipe Y", "Pinch Scale", "Pinch Rotate", "Pinch X", "Pinch Y"]
    static let outputOffset = Point2(x: 936, y: 408)

    // The selector, layer binding and cable importer all read the stock published names.
    static let inputNames: [UInt64: String] = [
        1: "Enable", 100: "Layer", 10: "Gesture", 11: "Start Value", 12: "End Value",
        13: "Flip", 14: "Turn On", 15: "Turn Off", 16: "Bounciness", 17: "Speed",
    ]
    static let outputNames: [UInt64: String] = [110: "Value", 111: "Progress", 112: "On / Off"]

    /// An import shares the global readers, but each switch keeps its own editable target.
    nonisolated struct Global {
        let axes: NodeID
        let twoFinger: NodeID

        init(at output: Point2, screen: LayerID? = nil, nodes: inout [PatchNode], cables: inout [Connection]) {
            let first = PatchNode(kind: "origamiSingleTouch", position: output - Point2(x: 936, y: 216))
            let split = PatchNode(kind: "splitPoint", position: output - Point2(x: 624, y: 216))
            let fingers = PatchNode(kind: "origamiTwoFinger", position: output - Point2(x: 624, y: 0), layerID: screen)
            nodes += [first, split, fingers]
            cables.append(.init(from: .init(node: first.id, port: "location"), to: .init(node: split.id, port: "point")))
            axes = split.id
            twoFinger = fingers.id
        }
    }

    static func attach(to output: PatchNode, global: Global, layer: LayerID?, gesture: Int, enabled: Value? = nil,
                       nodes: inout [PatchNode], cables: inout [Connection]) -> (interaction: NodeID, selector: NodeID) {
        let origin = output.position
        var touch = PatchNode(kind: PatchKind.interaction, position: origin + Point2(x: -624, y: 288), layerID: layer)
        touch.origamiInteraction = true
        touch.observesDescendantTouches = true
        touch.inputs["enabled"] = enabled
        var selector = PatchNode(kind: "origamiValueIndex", position: origin - Point2(x: 624, y: 408),
                                 name: "Gesture", inputs: ["value": .number(Double(gesture))])
        selector.origamiInputOptions = ["value": gestures]
        let drag = PatchNode(kind: "origamiOptionPicker", position: origin - Point2(x: 312, y: 360),
                             name: "Value Source", valueType: .number, inputCount: gestures.count)
        let hold = PatchNode(kind: "origamiOptionPicker", position: origin + Point2(x: -312, y: 72),
                             name: "Gesture Active", valueType: .bool, inputCount: gestures.count)
        nodes += [touch, selector, drag, hold]
        for picker in [drag, hold] {
            cables.append(.init(from: .init(node: selector.id, port: "value"), to: .init(node: picker.id, port: "option")))
        }
        // None leaves both pickers at their defaults.
        for (index, axis) in ["x", "y", "scale", "rotation", "x", "y"].enumerated() {
            let slot = "value\(index + 1)"
            let swipe = index < 2
            cables.append(.init(from: .init(node: swipe ? global.axes : global.twoFinger, port: axis),
                                to: .init(node: drag.id, port: slot)))
            cables.append(.init(from: .init(node: swipe ? touch.id : global.twoFinger, port: swipe ? "down" : "active"),
                                to: .init(node: hold.id, port: slot)))
        }
        cables.append(.init(from: .init(node: drag.id, port: "value"), to: .init(node: output.id, port: "drag")))
        cables.append(.init(from: .init(node: hold.id, port: "value"), to: .init(node: output.id, port: "hold")))
        return (touch.id, selector.id)
    }
}

extension DocumentStore {
    struct ViewPopSwitch {
        let view: NodeID
        let output: NodeID
        let selector: NodeID
        let interaction: NodeID
    }

    /// Touch → Pop Switch (spec 7.2). The author chooses what the output drives.
    @discardableResult
    func addPopSwitch(for layer: LayerID, gesture: Int = 1, select: Bool = true) -> ViewPopSwitch? {
        let current = document
        guard PopSwitchWiring.gestures.indices.contains(gesture), let view = current.graph.viewNode(layer: layer),
              let parent = current.screen.parent(of: layer) else { return nil }
        let home = parent.id == current.screen.id ? nil : parent.id
        let output = PatchNode(kind: "origamiPopSwitch", position: freeSpot(inLevel: home) + PopSwitchWiring.outputOffset)
        var nodes: [PatchNode] = [], cables: [Connection] = []
        // Global readers need no layer binding. Keep them beside the switch even in a nested level.
        let global = PopSwitchWiring.Global(at: output.position, nodes: &nodes, cables: &cables)
        let inputs = PopSwitchWiring.attach(to: output, global: global, layer: layer, gesture: gesture,
                                            nodes: &nodes, cables: &cables)
        nodes.append(output)
        apply("Add Pop Switch") { document in
            for var node in nodes {
                if node.layerID == nil { node.home = home }
                document.graph.add(node)
            }
            for cable in cables { document.graph.connect(from: cable.from, to: cable.to) }
        }
        if select {
            revealInGraph(output.id)
            selectedNodes = Set(nodes.lazy.map(\.id)).union([view.id])
        }
        return ViewPopSwitch(view: view.id, output: output.id, selector: inputs.selector, interaction: inputs.interaction)
    }
}
