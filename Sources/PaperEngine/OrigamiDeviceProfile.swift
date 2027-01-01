import PaperModel

/// ViewerEditorLib/Devices/*.origamidevice/info.json, copyright Meta Platforms,
/// Inc. and affiliates (Apache License 2.0, see LICENSE-Origami). DEDeviceInfo
/// selects insets by interface, not physical, orientation. All landscape-default
/// devices in this catalog start at DeviceLandscapeLeft (270°).
package struct OrigamiDeviceProfile: Sendable {
    let name: String
    let scale: Double
    let radius: Double
    let mouse: Bool
    let defaultDegrees: Double
    let portrait: Value
    let landscape: Value

    private init(_ name: String, _ scale: Double, radius: Double = 0, mouse: Bool = false,
                 landscapeLeft: Bool = false, portrait: [Double] = [0, 0, 0, 0], landscape: [Double] = [0, 0, 0, 0]) {
        self.name = name
        self.scale = scale
        self.radius = radius
        self.mouse = mouse
        defaultDegrees = landscapeLeft ? 270 : 0
        self.portrait = .array(portrait.map(Value.number))
        self.landscape = .array(landscape.map(Value.number))
    }

    package static func name(for key: String) -> String {
        catalog[key.lowercased()]?.name ?? unknown.name
    }

    static let unknown = OrigamiDeviceProfile("Custom", 0)
    static let byName = Dictionary(uniqueKeysWithValues: catalog.values.map { ($0.name, $0) })
    private static let catalog: [String: OrigamiDeviceProfile] = [
        "appleprodisplayxdr": .init("Apple Pro Display XDR", 2, mouse: true, landscapeLeft: true),
        "applewatch-38mm": .init("Apple Watch 40mm", 2),
        "applewatch-42mm": .init("Apple Watch 44mm", 2),
        "appleimacpro": .init("Apple iMac Pro", 2, mouse: true, landscapeLeft: true),
        "applethunderbolt": .init("Apple Thunderbolt Display", 2, mouse: true, landscapeLeft: true),
        "dellultrasharphd": .init("Dell Ultra Sharp HD", 2, mouse: true, landscapeLeft: true),
        "dellxps15": .init("Dell XPS 15", 2, mouse: true, landscapeLeft: true),
        "galaxynote5": .init("Galaxy Note 5", 2),
        "galaxysduos": .init("Galaxy S Duos", 1),
        "galaxyy": .init("Galaxy Y", 0.75),
        "googlepixel3": .init("Google Pixel 3", 2.65),
        "googlepixelxl3": .init("Google Pixel 3 XL", 3.5),
        "googlepixel4": .init("Google Pixel 4", 2.65),
        "googlepixelxl4": .init("Google Pixel 4 XL", 3.5),
        "macbookair": .init("MacBook Air", 2, mouse: true, landscapeLeft: true),
        "macbookpro-13": .init("MacBook Pro 13\"", 2, mouse: true, landscapeLeft: true),
        "macbookpro-15": .init("MacBook Pro 15\"", 2, mouse: true, landscapeLeft: true),
        "motoe": .init("Moto E", 1.5),
        "motog": .init("Moto G", 2),
        "nexus5-3x": .init("Nexus 5", 3),
        "nexus5x": .init("Nexus 5x", 2.57),
        "nexus9": .init("Nexus 9", 2, landscapeLeft: true),
        "samsunggalaxys10+": .init("Galaxy S10+", 4, radius: 20),
        "samsunggalaxys10": .init("Galaxy S10", 4),
        "samsunggalaxys20": .init("Galaxy S20", 4, radius: 20),
        "samsunggalaxys20+": .init("Galaxy S20+", 4, radius: 20),
        "samsunggalaxys8": .init("Galaxy S9", 4),
        "sonytv": .init("Sony TV", 1, mouse: true, landscapeLeft: true),
        "sonysmartwatch": .init("Sony SmartWatch", 1.5),
        "macwindow": .init("Resizable Window", 2, mouse: true),
        "ipadair": .init("iPad Air", 2, radius: 18, landscapeLeft: true, portrait: [24, 0, 20, 0], landscape: [24, 0, 20, 0]),
        "ipadpro11": .init("iPad Pro 11\"", 2, radius: 18, landscapeLeft: true, portrait: [24, 0, 20, 0], landscape: [24, 0, 20, 0]),
        "ipadpro": .init("iPad Pro 12.9\"", 2, radius: 18, landscapeLeft: true, portrait: [24, 0, 20, 0], landscape: [24, 0, 20, 0]),
        "ipad": .init("iPad", 2, landscapeLeft: true, portrait: [20, 0, 0, 0], landscape: [20, 0, 0, 0]),
        "iphonexs max": .init("iPhone 11 Pro Max", 3, radius: 39, portrait: [44, 0, 34, 0], landscape: [0, 44, 21, 44]),
        "iphonex": .init("iPhone 11 Pro", 3, radius: 39, portrait: [44, 0, 34, 0], landscape: [0, 44, 21, 44]),
        "iphonexr": .init("iPhone 11", 2, radius: 41.5, portrait: [48, 0, 34, 0], landscape: [0, 48, 21, 48]),
        "iphone13mini": .init("iPhone 13 Mini", 2.88, radius: 44, portrait: [50, 0, 34, 0], landscape: [0, 50, 21, 50]),
        "iphone13promax": .init("iPhone 13 Pro Max", 3, radius: 53.33, portrait: [47, 0, 34, 0], landscape: [0, 47, 21, 47]),
        "iphone13pro": .init("iPhone 13 Pro", 3, radius: 47.33, portrait: [47, 0, 34, 0], landscape: [0, 47, 21, 47]),
        "iphone13": .init("iPhone 13", 3, radius: 20, portrait: [47, 0, 34, 0], landscape: [0, 47, 21, 47]),
        "iphone14plus": .init("iPhone 14 Plus", 3, radius: 53.33, portrait: [47, 0, 34, 0], landscape: [0, 47, 21, 47]),
        "iphone14promax": .init("iPhone 14 Pro Max", 3, radius: 55, portrait: [59, 0, 34, 0], landscape: [0, 59, 21, 59]),
        "iphone14pro": .init("iPhone 14 Pro", 3, radius: 55, portrait: [59, 0, 34, 0], landscape: [0, 59, 21, 59]),
        "iphone14": .init("iPhone 14", 3, radius: 47.33, portrait: [47, 0, 34, 0], landscape: [0, 47, 21, 47]),
        "iphone15plus": .init("iPhone 15 Plus", 3, radius: 55, portrait: [59, 0, 34, 0], landscape: [0, 59, 20, 59]),
        "iphone15promax": .init("iPhone 15 Pro Max", 3, radius: 55, portrait: [59, 0, 34, 0], landscape: [0, 59, 20, 59]),
        "iphone15pro": .init("iPhone 15 Pro", 3, radius: 55, portrait: [59, 0, 34, 0], landscape: [0, 59, 20, 59]),
        "iphone15": .init("iPhone 15", 3, radius: 55, portrait: [59, 0, 34, 0], landscape: [0, 59, 20, 59]),
        "iphone16plus": .init("iPhone 16 Plus", 3, radius: 55, portrait: [59, 0, 34, 0], landscape: [0, 59, 21, 59]),
        "iphone16": .init("iPhone 16", 3, radius: 55, portrait: [59, 0, 34, 0], landscape: [0, 59, 21, 59]),
        "iphone17promax": .init("iPhone 17 Pro Max", 3, radius: 62, portrait: [62, 0, 34, 0], landscape: [20, 62, 20, 62]),
        "iphone17pro": .init("iPhone 17 Pro", 3, radius: 62, portrait: [62, 0, 34, 0], landscape: [20, 62, 20, 62]),
        "iphone17": .init("iPhone 17", 3, radius: 62, portrait: [62, 0, 34, 0], landscape: [20, 62, 20, 62]),
        "iphoneair": .init("iPhone Air", 3, radius: 62, portrait: [68, 0, 34, 0], landscape: [20, 68, 20, 68]),
        "iphone6": .init("iPhone 8", 2, portrait: [20, 0, 0, 0]),
        "iphone6plus": .init("iPhone 8 Plus", 3, portrait: [20, 0, 0, 0]),
        "iphone5": .init("iPhone SE", 2, portrait: [20, 0, 0, 0]),
    ]
}
