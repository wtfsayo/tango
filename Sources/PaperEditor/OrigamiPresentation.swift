import Foundation
import PaperEngine
import PaperModel

nonisolated enum OrigamiDimensionMode: Equatable, Hashable {
    case fixed, auto, grow

    init(raw: UInt64) {
        switch raw {
        case 1: self = .auto
        case 2: self = .grow
        default: self = .fixed
        }
    }

    var text: String {
        switch self {
        case .fixed: "Fixed"
        case .auto: "Auto"
        case .grow: "Grow"
        }
    }
}

nonisolated struct OrigamiSourceOutput: Equatable, Hashable {
    let patch: UInt64
    let port: UInt64
}

nonisolated struct OrigamiDimensionModeTable {
    enum Node: Equatable, Hashable {
        case constant(OrigamiDimensionMode)
        case select(option: OrigamiSourceOutput, choices: [Int])
        case unknown
    }

    private(set) var nodes: [Node] = []
    private var interned: [Node: Int] = [:]

    mutating func intern(_ node: Node) -> Int {
        if let id = interned[node] { return id }
        let id = nodes.count
        nodes.append(node)
        interned[node] = id
        return id
    }

    func node(_ id: Int) -> Node? {
        nodes.indices.contains(id) ? nodes[id] : nil
    }

    func isDynamic(_ id: Int) -> Bool {
        guard let value = node(id) else { return false }
        if case .select = value { return true }
        return false
    }
}

nonisolated struct OrigamiDimensionModePlan {
    let target: UInt64
    let width: Int
    let height: Int
}

nonisolated struct OrigamiDimensionModes {
    var table = OrigamiDimensionModeTable()
    var plans: [UInt64: OrigamiDimensionModePlan] = [:]
}

nonisolated struct OrigamiDimensionModeKey: Hashable {
    let patch: UInt64
    let port: UInt64
    let axis: Int
}

nonisolated extension OrigamiGraph {
    // Origami sizes are typed dimensions: each axis carries a layout mode (Fixed,
    // Auto or Grow) beside its number. Tango's Size value is only two numbers, so
    // recover the modes from the source graph. Literal modes on a layer's Size port
    // are already read while creating it; modes that travel through bindings, Size
    // builders and Option Pickers are reproduced here, with a companion Option Picker
    // when the chosen mode can change at runtime.
    mutating func applyDimensionModes() throws {
        var incoming: [UInt64: OrigamiSourceOutput] = [:]
        for (fromPatch, fromPort, _, toPort) in connections {
            incoming[toPort] = OrigamiSourceOutput(patch: fromPatch, port: fromPort)
        }
        var table = OrigamiDimensionModeTable()
        var cache: [OrigamiDimensionModeKey: Int] = [:]
        var visiting = Set<OrigamiDimensionModeKey>()
        var plans: [UInt64: OrigamiDimensionModePlan] = [:]
        for (source, sourcePort, target, input) in connections {
            guard let targetPatch = patches[target],
                  targetPatch.inputs.contains(where: { $0.id == input && $0.name == "Size" }),
                  var layer = layers[target] else { continue }
            let width = try dimensionModeExpr(
                patch: source, port: sourcePort, axis: 0,
                incoming: incoming, table: &table, cache: &cache, visiting: &visiting, depth: 0
            )
            let height = try dimensionModeExpr(
                patch: source, port: sourcePort, axis: 1,
                incoming: incoming, table: &table, cache: &cache, visiting: &visiting, depth: 0
            )
            if let mode = initialDimensionMode(width, in: table) { layer.set(.widthMode, .text(mode.text)) }
            if let mode = initialDimensionMode(height, in: table) { layer.set(.heightMode, .text(mode.text)) }
            layers[target] = layer
            if table.isDynamic(width) || table.isDynamic(height) {
                plans[target] = OrigamiDimensionModePlan(target: target, width: width, height: height)
            } else {
                plans.removeValue(forKey: target)
            }
        }
        dimensionModes = OrigamiDimensionModes(table: table, plans: plans)
    }

    private func initialDimensionMode(_ id: Int, in table: OrigamiDimensionModeTable) -> OrigamiDimensionMode? {
        var pending = [id]
        var seen = Set<Int>()
        while let current = pending.popLast() {
            guard seen.insert(current).inserted, let value = table.node(current) else { continue }
            switch value {
            case let .constant(mode):
                return mode
            case let .select(_, choices):
                pending.append(contentsOf: choices.reversed())
            case .unknown:
                continue
            }
        }
        return nil
    }

    private func dimensionModeExpr(
        patch patchID: UInt64, port portID: UInt64, axis: Int,
        incoming: [UInt64: OrigamiSourceOutput],
        table: inout OrigamiDimensionModeTable,
        cache: inout [OrigamiDimensionModeKey: Int],
        visiting: inout Set<OrigamiDimensionModeKey>,
        depth: Int
    ) throws -> Int {
        let key = OrigamiDimensionModeKey(patch: patchID, port: portID, axis: axis)
        if let cached = cache[key] { return cached }
        guard depth < 64, let patch = patches[patchID],
              let output = patch.outputs.first(where: { $0.id == portID }) else { return table.intern(.unknown) }
        guard visiting.insert(key).inserted else { return table.intern(.unknown) }
        defer { visiting.remove(key) }
        // A plain number or point used as a dimension or size has no layout mode.
        if let type = output.type, type != 16, type != 17, patch.builtin != 7100 {
            let result = table.intern(.constant(.fixed))
            cache[key] = result
            return result
        }
        let result: Int
        switch patch.builtin {
        case 4001:
            // Size / Size W / Size H binding: pass the input's mode through.
            guard let input = patch.inputs.first else { result = table.intern(.unknown); break }
            if let source = incoming[input.id] {
                result = try dimensionModeExpr(patch: source.patch, port: source.port, axis: axis,
                                               incoming: incoming, table: &table, cache: &cache, visiting: &visiting, depth: depth + 1)
            } else {
                result = try literalDimensionMode(of: input, axis: axis, table: &table)
            }
        case 4000:
            result = try optionPickerDimensionMode(patch: patch, axis: axis, incoming: incoming,
                                                   table: &table, cache: &cache, visiting: &visiting, depth: depth)
        case 8000:
            result = try sizeBuilderDimensionMode(patch: patch, axis: axis, incoming: incoming,
                                                  table: &table, cache: &cache, visiting: &visiting, depth: depth)
        case 1000...1006:
            // Dimension arithmetic in Origami keeps only percentages; everything else is fixed.
            result = table.intern(.constant(.fixed))
        case 1007:
            let start = try inputDimensionMode(named: "start", of: patch, axis: axis, incoming: incoming,
                                               table: &table, cache: &cache, visiting: &visiting, depth: depth)
            let end = try inputDimensionMode(named: "end", of: patch, axis: axis, incoming: incoming,
                                             table: &table, cache: &cache, visiting: &visiting, depth: depth)
            if case let .constant(a)? = table.node(start), case let .constant(b)? = table.node(end) {
                if a == b {
                    result = start
                } else if a == .fixed || b == .fixed {
                    result = table.intern(.constant(.fixed))
                } else {
                    result = table.intern(.unknown)
                }
            } else {
                result = table.intern(.unknown)
            }
        case 7100:
            // Layer Info reports the laid-out size, which is fixed in the frame it is read.
            result = table.intern(.constant(.fixed))
        default:
            result = output.type == 17 ? table.intern(.unknown) : table.intern(.constant(.fixed))
        }
        cache[key] = result
        return result
    }

    private func inputDimensionMode(
        named name: String, of patch: SourcePatch, axis: Int,
        incoming: [UInt64: OrigamiSourceOutput],
        table: inout OrigamiDimensionModeTable,
        cache: inout [OrigamiDimensionModeKey: Int],
        visiting: inout Set<OrigamiDimensionModeKey>,
        depth: Int
    ) throws -> Int {
        guard let input = patch.inputs.first(where: { $0.name.lowercased() == name }) else { return table.intern(.unknown) }
        if let source = incoming[input.id] {
            return try dimensionModeExpr(patch: source.patch, port: source.port, axis: axis,
                                         incoming: incoming, table: &table, cache: &cache, visiting: &visiting, depth: depth + 1)
        }
        return try literalDimensionMode(of: input, axis: axis, table: &table)
    }

    private func literalDimensionMode(
        of port: SourcePort, axis: Int, table: inout OrigamiDimensionModeTable
    ) throws -> Int {
        guard let raw = valueTables[port.id] ?? port.defaultTable else { return table.intern(.constant(.fixed)) }
        switch try buffer.scalar(raw, 0, 1) {
        case 17:
            guard let modes = try sizeModes(raw) else { return table.intern(.constant(.fixed)) }
            return table.intern(.constant(axis == 0 ? modes.0 : modes.1))
        case 16:
            guard let dimension = try buffer.table(raw, 11) else { return table.intern(.constant(.fixed)) }
            return table.intern(.constant(OrigamiDimensionMode(raw: try buffer.scalar(dimension, 0, 1))))
        default:
            return table.intern(.constant(.fixed))
        }
    }

    private func sizeModes(_ raw: Int) throws -> (OrigamiDimensionMode, OrigamiDimensionMode)? {
        guard try buffer.scalar(raw, 0, 1) == 17, let dimensions = try buffer.table(raw, 12) else { return nil }
        var modes: [OrigamiDimensionMode] = []
        for index in 0..<2 {
            guard let dimension = try buffer.table(dimensions, index) else {
                modes.append(.fixed)
                continue
            }
            modes.append(OrigamiDimensionMode(raw: try buffer.scalar(dimension, 0, 1)))
        }
        return (modes[0], modes[1])
    }

    private func optionPickerDimensionMode(
        patch: SourcePatch, axis: Int,
        incoming: [UInt64: OrigamiSourceOutput],
        table: inout OrigamiDimensionModeTable,
        cache: inout [OrigamiDimensionModeKey: Int],
        visiting: inout Set<OrigamiDimensionModeKey>,
        depth: Int
    ) throws -> Int {
        let option = patch.inputs.first { $0.name.lowercased() == "option" } ?? patch.inputs.first
        let valueInputs = patch.inputs.filter { $0.id != option?.id }
        guard !valueInputs.isEmpty else { return table.intern(.unknown) }
        var choices: [Int] = []
        choices.reserveCapacity(valueInputs.count)
        for input in valueInputs {
            if let source = incoming[input.id] {
                choices.append(try dimensionModeExpr(patch: source.patch, port: source.port, axis: axis,
                                                     incoming: incoming, table: &table, cache: &cache,
                                                     visiting: &visiting, depth: depth + 1))
            } else {
                choices.append(try literalDimensionMode(of: input, axis: axis, table: &table))
            }
        }
        if choices.contains(where: { table.node($0) == .unknown }) { return table.intern(.unknown) }
        if let first = choices.first, choices.allSatisfy({ $0 == first }) { return first }
        guard let option else { return table.intern(.unknown) }
        if let source = incoming[option.id] {
            guard choices.count <= 24,
                  let optionPort = patches[source.patch]?.outputs.first(where: { $0.id == source.port }),
                  optionPort.signalType == .number else { return table.intern(.unknown) }
            return table.intern(.select(option: source, choices: choices))
        }
        guard let raw = values[option.id] ?? option.defaultValue, raw.type == .number else { return table.intern(.unknown) }
        let index = min(max(raw.numberValue.whole, 0), choices.count - 1)
        return choices[index]
    }

    private func sizeBuilderDimensionMode(
        patch: SourcePatch, axis: Int,
        incoming: [UInt64: OrigamiSourceOutput],
        table: inout OrigamiDimensionModeTable,
        cache: inout [OrigamiDimensionModeKey: Int],
        visiting: inout Set<OrigamiDimensionModeKey>,
        depth: Int
    ) throws -> Int {
        let input: SourcePort?
        if axis == 0 {
            input = patch.inputs.first { $0.name.lowercased() == "w" } ?? patch.inputs.first
        } else {
            input = patch.inputs.first { $0.name.lowercased() == "h" } ?? (patch.inputs.count > 1 ? patch.inputs[1] : nil)
        }
        guard let input else { return table.intern(.constant(.fixed)) }
        if let source = incoming[input.id] {
            return try dimensionModeExpr(patch: source.patch, port: source.port, axis: axis,
                                         incoming: incoming, table: &table, cache: &cache, visiting: &visiting, depth: depth + 1)
        }
        return try literalDimensionMode(of: input, axis: axis, table: &table)
    }

    // Companion text Option Pickers carry the selected axis mode to the view's
    // widthMode / heightMode inputs when the source Option Picker can change them.
    mutating func connectDimensionModes(cables: inout [Connection]) {
        guard !dimensionModes.plans.isEmpty else { return }
        let table = dimensionModes.table
        var cache: [Int: PortRef] = [:]
        for plan in dimensionModes.plans.values {
            guard let view = nodes[plan.target], view.kind == PatchKind.view else { continue }
            for (id, property) in [(plan.width, LayerProperty.widthMode), (plan.height, LayerProperty.heightMode)] {
                guard table.isDynamic(id) else { continue }
                let position = Point2(x: view.position.x - 324,
                                      y: view.position.y + (property == .widthMode ? -48 : 48))
                let nodeCount = generated.count
                let cableCount = cables.count
                if let output = materializeDimensionMode(id, table: table, at: position, cables: &cables, cache: &cache) {
                    cables.append(Connection(from: output, to: PortRef(node: view.id, port: property.rawValue)))
                } else {
                    generated.removeSubrange(nodeCount...)
                    cables.removeSubrange(cableCount...)
                    cache.removeAll()
                }
            }
        }
    }

    private func resolvedSourceOutput(_ source: OrigamiSourceOutput) -> PortRef? {
        if let route = routedOutputs[source.patch]?[source.port] { return route }
        guard let node = nodes[source.patch], let port = ports[source.patch]?[source.port] else { return nil }
        return PortRef(node: node.id, port: port)
    }

    private mutating func materializeDimensionMode(
        _ id: Int,
        table: OrigamiDimensionModeTable,
        at position: Point2,
        cables: inout [Connection],
        cache: inout [Int: PortRef]
    ) -> PortRef? {
        if let cached = cache[id] { return cached }
        guard let value = table.node(id), case let .select(option, choices) = value,
              let optionRef = resolvedSourceOutput(option) else { return nil }
        var node = PatchNode(kind: "origamiOptionPicker", position: position, name: "Size Mode", valueType: .text)
        node.inputCount = choices.count
        var nested: [(index: Int, ref: PortRef)] = []
        for (index, choice) in choices.enumerated() {
            guard let choiceValue = table.node(choice) else { return nil }
            switch choiceValue {
            case let .constant(mode):
                node.inputs["value\(index)"] = .text(mode.text)
            case .select:
                let childPosition = Point2(x: position.x - 324, y: position.y + Double(index) * 180)
                guard let ref = materializeDimensionMode(choice, table: table, at: childPosition, cables: &cables, cache: &cache) else {
                    return nil
                }
                nested.append((index, ref))
            case .unknown:
                return nil
            }
        }
        generated.append(node)
        cables.append(Connection(from: optionRef, to: PortRef(node: node.id, port: "option")))
        for entry in nested {
            cables.append(Connection(from: entry.ref, to: PortRef(node: node.id, port: "value\(entry.index)")))
        }
        let result = PortRef(node: node.id, port: "value")
        cache[id] = result
        return result
    }

    mutating func connectPresentation(cables: inout [Connection]) {
        let connected = Set(connections.map { $0.3 })
        for id in patchOrder {
            guard let patch = patches[id], let view = nodes[id], let layer = layers[id] else { continue }
            func helper(_ kind: String) -> PatchNode {
                PatchNode(kind: kind, position: .init(x: view.position.x - 300, y: view.position.y))
            }
            func link(_ node: PatchNode, _ port: String, _ input: LayerProperty) {
                let target = materialScreenViews[id]?.sublayer ?? view.id
                cables.append(.init(from: .init(node: node.id, port: port), to: .init(node: target, port: input.rawValue)))
            }
            if let padding = patch.inputs.first(where: { $0.name == "Padding" && $0.subtype == 12 && connected.contains($0.id) }) {
                let split = helper("splitInsets")
                generated.append(split)
                routedInputs[id, default: [:]][padding.id] = .init(node: split.id, port: "edges")
                link(split, "top", .paddingTop)
                link(split, "right", .paddingRight)
                link(split, "bottom", .paddingBottom)
                link(split, "left", .paddingLeft)
            }
            if let direction = patch.inputs.first(where: { $0.name == "Direction" && connected.contains($0.id) }) {
                let layout = helper("layoutDirection")
                generated.append(layout)
                routedInputs[id, default: [:]][direction.id] = .init(node: layout.id, port: "direction")
                link(layout, "layout", .layout)
                link(layout, "axis", .axis)
            }
            switch patch.prototype {
            case _ where layer.kind == .textField:
                var field = helper("textInput")
                field.layerID = layer.id
                field.origamiTextInput = true
                for port in patch.inputs {
                    let input: String
                    switch port.name {
                    case "Begin Editing": input = "focus"
                    case "End Editing": input = "dismiss"
                    case "Keyboard Type": input = "keyboardType"
                    case "Keyboard Theme", "Appearance": input = "keyboardTheme"
                    default: continue
                    }
                    if input == "keyboardType" || input == "keyboardTheme" {
                        field.inputs[input] = (values[port.id] ?? port.defaultValue)?.coerced(to: .number)
                    }
                    routedInputs[id, default: [:]][port.id] = .init(node: field.id, port: input)
                }
                for port in patch.outputs {
                    let output: String
                    switch port.name {
                    case "Text": output = "text"
                    case "Editing": output = "editing"
                    case "Enter Pressed": output = "submitted"
                    case "Keyboard Height": output = "keyboardHeight"
                    default: continue
                    }
                    routedOutputs[id, default: [:]][port.id] = .init(node: field.id, port: output)
                }
                generated.append(field)
            case "ios.VisualEffect":
                var tint = helper("materialTint")
                for port in patch.inputs where OrigamiGraph.visualEffectInputNames.contains(port.name.lowercased()) {
                    let key = port.name.lowercased()
                    if key == "material", let number = (values[port.id] ?? port.defaultValue)?.numberValue {
                        // Source clamps thickness to Ultra thin…Ultra thick, which also keeps
                        // an imported literal from matching the engine's absent sentinel.
                        tint.inputs[key] = .number(number.isFinite ? min(max(number, 0), 4) : 2)
                    } else {
                        tint.inputs[key] = values[port.id] ?? port.defaultValue
                    }
                    routedInputs[id, default: [:]][port.id] = .init(node: tint.id, port: key)
                }
                // The engine default is the absent sentinel that keeps older saved patches
                // on the white or black tint; imported materials use the real table.
                if tint.inputs["material"] == nil { tint.inputs["material"] = .number(2) }
                generated.append(tint)
                link(tint, "color", .fill)
                link(tint, "blur", .backgroundBlur)
            case "origami.Shimmer":
                var shimmer = helper("shimmerProgress")
                for port in patch.inputs where ["Shimmer", "Speed", "Length"].contains(port.name) {
                    let key = port.name == "Shimmer" ? "trigger" : port.name.lowercased()
                    shimmer.inputs[key] = values[port.id] ?? port.defaultValue
                    routedInputs[id, default: [:]][port.id] = .init(node: shimmer.id, port: key)
                }
                for port in patch.outputs where port.name == "Shimmering" {
                    routedOutputs[id, default: [:]][port.id] = .init(node: shimmer.id, port: "active")
                }
                generated.append(shimmer)
                cables.append(.init(from: .init(node: view.id, port: "frameWidth"), to: .init(node: shimmer.id, port: "width")))
                link(shimmer, "progress", .shimmer)
                link(shimmer, "base", .fill)
                link(shimmer, "slope", .shimmerWidth)
            default: break
            }
        }
    }
}

extension PatchGuide {
    static let origamiPresentation: [String: PatchGuide] = [
        "origamiTransition": PatchGuide(
            "Blends numbers, points, sizes or colors as Origami does. Progress below 0 or above 1 carries a spring’s overshoot past the ends.",
            inputs: ["progress": "How far along the range to go.", "start": "The value at 0.", "end": "The value at 1."],
            outputs: ["value": "The interpolated value."], tags: ["transition", "lerp", "interpolate", "origami"]),
        "splitInsets": PatchGuide("Separates the four sides of an inset.", inputs: ["edges": "Clockwise insets starting at the top."], outputs: ["top": "Top inset.", "right": "Right inset.", "bottom": "Bottom inset.", "left": "Left inset."], tags: ["padding", "edges"]),
        "transition3D": PatchGuide("Interpolates X, Y and Z together.", inputs: ["progress": "Fraction of the distance from Start to End.", "start": "Starting vector.", "end": "Ending vector."], outputs: ["value": "Interpolated vector."], tags: ["transition", "3d", "vector"]),
        "edgeInsets": PatchGuide("Combines four margins in clockwise order.",
            inputs: ["top": "Space above.", "right": "Space on the right.", "bottom": "Space below.", "left": "Space on the left."],
            outputs: ["edges": "Cable to a view’s Margin."], tags: ["spacing", "margin"]),
        "keyboardInfo": PatchGuide("Reports the keyboard settings and how much of the prototype the keyboard covers.",
            outputs: ["type": "Keyboard type requested by the focused field, such as 4 for a number pad.",
                      "appearance": "0 for default, 1 for light or 2 for dark.",
                      "height": "Covered height in prototype points.",
                      "progress": "Fraction of the keyboard shown, from 0 to 1.",
                      "tap": "Pulses when a player reports a tap on its simulated keyboard."], tags: ["keyboard", "inset"]),
        "layoutDirection": PatchGuide("Switches a container’s layout and axis together.", inputs: ["direction": "0 for vertical, 1 for horizontal, 2 for wrapping rows."], outputs: ["layout": "Stack or Wrap.", "axis": "The direction of the stack."], tags: ["layout", "stack"]),
        "materialTint": PatchGuide("Tints a material and sets its blur radius from appearance, fade and thickness.", inputs: ["appearance": "2 for dark, otherwise light.", "fade": "Scales the tint's opacity and the blur radius.", "material": "0 Ultra thin to 4 Ultra thick; absent keeps the legacy white or black tint."], outputs: ["color": "Cable to Fill.", "blur": "Cable to Background Blur."], tags: ["material", "blur"]),
        "shimmerProgress": PatchGuide("Dims a black layer and sweeps a soft band across it, finishing the current sweep before stopping.", inputs: ["trigger": "Turns the shimmer on; turning it off lets the current sweep finish.", "speed": "Sets the sweep duration as width ÷ speed.", "width": "Width of the shimmer layer.", "length": "Width of each half of the band as a fraction of the width."], outputs: ["progress": "Sweep progress; 0 puts the band just off the left edge.", "active": "On until the current sweep finishes.", "base": "Black fill at the base opacity the fade springs to.", "slope": "Width of each half of the band."], tags: ["shimmer", "highlight", "skeleton", "loading"]),
        "elapsedTime": PatchGuide("Shows elapsed minutes and seconds.", inputs: ["time": "Seconds since the start."], outputs: ["text": "Time in MM:SS format."], tags: ["video", "duration"]),
        "origamiDateTimeFormatter": PatchGuide("Formats a date, clock time or video position in UTC.", inputs: ["time": "Seconds since January 1, 1970. Fractions are discarded.", "format": "0–3: 12- or 24-hour time, with or without seconds. 4–10: short, medium or long date. 11: 03:20. 12: 3:20. 13: custom.", "customFormat": "A strftime pattern such as %H:%M:%S for format 13."], outputs: ["text": "The formatted time."], tags: ["video", "duration", "date", "clock"]),
        "textStyle": PatchGuide("Applies a style to a range of text.", inputs: ["start": "First UTF-16 index.", "length": "Length of the range.", "font": "Font name.", "size": "Size in points.", "color": "Text color.", "background": "Color behind the text.", "stroke": "Outline color.", "width": "Outline thickness.", "spacing": "Space between letters.", "decoration": "Underline or strike through.", "transform": "Uppercase or lowercase."], outputs: ["style": "Range and attributes for the style builder."], tags: ["text", "range"]),
        "textStyles": PatchGuide("Layers text styles in input order.", inputs: ["style": "Style ranges to apply."], outputs: ["styles": "Combined ranges for a text view."], tags: ["text", "style"]),
    ]
}
