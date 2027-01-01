/// Origami’s console labels. Several distinct representations travel through the same
/// Tango port. Keep the imported one only while the author still uses that port type.
package enum OrigamiLogType: String, Codable, Sendable {
    case float = "FLOAT", integer = "INTEGER", boolean = "BOOLEAN", string = "STRING"
    case vec2 = "VEC2", vec3 = "VEC3", vec4 = "VEC4", color = "COLOR"
    case unstructured = "UNSTRUCTURED", path = "PATH", textAttributes = "TEXT_ATTRIBUTES"
    case layerEffects = "LAYER_EFFECTS", spacing = "SPACING", spacingPair = "SPACING_VEC2"
    case dimension = "DIMENSION", dimensionPair = "DIMENSION_VEC2"
    case patchIndexPath = "PATCH_INDEX_PATH", rawData = "RAW_DATA"

    package static func native(_ port: PortType) -> Self {
        switch port {
        case .number: .float
        case .bool, .pulse: .boolean
        case .text: .string
        case .point, .size: .vec2
        case .color: .color
        case .array, .json: .unstructured
        }
    }

    package func accepts(_ port: PortType) -> Bool {
        switch self {
        case .integer, .dimension: port == .number
        case .dimensionPair: port == .size
        case .vec4: port == .array || port == .color
        case .vec3, .path, .textAttributes, .layerEffects, .spacing, .spacingPair, .patchIndexPath: port == .array
        case .rawData: port == .text
        default: self == Self.native(port)
        }
    }
}
