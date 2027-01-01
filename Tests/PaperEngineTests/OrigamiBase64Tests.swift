import Foundation
import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiBase64Tests {
    @Test(arguments: [false, true]) func queueKeepsOnlyRequestedResults(_ queue: Bool) {
        let node = PatchNode(kind: "origamiBase64Decode", inputs: ["text": .text("QQ==")], valueType: .text)
        var document = PaperModel.Document(graph: Graph(nodes: [node]))
        let runtime = Runtime(document: document)
        func frame(_ text: String, queued: Bool) -> [Value] {
            document.graph.update(node.id) { $0.inputs = ["text": .text(text), "queue": .bool(queued)] }
            runtime.update(document: document)
            runtime.tick(dt: 1 / 60)
            return ["loading", "data"].compactMap { runtime.outputValue(.init(node: node.id, port: $0)) }
        }
        #expect(frame("QQ==", queued: false) == [.bool(true), .text("")])
        #expect(frame("QQ==", queued: true) == [.bool(false), .text("A")])
        #expect(frame("Qg==", queued: false) == [.bool(true), .text("A")])
        #expect(frame("Qw==", queued: queue) == [.bool(true), .text(queue ? "B" : "A")])
        #expect(frame("Qw==", queued: !queue) == [.bool(false), .text("C")])
        #expect(frame("Qw==", queued: queue) == [.bool(false), .text("C")])
        #expect(!runtime.needsAnotherFrame)
        for bad in ["invalid!", "", "/w==", "data:text/plain;base64,QQ==", "Q=Q="] {
            #expect(frame(bad, queued: false) == [.bool(true), .text("C")])
            #expect(frame(bad, queued: false) == [.bool(false), .text("")])
            #expect(!runtime.needsAnotherFrame)
            _ = frame("Qw==", queued: false)
            #expect(frame("Qw==", queued: false) == [.bool(false), .text("C")])
        }
    }

    @Test func binaryValuesDoNotPassThroughUTF8AndInvalidJSONClears() {
        let raw = PatchNode(kind: "origamiBase64DecodeRawData", inputs: ["text": .text("AP+A")])
        let encode = PatchNode(kind: "origamiBase64EncodeRawData")
        let json = PatchNode(kind: "origamiBase64Decode", inputs: ["text": .text("bm90IGpzb24=")], valueType: .json)
        let connection = Connection(from: .init(node: raw.id, port: "data"), to: .init(node: encode.id, port: "data"))
        let runtime = Runtime(document: .init(graph: Graph(nodes: [raw, encode, json], connections: [connection])))
        #expect(runtime.settle(within: 0.2))
        #expect(runtime.outputValue(.init(node: encode.id, port: "text")) == .text("AP+A"))
        #expect(runtime.outputValue(.init(node: json.id, port: "data")) == OrigamiJSON.undefined)
    }

    @Test func decodedImageIsLocalAndCanBeReencoded() throws {
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let bytes = try #require(Data(base64Encoded: png))
        let image = PatchNode(kind: "origamiBase64DecodeImage", inputs: ["text": .text(png)])
        let encode = PatchNode(kind: "origamiBase64EncodeImage")
        let documentImage = PatchNode(kind: encode.kind, inputs: ["data": .text("sample.png")])
        let address = PatchNode(kind: encode.kind, inputs: ["data": .text("file:///etc/hosts")])
        let connection = Connection(from: .init(node: image.id, port: "data"), to: .init(node: encode.id, port: "data"))
        var document = PaperModel.Document(graph: Graph(nodes: [image, encode, documentImage, address], connections: [connection]))
        let runtime = Runtime(document: document)
        runtime.base64Resources.asset = { $0 == "sample.png" ? bytes : nil }
        #expect(runtime.settle(within: 0.2))
        let output = PortRef(node: image.id, port: "data")
        let name = try #require(runtime.outputValue(output)?.textValue)
        #expect(runtime.base64Resources.decoded[name] == bytes)
        #expect(runtime.outputValue(.init(node: encode.id, port: "text")) == .text(png))
        #expect(runtime.outputValue(.init(node: documentImage.id, port: "text")) == .text(png))
        #expect(runtime.outputValue(.init(node: address.id, port: "text")) == .text(""))
        document.graph.update(image.id) { $0.inputs["text"] = .text("QQ==") }
        runtime.update(document: document)
        #expect(runtime.settle(within: 0.2))
        #expect(runtime.outputValue(output) == .text(""))
        #expect(runtime.outputValue(.init(node: encode.id, port: "text")) == .text(""))
        runtime.restart()
        #expect(runtime.base64Resources.decoded.isEmpty)
    }

    @Test func videoRequiresLocalMediaReferences() throws {
        // Tiny ISO BMFF container. No codec required: the patch stores the original
        // bytes; the host decides whether a track is playable.
        func box(_ name: String, _ content: Data) -> Data {
            Data([0, 0, 0, UInt8(8 + content.count)]) + Data(name.utf8) + content
        }
        func movie(local: Bool) -> Data {
            let file = box("ftyp", Data("isom0000".utf8))
            let url = box("url ", Data([0, 0, 0, local ? 1 : 0]))
            let dref = box("dref", Data([0, 0, 0, 0, 0, 0, 0, 1]) + url)
            let track = box("trak", box("mdia", box("minf", box("dinf", dref))))
            return file + box("moov", track) + box("mdat", Data([1]))
        }
        let video = movie(local: true)
        let node = PatchNode(kind: "origamiBase64DecodeVideo", inputs: ["text": .text(video.base64EncodedString())])
        let runtime = Runtime(document: .init(graph: Graph(nodes: [node])))
        #expect(runtime.settle(within: 0.2))
        let name = try #require(runtime.outputValue(.init(node: node.id, port: "data"))?.textValue)
        #expect(runtime.base64Resources.decoded[name] == video)
        #expect(runtime.base64Resources.keep(movie(local: false), as: .video) == nil)
    }

    @Test func mediaBudgetPreservesLiveOutputsAndRejectsPlaylists() throws {
        let resources = OrigamiBase64Resources()
        let playlist = Data("#EXTM3U\nhttps://example.invalid/movie.mp4".utf8)
        #expect(resources.keep(playlist, as: .video) == nil)
        #expect(resources.keep(playlist, as: .sound) == nil)
        let sound = try #require(Data(base64Encoded: "UklGRiYAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQIAAACAgA=="))
        let first = try #require(resources.keep(sound, as: .sound))
        #expect(resources.keep(sound, as: .sound)?.name == first.name)
        for sample in 0..<150 {
            var next = sound
            next[next.endIndex - 1] = UInt8(sample)
            _ = resources.keep(next, as: .sound)
        }
        #expect(resources.decoded.count <= 128)
        #expect(resources.bytes(named: first.name, as: .sound) == sound)
        #expect(resources.bytes(named: first.name, as: .image) == nil)
    }
}
