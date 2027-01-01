import Foundation
import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiStructureLottieTests {
    @Test func durationUsesWholeFramesAndErrorsStayPairedWithTheirRows() throws {
        let valid: [String: Value] = ["w": .text("512.5"), "h": .number(240), "fr": .number(29.97),
                                      "ip": .number(0.9), "op": .text("60.75"), "layers": .array([])]
        func with(_ key: String, _ value: Value?) -> Value {
            var fields = valid
            fields[key] = value
            return .object(fields)
        }
        let items: [Value] = [
            .object(valid), with("fr", .number(0.9)), with("ip", nil), with("w", .number(0)),
            with("op", .number(-1)), .text(#"{"fr":30,"w":1,"h":2,"ip":0,"op":5}"#),
            .array([]), with("fr", .text("30")), .object(valid),
        ]
        let loop = PatchNode(kind: "origamiLoopOverArray", inputs: ["array": .array(items)])
        let patch = PatchNode(kind: "origamiJSONToLottie")
        var graph = Graph(nodes: [loop, patch])
        graph.connect(from: .init(node: loop.id, port: "value"), to: .init(node: patch.id, port: "json"))
        var document = try Document.decode(from: Document(graph: graph).encoded())
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        func output(_ port: String) -> [Value] { runtime.outputValues(.init(node: patch.id, port: port)) }
        let errors = [false, true, true, true, true, true, true, false, false]
        #expect(output("error") == errors.map(Value.bool))
        let sources = output("animation").map(\.textValue)
        try #require(sources.map(\.isEmpty) == errors)
        #expect(runtime.videoDuration(of: sources[0]) == 60.0 / 29.0)
        #expect(runtime.videoSize(of: sources[0]) == Size2(width: 512.5, height: 240))
        #expect(runtime.videoDuration(of: sources[7]) == 2)
        #expect(sources[0] != sources[8])
        document.graph.update(loop.id) { $0.inputs["array"] = .array([]) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(output("error").isEmpty && output("animation").isEmpty)
    }

    @Test func externalAssetsAndFontsNeverBecomePlayableResources() throws {
        var fields: [String: Value] = ["w": .number(1), "h": .number(1), "ip": .number(0), "op": .number(1), "fr": .number(1)]
        let source = try #require(OrigamiLottie.source(.object(fields)))
        for asset: Value in [.object(["p": .text("https://example.invalid/image.png")]),
                             .object(["u": .text("../"), "p": .text("photo.png")]),
                             .object(["p": .text("file:///tmp/image.png")])] {
            fields["assets"] = .array([asset])
            #expect(OrigamiLottie.source(.object(fields)) == nil)
        }
        fields["assets"] = .array([.object(["id": .text("nested"), "layers": .array([])])])
        #expect(OrigamiLottie.source(.object(fields)) != nil)
        fields["fonts"] = .object(["list": .array([.object(["fPath": .text("https://example.invalid/font.ttf")])])])
        #expect(OrigamiLottie.source(.object(fields)) == nil)
        // A text cable can supply an arbitrary payload, not just the output of the patch.
        let forged = String(source.prefix { $0 != "\n" }) + "\n" + #"{"assets":[{"p":"file:///tmp/image.png"}]}"#
        #expect(OrigamiLottie(forged)?.data == nil)
    }
}
