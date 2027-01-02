import Foundation
import PaperModel
import PaperEngine

/// Origami's Gradient Builder (builtin 8015, `builtin.gradient.builder`) and Gradient Fill
/// layer (builtin 7006, `builtin.layer.gradient`). The builder becomes an editable Gradient
/// Builder patch whose Gradient drives a view's Gradient wherever Origami cabled its Color into
/// a view's color; the layer becomes a view that fills its parent, painted through a Gradient
/// Fill patch that takes its Type, positions and colors.
nonisolated extension OrigamiGraph {
    /// GradientBuilderPatch's tags: TYPE 1, START 2, END 3, RATIO 5; every stop port is STOP 4.
    private static let builderInputs: [UInt64: String] = [1: "type", 2: "start", 3: "end", 5: "ratio"]
    /// Untagged ports follow the prototype's declaration order.
    private static let builderOrder = ["type", "start", "end", "ratio"]
    /// LayerPorts of the Gradient Fill layer: GradientType 125, StartPosition 123,
    /// EndPosition 124, Color1 121, Color2 122.
    private static let fillInputs: [UInt64: String] = [125: "type", 123: "start", 124: "end", 121: "startColor", 122: "endColor"]
    private static let fillNames = ["type": "type", "start position": "start", "end position": "end",
                                    "start color": "startColor", "end color": "endColor"]
    /// Views whose fill Origami draws through a gradient when its color is one.
    private static let gradientKinds: Set<LayerKind> = [.view, .ellipse, .screen]

    static func supportsGradientStroke(_ layer: Layer, source: SourcePatch) -> Bool {
        // Shader layers are still plain views until applyShader runs.
        source.builtin != 7025 && !layer.isClone && (layer.kind == .view || layer.kind == .ellipse)
    }

    func gradientFillLiteral(_ raw: Int, kind: LayerKind) throws -> LayerGradient? {
        guard Self.gradientKinds.contains(kind) else { return nil }
        return try buffer.gradient(raw, space: sourceProfile == .displayP3 ? .displayP3 : .sRGB)
    }

    private func colorRelay(_ id: UInt64, _ source: SourcePatch) -> Bool {
        source.builtin == 4001 && source.inputs.count == 1 && source.inputs[0].type == 30 &&
            source.outputs.count == 1 && source.outputs[0].type == 30 &&
            ports[id]?[source.inputs[0].id] == "value" && ports[id]?[source.outputs[0].id] == "value"
    }

    private func colorPicker(_ id: UInt64, _ source: SourcePatch) -> Bool {
        source.builtin == 4000 && nodes[id]?.kind == "origamiOptionPicker" &&
            source.outputs.count == 1 && source.outputs[0].type == 30 &&
            source.inputs.count > 1 && source.inputs.dropFirst().allSatisfy { $0.type == 30 }
    }

    private func gradientStateKind(_ id: UInt64, _ source: SourcePatch) -> String? {
        guard let input = source.inputs.first, input.type == 30, ports[id]?[input.id] == "value",
              source.outputs.count == 1, source.outputs[0].type == 30,
              ports[id]?[source.outputs[0].id] == "value" else { return nil }
        switch (source.builtin, nodes[id]?.kind) {
        case (4002, "origamiDelayOne"): return LayerGradient.delayKind
        case (4006, "origamiSample"): return LayerGradient.sampleKind
        default: return nil
        }
    }

    func isGradientBuilder(_ source: SourcePatch) -> Bool {
        source.builtin == 8015 || source.prototype == "builtin.gradient.builder"
    }

    func handlesGradient(_ source: SourcePatch) -> Bool { isGradientBuilder(source) }

    /// The Gradient Fill patch input a Gradient Fill layer's port feeds; nil for the ports
    /// the view keeps (Enable, Opacity, Blend Mode, Effects).
    static func gradientFillInput(_ port: SourcePort) -> String? {
        if let input = fillInputs[port.tag] { return input }
        return port.tag == 0 ? fillNames[port.name.lowercased()] : nil
    }

    mutating func prepareGradient() throws {
        let space: OrigamiColorSpace = sourceProfile == .displayP3 ? .displayP3 : .sRGB
        for id in patchOrder {
            guard let source = patches[id] else { continue }
            if source.builtin == 7006, var layer = layers[id] {
                // The view paints the layer's literals until its Gradient Fill patch runs.
                var literals: [String: Value] = [:]
                for port in source.inputs {
                    if let input = Self.gradientFillInput(port), let value = values[port.id] ?? port.defaultValue { literals[input] = value }
                }
                func color(_ key: String, _ fallback: ColorValue) -> ColorValue {
                    if case let .color(color)? = literals[key] { return color }
                    return fallback
                }
                layer.set(.gradient, LayerGradient.origamiFill(
                    type: literals["type"]?.numberValue ?? 0,
                    start: literals["start"]?.pointValue ?? Point2(x: 0.5, y: 0),
                    end: literals["end"]?.pointValue ?? Point2(x: 0.5, y: 1),
                    startColor: color("startColor", .black), endColor: color("endColor", .white)
                ).value)
                layers[id] = layer
                continue
            }
            if colorPicker(id, source) || (colorRelay(id, source) && nodes[id]?.kind == "value")
                || gradientStateKind(id, source) != nil {
                for port in source.inputs where port.type == 30 {
                    if let key = ports[id]?[port.id], let raw = valueTables[port.id] ?? port.defaultTable,
                       let gradient = try buffer.gradient(raw, space: space) {
                        nodes[id]?.inputs[key] = gradient.value
                    }
                }
                continue
            }
            guard isGradientBuilder(source) else { continue }
            var node = PatchNode(kind: LayerGradient.builderKind, position: source.position ?? .zero,
                                 name: source.name.isEmpty ? nil : source.name)
            if space != .sRGB { node.inputs["colorSpace"] = .text(space.rawValue) }
            let native = PatchRegistry.standard.ports(for: PatchNode(kind: LayerGradient.builderKind))
            var mapped: [UInt64: String] = [:]
            var stops = 0
            for (index, port) in source.inputs.enumerated() {
                let name: String
                if let fixed = Self.builderInputs[port.tag] {
                    name = fixed
                } else if port.tag == 4 || (port.tag == 0 && index >= Self.builderOrder.count) {
                    guard stops < 100 else {
                        warnings.append("“\(source.name.isEmpty ? "Gradient Builder" : source.name)” has more than 100 stops; Tango keeps the first 100.")
                        continue
                    }
                    name = "stop\(stops)"
                    stops += 1
                    node.inputs[name] = try gradientStopLiteral(port)
                    mapped[port.id] = name
                    continue
                } else if port.tag == 0 {
                    name = Self.builderOrder[index]
                } else {
                    continue
                }
                mapped[port.id] = name
                if let type = native.input(name)?.type, let value = (values[port.id] ?? port.defaultValue)?.coerced(to: type) {
                    node.inputs[name] = value
                }
            }
            node.inputCount = max(stops, 2)
            // Color (tag 10) goes out as the first color; `gradientCable` sends the whole
            // gradient where a view draws it.
            for port in source.outputs where port.tag == 10 || port.tag == 0 { mapped[port.id] = "color" }
            nodes[id] = node
            ports[id] = mapped
        }
    }

    /// A stop port's literal as its value: an UNSTRUCTURED object or array as it is; any
    /// other JSON value, or none, as `{}`, which is also one black stop at 0. A literal that
    /// is not JSON keeps its value, which adds no stop.
    private func gradientStopLiteral(_ port: SourcePort) throws -> Value {
        guard let raw = valueTables[port.id] ?? port.defaultTable else { return .object([:]) }
        guard try buffer.scalar(raw, 0, 1) == 13 else { return values[port.id] ?? port.defaultValue ?? .number(0) }
        guard let object = try buffer.table(raw, 10) else { return .object([:]) }
        let value = try buffer.unstructured(object)
        return value.type == .json || value.type == .array ? value : .object([:])
    }

    /// Promote COLOR paths in place only where a builder or stored gradient reaches
    /// a value input. Keep feedback edges intact and solid-only ports editable.
    private mutating func connectGradientRelays(cables: inout [Connection]) {
        var pending: [UInt64] = []
        var relays = Set<UInt64>()
        for id in patchOrder {
            guard let node = nodes[id], let source = patches[id] else { continue }
            if node.kind == LayerGradient.builderKind {
                pending.append(id)
            } else if colorRelay(id, source) || colorPicker(id, source) || gradientBlendKind(source) != nil
                        || gradientStateKind(id, source) != nil {
                relays.insert(id)
                if node.inputs.values.contains(where: { $0.type == .json }) { pending.append(id) }
            }
        }
        guard !pending.isEmpty else { return }
        var next: [UInt64: [UInt64]] = [:]
        for (from, output, to, input) in connections {
            guard relays.contains(to), let target = ports[to]?[input],
                  target.hasPrefix("value") || target == "start" || target == "end",
                  let name = ports[from]?[output], name == "color" || name == "value" else { continue }
            next[from, default: []].append(to)
        }

        var reached = Set<UInt64>()
        while let id = pending.popLast() {
            guard reached.insert(id).inserted, let source = patches[id], var node = nodes[id] else { continue }
            let promoted: String? = switch node.kind {
            case "origamiOptionPicker": LayerGradient.pickerKind
            case "origamiTransition", "origamiCombiner": gradientBlendKind(source)
            default: gradientStateKind(id, source)
            }
            if let promoted {
                node.kind = promoted
                node.valueType = nil
                nodes[id] = node
                ports[id]?[source.outputs[0].id] = "color"
            } else if node.kind != LayerGradient.builderKind {
                guard node.kind == "value" || node.kind == PatchKind.componentInput else { continue }
                let output = source.outputs[0].id
                let boundary = node.kind == PatchKind.componentInput
                if boundary {
                    // Keep the actual Component Input to select rows before the splitter
                    // runs. Both outputs must come from this copy's selected value.
                    node.valueType = .json
                    nodes[id] = node
                    var relay = PatchNode(kind: LayerGradient.relayKind, position: .init(x: node.position.x + 288, y: node.position.y))
                    relay.origamiBodies = node.origamiBodies
                    cables.append(.init(from: .init(node: node.id, port: "value"), to: .init(node: relay.id, port: "value")))
                    routedOutputs[id, default: [:]][output] = .init(node: relay.id, port: "color")
                    node = relay
                } else {
                    node.kind = LayerGradient.relayKind
                    node.valueType = nil
                    ports[id]?[output] = "color"
                }
                if sourceProfile == .displayP3 { node.inputs["colorSpace"] = .text(OrigamiColorSpace.displayP3.rawValue) }
                if boundary { generated.append(node) } else { nodes[id] = node }
            }
            if let downstream = next[id] { pending.append(contentsOf: downstream) }
        }
    }

    private func gradientOutput(_ patch: UInt64, _ port: UInt64) -> PortRef? {
        guard let node = nodes[patch] else { return nil }
        if node.kind == PatchKind.componentInput, node.valueType == .json,
           let output = routedOutputs[patch]?[port], output.port == "color" {
            return .init(node: output.node, port: "gradient")
        }
        guard ports[patch]?[port] == "color" else { return nil }
        switch node.kind {
        case LayerGradient.builderKind, LayerGradient.relayKind, LayerGradient.pickerKind,
             LayerGradient.delayKind, LayerGradient.sampleKind, LayerGradient.transitionKind, LayerGradient.combinerKind:
            return .init(node: node.id, port: "gradient")
        default: return nil
        }
    }

    /// The same output can feed a fill, a stroke, another Value, and scalar colors.
    func gradientCable(_ fromPatch: UInt64, _ fromPort: UInt64, _ toPatch: UInt64, _ toPort: UInt64) -> (output: PortRef, target: PortRef)? {
        guard let output = gradientOutput(fromPatch, fromPort) else { return nil }
        if let node = nodes[toPatch], let input = ports[toPatch]?[toPort] {
            if node.kind == LayerGradient.combinerKind, input == "start" || input == "value" {
                return (output, PortRef(node: node.id, port: input))
            }
            if node.kind == LayerGradient.transitionKind, input == "start" || input == "end" {
                return (output, PortRef(node: node.id, port: input))
            }
            if node.kind == LayerGradient.pickerKind, input.hasPrefix("value") {
                return (output, PortRef(node: node.id, port: input))
            }
            if input == "value", node.kind == LayerGradient.relayKind || node.kind == LayerGradient.delayKind
                || node.kind == LayerGradient.sampleKind || (node.kind == PatchKind.componentInput && node.valueType == .json) {
                return (output, PortRef(node: node.id, port: input))
            }
        }
        if let routed = routedInputs[toPatch]?[toPort] {
            // A screen's fill moves to its content container, itself a view.
            guard routed.port == LayerProperty.fill.rawValue, screenContainerViews[toPatch]?.sublayer == routed.node else { return nil }
            return (output, PortRef(node: routed.node, port: LayerProperty.gradient.rawValue))
        }
        guard let view = nodes[toPatch], view.kind == PatchKind.view, let layer = layers[toPatch],
              let input = ports[toPatch]?[toPort] else { return nil }
        if input == LayerProperty.strokeColor.rawValue, let source = patches[toPatch],
           Self.supportsGradientStroke(layer, source: source) {
            return (output, PortRef(node: view.id, port: LayerProperty.strokeGradient.rawValue))
        }
        guard input == LayerProperty.fill.rawValue, Self.gradientKinds.contains(layer.kind) else { return nil }
        return (output, PortRef(node: view.id, port: LayerProperty.gradient.rawValue))
    }

    /// Gives every Gradient Fill layer the Gradient Fill patch that paints it, taking the
    /// cables into its Type, positions and colors, and names the colors a Gradient Builder
    /// reaches with only its first color.
    mutating func connectGradient(cables: inout [Connection]) {
        for id in patchOrder {
            guard let source = patches[id], source.builtin == 7006, let view = nodes[id] else { continue }
            var fill = PatchNode(kind: LayerGradient.fillKind, position: Point2(x: view.position.x - 300, y: view.position.y))
            let native = PatchRegistry.standard.ports(for: fill)
            for port in source.inputs {
                guard let input = Self.gradientFillInput(port) else { continue }
                if let type = native.input(input)?.type, let value = (values[port.id] ?? port.defaultValue)?.coerced(to: type) {
                    fill.inputs[input] = value
                }
                routedInputs[id, default: [:]][port.id] = PortRef(node: fill.id, port: input)
            }
            generated.append(fill)
            cables.append(Connection(from: PortRef(node: fill.id, port: "gradient"),
                                     to: PortRef(node: view.id, port: LayerProperty.gradient.rawValue)))
        }
        connectGradientRelays(cables: &cables)
        var warned = Set<[UInt64]>()
        for (fromPatch, fromPort, toPatch, toPort) in connections {
            guard let source = patches[fromPatch], gradientOutput(fromPatch, fromPort) != nil,
                  gradientCable(fromPatch, fromPort, toPatch, toPort) == nil,
                  // A Gradient Fill layer takes a color's first color, as Tango does.
                  routedInputs[toPatch]?[toPort].map({ route in generated.contains { $0.id == route.node && $0.kind == LayerGradient.fillKind } }) != true,
                  warned.insert([fromPatch, toPatch]).inserted else { continue }
            let target = patches[toPatch].map { $0.name.isEmpty ? $0.prototype : $0.name } ?? "a patch"
            let fallback = switch source.builtin {
            case 1007: "Transition"
            case 4000: "Option Picker"
            case 4002: "Delay 1"
            case 4006: "Sample and Hold"
            case 4018: "Layer Property Combiner"
            default: isGradientBuilder(source) ? "Gradient Builder" : "Gradient Value"
            }
            warnings.append("“\(source.name.isEmpty ? fallback : source.name)” gives “\(target)” only its first color in Tango.")
        }
    }
}
