import Foundation
import PaperEngine
import PaperModel

nonisolated extension OrigamiGraph {
    func applyText(_ source: SourcePatch, to layer: inout Layer) throws {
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
            }
            return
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
                if let name = try buffer.string(run, 1) { fields[2] = .text(name) }
                for (slot, index) in [(2, 3), (6, 7), (7, 8), (10, 9), (11, 10)] {
                    guard let optional = try buffer.table(run, slot), try buffer.scalar(optional, 0, 1) != 0 else { continue }
                    if slot >= 10 { fields[index] = .number(Double(try buffer.scalar(optional, 1, 1))) }
                    else { fields[index] = .number(try buffer.field(optional, 1).map { try buffer.double($0) } ?? 0) }
                }
                for index in 4...6 {
                    var color = try buffer.field(run, index - 1)
                    if let gradient = try buffer.table(run, index + 11), let stop = try buffer.vector(gradient, 0).first {
                        color = try buffer.field(stop, 1)
                    }
                    if let color {
                        fields[index] = .color(try ColorValue(red: buffer.double(color), green: buffer.double(color + 8),
                                                              blue: buffer.double(color + 16), alpha: buffer.double(color + 24)).origamiSRGB)
                    }
                }
                if tag == 188, runs.count == 1, start == 0, length == (try buffer.scalar(attributes, 0, 8)) {
                    // Some documents only store the formatted run, leaving the
                    // corresponding scalar ports at their prototype defaults.
                    for (index, tag) in [16, 17, 11, 6, 18, 20, 180, 185, 186].enumerated() {
                        if let port = source.inputs.first(where: { $0.tag == UInt64(tag) }), values[port.id] != nil { continue }
                        base[index + 2] = fields[index + 2]
                    }
                    if base[2].textValue != fontName { setFace(base[2].textValue, on: &layer) }
                    layer.set(.fontSize, base[3])
                    layer.set(.textColor, base[4])
                } else {
                    styles.append(.array(fields))
                }
            }
        }
        if base[5].colorValue.alpha > 0 || base[7].numberValue != 0 || base[8].numberValue != -10000
            || base[9].numberValue != 0 || base[10].numberValue != 0 {
            styles.insert(.array(base), at: 0)
        }
        if !styles.isEmpty { layer.set(.textStyles, .array(styles)) }
    }
}
