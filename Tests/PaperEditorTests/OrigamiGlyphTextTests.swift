import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@MainActor
@Suite struct OrigamiGlyphTextTests {
    private func decode(_ builtin: UInt64, _ inputs: [(UInt64, String, Value)]) throws -> Layer {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1]
        let ports = inputs.map { tag, name, value in
            OrigamiGraph.SourcePort(id: tag, name: name, defaultValue: value, defaultTable: nil, tag: tag)
        }
        graph.patches[1] = .init(builtin: builtin, prototype: "", name: "Glyph",
                                 inputs: ports, outputs: [], position: nil)
        try graph.createNodes()
        return try #require(graph.layers[1])
    }

    @Test func systemSymbolGlyphStaysTextInItsSourceFont() throws {
        let glyph = "\u{1006E4}"
        let layer = try decode(7002, [
            (12, "Text", .text(glyph)), (16, "Font Name", .text("System-Regular")),
            (17, "Font Size", .number(50)), (11, "Color", .color(.white)),
        ])
        #expect(layer.kind == .text)
        #expect(layer.value(.text) == .text(glyph))
        #expect(layer.value(.fontFamily) == .text(""))
        #expect(layer.properties[.symbol] == nil)
    }

    @Test func unavailableSourceFontFallsBackToTheNamedSymbol() throws {
        let layer = try decode(7002, [
            (12, "Text", .text("\u{1006E4}")), (16, "Font Name", .text("NotAnInstalledFont-Regular")),
            (17, "Font Size", .number(50)), (11, "Color", .color(.white)),
        ])
        #expect(layer.kind == .symbol)
        #expect(layer.value(.symbol) == .text("triangle.fill"))
        #expect(layer.value(.size) == .size(Size2(width: 50, height: 50)))
    }

    @Test func tabAndCardUseTheSourceLineBoxes() {
        let glyph = "\u{1006E4}"
        let tab = TextMeasurer.measure(glyph, fontSize: 50, weight: 400, maxWidth: nil, origami: true)
        let card = TextMeasurer.measure(glyph, fontSize: 150, weight: 400, maxWidth: nil, origami: true)
        #expect(tab == Size2(width: 56, height: 60.060546875))
        #expect(card == Size2(width: 166, height: 180.5))
        let native = TextMeasurer.measure(glyph, fontSize: 50, weight: 400, maxWidth: nil)
        #expect(native == Size2(width: 56, height: 61))
    }
}
