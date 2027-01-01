import Foundation
import PaperModel
import PaperEngine

nonisolated extension OrigamiGraph {
    func handlesSignals(_ source: SourcePatch) -> Bool {
        [1010, 1012, 1018, 4016, 4017, 4023, 5001, 5011, 5012, 5015].contains(source.builtin)
            || isDPadUnpack(source) || isSingleTouch(source)
            || source.prototype == "origami.DoubleTap" || source.prototype == "origami.LongPress"
    }

    private func isDPadUnpack(_ source: SourcePatch) -> Bool {
        source.name == "Unpack D-Pad" && source.inputs.contains { $0.name.lowercased() == "d-pad" }
            && Set(source.outputs.map { $0.name.lowercased() }).isSuperset(of: ["up", "down", "left", "right"])
    }

    private func isSingleTouch(_ source: SourcePatch) -> Bool {
        source.name == "Single Touch" && source.outputs.contains { $0.name == "Location" }
    }

    mutating func prepareSignals() throws {
        for id in patchOrder {
            guard let source = patches[id], handlesSignals(source) else { continue }
            let kind: String
            switch source.builtin {
            case 1010: kind = "origamiRound"
            case 1012: kind = "origamiArctangent"
            case 1018: kind = "origamiReverseProgress"
            case 4016: kind = "origamiCurve"
            case 4017: kind = "origamiRandom"
            case 4023: kind = "origamiPulseOnChange"
            case 5001: kind = "origamiMouse"
            case 5011: kind = OrigamiDeviceButtons.kind
            case 5012: kind = "gameController"
            case 5015: kind = "origamiMouseCursor"
            case 0 where source.prototype == "origami.DoubleTap": kind = "origamiDoubleTap"
            case 0 where source.prototype == "origami.LongPress": kind = "origamiLongPress"
            default: kind = isSingleTouch(source) ? "origamiSingleTouch" : "origamiUnpackDPad"
            }
            var node = PatchNode(kind: kind, position: source.position ?? .zero, name: source.name.isEmpty ? nil : source.name)
            if kind == "gameController" { node.inputs["enabled"] = .bool(true) }
            if kind == "origamiPulseOnChange", let input = source.inputs.first,
               let type = input.signalType ?? (values[input.id] ?? input.defaultValue)?.type,
               [.number, .bool, .text, .color, .point, .size, .array, .json].contains(type) {
                node.valueType = type
            }
            let inputNames: [String]
            let outputNames: [String]
            switch kind {
            case "origamiDoubleTap": inputNames = ["tap", "delay"]; outputNames = ["doubleTap", "singleTap"]
            case "origamiLongPress": inputNames = ["down", "delay"]; outputNames = ["held"]
            case "origamiRound": inputNames = ["value", "places"]; outputNames = ["rounded", "down", "up"]
            case "origamiArctangent": inputNames = ["y", "x"]; outputNames = ["angle"]
            case "origamiReverseProgress": inputNames = ["progress"]; outputNames = ["progress"]
            case "origamiCurve": inputNames = ["progress", "curve"]; outputNames = ["progress"]
            case "origamiRandom": inputNames = ["randomize", "start", "end"]; outputNames = ["value"]
            case "origamiPulseOnChange": inputNames = ["value"]; outputNames = ["changed"]
            case "origamiUnpackDPad": inputNames = ["dpad"]; outputNames = []
            case "origamiMouseCursor": inputNames = ["cursor", "image", "set", "size"]; outputNames = []
            default: inputNames = []; outputNames = []
            }
            var mapped: [UInt64: String] = [:]
            for (index, port) in source.inputs.enumerated() where index < inputNames.count {
                let key = inputNames[index]
                mapped[port.id] = key
                if let value = values[port.id] ?? port.defaultValue, key != "randomize", key != "set",
                   let type = PatchRegistry.standard.ports(for: node).input(key)?.type,
                   let converted = value.coerced(to: type) {
                    node.inputs[key] = converted
                }
            }
            for (index, port) in source.outputs.enumerated() where index < outputNames.count { mapped[port.id] = outputNames[index] }
            if kind == "origamiMouse" {
                // builtin.mouse's outputs by their tags (MousePatch.h), or by name.
                let tags: [UInt64: String] = [100: "left", 101: "right", 102: "middle", 200: "position", 300: "scrollVelocity"]
                let names = ["left": "left", "right": "right", "middle": "middle", "position": "position", "scroll velocity": "scrollVelocity"]
                for port in source.outputs {
                    if let output = tags[port.tag] ?? names[port.name.lowercased()] { mapped[port.id] = output }
                }
            }
            if kind == OrigamiDeviceButtons.kind {
                // DeviceButtonPatch.h: Back is tag 101.
                for port in source.outputs where port.tag == 101 || port.name.lowercased() == "back" { mapped[port.id] = "back" }
            }
            if kind == "origamiSingleTouch" {
                for port in source.outputs {
                    switch port.name.lowercased() {
                    case "location": mapped[port.id] = "location"
                    case "down": mapped[port.id] = "down"
                    default: break
                    }
                }
            }
            if kind == "origamiUnpackDPad" {
                for port in source.outputs {
                    let name = port.name.lowercased()
                    if ["up", "down", "left", "right"].contains(name) { mapped[port.id] = name }
                }
            }
            if kind == "gameController" {
                let direct = [
                    "connected": "connected", "a": "a", "b": "b", "x": "x", "y": "y",
                    "l1": "leftShoulder", "r1": "rightShoulder", "l2": "leftTrigger", "r2": "rightTrigger",
                    "l3": "leftStickButton", "r3": "rightStickButton",
                    "home": "home", "menu": "menu", "options": "options",
                    "acceleration": "acceleration", "rotation rate": "rotationRate",
                ]
                for port in source.outputs {
                    if let output = direct[port.name.lowercased()] { mapped[port.id] = output }
                    if ["d-pad", "left thumbstick", "right thumbstick"].contains(port.name.lowercased()) {
                        let point = PatchNode(kind: "makePoint", position: Point2(x: node.position.x + 300, y: node.position.y))
                        generated.append(point)
                        routedOutputs[id, default: [:]][port.id] = PortRef(node: point.id, port: "point")
                    }
                }
            }
            nodes[id] = node
            ports[id] = mapped
        }
    }

    mutating func connectSignals(screen: Layer, cables: inout [Connection]) throws {
        for id in patchOrder {
            guard let source = patches[id], source.builtin == 5012, let node = nodes[id] else { continue }
            for output in source.outputs {
                guard let point = routedOutputs[id]?[output.id] else { continue }
                let axes: (String, String)
                switch output.name.lowercased() {
                case "d-pad": axes = ("dpadX", "dpadY")
                case "left thumbstick": axes = ("leftX", "leftY")
                case "right thumbstick": axes = ("rightX", "rightY")
                default: continue
                }
                cables.append(Connection(from: .init(node: node.id, port: axes.0), to: .init(node: point.node, port: "x")))
                cables.append(Connection(from: .init(node: node.id, port: axes.1), to: .init(node: point.node, port: "y")))
            }
        }
    }
}
