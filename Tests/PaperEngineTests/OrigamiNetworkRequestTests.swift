import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Origami's Network Request as `origamiNetworkRequest`: what a Request pulse asks the host
/// for (NetworkRequestManager::makeRequest), how the answer reaches Result, Error and
/// Headers (NetworkRequestSharedAsyncPromise::handleResponse), and that nothing is sent
/// until Allow Requests is on.
@Suite struct OrigamiNetworkRequestTests {
    private static func inputs(_ values: [String: Value]) -> [Value] {
        PatchRegistry.standard.ports(for: PatchNode(kind: OrigamiNetworkRequest.kind)).inputs.map { values[$0.id] ?? $0.defaultValue }
    }

    private static func prepared(_ values: [String: Value]) -> Result<OrigamiNetworkRequest.Prepared, OrigamiNetworkRequest.Refusal> {
        OrigamiNetworkRequest.prepare(inputs(values))
    }

    @Test func requestCarriesQueryJSONBodyAndHeadersAsOrigamiWritesThem() throws {
        let asked = try Self.prepared([
            "url": .text("  https://api.example.com/search?lang=en \n"),
            "parameters": .object([
                "q": .text("tango dance"), "page": .number(2), "empty": .text(" "),
                "filter": .object(["a": .number(1)]), "tags": .array([.text("x"), .text("y")]),
            ]),
            "method": .text("post"),
            "body": .object([
                "name": .text("Ada \"A\"\nLovelace"), "n": .number(1.5), "ok": .bool(true),
                "list": .array([.number(1), .text("two")]),
            ]),
            "headers": .object(["X-Key": .text("k"), "content-type": .text("text/plain"), "N": .number(3)]),
        ]).get()
        // Keys in byte order, empty values dropped, a nested map as its JSON text, arrays as key[index].
        #expect(asked.url == "https://api.example.com/search?lang=en&filter=%7B%22a%22%3A1%7D&page=2&q=tango%20dance&tags%5B0%5D=x&tags%5B1%5D=y")
        #expect(asked.method == "POST")
        #expect(asked.body == #"{"list":[1,"two"],"n":1.5,"name":"Ada \"A\"\nLovelace","ok":true}"#)
        // A header named here replaces the content type, whatever its case.
        #expect(asked.headers == ["content-type": "text/plain", "X-Key": "k", "N": "3"])
    }

    @Test func onlyPostPutAndPatchSendABody() throws {
        for method in ["GET", "HEAD", "DELETE", "OPTIONS"] {
            let asked = try Self.prepared(["url": .text("https://example.com/a"), "method": .text(method),
                                           "body": .object(["a": .number(1)])]).get()
            #expect(asked.body.isEmpty && asked.headers.isEmpty && asked.method == method)
        }
        // A method Origami doesn't have is sent as GET.
        #expect(try Self.prepared(["url": .text("https://example.com/a"), "method": .text("TRACE")]).get().method == "GET")
        let patch = try Self.prepared(["url": .text("https://example.com/a"), "method": .text("PATCH")]).get()
        #expect(patch.body == "{}")
        #expect(patch.headers == ["Content-Type": "application/json"])
    }

    @Test func multipartBodySendsEachFieldAndRefusesWhatIsNotAMap() throws {
        let boundary = OrigamiNetworkRequest.boundary
        let asked = try Self.prepared([
            "url": .text("https://example.com/upload"), "method": .text("PUT"),
            "contentType": .text("multipart/form-data"),
            "body": .object(["b": .text(" two "), "a": .object(["x": .number(1)]), "c": .text("")]),
        ]).get()
        #expect(asked.headers == ["Content-Type": "multipart/form-data; boundary=" + boundary])
        #expect(asked.body == "--\(boundary)\r\nContent-Disposition: form-data; name=\"a[x]\"\r\n\r\n1\r\n"
            + "--\(boundary)\r\nContent-Disposition: form-data; name=\"b\"\r\n\r\ntwo\r\n--\(boundary)--")
        let text = Self.prepared(["url": .text("https://example.com/upload"), "method": .text("POST"),
                                  "contentType": .text("multipart/form-data"), "body": .text("plain")])
        #expect(text == .failure(.init(message: "Body must be be provided a key/value map for multipart/form-data.")))
        let empty = Self.prepared(["url": .text("https://example.com/upload"), "method": .text("POST"),
                                   "contentType": .text("multipart/form-data"), "body": .object([:])])
        #expect(empty == .failure(.init(message: "")))
    }

    @Test func addressesThatCannotBeSentFailBeforeAnythingGoesOut() {
        #expect(Self.prepared(["url": .text("  ")]) == .failure(.init(message: "Must provide URL for request.")))
        #expect(Self.prepared(["url": .text("ftp://example.com/file")]) == .failure(.init(message: "Unsupported scheme for URL: ftp://example.com/file")))
    }

    @Test func answersAreReadAsTheResultTypeAndErrorsKeepTheBody() {
        let id = UUID()
        func read(_ response: NetworkResponse, method: String = "GET", as type: String) -> OrigamiNetworkRequest.Answer {
            OrigamiNetworkRequest.read(ScriptReply(token: 1, response: response, id: id), method: method, resultType: type)
        }
        // A 404 is an error, but its JSON body is still the Result.
        let missing = read(NetworkResponse(status: 404, body: Data(#"{"e":1}"#.utf8), headers: ["content-type": "application/json"]), as: "JSON")
        #expect(missing == .init(result: .object(["e": .number(1)]), error: "HTTP status code 404",
                                 headers: .object(["content-type": .text("application/json")])))
        // No answer at all: the host's reason, no Result and no headers.
        #expect(read(NetworkResponse(status: 0, error: "The Internet connection appears to be offline."), as: "JSON")
            == .init(result: nil, error: "The Internet connection appears to be offline.", headers: OrigamiJSON.undefined))
        #expect(read(NetworkResponse(status: 200, body: Data("plain".utf8)), as: "JSON").error == "Unknown error decoding JSON response.")
        #expect(read(NetworkResponse(status: 200, body: Data()), as: "JSON").error == "Unknown error decoding JSON response.")
        #expect(read(NetworkResponse(status: 200, body: Data("héllo".utf8)), as: "Text").result == .text("héllo"))
        #expect(read(NetworkResponse(status: 200, body: Data([0x4F, 0xFF])), as: "Text").error == "Data does not represent valid UTF8 encoding.")
        #expect(read(NetworkResponse(status: 200, body: Data([1]), headers: ["content-type": "image/png"]), as: "Image").result
            == .text(NetworkRequest.pictureName(for: id)))
        #expect(read(NetworkResponse(status: 200, body: Data([1]), headers: ["content-type": "application/octet-stream"]), as: "Image").error
            == "Unsupported image format.")
        // HEAD and OPTIONS expect no body.
        #expect(read(NetworkResponse(status: 200, body: Data()), method: "HEAD", as: "JSON") == .init(result: nil, error: nil, headers: OrigamiJSON.undefined))
    }

    @Test func aNewPulseReplacesTheRequestInFlightAndItsLateAnswerIsIgnored() throws {
        let definition = StandardPatches.origamiNetworkRequest
        let defaults = PatchRegistry.standard.ports(for: PatchNode(kind: OrigamiNetworkRequest.kind)).outputs.map(\.defaultValue)
        func run(_ pulse: Bool, state: (any Sendable)?, outputs: [Value], replies: [ScriptReply] = [], allow: Bool = true) -> EvalContext {
            var ctx = EvalContext(
                inputs: Self.inputs(["url": .text("https://example.com/a"), "request": .pulse(pulse), "allowRequests": .bool(allow)]),
                outputs: outputs, state: state, dt: 1 / 60, time: 0, valueType: .json
            )
            ctx.replies = replies
            definition.evaluate(&ctx)
            return ctx
        }
        let first = run(true, state: nil, outputs: defaults)
        #expect(first.requests.map(\.token) == [1])
        #expect(first.outputs[0] == .bool(true))
        let second = run(true, state: first.state, outputs: first.outputs)
        #expect(second.requests.map(\.token) == [2])
        let late = run(false, state: second.state, outputs: second.outputs,
                       replies: [ScriptReply(token: 1, response: NetworkResponse(status: 200, body: Data("1".utf8)))])
        #expect(late.outputs[0] == .bool(true) && late.outputs[1] == OrigamiJSON.undefined)
        let answered = run(false, state: late.state, outputs: late.outputs,
                           replies: [ScriptReply(token: 2, response: NetworkResponse(status: 200, body: Data(#"[1,2]"#.utf8)))])
        #expect(answered.outputs == [.bool(false), .array([.number(1), .number(2)]), .bool(false), OrigamiJSON.undefined, OrigamiJSON.undefined])

        // Off, a pulse sends nothing and says why.
        let refused = run(true, state: nil, outputs: defaults, allow: false)
        #expect(refused.requests.isEmpty)
        #expect(refused.outputs == [.bool(false), OrigamiJSON.undefined, .bool(true), .text(OrigamiNetworkRequest.consentRefusal), OrigamiJSON.undefined])
    }

    @Test func binaryResponsesReachMediaAndRawDataInputsWithoutOpeningURLs() throws {
        let audio = try #require(Data(base64Encoded: "UklGRiYAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQIAAACAgA=="))
        let start = PatchNode(kind: "startPulse")
        for type in ["Sound", "Video", "Raw Data"] {
            let request = PatchNode(kind: OrigamiNetworkRequest.kind, inputs: [
                "url": .text("https://example.invalid/clip"), "allowRequests": .bool(true), "resultType": .text(type)
            ], valueType: .text)
            var graph = Graph(nodes: [start, request])
            graph.connect(from: .init(node: start.id, port: "pulse"), to: .init(node: request.id, port: "request"))
            let runtime = Runtime(document: .init(graph: graph))
            var sent: NetworkRequest?
            runtime.requestHandler = { sent = $0 }
            runtime.tick(dt: 0)
            let bytes = type == "Video" ? Data("#EXTM3U\nhttps://example.invalid/stream".utf8) : audio
            runtime.complete(try #require(sent).id, with: NetworkResponse(status: 200, body: bytes))
            runtime.tick(dt: 0)
            let result = try #require(runtime.outputValue(.init(node: request.id, port: "result"))?.textValue)
            #expect(runtime.outputValue(.init(node: request.id, port: "hasError")) == .bool(type == "Video"))
            switch type {
            case "Sound": #expect(runtime.base64Resources.decoded[result] == audio)
            case "Video": #expect(result.isEmpty && runtime.base64Resources.decoded.isEmpty)
            default: #expect(Data(base64Encoded: result) == audio)
            }
        }
    }

    @Test func modelAnswersRejectExternalReferencesAndMalformedGeometry() throws {
        let vertices = "v 0 0 0\nv 1 0 0\nv 0 1 0\n"
        let mesh = vertices + "f 1 2 3\n"
        let resources = OrigamiBase64Resources()
        let unsafe = [
            mesh + "mtllib ../../other.mtl", "mtllib https://example.invalid/x\n" + mesh,
            mesh + "call /tmp/other.obj", mesh + "usemtl foo", mesh + "# comment\rmtllib sidecar.mtl",
            mesh + "\0mtllib file.mtl", mesh + "\\\nmtllib other.mtl", "file:///tmp/model.obj",
            "#usda 1.0\n( subLayers = [@external.usd@] )", "PK\u{3}\u{4}" + mesh,
            vertices, vertices + "f 1 2 4", vertices + "f 1 1 2", vertices + "f 0 1 2",
            vertices + "f 1 2 99999999999999999999999", mesh + "v nan 0 0", mesh + "v 1e100 0 0"
        ]
        for text in unsafe {
            let reply = ScriptReply(token: 1, response: NetworkResponse(status: 200, body: Data(text.utf8),
                                                                       headers: ["content-type": "model/obj"]))
            let answer = OrigamiNetworkRequest.read(reply, method: "GET", resultType: "3D Model") { bytes, _ in
                resources.keepModel(bytes)?.name
            }
            #expect(answer.result == nil && answer.error != nil)
        }
        var tooLarge = Data(mesh.utf8)
        tooLarge.append(Data(repeating: 10, count: OrigamiBase64Type.byteLimit))
        #expect(resources.keepModel(tooLarge) == nil)
        #expect(resources.decoded.isEmpty)
    }

    @Test func sharedModelsStayAvailableOnlyWhileLeased() throws {
        let resources = OrigamiBase64Resources()
        let mesh = Data("# triangle\r\nv 0 0 0\r\nv 1 0 0\r\nv 0 1 0\r\nf 1 2 3\r\n".utf8)
        var lease = resources.keepModel(mesh)
        let name = try #require(lease?.name)
        withExtendedLifetime(resources.keepModel(mesh)) { other in
            #expect(other?.name == name)
            lease = nil
            for index in 0..<140 {
                _ = resources.keepModel(Data("# \(index)\n".utf8) + mesh)
            }
            #expect(resources.model(named: name)?.bytes == mesh)
        }
        #expect(resources.model(named: name) == nil)
    }

    @Test func repeatedComponentRequestsDoNotStealEachOthersAnswers() throws {
        let body = UUID()
        var graph = Graph()
        let urls = graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .text("https://example.com/one"), "value1": .text("https://example.com/two")
        ], valueType: .text, inputCount: 2))
        let start = graph.add(PatchNode(kind: "startPulse"))
        let input = graph.add(PatchNode(kind: PatchKind.componentInput,
            inputs: ["loops": .text(PatchKind.repeatComponent)], valueType: .text))
        let request = graph.add(PatchNode(kind: OrigamiNetworkRequest.kind, inputs: [
            "resultType": .text("Text"), "allowRequests": .bool(true)
        ], valueType: .text))
        for id in [input, request] { graph.update(id) { $0.origamiBodies = [body] } }
        graph.connect(from: .init(node: urls, port: "loop"), to: .init(node: input, port: "value"))
        graph.connect(from: .init(node: input, port: "value"), to: .init(node: request, port: "url"))
        graph.connect(from: .init(node: start, port: "pulse"), to: .init(node: request, port: "request"))
        let runtime = Runtime(document: .init(graph: graph))
        var sent: [NetworkRequest] = []
        runtime.requestHandler = { sent.append($0) }
        runtime.tick(dt: 0)
        try #require(sent.map(\.url) == ["https://example.com/one", "https://example.com/two"])
        runtime.tick(dt: 1 / 60)
        runtime.complete(sent[1].id, with: .init(status: 200, body: Data("second".utf8)))
        runtime.tick(dt: 1 / 60)
        let result = PortRef(node: request, port: "result")
        #expect(runtime.outputValues(result) == [.text(""), .text("second")])
        runtime.complete(sent[0].id, with: .init(status: 200, body: Data("first".utf8)))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(result) == [.text("first"), .text("second")])
        #expect(runtime.openRequestCount == 0)
    }

    @Test func eachLoopIndexSendsItsOwnRequestThroughTheRuntimeAndKeepsItsOwnAnswer() throws {
        let urls = PatchNode(kind: "loopBuilder", inputs: ["value0": .text("https://example.com/one"), "value1": .text("https://example.com/two")],
                             valueType: .text, inputCount: 2)
        let start = PatchNode(kind: "startPulse")
        let request = PatchNode(kind: OrigamiNetworkRequest.kind, inputs: ["resultType": .text("Text"), "allowRequests": .bool(true),
                                                                          "disableTimeout": .bool(true)], valueType: .text)
        var document = Document(graph: Graph(nodes: [urls, start, request]))
        document.graph.connect(from: .init(node: urls.id, port: "loop"), to: .init(node: request.id, port: "url"))
        document.graph.connect(from: .init(node: start.id, port: "pulse"), to: .init(node: request.id, port: "request"))
        let runtime = Runtime(document: document)
        var sent: [NetworkRequest] = []
        runtime.requestHandler = { sent.append($0) }
        runtime.tick(dt: 0)
        // A plain request: no extension, no service, so every host rule applies to it.
        #expect(sent.map(\.url) == ["https://example.com/one", "https://example.com/two"])
        #expect(sent.allSatisfy { $0.origin == nil && $0.service == nil && $0.timeout == 600 })
        let loading = PortRef(node: request.id, port: "loading")
        let result = PortRef(node: request.id, port: "result")
        #expect(runtime.outputValues(loading) == [.bool(true), .bool(true)])

        runtime.complete(sent[1].id, with: NetworkResponse(status: 200, body: Data("second".utf8)))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(loading) == [.bool(true), .bool(false)])
        #expect(runtime.outputValues(result) == [.text(""), .text("second")])
        runtime.complete(sent[0].id, with: NetworkResponse(status: 500, body: Data("first".utf8)))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(result) == [.text("first"), .text("second")])
        #expect(runtime.outputValues(PortRef(node: request.id, port: "hasError")) == [.bool(true), .bool(false)])
        #expect(runtime.outputValues(PortRef(node: request.id, port: "error")) == [.text("HTTP status code 500"), OrigamiJSON.undefined])
        #expect(runtime.openRequestCount == 0)
    }
}
