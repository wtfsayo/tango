import Foundation
import PaperModel
import PaperEngine

// Origami's Network Request (builtin 11000, `builtin.network.request`) becomes the editable
// `origamiNetworkRequest` (spec 7.6). Ports are matched by the tags in NetworkRequestPatch.h,
// then by their names, then by their order in its prototype for a document without either.
// Allow Requests is not an Origami port: it is always written off, so opening an imported
// document never sends anything until the person turns it on.
nonisolated extension OrigamiGraph {
    /// Input tags, in the prototype's order. Expect GraphQL Stream (1009) has no Tango port.
    private static let networkRequestInputs: [(tag: UInt64, name: String, port: String?)] = [
        (1001, "URL", "url"), (1003, "URL Parameters", "parameters"), (1004, "Body", "body"),
        (1006, "Headers", "headers"), (1005, "Method", "method"), (1008, "Content Type", "contentType"),
        (1007, "Disable Timeout", "disableTimeout"), (1009, "Expect GraphQL Stream", nil), (1002, "Request", "request"),
    ]
    /// Output tags, in the prototype's order (its two outputs named Error are told apart by
    /// tag or order only).
    private static let networkRequestOutputs: [(tag: UInt64, port: String)] = [
        (1011, "loading"), (1012, "result"), (1013, "hasError"), (1014, "error"), (1015, "headers"),
    ]
    /// `NetworkRequestPatch::Ports` has no tag for the hidden variant input.
    private static let variantTag = UInt64.max

    func handlesNetworkRequest(_ source: SourcePatch) -> Bool {
        source.builtin == 11000 || (source.builtin == 0 && source.prototype == "builtin.network.request")
    }

    /// The Result Type and Tango value type for the patch's type (`types.fbs`), and the name
    /// of a type Tango reads as text instead.
    static func networkRequestType(_ type: UInt64?) -> (resultType: String, valueType: PortType, unsupported: String?) {
        switch type {
        case nil, 13?: ("JSON", .json, nil)
        case 11?: ("Text", .text, nil)
        case 7?: ("Image", .text, nil)
        case 28?: ("Raw Data", .text, nil)
        case 9?: ("Sound", .text, nil)
        case 8?: ("Video", .text, nil)
        case 29?: ("Text", .text, "3D Model")
        default: ("JSON", .json, "an unsupported type")
        }
    }

    /// An HTTPRequestMethod or HTTPRequestContentType stored as its enum value (or, in an
    /// edited file, its name).
    private static func option(_ value: Value?, in options: [String]) -> String? {
        switch value {
        case let .number(index)?:
            let whole = OrigamiAnimation.integer(index)
            return options.indices.contains(whole) ? options[whole] : nil
        case let .text(name)?:
            return options.first { $0.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespaces)) == .orderedSame }
        default:
            return nil
        }
    }

    mutating func prepareNetworkRequest() throws {
        let registry = PatchRegistry.standard
        for id in patchOrder {
            guard let source = patches[id], handlesNetworkRequest(source) else { continue }
            let title = source.name.isEmpty ? "Network Request" : source.name
            var node = PatchNode(kind: OrigamiNetworkRequest.kind, position: source.position ?? .zero,
                                 name: source.name.isEmpty ? nil : source.name)
            // The patch's type: Result's, or the hidden variant input's.
            let outputIndex = source.outputs.firstIndex { $0.tag == 1012 }
                ?? (source.outputs.allSatisfy { $0.tag == 0 } && source.outputs.count > 1 ? 1 : nil)
            let variant = source.inputs.first { $0.isVariant || $0.tag == Self.variantTag }
            let kind = Self.networkRequestType(outputIndex.flatMap { source.outputs[$0].type } ?? variant?.type)
            node.valueType = kind.valueType
            if let unsupported = kind.unsupported {
                warnings.append("“\(title)” returns \(unsupported), which Tango’s Network Request can’t hold. Its Result reads the response as \(kind.resultType) instead.")
            }
            let native = registry.ports(for: node)

            var mapped: [UInt64: String] = [:]
            for (index, port) in source.inputs.enumerated() where !(port.isVariant || port.tag == Self.variantTag) {
                let entry = port.tag != 0
                    ? Self.networkRequestInputs.first { $0.tag == port.tag }
                    : Self.networkRequestInputs.first { !port.name.isEmpty && $0.name == port.name }
                        ?? (port.name.isEmpty && index < Self.networkRequestInputs.count ? Self.networkRequestInputs[index] : nil)
                guard let entry else { continue }
                guard let key = entry.port else {
                    // Tango delivers a response when it is whole.
                    if (values[port.id] ?? port.defaultValue)?.boolValue == true {
                        warnings.append("“\(title)” expects a streamed GraphQL response. Tango delivers the response once it has all arrived.")
                    }
                    continue
                }
                guard let type = native.input(key)?.type else { continue }
                mapped[port.id] = key
                let literal: Value?
                switch key {
                case "parameters", "body", "headers":
                    literal = try jsonLiteral(port)
                case "method":
                    literal = Self.option(values[port.id] ?? port.defaultValue, in: OrigamiNetworkRequest.methods).map(Value.text)
                case "contentType":
                    literal = Self.option(values[port.id] ?? port.defaultValue, in: OrigamiNetworkRequest.contentTypes).map(Value.text)
                case "request":
                    // A pulse is never stored: the Request pulses only when something fires it.
                    literal = nil
                default:
                    literal = (values[port.id] ?? port.defaultValue)?.coerced(to: type)
                }
                if let literal {
                    node.inputs[key] = literal
                } else if key != "request", values[port.id] != nil || valueTables[port.id] != nil {
                    warnings.append("“\(title)” has an unsupported \(port.name.isEmpty ? key : port.name) value. Tango’s default was used.")
                }
            }
            for (index, port) in source.outputs.enumerated() {
                if let key = Self.networkRequestOutputs.first(where: { $0.tag == port.tag })?.port
                    ?? (port.tag == 0 && index < Self.networkRequestOutputs.count ? Self.networkRequestOutputs[index].port : nil) {
                    mapped[port.id] = key
                }
            }
            node.inputs["resultType"] = .text(kind.resultType)
            // Consent stays with the person: nothing imported switches it on.
            node.inputs[OrigamiNetworkRequest.consentPort] = .bool(false)
            nodes[id] = node
            ports[id] = mapped
        }
    }
}
