import CoreText
import Foundation
import PaperModel

/// Origami stores a face name, whereas Tango edits family, weight and slant separately.
public struct OrigamiTextFace {
    public let family: String
    public let weight: Double
    public let italic: Bool

    public init(_ name: String) {
        let parts = name.split(separator: "-", maxSplits: 1)
        let stem = parts.first.map(String.init) ?? ""
        let style = parts.count == 2 ? parts[1].lowercased() : ""
        italic = style.hasSuffix("italic") || style.hasSuffix("oblique")
        let weightName = style.replacingOccurrences(of: "italic", with: "").replacingOccurrences(of: "oblique", with: "")
        weight = switch weightName {
        case "ultralight": 100
        case "thin": 200
        case "light": 300
        case "medium": 500
        case "semibold", "demibold": 600
        case "bold": 700
        case "heavy", "extrabold": 800
        case "black": 900
        default: 400
        }
        switch stem {
        case "System", "SFPro", "SFProDisplay", "SFProText": family = ""
        default:
            let candidate = FontBook.systemFamilies.first { $0.replacingOccurrences(of: " ", with: "") == stem } ?? name
            // DTParseFont treats these as custom faces. A system design being
            // synthesizable in Tango doesn't mean the named face is installed.
            if FontBook.designs[candidate] != nil {
                let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: name] as CFDictionary)
                let mandatory: Set<String> = [kCTFontNameAttribute as String]
                family = CTFontDescriptorCreateMatchingFontDescriptor(descriptor, mandatory as CFSet) == nil ? "" : candidate
            } else {
                family = candidate
            }
        }
    }
}

// Adapted from Meta Platforms’ DTTextBuilder and DTFontLineHeight (Apache 2.0).
enum OrigamiGlyphText {
    // Origami uses iOS SFUI metrics on macOS too, rounding fractional point sizes up.
    private static let heights: [UInt8] = [
        0, 1, 2, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 16, 17, 18, 19, 20, 21, 23,
        24, 25, 26, 27, 29, 30, 31, 32, 33, 35, 36, 37, 38, 39, 41, 42, 43, 44, 45, 47,
        48, 49, 50, 51, 53, 54, 55, 56, 57, 58, 60, 61, 62, 63, 64, 66, 67, 68, 69, 70,
        72, 73, 74, 75, 76, 78, 79, 80, 81, 82, 84, 85, 86, 87, 88, 90, 91, 92, 93, 94,
        95, 97, 98, 99, 100, 101, 103, 104, 105, 106, 107, 109, 110, 111, 112, 113, 115, 116, 117, 118,
        119, 121, 122, 123, 124, 125, 126, 128, 129, 130, 131, 132, 134, 135, 136, 137, 138, 140, 141, 142, 143,
    ]

    static func size(_ attributed: NSAttributedString, font: CTFont) -> Size2 {
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let points = ceil(CTFontGetSize(font))
        let last = heights.count - 1
        let minimum = Double(heights[min(Int(points), last)]) + 1.25 * max(0, points - Double(last))
        return Size2(width: ceil(width), height: max(minimum, ascent.rounded() + descent))
    }
}

extension TextMeasurer {
    /// Text Style Builder ranges refer to the original UTF-16 string. Resolve overlaps
    /// before case conversion, which can change length (for instance, ß to SS).
    public static func styledText(
        _ string: String, styles: [Value], font: CTFont,
        base: [NSAttributedString.Key: Any] = [:],
        decorate: (([Value], inout [NSAttributedString.Key: Any]) -> Void)? = nil
    ) -> NSAttributedString {
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let kernKey = NSAttributedString.Key(kCTKernAttributeName as String)
        let transformKey = NSAttributedString.Key("OrigamiTextTransform")
        var defaults = base
        defaults[fontKey] = font
        let result = NSMutableAttributedString(string: string, attributes: defaults)
        var transforms = false
        for style in styles {
            let fields = style.arrayValue
            guard fields.count == 11 else { continue }
            let start = max(0, fields[0].numberValue.whole)
            guard start < result.length else { continue }
            let length = min(result.length - start, fields[1].numberValue.whole)
            guard length > 0 else { continue }
            let range = NSRange(location: start, length: length)
            let face = OrigamiTextFace(fields[2].textValue)
            var attributes = defaults
            attributes[fontKey] = FontBook.font(family: face.family, size: fields[3].numberValue,
                                                weight: face.weight, italic: face.italic)
            let spacing = fields[8].numberValue
            if spacing != -10000 { attributes[kernKey] = spacing }
            let transform = fields[10].numberValue.whole
            if (1...3).contains(transform) {
                transforms = true
                attributes[transformKey] = transform
            }
            decorate?(fields, &attributes)
            result.setAttributes(attributes, range: range)
        }
        if transforms {
            result.enumerateAttributes(in: NSRange(location: 0, length: result.length), options: .reverse) { attrs, range, _ in
                guard let transform = attrs[transformKey] as? Int else { return }
                let part = (result.string as NSString).substring(with: range)
                result.removeAttribute(transformKey, range: range)
                result.replaceCharacters(in: range, with: transform == 1 ? part.uppercased() : transform == 2 ? part.lowercased() : part.capitalized)
            }
        }
        return result
    }
}
