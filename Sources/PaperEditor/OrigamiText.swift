import Foundation
import PaperEngine
import PaperModel

nonisolated extension OrigamiGraph {
    /// The Text Layer's ports for the whole text's typography (`TextConfiguratorHelper::
    /// updateValue`), which an imported text keeps, and a cable drives, as its own properties.
    static let textTypography: [UInt64: LayerProperty] = [
        180: .characterSpacing, 181: .lineHeight, 182: .paragraphSpacing, 186: .textTransform,
    ]

    /// The published inputs of Origami's iOS Text Field (ios.TextField.diamond) that drive the
    /// field's own drawing rather than its Text Input: Character Spacing (tag 180), bound to
    /// both the Display Text and the Placeholder text; the second Background (tag 6), bound to
    /// the Display Text's Background; and Secure Text (tag 23300), the Option Picker that gives
    /// the Display Text a bullet for each character of the Text Input's text.
    static func textFieldProperty(tag: UInt64) -> LayerProperty? {
        switch tag {
        case 180: .characterSpacing
        case 6: .textBackground
        case 23300: .secureText
        default: nil
        }
    }

    /// Return the source references of a uniform run folded into the layer's own controls.
    func applyText(_ source: SourcePatch, to layer: inout Layer, connected: Set<UInt64> = []) throws -> Value? {
        func input(_ tag: UInt64) -> Value? {
            guard let port = source.inputs.first(where: { $0.tag == tag }) else { return nil }
            return values[port.id] ?? port.defaultValue
        }
        let fontName = layer.value(.fontFamily).textValue
        func setFace(_ name: String, on layer: inout Layer) {
            let face = OrigamiTextFace(name)
            layer.set(.fontFamily, .text(face.family))
            layer.set(.fontWeight, .number(face.weight))
            layer.set(.italic, .bool(face.italic))
        }
        setFace(fontName, on: &layer)
        if let alignment = input(183)?.numberValue {
            layer.set(.textAlignment, .text(alignment == 1 ? "Center" : alignment >= 2 ? "Right" : "Left"))
        }
        if let vertical = input(184)?.numberValue {
            layer.set(.textVerticalAlignment, .text(vertical == 1 ? "Middle" : vertical == 2 ? "Bottom" : "Top"))
        }
        if layer.kind == .textField {
            layer.set(.padding, .number(0))
            layer.set(.cornerRadius, .number(0))
            if source.builtin == 7010 {
                layer.set(.placeholder, .text(""))
                layer.set(.fill, .color(.clear))
            } else if source.prototype == "ios.TextField" {
                if layer.properties[.cursorColor] == nil {
                    layer.set(.cursorColor, .color(sourceProfile.sRGBColor(ResolvedLayer.origamiDefaultCursor)))
                }
                // Auto (-10000) sets none, as the Text Layers it is bound to take it.
                if let spacing = input(180)?.coerced(to: .number),
                   spacing != LayerProperty.characterSpacing.defaultValue(for: .textField) {
                    layer.set(.characterSpacing, spacing)
                }
            }
            return nil
        }
        if input(191)?.numberValue == 1 { layer.set(.singleLine, .bool(true)) }

        // The hidden Text Attributes port mirrors the typography controls for a
        // uniform label. Don't pin those controls (or the original length of a
        // graph-driven string) with a redundant range override.
        var base: [Value] = [
            .number(0), .number(Double(layer.value(.text).textValue.utf16.count)), .text(fontName),
            layer.value(.fontSize), layer.value(.textColor), input(6) ?? .color(.clear), input(18) ?? .color(.black),
            input(20) ?? .number(0), input(180) ?? .number(-10000), input(185) ?? .number(0), input(186) ?? .number(0),
        ]
        // A cabled Character Spacing is pushed over every Text Attributes range
        // (`attributesWithConnection_`), so those ranges take the layer's as it changes.
        let liveSpacing = source.inputs.contains { $0.tag == 180 && connected.contains($0.id) }
        // A cabled Font Name is pushed over them too: every Text Attributes range, and each
        // Style Override range without a face of its own, is set in the text's face as the
        // cable changes it (`OrigamiTextLayout.inheritedFace`).
        let liveFont = source.inputs.contains { $0.isFontName && connected.contains($0.id) }
        var uniformSource: Value?
        var styles: [Value] = []
        for tag: UInt64 in [188, 189] {
            guard let port = source.inputs.first(where: { $0.tag == tag }),
                  let raw = valueTables[port.id] ?? port.defaultTable,
                  let attributes = try buffer.table(raw, 13) else { continue }
            let runs = try buffer.vector(attributes, 1)
            for run in runs {
                guard let range = try buffer.table(run, 0) else { continue }
                let start = try buffer.scalar(range, 0, 8), length = try buffer.scalar(range, 1, 8)
                guard length > 0 else { continue }
                var fields = base
                fields[0] = .number(Double(start))
                fields[1] = .number(Double(length))
                let ownFace = try buffer.string(run, 1)
                if let ownFace { fields[2] = .text(ownFace) }
                // A range's Transform is its own or none; an imported text draws the layer's
                // over it (`OrigamiTextLayout.Typography`).
                fields[10] = .number(0)
                var ownSpacing: Value?
                for (slot, index) in [(2, 3), (6, 7), (7, 8), (10, 9), (11, 10)] {
                    guard let optional = try buffer.table(run, slot), try buffer.scalar(optional, 0, 1) != 0 else { continue }
                    if slot >= 10 { fields[index] = .number(Double(try buffer.scalar(optional, 1, 1))) }
                    else { fields[index] = .number(try buffer.field(optional, 1).map { try buffer.double($0) } ?? 0) }
                    if slot == 7 { ownSpacing = fields[index] }
                }
                // A range without its own Character Spacing takes the layer's, which stays
                // the layer's property; its own, auto included, is kept as a number.
                fields[8] = tag == 188 && liveSpacing ? OrigamiTextLayout.inheritedSpacing
                    : ownSpacing ?? OrigamiTextLayout.inheritedSpacing
                for index in 4...6 {
                    let stop = try buffer.table(run, index + 11).flatMap(buffer.firstStop)
                    if let color = try stop ?? buffer.field(run, index - 1).map(buffer.color) {
                        fields[index] = .color(sourceProfile.sRGBColor(color))
                    }
                }
                var references: [String: Value] = [:]
                if let text = try buffer.string(run, 13), !text.isEmpty { references["textStyle"] = .text(text) }
                if let color = try buffer.string(run, 14), !color.isEmpty { references["colorStyle"] = .text(color) }
                if let descriptor = try buffer.table(run, 18), case let .object(font) = try buffer.unstructured(descriptor) {
                    references["font"] = .object(font)
                }
                if tag == 188, runs.count == 1, start == 0, length == (try buffer.scalar(attributes, 0, 8)) {
                    // Some documents only store the formatted run, leaving the
                    // corresponding scalar ports at their prototype defaults. Its Transform
                    // is not one of them: the layer's Transform is drawn over it.
                    for (index, tag) in [16, 17, 11, 6, 18, 20, 180, 185].enumerated() {
                        // A stored font value has no scalar value, yet is stored (`fontLiteral`).
                        if let port = source.inputs.first(where: { $0.tag == UInt64(tag) }),
                           values[port.id] != nil || (tag == 16 && valueTables[port.id] != nil) { continue }
                        if tag == 180 {
                            if let ownSpacing { base[8] = ownSpacing }
                        } else {
                            base[index + 2] = fields[index + 2]
                        }
                    }
                    if base[2].textValue != fontName { setFace(base[2].textValue, on: &layer) }
                    layer.set(.fontSize, base[3])
                    layer.set(.textColor, base[4])
                    if !references.isEmpty { uniformSource = .object(references) }
                } else {
                    if liveFont, tag == 188 || ownFace == nil { fields[2] = OrigamiTextLayout.inheritedFace }
                    if !references.isEmpty { fields.append(.object(references)) }
                    styles.append(.array(fields))
                }
            }
        }
        // Character Spacing, Line Height, Paragraph Spacing and Transform are the layer's
        // own (`OrigamiTextLayout.Typography`), never also a range's: the ranges take them.
        let typography: [(LayerProperty, Value)] = [
            (.characterSpacing, base[8]), (.lineHeight, input(181) ?? .number(0)),
            (.paragraphSpacing, input(182) ?? .number(0)),
        ]
        for (property, value) in typography where value.coerced(to: .number) != property.defaultValue(for: .text) {
            layer.set(property, value)
        }
        // Transform is stored even when it is none: it is what tells this text's ranges
        // apart from those of text imported before, which each keep their own.
        layer.set(.textTransform, base[10])
        let face = base[2].textValue
        base[8] = OrigamiTextLayout.inheritedSpacing
        base[10] = .number(0)
        if liveFont { base[2] = OrigamiTextLayout.inheritedFace }
        if base[5].colorValue.alpha > 0 || base[7].numberValue != 0 || base[9].numberValue != 0 {
            styles.insert(.array(base), at: 0)
        }
        if !styles.isEmpty { layer.set(.textStyles, .array(styles)) }
        if layer.value(.fontFamily).textValue.isEmpty, !face.isEmpty, OrigamiTextLayout.lineHeightFamily(face) != "SFUI" {
            layer.origamiFallbackFace = face
        }
        return uniformSource
    }
}
