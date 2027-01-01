#if os(macOS)
import PaperEngine

extension OrigamiBlendMode {
    /// DRLayerPropertyConfigurator.toCABlendModeFilterName leaves both Plus modes unfiltered.
    var compositingFilter: String? {
        switch self {
        case .normal, .plusLighter, .plusDarker: nil
        case .darken: "darkenBlendMode"
        case .multiply: "multiplyBlendMode"
        case .colorBurn: "colorBurnBlendMode"
        case .lighten: "lightenBlendMode"
        case .screen: "screenBlendMode"
        case .colorDodge: "colorDodgeBlendMode"
        case .overlay: "overlayBlendMode"
        case .softLight: "softLightBlendMode"
        case .hardLight: "hardLightBlendMode"
        case .difference: "differenceBlendMode"
        case .exclusion: "exclusionBlendMode"
        case .hue: "hueBlendMode"
        case .saturation: "saturationBlendMode"
        case .color: "colorBlendMode"
        case .luminosity: "luminosityBlendMode"
        }
    }
}
#endif
