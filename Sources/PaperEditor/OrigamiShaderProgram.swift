import Foundation
import PaperEngine

/// The straight-line fragment subset of Origami's SKSL. This is a parser, not a set of
/// substitutions on either source string in the file. Only declared input names survive
/// as identifiers. In particular there's no way to emit directives, arbitrary calls,
/// loops, addresses, or accesses to Metal resources.
nonisolated struct OrigamiShaderProgram {
    enum Issue: Error {
        case unsupported(String)
    }

    struct Input {
        let name: String
        let kind: ShaderSource.Kind
        let color: Bool
    }

    private struct Expression {
        let text: String
        let width: Int
        init(_ text: String, _ width: Int) { self.text = text; self.width = width }
    }

    private static let token = try! NSRegularExpression(
        pattern: #"\s+|//[^\r\n]*|/\*[\s\S]*?\*/|[A-Za-z_][A-Za-z_0-9]*|(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?[fh]?|[(),;{}.=+*/-]"#)
    private var tokens: [String] = []
    private var index = 0
    private var current: String { index < tokens.count ? tokens[index] : "" }
    private var variables = ["iResolution": Expression("float3(frame.size * frame.scale, 0.0f)", 3)]
    private var samplesChildren = false
    private var operations = 0
    private(set) var inputs: [Input] = []

    init(_ source: String) throws {
        guard source.utf8.count <= 65_536 else { throw Issue.unsupported("The SKSL source is too large.") }
        let text = source as NSString
        var cursor = 0
        for match in Self.token.matches(in: source, range: NSRange(location: 0, length: text.length)) {
            guard match.range.location == cursor else { throw Issue.unsupported("Unrecognized SKSL syntax.") }
            cursor = NSMaxRange(match.range)
            let word = text.substring(with: match.range)
            if word.first?.isWhitespace == true || word.hasPrefix("//") || word.hasPrefix("/*") { continue }
            guard tokens.count < 4096, word.utf8.count <= 96 else { throw Issue.unsupported("The SKSL program is too complex.") }
            tokens.append(word)
        }
        guard cursor == text.length else { throw Issue.unsupported("Unrecognized SKSL syntax.") }
    }

    private mutating func take(_ token: String) -> Bool {
        guard current == token else { return false }
        index += 1
        return true
    }

    private mutating func require(_ token: String) throws {
        guard take(token) else { throw Issue.unsupported("Expected \(token) in the SKSL program.") }
    }

    private mutating func identifier() throws -> String {
        let name = current
        guard let first = name.first, first.isLetter || first == "_", variables[name] == nil,
              !["return", "main", "iImage1", "uniform", "layout"].contains(name) else {
            throw Issue.unsupported("Invalid or repeated SKSL name.")
        }
        index += 1
        return name
    }

    private static let widths = ["float": 1, "float2": 2, "float3": 3, "float4": 4,
                                 "half": 1, "half2": 2, "half3": 3, "half4": 4]
    private static func type(_ width: Int) -> String { width == 1 ? "float" : "float\(width)" }

    private mutating func uniform() throws {
        let color = take("layout")
        if color { try require("("); try require("color"); try require(")") }
        try require("uniform")
        let integer = current == "int"
        guard let width = integer ? 1 : Self.widths[current], !color || width == 4, inputs.count < 100 else {
            throw Issue.unsupported("Unsupported uniform type or too many uniforms.")
        }
        index += 1
        let name = try identifier()
        try require(";")
        // Avoid C++/Metal keywords, implementation-reserved names and preprocessor macros.
        guard name.first != "_", !name.contains("__"), name.count == 1 || name != name.uppercased(),
              !Self.reserved.contains(name), Self.widths[name] == nil else {
            throw Issue.unsupported("A uniform name is reserved in Metal.")
        }
        let kind = integer ? ShaderSource.Kind.int : ShaderSource.Kind(rawValue: Self.type(width))!
        inputs.append(Input(name: name, kind: kind, color: color))
        // An Index remains an int in Inputs, but only an explicit float() conversion may
        // bring it into float math. In particular, never silently turn integer division into float.
        variables[name] = Expression("in.\(name)", integer ? 0 : width)
    }

    private static let reserved = Set("alignas alignof and and_eq asm auto bitand bitor bool break case catch char class compl concept const consteval constexpr constinit const_cast continue co_await co_return co_yield decltype default delete do double dynamic_cast else enum explicit export extern false float for friend goto if inline int long mutable namespace new noexcept not not_eq nullptr operator or or_eq private protected public register reinterpret_cast requires short signed sizeof static static_assert static_cast struct switch template this thread_local throw true try typedef typeid typename union unsigned using virtual void volatile wchar_t while xor xor_eq constant device thread threadgroup threadgroup_imageblock fragment kernel vertex sampler texture texture2d packed_float2 packed_float3 packed_float4 uint ushort uchar ulong half Inputs Frame".split(separator: " ").map(String.init))

    /// Origami supplies only iResolution and iImage1. Time, including a uniform named
    /// `time` or `iTime`, comes from an ordinary patch cable, not the GPU clock.
    mutating func translate() throws -> String {
        while current == "uniform" || current == "layout" { try uniform() }
        guard take("half4") || take("float4") else { throw Issue.unsupported("Expected a half4 or float4 main function.") }
        try require("main"); try require("("); try require("float2")
        let coord = try identifier()
        variables[coord] = Expression("(frame.position * frame.scale)", 2)
        try require(")"); try require("{")
        var lines: [String] = []
        while !take("return") {
            _ = take("const")
            guard let width = Self.widths[current], lines.count < 128 else {
                throw Issue.unsupported("Only local float declarations and a final return are supported in main.")
            }
            index += 1
            let name = try identifier()
            try require("=")
            let value = try expression()
            guard value.width == width else { throw Issue.unsupported("Local variable type mismatch.") }
            try require(";")
            let local = "local\(lines.count)"
            variables[name] = Expression(local, width)
            lines.append("    \(Self.type(width)) \(local) = \(value.text);")
        }
        let result = try expression()
        guard result.width == 4 else { throw Issue.unsupported("The shader must return four color components.") }
        try require(";"); try require("}")
        guard current.isEmpty else { throw Issue.unsupported("Unexpected code after main.") }
        var source = ""
        if !inputs.isEmpty {
            source = "struct Inputs {\n" + inputs.map { "    \($0.kind.rawValue) \($0.name);\n" }.joined() + "};\n"
        }
        if samplesChildren {
            // DRShaderLayer uses linear filtering and clamps to edge. Tango's content()
            // returns straight color; SKSL child.eval returns premultiplied color.
            source += """
            static inline float4 childPixel(Frame frame, float2 p) {
                float2 last = max(frame.size * frame.scale - 0.5f, float2(0.5f));
                float4 c = content(frame, clamp(p, float2(0.5f), last) / frame.scale);
                return float4(c.rgb * c.a, c.a);
            }

            """
        }
        lines.append("    float4 pixel = \(result.text);")
        // Tango's entry point premultiplies after calling shader().
        lines.append("    return pixel.a > 0.0f ? float4(pixel.rgb / pixel.a, pixel.a) : float4(0.0f);")
        return source + "float4 shader(Frame frame, Inputs in) {\n" + lines.joined(separator: "\n") + "\n}"
    }

    private static let precedence = ["+": 1, "-": 1, "*": 2, "/": 2]

    private mutating func expression(_ minimum: Int = 0, depth: Int = 0) throws -> Expression {
        guard depth < 32, operations < 512 else { throw Issue.unsupported("The SKSL expression is too complex.") }
        operations += 1
        var value = try atom(depth + 1)
        if take(".") {
            let swizzle = current
            guard (1...4).contains(swizzle.count), value.width > 1,
                  ["xyzw", "rgba"].contains(where: { alphabet in swizzle.allSatisfy { alphabet.prefix(value.width).contains($0) } }) else {
                throw Issue.unsupported("Unsupported vector swizzle.")
            }
            index += 1
            value = Expression("\(value.text).\(swizzle)", swizzle.count)
        }
        while let precedence = Self.precedence[current], precedence >= minimum {
            let op = current
            index += 1
            let right = try expression(precedence + 1, depth: depth + 1)
            guard value.width > 0, right.width > 0, value.width == right.width || min(value.width, right.width) == 1 else {
                throw Issue.unsupported("Incompatible operands in SKSL arithmetic.")
            }
            value = Expression("(\(value.text) \(op) \(right.text))", max(value.width, right.width))
        }
        return value
    }

    private mutating func atom(_ depth: Int) throws -> Expression {
        if take("(") {
            let value = try expression(depth: depth)
            try require(")")
            return value
        }
        if take("-") {
            let value = try expression(3, depth: depth)
            return Expression("(-\(value.text))", value.width)
        }
        let word = current
        guard !word.isEmpty else { throw Issue.unsupported("Incomplete SKSL expression.") }
        index += 1
        if let value = variables[word] { return value }
        if word.first?.isNumber == true || word.first == "." {
            let number = word.hasSuffix("h") || word.hasSuffix("f") ? String(word.dropLast()) : word
            if let f = Float(number), f.isFinite { return Expression("\(f)f", 1) }
        }
        if word == "iImage1" { try require("."); try require("eval") }
        try require("(")
        var args: [Expression] = []
        repeat {
            guard args.count < 4 else { throw Issue.unsupported("Too many arguments.") }
            args.append(try expression(depth: depth))
        } while take(",")
        try require(")")
        let widths = args.map(\.width)
        if word == "iImage1", widths == [2] {
            samplesChildren = true
            return Expression("childPixel(frame, \(args[0].text))", 4)
        }
        if let width = Self.widths[word], widths == [1] || widths == [0] || (!widths.contains(0) && widths.reduce(0, +) == width) {
            return Expression("\(Self.type(width))(\(args.map(\.text).joined(separator: ", ")))", width)
        }
        guard !widths.contains(0) else { throw Issue.unsupported("Convert Index inputs with float() before using them in math.") }
        let width = widths.max() ?? 1
        var result = width
        switch word {
        case "abs", "acos", "asin", "atan", "ceil", "cos", "exp", "exp2", "floor", "fract", "log", "log2", "sign", "sin", "sqrt", "tan":
            guard args.count == 1 else { throw Issue.unsupported("Expected one argument.") }
        case "length", "normalize":
            guard args.count == 1, width > 1 else { throw Issue.unsupported("Expected one vector.") }
            if word == "length" { result = 1 }
        case "dot", "distance":
            guard widths == [width, width], width > 1 else { throw Issue.unsupported("Expected matching vectors.") }
            result = 1
        case "min", "max", "pow", "step", "mix", "smoothstep", "clamp":
            let count = ["min", "max", "pow", "step"].contains(word) ? 2 : 3
            guard args.count == count, widths.allSatisfy({ $0 == 1 || $0 == width }) else {
                throw Issue.unsupported("Incompatible SKSL math arguments.")
            }
            for i in args.indices where args[i].width != width {
                args[i] = Expression("\(Self.type(width))(\(args[i].text))", width)
            }
        default: throw Issue.unsupported("Unsupported SKSL function or constructor.")
        }
        return Expression("\(word)(\(args.map(\.text).joined(separator: ", ")))", result)
    }
}
