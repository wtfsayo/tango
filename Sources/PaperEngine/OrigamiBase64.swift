import Foundation
import PaperModel

/// Origami's is_base64_encode / is_base64_decode variants. The media types use
/// Tango asset names. Raw Data uses the same lossless text representation as Value.
package enum OrigamiBase64Type: UInt64, CaseIterable, Sendable {
    case image = 7, video = 8, sound = 9, text = 11, json = 13, raw = 28

    package static let byteLimit = 4 * 1024 * 1024
    private static let jsonLimit = 256 * 1024

    package var label: String {
        switch self {
        case .image: "Image"
        case .video: "Video"
        case .sound: "Sound"
        case .text: "Text"
        case .json: "JSON"
        case .raw: "Raw Data"
        }
    }

    package func kind(encode: Bool) -> String {
        let base = encode ? "origamiBase64Encode" : "origamiBase64Decode"
        switch self {
        case .text, .json: return base
        case .raw: return base + "RawData"
        default: return base + label
        }
    }

    /// The raw bytes variant is already represented as Base64 on a Tango cable.
    /// Validate it just like a Decode input and write standard, padded Base64.
    private func decodedBytes(_ text: String) -> Data? {
        let limit = self == .json ? Self.jsonLimit : Self.byteLimit
        let count = text.utf8.count
        guard count > 0, count <= ((limit + 2) / 3) * 4, count.isMultiple(of: 4) else { return nil }
        // Foundation versions differ on padding in the middle of a quartet.
        let padding = text.hasSuffix("==") ? 2 : text.hasSuffix("=") ? 1 : 0
        guard !text.utf8.dropLast(padding).contains(61), let data = Data(base64Encoded: text),
              !data.isEmpty, data.count <= limit else { return nil }
        return data
    }

    /// Bound the expanded tree before asking the pretty printer to sort and indent it.
    /// A short graph can build an exponentially large value by sharing subtrees.
    private static func fits(_ value: Value, depth: Int = 0, remaining: inout Int) -> Bool {
        remaining -= 2 * depth + 4
        guard depth <= 64, remaining >= 0 else { return false }
        switch OrigamiJSON.stored(value) {
        case let .object(fields):
            for (key, item) in fields {
                remaining -= key.utf8.count + 4
                guard fits(item, depth: depth + 1, remaining: &remaining) else { return false }
            }
        case let .array(items):
            for item in items where !fits(item, depth: depth + 1, remaining: &remaining) { return false }
        case let .text(text): remaining -= text.utf8.count
        default: break
        }
        return remaining >= 0
    }

    private func encode(_ value: Value, resources: OrigamiBase64Resources?) -> Value {
        let bytes: Data?
        switch self {
        case .text:
            let text = value.textValue
            guard text.utf8.count <= Self.byteLimit else { return .text("") }
            bytes = Data(text.utf8)
        case .json:
            var budget = Self.jsonLimit
            guard Self.fits(value, remaining: &budget) else { return .text("") }
            let text = OrigamiJSON.pretty(value)
            guard text.utf8.count <= Self.jsonLimit else { return .text("") }
            bytes = Data(text.utf8)
        case .raw: bytes = decodedBytes(value.textValue)
        case .image, .sound, .video: bytes = resources?.bytes(named: value.textValue, as: self)
        }
        return .text(bytes?.base64EncodedString() ?? "")
    }

    private func decode(_ text: String, resources: OrigamiBase64Resources?, lease: inout OrigamiBase64Resources.Lease?) -> Value {
        lease = nil
        guard let data = decodedBytes(text) else { return self == .json ? OrigamiJSON.undefined : .text("") }
        switch self {
        case .text: return .text(String(data: data, encoding: .utf8) ?? "")
        case .json:
            guard let value = Value.parseJSON(data) else { return OrigamiJSON.undefined }
            var budget = Self.jsonLimit
            return Self.fits(value, remaining: &budget) ? value : OrigamiJSON.undefined
        case .raw: return .text(data.base64EncodedString())
        case .image, .sound, .video:
            lease = resources?.keep(data, as: self)
            return .text(lease?.name ?? "")
        }
    }

    private struct State: Sendable {
        var input: Value
        var pending: Bool
        var lease: OrigamiBase64Resources.Lease?
    }

    // One deterministic frame of latency rather than racing the display clock. With
    // one input and at most one completion per row per tick, a single slot suffices.
    private func evaluate(_ ctx: inout EvalContext, encoding: Bool) {
        let previous = ctx.state(as: State.self)
        let input = ctx.inputs[0]
        let changed = previous?.input != input
        var lease = previous?.lease
        if let previous, previous.pending, !changed || ctx.bool(1) {
            ctx.outputs[1] = encoding ? encode(previous.input, resources: ctx.base64Resources)
                : decode(previous.input.textValue, resources: ctx.base64Resources, lease: &lease)
        }
        ctx.outputs[0] = .bool(changed)
        ctx.wantsNextFrame = changed
        ctx.state = State(input: input, pending: changed, lease: lease)
    }

    fileprivate func definition(encoding: Bool) -> PatchDefinition {
        let generic = self == .text
        let verb = encoding ? "Encode" : "Decode"
        let name = "Base64 " + verb + (generic ? "" : " " + label)
        let data: PortSpec = generic ? .generic("data", "Data", OrigamiJSON.undefined) : PortSpec("data", label, .text)
        let text = PortSpec("text", "Text", .text)
        let payload = generic ? "text or JSON" : label.lowercased()
        return PatchDefinition(kind: kind(encode: encoding), name: name, category: .data,
            summary: encoding ? "Turns \(payload) into Base64 text." : "Reads \(payload) from Base64 text.",
            inputs: [encoding ? data : text, PortSpec("queue", "Queue", .bool)],
            outputs: [PortSpec("loading", "Loading", .bool), encoding ? text : data],
            genericTypes: generic ? [.text, .json] : []
        ) { ctx in
            let variant: Self = generic && ctx.valueType == .json ? .json : self
            variant.evaluate(&ctx, encoding: encoding)
        }
    }
}

extension StandardPatches {
    static let origamiBase64: [PatchDefinition] = OrigamiBase64Type.allCases.flatMap { type -> [PatchDefinition] in
        switch type {
        case .json: [] // Shares the generic patch with Text.
        case .video: [type.definition(encoding: false)]
        default: [type.definition(encoding: true), type.definition(encoding: false)]
        }
    }
}
