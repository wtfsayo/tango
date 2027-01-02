import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// An imported Origami Image layer's URL (`ImageLayerPatch::evaluate`), run by its Image Info:
/// the view shows Image until the URL's picture arrives, a new URL ignores the answer to the
/// old one, and a failure, an offline host, a refused address or an empty URL shows Image
/// again. Nothing is asked for while Allow Requests is off, and the state comes through
/// saving and reopening.
@Suite struct OrigamiImageURLTests {
    private struct Rig {
        var document: PaperModel.Document
        let info: NodeID
        let view: NodeID
        let layer: LayerID
        var size: PortRef { PortRef(node: info, port: "size") }
        var scale: PortRef { PortRef(node: info, port: "scale") }
        var loading: PortRef { PortRef(node: info, port: "loading") }
        var picture: PortRef { PortRef(node: info, port: OrigamiImageURL.pictureOutput) }

        mutating func set(_ port: String, _ value: Value) {
            _ = document.graph.update(info) { $0.inputs[port] = value }
        }
    }

    /// The still picture Origami stored: 40 × 30 pixels at 2×.
    private static let still = PictureMetadata(size: Size2(width: 40, height: 30), scale: 2)
    /// What the host reports for every picture it fetched.
    private static let fetched = PictureMetadata(size: Size2(width: 64, height: 48), scale: 1)

    private static func rig(url: String, allowed: Bool) throws -> Rig {
        let layer = Layer(name: "Photo", kind: .image)
        let info = PatchNode(kind: "origamiImageInfo", name: "Photo Image Info", inputs: [
            "image": .text("still.png"),
            "pictures": .object(["still.png": .array([.number(40), .number(30), .number(2)])]),
            OrigamiImageURL.urlPort: .text(url), OrigamiImageURL.consentPort: .bool(allowed),
        ], layerID: layer.id)
        var document = PaperModel.Document(screen: Layer(kind: .screen, children: [layer]), graph: Graph(nodes: [info]))
        let view = try #require(document.graph.viewNode(layer: layer.id))
        document.graph.connect(from: PortRef(node: info.id, port: OrigamiImageURL.pictureOutput),
                               to: PortRef(node: view.id, port: LayerProperty.image.rawValue))
        return Rig(document: try reopen(document), info: info.id, view: view.id, layer: layer.id)
    }

    private static func reopen(_ document: PaperModel.Document) throws -> PaperModel.Document {
        try PaperModel.Document.decode(from: document.encoded())
    }

    private static func runtime(_ rig: Rig, sent: @escaping (NetworkRequest) -> Void) -> Runtime {
        let runtime = Runtime(document: rig.document)
        runtime.requestHandler = sent
        runtime.pictureMetadata = { $0.hasPrefix("fetched:") ? fetched : nil }
        return runtime
    }

    private static func picture(_ request: NetworkRequest) -> Value { .text(NetworkRequest.pictureName(for: request.id)) }

    private static let image = NetworkResponse(status: 200, headers: ["content-type": "image/png"])

    private func expect(_ runtime: Runtime, _ rig: Rig, shows picture: Value, measured: PictureMetadata, loading: Bool,
                        sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(runtime.outputValue(rig.picture) == picture, sourceLocation: sourceLocation)
        #expect(runtime.resolvedLayer(rig.layer)?.value(.image) == picture, sourceLocation: sourceLocation)
        #expect(runtime.outputValue(rig.size) == .size(measured.size), sourceLocation: sourceLocation)
        #expect(runtime.outputValue(rig.scale) == .number(measured.scale), sourceLocation: sourceLocation)
        #expect(runtime.outputValue(rig.loading) == .bool(loading), sourceLocation: sourceLocation)
    }

    @Test func nothingIsAskedForUntilRequestsAreAllowedAndWithdrawingThemShowsImage() throws {
        var rig = try Self.rig(url: "https://example.com/a.png", allowed: false)
        var sent: [NetworkRequest] = []
        let runtime = Self.runtime(rig) { sent.append($0) }
        runtime.advance(seconds: 0.1)
        #expect(sent.isEmpty)
        expect(runtime, rig, shows: .text("still.png"), measured: Self.still, loading: false)

        // Turned on and reopened: one GET, with the still picture shown and measured meanwhile.
        rig.set(OrigamiImageURL.consentPort, .bool(true))
        rig.document = try Self.reopen(rig.document)
        runtime.update(document: rig.document)
        runtime.tick(dt: 1 / 60)
        let asked = try #require(sent.first)
        #expect(sent.count == 1)
        #expect(asked.url == "https://example.com/a.png" && asked.method == "GET" && asked.body.isEmpty && asked.headers.isEmpty)
        #expect(asked.origin == nil && asked.service == nil)
        expect(runtime, rig, shows: .text("still.png"), measured: Self.still, loading: true)
        // Waiting asks for no frames, and nothing more.
        runtime.advance(seconds: 0.1)
        #expect(sent.count == 1)
        #expect(!runtime.needsAnotherFrame)

        runtime.complete(asked.id, with: Self.image)
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: 1 / 60)
        expect(runtime, rig, shows: Self.picture(asked), measured: Self.fetched, loading: false)
        runtime.advance(seconds: 0.5)
        #expect(sent.count == 1)

        // Withdrawn: the still picture again, and nothing more is sent.
        rig.set(OrigamiImageURL.consentPort, .bool(false))
        runtime.update(document: rig.document)
        runtime.tick(dt: 1 / 60)
        expect(runtime, rig, shows: .text("still.png"), measured: Self.still, loading: false)
        #expect(sent.count == 1)
    }

    @Test func aNewURLIgnoresTheStaleAnswerAndKeepsTheLoadedPictureUntilItsOwnArrives() throws {
        var rig = try Self.rig(url: "https://example.com/a.png", allowed: true)
        var sent: [NetworkRequest] = []
        let runtime = Self.runtime(rig) { sent.append($0) }
        var cancelled: [UUID] = []
        runtime.cancelImageRequest = { cancelled.append($0) }
        runtime.tick(dt: 0)
        // Before anything was reported, Natural Size is zero and Scale 1, as Origami's defaults.
        expect(runtime, rig, shows: .text("still.png"), measured: PictureMetadata(size: .zero, scale: 1), loading: true)

        rig.set(OrigamiImageURL.urlPort, .text("https://example.com/b.png"))
        runtime.update(document: rig.document)
        runtime.tick(dt: 1 / 60)
        #expect(sent.map(\.url) == ["https://example.com/a.png", "https://example.com/b.png"])
        #expect(cancelled == [sent[0].id])
        #expect(runtime.openRequestCount == 1)
        runtime.complete(sent[0].id, with: Self.image)
        #expect(runtime.waitingResponseCount == 0)
        runtime.tick(dt: 1 / 60)
        expect(runtime, rig, shows: .text("still.png"), measured: PictureMetadata(size: .zero, scale: 1), loading: true)

        runtime.complete(sent[1].id, with: Self.image)
        runtime.tick(dt: 1 / 60)
        expect(runtime, rig, shows: Self.picture(sent[1]), measured: Self.fetched, loading: false)

        // Another address: the loaded picture and its size stay until the new one comes.
        rig.set(OrigamiImageURL.urlPort, .text("https://example.com/c.png"))
        rig.document = try Self.reopen(rig.document)
        runtime.update(document: rig.document)
        runtime.tick(dt: 1 / 60)
        #expect(sent.count == 3)
        expect(runtime, rig, shows: Self.picture(sent[1]), measured: Self.fetched, loading: true)
        runtime.complete(sent[2].id, with: Self.image)
        runtime.tick(dt: 1 / 60)
        expect(runtime, rig, shows: Self.picture(sent[2]), measured: Self.fetched, loading: false)
        // A picture the host no longer has measures zero at 1×.
        runtime.pictureMetadata = nil
        rig.set(OrigamiImageURL.urlPort, .text("https://example.com/d.png"))
        runtime.update(document: rig.document)
        runtime.tick(dt: 1 / 60)
        runtime.complete(sent[3].id, with: Self.image)
        runtime.tick(dt: 1 / 60)
        expect(runtime, rig, shows: Self.picture(sent[3]), measured: PictureMetadata(size: .zero, scale: 1), loading: false)
    }

    @Test func failuresOfflineRefusedAndEmptyURLsShowImage() throws {
        var rig = try Self.rig(url: "https://example.com/missing.png", allowed: true)
        var sent: [NetworkRequest] = []
        let runtime = Self.runtime(rig) { sent.append($0) }
        runtime.tick(dt: 0)
        func load(_ url: String, answer: NetworkResponse) throws {
            rig.set(OrigamiImageURL.urlPort, .text(url))
            runtime.update(document: rig.document)
            runtime.tick(dt: 1 / 60)
            runtime.complete(try #require(sent.last).id, with: answer)
            runtime.tick(dt: 1 / 60)
        }

        // A status outside 200–299 is a failure, though the body is a picture.
        runtime.complete(sent[0].id, with: NetworkResponse(status: 404, headers: ["content-type": "image/png"]))
        runtime.tick(dt: 1 / 60)
        expect(runtime, rig, shows: .text("still.png"), measured: Self.still, loading: false)

        try load("https://example.com/ok.png", answer: Self.image)
        expect(runtime, rig, shows: Self.picture(sent[1]), measured: Self.fetched, loading: false)
        try load("https://example.com/offline.png", answer: NetworkResponse(status: 0, error: "The Internet connection appears to be offline."))
        expect(runtime, rig, shows: .text("still.png"), measured: Self.still, loading: false)
        try load("https://example.com/page", answer: NetworkResponse(status: 200, body: Data("<html/>".utf8), headers: ["content-type": "text/html"]))
        expect(runtime, rig, shows: .text("still.png"), measured: Self.still, loading: false)
        #expect(sent.count == 4)

        // An address the Network Request refuses is never sent.
        try load("https://example.com/ok.png", answer: Self.image)
        rig.set(OrigamiImageURL.urlPort, .text("ftp://example.com/cat.png"))
        runtime.update(document: rig.document)
        runtime.tick(dt: 1 / 60)
        #expect(sent.count == 5)
        expect(runtime, rig, shows: .text("still.png"), measured: Self.still, loading: false)

        // Emptied while loading: Image shows, and the late answer is ignored.
        rig.set(OrigamiImageURL.urlPort, .text("https://example.com/late.png"))
        runtime.update(document: rig.document)
        runtime.tick(dt: 1 / 60)
        #expect(sent.count == 6)
        rig.set(OrigamiImageURL.urlPort, .text(""))
        runtime.update(document: rig.document)
        runtime.tick(dt: 1 / 60)
        expect(runtime, rig, shows: .text("still.png"), measured: Self.still, loading: false)
        runtime.complete(sent[5].id, with: Self.image)
        runtime.tick(dt: 1 / 60)
        expect(runtime, rig, shows: .text("still.png"), measured: Self.still, loading: false)
        #expect(sent.count == 6)

        // A new still picture is measured and shown.
        rig.set("image", .text("other.png"))
        runtime.update(document: rig.document)
        runtime.tick(dt: 1 / 60)
        expect(runtime, rig, shows: .text("other.png"), measured: PictureMetadata(size: .zero, scale: 0), loading: false)
    }

    @Test func aPlayerThatCannotRequestShowsImage() throws {
        let rig = try Self.rig(url: "https://example.com/a.png", allowed: true)
        let runtime = Runtime(document: rig.document)
        runtime.advance(seconds: 0.1)
        expect(runtime, rig, shows: .text("still.png"), measured: Self.still, loading: false)
    }

    @Test func repeatedBodiesReceiveOnlyTheirOwnPictures() throws {
        let body = UUID()
        var graph = Graph()
        let urls = graph.add(PatchNode(kind: "loopOverArray", inputs: [
            "array": .array([.text("https://example.com/1"), .text("https://example.com/2")])
        ], valueType: .text))
        let input = graph.add(PatchNode(kind: PatchKind.componentInput,
            inputs: ["loops": .text(PatchKind.repeatComponent)], valueType: .text))
        let info = graph.add(PatchNode(kind: "origamiImageInfo", inputs: [
            "image": .text("still.png"), OrigamiImageURL.consentPort: .bool(true)
        ]))
        for id in [input, info] { graph.update(id) { $0.origamiBodies = [body] } }
        graph.connect(from: .init(node: urls, port: "value"), to: .init(node: input, port: "value"))
        graph.connect(from: .init(node: input, port: "value"), to: .init(node: info, port: OrigamiImageURL.urlPort))
        var document = try Self.reopen(.init(graph: graph))
        let runtime = Runtime(document: document)
        var sent: [NetworkRequest] = []
        var cancelled: [UUID] = []
        runtime.requestHandler = { sent.append($0) }
        runtime.cancelImageRequest = { cancelled.append($0) }
        let picture = PortRef(node: info, port: OrigamiImageURL.pictureOutput)
        runtime.tick(dt: 0)
        try #require(sent.map(\.url) == ["https://example.com/1", "https://example.com/2"])
        runtime.complete(sent[1].id, with: Self.image)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(picture) == [.text("still.png"), Self.picture(sent[1])])
        runtime.complete(sent[0].id, with: Self.image)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(picture) == sent.map(Self.picture))
        document.graph.update(urls) { $0.inputs["array"] = .array([.text("https://example.com/3"), .text("https://example.com/4")]) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        try #require(sent.count == 4)
        document.graph.update(urls) { $0.inputs["array"] = .array([.text("https://example.com/3")]) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(cancelled == [sent[3].id])
        runtime.restart()
        #expect(cancelled == [sent[3].id, sent[2].id])
        #expect(runtime.openRequestCount == 0)
    }

    @Test func eachRowOfALoopLoadsItsOwnURLAndARemovedRowsAnswerIsIgnored() throws {
        var rig = try Self.rig(url: "", allowed: true)
        let urls = PatchNode(kind: "loopOverArray", inputs: ["array": .array([.text("https://example.com/1.png"), .text("https://example.com/2.png")])],
                             valueType: .text)
        rig.document.graph.nodes.append(urls)
        rig.document.graph.connect(from: PortRef(node: urls.id, port: "value"), to: PortRef(node: rig.info, port: OrigamiImageURL.urlPort))
        rig.document = try Self.reopen(rig.document)
        var sent: [NetworkRequest] = []
        let runtime = Self.runtime(rig) { sent.append($0) }
        runtime.tick(dt: 0)
        #expect(sent.map(\.url) == ["https://example.com/1.png", "https://example.com/2.png"])
        #expect(runtime.outputValues(rig.loading) == [.bool(true), .bool(true)])

        runtime.complete(sent[0].id, with: Self.image)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(rig.picture) == [Self.picture(sent[0]), .text("still.png")])
        #expect(runtime.outputValues(rig.loading) == [.bool(false), .bool(true)])

        // The second row leaves while it waits: its answer changes nothing.
        let both = urls.inputs["array"]!
        _ = rig.document.graph.update(urls.id) { $0.inputs["array"] = .array([.text("https://example.com/1.png")]) }
        runtime.update(document: rig.document)
        runtime.tick(dt: 1 / 60)
        runtime.complete(sent[1].id, with: Self.image)
        runtime.tick(dt: 1 / 60)
        #expect(sent.count == 2)
        #expect(runtime.outputValues(rig.picture) == [Self.picture(sent[0])])
        #expect(runtime.outputValues(rig.size) == [.size(Self.fetched.size)])
        #expect(runtime.outputValues(rig.loading) == [.bool(false)])

        // Back again, it is a new row and asks anew; the first keeps its picture.
        _ = rig.document.graph.update(urls.id) { $0.inputs["array"] = both }
        runtime.update(document: rig.document)
        runtime.tick(dt: 1 / 60)
        #expect(sent.map(\.url) == ["https://example.com/1.png", "https://example.com/2.png", "https://example.com/2.png"])
        #expect(runtime.outputValues(rig.picture) == [Self.picture(sent[0]), .text("still.png")])
        #expect(runtime.outputValues(rig.loading) == [.bool(false), .bool(true)])
    }
}
