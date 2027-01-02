import Foundation
import PaperEngine
import PaperModel

nonisolated struct OrigamiSourceOutput: Equatable, Hashable {
    let patch: UInt64
    let port: UInt64
}

nonisolated struct OrigamiDimensionModeTable {
    enum Node: Equatable, Hashable {
        case constant(OrigamiDimensionMode)
        case text(OrigamiSourceOutput)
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
        switch value {
        case .select, .text: return true
        case .constant, .unknown: return false
        }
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
    var comparisons: [UInt64: [[Int]]] = [:]
}

nonisolated struct OrigamiDimensionModeKey: Hashable {
    let patch: UInt64
    let port: UInt64
    let axis: Int
}

nonisolated extension OrigamiGraph.SourcePort {
    /// LayerPorts in layer_ports.h; older fields also publish these by name.
    var textInputControl: String? {
        switch tag {
        case 301: return "focus"
        case 302: return "dismiss"
        case 303: return "setText"
        case 304: return "keyboardType"
        case 306: return "keyboardTheme"
        // Enable Spellcheck, published by ios.TextField as Spellcheck Bar (tag 28400).
        case 307, 28400: return "spellcheck"
        default: break
        }
        switch name {
        case "Begin Editing": return "focus"
        case "End Editing": return "dismiss"
        case "Set Text": return "setText"
        case "Keyboard Type": return "keyboardType"
        case "Keyboard Theme", "Appearance": return "keyboardTheme"
        case "Enable Spellcheck", "Spellcheck Bar": return "spellcheck"
        default: return nil
        }
    }
}

nonisolated extension OrigamiGraph {
    // Origami sizes are typed dimensions: each axis carries a layout mode (Fixed,
    // Auto, Grow or Percent) beside its number. Tango's Size value is only two numbers, so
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
        var comparisons: [UInt64: [[Int]]] = [:]
        for id in patchOrder where nodes[id]?.kind == "origamiEqualsExactly" {
            guard let source = patches[id], let type = source.inputs.first?.type, type == 16 || type == 17 else { continue }
            let expressions = try source.inputs.map { input in
                try (0..<(type == 17 ? 2 : 1)).map { axis in
                    if let from = incoming[input.id] {
                        return try dimensionModeExpr(patch: from.patch, port: from.port, axis: axis, incoming: incoming,
                                                     table: &table, cache: &cache, visiting: &visiting, depth: 0)
                    }
                    return try literalDimensionMode(of: input, axis: axis, table: &table)
                }
            }
            let axes = expressions.joined()
            if axes.contains(where: { table.node($0) == .unknown }) {
                warnFixedComparison(id)
            }
            let dynamic = axes.contains(where: table.isDynamic)
            guard dynamic || axes.contains(where: { table.node($0) != .constant(.fixed) }) else { continue }
            nodes[id]?.kind = "origamiEqualsExactlyDimension"
            let modes = expressions.map { pair -> Value in
                let values = pair.map { Value.number(Double((initialDimensionMode($0, in: table) ?? .fixed).rawValue)) }
                return values.count == 1 ? values[0] : .array(values)
            }
            nodes[id]?.inputs["modes"] = .array(modes)
            if dynamic { comparisons[id] = expressions }
        }
        dimensionModes = OrigamiDimensionModes(table: table, plans: plans, comparisons: comparisons)
    }

    private mutating func warnFixedComparison(_ id: UInt64) {
        let name = nodes[id]?.name ?? "Equals Exactly"
        warnings.append("“\(name)” couldn’t read a sizing mode. Check the Modes input before using the result.")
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
            case .unknown, .text:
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
        if output.type == 11 {
            return table.intern(.text(.init(patch: patchID, port: portID)))
        }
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
        case 8003:
            guard let input = patch.inputs.first, let index = patch.outputs.firstIndex(where: { $0.id == portID }),
                  let component = patch.vectorIndex(tag: output.tag, input: false, index: index) else {
                return table.intern(.unknown)
            }
            if let source = incoming[input.id] {
                result = try dimensionModeExpr(patch: source.patch, port: source.port, axis: component,
                                               incoming: incoming, table: &table, cache: &cache, visiting: &visiting, depth: depth + 1)
            } else {
                result = try literalDimensionMode(of: input, axis: component, table: &table)
            }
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
            guard let range = PatchRegistry.standard.definition("origamiOptionPicker")?.variableInputs?.range,
                  range.contains(choices.count),
                  let optionPort = patches[source.patch]?.outputs.first(where: { $0.id == source.port }),
                  optionPort.signalType == .number || optionPort.type == 11 else { return table.intern(.unknown) }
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
        if let tagged = patch.inputs.first(where: { $0.tag == UInt64(axis + 1) }) {
            input = tagged
        } else if axis == 0 {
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
        guard !dimensionModes.plans.isEmpty || !dimensionModes.comparisons.isEmpty else { return }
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
        for (id, expressions) in dimensionModes.comparisons {
            guard let target = nodes[id] else { continue }
            let nodeCount = generated.count, cableCount = cables.count
            if !connectComparisonModes(expressions, target: target, cables: &cables, cache: &cache) {
                generated.removeSubrange(nodeCount...)
                cables.removeSubrange(cableCount...)
                cache.removeAll()
                warnFixedComparison(id)
            } else if let bodies = patches[id]?.bodies, !bodies.isEmpty {
                for index in nodeCount..<generated.count { generated[index].origamiBodies = bodies }
            }
        }
    }

    // Pack one mode per input, or a pair when width and height differ. The same
    // mode source can feed a layer and several comparisons without extra pickers.
    private mutating func connectComparisonModes(
        _ expressions: [[Int]], target: PatchNode, cables: inout [Connection], cache: inout [Int: PortRef]
    ) -> Bool {
        let table = dimensionModes.table
        var list = PatchNode(kind: "origamiJSONArray", position: .init(x: target.position.x - 324, y: target.position.y),
                             name: "Sizing Modes", valueType: .json, inputCount: expressions.count)
        guard case let .array(defaults) = target.inputs["modes"] else { return false }
        for (index, axes) in expressions.enumerated() {
            let item = "item\(index)"
            guard axes.contains(where: table.isDynamic) else {
                list.inputs[item] = defaults[index]
                continue
            }
            let point = Point2(x: list.position.x - 324, y: list.position.y + Double(index) * 180)
            let output: PortRef
            if axes.count == 1 || axes[0] == axes[1] {
                guard let ref = materializeDimensionMode(axes[0], table: table, at: point, cables: &cables, cache: &cache) else { return false }
                output = ref
            } else {
                var pair = PatchNode(kind: "origamiJSONArray", position: point, name: "Axis Modes", valueType: .json, inputCount: 2)
                for (axis, mode) in axes.enumerated() {
                    if table.isDynamic(mode) {
                        let position = Point2(x: point.x - 324, y: point.y + Double(axis) * 90)
                        guard let ref = materializeDimensionMode(mode, table: table, at: position, cables: &cables, cache: &cache) else { return false }
                        cables.append(.init(from: ref, to: .init(node: pair.id, port: "item\(axis)")))
                    } else {
                        pair.inputs["item\(axis)"] = defaults[index].arrayValue[axis]
                    }
                }
                generated.append(pair)
                output = .init(node: pair.id, port: "array")
            }
            cables.append(.init(from: output, to: .init(node: list.id, port: item)))
        }
        generated.append(list)
        cables.append(.init(from: .init(node: list.id, port: "array"), to: .init(node: target.id, port: "modes")))
        return true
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
        guard let value = table.node(id) else { return nil }
        if case let .text(source) = value {
            guard let ref = resolvedSourceOutput(source), let cast = textCasts[ref] else { return nil }
            return PortRef(node: cast, port: "mode")
        }
        guard case let .select(option, choices) = value,
              var optionRef = resolvedSourceOutput(option) else { return nil }
        if let cast = textCasts[optionRef] {
            optionRef = PortRef(node: cast, port: "index")
        }
        var node = PatchNode(kind: "origamiOptionPicker", position: position, name: "Size Mode", valueType: .text)
        node.inputCount = choices.count
        var nested: [(index: Int, ref: PortRef)] = []
        for (index, choice) in choices.enumerated() {
            guard let choiceValue = table.node(choice) else { return nil }
            switch choiceValue {
            case let .constant(mode):
                node.inputs["value\(index)"] = .text(mode.text)
            case .select, .text:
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
                let target = screenContainerViews[id]?.sublayer ?? view.id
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
            var liveAxis: PortRef?
            // A Screen's Layout turns its content's layout on and off while Direction picks
            // which; both reach the Sublayer Container as on a Group.
            let screen = screenContainerViews[id] != nil
            let layoutInput = screen ? patch.inputs.first(where: { $0.tag == 408 || $0.name == "Layout" }) : nil
            var liveLayout: PortRef?
            if let direction = patch.inputs.first(where: { ($0.tag == 401 || $0.name == "Direction") && connected.contains($0.id) }) {
                let layout = helper("layoutDirection")
                generated.append(layout)
                routedInputs[id, default: [:]][direction.id] = .init(node: layout.id, port: "direction")
                if layoutInput != nil { liveLayout = .init(node: layout.id, port: "layout") } else { link(layout, "layout", .layout) }
                link(layout, "axis", .axis)
                liveAxis = .init(node: layout.id, port: "axis")
            }
            if let layoutInput, connected.contains(layoutInput.id) || liveLayout != nil {
                var arrange = helper("origamiOptionPicker")
                arrange.name = "Layout"
                arrange.valueType = .text
                arrange.inputCount = 2
                arrange.position.y -= 240
                arrange.inputs["value0"] = .text("None")
                if let liveLayout {
                    cables.append(.init(from: liveLayout, to: .init(node: arrange.id, port: "value1")))
                } else {
                    arrange.inputs["value1"] = .text(setting("Direction", on: id)?.numberValue == 2 ? "Wrap" : "Stack")
                }
                if connected.contains(layoutInput.id) {
                    routedInputs[id, default: [:]][layoutInput.id] = .init(node: arrange.id, port: "option")
                } else {
                    arrange.inputs["option"] = .number(setting("Layout", on: id)?.boolValue == true ? 1 : 0)
                }
                generated.append(arrange)
                link(arrange, "value", .layout)
            }
            if let spacing = patch.inputs.first(where: \.isLayoutSpacing), connected.contains(spacing.id) || liveAxis != nil {
                var layout = helper("origamiSpacingLayout")
                let content = screenContainers[id]?.sublayer ?? layer
                layout.inputs["axis"] = content.value(.axis)
                layout.inputs["alignment"] = .point(layoutAlignment(patch))
                layout.inputs["value"] = values[spacing.id] ?? spacing.defaultValue
                if let liveAxis {
                    layout.position.y += 240
                    cables.append(.init(from: liveAxis, to: .init(node: layout.id, port: "axis")))
                }
                generated.append(layout)
                routedInputs[id, default: [:]][spacing.id] = .init(node: layout.id, port: "value")
                link(layout, "amount", .spacing)
                link(layout, "distribution", .distribution)
            }
            switch patch.prototype {
            case _ where layer.kind == .textField:
                var field = helper("textInput")
                field.layerID = layer.id
                field.origamiTextInput = true
                for port in patch.inputs {
                    guard let input = port.textInputControl else { continue }
                    if input == "keyboardType" || input == "keyboardTheme" {
                        field.inputs[input] = (values[port.id] ?? port.defaultValue)?.coerced(to: .number)
                    } else if input == "spellcheck" {
                        field.inputs[input] = (values[port.id] ?? port.defaultValue)?.coerced(to: .bool)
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
                // The open-source renderer draws the body's Blur Effect as a plain layer
                // (DRViewRenderer.mm, PRIVATE_BLUR), so an import starts with the tint alone.
                // Frosted Backdrop turns the working blur back on.
                tint.inputs["frosted"] = .bool(false)
                // Default reads Device Info; explicit Light and Dark override it.
                var device = helper("deviceInfo")
                device.position.x -= 300
                generated.append(device)
                cables.append(.init(from: .init(node: device.id, port: "dark"), to: .init(node: tint.id, port: "dark")))
                generated.append(tint)
                if let parts = visualEffectParts[id] {
                    // The body's Blur Effect takes Blur and Saturation; its Color Fill takes the
                    // tint with Fade as its own opacity, under the instance's group Opacity.
                    let blur = PatchNode.view(of: parts.blur, position: .init(x: view.position.x, y: view.position.y + 180))
                    let fill = PatchNode.view(of: parts.fill, position: .init(x: view.position.x, y: view.position.y + 360))
                    generated.append(blur)
                    generated.append(fill)
                    let wiring: [(port: String, view: NodeID, property: LayerProperty)] = [
                        ("blur", blur.id, .backgroundBlur), ("saturation", blur.id, .backgroundSaturation),
                        ("tint", fill.id, .fill), ("opacity", fill.id, .opacity),
                    ]
                    for cable in wiring {
                        cables.append(.init(from: .init(node: tint.id, port: cable.port), to: .init(node: cable.view, port: cable.property.rawValue)))
                    }
                }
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
            inputs: ["progress": "How far along the range to go.", "start": "The value at 0.", "end": "The value at 1.",
                     "colorSpace": "The space in which to blend color channels."],
            outputs: ["value": "The interpolated value."], tags: ["transition", "lerp", "interpolate", "origami"]),
        "splitInsets": PatchGuide("Separates the four sides of an inset.", inputs: ["edges": "Clockwise insets starting at the top."], outputs: ["top": "Top inset.", "right": "Right inset.", "bottom": "Bottom inset.", "left": "Left inset."], tags: ["padding", "edges"]),
        "transition3D": PatchGuide("Interpolates X, Y and Z together.", inputs: ["progress": "Fraction of the distance from Start to End.", "start": "Starting vector.", "end": "Ending vector."], outputs: ["value": "Interpolated vector."], tags: ["transition", "3d", "vector"]),
        "transition4D": PatchGuide("Blends four coordinates without clipping them to a color range.", inputs: ["progress": "Fraction of the distance from Start to End.", "start": "Starting vector.", "end": "Ending vector."], outputs: ["value": "Interpolated X, Y, Z and W."], tags: ["transition", "4d", "vector"]),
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
        "materialTint": PatchGuide("Sets the tint, blur and saturation of a material.",
            inputs: ["appearance": "0 follows Dark Mode, 1 forces light and 2 forces dark.",
                     "dark": "Connect Dark Mode from Device Info to follow the device.",
                     "fade": "At 0 the background shows through unchanged. At 1 the full material is visible.",
                     "material": "0 Ultra thin to 4 Ultra thick; absent keeps the legacy white or black tint.",
                     "frosted": "On blurs and saturates what is behind the material. Off leaves it sharp, as open-source Origami draws its Blur Effect, so only the tint shows."],
            outputs: ["color": "The tint with Fade applied to its alpha. Cable to Fill.",
                      "blur": "Cable to Background Blur. 0 while Frosted Backdrop is off.",
                      "saturation": "Cable to Background Saturation. 1 while Frosted Backdrop is off.",
                      "tint": "The tint before Fade. Cable to a Color Fill’s Fill.",
                      "opacity": "Fade held to 0–1. Cable to that Color Fill’s Opacity."],
            tags: ["material", "blur", "frosted"]),
        "shimmerProgress": PatchGuide("Dims a black layer and sweeps a soft band across it, finishing the current sweep before stopping.", inputs: ["trigger": "Turns the shimmer on; turning it off lets the current sweep finish.", "speed": "Sets the sweep duration as width ÷ speed.", "width": "Width of the shimmer layer.", "length": "Width of each half of the band as a fraction of the width."], outputs: ["progress": "Sweep progress; 0 puts the band just off the left edge.", "active": "On until the current sweep finishes.", "base": "Black fill at the base opacity the fade springs to.", "slope": "Width of each half of the band."], tags: ["shimmer", "highlight", "skeleton", "loading"]),
        "elapsedTime": PatchGuide("Shows elapsed minutes and seconds.", inputs: ["time": "Seconds since the start."], outputs: ["text": "Time in MM:SS format."], tags: ["video", "duration"]),
        "origamiDateTimeFormatter": PatchGuide("Formats a date, clock time or video position in UTC.", inputs: ["time": "Seconds since January 1, 1970. Fractions are discarded.", "format": "0–3: 12- or 24-hour time, with or without seconds. 4–10: short, medium or long date. 11: 03:20. 12: 3:20. 13: custom.", "customFormat": "A strftime pattern such as %H:%M:%S for format 13."], outputs: ["text": "The formatted time."], tags: ["video", "duration", "date", "clock"]),
        "textStyle": PatchGuide("Applies a style to a range of text. Changing the face name keeps the font’s axes. Tango draws the face by name.",
            inputs: ["start": "First UTF-16 index, counting from 0.", "length": "Number of UTF-16 units.",
                     "font": "A face name or a font object. Use Edit JSON to change the axes.",
                     "size": "Size in points.", "color": "Text color.", "background": "Color behind the text.",
                     "stroke": "Outline color.", "width": "Outline thickness.", "spacing": "Space between letters.",
                     "decoration": "Underline or strike through.", "transform": "Uppercase or lowercase."],
            outputs: ["style": "Range and attributes for Text Style Builder."], tags: ["text", "range", "variable font"]),
        "textStyles": PatchGuide("Layers text styles in input order.", inputs: ["style": "Style ranges to apply."], outputs: ["styles": "Combined ranges for a text view."], tags: ["text", "style"]),
    ]
}
