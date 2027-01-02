import PaperModel

extension StandardPatches {
    // Spec 6.1. ios.iOSSystemColors selects two keys in Apple System Colors.json.
    // Appearance is an ordinary Option Picker, not a device subscription.
    static let origamiIOSSystemColors: PatchDefinition = {
        func rgb(_ r: Int, _ g: Int, _ b: Int, _ alpha: Double = 1) -> ColorValue {
            // JSON File reads the archived decimal 0.039215686274509803 through
            // Foundation as one ULP below 10/255. Keep that value on color cables.
            func channel(_ byte: Int) -> Double { byte == 10 ? 0.039215686274509796 : Double(byte) / 255 }
            return ColorValue(red: channel(r), green: channel(g), blue: channel(b), alpha: alpha)
        }
        let palette: [(name: String, light: ColorValue, dark: ColorValue)] = [
            ("White", .white, .white), ("Black", .black, .black),
            ("Red", rgb(255, 59, 48), rgb(255, 69, 58)),
            ("Orange", rgb(255, 149, 0), rgb(255, 159, 10)),
            ("Yellow", rgb(255, 204, 0), rgb(255, 214, 10)),
            ("Green", rgb(52, 199, 89), rgb(48, 209, 88)),
            ("Mint", rgb(0, 199, 190), rgb(102, 212, 207)),
            ("Teal", rgb(48, 176, 199), rgb(64, 200, 224)),
            ("Cyan", rgb(50, 173, 230), rgb(100, 210, 255)),
            ("Blue", rgb(0, 122, 255), rgb(10, 132, 255)),
            ("Indigo", rgb(88, 86, 214), rgb(94, 92, 230)),
            ("Purple", rgb(175, 82, 222), rgb(191, 90, 242)),
            ("Pink", rgb(255, 45, 85), rgb(255, 55, 95)),
            ("Brown", rgb(162, 132, 94), rgb(172, 142, 104)),
            ("Gray", rgb(142, 142, 147), rgb(142, 142, 147)),
            ("Gray 2", rgb(174, 174, 178), rgb(99, 99, 102)),
            ("Gray 3", rgb(199, 199, 204), rgb(72, 72, 74)),
            ("Gray 4", rgb(209, 209, 214), rgb(58, 58, 60)),
            ("Gray 5", rgb(229, 229, 234), rgb(44, 44, 46)),
            ("Gray 6", rgb(242, 242, 247), rgb(28, 28, 30)),
            ("Primary Fill", rgb(120, 120, 128, 0.2), rgb(120, 120, 128, 0.36)),
            ("Secondary Fill", rgb(120, 120, 128, 0.16), rgb(120, 120, 128, 0.3)),
            ("Tertiary Fill", rgb(120, 120, 128, 0.12), rgb(120, 120, 128, 0.24)),
            ("Quarternary Fill", rgb(116, 116, 128, 0.08), rgb(116, 116, 128, 0.18)),
            ("Secondary Label", rgb(60, 60, 76, 0.6), rgb(235, 235, 245, 0.6)),
            ("Tertiary Label", rgb(60, 60, 76, 0.3), rgb(235, 235, 245, 0.3)),
            ("Quarternary Label", rgb(60, 60, 76, 0.18), rgb(235, 235, 245, 0.16)),
            ("Disabled", rgb(153, 153, 153), rgb(117, 117, 117)),
        ]
        return PatchDefinition(
            kind: "origamiIOSSystemColors", name: "iOS System Colors", category: .utility,
            summary: "Picks an iOS system color by name for light or dark appearance.",
            inputs: [PortSpec("color", "Color", .number, options: palette.map(\.name)),
                     PortSpec("appearance", "Appearance", .number, options: ["Light", "Dark"])],
            outputs: [PortSpec("color", "", .color)]
        ) { ctx in
            let index = min(max(OrigamiAnimation.integer(ctx.number(0)), 0), palette.count - 1)
            let entry = palette[index]
            ctx.outputs[0] = .color(OrigamiAnimation.integer(ctx.number(1)) > 0 ? entry.dark : entry.light)
        }
    }()
}
