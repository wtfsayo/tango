import PaperModel

/// BlendMode in render_layer_enums.fbs, in makeBlendModePort order. Keep the
/// original number on the view; only the renderer and the picker need the byte.
package enum OrigamiBlendMode: Int, CaseIterable, Sendable {
    case normal, darken, multiply, colorBurn, lighten, screen, colorDodge, overlay, softLight, hardLight
    case difference, exclusion, hue, saturation, color, luminosity, plusLighter, plusDarker

    package init(_ value: Value) {
        let byte = UInt8(truncatingIfNeeded: OrigamiAnimation.integer(value.numberValue))
        self = Self(rawValue: Int(byte)) ?? .normal
    }

    package var name: String {
        switch self {
        case .normal: "Normal"
        case .darken: "Darken"
        case .multiply: "Multiply"
        case .colorBurn: "Color Burn"
        case .lighten: "Lighten"
        case .screen: "Screen"
        case .colorDodge: "Color Dodge"
        case .overlay: "Overlay"
        case .softLight: "Soft Light"
        case .hardLight: "Hard Light"
        case .difference: "Difference"
        case .exclusion: "Exclusion"
        case .hue: "Hue"
        case .saturation: "Saturation"
        case .color: "Color"
        case .luminosity: "Luminosity"
        case .plusLighter: "Plus Lighter"
        case .plusDarker: "Plus Darker"
        }
    }
}
