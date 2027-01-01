import Foundation
import PaperModel
import simd

// Origami stores TL, TR, BL, BR in a VEC4. A missing BR follows BL, not TR.
package struct OrigamiCornerRadii {
    package let arrayValue: Value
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
        let largest = max(0, tl, tr, bl, br)
        radius = largest
        mask = (tl > 0 ? 1 : 0) | (tr > 0 ? 2 : 0) | (bl > 0 ? 4 : 0) | (br > 0 ? 8 : 0)
        hasVaryingRadii = (tl > 0 && tl != largest) || (tr > 0 && tr != largest)
            || (bl > 0 && bl != largest) || (br > 0 && br != largest)
    }
}

/// Origami Layer Info's Scale: a VEC3 as X, Y, Z, in which a Y or Z of -10000 follows X.
package enum OrigamiLayerScale {
    /// What it reports with no layer to read (LayerDefaults::SCALE): the follow markers kept.
    package static let fallback: Value = .array([.number(1), .number(-10000), .number(-10000)])

    /// A drawn layer's scale with the axes that follow X filled in. Tango draws one scale
    /// on every axis.
    package static func drawn(_ scale: Double) -> Value {
        .array([.number(scale), .number(scale), .number(scale)])
    }
}

extension StandardPatches {
    public static let origamiSpatial: [PatchDefinition] = [
        PatchDefinition(kind: "origamiCornerRadii", name: "Corner Radii", category: .math,
            summary: "Converts a radius or four corner values to a radius and a rounded-corner mask.",
            inputs: [PortSpec("value", "Value", .json, .number(0))],
            outputs: [PortSpec("corners", "Corners", .array), PortSpec("radius", "Radius", .number),
                      PortSpec("mask", "Rounded Corners", .number)]
        ) { ctx in
            let radii = OrigamiCornerRadii(value: ctx.inputs[0])
            ctx.outputs[0] = radii?.arrayValue ?? .array([])
            ctx.outputs[1] = .number(radii?.radius ?? 0)
            ctx.outputs[2] = .number(Double(radii?.mask ?? 0))
        },
        PatchDefinition(kind: "origamiLayerInfo", name: "Origami Layer Info", category: .input,
            summary: "Reports an imported layer's previous layout: whether it was there, its position, size, scale and anchor.",
            outputs: [PortSpec("enabled", "Enabled", .bool),
                      PortSpec("position", "Position", .point),
                      PortSpec("size", "Size", .size),
                      PortSpec("scale", "Scale", .array, OrigamiLayerScale.fallback),
                      PortSpec("anchor", "Anchor", .point)]),
        PatchDefinition(kind: "origamiConvertPosition", name: "Convert Position", category: .math,
            summary: "Convert a position between two view coordinate systems.",
            inputs: [PortSpec("from", "From Parent", .text),
                     PortSpec("position", "Position", .array, .array([.number(0), .number(0), .number(0)])),
                     PortSpec("anchor", "Anchor", .point), PortSpec("to", "To Parent", .text),
                     PortSpec("toAnchor", "To Anchor", .point)],
            outputs: [PortSpec("position", "Position", .array), PortSpec("error", "Error", .bool)])
    ]
}

/// Coordinate readers use the last laid-out tree, just like view frame outputs.
public enum OrigamiSpatialConversion {
    private typealias M = simd_double4x4
    private struct Target {
        let world: M
        let width: Double
        let height: Double
    }
    private static func translation(_ x: Double, _ y: Double, _ z: Double) -> M {
        var m = matrix_identity_double4x4
        m.columns.3 = SIMD4(x, y, z, 1)
        return m
    }
    private static func local(_ layer: ResolvedLayer) -> M {
        let x = layer.rotationX * .pi / 180, y = layer.rotationY * .pi / 180, z = layer.rotation * .pi / 180
        let cx = cos(x), sx = sin(x), cy = cos(y), sy = sin(y), cz = cos(z), sz = sin(z), s = layer.scale
        let matrix = M(columns: (
            SIMD4(s * (cy * cz + sy * sx * sz), s * cx * sz, s * (-sy * cz + cy * sx * sz), 0),
            SIMD4(s * (-cy * sz + sy * sx * cz), s * cx * cz, s * (sy * sz + cy * sx * cz), 0),
            SIMD4(s * sy * cx, -s * sx, s * cy * cx, 0), SIMD4(0, 0, 0, 1)))
        // Convert Position resolves the pivot against (width, height, 0), so pivot Z
        // never participates in the transform, even for a layer with depth.
        let px = layer.pivot.x * layer.size.width, py = layer.pivot.y * layer.size.height
        return translation(layer.origin.x + px, layer.origin.y + py, layer.positionZ)
            * matrix * translation(-px, -py, 0)
    }
    private static func find(_ id: UUID, instance: Int?, in layer: ResolvedLayer, world: M) -> (ResolvedLayer, M)? {
        if layer.id == id, instance == nil || layer.instance == instance { return (layer, world) }
        for child in layer.children {
            if let result = find(id, instance: instance, in: child, world: world * local(child)) { return result }
        }
        return nil
    }
    private static func target(_ layer: ResolvedLayer, _ world: M) -> Target {
        Target(world: world, width: layer.size.width, height: layer.size.height)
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
        func visit(_ layer: ResolvedLayer, _ world: M) {
            if let id = fromID, layer.id == id {
                let value = target(layer, world)
                if matches.firstAny == nil { matches.firstAny = value }
                if matches.byInstance[layer.instance] == nil { matches.byInstance[layer.instance] = value }
                let instance = min(layer.instance, 9_999)
                if instance > (matches.maxInstance ?? -1) { matches.maxInstance = instance }
            }
            if let id = toID, layer.id == id {
                let value = target(layer, world)
                if matches.destinationAny == nil { matches.destinationAny = value }
                if layer.instance == 0, matches.destinationZero == nil { matches.destinationZero = value }
            }
            for child in layer.children {
                visit(child, world * local(child))
            }
        }
        visit(root, matrix_identity_double4x4)
        return matches
    }
    private static func convert(_ inputs: [Value], from: Target, to: Target) -> [Value] {
        let zero: [Value] = [.array([.number(0), .number(0), .number(0)]), .bool(true)]
        guard abs(simd_determinant(to.world)) > 1e-12 else { return zero }
        let values = inputs[1].arrayValue
        func number(_ i: Int) -> Double { values.indices.contains(i) ? values[i].numberValue : 0 }
        let a = inputs[2].pointValue, b = inputs[4].pointValue
        let p = SIMD4(number(0) + a.x * from.width, number(1) + a.y * from.height, number(2), 1)
        let result = simd_inverse(to.world) * from.world * p
        return [.array([.number((result.x - b.x * to.width).clampedFinite),
                        .number((result.y - b.y * to.height).clampedFinite), .number(result.z.clampedFinite)]), .bool(false)]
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
        let rootTarget = Target(world: matrix_identity_double4x4, width: root.size.width, height: root.size.height)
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
                return convert(inputs.map { $0[row % $0.count] }, from: from, to: to)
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
        func target(_ text: String, instance: Int) -> (ResolvedLayer, M)? {
            if text.isEmpty { return (root, matrix_identity_double4x4) }
            guard let id = UUID(uuidString: text) else { return nil }
            return find(id, instance: instance, in: root, world: matrix_identity_double4x4)
                ?? find(id, instance: nil, in: root, world: matrix_identity_double4x4)
        }
        guard inputs.count >= 5, let from = target(inputs[0].textValue, instance: instance),
              let to = target(inputs[3].textValue, instance: 0) else {
            return zero
        }
        let fromTarget = Target(world: from.1, width: from.0.size.width, height: from.0.size.height)
        let toTarget = Target(world: to.1, width: to.0.size.width, height: to.0.size.height)
        return convert(inputs, from: fromTarget, to: toTarget)
    }
}
