import CoreText
import Foundation
import PaperModel
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Origami stores a face name, whereas Tango edits family, weight and slant separately.
public struct OrigamiTextFace {
    public let family: String
    public let weight: Double
    public let italic: Bool

    /// `fontNameFromValue` (foundation/text_attributes.cpp): a Font Name value is a face
    /// name, or a variable font's map of its "name" and its axes, whose name is the face
    /// (empty without one). Any other value is read as `Unstructured::asString` reads it, so
    /// a point or a color, which Origami keeps as a map, names no face. The face is drawn
    /// by name; the source axes are metadata, not a replacement for the face's weight.
    public static func name(from value: Value) -> String {
        if case let .object(fields) = OrigamiJSON.stored(value) {
            return OrigamiJSON.field(fields, "name").map(OrigamiJSON.text) ?? ""
        }
        return OrigamiJSON.text(value)
    }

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

/// How Origami sets imported text, adapted from Meta Platforms’ DTTextBuilder and
/// DTFontLineHeight (Apache 2.0). Every line is as tall as DTFontLineHeight says for the
/// tallest face, and Core Text sets the text in a frame a point larger than the box on
/// every side. Origami's text size and its drawing both come from that frame.
public struct OrigamiTextLayout {
    /// What DTTextBuilder's `layoutAttributedString` returns.
    public struct Sizing {
        public let frame: CTFrame
        /// The text's size. Its y is `lineOffsetAdjustment`: how far Core Text's lines sit
        /// below the top of their line boxes, which DRTextLayer takes back out.
        public let boundingRect: CGRect
        /// The rect Core Text set the text in (`inputRectUsedForSizing`).
        public let sizingRect: CGRect
        /// From the top of the sizing rect to the first line's cap height, and to the last
        /// line's baseline, which Cap & Baseline measures between.
        public var insetFromTopToCapHeight: CGFloat = 0
        public var insetFromTopToBaseline: CGFloat = 0
    }

    /// The text layer's own typography, which DTTextBuilder's `applyTextSettings:` reads
    /// from its Character Spacing, Line Height, Paragraph Spacing and Transform ports
    /// (`TextConfiguratorHelper::updateValue`). `attributedString` gives every range the
    /// line height, paragraph spacing and transform, over what its attributes say (the
    /// auxiliary attribute it pushes last), and the character spacing to each range that
    /// has none of its own (`inheritedSpacing`, `_dictionaryAttribute`'s fallback attribute).
    public struct Typography: Hashable, Sendable {
        /// Points between characters; `OrigamiTextSize.autoCharacterSpacing` sets none.
        public var characterSpacing: Double
        /// Each line's height; 0 is auto, `defaultLineHeight`.
        public var lineHeight: Double
        public var paragraphSpacing: Double
        /// `TextTransformType`: 1 uppercases, 2 lowercases, 3 capitalizes; others leave the
        /// text. It is every range's in place of their own; nil, for text imported before
        /// the layer kept its own Transform, leaves each range its own.
        public var transform: Int?

        public init(characterSpacing: Double = OrigamiTextSize.autoCharacterSpacing, lineHeight: Double = 0,
                    paragraphSpacing: Double = 0, transform: Int? = nil) {
            self.characterSpacing = characterSpacing.clampedFinite
            self.lineHeight = lineHeight.clampedFinite
            self.paragraphSpacing = paragraphSpacing.clampedFinite
            self.transform = transform
        }

        /// An imported text's, as stored or cabled (`LayerProperty.characterSpacing` and on).
        public init(_ layer: ResolvedLayer) {
            self.init(
                characterSpacing: layer.value(.characterSpacing).numberValue,
                lineHeight: layer.value(.lineHeight).numberValue,
                paragraphSpacing: layer.value(.paragraphSpacing).numberValue,
                // `TextTransformType(Integer(value))`. Every import stores it, so a text
                // without one was saved before, when each range kept its own.
                transform: layer.hasValue(.textTransform)
                    ? OrigamiAnimation.integer(layer.value(.textTransform).numberValue) : nil
            )
        }
    }

    /// A Text Styles range's Character Spacing when the range has none of its own, as an
    /// Origami Text Attributes range may: it takes the text's (`Typography.characterSpacing`).
    /// A number is the range's own, auto (-10000) included, which sets none.
    public static let inheritedSpacing = Value.text("")

    /// A Text Styles range's Font Name when an imported text's Font Name is cabled: Origami
    /// pushes a connected Font Name over every Text Attributes range
    /// (`attributesWithConnection_`), so the range is set in the text's own face, as the
    /// cable changes it, at the range's own size. Any face name is text, so it is not one.
    public static let inheritedFace = Value.bool(true)

    /// Text Style's eleven inputs, optionally followed by the imported run's source references.
    static func validRun(_ fields: [Value]) -> Bool {
        if fields.count == 12, case .object = fields[11] { return true }
        return fields.count == 11
    }

    /// The text's own face at a range's size, for a range whose face is `inheritedFace`.
    static func inherited(_ font: CTFont, size: Double) -> CTFont {
        let size = size.isFinite ? size.clampedFinite(FontBook.sizes) : 17
        return CTFontGetSize(font) == CGFloat(size) ? font : CTFontCreateCopyWithAttributes(font, CGFloat(size), nil, nil)
    }

    public let string: NSAttributedString
    /// Each line's height when Line Height is auto (`defaultLineHeight`).
    public let lineHeight: CGFloat
    /// The platform's own line height for the same faces (`naturalLineHeight`).
    public let naturalLineHeight: CGFloat
    /// Line Height as given, 0 for auto (`_lineHeight`).
    public let givenLineHeight: CGFloat
    /// The largest cap height of the Text Styles' faces, 0 without any (`_capHeight`):
    /// where an empty text's cap height sits.
    public let capHeight: CGFloat

    /// `family` is what Tango stores for the text's face, and `styles` its Text Style
    /// Builder runs, which keep Origami's face names.
    public init(
        _ text: String, styles: [Value], font: CTFont, family: String, fallbackFace: String? = nil,
        alignment: NSTextAlignment = .left, truncates: Bool = false, typography: Typography = Typography(),
        base: [NSAttributedString.Key: Any] = [:],
        decorate: (([Value], inout [NSAttributedString.Key: Any]) -> Void)? = nil
    ) {
        // `_recomputeLineHeights`: the faces of the text's attributes when it has any, else
        // its own face.
        var faces: [(name: String, font: CTFont)] = []
        let ownFace = family.isEmpty ? fallbackFace ?? "System" : Self.face(family: family)
        for style in styles {
            let fields = style.arrayValue
            guard OrigamiTextLayout.validRun(fields) else { continue }
            if fields[2] == Self.inheritedFace {
                faces.append((ownFace, Self.inherited(font, size: fields[3].numberValue)))
                continue
            }
            let face = OrigamiTextFace(fields[2].textValue)
            faces.append((fields[2].textValue, FontBook.font(family: face.family, size: fields[3].numberValue,
                                                            weight: face.weight, italic: face.italic)))
        }
        capHeight = faces.map { CTFontGetCapHeight($0.font) }.max() ?? 0
        if faces.isEmpty { faces = [(ownFace, font)] }
        lineHeight = faces.map { Self.lineHeight(face: $0.name, size: CTFontGetSize($0.font)) }.max() ?? 0
        naturalLineHeight = faces.map { Self.naturalLineHeight($0.font) }.max() ?? 0
        givenLineHeight = CGFloat(typography.lineHeight)

        // `_dictionaryAttribute`: every run has the one line height (`_lineHeight ?:
        // _defaultLineHeight`) and paragraph spacing.
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = truncates ? .byTruncatingTail : .byWordWrapping
        paragraph.alignment = alignment
        paragraph.paragraphSpacing = CGFloat(typography.paragraphSpacing)
        let used = givenLineHeight != 0 ? givenLineHeight : lineHeight
        paragraph.minimumLineHeight = used
        paragraph.maximumLineHeight = used
        var defaults = base
        defaults[.paragraphStyle] = paragraph
        if typography.characterSpacing != OrigamiTextSize.autoCharacterSpacing {
            defaults[NSAttributedString.Key(kCTKernAttributeName as String)] = CGFloat(typography.characterSpacing)
        }
        string = TextMeasurer.styledText(text, styles: styles, font: font, base: defaults,
                                         transform: typography.transform, decorate: decorate)
    }

    /// Sets the text in a box of this size; zero or the largest length is no limit.
    public func layout(width: CGFloat, height: CGFloat) -> Sizing {
        func limit(_ length: CGFloat) -> CGFloat {
            abs(length) < .ulpOfOne || length == .greatestFiniteMagnitude ? 1e7 : length
        }
        let size = CGSize(width: limit(width), height: limit(height))
        // At least one line is set, to be clipped, and the rect is a point larger on every
        // side, so that text that only just fits is not dropped.
        let minHeight = max(givenLineHeight, naturalLineHeight)
        var sizingRect = CGRect(x: 0, y: 0, width: size.width, height: max(size.height, minHeight)).insetBy(dx: -1, dy: -1)
        // Core Text centers glyphs in a line box of another height than their own. Origami
        // keeps them at its top, and grows the rect so the last line is not cut off.
        let adjustment = naturalLineHeight - (givenLineHeight != 0 ? givenLineHeight : lineHeight)
        let offset = ceil(adjustment / 2)
        if adjustment > 0 { sizingRect.size.height += adjustment }

        let frame = CTFramesetterCreateFrame(
            CTFramesetterCreateWithAttributedString(string), CFRange(location: 0, length: 0),
            CGPath(rect: sizingRect, transform: nil), nil
        )
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        var width: CGFloat = 0
        var height = minHeight
        var toCapHeight: CGFloat = 0, toBaseline: CGFloat = 0
        if !lines.isEmpty {
            var origins = [CGPoint](repeating: .zero, count: lines.count)
            CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
            var descent: CGFloat = 0
            for line in lines {
                width = max(width, CGFloat(CTLineGetTypographicBounds(line, nil, &descent, nil)))
            }
            height = sizingRect.height - origins[origins.count - 1].y + descent
            // The first line's cap height is the largest of its runs' fonts', or its
            // ascent less its descent when none has one; the last line's origin is the
            // baseline.
            var ascent: CGFloat = 0, firstDescent: CGFloat = 0
            _ = CTLineGetTypographicBounds(lines[0], &ascent, &firstDescent, nil)
            var fontCapHeight: CGFloat = 0
            for run in CTLineGetGlyphRuns(lines[0]) as? [CTRun] ?? [] {
                let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
                if let value = attributes[NSAttributedString.Key(kCTFontAttributeName as String)] {
                    fontCapHeight = max(fontCapHeight, CTFontGetCapHeight(value as! CTFont))
                }
            }
            toCapHeight = sizingRect.height - origins[0].y - (fontCapHeight > 0 ? fontCapHeight : ascent - firstDescent)
            toBaseline = sizingRect.height - origins[origins.count - 1].y
        } else {
            // An empty text is one line tall, its cap height centered in it.
            toCapHeight = (minHeight - capHeight) / 2
            toBaseline = toCapHeight + capHeight
        }
        if adjustment > 0 { height += adjustment }
        height = max(height, minHeight)
        var sizing = Sizing(
            frame: frame,
            boundingRect: CGRect(x: 0, y: offset, width: min(size.width, ceil(width)), height: min(size.height, height)),
            sizingRect: sizingRect
        )
        sizing.insetFromTopToCapHeight = toCapHeight
        sizing.insetFromTopToBaseline = toBaseline
        return sizing
    }

    /// DTFontLineHeight: iOS's line heights for the faces Origami measured them for, so a
    /// text sizes alike everywhere, and 1.25 times the size for every other face.
    public static func lineHeight(face: String, size: CGFloat) -> CGFloat {
        guard size > 0 else { return 0 }
        let table: [UInt8]
        switch lineHeightFamily(face) {
        case "SFUI": table = systemLineHeights
        case "SegoeUI": table = segoeLineHeights
        case "Roboto": table = robotoLineHeights
        default: return 1.25 * size
        }
        let last = table.count - 1
        if size > CGFloat(last) { return CGFloat(table[last]) + 1.25 * ceil(size - CGFloat(last)) }
        return CGFloat(table[Int(ceil(size))])
    }

    /// The family DTFontLineHeight reads from a face name, always for iOS.
    public static func lineHeightFamily(_ face: String) -> String {
        let parts = face.components(separatedBy: "-")
        let family = parts.count == 2 ? parts[0] : face
        return ["System", "SFUIDisplay", "SFUIText"].contains(family) ? "SFUI" : family
    }

    /// The face name DTFontLineHeight reads for a family Tango stores: the system's is no
    /// family at all, and a face Tango cannot find keeps its own name (`OrigamiTextFace`).
    public static func face(family: String) -> String {
        family.isEmpty ? "System" : family.replacingOccurrences(of: " ", with: "")
    }

    /// The line height the platform gives a face: the Mac's layout manager's, or UIKit's.
    static func naturalLineHeight(_ font: CTFont) -> CGFloat {
        #if canImport(AppKit)
        NSLayoutManager().defaultLineHeight(for: font as NSFont)
        #else
        (font as UIFont).lineHeight
        #endif
    }

    // DTFontLineHeight's tables for 0 to 120 points: SFUI and Roboto as on iOS and Android,
    // Segoe UI as on the Mac.
    private static let systemLineHeights: [UInt8] = [
        0, 1, 2, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 16, 17, 18, 19, 20, 21, 23,
        24, 25, 26, 27, 29, 30, 31, 32, 33, 35, 36, 37, 38, 39, 41, 42, 43, 44, 45, 47,
        48, 49, 50, 51, 53, 54, 55, 56, 57, 58, 60, 61, 62, 63, 64, 66, 67, 68, 69, 70,
        72, 73, 74, 75, 76, 78, 79, 80, 81, 82, 84, 85, 86, 87, 88, 90, 91, 92, 93, 94,
        95, 97, 98, 99, 100, 101, 103, 104, 105, 106, 107, 109, 110, 111, 112, 113, 115, 116, 117, 118,
        119, 121, 122, 123, 124, 125, 126, 128, 129, 130, 131, 132, 134, 135, 136, 137, 138, 140, 141, 142, 143,
    ]
    private static let robotoLineHeights: [UInt8] = [
        0, 1, 2, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15, 16, 18, 19, 20, 21, 22,
        24, 25, 26, 27, 28, 29, 31, 32, 33, 34, 35, 37, 38, 39, 40, 41, 42, 44, 45, 46,
        47, 48, 49, 51, 52, 53, 54, 55, 57, 58, 59, 60, 61, 62, 64, 65, 66, 67, 68, 69,
        71, 72, 73, 74, 75, 77, 78, 79, 80, 81, 82, 84, 85, 86, 87, 88, 90, 91, 92, 93,
        94, 95, 97, 98, 99, 100, 101, 102, 104, 105, 106, 107, 108, 110, 111, 112, 113, 114, 115, 117,
        118, 119, 120, 121, 122, 124, 125, 126, 127, 128, 130, 131, 132, 133, 134, 135, 137, 138, 139, 140, 141,
    ]
    private static let segoeLineHeights: [UInt8] = [
        0, 1, 3, 4, 5, 6, 8, 10, 11, 12, 14, 15, 16, 17, 19, 20, 21, 22, 24, 26,
        27, 28, 30, 31, 32, 33, 35, 36, 37, 38, 40, 41, 43, 44, 46, 47, 48, 49, 51, 52,
        53, 54, 56, 57, 58, 60, 62, 63, 64, 65, 67, 68, 69, 70, 72, 73, 74, 76, 78, 79,
        80, 81, 83, 84, 85, 86, 88, 89, 90, 91, 94, 95, 96, 97, 99, 100, 101, 102, 104, 105,
        106, 107, 109, 111, 112, 113, 115, 116, 117, 118, 120, 121, 122, 123, 125, 127, 128, 129, 131, 132,
        133, 134, 136, 137, 138, 139, 141, 142, 144, 145, 147, 148, 149, 150, 152, 153, 154, 155, 157, 158, 159,
    ]
}

extension TextMeasurer {
    /// Text Style Builder ranges refer to the original UTF-16 string. Resolve overlaps
    /// before case conversion, which can change length (for instance, ß to SS).
    /// `transform`, an imported text's own Transform (`OrigamiTextLayout.Typography`), is
    /// the whole text's in place of each range's. A range without a Character Spacing of its
    /// own (`OrigamiTextLayout.inheritedSpacing`) keeps the kerning `base` gives; an auto
    /// one (-10000) sets none.
    public static func styledText(
        _ string: String, styles: [Value], font: CTFont,
        base: [NSAttributedString.Key: Any] = [:], transform: Int? = nil,
        decorate: (([Value], inout [NSAttributedString.Key: Any]) -> Void)? = nil
    ) -> NSAttributedString {
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let kernKey = NSAttributedString.Key(kCTKernAttributeName as String)
        let transformKey = NSAttributedString.Key("OrigamiTextTransform")
        var defaults = base
        defaults[fontKey] = font
        var transforms = false
        if let transform, (1...3).contains(transform) {
            transforms = true
            defaults[transformKey] = transform
        }
        let result = NSMutableAttributedString(string: string, attributes: defaults)
        for style in styles {
            let fields = style.arrayValue
            guard OrigamiTextLayout.validRun(fields) else { continue }
            let start = max(0, fields[0].numberValue.whole)
            guard start < result.length else { continue }
            let length = min(result.length - start, fields[1].numberValue.whole)
            guard length > 0 else { continue }
            let range = NSRange(location: start, length: length)
            var attributes = defaults
            if fields[2] == OrigamiTextLayout.inheritedFace {
                attributes[fontKey] = OrigamiTextLayout.inherited(font, size: fields[3].numberValue)
            } else {
                let face = OrigamiTextFace(fields[2].textValue)
                attributes[fontKey] = FontBook.font(family: face.family, size: fields[3].numberValue,
                                                    weight: face.weight, italic: face.italic)
            }
            if fields[8] != OrigamiTextLayout.inheritedSpacing {
                let spacing = fields[8].numberValue
                if spacing != -10000 { attributes[kernKey] = spacing } else { attributes.removeValue(forKey: kernKey) }
            }
            let own = fields[10].numberValue.whole
            if transform == nil, (1...3).contains(own) {
                transforms = true
                attributes[transformKey] = own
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

/// ios.TextField's cursor runs a mirrored Quadratic Out animation on the prototype clock.
/// Beginning a new edit restarts it, even when focus moves directly between fields.
struct OrigamiFieldCaret {
    static let duration = 0.5
    private var field: ResolvedLayer.Hit?
    private var startTime = 0.0
    private var increasing = true
    private var progress = 0.0

    var opacity: Double {
        (-0.5).addingProduct(2.5, progress).clampedFinite(0...1)
    }

    /// Steps the animation to `now`, with `editing` the field being typed in, or nil while
    /// none is: disabled, the animation holds where it was.
    mutating func step(editing: ResolvedLayer.Hit?, at now: Double) {
        defer { field = editing }
        guard let editing else { return }
        // Origami treats a start time of exactly zero as not yet started.
        var start = startTime != 0 ? startTime : now
        if editing != field {
            increasing = true
            start = now
        }
        let elapsed = now - start
        var percent = min(elapsed / Self.duration, 1)
        if !increasing { percent = 1 - percent }
        let eased = OrigamiAnimation.ease(2, 0, 1, percent)
        progress = eased.isFinite ? eased : 0
        if elapsed >= Self.duration {
            increasing.toggle()
            start += Self.duration
        }
        startTime = start
    }
}
