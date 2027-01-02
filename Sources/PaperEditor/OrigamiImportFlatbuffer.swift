import CoreGraphics
import Foundation
import PaperModel
import PaperEngine

nonisolated extension OrigamiImport.SourceProfile {
    private static let sourceSpace = CGColorSpace(name: CGColorSpace.displayP3)!
    private static let targetSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    func sRGBColor(_ value: ColorValue) -> ColorValue {
        guard self == .displayP3, value.red != value.green || value.green != value.blue,
              let color = CGColor(colorSpace: Self.sourceSpace, components: [value.red, value.green, value.blue, value.alpha]),
              let rgb = color.converted(to: Self.targetSpace, intent: .relativeColorimetric, options: nil)?.components
        else { return value }
        return ColorValue(red: rgb[0], green: rgb[1], blue: rgb[2], fromDisplayP3: value)
    }
}

nonisolated struct OrigamiFlatbuffer {
    let data: Data

    // OrigamiFile (graph.fbs) separates the writer's version from the oldest compatible reader.
    static func checkVersion(_ version: Int32, compatibility: Int32) throws {
        guard version >= 125 else { throw OrigamiImport.Error.formatTooOld }
        guard compatibility <= 132 else { throw OrigamiImport.Error.formatTooNew }
    }

    func uint(_ offset: Int, _ width: Int) throws -> UInt64 {
        guard offset >= 0, width > 0, width <= 8, offset <= data.count - width else { throw OrigamiImport.Error.invalidGraph }
        var value: UInt64 = 0
        for i in 0..<width { value |= UInt64(data[data.startIndex + offset + i]) << (8 * i) }
        return value
    }

    func field(_ table: Int, _ index: Int) throws -> Int? {
        let raw = UInt32(try uint(table, 4))
        let distance = Int(Int32(bitPattern: raw))
        let (vtable, overflow) = table.subtractingReportingOverflow(distance)
        guard !overflow, vtable >= 0 else { throw OrigamiImport.Error.invalidGraph }
        let length = Int(try uint(vtable, 2)), objectLength = Int(try uint(vtable + 2, 2))
        guard length >= 4, length % 2 == 0, vtable <= data.count - length,
              objectLength >= 4, table <= data.count - objectLength else { throw OrigamiImport.Error.invalidGraph }
        let slot = 4 + index * 2
        guard slot + 2 <= length else { return nil }
        let relative = Int(try uint(vtable + slot, 2))
        guard relative != 0 else { return nil }
        guard relative >= 4, relative < objectLength else { throw OrigamiImport.Error.invalidGraph }
        return table + relative
    }

    func scalar(_ table: Int, _ index: Int, _ width: Int) throws -> UInt64 {
        guard let offset = try field(table, index) else { return 0 }
        return try uint(offset, width)
    }

    func reference(_ offset: Int) throws -> Int {
        let distance = Int(try uint(offset, 4))
        guard distance >= 4, distance <= data.count - offset else { throw OrigamiImport.Error.invalidGraph }
        return offset + distance
    }

    func table(_ parent: Int, _ index: Int) throws -> Int? {
        guard let offset = try field(parent, index) else { return nil }
        return try reference(offset)
    }

    static let stringLimit = 16_384

    func hasLargeText(_ value: Int) throws -> Bool {
        guard try scalar(value, 0, 1) == 11, let offset = try table(value, 8) else { return false }
        return try uint(offset, 4) > Self.stringLimit
    }

    func string(_ parent: Int, _ index: Int, limit: Int = Self.stringLimit) throws -> String? {
        guard let offset = try table(parent, index) else { return nil }
        let count = Int(try uint(offset, 4))
        guard count <= limit, offset <= data.count - 4, count < data.count - offset - 4,
              try uint(offset + 4 + count, 1) == 0,
              let string = String(data: data.subdata(in: (offset + 4)..<(offset + 4 + count)), encoding: .utf8) else { throw OrigamiImport.Error.invalidGraph }
        return string
    }

    func vector(_ parent: Int, _ index: Int) throws -> [Int] {
        guard let offset = try table(parent, index) else { return [] }
        let count = Int(try uint(offset, 4))
        guard count <= 100_000, offset <= data.count - 4, count <= (data.count - offset - 4) / 4 else { throw OrigamiImport.Error.invalidGraph }
        return try (0..<count).map { try reference(offset + 4 + $0 * 4) }
    }

    func double(_ offset: Int) throws -> Double {
        let value = Double(bitPattern: try uint(offset, 8))
        guard value.isFinite else { throw OrigamiImport.Error.invalidGraph }
        return value
    }

    /// TypeInfoF slots 2 and 3 are independent optional ValueF tables (foundation/schemas/type_info.fbs).
    /// Only FLOAT and INTEGER are scalar number inputs (type_info.cpp, castValueToType).
    func limitInfo(_ info: Int?, type: UInt64?) throws -> Int? {
        guard let info, type == 0 || type == 6, try field(info, 2) != nil || field(info, 3) != nil else { return nil }
        return info
    }

    func inputLimits(_ info: Int) throws -> PortLimits? {
        func number(_ slot: Int) throws -> Double? {
            guard let value = try table(info, slot) else { return nil }
            // ValueF defaults to FLOAT zero. Never interpret a dimension or a vector as a scalar.
            switch try scalar(value, 0, 1) {
            case 0: return Double(bitPattern: try scalar(value, 1, 8))
            case 6: return Double(Int64(bitPattern: try scalar(value, 7, 8)))
            default: return nil
            }
        }
        return try PortLimits(minimum: number(2), maximum: number(3))
    }

    func selectedDevice(_ patch: Int) throws -> String? {
        guard let editor = try table(patch, 8) else { return nil }
        for entry in try vector(editor, 1) where try string(entry, 0) == "selectedDevice" {
            guard let value = try table(entry, 1), try scalar(value, 0, 1) == 6 else { return nil }
            return try string(value, 5)
        }
        return nil
    }

    func editorPair(_ patch: Int, key: String) throws -> Point2? {
        guard let editor = try table(patch, 8) else { return nil }
        for entry in try vector(editor, 1) where try string(entry, 0) == key {
            guard let point = try table(entry, 1), let array = try table(point, 2) else { return nil }
            let pair = try vector(array, 0)
            guard pair.count == 2 else { return nil }
            func axis(_ item: Int) throws -> Double {
                let coordinate = try field(item, 3).map { try double($0) } ?? 0
                guard abs(coordinate) <= 1_000_000 else { throw OrigamiImport.Error.invalidGraph }
                return coordinate
            }
            return try Point2(x: axis(pair[0]), y: axis(pair[1]))
        }
        return nil
    }

    func color(_ offset: Int) throws -> ColorValue {
        try ColorValue(red: double(offset), green: double(offset + 8), blue: double(offset + 16), alpha: double(offset + 24))
    }

    func firstStop(_ gradient: Int) throws -> ColorValue? {
        guard let stop = try vector(gradient, 0).first, let offset = try field(stop, 1) else { return nil }
        return try color(offset)
    }

    /// ValueF.gradientColorVal is a GradientColorF. Only gradient-aware destinations need
    /// more than the first stop returned by `value`; a one-stop COLOR stays a color.
    func gradient(_ value: Int, space: OrigamiColorSpace) throws -> LayerGradient? {
        guard try scalar(value, 0, 1) == 30, let gradient = try table(value, 20) else { return nil }
        let type = try scalar(gradient, 1, 1)
        guard type == 1 || type == 2 else { return nil }
        let entries = try vector(gradient, 0)
        guard entries.count > 1 else { return nil }
        let stops = try entries.map { entry in
            let position = try field(entry, 0).map { try double($0) } ?? 0
            let source = try field(entry, 1).map { try color($0) } ?? .clear
            return LayerGradient.Stop(position: position, color: space.color(fromSource: source))
        }
        func point(_ slot: Int, fallback: Point2) throws -> Point2 {
            guard let offset = try field(gradient, slot) else { return fallback }
            return try Point2(x: double(offset), y: double(offset + 8))
        }
        // Unlike positions and color channels, ratio is a 32-bit float.
        let ratio = try field(gradient, 4).map { Double(Float(bitPattern: UInt32(try uint($0, 4)))) } ?? 1
        guard ratio.isFinite else { throw OrigamiImport.Error.invalidGraph }
        return try LayerGradient(shape: type == 2 ? .radial : .linear, stops: stops,
                                 start: point(2, fallback: .zero), end: point(3, fallback: .init(x: 1, y: 1)), ratio: ratio)
    }

    func value(_ table: Int) throws -> Value? {
        let type = try scalar(table, 0, 1)
        switch type {
        case 0:
            return .number(try field(table, 1).map { try double($0) } ?? 0)
        case 1, 2:
            guard let p = try field(table, type == 1 ? 2 : 3) else { return .point(.zero) }
            return .point(Point2(x: try double(p), y: try double(p + 8)))
        case 3, 30:
            if type == 30, let gradient = try self.table(table, 20), let first = try firstStop(gradient) { return .color(first) }
            guard let p = try field(table, 4) else { return .color(.clear) }
            return .color(try color(p))
        case 5: return .bool(try scalar(table, 6, 1) != 0)
        case 6: return .number(Double(Int64(bitPattern: try scalar(table, 7, 8))))
        case 11: return .text(try string(table, 8) ?? "")
        case 16:
            guard let p = try self.table(table, 11) else { return nil }
            let mode = try scalar(p, 0, 1)
            guard mode == 0 || mode == 3 else { return nil }
            return .number(try field(p, 1).map { try double($0) } ?? 0)
        case 17:
            guard let p = try self.table(table, 12),
                  let x = try self.table(p, 0), let y = try self.table(p, 1) else { return nil }
            return .size(Size2(width: try field(x, 1).map { try double($0) } ?? 0,
                               height: try field(y, 1).map { try double($0) } ?? 0))
        case 19, 20:
            func axis(_ entry: Int?) throws -> Value {
                guard let entry else { return OrigamiSpacing.zero }
                return try OrigamiSpacing.axis(mode: scalar(entry, 0, 1), amount: field(entry, 1).map(double) ?? 0)
            }
            if type == 19 { return try axis(self.table(table, 14)) }
            guard let pair = try self.table(table, 15) else { return OrigamiSpacing.zeroPair }
            return try .array([axis(self.table(pair, 0)), axis(self.table(pair, 1))])
        default: return nil
        }
    }
}
