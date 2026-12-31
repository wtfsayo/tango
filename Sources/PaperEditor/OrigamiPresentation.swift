import Foundation
import PaperEngine
import PaperModel

nonisolated extension OrigamiGraph {
    // A Size builder can combine a fixed, animated height with a growing width.
    // Numeric point cables carry the dimensions, not their layout modes.
    mutating func applyDimensionModes() throws {
        for (source, _, target, input) in connections {
            guard let builder = patches[source], builder.builtin == 8000, var layer = layers[target],
                  patches[target]?.inputs.contains(where: { $0.id == input && $0.name == "Size" }) == true else { continue }
            for port in builder.inputs where port.type == 16 {
                guard let raw = valueTables[port.id] ?? port.defaultTable, let dimension = try buffer.table(raw, 11) else { continue }
                let axis: LayerProperty = port.name == "W" ? .widthMode : .heightMode
                switch try buffer.scalar(dimension, 0, 1) {
                case 1: layer.set(axis, .text("Auto"))
                case 2: layer.set(axis, .text("Grow"))
                default: break
                }
            }
            layers[target] = layer
        }
    }

    mutating func recoverMissingTapTargets(in screen: inout Layer) {
        var count = 0
        for id in patchOrder {
            guard let patch = patches[id], patch.builtin == 7500,
                  let input = patch.inputs.first(where: { $0.name == "Layer" }),
                  let target = targets[input.id], target != 0, layers[target] == nil,
                  let tap = patch.outputs.first(where: { $0.name == "Tap" }) else { continue }
            let outgoing = connections.filter { $0.0 == id }
            guard !outgoing.isEmpty, outgoing.allSatisfy({ $0.1 == tap.id }) else { continue }
            let reset = outgoing.allSatisfy { patches[$0.2]?.name == "Turn Off" }
            let title = reset ? "Reset" : "Tap"
            var label = Layer(name: title, kind: .text)
            label.set(.text, .text(title))
            label.set(.textAlignment, .text("Center"))
            label.set(.fontSize, .number(16))
            label.set(.size, .size(.init(width: 96, height: 21)))
            label.set(.anchor, .point(.init(x: 0.5, y: 0.5)))
            var control = Layer(name: title, kind: .view, children: [label])
            control.set(.anchor, .point(.init(x: 0.5, y: 1)))
            control.set(.position, .point(.init(x: 0, y: -4 - Double(count) * 48)))
            control.set(.size, .size(.init(width: 96, height: 44)))
            control.set(.fill, .color(.white))
            control.set(.cornerRadius, .number(22))
            screen.children.append(control)
            layers[target] = control
            count += 1
            warnings.append("The target of “\(patch.name)” is missing from the source. Its tap now uses a new “\(title)” button.")
        }
    }

    mutating func connectPresentation(cables: inout [Connection]) {
        let connected = Set(connections.map { $0.3 })
        for id in patchOrder {
            guard let patch = patches[id], let view = nodes[id], let layer = layers[id] else { continue }
            func helper(_ kind: String) -> PatchNode {
                PatchNode(kind: kind, position: .init(x: view.position.x - 300, y: view.position.y))
            }
            func link(_ node: PatchNode, _ port: String, _ input: LayerProperty) {
                cables.append(.init(from: .init(node: node.id, port: port), to: .init(node: view.id, port: input.rawValue)))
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
            case "ios.TextField":
                var field = helper("textInput")
                field.layerID = layer.id
                for port in patch.inputs where port.name == "Begin Editing" || port.name == "End Editing" {
                    routedInputs[id, default: [:]][port.id] = .init(node: field.id, port: port.name == "Begin Editing" ? "focus" : "dismiss")
                }
                for port in patch.outputs where port.name == "Text" || port.name == "Editing" {
                    routedOutputs[id, default: [:]][port.id] = .init(node: field.id, port: port.name.lowercased())
                }
                generated.append(field)
            case "ios.VisualEffect":
                var tint = helper("materialTint")
                for port in patch.inputs where port.name == "Appearance" || port.name == "Fade" {
                    let key = port.name.lowercased()
                    tint.inputs[key] = values[port.id] ?? port.defaultValue
                    routedInputs[id, default: [:]][port.id] = .init(node: tint.id, port: key)
                }
                generated.append(tint)
                link(tint, "color", .fill)
            case "origami.Shimmer":
                var shimmer = helper("shimmerProgress")
                for port in patch.inputs where ["Shimmer", "Speed", "Length"].contains(port.name) {
                    let key = port.name == "Shimmer" ? "trigger" : port.name.lowercased()
                    if key != "trigger" { shimmer.inputs[key] = values[port.id] ?? port.defaultValue }
                    routedInputs[id, default: [:]][port.id] = .init(node: shimmer.id, port: key)
                }
                for port in patch.outputs where port.name == "Shimmering" {
                    routedOutputs[id, default: [:]][port.id] = .init(node: shimmer.id, port: "active")
                }
                generated.append(shimmer)
                cables.append(.init(from: .init(node: view.id, port: "frameWidth"), to: .init(node: shimmer.id, port: "width")))
                link(shimmer, "progress", .shimmer)
            default: break
            }
        }
    }
}

extension PatchGuide {
    static let origamiPresentation: [String: PatchGuide] = [
        "splitInsets": PatchGuide("Separates the four sides of an inset.", inputs: ["edges": "Clockwise insets starting at the top."], outputs: ["top": "Top inset.", "right": "Right inset.", "bottom": "Bottom inset.", "left": "Left inset."], tags: ["padding", "edges"]),
        "transition3D": PatchGuide("Interpolates X, Y and Z together.", inputs: ["progress": "Fraction of the distance from Start to End.", "start": "Starting vector.", "end": "Ending vector."], outputs: ["value": "Interpolated vector."], tags: ["transition", "3d", "vector"]),
        "edgeInsets": PatchGuide("Combines four margins in clockwise order.",
            inputs: ["top": "Space above.", "right": "Space on the right.", "bottom": "Space below.", "left": "Space on the left."],
            outputs: ["edges": "Cable to a view’s Margin."], tags: ["spacing", "margin"]),
        "keyboardInfo": PatchGuide("Measures the software keyboard in the player.", outputs: ["height": "Covered height in points, zero with a hardware keyboard."], tags: ["keyboard", "inset"]),
        "layoutDirection": PatchGuide("Switches a container’s layout and axis together.", inputs: ["direction": "0 for vertical, 1 for horizontal, 2 for grid."], outputs: ["layout": "Stack or Grid.", "axis": "The direction of the stack."], tags: ["layout", "stack"]),
        "materialTint": PatchGuide("Adds a tint to a background blur.", inputs: ["appearance": "2 for dark, otherwise light.", "fade": "Opacity of the tint."], outputs: ["color": "Cable to Fill."], tags: ["material", "blur"]),
        "shimmerProgress": PatchGuide("Runs a highlight across a view once per pulse.", inputs: ["trigger": "Starts the sweep.", "speed": "Points per second.", "width": "Width of the view.", "length": "Extra travel as a fraction of the width."], outputs: ["progress": "Position in the sweep, or −1 while idle.", "active": "On until the sweep finishes."], tags: ["shimmer", "highlight"]),
        "elapsedTime": PatchGuide("Shows elapsed minutes and seconds.", inputs: ["time": "Seconds since the start."], outputs: ["text": "Time in MM:SS format."], tags: ["video", "duration"]),
        "textStyle": PatchGuide("Applies a style to a range of text.", inputs: ["start": "First UTF-16 index.", "length": "Length of the range.", "font": "Font name.", "size": "Size in points.", "color": "Text color.", "background": "Color behind the text.", "stroke": "Outline color.", "width": "Outline thickness.", "spacing": "Space between letters.", "decoration": "Underline or strike through.", "transform": "Uppercase or lowercase."], outputs: ["style": "Range and attributes for the style builder."], tags: ["text", "range"]),
        "textStyles": PatchGuide("Layers text styles in input order.", inputs: ["style": "Style ranges to apply."], outputs: ["styles": "Combined ranges for a text view."], tags: ["text", "style"]),
    ]
}
