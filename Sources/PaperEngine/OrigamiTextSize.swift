import CoreText
import Foundation
import PaperModel
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Origami's Text Size (builtin 7200, `builtin.textSize`), adapted from Meta Platforms’
/// TextSizePatch, DTTextBuilder, DTParseFont and DTFontLineHeight (Apache 2.0, see
/// LICENSE-Origami): plain text laid out with one face, as DTTextBuilder's
/// `boundingRectWithSize:` sizes it, the line heights `OrigamiTextLayout` gives imported
/// text views included.
public enum OrigamiTextSize {
    /// Character Spacing's auto value (`LayerDefaults::CHARACTER_SPACING`): no kerning.
    public static let autoCharacterSpacing = -10000.0
    /// DTTextBuilder's `setFontSize:` raises smaller sizes, which the system would read as
    /// its default size. Tango sets no text larger than `FontBook.sizes` allows.
    public static let fontSizes: ClosedRange<Double> = 0.001...FontBook.sizes.upperBound

    /// The face and the two line heights DTTextBuilder's `_recomputeLineHeights` finds for a
    /// face name at a size.
    public struct Metrics {
        public let font: CTFont
        /// `defaultLineHeight`: DTFontLineHeight for the name Origami was given.
        public let lineHeight: CGFloat
        /// `naturalLineHeight`: the platform's own for the face.
        public let naturalLineHeight: CGFloat
    }

    public static func metrics(fontName: String, fontSize: Double) -> Metrics {
        let size = fontSize.clampedFinite(fontSizes)
        let font = Self.font(named: fontName, size: size)
        return Metrics(
            font: font,
            lineHeight: OrigamiTextLayout.lineHeight(face: fontName, size: CGFloat(size)),
            naturalLineHeight: OrigamiTextLayout.naturalLineHeight(font)
        )
    }

    /// DTParseFont's `DRCustomFontOrFallback`: the face of that exact name, then of the name
    /// without spaces, and otherwise the system face with the weight and slant its style
    /// names, which is also how an imported text view reads a face it cannot find
    /// (`OrigamiTextFace`), "System-Light" included.
    static func font(named name: String, size: Double) -> CTFont {
        func exact(_ name: String) -> CTFont? {
            guard !name.isEmpty else { return nil }
            let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: name] as CFDictionary)
            let mandatory: Set<String> = [kCTFontNameAttribute as String]
            guard let match = CTFontDescriptorCreateMatchingFontDescriptor(descriptor, mandatory as CFSet) else { return nil }
            return CTFontCreateWithFontDescriptor(match, CGFloat(size), nil)
        }
        if let font = exact(name) ?? (name.contains(" ") ? exact(name.replacingOccurrences(of: " ", with: "")) : nil) {
            return font
        }
        let face = OrigamiTextFace(name)
        let font = FontBook.font(family: face.family, size: size, weight: face.weight, italic: face.italic)
        // FontBook sets nothing smaller than a point; Origami's smallest is a thousandth.
        return CTFontGetSize(font) == CGFloat(size) ? font : CTFontCreateCopyWithAttributes(font, CGFloat(size), nil, nil)
    }

    /// Size's value: the width and height `text` takes up in `box`, where zero on either
    /// side is no limit.
    public static func measure(
        _ text: String, fontName: String, fontSize: Double, characterSpacing: Double,
        lineHeight: Double, paragraphSpacing: Double, box: Size2
    ) -> Size2 {
        let metrics = metrics(fontName: fontName, fontSize: fontSize)
        let lineHeight = CGFloat(lineHeight.clampedFinite)
        // `attributedString` for a text without styled runs: `_dictionaryAttribute` of a
        // TextAttribute whose line height is Line Height, or the default one when it is 0.
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = .left
        paragraph.paragraphSpacing = CGFloat(paragraphSpacing.clampedFinite)
        let used = lineHeight != 0 ? lineHeight : metrics.lineHeight
        paragraph.minimumLineHeight = used
        paragraph.maximumLineHeight = used
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): metrics.font,
            .paragraphStyle: paragraph,
        ]
        if characterSpacing != autoCharacterSpacing {
            attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = CGFloat(characterSpacing.clampedFinite)
        }
        let string = NSAttributedString(string: text, attributes: attributes)
        return layout(string, box: box, lineHeight: lineHeight, metrics: metrics)
    }

    /// DTTextBuilder's `layoutAttributedString:withSize:…`, the size it returns. `lineHeight`
    /// is Line Height as given, 0 for auto.
    static func layout(_ string: NSAttributedString, box: Size2, lineHeight: CGFloat, metrics: Metrics) -> Size2 {
        // 0, or the largest length (`FloatsEqual`, whose sum overflows for any length close
        // to it), is no limit: a large length math can still be done with.
        func limit(_ length: Double) -> CGFloat {
            let length = length.clampedFinite
            let most = Double.greatestFiniteMagnitude
            let apart = abs(length - most)
            let isMost = apart < .ulpOfOne * abs(length + most) || apart < .leastNormalMagnitude
            return abs(length) < .ulpOfOne || isMost ? 1e7 : CGFloat(length)
        }
        let size = CGSize(width: limit(box.width), height: limit(box.height))
        let natural = metrics.naturalLineHeight
        // At least one line is set, to be clipped, in a rect a point larger on every side.
        let minHeight = max(lineHeight, natural)
        var sizingRect = CGRect(x: 0, y: 0, width: size.width, height: max(size.height, minHeight)).insetBy(dx: -1, dy: -1)
        // Core Text centers glyphs in a line box of another height than their own: the rect
        // grows so that the last line is not cut off.
        let adjustment = natural - (lineHeight != 0 ? lineHeight : metrics.lineHeight)
        if adjustment > 0 { sizingRect.size.height += adjustment }

        let frame = CTFramesetterCreateFrame(
            CTFramesetterCreateWithAttributedString(string), CFRange(location: 0, length: 0),
            CGPath(rect: sizingRect, transform: nil), nil
        )
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        var width: CGFloat = 0
        // An empty text is one line tall.
        var height = minHeight
        if !lines.isEmpty {
            var origins = [CGPoint](repeating: .zero, count: lines.count)
            CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
            var descent: CGFloat = 0
            for line in lines {
                width = max(width, CGFloat(CTLineGetTypographicBounds(line, nil, &descent, nil)))
            }
            height = sizingRect.height - origins[origins.count - 1].y + descent
        }
        if adjustment > 0 { height += adjustment }
        height = max(height, minHeight)
        return Size2(width: Double(min(size.width, ceil(width))), height: Double(min(size.height, height)))
    }
}

extension StandardPatches {
    /// What one row measured, so a row whose inputs are unchanged while another row of its
    /// loop changes is not set again, as each loop index keeps its own TextBuilder.
    private struct TextSizeRow: Hashable, Sendable {
        var inputs: [Value]
        var fonts: Int
    }

    private struct TextSizeMeasured: Sendable {
        var row: TextSizeRow
        var size: Size2
    }

    static let origamiTextSize = PatchDefinition(
        kind: "origamiTextSize", name: "Text Size", category: .data,
        summary: "Measures how big a text is in a font, size and box, without showing it.",
        inputs: [
            PortSpec("box", "Box Size", .size),
            PortSpec("text", "Text", .text, .text("Hello World")),
            PortSpec("font", "Font Name", .text, .text("HelveticaNeue-Bold")),
            PortSpec("fontSize", "Font Size", .number, .number(50)),
            PortSpec("characterSpacing", "Character Spacing", .number, .number(OrigamiTextSize.autoCharacterSpacing)),
            PortSpec("lineHeight", "Line Height", .number),
            PortSpec("paragraphSpacing", "Paragraph Spacing", .number),
        ],
        outputs: [PortSpec("size", "Size", .size)]
    ) { ctx in
        let row = TextSizeRow(inputs: ctx.inputs, fonts: FontBook.generation)
        if let measured = ctx.state(as: TextSizeMeasured.self), measured.row == row {
            ctx.outputs[0] = .size(measured.size)
            return
        }
        let size = OrigamiTextSize.measure(
            ctx.text(1), fontName: ctx.text(2), fontSize: ctx.number(3), characterSpacing: ctx.number(4),
            lineHeight: ctx.number(5), paragraphSpacing: ctx.number(6), box: ctx.inputs[0].sizeValue
        )
        ctx.outputs[0] = .size(size)
        ctx.state = TextSizeMeasured(row: row, size: size)
    }

    /// An Origami Font Name as a cable carries it (`TextConfiguratorHelper::updateValue`'s
    /// `fontNameFromValue`), split the way an imported text keeps its face
    /// (`OrigamiTextFace`): the import puts it on a cable into a text's or a field's Font Name,
    /// whose Family, Weight and Italic it drives, and on one carrying a variable font's value
    /// into a Text Size or a Text Style, which take Font Name.
    static let origamiFontFace = PatchDefinition(
        kind: "origamiFontFace", name: "Font Face", category: .data,
        summary: "Reads an Origami font name, or a variable font's value, as a text view's family, weight and italic.",
        inputs: [PortSpec("font", "Font", .json, .text("System-Regular"))],
        outputs: [
            PortSpec("name", "Font Name", .text, .text("System-Regular")),
            PortSpec("family", "Family", .text),
            PortSpec("weight", "Weight", .number, .number(400)),
            PortSpec("italic", "Italic", .bool),
        ]
    ) { ctx in
        let name = OrigamiTextFace.name(from: ctx.inputs[0])
        let face = OrigamiTextFace(name)
        ctx.outputs[0] = .text(name)
        ctx.outputs[1] = .text(face.family)
        ctx.outputs[2] = .number(face.weight)
        ctx.outputs[3] = .bool(face.italic)
    }
}
