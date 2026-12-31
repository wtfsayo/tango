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
        case "SFProRounded": family = "SF Pro Rounded"
        case "SFMono": family = "SF Mono"
        default:
            family = FontBook.systemFamilies.first { $0.replacingOccurrences(of: " ", with: "") == stem } ?? name
        }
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
