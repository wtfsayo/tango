import Foundation
import PaperModel

// Origami's Network Request (builtin 11000, `builtin.network.request`), adapted from Meta
// Platforms’ NetworkRequestPatch, NetworkRequestSharedAsyncPromise, NetworkRequestManager
// and NetworkUtils (Apache 2.0, see LICENSE-Origami). The runtime does no networking: each
// loop index hands its request to the host as the patch's own `EvalContext.requests`, so
// the host's rules (requests off, restricted sharing, refused addresses) apply unchanged.
extension StandardPatches {
    static let origamiNetworkRequest = PatchDefinition(
        kind: OrigamiNetworkRequest.kind,
        name: "Origami Network Request",
        category: .data,
        summary: "Sends an HTTP request when Request pulses and Allow Requests is on. Returns the response, headers and any error.",
        inputs: [
            PortSpec("url", "URL", .text, .text("")),
            PortSpec("parameters", "URL Parameters", .json, .object([:])),
            PortSpec("body", "Body", .json, .object([:])),
            PortSpec("headers", "Headers", .json, .object([:])),
            PortSpec("method", "Method", .text, .text("GET"), options: OrigamiNetworkRequest.methods),
            PortSpec("contentType", "Content Type", .text, .text("Auto"), options: OrigamiNetworkRequest.contentTypes),
            PortSpec("disableTimeout", "Disable Timeout", .bool, .bool(false)),
            PortSpec("request", "Request", .pulse),
            PortSpec("resultType", "Result Type", .text, .text("JSON"), options: OrigamiNetworkRequest.resultTypes),
            PortSpec(OrigamiNetworkRequest.consentPort, "Allow Requests", .bool, .bool(false)),
        ],
        outputs: [
            PortSpec("loading", "Loading", .bool),
            .generic("result", "Result", OrigamiJSON.undefined),
            PortSpec("hasError", "Error", .bool),
            PortSpec("error", "Error Message", .json, OrigamiJSON.undefined),
            PortSpec("headers", "Headers", .json, .object([:])),
        ],
        genericTypes: [.json, .text]
    ) { ctx in OrigamiNetworkRequest.evaluate(&ctx) }
}

public enum OrigamiNetworkRequest {
    public static let kind = "origamiNetworkRequest"
    /// The input that stands for the person's consent. Off, a Request pulse sends nothing.
    /// An imported patch always starts with it off, and no Origami port or cable reaches it.
    public static let consentPort = "allowRequests"
    /// What a Request pulse reports while Allow Requests is off.
    public static let consentRefusal = "Requests are off. Turn on Allow Requests to send it."

    /// `HTTPRequestMethod`, in its enum order (schemas/network.fbs).
    public static let methods = ["GET", "POST", "PUT", "HEAD", "DELETE", "PATCH", "OPTIONS"]
    /// `HTTPRequestContentTypeNames()`, in `HTTPRequestContentType` order.
    public static let contentTypes = ["Auto", "application/json", "multipart/form-data"]
    /// How Result is read from the response: the patch's type in Origami.
    public static let resultTypes = ["JSON", "Text", "Image", "Sound", "Video", "Raw Data", "3D Model"]

    /// `kMultiTypeFormDataBoundary`.
    static let boundary = "tueinrvdujbirienegrlcirunudivekbfclnrtkgvigldgl"
    /// Disable Timeout's wait: NetworkRequestManager sets every timeout to 10 minutes.
    static let longTimeout = 600.0

    enum Media { case base64(OrigamiBase64Type), model }
    private enum Input {
        static let url = 0, parameters = 1, body = 2, headers = 3, method = 4, contentType = 5
        static let disableTimeout = 6, request = 7, resultType = 8, allow = 9
    }

    private enum Output {
        static let loading = 0, result = 1, hasError = 2, error = 3, headers = 4
    }

    /// One loop index's request: the token of the one still waited for. A new pulse
    /// replaces it, and a late answer to the one replaced is ignored, as Origami cancels it.
    struct State: Sendable {
        var media: OrigamiBase64Resources.Lease?
        var token = 0
        var pending: Int?
        /// The method and result type the pending request was sent with.
        var method = "GET"
        var resultType = "JSON"
    }

    static func evaluate(_ ctx: inout EvalContext) {
        var state = ctx.state(as: State.self) ?? State()
        let type = ctx.valueType

        if ctx.pulse(Input.request) {
            // A new pulse cancels the request in flight and starts from empty outputs.
            state.pending = nil
            state.media = nil
            ctx.outputs[Output.result] = result(OrigamiJSON.undefined, as: type)
            ctx.outputs[Output.loading] = .bool(true)
            ctx.outputs[Output.error] = OrigamiJSON.undefined
            ctx.outputs[Output.hasError] = .bool(false)
            ctx.outputs[Output.headers] = OrigamiJSON.undefined
            if !ctx.bool(Input.allow) {
                fail(&ctx, consentRefusal)
            } else {
                switch prepare(ctx.inputs) {
                case let .failure(refusal):
                    fail(&ctx, refusal.message)
                case let .success(asked):
                    state.token += 1
                    state.pending = state.token
                    state.method = asked.method
                    state.resultType = resultType(ctx.text(Input.resultType))
                    ctx.requests.append(ScriptRequest(
                        token: state.token, url: asked.url, method: asked.method, headers: asked.headers,
                        body: asked.body, timeout: ctx.bool(Input.disableTimeout) ? longTimeout : 0
                    ))
                }
            }
        }

        for reply in ctx.replies where reply.token == state.pending {
            state.pending = nil
            let answer = read(reply, method: state.method, resultType: state.resultType) { bytes, type in
                switch type {
                case let .base64(media): state.media = ctx.base64Resources?.keep(bytes, as: media)
                case .model: state.media = ctx.base64Resources?.keepModel(bytes)
                }
                return state.media?.name
            }
            ctx.outputs[Output.loading] = .bool(false)
            ctx.outputs[Output.result] = result(answer.result ?? OrigamiJSON.undefined, as: type)
            ctx.outputs[Output.hasError] = .bool(answer.error != nil)
            ctx.outputs[Output.error] = answer.error.map(Value.text) ?? OrigamiJSON.undefined
            ctx.outputs[Output.headers] = answer.headers
        }
        ctx.state = state
    }

    /// An answer that came before anything was sent: `makeRequest` calls back at once.
    private static func fail(_ ctx: inout EvalContext, _ message: String) {
        ctx.outputs[Output.loading] = .bool(false)
        ctx.outputs[Output.hasError] = .bool(true)
        ctx.outputs[Output.error] = .text(message)
        ctx.outputs[Output.headers] = OrigamiJSON.undefined
    }

    /// Result as the patch's chosen type holds it: JSON holds anything; text holds the
    /// value's `Unstructured::asString`.
    static func result(_ value: Value, as type: PortType) -> Value {
        guard type == .text else { return value }
        if case .text = value { return value }
        return .text(OrigamiJSON.text(value))
    }

    static func resultType(_ text: String) -> String {
        resultTypes.first { $0.caseInsensitiveCompare(text.trimmingCharacters(in: .whitespaces)) == .orderedSame } ?? "JSON"
    }

    // MARK: Request

    struct Prepared: Equatable {
        var url: String
        var method: String
        var headers: [String: String]
        var body: String
    }

    struct Refusal: Error, Equatable {
        var message: String
    }

    /// What `NetworkRequestManager::makeRequest` would send for these inputs, or the error it
    /// calls back with before sending anything.
    static func prepare(_ inputs: [Value]) -> Result<Prepared, Refusal> {
        let asked = inputs[Input.method].textValue.trimmingCharacters(in: .whitespaces).uppercased()
        let method = methods.contains(asked) ? asked : "GET"
        var address = trim(inputs[Input.url].textValue)
        guard !address.isEmpty else { return .failure(Refusal(message: "Must provide URL for request.")) }
        let query = queryString(inputs[Input.parameters])
        if !query.isEmpty { address += (address.contains("?") ? "&" : "?") + query }
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased() else {
            return .failure(Refusal(message: "Must provide URL for request."))
        }
        guard scheme == "http" || scheme == "https" else {
            return .failure(Refusal(message: "Unsupported scheme for URL: " + url.absoluteString))
        }

        var headers: [String: String] = [:]
        var body = ""
        // Only POST, PUT and PATCH carry a body.
        if ["POST", "PUT", "PATCH"].contains(method) {
            let contentType = contentTypes.firstIndex {
                $0.caseInsensitiveCompare(inputs[Input.contentType].textValue.trimmingCharacters(in: .whitespaces)) == .orderedSame
            } ?? 0
            if contentType == 2 {
                guard case .object = OrigamiJSON.stored(inputs[Input.body]) else {
                    return .failure(Refusal(message: "Body must be be provided a key/value map for multipart/form-data."))
                }
                let fields = flattened(inputs[Input.body], recursiveMaps: true)
                // No field, no body: the manager calls back with an empty error.
                guard !fields.isEmpty else { return .failure(Refusal(message: "")) }
                body = fields.map {
                    "--" + boundary + "\r\n" + "Content-Disposition: form-data; name=\"" + $0.key + "\"\r\n" + "\r\n" + $0.value + "\r\n"
                }.joined() + "--" + boundary + "--"
                headers["Content-Type"] = "multipart/form-data; boundary=" + boundary
            } else {
                body = doubleEscaped(inputs[Input.body], nested: false)
                headers["Content-Type"] = "application/json"
            }
        }
        // Headers are set after the content type, so one named here replaces it.
        if case let .object(fields) = OrigamiJSON.stored(inputs[Input.headers]) {
            for key in OrigamiJSON.sortedKeys(fields) {
                for existing in headers.keys where existing.caseInsensitiveCompare(key) == .orderedSame { headers[existing] = nil }
                headers[key] = OrigamiJSON.text(fields[key]!)
            }
        }
        return .success(Prepared(url: url.absoluteString, method: method, headers: headers, body: body))
    }

    /// `diamond::string::trim`.
    static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// `asQueryString`: the parameters flattened without nesting maps, in key order,
    /// each side escaped with `folly::UriEscapeMode::ALL`.
    static func queryString(_ parameters: Value) -> String {
        flattened(parameters, recursiveMaps: false).map { escape($0.key) + "=" + escape($0.value) }.joined(separator: "&")
    }

    /// NetworkUtils' `process`: a root map's keys as they are, nested maps as `key[inner]`
    /// when `recursiveMaps` (multipart) and as their JSON text otherwise, arrays as
    /// `key[index]` (a root array's items each as a root), empty values left out. In
    /// `std::map` order: by the keys' bytes.
    static func flattened(_ value: Value, recursiveMaps: Bool) -> [(key: String, value: String)] {
        var result: [String: String] = [:]
        func process(_ value: Value, _ key: String, root: Bool) {
            let value = OrigamiJSON.stored(value)
            if case let .object(fields) = value, recursiveMaps || root {
                for item in OrigamiJSON.sortedKeys(fields) {
                    process(fields[item]!, key + (root ? "" : "[") + trim(item) + (root ? "" : "]"), root: false)
                }
            } else if case let .array(items) = value {
                for (index, item) in items.enumerated() {
                    if root { process(item, "", root: true) } else { process(item, key + "[\(index)]", root: false) }
                }
            } else if !key.isEmpty {
                let text = trim(OrigamiJSON.text(value))
                if !text.isEmpty { result[key] = text }
            }
        }
        process(value, "", root: true)
        return result.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.map { ($0, result[$0]!) }
    }

    /// `folly::uriEscape` in `ALL` mode: everything but letters, digits and `-_.~` as `%XX`.
    static func escape(_ text: String) -> String {
        var escaped = ""
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "."), UInt8(ascii: "~"):
                escaped.append(Character(UnicodeScalar(byte)))
            default:
                escaped += String(format: "%%%02X", byte)
            }
        }
        return escaped
    }

    /// `Unstructured::asStringWithDoubleEscape`: a JSON body as Origami writes it. Control
    /// characters in text become their escapes, a nested string escapes only its double
    /// quotes besides, and keys are written as they are, in byte order.
    static func doubleEscaped(_ value: Value, nested: Bool) -> String {
        switch OrigamiJSON.stored(value) {
        case let .text(text):
            let escaped = doubleEscape(text)
            return nested ? "\"" + escaped.replacingOccurrences(of: "\"", with: "\\\"") + "\"" : escaped
        case let .number(number): return OrigamiJSON.format(number)
        case let .bool(on): return on ? "true" : "false"
        case let .array(items): return "[" + items.map { doubleEscaped($0, nested: true) }.joined(separator: ",") + "]"
        case let .object(fields):
            return "{" + OrigamiJSON.sortedKeys(fields).map { "\"\($0)\":" + doubleEscaped(fields[$0]!, nested: true) }.joined(separator: ",") + "}"
        default: return nested ? "\"\"" : ""
        }
    }

    /// `diamond::string::double_escape`.
    static func doubleEscape(_ text: String) -> String {
        var escaped = ""
        for character in text.unicodeScalars {
            switch character {
            case "\u{07}": escaped += "\\a"
            case "\u{08}": escaped += "\\b"
            case "\u{0C}": escaped += "\\f"
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            case "\u{0B}": escaped += "\\v"
            default: escaped.unicodeScalars.append(character)
            }
        }
        return escaped
    }

    // MARK: Response

    struct Answer: Equatable {
        var result: Value?
        var error: String?
        var headers: Value
    }

    /// `NetworkRequestSharedAsyncPromise::handleResponse` for a whole answer. A status
    /// outside 200–299 is an error, but the body is still read. HEAD and OPTIONS with an
    /// empty body have no Result. An answer that never came has the host's reason.
    static func read(_ reply: ScriptReply, method: String, resultType: String,
                     keep: (Data, Media) -> String? = { _, _ in nil }) -> Answer {
        let response = reply.response
        var error = response.error
        if error == nil, !(200..<300).contains(response.status) { error = "HTTP status code \(response.status)" }
        var headers = OrigamiJSON.undefined
        if response.error == nil, !response.headers.isEmpty {
            headers = .object(response.headers.mapValues(Value.text))
        }
        if response.error != nil || (response.body.isEmpty && (method == "HEAD" || method == "OPTIONS")) {
            return Answer(result: nil, error: error, headers: headers)
        }
        var result: Value?
        switch resultType {
        case "Text":
            if let text = String(data: response.body, encoding: .utf8) {
                result = .text(text)
            } else if error == nil {
                error = "Data does not represent valid UTF8 encoding."
            }
        case "Raw Data":
            result = .text(response.body.base64EncodedString())
        case "Sound", "Video":
            if let name = keep(response.body, .base64(resultType == "Sound" ? .sound : .video)) {
                result = .text(name)
            } else if error == nil {
                error = "Unsupported \(resultType.lowercased()) format."
            }
        case "3D Model":
            if let name = keep(response.body, .model) {
                result = .text(name)
            } else if error == nil {
                error = "Tango couldn’t load the 3D model. Use an ASCII OBJ up to 4 MiB with only vertices and triangular faces."
            }
        case "Image":
            // The host keeps a picture under the request's name, and labels an answer that
            // is not one otherwise (`PictureStore.settle`).
            if response.headers["content-type"]?.lowercased().hasPrefix("image/") == true {
                result = .text(NetworkRequest.pictureName(for: reply.id))
            } else if error == nil {
                error = "Unsupported image format."
            }
        default:
            if String(data: response.body, encoding: .utf8) != nil, let parsed = Value.parseJSON(response.body) {
                result = parsed
            } else if error == nil {
                error = "Unknown error decoding JSON response."
            }
        }
        return Answer(result: result, error: error, headers: headers)
    }
}
