import Foundation
import PaperModel
import PaperEngine

nonisolated extension OrigamiGraph {
    // ScrollPatch.h: the same port names drive binding, geometry and cable routing.
    static func scrollPortName(_ tag: UInt64) -> String? {
        switch tag {
        case 1: "Enable"
        case 100: "Content Layer"
        case 1000: "X"
        case 1001: "Y"
        case 1010: "Scroll X"
        case 1011: "Scroll Y"
        case 1020: "Page X"
        case 1021: "Page Y"
        case 1050: "Settings"
        default: nil
        }
    }

    func handlesScroll(_ source: SourcePatch) -> Bool {
        source.prototype == "builtin.layer.scroll.settings" || source.prototype == "origami.DragSettings"
            || source.prototype == "com.facebook.jonathanhammond.jonhammondsystem.Scrollaway2"
    }

    mutating func prepareScroll() throws {
        for id in patchOrder {
            guard let source = patches[id], handlesScroll(source) else { continue }
            let scroll = source.prototype == "builtin.layer.scroll.settings"
            let scrollaway = source.prototype == "com.facebook.jonathanhammond.jonhammondsystem.Scrollaway2"
            var node = PatchNode(kind: scroll ? "origamiScrollSettings" : scrollaway ? "origamiScrollaway" : "origamiDragSettings",
                                 position: source.position ?? .zero, name: source.name)
            let names: [String: String] = scroll ? [
                "Content Size": "contentSize", "Direction Locking": "directionLocking",
                "Page Size": "pageSize", "Page Padding": "pagePadding", "Jump Style X": "jumpStyleX",
                "Jump to X": "jumpX", "Jump Position X": "jumpPositionX", "Jump Style Y": "jumpStyleY",
                "Jump to Y": "jumpY", "Jump Position Y": "jumpPositionY", "Deceleration Rate": "deceleration",
            ] : scrollaway ? ["Scroll Position": "position", "Scrollaway Offset": "offset",
                               "Bottom Bound": "bottom", "Top Bound": "top"]
                : ["Clip": "clip", "Min": "min", "Max": "max", "Momentum": "momentum", "Momentum Friction": "friction"]
            let native = PatchRegistry.standard.ports(for: node)
            for input in source.inputs {
                guard let key = names[input.name], let port = native.input(key) else { continue }
                ports[id, default: [:]][input.id] = key
                if let value = values[input.id] ?? input.defaultValue, let converted = value.coerced(to: port.type) {
                    node.inputs[key] = converted
                }
            }
            for output in source.outputs { ports[id, default: [:]][output.id] = scrollaway ? "progress" : "settings" }
            nodes[id] = node
        }
    }

    mutating func connectScroll(screen: Layer, cables: inout [Connection]) throws {
        var parents: [LayerID: LayerID] = [:]
        func visit(_ layer: Layer) {
            for child in layer.children { parents[child.id] = layer.id; visit(child) }
        }
        visit(screen)
        let viewNodes = layerViews()
        for id in patchOrder {
            guard let source = patches[id], let node = nodes[id] else { continue }
            if source.prototype == "origami.Drag" {
                var drag = PatchNode(kind: "origamiDragPosition", position: node.position, name: source.name)
                let names = ["Enable": "enabled", "Start": "start", "Reset": "reset", "Settings": "settings"]
                let native = PatchRegistry.standard.ports(for: drag)
                for input in source.inputs {
                    guard let key = names[input.name], let port = native.input(key) else { continue }
                    routedInputs[id, default: [:]][input.id] = .init(node: drag.id, port: key)
                    if let value = values[input.id] ?? input.defaultValue, let converted = value.coerced(to: port.type) {
                        drag.inputs[key] = converted
                    }
                }
                // Origami types the Drag patch's Translation and Velocity outputs as
                // DIMENSION_VEC2 (width, height), and its Drag Position patch reports them
                // as sizes, so downstream wiring reaches the same destination directly.
                for output in source.outputs {
                    let port: String
                    switch output.name {
                    case "Position": port = "position"
                    case "Translation": port = "translation"
                    case "Velocity": port = "velocity"
                    default: continue
                    }
                    routedOutputs[id, default: [:]][output.id] = .init(node: drag.id, port: port)
                }
                for (from, to) in [("down", "down"), ("drag", "translation"), ("velocity", "velocity")] {
                    cables.append(Connection(from: .init(node: node.id, port: from), to: .init(node: drag.id, port: to)))
                }
                generated.append(drag)
            } else if source.builtin == 7502 {
                var updated = node
                let names = ["Enable": "enabled", "Scroll X": "modeX", "Scroll Y": "modeY", "Settings": "settings"]
                for input in source.inputs {
                    guard let key = names[input.name] else { continue }
                    ports[id, default: [:]][input.id] = key
                    if let value = values[input.id] ?? input.defaultValue { updated.inputs[key] = value }
                }
                for output in source.outputs {
                    switch output.name {
                    case "X": ports[id, default: [:]][output.id] = "offsetX"
                    case "Y": ports[id, default: [:]][output.id] = "offsetY"
                    case "Page X": ports[id, default: [:]][output.id] = "pageX"
                    case "Page Y": ports[id, default: [:]][output.id] = "pageY"
                    default: break
                    }
                }
                nodes[id] = updated
                // A cabled Content Layer is measured, with its parent, from the layer it names
                // each frame; the sizes of the layer the file stores would be the wrong ones.
                if let contentInput = source.inputs.first(where: { $0.name == "Content Layer" }),
                   !connections.contains(where: { $0.2 == id && $0.3 == contentInput.id }),
                   let target = targets[contentInput.id], let content = layers[target],
                   let parent = parents[content.id], let viewport = viewNodes[parent] {
                    for (from, to) in [("frameWidth", "viewportWidth"), ("frameHeight", "viewportHeight")] {
                        cables.append(Connection(from: .init(node: viewport, port: from), to: .init(node: node.id, port: to)))
                    }
                    if let contentNode = viewNodes[content.id] {
                        for (from, to) in [("frameWidth", "contentWidth"), ("frameHeight", "contentHeight")] {
                            cables.append(Connection(from: .init(node: contentNode, port: from), to: .init(node: node.id, port: to)))
                        }
                    }
                }
            }
        }
    }
}
