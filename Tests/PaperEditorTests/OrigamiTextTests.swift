import Foundation
import Testing
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct OrigamiTextTests {
    private func decode(_ builtin: UInt64, _ inputs: [(UInt64, String, Value)]) throws -> Layer {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1]
        let ports = inputs.map { tag, name, value in
            OrigamiGraph.SourcePort(id: tag, name: name, defaultValue: value, defaultTable: nil, tag: tag)
        }
        graph.patches[1] = .init(builtin: builtin, prototype: builtin == 7000 ? "ios.TextField" : "",
                                 name: "Label", inputs: ports, outputs: [], position: nil)
        try graph.createNodes()
        return try #require(graph.layers[1])
    }

    @Test func roundedCounterLabelsUseTheirOwnWeightAndBothAlignments() throws {
        let layer = try decode(7002, [
            (12, "Text", .text("RESET")), (16, "Font Name", .text("SFProRounded-Semibold")),
            (17, "Font Size", .number(80)), (11, "Color", .color(.white)), (6, "Background", .color(.clear)),
            (183, "Alignment", .number(1)), (184, "Vertical Alignment", .number(1)), (18, "Color", .color(.black)),
        ])
        #expect(layer.value(.fontFamily) == .text("SF Pro Rounded"))
        #expect(layer.value(.fontWeight) == .number(600))
        #expect(layer.value(.textAlignment) == .text("Center"))
        #expect(layer.value(.textVerticalAlignment) == .text("Middle"))
        #expect(layer.value(.textColor) == .color(.white))
    }

    @Test func repeatedFieldPortNamesAreDisambiguatedByTag() throws {
        let placeholder = ColorValue(white: 1, alpha: 0.4)
        let field = try decode(7000, [
            (12, "Text", .text("")), (15042, "Text", .text("Enter text here")),
            (15037, "Color", .color(placeholder)), (11, "Color", .color(.white)),
            (15071, "Cursor Color", .color(.black)),
            (16, "Font Name", .text("System-Regular")), (17, "Font Size", .number(40)),
        ])
        #expect(field.value(.placeholder) == .text("Enter text here"))
        #expect(field.value(.text) == .text(""))
        #expect(field.value(.placeholderColor) == .color(placeholder))
        #expect(field.value(.textColor) == .color(.white))
        #expect(field.value(.cursorColor) == .color(.black))
        #expect(field.value(.padding) == .number(0))
    }

    @Test func rawInputTextIsNotAPlaceholder() throws {
        let field = try decode(7010, [(12, "Text", .text("Initial value"))])
        #expect(field.value(.text) == .text("Initial value"))
        #expect(field.value(.placeholder) == .text(""))
    }
}
