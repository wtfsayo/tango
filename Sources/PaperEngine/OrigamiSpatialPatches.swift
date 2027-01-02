import Foundation
import PaperModel

// Origami stores TL, TR, BL, BR in a VEC4. A missing BR follows BL, not TR.
package struct OrigamiCornerRadii {
    package let arrayValue: Value
    /// TL, TR, BL and BR with every -10000 replaced by the corner it follows: what
    /// `LayerProperty.cornerRadii` holds.
    package let radiiValue: Value
    package let radius: Double
    package let mask: Int
    package let hasVaryingRadii: Bool

    package init?(value: Value) {
        let corners: [Value]
        switch value {
        case let .color(v): corners = [v.red, v.green, v.blue, v.alpha].map(Value.number)
        case let .array(items) where items.count == 4: corners = items
        case .number: corners = Array(repeating: value, count: 4)
        default: return nil
        }
        let tl = corners[0].numberValue
        let tr = corners[1].numberValue == -10000 ? tl : corners[1].numberValue
        let bl = corners[2].numberValue == -10000 ? tl : corners[2].numberValue
        let br = corners[3].numberValue == -10000 ? bl : corners[3].numberValue
        arrayValue = .array(corners)
        radiiValue = .array([tl, tr, bl, br].map(Value.number))
        let largest = max(0, tl, tr, bl, br)
        radius = largest
        mask = (tl > 0 ? 1 : 0) | (tr > 0 ? 2 : 0) | (bl > 0 ? 4 : 0) | (br > 0 ? 8 : 0)
        hasVaryingRadii = (tl > 0 && tl != largest) || (tr > 0 && tr != largest)
            || (bl > 0 && bl != largest) || (br > 0 && br != largest)
    }
}

/// Origami's layer Scale (LayerPorts::Scale) and Layer Info's report of it: a VEC3 as X, Y,
/// Z, in which a Y or Z of -10000 follows X.
package enum OrigamiLayerScale {
    /// What it reports with no layer to read (LayerDefaults::SCALE): the follow markers kept.
    package static let fallback: Value = .array([.number(1), .number(auto), .number(auto)])

    /// The Scale port's TypeInfo::AutoSentinelValue: an axis holding it follows X.
    package static let auto = -10000.0

    /// Whether an axis holds the auto marker, compared as `FloatsEqual` does in
    /// `_resolveSingleComponentFromDependencyVector`.
    package static func isAuto(_ axis: Double) -> Bool {
        let difference = abs(axis - auto)
        return difference < .ulpOfOne * abs(axis + auto) || difference < .leastNormalMagnitude
    }

    /// A drawn layer's scale with the axes that follow X filled in (`ResolvedLayer.scaleAxes`).
    package static func drawn(_ axes: SIMD3<Double>) -> Value {
        .array([.number(axes.x), .number(axes.y), .number(axes.z)])
    }
}

/// Origami's Layer port on Interaction and Layer Info. Unwired, the patch reads the view it
/// is attached to; a cable names the layer each frame by its ID as text, and an empty
/// name is the root, as Origami's empty layer path is.
package enum OrigamiLayerTarget {
    package static let port = "layer"
}

extension PatchNode {
    package mutating func remapLayerInputs(_ map: (LayerID) -> LayerID?) {
        func remap(_ port: String) {
            guard case let .text(value)? = inputs[port], let id = UUID(uuidString: value),
                  let target = map(id) else { return }
            inputs[port] = .text(target.uuidString)
        }
        switch kind {
        case "origamiSnapshot", "origamiGesture":
            remap(OrigamiLayerTarget.port)
        case "origamiConvertPosition":
            remap("from")
            remap("to")
        default:
            if OrigamiImageDetection.Kind(rawValue: kind) != nil { remap(OrigamiLayerTarget.port) }
            if let origamiLayerInputs { for port in origamiLayerInputs { remap(port) } }
        }
    }
}

extension StandardPatches {
    public static let origamiSpatial: [PatchDefinition] = [
        PatchDefinition(kind: "origamiCornerRadii", name: "Corner Radii", category: .math,
            summary: "Converts a radius or four corner values to each corner's radius, the largest radius and a rounded-corner mask.",
            inputs: [PortSpec("value", "Value", .json, .number(0))],
            outputs: [PortSpec("corners", "Corners", .array), PortSpec("radius", "Radius", .number),
                      PortSpec("mask", "Rounded Corners", .number)]
        ) { ctx in
            let radii = OrigamiCornerRadii(value: ctx.inputs[0])
            ctx.outputs[0] = radii?.radiiValue ?? .array([])
            ctx.outputs[1] = .number(radii?.radius ?? 0)
            ctx.outputs[2] = .number(Double(radii?.mask ?? 0))
        },
        PatchDefinition(kind: "origamiLayerInfo", name: "Origami Layer Info", category: .input,
            summary: "Reports whether an imported view was in the previous layout, along with its position, size, scale, anchor and parent.",
            inputs: [PortSpec(OrigamiLayerTarget.port, "Layer", .text, .text(""))],
            outputs: [PortSpec("enabled", "Enabled", .bool),
                      PortSpec("position", "Position", .point),
                      PortSpec("size", "Size", .size),
                      PortSpec("scale", "Scale", .array, OrigamiLayerScale.fallback),
                      PortSpec("anchor", "Anchor", .point),
                      PortSpec("parent", "Parent", .text)]),
        PatchDefinition(kind: "origamiConvertPosition", name: "Convert Position", category: .math,
            summary: "Convert a position between two view coordinate systems.",
            inputs: [PortSpec("from", "From Parent", .text),
                     PortSpec("position", "Position", .array, .array([.number(0), .number(0), .number(0)])),
                     PortSpec("anchor", "Anchor", .point), PortSpec("to", "To Parent", .text),
                     PortSpec("toAnchor", "To Anchor", .point)],
            outputs: [PortSpec("position", "Position", .array), PortSpec("error", "Error", .bool)])
    ]
}

/// Convert Position walks both paths only as far as their common ancestor.
public enum OrigamiSpatialConversion {

    /// One level below the root: which child of its parent the layer is, and the layer.
    private struct Step {
        let index: Int
        let layer: ResolvedLayer
    }
    private struct Target {
        /// From the root's child down to the layer itself; empty for the root.
        let steps: [Step]
        let width: Double
        let height: Double
    }

    private static func transform(_ steps: ArraySlice<Step>, screenWidth: Double) -> OrigamiTouchLocation.Mat4 {
        var running = OrigamiTouchLocation.identity
        for step in steps.reversed() {
            OrigamiTouchLocation.accumulate(step.layer, screenWidth: screenWidth, into: &running)
        }
        return running
    }

    private static func find(_ id: UUID, instance: Int?, in root: ResolvedLayer) -> Target? {
        var steps: [Step] = []
        func visit(_ layer: ResolvedLayer) -> Target? {
            if layer.id == id, instance == nil || layer.instance == instance {
                return Target(steps: steps, width: layer.size.width, height: layer.size.height)
            }
            for (index, child) in layer.children.enumerated() {
                steps.append(Step(index: index, layer: child))
                defer { steps.removeLast() }
                if let result = visit(child) { return result }
            }
            return nil
        }
        return visit(root)
    }
    private static func maxInstance(of id: UUID, in layer: ResolvedLayer) -> Int? {
        var result: Int?
        func visit(_ layer: ResolvedLayer) {
            if layer.id == id {
                let instance = min(layer.instance, 9_999)
                if instance > (result ?? -1) { result = instance }
            }
            for child in layer.children { visit(child) }
        }
        visit(layer)
        return result
    }
    private struct Matches {
        var firstAny: Target?
        var byInstance: [Int: Target] = [:]
        var maxInstance: Int?
        var destinationZero: Target?
        var destinationAny: Target?
    }
    private static func resolve(fromID: UUID?, toID: UUID?, in root: ResolvedLayer) -> Matches {
        var matches = Matches()
        guard fromID != nil || toID != nil else { return matches }
        var steps: [Step] = []
        func visit(_ layer: ResolvedLayer) {
            if let id = fromID, layer.id == id {
                let value = Target(steps: steps, width: layer.size.width, height: layer.size.height)
                if matches.firstAny == nil { matches.firstAny = value }
                if matches.byInstance[layer.instance] == nil { matches.byInstance[layer.instance] = value }
                let instance = min(layer.instance, 9_999)
                if instance > (matches.maxInstance ?? -1) { matches.maxInstance = instance }
            }
            if let id = toID, layer.id == id {
                let value = Target(steps: steps, width: layer.size.width, height: layer.size.height)
                if matches.destinationAny == nil { matches.destinationAny = value }
                if layer.instance == 0, matches.destinationZero == nil { matches.destinationZero = value }
            }
            for (index, child) in layer.children.enumerated() {
                steps.append(Step(index: index, layer: child))
                visit(child)
                steps.removeLast()
            }
        }
        visit(root)
        return matches
    }
    private static func convert(_ inputs: [Value], from: Target, to: Target, screenWidth: Double) -> [Value] {
        var shared = 0
        while shared < from.steps.count, shared < to.steps.count,
              from.steps[shared].index == to.steps[shared].index {
            shared += 1
        }
        let fromToAncestor = transform(from.steps[shared...], screenWidth: screenWidth)
        let toToAncestor = transform(to.steps[shared...], screenWidth: screenWidth)
        let values = inputs[1].arrayValue
        func number(_ i: Int) -> Double { values.indices.contains(i) ? values[i].numberValue : 0 }
        let a = inputs[2].pointValue, b = inputs[4].pointValue
        var position = SIMD3(number(0), number(1), number(2))
        position.x += from.width * a.x
        position.y += from.height * a.y
        position = OrigamiTouchLocation.apply(fromToAncestor, position)
        position = OrigamiTouchLocation.apply(OrigamiTouchLocation.invert(toToAncestor), position)
        position.x -= to.width * b.x
        position.y -= to.height * b.y
        return [.array([.number(position.x.clampedFinite), .number(position.y.clampedFinite),
                        .number(position.z.clampedFinite)]), .bool(false)]
    }
    /// A Map View measures its own basis in each copy. Unlike a standalone Convert
    /// Position (which always targets copy zero), the destination is the repeated end.
    static func mapProbeRows(_ inputs: [[Value]], layer: LayerID, copy: Int?, in root: ResolvedLayer) -> [[Value]] {
        guard !inputs.contains(where: \.isEmpty) else { return [] }
        let screen = Target(steps: [], width: root.size.width, height: root.size.height)
        let matches = resolve(fromID: layer, toID: nil, in: root)
        let count = max(inputs.map(\.count).max() ?? 1, copy == nil ? (matches.maxInstance ?? 0) + 1 : 1)
        return (0..<count).map { row in
            guard let target = matches.byInstance[copy ?? row] else {
                return [.array([.number(0), .number(0), .number(0)]), .bool(true)]
            }
            return convert(inputs.map { $0[row % $0.count] }, from: screen, to: target, screenWidth: root.size.width)
        }
    }

    /// One row per repetition of the `from` layer, or per input loop, as Origami's
    /// Convert Position patch does. On the first frame there is no laid-out tree yet,
    /// so every row reports the error and a zero position.
    public static func rows(_ inputs: [[Value]], in root: ResolvedLayer, firstFrame: Bool = false) -> [[Value]] {
        let count = inputs.contains(where: \.isEmpty) ? 0 : (inputs.map(\.count).max() ?? 1)
        guard count > 0 else { return [] }
        let zero: [Value] = [.array([.number(0), .number(0), .number(0)]), .bool(true)]
        if firstFrame { return Array(repeating: zero, count: count) }
        guard inputs.count >= 5 else { return Array(repeating: zero, count: count) }
        let screenWidth = root.size.width
        let rootTarget = Target(steps: [], width: root.size.width, height: root.size.height)
        if inputs[0].count == 1, inputs[3].count == 1 {
            let fromText = inputs[0][0].textValue
            let toText = inputs[3][0].textValue
            let fromRoot = fromText.isEmpty
            let toRoot = toText.isEmpty
            let fromID = fromRoot ? nil : UUID(uuidString: fromText)
            let toID = toRoot ? nil : UUID(uuidString: toText)
            let matches = resolve(fromID: fromID, toID: toID, in: root)
            var rows = count
            if let instance = matches.maxInstance {
                rows = max(rows, instance + 1)
            }
            let to: Target? = toRoot ? rootTarget : (matches.destinationZero ?? matches.destinationAny)
            return (0..<rows).map { row in
                let from: Target? = fromRoot ? rootTarget : (matches.byInstance[row] ?? matches.firstAny)
                guard let from, let to else { return zero }
                return convert(inputs.map { $0[row % $0.count] }, from: from, to: to, screenWidth: screenWidth)
            }
        }
        var rows = count
        if inputs.first?.count == 1, let id = UUID(uuidString: inputs[0][0].textValue),
           let instance = maxInstance(of: id, in: root) {
            rows = max(rows, instance + 1)
        }
        return (0..<rows).map { row in
            convert(inputs.map { $0[row % $0.count] }, in: root, instance: row)
        }
    }
    public static func convert(
        _ inputs: [Value], in root: ResolvedLayer, instance: Int = 0, firstFrame: Bool = false
    ) -> [Value] {
        let zero: [Value] = [.array([.number(0), .number(0), .number(0)]), .bool(true)]
        if firstFrame { return zero }
        func target(_ text: String, instance: Int) -> Target? {
            if text.isEmpty { return Target(steps: [], width: root.size.width, height: root.size.height) }
            guard let id = UUID(uuidString: text) else { return nil }
            return find(id, instance: instance, in: root) ?? find(id, instance: nil, in: root)
        }
        guard inputs.count >= 5, let from = target(inputs[0].textValue, instance: instance),
              let to = target(inputs[3].textValue, instance: 0) else {
            return zero
        }
        return convert(inputs, from: from, to: to, screenWidth: root.size.width)
    }
}
