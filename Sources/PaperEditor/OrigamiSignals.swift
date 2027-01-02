import Foundation
import PaperModel
import PaperEngine

// GameControllerPatch.h:25–46. Only untagged ports need the prototype's display names.
private nonisolated enum ControllerOutput {
    case direct(String)
    case point(String, String)

    private static let outputs: [UInt64: (name: String, route: ControllerOutput)] = [
        200: ("connected", .direct("connected")),
        201: ("a", .direct("a")), 202: ("b", .direct("b")),
        203: ("x", .direct("x")), 204: ("y", .direct("y")),
        205: ("l1", .direct("leftShoulder")), 206: ("r1", .direct("rightShoulder")),
        207: ("l2", .direct("leftTrigger")), 208: ("r2", .direct("rightTrigger")),
        209: ("d-pad", .point("dpadX", "dpadY")),
        210: ("left thumbstick", .point("leftX", "leftY")),
        211: ("right thumbstick", .point("rightX", "rightY")),
        212: ("options", .direct("options")),
        213: ("l3", .direct("leftStickButton")), 214: ("r3", .direct("rightStickButton")),
        215: ("menu", .direct("menu")), 216: ("home", .direct("home")),
        217: ("acceleration", .direct("acceleration")), 218: ("rotation rate", .direct("rotationRate")),
        219: ("touchpad", .direct("touchpad")),
    ]

    static func route(for port: OrigamiGraph.SourcePort) -> ControllerOutput? {
        if port.tag != 0 { return outputs[port.tag]?.route }
        let name = port.name.lowercased()
        return outputs.values.first { $0.name == name }?.route
    }
}

nonisolated extension OrigamiGraph {
    private typealias SignalPort = (tag: UInt64, name: String, key: String)
    private struct SignalPatch {
        let kind: String
        let inputs: [SignalPort]
        let outputs: [SignalPort]
    }

    // Engine/builtins port enums, in prototype order for old files without tags or names.
    // trig_patches.h numbers X before Y, but trig_patches.cpp publishes Y first.
    private static let signalBuiltins: [UInt64: SignalPatch] = [
        1010: SignalPatch(kind: "origamiRound", inputs: [(10, "value", "value"), (11, "places", "places")],
                          outputs: [(100, "rounded", "rounded"), (101, "rounded down", "down"), (102, "rounded up", "up")]),
        1012: SignalPatch(kind: "origamiArctangent", inputs: [(12, "y", "y"), (11, "x", "x")], outputs: [(101, "angle", "angle")]),
        1018: SignalPatch(kind: "origamiReverseProgress", inputs: [(1, "progress", "progress")], outputs: [(10, "progress", "progress")]),
        4016: SignalPatch(kind: "origamiCurve", inputs: [(1, "progress", "progress"), (2, "curve", "curve")],
                          outputs: [(10, "progress", "progress")]),
        4017: SignalPatch(kind: "origamiRandom", inputs: [(1, "randomize", "randomize"), (2, "start value", "start"), (3, "end value", "end")],
                          outputs: [(10, "value", "value")]),
        4023: SignalPatch(kind: "origamiPulseOnChange", inputs: [(1, "value", "value")], outputs: [(100, "changed", "changed")]),
        5015: SignalPatch(kind: "origamiMouseCursor", inputs: [(1, "cursor", "cursor"), (2, "image", "image"),
                                                             (3, "set", "set"), (4, "size", "size")], outputs: []),
    ]

    // Published ports in origami.origami-system/patches/origami.{DoubleTap,LongPress}.diamond/graph.
    private static let signalComponents: [String: SignalPatch] = [
        "origami.DoubleTap": SignalPatch(kind: "origamiDoubleTap", inputs: [(101, "tap", "tap"), (102, "delay", "delay")],
                                         outputs: [(1001, "double tap", "doubleTap"), (1002, "single tap", "singleTap")]),
        "origami.LongPress": SignalPatch(kind: "origamiLongPress", inputs: [(101, "down", "down"), (102, "delay", "delay")],
                                         outputs: [(1001, "long press", "held")]),
    ]

    private func signalPatch(_ source: SourcePatch) -> SignalPatch? {
        switch source.builtin {
        case 5001: return SignalPatch(kind: "origamiMouse", inputs: [], outputs: [])
        case 5011: return SignalPatch(kind: OrigamiDeviceButtons.kind, inputs: [], outputs: [])
        case 5012: return SignalPatch(kind: "gameController", inputs: [], outputs: [])
        default:
            if let patch = Self.signalBuiltins[source.builtin] { return patch }
            if source.builtin == 0, let patch = Self.signalComponents[source.prototype] { return patch }
            if isSingleTouch(source) { return SignalPatch(kind: "origamiSingleTouch", inputs: [], outputs: []) }
            if isDPadUnpack(source) { return SignalPatch(kind: "origamiUnpackDPad", inputs: [], outputs: []) }
            return nil
        }
    }

    func handlesSignals(_ source: SourcePatch) -> Bool { signalPatch(source) != nil }

    private static func signalPort(_ entry: SignalPort, index: Int, in ports: [SourcePort], layout: [SignalPort]) -> SourcePort? {
        if let tagged = ports.first(where: { $0.tag == entry.tag }) { return tagged }
        if let named = ports.first(where: { $0.tag == 0 && $0.name.lowercased() == entry.name }) { return named }
        guard ports.indices.contains(index), ports[index].tag == 0 else { return nil }
        let name = ports[index].name.lowercased()
        return layout.contains { $0.name == name } ? nil : ports[index]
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
            guard let source = patches[id], let patch = signalPatch(source) else { continue }
            let kind = patch.kind
            var node = PatchNode(kind: kind, position: source.position ?? .zero, name: source.name.isEmpty ? nil : source.name)
            if kind == "gameController" { node.inputs["enabled"] = .bool(true) }
            var mapped: [UInt64: String] = [:]
            func bindInput(_ port: SourcePort, to key: String) {
                mapped[port.id] = key
                let value = values[port.id] ?? port.defaultValue
                if kind == "origamiPulseOnChange", let type = port.signalType ?? value?.type,
                   [.number, .bool, .text, .color, .point, .size, .array, .json].contains(type) {
                    node.valueType = type
                }
                if let value, let type = PatchRegistry.standard.ports(for: node).input(key)?.type,
                   type != .pulse, let converted = value.coerced(to: type) {
                    node.inputs[key] = converted
                }
            }
            for (index, entry) in patch.inputs.enumerated() {
                if let port = Self.signalPort(entry, index: index, in: source.inputs, layout: patch.inputs) {
                    bindInput(port, to: entry.key)
                }
            }
            for (index, entry) in patch.outputs.enumerated() {
                if let port = Self.signalPort(entry, index: index, in: source.outputs, layout: patch.outputs) {
                    mapped[port.id] = entry.key
                }
            }
            if kind == "origamiMouse" {
                // builtin.mouse's outputs by their tags (MousePatch.h), or by name.
                let tags: [UInt64: String] = [100: "left", 101: "right", 102: "middle", 200: "position", 300: "scrollVelocity"]
                let names = ["left": "left", "right": "right", "middle": "middle", "position": "position", "scroll velocity": "scrollVelocity"]
                for port in source.outputs {
                    if let output = port.tag == 0 ? names[port.name.lowercased()] : tags[port.tag] { mapped[port.id] = output }
                }
            }
            if kind == OrigamiDeviceButtons.kind {
                // DeviceButtonPatch.h: Back is tag 101.
                for port in source.outputs where port.tag == 101 || (port.tag == 0 && port.name.lowercased() == "back") { mapped[port.id] = "back" }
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
                if let port = source.inputs.first { bindInput(port, to: "dpad") }
                for port in source.outputs {
                    let name = port.name.lowercased()
                    if ["up", "down", "left", "right"].contains(name) { mapped[port.id] = name }
                }
            }
            if kind == "gameController" {
                for port in source.outputs {
                    guard let route = ControllerOutput.route(for: port) else { continue }
                    switch route {
                    case let .direct(output):
                        mapped[port.id] = output
                    case .point:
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
                guard let point = routedOutputs[id]?[output.id],
                      case let .point(x, y)? = ControllerOutput.route(for: output) else { continue }
                cables.append(Connection(from: .init(node: node.id, port: x), to: .init(node: point.node, port: "x")))
                cables.append(Connection(from: .init(node: node.id, port: y), to: .init(node: point.node, port: "y")))
            }
        }
    }
}
