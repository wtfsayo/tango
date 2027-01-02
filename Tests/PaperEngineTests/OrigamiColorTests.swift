import CoreGraphics
import Testing
import PaperModel
@testable import PaperEngine

/// Origami's RGB, HSL and Hex color builders and splitters (builtins 8006–8011), against
/// Engine/builtins/color_patches.cpp, foundation/color_utils.cpp and their EngineTests.
@Suite struct OrigamiColorTests {
    private func components(_ value: Value?) -> [Double] {
        guard case let .color(c)? = value else { return [] }
        return [c.red, c.green, c.blue, c.alpha]
    }

    private func close(_ a: [Double], _ b: [Double], _ tolerance: Double = 1e-12) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
    }

    /// One patch with literal inputs, evaluated once.
    private func outputs(_ kind: String, _ inputs: [String: Value]) -> [String: Value] {
        var graph = Graph()
        let node = graph.add(PatchNode(kind: kind, inputs: inputs))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        let ports = PatchRegistry.standard.ports(for: PatchNode(kind: kind)).outputs
        var result: [String: Value] = [:]
        for port in ports { result[port.id] = runtime.outputValue(.init(node: node, port: port.id)) }
        return result
    }

    @Test func rgbColorClampsEachChannelAndRepeatsShorterLoops() {
        var graph = Graph()
        let reds = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .number(0.2), "value1": .number(1.4), "value2": .number(-0.3)]))
        let color = graph.add(PatchNode(kind: "origamiRGBColor", inputs: ["green": .number(0.5)]))
        graph.connect(from: .init(node: reds, port: "loop"), to: .init(node: color, port: "red"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: color, port: "color")) == [
            .color(ColorValue(red: 0.2, green: 0.5, blue: 0)), .color(ColorValue(red: 1, green: 0.5, blue: 0)),
            .color(ColorValue(red: 0, green: 0.5, blue: 0)),
        ])
        // EngineTests testSimpleRGB, and alpha clamped like the others.
        #expect(components(outputs("origamiRGBColor", ["red": .number(1), "green": .number(0.2), "blue": .number(0.5), "alpha": .number(0.25)])["color"])
                == [1, 0.2, 0.5, 0.25])
        #expect(components(outputs("origamiRGBColor", ["alpha": .number(3)])["color"]) == [0, 0, 0, 1])
    }

    /// Origami counts a builder's loop from at least one, reading 0 where a loop is empty,
    /// but a patch with one input follows that loop, to nothing.
    @Test func anEmptyLoopBuildsOneColorButSplitsToNothing() {
        var graph = Graph()
        let numbers = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .number(0.7)]))
        let noNumbers = graph.add(PatchNode(kind: "loopFilter", inputs: ["include": .number(0)]))
        graph.connect(from: .init(node: numbers, port: "loop"), to: .init(node: noNumbers, port: "loop"))
        let texts = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .text("#FFF")], valueType: .text))
        let noTexts = graph.add(PatchNode(kind: "loopFilter", inputs: ["include": .number(0)], valueType: .text))
        graph.connect(from: .init(node: texts, port: "loop"), to: .init(node: noTexts, port: "loop"))
        let rgb = graph.add(PatchNode(kind: "origamiRGBColor", inputs: ["green": .number(1)]))
        graph.connect(from: .init(node: noNumbers, port: "loop"), to: .init(node: rgb, port: "red"))
        let hsl = graph.add(PatchNode(kind: "origamiHSLColor"))
        graph.connect(from: .init(node: noNumbers, port: "loop"), to: .init(node: hsl, port: "saturation"))
        let hex = graph.add(PatchNode(kind: "origamiHexColor"))
        graph.connect(from: .init(node: noTexts, port: "loop"), to: .init(node: hex, port: "hex"))
        let split = graph.add(PatchNode(kind: "origamiColorToRGB"))
        graph.connect(from: .init(node: hex, port: "color"), to: .init(node: split, port: "color"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: rgb, port: "color")) == [.color(ColorValue(red: 0, green: 1, blue: 0))])
        // Saturation 0 makes a gray of the default lightness.
        #expect(runtime.outputValues(.init(node: hsl, port: "color")) == [.color(ColorValue(white: 0.5))])
        #expect(runtime.outputValues(.init(node: hex, port: "color")).isEmpty)
        #expect(runtime.outputValues(.init(node: split, port: "alpha")).isEmpty)
    }

    @Test func hslColorWrapsTheHueOnceAndLeavesGraysAndAlphaUnclamped() {
        // Cyan, with green at 0.9999999999999998 as (2/3 - 0.5) * 6 rounds in Origami.
        let cyan = components(outputs("origamiHSLColor", [:])["color"])
        #expect(close(cyan, [0, 1, 1, 1]) && cyan[1] == 0.9999999999999998)
        #expect(close(components(outputs("origamiHSLColor", ["hue": .number(1.25)])["color"]), [0.5, 1, 0, 1]))
        // 2.5 is not reduced to 0.5 (cyan): every channel wraps once and lands past 2/3.
        #expect(components(outputs("origamiHSLColor", ["hue": .number(2.5)])["color"]) == [0, 0, 0, 1])
        #expect(components(outputs("origamiHSLColor", ["saturation": .number(0), "lightness": .number(1.4), "alpha": .number(1.5)])["color"])
                == [1.4, 1.4, 1.4, 1.5])
        // A chromatic color's channels are clamped: green and blue reach 1.2 before it.
        #expect(close(components(outputs("origamiHSLColor", ["saturation": .number(3), "lightness": .number(0.9)])["color"]), [0.6, 1, 1, 1]))
    }

    @Test func hslMatchesOrigamisFusedArithmeticToTheLastBit() {
        // Values from foundation/color_utils.cpp built with clang's default -ffp-contract=on.
        let color = OrigamiColorMath.rgb(hue: -0.13991794305047422, saturation: 0.5797017315833235,
                                         lightness: 0.82910589229446119, alpha: 0.48737892565969609)
        #expect([color.red, color.green, color.blue] == [0.9281735024487491, 0.7300382821401733, 0.896374316968744])
    }

    @Test func colorToHSLSplitsTheHueSextantsAndGrays() {
        let orange = outputs("origamiColorToHSL", ["color": .color(ColorValue(red: 1, green: 0.5, blue: 0, alpha: 0.4))])
        #expect(close([orange["hue"], orange["saturation"], orange["lightness"], orange["alpha"]].map { $0?.numberValue ?? .nan },
                      [1.0 / 12, 1, 0.5, 0.4]))
        let pink = outputs("origamiColorToHSL", ["color": .color(ColorValue(red: 1, green: 0, blue: 0.5))])
        #expect(close([pink["hue"]?.numberValue ?? .nan], [11.0 / 12]))
        let gray = outputs("origamiColorToHSL", ["color": .color(ColorValue(white: 0.3, alpha: 0.2))])
        #expect([gray["hue"], gray["saturation"], gray["lightness"], gray["alpha"]] == [.number(0), .number(0), .number(0.3), .number(0.2)])
    }

    @Test func hexParsesLikeOrigamiAndAnythingElseIsOpaqueBlack() {
        let white: [Double] = [1, 1, 1, 1], black: [Double] = [0, 0, 0, 1]
        for text in ["#FFFFFFFF", "#ffffffff", "#FFFFFF", "#ffffff", "#FFF", "#fff", "FFFFFF", "ffffff", "FFF", "fff"] {
            #expect(components(.color(OrigamiColorMath.color(hex: text))) == white, "\(text)")
        }
        for text in ["#000000", "#000", "000000", "000", "", " ", "#", "#FFFF", "#FFFFF", "#FFFFFG", "blairheuer",
                     "##FFF", " #FFF", "#FFF ", "#FFFFFFF", "#ＦＦＦ", "#FF\u{0}"] {
            #expect(components(.color(OrigamiColorMath.color(hex: text))) == black, "\(text.debugDescription)")
        }
        let opaque = [59, 89, 152, 255].map { Double($0) / 255 }
        let translucent = [0x12, 0x34, 0x56, 0x80].map { Double($0) / 255 }
        #expect(components(.color(OrigamiColorMath.color(hex: "3b5998"))) == opaque)
        #expect(components(.color(OrigamiColorMath.color(hex: "#e0e8"))) == black)
        #expect(components(.color(OrigamiColorMath.color(hex: "#12345680"))) == translucent)
        #expect(components(outputs("origamiHexColor", [:])["color"]) == white)
    }

    @Test func colorToHexClampsRoundsHalfUpAndDropsAlpha() {
        func hex(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> Value? {
            outputs("origamiColorToHex", ["color": .color(ColorValue(red: r, green: g, blue: b, alpha: a))])["hex"]
        }
        #expect(hex(1, 1, 1) == .text("#FFFFFF"))
        #expect(hex(0, 0, 0) == .text("#000000"))
        #expect(hex(0.231, 0.349, 0.596) == .text("#3B5998"))
        #expect(hex(1.1, 1000, 1.0000001) == .text("#FFFFFF"))
        #expect(hex(-0.1, -1000, -0.0) == .text("#000000"))
        #expect(hex(0.5, 0.1, 0.3, 0.2) == .text("#801A4D"))
        #expect(outputs("origamiColorToHex", [:])["hex"] == .text("#000000"))
    }

    @Test func displayP3BuildsTheImportersColorsAndSplitsBackToTheSameComponents() throws {
        let p3 = Value.text(OrigamiColorSpace.displayP3.rawValue)
        let built = try #require(outputs("origamiRGBColor", ["red": .number(0.2), "green": .number(0.4), "blue": .number(0.6), "colorSpace": p3])["color"])
        // In gamut, exactly what the importer makes of the same literal color.
        let source = try #require(CGColorSpace(name: CGColorSpace.displayP3)), target = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let expected = try #require(CGColor(colorSpace: source, components: [0.2, 0.4, 0.6, 1])?
            .converted(to: target, intent: .relativeColorimetric, options: nil)?.components)
        #expect(components(built) == [Double(expected[0]), Double(expected[1]), Double(expected[2]), 1])
        // Gray is the same in both spaces.
        #expect(components(outputs("origamiHSLColor", ["saturation": .number(0), "colorSpace": p3])["color"]) == [0.5, 0.5, 0.5, 1])

        var graph = Graph()
        let color = graph.add(PatchNode(kind: "origamiRGBColor", inputs: ["red": .number(1), "colorSpace": p3]))
        let split = graph.add(PatchNode(kind: "origamiColorToRGB", inputs: ["colorSpace": p3]))
        let hex = graph.add(PatchNode(kind: "origamiColorToHex", inputs: ["colorSpace": p3]))
        graph.connect(from: .init(node: color, port: "color"), to: .init(node: split, port: "color"))
        graph.connect(from: .init(node: color, port: "color"), to: .init(node: hex, port: "color"))
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        // P3 red lies outside sRGB: the Tango color keeps it, and splitting recovers it.
        let wide = components(runtime.outputValue(.init(node: color, port: "color")))
        #expect(wide[0] > 1 && wide[1] < 0 && wide[2] < 0)
        #expect(["red", "green", "blue", "alpha"].map { runtime.outputValue(.init(node: split, port: $0)) }
                == [.number(1), .number(0), .number(0), .number(1)])
        #expect(runtime.outputValue(.init(node: hex, port: "hex")) == .text("#FF0000"))

        // Editing the builder while it runs flows through the cables; 0.5, 0.1 and 0.3 sit on
        // hex rounding boundaries, which single-precision noise would tip the wrong way.
        let builder = try #require(document.graph.nodes.firstIndex { $0.id == color })
        document.graph.nodes[builder].inputs = ["red": .number(0.5), "green": .number(0.1), "blue": .number(0.3), "alpha": .number(0.2), "colorSpace": p3]
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(["red", "green", "blue", "alpha"].map { runtime.outputValue(.init(node: split, port: $0)) }
                == [.number(0.5), .number(0.1), .number(0.3), .number(0.2)])
        #expect(runtime.outputValue(.init(node: hex, port: "hex")) == .text("#801A4D"))

        // These reds all convert to the same Float. The splitter must still reevaluate.
        for (red, expected) in [(0.49999999, "#7F1A4D"), (0.5.nextUp, "#801A4D"), (0.5.nextDown, "#7F1A4D")] {
            document.graph.nodes[builder].inputs["red"] = .number(red)
            runtime.update(document: document)
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValue(.init(node: split, port: "red")) == .number(red))
            #expect(runtime.outputValue(.init(node: hex, port: "hex")) == .text(expected))
        }
    }

    @Test func displayP3KeepsSourcePrecisionUntilAnRGBEdit() throws {
        let p3 = OrigamiColorSpace.displayP3
        var source = ColorValue(red: 0.49999999, green: 0.1234567890123456, blue: 0.9876543210987654, alpha: 0.375)
        let original = p3.color(fromSource: source)
        var edited = original
        edited.alpha = 0.8123456789012345
        source.alpha = edited.alpha
        #expect(p3.sourceComponents(of: edited) == source)
        #expect(Set([edited, p3.color(fromSource: source), original]).count == 2)

        let sRGB = try #require(CGColorSpace(name: CGColorSpace.extendedSRGB))
        let display = try #require(CGColorSpace(name: CGColorSpace.extendedDisplayP3))
        for key in [\ColorValue.red, \ColorValue.green, \ColorValue.blue] {
            var changed = edited
            changed[keyPath: key] = 0.3123456789
            let native = ColorValue(red: changed.red, green: changed.green, blue: changed.blue, alpha: changed.alpha)
            #expect(changed == native)
            let rgb = try #require(CGColor(colorSpace: sRGB, components: [native.red, native.green, native.blue, 1])?
                .converted(to: display, intent: .relativeColorimetric, options: nil)?.components)
            let expected = ColorValue(red: rgb[0], green: rgb[1], blue: rgb[2], alpha: native.alpha)
            #expect(p3.sourceComponents(of: changed) == expected)
            #expect(p3.sourceComponents(of: native) == expected)
        }
        #expect(p3.sourceComponents(of: edited) == source)
    }

    @Test func sRGBIsTheDefaultAndConvertsNothing() {
        let color = ColorValue(red: 1.2, green: -0.1, blue: 0.3, alpha: 0.5)
        #expect(OrigamiColorSpace(nil) == .sRGB)
        #expect(OrigamiColorSpace(.text("Adobe RGB")) == .sRGB)
        #expect(OrigamiColorSpace.sRGB.color(fromSource: color) == color)
        #expect(OrigamiColorSpace.sRGB.sourceComponents(of: color) == color)
        let split = outputs("origamiColorToRGB", ["color": .color(color)])
        #expect([split["red"], split["green"], split["blue"], split["alpha"]] == [.number(1.2), .number(-0.1), .number(0.3), .number(0.5)])
    }
}
