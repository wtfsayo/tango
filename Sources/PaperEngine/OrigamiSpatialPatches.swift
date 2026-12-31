import Foundation
import PaperModel
import simd

extension StandardPatches {
    public static let origamiSpatial: [PatchDefinition] = [
        PatchDefinition(kind: "origamiLayerInfo", name: "Origami Layer Info", category: .input,
            summary: "Reports an imported layer's previous layout: whether it was there, its position, size and anchor.",
            outputs: [PortSpec("enabled", "Enabled", .bool),
                      PortSpec("position", "Position", .point),
                      PortSpec("size", "Size", .size),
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
        let px = layer.pivot.x * layer.size.width, py = layer.pivot.y * layer.size.height, pz = layer.pivotZ
        return translation(layer.origin.x + px, layer.origin.y + py, layer.positionZ + pz)
            * matrix * translation(-px, -py, -pz)
    }
    private static func find(_ id: UUID, instance: Int?, in layer: ResolvedLayer, world: M) -> (ResolvedLayer, M)? {
        if layer.id == id, instance == nil || layer.instance == instance { return (layer, world) }
        for child in layer.children {
            if let result = find(id, instance: instance, in: child, world: world * local(child)) { return result }
        }
        return nil
    }
    public static func convert(_ inputs: [Value], in root: ResolvedLayer, instance: Int = 0) -> [Value] {
        func target(_ text: String, instance: Int) -> (ResolvedLayer, M)? {
            if text.isEmpty { return (root, matrix_identity_double4x4) }
            guard let id = UUID(uuidString: text) else { return nil }
            return find(id, instance: instance, in: root, world: matrix_identity_double4x4)
                ?? find(id, instance: nil, in: root, world: matrix_identity_double4x4)
        }
        guard inputs.count >= 5, let from = target(inputs[0].textValue, instance: instance),
              let to = target(inputs[3].textValue, instance: 0),
              abs(simd_determinant(to.1)) > 1e-12 else {
            return [.array([.number(0), .number(0), .number(0)]), .bool(true)]
        }
        let values = inputs[1].arrayValue
        func number(_ i: Int) -> Double { values.indices.contains(i) ? values[i].numberValue : 0 }
        let a = inputs[2].pointValue, b = inputs[4].pointValue
        let p = SIMD4(number(0) + a.x * from.0.size.width, number(1) + a.y * from.0.size.height, number(2), 1)
        let result = simd_inverse(to.1) * from.1 * p
        return [.array([.number((result.x - b.x * to.0.size.width).clampedFinite),
                        .number((result.y - b.y * to.0.size.height).clampedFinite), .number(result.z.clampedFinite)]), .bool(false)]
    }
}
