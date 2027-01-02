import Foundation
import PaperModel

/// Origami's JSON (`Unstructured`) semantics, for the structure patches imported from it.
///
/// Adapted from Origami's `Unstructured` conversions (`foundation/unstructured.cpp`,
/// `foundation/value.cpp`, `foundation/types.cpp`, `foundation/gradient_color_utils.cpp`,
/// `foundation/color_utils.cpp`), copyright Meta Platforms, Inc. and affiliates and licensed
/// under the Apache License 2.0 (see LICENSE-Origami).
///
/// Tango's values differ from Origami's in ways these functions bridge:
/// - There is no null. Origami's UNDEFINED (a missing key, JSON `null`, text that is not
///   JSON, an unset JSON input) is empty text, as Parse JSON reads `null`.
/// - Numbers are all doubles; Origami's INTEGER and FLOAT print alike for whole numbers.
/// - A point, size or color stored in JSON becomes the object Origami stores for it.
public enum OrigamiJSON {
    /// Origami's UNDEFINED.
    public static let undefined = Value.text("")

    /// The value types a structure patch's variant port can take, JSON first as Origami's
    /// default variant.
    public static let variantTypes: [PortType] = [.json, .number, .bool, .text, .point, .size, .color]

    /// What Origami stores in JSON for a value (`Unstructured(const Value&)`): points and sizes
    /// as `{"X", "Y"}`, a color as its solid gradient description. Only the outer value is
    /// converted, as Origami converts only the value it is given.
    public static func stored(_ value: Value) -> Value {
        switch value {
        case let .point(p): .object(["X": .number(p.x), "Y": .number(p.y)])
        case let .size(s): .object(["X": .number(s.width), "Y": .number(s.height)])
        case let .color(c): gradient(c)
        case let .pulse(p): .bool(p)
        default: value
        }
    }

    static func vectorColor(_ c: ColorValue) -> Value {
        .object(["X": .number(c.red), "Y": .number(c.green), "Z": .number(c.blue), "W": .number(c.alpha)])
    }

    package static func readVectorColor(_ value: Value, in space: OrigamiColorSpace) -> Value {
        let v = vector(value, 4)
        let color = ColorValue(red: v[0].clampedFinite, green: v[1].clampedFinite,
                               blue: v[2].clampedFinite, alpha: v[3].clampedFinite)
        return .color(space.color(fromSource: color))
    }

    /// `GradientColor(Color)` as `Unstructured`: a solid color keeps X, Y, Z and W for the
    /// legacy four-component readers, and its stop's hex leaves the alpha out.
    static func gradient(_ c: ColorValue) -> Value {
        .object([
            "type": .text("none"),
            "startPoint": .object(["x": .number(0), "y": .number(0)]),
            "endPoint": .object(["x": .number(1), "y": .number(1)]),
            "stops": .array([.object(["color": .text(String(OrigamiColorMath.hex(c).dropFirst())), "progress": .number(0)])]),
            "ratio": .number(1),
            "X": .number(c.red), "Y": .number(c.green), "Z": .number(c.blue), "W": .number(c.alpha),
        ])
    }

    /// The value Origami reads from JSON as `type` (`Value(Unstructured).asType(T)`).
    public static func read(_ value: Value, as type: PortType) -> Value {
        let json = stored(value)
        switch type {
        case .json: return json
        case .number: return .number(number(json).clampedFinite)
        case .bool: return .bool(bool(json))
        case .text: return .text(text(json))
        case .point:
            let v = vector(json, 2)
            return .point(Point2(x: v[0], y: v[1]))
        case .size:
            let v = vector(json, 2)
            return .size(Size2(width: v[0], height: v[1]))
        case .color: return .color(color(json))
        case .array, .pulse: return json.converted(to: type)
        }
    }

    /// What a reader of `type` sees where Origami writes UNDEFINED.
    public static func missing(as type: PortType) -> Value {
        switch type {
        case .json: undefined
        case .text: .text("null")
        case .color: .color(.clear)
        default: Value.defaultValue(for: type)
        }
    }

    /// `Unstructured::asFloat`: numbers, booleans as 0 or 1, text parsed; everything else 0.
    public static func number(_ value: Value) -> Double {
        switch value {
        case let .number(n): n
        case let .bool(b): b ? 1 : 0
        case let .text(t): parseFloat(t)
        default: 0
        }
    }

    /// `Unstructured::asBool`: objects and arrays are true, text when it is not empty.
    public static func bool(_ value: Value) -> Bool {
        switch stored(value) {
        case let .bool(b): b
        case .object, .array: true
        case let .text(t): !t.isEmpty
        case let .number(n): n != 0
        default: false
        }
    }

    /// `Unstructured::asString`: text as it is; objects and arrays as compact JSON, their keys
    /// in byte order and unescaped, strings inside escaping only double quotes.
    public static func text(_ value: Value) -> String {
        if case let .text(t) = value { return t }
        return nested(value)
    }

    private static func nested(_ value: Value) -> String {
        switch stored(value) {
        case let .text(t): "\"" + t.replacingOccurrences(of: "\"", with: "\\\"") + "\""
        case let .number(n): format(n)
        case let .bool(b): b ? "true" : "false"
        case let .array(items): "[" + items.map(nested).joined(separator: ",") + "]"
        case let .object(fields):
            "{" + sortedKeys(fields).map { "\"\($0)\":" + nested(fields[$0]!) }.joined(separator: ",") + "}"
        default: "\"\""
        }
    }

    /// `ToStringVisitor(Float)`: five decimals below 1000 and four from it, without trailing
    /// zeros or a trailing point, and 0 for -0.
    public static func format(_ n: Double) -> String {
        var text = String(format: abs(n) >= 1000 ? "%.4f" : "%.5f", n)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text == "-0" ? "0" : text
    }

    /// `stringToFloat(s, acceptPercentage: true)`: `strtod` over the whole text, or over all
    /// but a final `%` to divide by 100. Other text is 1 when it is not empty, else 0.
    /// Like `std::string::c_str`, the text ends at its first NUL for `strtod`.
    public static func parseFloat(_ text: String) -> Double {
        parseDimension(text).number
    }

    static func parseDimension(_ text: String) -> (number: Double, isPercentage: Bool) {
        let other: (Double, Bool) = (text.utf8.isEmpty ? 0 : 1, false)
        return text.withCString { start in
            var end: UnsafeMutablePointer<CChar>?
            let value = strtod(start, &end)
            guard let end, end != UnsafeMutablePointer(mutating: start) else { return other }
            if end.pointee == 0 { return (value.clampedFinite, false) }
            if end.pointee == CChar(UInt8(ascii: "%")), text.utf8.last == UInt8(ascii: "%") {
                return ((value / 100).clampedFinite, true)
            }
            return other
        }
    }

    /// `conversion::floatToInteger`: rounded to 0.00001 (0.0001 above 1000), then truncated.
    public static func integer(_ n: Double) -> Int {
        guard n.isFinite else { return 0 }
        let accuracy = n > 1000 ? 0.0001 : 0.00001
        let rounded = ((n / accuracy).rounded() * accuracy).clampedFinite(-9e18...9e18)
        return Int(rounded)
    }

    /// `AsFloatVec2/3/4Visitor`: an object's X, Y, Z and W, matched without case and the
    /// uppercase key first (it sorts first); an array's first elements; a number, boolean or
    /// parsed text repeated; zero otherwise.
    static func vector(_ value: Value, _ count: Int) -> [Double] {
        switch stored(value) {
        case let .object(fields):
            return ["X", "Y", "Z", "W"].prefix(count).map { axis in
                (fields[axis] ?? fields[axis.lowercased()]).map(number) ?? 0
            }
        case let .array(items):
            return (0..<count).map { $0 < items.count ? number(items[$0]) : 0 }
        case let .number(n): return Array(repeating: n, count: count)
        case let .bool(b): return Array(repeating: b ? 1 : 0, count: count)
        case let .text(t): return Array(repeating: parseFloat(t), count: count)
        default: return Array(repeating: 0, count: count)
        }
    }

    /// `ToGradientColorVisitor(Unstructured)`: an object with map stops is a gradient, of which
    /// Tango keeps the first stop's color; otherwise the value's X, Y, Z and W.
    static func color(_ value: Value) -> ColorValue {
        if case let .object(fields) = stored(value), case let .array(stops)? = fields["stops"],
           let first = stops.lazy.compactMap({ stop -> [String: Value]? in
               if case let .object(stop) = stop { return stop }
               return nil
           }).first {
            if case let .text(code)? = first["color"] { return OrigamiColorMath.color(hex: code) }
            return ColorValue(red: 0, green: 0, blue: 0)
        }
        return readVectorColor(value, in: .sRGB).colorValue
    }

    /// Keys in `std::map` order: by their UTF-8 bytes.
    public static func sortedKeys(_ fields: [String: Value]) -> [String] {
        fields.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// The field whose key has exactly these bytes. Swift's dictionary also matches a key
    /// written with other but equivalent Unicode, which `std::map` does not.
    static func field(_ fields: [String: Value], _ key: String) -> Value? {
        guard let index = fields.index(forKey: key), fields[index].key.utf8.elementsEqual(key.utf8) else { return nil }
        return fields[index].value
    }

    /// `map[key] = value`, replacing a key Swift takes for the same one.
    static func set(_ fields: inout [String: Value], _ key: String, _ value: Value) {
        if let index = fields.index(forKey: key) { fields.remove(at: index) }
        fields[key] = value
    }

    /// `Unstructured::asPrettyString` uses stream formatting, not the compact string cast.
    /// In particular booleans print as digits, and `double_escape` leaves quotes alone.
    static func pretty(_ value: Value) -> String {
        var result = ""
        func write(_ value: Value, indent: String) {
            switch stored(value) {
            case let .object(fields):
                result += "{\n"
                let child = indent + "  "
                for (index, key) in sortedKeys(fields).enumerated() {
                    result += child + "\"" + key + "\": "
                    write(fields[key]!, indent: child)
                    result += index + 1 == fields.count ? "\n" : ",\n"
                }
                result += indent + "}"
            case let .array(items):
                result += "[\n"
                let child = indent + "  "
                for (index, item) in items.enumerated() {
                    result += child
                    write(item, indent: child)
                    result += index + 1 == items.count ? "\n" : ",\n"
                }
                result += indent + "]"
            case let .bool(flag): result += flag ? "1" : "0"
            case let .number(number):
                if let integer = Int64(exactly: number) { result += String(integer) }
                else { result += String(format: "%.6g", number) }
            case let .text(text):
                guard !text.isEmpty else { result += "null"; return }
                result += "\""
                for scalar in text.unicodeScalars {
                    switch scalar.value {
                    case 7: result += "\\a"
                    case 8: result += "\\b"
                    case 9: result += "\\t"
                    case 10: result += "\\n"
                    case 11: result += "\\v"
                    case 12: result += "\\f"
                    case 13: result += "\\r"
                    default: result.unicodeScalars.append(scalar)
                    }
                }
                result += "\""
            default: preconditionFailure("Expected a stored JSON value")
            }
        }
        write(value, indent: "")
        return result
    }

    /// StructurePathPatch.cpp: a wildcard applies only to the next lookup. Recursive
    /// descent visits each field's children before collecting that field.
    static func atPath(_ path: String, in root: Value) -> Value? {
        enum Search { case direct, wildcard, recursive }
        var search = Search.direct
        var current: Value? = stored(root)
        var quoted = ""
        for part in path.utf8.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false) {
            var token = String(decoding: part, as: UTF8.self)
            if !quoted.isEmpty {
                quoted += "." + token
                guard token.utf8.last == 34 else { continue }
                token = quoted
                quoted = ""
            } else if token.utf8.first == 34, token.utf8.last != 34 {
                quoted = token
                continue
            }
            if token.isEmpty { search = .recursive; continue }
            if token == "*" { search = .wildcard; continue }
            defer { search = .direct }
            if token.utf8.allSatisfy({ (48...57).contains($0) }) {
                let index = Int(token) ?? Int.max
                func item(_ value: Value) -> Value? {
                    guard case let .array(items) = value, items.indices.contains(index) else { return nil }
                    return items[index]
                }
                if search == .wildcard, case let .array(items)? = current {
                    current = .array(items.compactMap(item))
                } else if search == .wildcard {
                    current = nil
                } else {
                    current = current.flatMap(item)
                }
                continue
            }
            if token.utf8.first == 34, token.utf8.last == 34 {
                token = String(decoding: token.utf8.dropFirst().dropLast(), as: UTF8.self)
            }
            switch search {
            case .direct:
                current = current.flatMap { field(object($0), token) }
            case .wildcard:
                func lookup(_ value: Value) -> Value? { field(object(value), token) }
                switch current {
                case let .array(items)?: current = .array(items.compactMap(lookup))
                case let .object(fields)?: current = .array(sortedKeys(fields).compactMap { lookup(fields[$0]!) })
                default: current = .array([])
                }
            case .recursive:
                var matches: [Value] = []
                func visit(_ value: Value) {
                    switch value {
                    case let .object(fields):
                        for key in sortedKeys(fields) {
                            let child = fields[key]!
                            visit(child)
                            if key.utf8.elementsEqual(token.utf8) { matches.append(child) }
                        }
                    case let .array(items): items.forEach(visit)
                    default: break
                    }
                }
                if let current { visit(current) }
                current = .array(matches)
            }
        }
        return current == undefined ? nil : current
    }

    /// `Unstructured::asMap`: an object, or nothing.
    static func object(_ value: Value) -> [String: Value] {
        if case let .object(fields) = stored(value) { return fields }
        return [:]
    }

    /// JSON to Shape (`UnstructuredToShapePatch`, Engine/builtins/structure_formatter.cpp)
    /// through `PathBuilder::build(Unstructured)` (foundation/path_builder.cpp): the `path`
    /// array's moveTo, lineTo, curveTo and closePath steps in order, every point read as
    /// `FloatVec2(Unstructured)` and multiplied by `space`. Keys and type names match byte
    /// for byte. The first failing step empties the path; its error is the builder's, and
    /// empty for a step that is not an object. The steps' order is never checked.
    static func shape(_ json: Value, space: Point2) -> (commands: [Value], error: String) {
        guard case let .object(root) = stored(json), let steps = field(root, "path") else { return ([], "missing path key") }
        guard case let .array(items) = steps else { return ([], "missing instructions array") }
        var builder = OrigamiPathBuilder()
        func point(_ fields: [String: Value], _ key: String) -> Point2? {
            guard let value = field(fields, key) else { return nil }
            let v = vector(value, 2)
            return Point2(x: v[0] * space.x, y: v[1] * space.y)
        }
        for item in items {
            guard case let .object(fields) = item else { return ([], "") }
            guard let type = field(fields, "type") else { return ([], "type") }
            let name = text(type)
            func named(_ instruction: String) -> Bool { name.utf8.elementsEqual(instruction.utf8) }
            if named("moveTo") || named("lineTo") {
                guard let end = point(fields, "point") else { return ([], "point") }
                if named("moveTo") { builder.move(to: end) } else { builder.line(to: end) }
            } else if named("curveTo") {
                // Each missing key overwrites the error, so the last one missing names it.
                let end = point(fields, "point"), from = point(fields, "curveFrom"), to = point(fields, "curveTo")
                guard let end, let from, let to else {
                    return ([], to == nil ? "curveTo" : from == nil ? "curveFrom" : "point")
                }
                builder.curve(from, to, to: end)
            } else if named("closePath") {
                builder.close()
            } else {
                return ([], name)
            }
        }
        return (builder.commands, "")
    }
}

private struct ArrayAppendState: Sendable {
    let arrays: [Value]
    let triggers: [Value]
}

// Unstructured::operator< converts the right operand to the left one's type.
// This isn't a strict weak ordering for mixed JSON, so don't pass it to Swift's
// sort. Merge with bounded indices even if two values each compare below the other.
private func sortedJSON(_ items: [Value], ascending: Bool) -> [Value] {
    func less(_ a: Value, _ b: Value) -> Bool {
        switch a {
        case let .number(n): n < OrigamiJSON.number(b)
        case let .bool(flag): !flag && OrigamiJSON.bool(b)
        case let .text(s): s.utf8.lexicographicallyPrecedes(OrigamiJSON.text(b).utf8)
        default: false
        }
    }
    guard items.count > 1 else { return items }
    var result = items
    var left: [Value] = []
    func sort(_ start: Int, _ end: Int) {
        guard end - start > 1 else { return }
        let middle = start + (end - start) / 2
        sort(start, middle)
        sort(middle, end)
        func precedes(_ a: Value, _ b: Value) -> Bool { ascending ? less(a, b) : less(b, a) }
        guard precedes(result[middle], result[middle - 1]) else { return }
        left.removeAll(keepingCapacity: true)
        left.append(contentsOf: result[start..<middle])
        var i = 0, j = middle, destination = start
        while i < left.count {
            if j < end && precedes(result[j], left[i]) {
                result[destination] = result[j]
                j += 1
            } else {
                result[destination] = left[i]
                i += 1
            }
            destination += 1
        }
    }
    sort(0, items.count)
    return result
}

// Origami's structure patches (Engine/builtins/structure_patches.cpp,
// structure_formatter.cpp and DataFilePatch.cpp).
private extension EvalContext {
    func jsonItem(_ value: Value) -> Value {
        guard let jsonVectorSpace, case let .color(color) = value else { return OrigamiJSON.stored(value) }
        return OrigamiJSON.vectorColor(jsonVectorSpace.sourceComponents(of: color))
    }

    func readItem(_ value: Value) -> Value {
        guard let jsonVectorSpace, valueType == .color else { return OrigamiJSON.read(value, as: valueType) }
        return OrigamiJSON.readVectorColor(value, in: jsonVectorSpace)
    }
}

extension StandardPatches {
    static let origamiStructure: [PatchDefinition] = [
        PatchDefinition(kind: "origamiJSONValue", name: "JSON Value", category: .data,
            summary: "Holds or passes along a JSON value, including nested objects and arrays.",
            inputs: [PortSpec("value", "Value", .json, OrigamiJSON.undefined)],
            outputs: [PortSpec("value", "Value", .json, OrigamiJSON.undefined)]
        ) { ctx in ctx.outputs[0] = ctx.inputs[0] },
        PatchDefinition(kind: "origamiDataFile", name: "JSON File", category: .data,
            summary: "Reads the editable JSON text copied from an imported data file.",
            inputs: [PortSpec("resource", "File Contents", .text)],
            outputs: [PortSpec("contents", "Contents", .json, OrigamiJSON.undefined)]
        ) { ctx in
            ctx.outputs[0] = Value.parseJSON(ctx.text(0)) ?? OrigamiJSON.undefined
        },
        PatchDefinition(kind: "origamiReadJSON", name: "JSON to Value", category: .data,
            summary: "Reads a JSON value as a number, boolean, text, color, point or size.",
            inputs: [PortSpec("json", "JSON", .json, OrigamiJSON.undefined),
                     PortSpec("colorSpace", "Color Space", .text, .text(OrigamiColorSpace.sRGB.rawValue),
                              options: OrigamiColorSpace.allCases.map(\.rawValue))],
            outputs: [.generic("value", "Value", .number(0))],
            genericTypes: anyValue
        ) { ctx in
            if ctx.valueType == .color {
                let space = OrigamiColorSpace(ctx.inputs[1])
                ctx.outputs[0] = ctx.jsonVectorSpace == nil
                    ? .color(space.color(fromSource: OrigamiJSON.color(ctx.inputs[0])))
                    : OrigamiJSON.readVectorColor(ctx.inputs[0], in: space)
            } else {
                ctx.outputs[0] = OrigamiJSON.read(ctx.inputs[0], as: ctx.valueType)
            }
        },
        PatchDefinition(kind: "origamiValueForKey", name: "Value for Key", category: .data,
            summary: "Reads one key of a JSON object. A missing key, or anything that is not an object, gives nothing.",
            inputs: [PortSpec("object", "Object", .json, .object([:])), PortSpec("key", "Key", .text)],
            outputs: [.generic("value", "Value", OrigamiJSON.undefined)],
            genericTypes: OrigamiJSON.variantTypes
        ) { ctx in
            let found = OrigamiJSON.field(OrigamiJSON.object(ctx.inputs[0]), ctx.text(1))
            ctx.outputs[0] = found.map(ctx.readItem) ?? OrigamiJSON.missing(as: ctx.valueType)
        },
        PatchDefinition(kind: "origamiValueAtIndex", name: "Value at Index", category: .data,
            summary: "Reads one element of a JSON array, counting from 0, or the key of an object written as that number.",
            inputs: [PortSpec("array", "Array", .json, .array([])), PortSpec("index", "Index", .number)],
            outputs: [.generic("value", "Value", OrigamiJSON.undefined)],
            genericTypes: OrigamiJSON.variantTypes
        ) { ctx in
            let index = OrigamiJSON.integer(ctx.number(1))
            let found: Value?
            switch OrigamiJSON.stored(ctx.inputs[0]) {
            case let .array(items): found = items.indices.contains(index) ? items[index] : nil
            case let .object(fields): found = OrigamiJSON.field(fields, String(index))
            default: found = nil
            }
            ctx.outputs[0] = found.map(ctx.readItem) ?? OrigamiJSON.missing(as: ctx.valueType)
        },
        PatchDefinition(kind: "origamiJSONObject", name: "JSON Object", category: .data,
            summary: "Makes a JSON object with one key and its value. An empty key makes an empty object.",
            inputs: [PortSpec("key", "Key", .text), .generic("value", "Value", OrigamiJSON.undefined)],
            outputs: [PortSpec("object", "Object", .json, .object([:]))],
            genericTypes: OrigamiJSON.variantTypes
        ) { ctx in
            let key = ctx.text(0)
            ctx.outputs[0] = .object(key.isEmpty ? [:] : [key: ctx.jsonItem(ctx.inputs[1])])
        },
        PatchDefinition(kind: "origamiSetValueForKey", name: "Set Value for Key", category: .data,
            summary: "Copies a JSON object with one key set to a value. Anything that is not an object starts empty; an empty key changes nothing.",
            inputs: [PortSpec("object", "Object", .json, .object([:])), PortSpec("key", "Key", .text),
                     .generic("value", "Value", OrigamiJSON.undefined)],
            outputs: [PortSpec("object", "Object", .json, .object([:]))],
            genericTypes: OrigamiJSON.variantTypes
        ) { ctx in
            var fields = OrigamiJSON.object(ctx.inputs[0])
            let key = ctx.text(1)
            if !key.isEmpty { OrigamiJSON.set(&fields, key, ctx.jsonItem(ctx.inputs[2])) }
            ctx.outputs[0] = .object(fields)
        },
        PatchDefinition(kind: "origamiGetKeys", name: "Get Keys", category: .data,
            summary: "Lists the keys of a JSON object as an array of text, in byte order. Anything else has none.",
            inputs: [PortSpec("object", "Object", .json, .object([:]))],
            outputs: [PortSpec("keys", "Keys", .json, .array([]))]
        ) { ctx in
            ctx.outputs[0] = .array(OrigamiJSON.sortedKeys(OrigamiJSON.object(ctx.inputs[0])).map(Value.text))
        },
        PatchDefinition(kind: "origamiObjectJoin", name: "Object Join", category: .data,
            summary: "Merges JSON objects in input order: a later object's keys replace an earlier one's. Inputs that are not objects add nothing. Right-click to add or remove inputs.",
            inputs: [PortSpec("object", "Object", .json, .object([:]))],
            outputs: [PortSpec("object", "Object", .json, .object([:]))],
            variableInputs: VariableInputs(standard: 2, range: 2...100)
        ) { ctx in
            var merged: [String: Value] = [:]
            for input in ctx.inputs {
                for (key, value) in OrigamiJSON.object(input) { OrigamiJSON.set(&merged, key, value) }
            }
            ctx.outputs[0] = .object(merged)
        },
        PatchDefinition(kind: "origamiJSONToText", name: "JSON to Text", category: .data,
            summary: "Formats a JSON value for display with indented arrays and objects.",
            inputs: [PortSpec("json", "JSON", .json, OrigamiJSON.undefined)],
            outputs: [PortSpec("text", "Text", .text)]
        ) { ctx in ctx.outputs[0] = .text(OrigamiJSON.pretty(ctx.inputs[0])) },
        PatchDefinition(kind: "origamiJSONToLottie", name: "JSON to Lottie", category: .utility,
            summary: "Builds a Lottie animation from a JSON object. Connect it to a Lottie view to play it.",
            inputs: [PortSpec("json", "JSON", .json, OrigamiJSON.undefined)],
            outputs: [PortSpec("animation", "Lottie Animation", .text), PortSpec("error", "Error", .bool)]
        ) { ctx in
            let source = OrigamiLottie.source(ctx.inputs[0])
            ctx.outputs[0] = .text(source ?? "")
            ctx.outputs[1] = .bool(source == nil)
        },
        PatchDefinition(kind: "origamiJSONToShape", name: "JSON to Shape", category: .data,
            summary: "Draws a shape from a JSON object whose path array lists moveTo, lineTo, curveTo and closePath steps. Every point is multiplied by Coordinate Space.",
            inputs: [PortSpec("json", "JSON", .json, OrigamiJSON.undefined),
                     PortSpec("coordinateSpace", "Coordinate Space", .point, .point(Point2(x: 1, y: 1)))],
            outputs: [PortSpec("shape", "Shape", .array), PortSpec("error", "Error", .text)]
        ) { ctx in
            let built = OrigamiJSON.shape(ctx.inputs[0], space: ctx.point(1))
            ctx.outputs[0] = .array(built.commands)
            ctx.outputs[1] = .text(built.error)
        },
        PatchDefinition(kind: "origamiValueAtPath", name: "Value at Path", category: .data,
            summary: "Looks up nested keys and array positions. Use items.*.name for every item’s name.",
            inputs: [PortSpec("object", "Object", .json, OrigamiJSON.undefined), PortSpec("path", "Path", .text)],
            outputs: [.generic("value", "Value", OrigamiJSON.undefined)],
            genericTypes: OrigamiJSON.variantTypes
        ) { ctx in
            let found = OrigamiJSON.atPath(ctx.text(1), in: ctx.inputs[0])
            ctx.outputs[0] = found.map(ctx.readItem) ?? OrigamiJSON.missing(as: ctx.valueType)
        },
        PatchDefinition(kind: "origamiJSONArray", name: "JSON Array", category: .data,
            summary: "Builds one array from the inputs in order, keeping nested arrays intact.",
            inputs: [.generic("item", "Item", OrigamiJSON.undefined)],
            outputs: [PortSpec("array", "Array", .json, .array([]))],
            genericTypes: OrigamiJSON.variantTypes, variableInputs: VariableInputs(standard: 1, range: 1...100)
        ) { ctx in ctx.outputs[0] = .array(ctx.inputs.map(ctx.jsonItem)) },
        PatchDefinition(kind: "origamiArrayAppend", name: "Array Append", category: .data,
            summary: "Adds one item when Append turns on. Changing Array rebuilds the result from the new array.",
            inputs: [PortSpec("array", "Array", .json, .array([])), PortSpec("item", "Item", .json, OrigamiJSON.undefined),
                     PortSpec("append", "Append", .bool)],
            outputs: [PortSpec("array", "Array", .json, .array([]))]
        ).wholeLoop { ctx in
            let previous = ctx.state(as: ArrayAppendState.self)
            let arrays = ctx.inputs[0], triggers = ctx.inputs[2]
            let count = max(1, arrays.count, ctx.inputs[1].count, triggers.count)
            // isDirtyAtLoopIndex tests the whole port, plus any newly added rows.
            let changed = previous.map { !OrigamiComparison.same(.array($0.arrays), .array(arrays), type: .json) } ?? true
            let triggered = ctx.triggerForcedDirty || previous?.triggers != triggers
            ctx.state = ArrayAppendState(arrays: arrays, triggers: triggers)
            if ctx.outputs.count > count { ctx.outputs.removeLast(ctx.outputs.count - count) }
            let first = changed || triggered ? 0 : ctx.outputs.count
            for row in first..<count {
                let append = OrigamiComparison.value(ctx, 2, row: row, type: .bool).boolValue
                guard changed || row >= ctx.outputs.count || (triggered && append) else { continue }
                var items = OrigamiComparison.value(ctx, 0, row: row, type: .json).arrayValue
                if append {
                    items.append(OrigamiJSON.stored(OrigamiComparison.value(ctx, 1, row: row, type: .json)))
                }
                if row == ctx.outputs.count { ctx.outputs.append([.array(items)]) }
                else { ctx.outputs[row][0] = .array(items) }
            }
        },
        PatchDefinition(kind: "origamiArraySort", name: "Array Sort", category: .data,
            summary: "Sorts numbers, text or booleans in a JSON array without changing nested items.",
            inputs: [PortSpec("array", "Array", .json, .array([])), PortSpec("ascending", "Ascending", .bool, .bool(true))],
            outputs: [PortSpec("array", "Array", .json, .array([]))]
        ).wholeLoop { ctx in
            let count = max(1, ctx.inputs[0].count, ctx.inputs[1].count)
            ctx.outputs = (0..<count).map { row in
                let items = OrigamiComparison.value(ctx, 0, row: row, type: .json).arrayValue
                let ascending = OrigamiComparison.value(ctx, 1, row: row, type: .bool).boolValue
                return [.array(sortedJSON(items, ascending: ascending))]
            }
        },
        PatchDefinition(kind: "origamiArrayJoin", name: "Array Join", category: .data,
            summary: "Combines arrays in input order. Other inputs add nothing.",
            inputs: [PortSpec("array", "Array", .json, .array([]))],
            outputs: [PortSpec("array", "Array", .json, .array([]))],
            variableInputs: VariableInputs(standard: 2, range: 2...100)
        ) { ctx in ctx.outputs[0] = .array(ctx.inputs.flatMap(\.arrayValue)) },
        PatchDefinition(kind: "origamiArrayReverse", name: "Array Reverse", category: .data,
            summary: "Reverses the elements of an array.",
            inputs: [PortSpec("array", "Array", .json, .array([]))],
            outputs: [PortSpec("array", "Array", .json, .array([]))]
        ) { ctx in ctx.outputs[0] = .array(Array(ctx.inputs[0].arrayValue.reversed())) },
        PatchDefinition(kind: "origamiSubarray", name: "Subarray", category: .data,
            summary: "Reads part of an array, starting at the nearest valid position.",
            inputs: [PortSpec("array", "Array", .json, .array([])), PortSpec("location", "Location", .number),
                     PortSpec("length", "Length", .number, .number(1))],
            outputs: [PortSpec("subarray", "Subarray", .json, .array([]))]
        ) { ctx in
            let items = ctx.inputs[0].arrayValue
            let start = max(0, min(OrigamiJSON.integer(ctx.number(1)), items.count - 1))
            let length = max(0, min(OrigamiJSON.integer(ctx.number(2)), items.count - start))
            ctx.outputs[0] = .array(Array(items[start..<(start + length)]))
        },
        PatchDefinition(kind: "origamiIndexOf", name: "Index Of", category: .data,
            summary: "Finds the first matching array item after reading each element as the selected type.",
            inputs: [PortSpec("array", "Array", .json, .array([])), .generic("item", "Item", OrigamiJSON.undefined)],
            outputs: [PortSpec("index", "Index", .number, .number(-1)), PortSpec("contains", "Contains", .bool)],
            genericTypes: OrigamiJSON.variantTypes
        ) { ctx in
            let type = ctx.valueType
            let item = type == .json ? OrigamiJSON.stored(ctx.inputs[1]) : ctx.inputs[1]
            let index = ctx.inputs[0].arrayValue.firstIndex {
                let candidate = ctx.readItem($0)
                if type == .number { return OrigamiComparison.close(candidate.numberValue, item.numberValue) }
                return OrigamiComparison.same(candidate, item, type: type)
            }
            ctx.outputs[0] = .number(Double(index ?? -1))
            ctx.outputs[1] = .bool(index != nil)
        },
        PatchDefinition(kind: "origamiTextToJSON", name: "Text to JSON", category: .data,
            summary: "Reads JSON text: an object, array, text, number or boolean. Text that is not JSON gives nothing.",
            inputs: [PortSpec("text", "Text", .text)],
            outputs: [PortSpec("json", "JSON", .json, OrigamiJSON.undefined)]
        ) { ctx in
            ctx.outputs[0] = Value.parseJSON(ctx.text(0)) ?? OrigamiJSON.undefined
        },
    ]
}
