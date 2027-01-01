import CoreText
import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiTextSizeTests {
    private func sizes(_ inputs: [String: Value]) -> [Size2] {
        let node = PatchNode(kind: "origamiTextSize", inputs: inputs)
        let runtime = Runtime(document: PaperModel.Document(screen: Layer(kind: .screen), graph: Graph(nodes: [node])))
        runtime.tick(dt: 0)
        return runtime.outputValues(.init(node: node.id, port: "size")).map(\.sizeValue)
    }

    private func size(_ inputs: [String: Value]) throws -> Size2 {
        let rows = sizes(inputs)
        #expect(rows.count == 1)
        return try #require(rows.first)
    }

    @Test func autoLineHeightsFollowOrigamisFaceTables() {
        func height(_ face: String, _ size: Double) -> CGFloat { OrigamiTextSize.metrics(fontName: face, fontSize: size).lineHeight }
        // The default face is not in a table: 1.25 times its size.
        #expect(height("HelveticaNeue-Bold", 50) == 62.5)
        #expect(height("SFUIText-Regular", 17) == 20)
        #expect(height("System", 16.2) == 20)
        #expect(height("Roboto-Medium", 17) == 20)
        #expect(height("SegoeUI-Bold", 17) == 22)
        // Past 120 points the table grows by 1.25 times each extra point, rounded up.
        #expect(height("System-Bold", 130) == 143 + 12.5)
        // Only a name with exactly one hyphen has a family before it.
        #expect(height("System-Bold-Italic", 20) == 25)
        // Font Size is raised to a thousandth of a point, never set at the system's default.
        #expect(height("System", 0) == 1)
        #expect(abs(height("Unknown", -4) - 0.00125) < 1e-12)
    }

    @Test func emptyTextIsOneLineTallWithTheNaturalLineHeightsExcess() throws {
        let natural = OrigamiTextSize.metrics(fontName: "HelveticaNeue-Bold", fontSize: 50).naturalLineHeight
        #expect(natural > 0)
        let auto = try size(["text": .text("")])
        #expect(auto.width == 0)
        #expect(abs(auto.height - Double(natural + max(0, natural - 62.5))) < 1e-9)
        let tight = try size(["text": .text(""), "lineHeight": .number(40)])
        #expect(abs(tight.height - Double(max(40, natural) + max(0, natural - 40))) < 1e-9)
        let tall = try size(["text": .text(""), "lineHeight": .number(200)])
        #expect(tall == Size2(width: 0, height: 200))
        // A nonzero Box Size height still caps it.
        #expect(try size(["text": .text(""), "box": .size(Size2(width: 0, height: 12))]).height == 12)
    }

    @Test func boxWidthWrapsByWordAndEachSideCapsSize() throws {
        let line = try size([:])
        #expect(line.width > 0)
        #expect(line.width == line.width.rounded(.up))
        // DTTextBuilder allows one point on each side before it wraps.
        let snug = try size(["box": .size(Size2(width: line.width - 1, height: 0))])
        #expect(snug == Size2(width: line.width - 1, height: line.height))
        let wrapped = try size(["box": .size(Size2(width: line.width - 3, height: 0))])
        #expect(wrapped.width <= line.width - 3)
        #expect(wrapped.width == wrapped.width.rounded(.up))
        #expect(wrapped.height > line.height * 1.5)
        // A line break wraps with no box, as tall as the text wrapped by the box.
        let broken = try size(["text": .text("Hello\nWorld")])
        #expect(broken.height == wrapped.height)
        #expect(try size(["box": .size(Size2(width: 0, height: 10))]) == Size2(width: line.width, height: 10))
        #expect(try size(["box": .size(Size2(width: 1, height: 0))]).width == 1)
        // The largest length is no limit, as zero is.
        #expect(try size(["box": .size(Size2(width: .greatestFiniteMagnitude, height: .greatestFiniteMagnitude))]) == line)
        let long = try size(["text": .text(String(repeating: "wrap these words ", count: 20)), "box": .size(Size2(width: 200, height: 0))])
        #expect(long.width <= 200)
        #expect(long.height > line.height * 3)
    }

    @Test func lineHeightParagraphSpacingAndCharacterSpacingChangeTheBounds() throws {
        func measure(_ text: String, _ inputs: [String: Value] = [:]) throws -> Size2 {
            try size(inputs.merging(["text": .text(text), "font": .text("System"), "fontSize": .number(17)]) { first, _ in first })
        }
        // Every extra line is exactly Line Height taller.
        let two = try measure("a\nb", ["lineHeight": .number(100)])
        let three = try measure("a\nb\nc", ["lineHeight": .number(100)])
        #expect(abs(three.height - two.height - 100) < 1e-6)
        #expect(two.height >= 100)
        // Paragraph Spacing is added after each line break, never after the last line.
        let apart = try measure("a\nb", ["paragraphSpacing": .number(30)])
        let together = try measure("a\nb")
        #expect(abs(apart.height - together.height - 30) < 1e-6)
        #expect(try measure("a", ["paragraphSpacing": .number(30)]) == measure("a"))
        // Any value but auto (-10000) is added after each character.
        let auto = try measure("Hello")
        #expect(try measure("Hello", ["characterSpacing": .number(10)]).width >= auto.width + 39)
        #expect(try measure("Hello", ["characterSpacing": .number(-2)]).width < auto.width)
    }

    @Test func fontNamesFallBackToTheSystemFaceTheirStyleNames() throws {
        func width(_ face: String) throws -> Double {
            try size(["text": .text("Measure me"), "font": .text(face), "fontSize": .number(20)]).width
        }
        #expect(try width("Unknown-Bold") == width("System-Bold"))
        #expect(try width("Unknown-Bold") > width("Unknown-Regular"))
        #expect(try width("") == width("System"))
        // A PostScript name is found exactly, with or without its spaces.
        let helvetica: CTFont = OrigamiTextSize.font(named: "HelveticaNeue-Bold", size: 20)
        #expect(CTFontCopyPostScriptName(helvetica) as String == "HelveticaNeue-Bold")
        #expect(CTFontCopyPostScriptName(OrigamiTextSize.font(named: "Helvetica Neue-Bold", size: 20)) as String == "HelveticaNeue-Bold")
        // Sizes below a point are kept, which the rest of Tango never sets.
        #expect(CTFontGetSize(OrigamiTextSize.font(named: "Unknown", size: 0.001)) == 0.001)
        let tiny = try size(["fontSize": .number(0)])
        #expect(try size(["fontSize": .number(-3)]) == tiny)
        #expect(tiny.height > 0 && tiny.height < 1)
    }

    @Test func loopsMeasureEachRowCyclingShorterInputsAndFollowEdits() {
        var graph = Graph()
        let texts = graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .text("Hi"), "value1": .text("Hello World"), "value2": .text(""),
        ], valueType: .text, inputCount: 3))
        let fontSizes = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .number(20), "value1": .number(40)],
                                            valueType: .number, inputCount: 2))
        let measure = graph.add(PatchNode(kind: "origamiTextSize", inputs: ["box": .size(Size2(width: 80, height: 0))]))
        graph.connect(from: .init(node: texts, port: "loop"), to: .init(node: measure, port: "text"))
        graph.connect(from: .init(node: fontSizes, port: "loop"), to: .init(node: measure, port: "fontSize"))
        var document = PaperModel.Document(screen: Layer(kind: .screen), graph: graph)
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        func expected(_ rows: [(String, Double)]) -> [Value] {
            rows.map { text, fontSize in
                .size(OrigamiTextSize.measure(text, fontName: "HelveticaNeue-Bold", fontSize: fontSize, characterSpacing: -10000,
                                              lineHeight: 0, paragraphSpacing: 0, box: Size2(width: 80, height: 0)))
            }
        }
        let output = PortRef(node: measure, port: "size")
        #expect(runtime.outputValues(output) == expected([("Hi", 20), ("Hello World", 40), ("", 20)]))
        // Hello World wraps at 80 points at 40.
        #expect(runtime.outputValues(output)[1].sizeValue.width <= 80)

        document.graph.update(texts) { $0.inputs["value0"] = .text("Hello there") }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(output) == expected([("Hello there", 20), ("Hello World", 40), ("", 20)]))
    }
}
