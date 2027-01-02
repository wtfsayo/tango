import Foundation
import PaperEngine

/// A bounded fragment subset of Origami's SKSL. This is a parser, not a set of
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
        // Positive widths are float values, zero is an Index awaiting conversion.
        static let predicate = -1
        let text: String
        let width: Int
        let writable: Bool
        init(_ text: String, _ width: Int, writable: Bool = false) {
            self.text = text
            self.width = width
            self.writable = writable
        }
    }

    private struct Helper {
        let symbol: String
        let parameters: [Int]
        let result: Int
        let statements: Int
        let operations: Int
    }

    private var helpers: [String: Helper] = [:]
    private var defining: (name: String, result: Int)?
    private static let maxStatements = 128
    private static let maxOperations = 512
    private static let token = try! NSRegularExpression(
        pattern: #"\s+|//[^\r\n]*|/\*[\s\S]*?\*/|[A-Za-z_][A-Za-z_0-9]*|(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?[fh]?|[<>=!+*/-]=|&&|\|\||--|[(),;{}.=+*/<>!?:-]"#)
    private var tokens: [String] = []
    private var index = 0
    private var current: String { index < tokens.count ? tokens[index] : "" }
    private var variables = ["iResolution": Expression("float3(frame.size * frame.scale, 0.0f)", 3)]
    private var samplesChildren = false
    private var usesMod = false
    private var operations = 0
    private var statements = 0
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
              Self.widths[name] == nil, helpers[name] == nil, name != defining?.name,
              !["return", "main", "iImage1", "uniform", "layout", "if", "else", "true", "false", "const", "bool", "int"].contains(name) else {
            throw Issue.unsupported("Invalid or repeated SKSL name.")
        }
        index += 1
        return name
    }

    private static let widths = ["float": 1, "float2": 2, "float3": 3, "float4": 4,
                                 "half": 1, "half2": 2, "half3": 3, "half4": 4]
    private var valueWidth: Int? { current == "bool" ? Expression.predicate : Self.widths[current] }

    private static func type(_ width: Int) -> String {
        if width == Expression.predicate { return "bool" }
        return width == 1 ? "float" : "float\(width)"
    }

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
              !Self.reserved.contains(name) else {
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
        var definitions = ""
        while true {
            guard let width = valueWidth else { throw Issue.unsupported("Expected a typed SKSL function.") }
            index += 1
            if take("main") {
                guard width == 4 else { throw Issue.unsupported("Expected a half4 or float4 main function.") }
                break
            }
            definitions += try helper(result: width)
        }
        try require("("); try require("float2")
        let coord = try identifier()
        variables[coord] = Expression("(frame.position * frame.scale)", 2)
        try require(")"); try require("{")
        var lines: [String] = []
        guard try block(depth: 0, indent: "    ", lines: &lines) else {
            throw Issue.unsupported("Every path through main must return a color.")
        }
        guard current.isEmpty else { throw Issue.unsupported("Unexpected code after main.") }
        var source = ""
        if !inputs.isEmpty {
            source = "struct Inputs {\n" + inputs.map { "    \($0.kind.rawValue) \($0.name);\n" }.joined() + "};\n"
        }
        if usesMod {
            // SKSL rounds the quotient down, unlike fmod. Keep nested operands single-use.
            source += """
            template<typename T, typename U>
            static inline T skslMod(T x, U y) {
                return x - y * floor(x / y);
            }

            """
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
        return source + definitions + "float4 shader(Frame frame, Inputs in) {\n" + lines.joined(separator: "\n") + "\n}"
    }

    /// Publish a signature only after checking its body: calls always point backwards.
    /// Uniforms and resolution are read-only, passed explicitly alongside the arguments.
    private mutating func helper(result: Int) throws -> String {
        guard helpers.count < 16 else { throw Issue.unsupported("Too many SKSL helpers.") }
        let name = try identifier()
        guard !Self.reserved.contains(name), Builtin(rawValue: name) == nil else {
            throw Issue.unsupported("Reserved SKSL helper name.")
        }
        defining = (name, result)
        try require("(")
        var names: [String] = []
        var widths: [Int] = []
        var parameters = "Frame frame, Inputs in"
        if !take(")") {
            repeat {
                guard widths.count < 4, let width = valueWidth else {
                    throw Issue.unsupported("Expected up to four typed SKSL parameters.")
                }
                index += 1
                let parameter = try identifier()
                let symbol = "arg\(widths.count)"
                variables[parameter] = Expression(symbol, width)
                names.append(parameter)
                widths.append(width)
                parameters += ", \(Self.type(width)) \(symbol)"
            } while take(",")
            try require(")")
        }
        try require("{")
        let startStatements = statements, startOperations = operations
        var lines: [String] = []
        guard try block(depth: 0, indent: "    ", lines: &lines) else {
            throw Issue.unsupported("Every path through a helper must return a value.")
        }
        for parameter in names { variables.removeValue(forKey: parameter) }
        defining = nil
        let symbol = "skslHelper\(helpers.count)"
        helpers[name] = Helper(symbol: symbol, parameters: widths, result: result,
                               statements: statements - startStatements, operations: operations - startOperations)
        return "static inline \(Self.type(result)) \(symbol)(\(parameters)) {\n" + lines.joined(separator: "\n") + "\n}\n"
    }

    // Charge each declaration, assignment and conditional across the program, including
    // else-if arms. A terminal return is required, not another optional statement.
    private mutating func countStatement() throws {
        guard statements < Self.maxStatements else { throw Issue.unsupported("Too many SKSL statements.") }
        statements += 1
    }

    /// A branch may fall through to its enclosing block. After a guaranteed return
    /// only the closing brace is legal, even when the return came from a nested chain.
    private mutating func block(depth: Int, indent: String, lines: inout [String]) throws -> Bool {
        var locals: [String] = []
        var returns = false
        while !returns && current != "}" {
            if take("return") {
                lines.append(try returnStatement(indent: indent))
                returns = true
                continue
            }
            if take("if") {
                returns = try conditional(depth: depth, indent: indent, lines: &lines)
                continue
            }
            if variables[current] != nil {
                lines.append(try assignment(indent: indent))
                continue
            }
            try countStatement()
            let constant = take("const")
            guard let width = valueWidth else {
                throw Issue.unsupported("Expected a local declaration, assignment, conditional or return.")
            }
            index += 1
            let name = try identifier()
            try require("=")
            let value = try expression()
            guard value.width == width else { throw Issue.unsupported("Local variable type mismatch.") }
            try require(";")
            let local = "local\(statements)"
            variables[name] = Expression(local, width, writable: !constant)
            locals.append(name)
            let qualifier = constant ? "const " : ""
            lines.append("\(indent)\(qualifier)\(Self.type(width)) \(local) = \(value.text);")
        }
        try require("}")
        for name in locals { variables.removeValue(forKey: name) }
        return returns
    }

    private enum Assignment: String {
        case set = "=", add = "+=", subtract = "-=", multiply = "*=", divide = "/="
    }

    private mutating func assignment(indent: String) throws -> String {
        try countStatement()
        guard let target = variables[current], target.writable else {
            throw Issue.unsupported("Only mutable SKSL locals can be assigned.")
        }
        index += 1
        let destination = try swizzle(target, writing: true)
        guard let op = Assignment(rawValue: current) else { throw Issue.unsupported("Expected a local assignment.") }
        index += 1
        // Charge x += y like x = x + y. Only a scalar RHS can broadcast.
        if op != .set { try countOperation() }
        let value = try expression()
        if op == .set {
            guard value.width == destination.width else { throw Issue.unsupported("Local assignment type mismatch.") }
        } else {
            guard destination.width > 0, value.width == destination.width || value.width == 1 else {
                throw Issue.unsupported("Incompatible operands in SKSL compound assignment.")
            }
        }
        try require(";")
        return "\(indent)\(destination.text) \(op.rawValue) \(value.text);"
    }

    /// Emit each arm once, keeping a flat else-if chain flat in Metal too.
    private mutating func conditional(depth: Int, indent: String, lines: inout [String]) throws -> Bool {
        guard depth < 16 else { throw Issue.unsupported("SKSL conditionals are nested too deeply.") }
        let inner = indent + "    "
        var prefix = "if"
        var allReturn = true
        while true {
            try countStatement()
            try require("(")
            let condition = try expression()
            guard condition.width == Expression.predicate else { throw Issue.unsupported("Expected a boolean condition.") }
            try require(")")
            lines.append("\(indent)\(prefix) (\(condition.text)) {")
            let returns = try branch(depth: depth + 1, indent: inner, lines: &lines)
            allReturn = allReturn && returns
            guard take("else") else {
                lines.append("\(indent)}")
                return false
            }
            if take("if") {
                prefix = "} else if"
                continue
            }
            lines.append("\(indent)} else {")
            let fallbackReturns = try branch(depth: depth + 1, indent: inner, lines: &lines)
            lines.append("\(indent)}")
            return allReturn && fallbackReturns
        }
    }

    private mutating func branch(depth: Int, indent: String, lines: inout [String]) throws -> Bool {
        if take("{") {
            return try block(depth: depth, indent: indent, lines: &lines)
        }
        if take("return") {
            lines.append(try returnStatement(indent: indent))
            return true
        }
        lines.append(try assignment(indent: indent))
        return false
    }

    private mutating func returnStatement(indent: String) throws -> String {
        let result = try expression()
        try require(";")
        if let defining {
            guard result.width == defining.result else { throw Issue.unsupported("SKSL helper return type mismatch.") }
            return "\(indent)return \(result.text);"
        }
        guard result.width == 4 else { throw Issue.unsupported("The shader must return four color components.") }
        // Tango's entry point premultiplies after calling shader().
        return """
        \(indent)float4 pixel = \(result.text);
        \(indent)return pixel.a > 0.0f ? float4(pixel.rgb / pixel.a, pixel.a) : float4(0.0f);
        """
    }

    private static let precedence = ["||": 0, "&&": 1, "==": 2, "!=": 2,
                                     "<": 3, "<=": 3, ">": 3, ">=": 3,
                                     "+": 4, "-": 4, "*": 5, "/": 5]

    private mutating func swizzle(_ value: Expression, writing: Bool) throws -> Expression {
        guard take(".") else { return value }
        let mask = current
        guard value.width > 1, let first = mask.first, mask.count <= 4 else {
            throw Issue.unsupported("Unsupported vector swizzle.")
        }
        let alphabet = "rgba".contains(first) ? "rgba" : "xyzw"
        let lanes = alphabet.prefix(value.width)
        var components = ""
        for component in mask {
            guard let lane = lanes.firstIndex(of: component), !writing || !components.contains(component) else {
                throw Issue.unsupported("Unsupported vector swizzle.")
            }
            components.append(lanes[lane])
        }
        index += 1
        return Expression("\(value.text).\(components)", components.count)
    }

    private mutating func countOperation() throws {
        guard operations < Self.maxOperations else { throw Issue.unsupported("The SKSL expression is too complex.") }
        operations += 1
    }

    private mutating func expression(_ minimum: Int = 0, depth: Int = 0) throws -> Expression {
        guard depth < 32 else { throw Issue.unsupported("The SKSL expression is too complex.") }
        try countOperation()
        let base = try atom(depth + 1)
        var value = try swizzle(base, writing: false)
        while let precedence = Self.precedence[current], precedence >= minimum {
            let op = current
            index += 1
            let right = try expression(precedence + 1, depth: depth + 1)
            let width: Int
            switch op {
            case "&&", "||":
                guard value.width == Expression.predicate, right.width == Expression.predicate else {
                    throw Issue.unsupported("Logical operators require two booleans.")
                }
                width = Expression.predicate
            case "==", "!=", "<", "<=", ">", ">=":
                guard value.width == 1, right.width == 1 else {
                    throw Issue.unsupported("Comparisons require two float scalars.")
                }
                width = Expression.predicate
            default:
                guard value.width > 0, right.width > 0, value.width == right.width || min(value.width, right.width) == 1 else {
                    throw Issue.unsupported("Incompatible operands in SKSL arithmetic.")
                }
                width = max(value.width, right.width)
            }
            value = Expression("(\(value.text) \(op) \(right.text))", width)
        }
        // A choice binds below logical OR and associates to the right.
        if minimum == 0, take("?") {
            guard value.width == Expression.predicate else { throw Issue.unsupported("Expected a boolean condition.") }
            let yes = try expression(depth: depth + 1)
            try require(":")
            let no = try expression(depth: depth + 1)
            guard yes.width > 0, yes.width == no.width else {
                throw Issue.unsupported("Conditional branches must have matching float or vector types.")
            }
            value = Expression("(\(value.text) ? \(yes.text) : \(no.text))", yes.width)
        }
        return value
    }

    private mutating func atom(_ depth: Int) throws -> Expression {
        if take("(") {
            let value = try expression(depth: depth)
            try require(")")
            return value
        }
        if take("!") {
            let value = try expression(Int.max, depth: depth)
            guard value.width == Expression.predicate else { throw Issue.unsupported("Logical NOT requires a boolean.") }
            return Expression("(!\(value.text))", Expression.predicate)
        }
        if take("-") {
            let value = try expression(Int.max, depth: depth)
            guard value.width != Expression.predicate else { throw Issue.unsupported("Cannot negate a boolean with minus.") }
            return Expression("(-\(value.text))", value.width)
        }
        let word = current
        guard !word.isEmpty else { throw Issue.unsupported("Incomplete SKSL expression.") }
        index += 1
        if word == "true" || word == "false" { return Expression(word, Expression.predicate) }
        if let value = variables[word] { return value }
        if word.first?.isNumber == true || word.first == "." {
            let number = word.hasSuffix("h") || word.hasSuffix("f") ? String(word.dropLast()) : word
            if let f = Float(number), f.isFinite { return Expression("\(f)f", 1) }
        }
        if word == "iImage1" { try require("."); try require("eval") }
        try require("(")
        var args: [Expression] = []
        let helper = helpers[word]
        if helper == nil || current != ")" {
            repeat {
                guard args.count < 4 else { throw Issue.unsupported("Too many arguments.") }
                args.append(try expression(depth: depth))
            } while take(",")
        }
        try require(")")
        let widths = args.map(\.width)
        if let helper {
            guard widths == helper.parameters else { throw Issue.unsupported("SKSL helper arguments do not match.") }
            // Emit one call, never substitute expressions. Charge the transitive body
            // at every call as well as its definition to bound even Metal's inlining.
            statements += helper.statements
            operations += helper.operations
            guard statements <= Self.maxStatements, operations <= Self.maxOperations else {
                throw Issue.unsupported("Too much SKSL helper work.")
            }
            var call = "\(helper.symbol)(frame, in"
            for arg in args { call += ", \(arg.text)" }
            return Expression(call + ")", helper.result)
        }
        guard !widths.contains(Expression.predicate) else { throw Issue.unsupported("Expected numeric arguments.") }
        if word == "iImage1", widths == [2], defining == nil {
            samplesChildren = true
            return Expression("childPixel(frame, \(args[0].text))", 4)
        }
        if let width = Self.widths[word], widths == [1] || widths == [0] || (!widths.contains(0) && widths.reduce(0, +) == width) {
            return Expression("\(Self.type(width))(\(args.map(\.text).joined(separator: ", ")))", width)
        }
        guard !widths.contains(0) else { throw Issue.unsupported("Convert Index inputs with float() before using them in math.") }
        let width = widths.max() ?? 1
        var result = width
        var function = word
        guard let builtin = Builtin(rawValue: word) else { throw Issue.unsupported("Unsupported SKSL function or constructor.") }
        switch builtin {
        case .abs, .acos, .asin, .ceil, .cos, .exp, .exp2, .floor, .fract, .log, .log2, .sign, .sin, .sqrt, .tan,
             .inversesqrt, .radians, .degrees:
            guard args.count == 1 else { throw Issue.unsupported("Expected one argument.") }
            if word == "inversesqrt" { function = "rsqrt" }
            if word == "radians" || word == "degrees" {
                let factor = word == "radians" ? Double.pi / 180 : 180 / Double.pi
                return Expression("(\(args[0].text) * \(Float(factor))f)", width)
            }
        case .atan:
            guard args.count == 1 || widths == [width, width] else {
                throw Issue.unsupported("Expected one argument or two matching arguments for atan.")
            }
            if args.count == 2 { function = "atan2" }
        case .mod:
            guard widths == [width, width] || widths == [width, 1] else {
                throw Issue.unsupported("Expected matching arguments or a scalar divisor for mod.")
            }
            usesMod = true
            function = "skslMod"
        case .length, .normalize:
            guard args.count == 1 else { throw Issue.unsupported("Expected one argument.") }
            if width == 1 { function = builtin == .length ? "abs" : "sign" }
            if builtin == .length { result = 1 }
        case .dot, .distance:
            guard widths == [width, width] else { throw Issue.unsupported("Expected two matching arguments.") }
            if width == 1 {
                let x = args[0].text, y = args[1].text
                return Expression(builtin == .dot ? "(\(x) * \(y))" : "abs(\(x) - \(y))", 1)
            }
            result = 1
        case .cross:
            guard widths == [3, 3] else { throw Issue.unsupported("Expected two three-component vectors.") }
        case .reflect, .refract, .faceforward:
            var expected = [width, width]
            if builtin == .refract { expected.append(1) }
            if builtin == .faceforward { expected.append(width) }
            guard widths == expected else { throw Issue.unsupported("Incompatible SKSL lighting arguments.") }
            if width == 1 {
                // SkSL includes scalars, Metal starts at float2. A zero second lane
                // preserves each dot product and evaluates each operand just once.
                let operands = args.prefix(builtin == .faceforward ? 3 : 2).map { "float2(\($0.text), 0.0f)" }
                let eta = builtin == .refract ? ", \(args[2].text)" : ""
                return Expression("\(function)(\(operands.joined(separator: ", "))\(eta)).x", 1)
            }
        case .min, .max, .pow, .step, .mix, .smoothstep, .clamp:
            let count = ["min", "max", "pow", "step"].contains(word) ? 2 : 3
            guard args.count == count, widths.allSatisfy({ $0 == 1 || $0 == width }) else {
                throw Issue.unsupported("Incompatible SKSL math arguments.")
            }
            for i in args.indices where args[i].width != width {
                args[i] = Expression("\(Self.type(width))(\(args[i].text))", width)
            }
        }
        return Expression("\(function)(\(args.map(\.text).joined(separator: ", ")))", result)
    }

    private enum Builtin: String {
        case abs, acos, asin, ceil, cos, exp, exp2, floor, fract, log, log2, sign, sin, sqrt, tan
        case inversesqrt, radians, degrees, atan, mod
        case length, normalize, dot, distance, cross, reflect, refract, faceforward
        case min, max, pow, step, mix, smoothstep, clamp
    }
}
