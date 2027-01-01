import AppKit
import Testing
import PaperEngine
import PaperModel
import PaperRender
@testable import PaperEditor

@MainActor
@Suite struct OrigamiStructureLottieImportTests {
    @Test func taggedCablesReopenAndRenderEditsWithoutFiles() throws {
        // The archived port names are absent and the output order is reversed. Only the
        // tags identify the animation, its layer input, and the separate error signal.
        let json: OrigamiStructureImportTests.Constant = .map([
            ("fr", .int(30)), ("ip", .int(0)), ("op", .int(60)), ("w", .int(100)), ("h", .int(100)),
        ])
        let file = OrigamiStructureImportTests.file([
            .init(id: 1, builtin: 9020, name: "Build", inputs: [.init(id: 11, tag: 1, type: 13, literal: .json(json))],
                  outputs: [.init(id: 12, tag: 101, type: 5), .init(id: 13, tag: 100, type: 27)]),
            .init(id: 2, builtin: 7021, name: "Tile", inputs: [
                .init(id: 21, tag: 505, type: 27), .init(id: 23, tag: 141, type: 5, literal: .bool(false)),
                .init(id: 24, tag: 144, type: 0, literal: .number(2)), .init(id: 25, tag: 145, type: 5, literal: .bool(false)),
            ],
                  outputs: [.init(id: 22, tag: 1002, type: 0)]),
            .init(id: 3, builtin: 4001, name: "Invalid", inputs: [.init(id: 31, tag: 1, type: 5)],
                  outputs: [.init(id: 32, tag: 2, type: 5)]),
            .init(id: 4, builtin: 4001, name: "Length", inputs: [.init(id: 41, tag: 1, type: 0)],
                  outputs: [.init(id: 42, tag: 2, type: 0)]),
            .init(id: 5, builtin: 9022, name: "Parse", inputs: [
                .init(id: 51, tag: 1, type: 11, literal: .text(#"{"w":100,"h":100,"fr":30,"ip":0,"op":90}"#)),
            ], outputs: [.init(id: 52, tag: 2, type: 13)]),
        ], cables: [((5, 52), (1, 11)), ((1, 13), (2, 21)), ((1, 12), (3, 31)), ((2, 22), (4, 41))])
        let result = try OrigamiImport.load(file)
        #expect(!result.warnings.contains { $0.contains("omitted") }, "\(result.warnings)")
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let tile = try #require(document.screen.children.first { $0.kind == .lottie })
        #expect(tile.value(.playing) == .bool(false))
        #expect(tile.value(.playbackRate) == .number(2))
        #expect(tile.value(.loops) == .bool(false))
        let build = try #require(document.graph.nodes.first { $0.name == "Build" })
        let invalid = try #require(document.graph.nodes.first { $0.name == "Invalid" })
        let length = try #require(document.graph.nodes.first { $0.name == "Length" })
        let runtime = Runtime(document: document)
        func value(_ node: PatchNode) -> Value? { runtime.outputValue(.init(node: node.id, port: "value")) }
        runtime.tick(dt: 0)
        runtime.tick(dt: 0)
        #expect(value(invalid) == .bool(false))
        #expect(value(length) == .number(3))
        document.graph.disconnect(input: .init(node: build.id, port: "json"))
        runtime.update(document: document)
        runtime.tick(dt: 0)
        runtime.tick(dt: 0)
        #expect(value(length) == .number(2))

        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        func render(_ json: Value) throws -> NSColor {
            document.graph.update(build.id) { $0.inputs["json"] = json }
            runtime.update(document: try PaperModel.Document.decode(from: document.encoded()))
            runtime.tick(dt: 0)
            renderer.render(runtime.resolved)
            let image = NSBitmapImageRep(cgImage: try #require(renderer.snapshot(layer: tile.id)))
            return try #require(image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
        }
        func solid(_ color: String) throws -> Value {
            try #require(Value.parseJSON("""
            {"v":"5.7.4","fr":30,"ip":0,"op":30,"w":100,"h":100,"layers":[
              {"ty":1,"ind":1,"nm":"Tile","sw":100,"sh":100,"sc":"\(color)","ip":0,"op":30,"st":0,
               "ks":{"a":{"a":0,"k":[0,0,0]},"s":{"a":0,"k":[100,100,100]},"r":{"a":0,"k":0},
                     "o":{"a":0,"k":100},"p":{"a":0,"k":[0,0,0]}}}]}
            """))
        }
        let red = try render(solid("#ff0000"))
        #expect(red.redComponent > 0.9 && red.blueComponent < 0.1)
        let blue = try render(solid("#0000ff"))
        #expect(blue.blueComponent > 0.9 && blue.redComponent < 0.1)
        let cleared = try render(.object([:]))
        #expect(cleared.alphaComponent == 0)
        #expect(value(invalid) == .bool(true))
        #expect(runtime.resolvedLayer(tile.id)?.value(.video) == .text(""))
    }
}
