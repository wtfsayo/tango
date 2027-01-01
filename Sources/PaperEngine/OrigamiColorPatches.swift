import CoreGraphics
import Foundation
import PaperModel

/// The space an Origami color patch reads and writes components in. Origami shows them in
/// the display's space (Display P3) unless the person chose sRGB; Tango's colors are sRGB,
/// so the patches convert where a color enters or leaves them.
public enum OrigamiColorSpace: String, Sendable, CaseIterable {
    case sRGB = "sRGB"
    case displayP3 = "Display P3"

    // Extended spaces keep out-of-gamut components, so splitting a built color recovers them.
    // In gamut they convert exactly as the importer converts Origami's literal colors.
    private static let source = CGColorSpace(name: CGColorSpace.extendedDisplayP3)!
    private static let target = CGColorSpace(name: CGColorSpace.extendedSRGB)!

    /// The space a patch's Color Space input names; anything else is sRGB.
    public init(_ value: Value?) {
        self = value.flatMap { Self(rawValue: $0.textValue) } ?? .sRGB
    }

    /// Tango's color for components Origami reads in this space.
    public func color(fromSource value: ColorValue) -> ColorValue {
        guard self == .displayP3, let converted = Self.convert(value, from: Self.source, to: Self.target) else { return value }
        return converted
    }

    /// The components Origami would read from a Tango color in this space. CoreGraphics
    /// converts in single precision, off by up to 3e-6 there and back, so the result is
    /// rounded to five decimal places: a built 0.5 comes back as 0.5, and rounds to the same
    /// hex digit, rather than as 0.4999999.
    public func sourceComponents(of value: ColorValue) -> ColorValue {
        guard self == .displayP3, var converted = Self.convert(value, from: Self.target, to: Self.source) else { return value }
        func snapped(_ component: Double) -> Double {
            abs(component) < 1_000_000 ? (component * 100_000).rounded() / 100_000 : component
        }
        converted.red = snapped(converted.red)
        converted.green = snapped(converted.green)
        converted.blue = snapped(converted.blue)
        return converted
    }

    /// Grays are the same in both spaces, as in the importer; alpha is never converted.
    private static func convert(_ value: ColorValue, from: CGColorSpace, to: CGColorSpace) -> ColorValue? {
        guard value.red != value.green || value.green != value.blue,
              value.red.isFinite, value.green.isFinite, value.blue.isFinite,
              let color = CGColor(colorSpace: from, components: [value.red, value.green, value.blue, 1]),
              let rgb = color.converted(to: to, intent: .relativeColorimetric, options: nil)?.components,
              rgb.count >= 3 else { return nil }
        return ColorValue(red: Double(rgb[0]), green: Double(rgb[1]), blue: Double(rgb[2]), alpha: value.alpha)
    }
}

/// Origami's color conversions, after `diamond/foundation/color_utils.cpp`, copyright Meta
/// Platforms, Inc. and affiliates and licensed under the Apache License 2.0 (see
/// LICENSE-Origami). Components are 0–1 fractions in the patch's color space.
package enum OrigamiColorMath {
    /// `HSLATORGBA`: the hue wraps once, the channels of a chromatic color are clamped, and
    /// a gray (saturation exactly 0) takes the lightness as it is. Alpha is never clamped.
    /// Each product is fused into the sum or difference of its expression, as clang's
    /// default `-ffp-contract=on` compiles Origami's source.
    package static func rgb(hue h: Double, saturation s: Double, lightness l: Double, alpha: Double) -> ColorValue {
        guard s != 0 else { return ColorValue(red: l, green: l, blue: l, alpha: alpha) }
        func channel(_ p: Double, _ q: Double, _ hue: Double) -> Double {
            var t = hue
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6.0 { return p.addingProduct((q - p) * 6.0, t) }
            if t < 1.0 / 2.0 { return q }
            if t < 2.0 / 3.0 { return p.addingProduct((q - p) * (2.0 / 3.0 - t), 6.0) }
            return p
        }
        let q = l < 0.5 ? l * (1 + s) : (l + s).addingProduct(-l, s)
        let p = (-q).addingProduct(2.0, l)
        func clamped(_ value: Double) -> Double { min(max(value, 0), 1) }
        return ColorValue(red: clamped(channel(p, q, h + 1.0 / 3.0)), green: clamped(channel(p, q, h)),
                          blue: clamped(channel(p, q, h - 1.0 / 3.0)), alpha: alpha)
    }

    /// `RGBATOHSLA`, components unclamped, as Origami reads them.
    package static func hsl(_ color: ColorValue) -> (hue: Double, saturation: Double, lightness: Double, alpha: Double) {
        let r = color.red, g = color.green, b = color.blue
        let high = max(max(r, g), b), low = min(min(r, g), b)
        let l = (high + low) / 2
        guard high != low else { return (0, 0, l, color.alpha) }
        let d = high - low
        let s = l > 0.5 ? d / (2 - high - low) : d / (high + low)
        var h: Double
        if high == r {
            h = (g - b) / d + (g < b ? 6 : 0)
        } else if high == g {
            h = (b - r) / d + 2
        } else {
            h = (r - g) / d + 4
        }
        h /= 6
        return (h, s, l, color.alpha)
    }

    /// `HEXTORGBA`: an optional leading `#`, then 3, 6 or 8 hex digits (the 8th pair is
    /// alpha). Anything else, spaces included, is opaque black.
    package static func color(hex text: String) -> ColorValue {
        var bytes = Array(text.utf8)
        if bytes.first == UInt8(ascii: "#") { bytes.removeFirst() }
        func value(_ byte: UInt8) -> Int? {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): Int(byte - UInt8(ascii: "0"))
            case UInt8(ascii: "A")...UInt8(ascii: "F"): Int(byte - UInt8(ascii: "A")) + 10
            case UInt8(ascii: "a")...UInt8(ascii: "f"): Int(byte - UInt8(ascii: "a")) + 10
            default: nil
            }
        }
        guard bytes.allSatisfy({ value($0) != nil }) else { return .black }
        if bytes.count == 3 { bytes = bytes.flatMap { [$0, $0] } }
        guard bytes.count == 6 || bytes.count == 8 else { return .black }
        func pair(_ index: Int) -> Double { Double(value(bytes[index])! * 16 + value(bytes[index + 1])!) / 255.0 }
        return ColorValue(red: pair(0), green: pair(2), blue: pair(4), alpha: bytes.count == 8 ? pair(6) : 1)
    }

    /// Color to Hex: each channel clamped, scaled to 255 and rounded half away from zero.
    /// Alpha is ignored.
    package static func hex(_ color: ColorValue) -> String {
        func byte(_ component: Double) -> Int { Int((component.clampedFinite(0...1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(color.red), byte(color.green), byte(color.blue))
    }
}

// Origami's color builders and splitters (builtins 8006–8011, Engine/builtins/color_patches.cpp).
extension StandardPatches {
    static let colorSpacePort = PortSpec("colorSpace", "Color Space", .text, .text(OrigamiColorSpace.sRGB.rawValue),
                                                 options: OrigamiColorSpace.allCases.map(\.rawValue))

    /// Runs `row` once per loop index. Builders with several component inputs run at least
    /// once, reading 0 from an empty loop, as Origami does; a single input's loop is followed
    /// exactly, so an empty one empties the outputs. Color Space is not Origami's and never
    /// sets the count.
    private static func colorLoop(
        components: Int, atLeastOnce: Bool, _ row: @escaping @Sendable (_ read: (Int) -> Value?, _ space: OrigamiColorSpace) -> [Value]
    ) -> @Sendable (inout LoopContext) -> Void {
        { ctx in
            let counted = ctx.inputs.prefix(components).map(\.count).max() ?? 0
            let count = atLeastOnce ? max(1, counted) : counted
            let inputs = ctx.inputs
            ctx.outputs = (0..<count).map { index in
                func read(_ port: Int) -> Value? {
                    let loop = inputs[port]
                    return loop.isEmpty ? nil : loop[index % loop.count]
                }
                return row(read, OrigamiColorSpace(read(components)))
            }
        }
    }

    static let origamiColor: [PatchDefinition] = [
        PatchDefinition(kind: "origamiAccentColor", name: "Accent Color", category: .utility,
            summary: "Keeps the stored accent color and the original image binding. The image isn’t sampled.",
            inputs: [PortSpec("image", "Image", .text), PortSpec("value", "Stored Color", .color, .color(.clear))],
            outputs: [PortSpec("value", "Color", .color)]
        ).wholeLoop { ctx in
            // The OSS evaluator reads the output default even for an empty or repeated Image.
            ctx.outputs = ctx.inputs[1].map { [$0] }
        },
        PatchDefinition(kind: "origamiVectorToColor", name: "Vector to Color", category: .utility,
            summary: "Reads a four-component vector as red, green, blue and alpha without clipping.",
            inputs: [PortSpec("vector", "Vector", .array), colorSpacePort],
            outputs: [PortSpec("color", "Color", .color)]
        ).wholeLoop(colorLoop(components: 1, atLeastOnce: false) { read, space in
            let parts = OrigamiVec4.read(read(0) ?? .array([])).arrayValue
            let color = ColorValue(red: parts[0].numberValue, green: parts[1].numberValue,
                                   blue: parts[2].numberValue, alpha: parts[3].numberValue)
            return [.color(space.color(fromSource: color))]
        }),
        PatchDefinition(kind: "origamiColorToVector", name: "Color to Vector", category: .utility,
            summary: "Keeps red, green, blue and alpha together as one four-component vector.",
            inputs: [PortSpec("color", "Color", .color), colorSpacePort],
            outputs: [PortSpec("vector", "Vector", .array)]
        ).wholeLoop(colorLoop(components: 1, atLeastOnce: false) { read, space in
            [OrigamiVec4.read(.color(space.sourceComponents(of: read(0)?.colorValue ?? .clear)))]
        }),
        PatchDefinition(kind: "origamiRGBColor", name: "RGB Color", category: .utility,
            summary: "Builds a color from red, green, blue and alpha fractions, each clamped to 0–1.",
            inputs: [PortSpec("red", "Red", .number), PortSpec("green", "Green", .number), PortSpec("blue", "Blue", .number),
                     PortSpec("alpha", "Alpha", .number, .number(1)), colorSpacePort],
            outputs: [PortSpec("color", "Color", .color, .color(.black))]
        ).wholeLoop(colorLoop(components: 4, atLeastOnce: true) { read, space in
            func channel(_ port: Int) -> Double { (read(port)?.numberValue ?? 0).clampedFinite(0...1) }
            return [.color(space.color(fromSource: ColorValue(red: channel(0), green: channel(1), blue: channel(2), alpha: channel(3))))]
        }),
        PatchDefinition(kind: "origamiHSLColor", name: "HSL Color", category: .utility,
            summary: "Builds a color from hue, saturation, lightness and alpha fractions.",
            inputs: [PortSpec("hue", "Hue", .number, .number(0.5)), PortSpec("saturation", "Saturation", .number, .number(1)),
                     PortSpec("lightness", "Lightness", .number, .number(0.5)), PortSpec("alpha", "Alpha", .number, .number(1)),
                     colorSpacePort],
            outputs: [PortSpec("color", "Color", .color, .color(ColorValue(red: 0, green: 1, blue: 1)))]
        ).wholeLoop(colorLoop(components: 4, atLeastOnce: true) { read, space in
            func component(_ port: Int) -> Double { (read(port)?.numberValue ?? 0).clampedFinite }
            var color = OrigamiColorMath.rgb(hue: component(0), saturation: component(1), lightness: component(2), alpha: component(3))
            color = ColorValue(red: color.red.clampedFinite, green: color.green.clampedFinite,
                               blue: color.blue.clampedFinite, alpha: color.alpha)
            return [.color(space.color(fromSource: color))]
        }),
        PatchDefinition(kind: "origamiHexColor", name: "Hex Color", category: .utility,
            summary: "Builds a color from #RGB, #RRGGBB or #RRGGBBAA text. Anything else is opaque black.",
            inputs: [PortSpec("hex", "Hex", .text, .text("#FFFFFF")), colorSpacePort],
            outputs: [PortSpec("color", "Color", .color, .color(.white))]
        ).wholeLoop(colorLoop(components: 1, atLeastOnce: false) { read, space in
            [.color(space.color(fromSource: OrigamiColorMath.color(hex: read(0)?.textValue ?? "")))]
        }),
        PatchDefinition(kind: "origamiColorToRGB", name: "Color to RGB", category: .utility,
            summary: "Splits a color into its red, green, blue and alpha fractions.",
            inputs: [PortSpec("color", "Color", .color, .color(.black)), colorSpacePort],
            outputs: [PortSpec("red", "Red", .number), PortSpec("green", "Green", .number), PortSpec("blue", "Blue", .number),
                      PortSpec("alpha", "Alpha", .number, .number(1))]
        ).wholeLoop(colorLoop(components: 1, atLeastOnce: false) { read, space in
            let color = space.sourceComponents(of: read(0)?.colorValue ?? .black)
            return [color.red, color.green, color.blue, color.alpha].map { .number($0.clampedFinite) }
        }),
        PatchDefinition(kind: "origamiColorToHSL", name: "Color to HSL", category: .utility,
            summary: "Splits a color into its hue, saturation, lightness and alpha fractions.",
            inputs: [PortSpec("color", "Color", .color, .color(.black)), colorSpacePort],
            outputs: [PortSpec("hue", "Hue", .number), PortSpec("saturation", "Saturation", .number),
                      PortSpec("lightness", "Lightness", .number), PortSpec("alpha", "Alpha", .number, .number(1))]
        ).wholeLoop(colorLoop(components: 1, atLeastOnce: false) { read, space in
            let hsl = OrigamiColorMath.hsl(space.sourceComponents(of: read(0)?.colorValue ?? .black))
            return [hsl.hue, hsl.saturation, hsl.lightness, hsl.alpha].map { .number($0.clampedFinite) }
        }),
        PatchDefinition(kind: "origamiColorToHex", name: "Color to Hex", category: .utility,
            summary: "Writes a color as #RRGGBB text, ignoring its alpha.",
            inputs: [PortSpec("color", "Color", .color, .color(.black)), colorSpacePort],
            outputs: [PortSpec("hex", "Hex", .text, .text("#000000"))]
        ).wholeLoop(colorLoop(components: 1, atLeastOnce: false) { read, space in
            [.text(OrigamiColorMath.hex(space.sourceComponents(of: read(0)?.colorValue ?? .black)))]
        }),
    ]
}
