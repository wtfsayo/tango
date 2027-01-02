import AppKit
import CoreText
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// An Origami Text Layer's own Character Spacing, Line Height, Paragraph Spacing and
/// Transform (ports 180, 181, 182 and 186): stored or cabled as the imported text's own
/// properties, the whole text's under its Text Attributes ranges, as DTTextBuilder sets it.
@MainActor
@Suite struct OrigamiTextTypographyTests {
    private typealias Port = OrigamiGraph.SourcePort

    private static let auto = OrigamiTextSize.autoCharacterSpacing

    /// A Text Layer with ids 11…16 for Text, Font Size and the four typography ports.
    private static func text(_ words: String, spacing: Double = OrigamiTextSize.autoCharacterSpacing,
                             lineHeight: Double = 0, paragraph: Double = 0,
                             transform: Double = 0, extra: [Port] = []) -> OrigamiGraph.SourcePatch {
        .init(builtin: 7002, prototype: "builtin.layer.text", name: "Label", inputs: [
            Port(id: 11, name: "Text", defaultValue: .text(words), tag: 12),
            Port(id: 12, name: "Font Size", defaultValue: .number(20), type: 0, tag: 17),
            Port(id: 13, name: "Character Spacing", defaultValue: .number(spacing), type: 0, tag: 180),
            Port(id: 14, name: "Line Height", defaultValue: .number(lineHeight), type: 0, tag: 181),
            Port(id: 15, name: "Paragraph Spacing", defaultValue: .number(paragraph), type: 0, tag: 182),
            Port(id: 16, name: "Transform", defaultValue: .number(transform), type: 6, subtype: 2, tag: 186),
        ] + extra, outputs: [])
    }

    private static func value(_ id: UInt64, _ number: Double) -> OrigamiGraph.SourcePatch {
        .init(builtin: 4001, prototype: "builtin.value", name: "Value \(id)",
              inputs: [Port(id: id * 10 + 1, name: "Value", defaultValue: .number(number), type: 0)],
              outputs: [Port(id: id * 10 + 2, name: "Value", type: 0)])
    }

    private func imported(_ patches: [UInt64: OrigamiGraph.SourcePatch], data: Data = Data(),
                          connections: [(UInt64, UInt64, UInt64, UInt64)] = []) throws -> OrigamiGraph {
        var graph = OrigamiGraph(data: data, assets: [:])
        graph.patches = patches
        graph.patchOrder = patches.keys.sorted()
        graph.connections = connections
        try graph.createNodes()
        return graph
    }

    /// Saved and opened again, with the label sizing itself to its text.
    private func reopened(_ label: Layer) throws -> Layer {
        var label = label
        label.set(.widthMode, .text("Auto"))
        label.set(.heightMode, .text("Auto"))
        let document = Document(screen: Layer(kind: .screen, children: [label]))
        return try Document.decode(from: document.encoded()).screen.children[0]
    }

    private func size(_ label: Layer) -> Size2 {
        ResolvedLayer(Layer(kind: .screen, children: [label])).laidOut().children[0].size
    }

    @Test func storedTypographyIsTheTextsOwnAndSetsItsSizeAfterReopening() throws {
        let graph = try imported([1: Self.text("ab\ncd", spacing: 2, lineHeight: 40, paragraph: 10, transform: 1)])
        let layer = try #require(graph.layers[1])
        #expect(layer.value(.characterSpacing) == .number(2))
        #expect(layer.value(.lineHeight) == .number(40))
        #expect(layer.value(.paragraphSpacing) == .number(10))
        #expect(layer.value(.textTransform) == .number(1))
        // Not also a whole-text range, which would apply it twice and pin it.
        #expect(layer.properties[.textStyles] == nil)
        #expect(!graph.warnings.contains { $0.contains("was not imported") }, "\(graph.warnings)")

        let label = try reopened(layer)
        #expect(label.value(.characterSpacing) == .number(2) && label.value(.textTransform) == .number(1))
        // Editable on the imported text; native text does not set itself with them.
        #expect(label.applicable.contains(.lineHeight) && label.applicable.contains(.textTransform))
        #expect(!Layer(kind: .text).applicable.contains(.lineHeight))
        let full = size(label)
        func without(_ property: LayerProperty) -> Size2 {
            var edited = label
            edited.properties[property] = nil
            return size(edited)
        }
        // Paragraph Spacing is the space after the first line break, and nothing else.
        #expect(abs(full.height - without(.paragraphSpacing).height - 10) < 0.5)
        #expect(full.width == without(.paragraphSpacing).width)
        // Two 40-point lines are taller than two auto ones of a 20-point face.
        #expect(full.height > without(.lineHeight).height)
        #expect(full.width > without(.characterSpacing).width)
        // Uppercase letters are wider than these lowercase ones.
        #expect(full.width > without(.textTransform).width)
    }

    /// Auto and zero stay unstored, but for Transform: stored as none, it tells this text's
    /// ranges from those of text imported before it was kept.
    @Test func autoAndZeroStayUnstoredButTransformIsAlwaysKept() throws {
        let layer = try #require(try imported([1: Self.text("ab")]).layers[1])
        for property: LayerProperty in [.characterSpacing, .lineHeight, .paragraphSpacing] {
            #expect(layer.properties[property] == nil, "\(property)")
        }
        #expect(layer.value(.characterSpacing) == .number(Self.auto))
        #expect(layer.properties[.textTransform] == .number(0))
        #expect(try reopened(layer).properties[.textTransform] == .number(0))
    }

    /// Text imported and saved before the layer kept its own Transform has none, and its
    /// ranges' Transforms still show; an imported text's own Transform replaces them.
    @Test func textSavedBeforeKeepsItsRangeTransforms() throws {
        var saved = Layer(kind: .text, properties: [
            .text: .text("abcdef"), .fontSize: .number(20),
            .textStyles: .array([Self.range(0, 6, spacing: .number(Self.auto), transform: 1)]),
        ])
        saved.origamiTransform = true
        let legacy = try reopened(saved)
        #expect(legacy.properties[.textTransform] == nil)
        func drawn(_ layer: Layer) -> String {
            let node = ResolvedLayer(layer)
            return OrigamiTextLayout(
                layer.value(.text).textValue, styles: layer.value(.textStyles).arrayValue,
                font: FontBook.font(family: "", size: 20, weight: 400), family: "",
                typography: OrigamiTextLayout.Typography(node)
            ).string.string
        }
        #expect(drawn(legacy) == "ABCDEF")
        var current = legacy
        current.set(.textTransform, .number(0))
        #expect(drawn(current) == "abcdef")
        // Layout sets the same text: the uppercase letters are wider.
        #expect(size(legacy).width > size(current).width)
    }

    @Test func cablesDriveTheTypographyLiveAfterReopening() throws {
        let graph = try imported([
            1: Self.text("abcd", spacing: 1), 2: Self.value(2, 6), 3: Self.value(3, 1), 4: Self.value(4, 30), 5: Self.value(5, 8),
        ], connections: [(2, 22, 1, 13), (3, 32, 1, 16), (4, 42, 1, 14), (5, 52, 1, 15)])
        let ports = try #require(graph.ports[1])
        #expect(ports[13] == "characterSpacing" && ports[14] == "lineHeight")
        #expect(ports[15] == "paragraphSpacing" && ports[16] == "textTransform")

        let label = try reopened(try #require(graph.layers[1]))
        let view = try #require(graph.nodes[1])
        var nodes = [view]
        var cables: [Connection] = []
        for (id, target): (UInt64, UInt64) in [(2, 13), (3, 16), (4, 14), (5, 15)] {
            let node = try #require(graph.nodes[id])
            nodes.append(node)
            let from = try #require(graph.ports[id]?[id * 10 + 2])
            let input = try #require(ports[target])
            cables.append(Connection(from: PortRef(node: node.id, port: from), to: PortRef(node: view.id, port: input)))
        }
        let document = Document(screen: Layer(kind: .screen, children: [label]), graph: Graph(nodes: nodes, connections: cables))
        let runtime = Runtime(document: try Document.decode(from: document.encoded()))
        runtime.advance(seconds: 0.1)
        let live = try #require(runtime.resolved.children.first { $0.id == label.id })
        #expect(live.value(.characterSpacing) == .number(6))
        #expect(live.value(.textTransform) == .number(1))
        #expect(live.value(.lineHeight) == .number(30))
        #expect(live.value(.paragraphSpacing) == .number(8))
        // Wider than the stored spacing of 1 and the lowercase letters it was saved with.
        #expect(live.size.width > size(label).width)
        #expect(live.size.height == size({ var cabled = label; cabled.set(.lineHeight, .number(30)); return cabled }()).height)
    }

    /// A non-text layer's typography ports are not drawn, so they stay unconnected.
    @Test func anotherLayersTypographyPortsAreNotMapped() throws {
        let graph = try imported([
            1: .init(builtin: 7000, prototype: "builtin.layer.layer", name: "Box",
                     inputs: [Port(id: 13, name: "Character Spacing", defaultValue: .number(3), type: 0, tag: 180)], outputs: []),
            2: Self.value(2, 6),
        ], connections: [(2, 22, 1, 13)])
        #expect(graph.ports[1]?[13] == nil)
        #expect(graph.layers[1]?.properties[.characterSpacing] == nil)
    }

    // MARK: Text Attributes ranges

    /// A Text Attributes value (type 18) of `length` characters, each range `(start, length,
    /// spacing)`, where a nil spacing leaves the range without its own.
    private static func attributes(length: UInt64, _ runs: [(UInt64, UInt64, Double?)],
                                   styled: Bool = false) -> (data: Data, table: Int) {
        var b = OrigamiFixture.Builder()
        let formatted = b.table(14, [0, 13])
        b.number(b.slot(formatted, 0), 18, 1)
        let attributes = b.table(2, [0, 1])
        b.link(b.slot(formatted, 13), attributes)
        b.number(b.slot(attributes, 0), length, 8)
        let vector = b.vector(runs.count)
        b.link(b.slot(attributes, 1), vector)
        for (index, (start, count, spacing)) in runs.enumerated() {
            let run = b.table(19, (spacing == nil ? [0] : [0, 7]) + (styled ? [13, 14, 18] : []))
            if styled {
                let text = b.string("body"), color = b.string("accent")
                b.link(b.slot(run, 13), text)
                b.link(b.slot(run, 14), color)
                let map = b.table(2, [0, 1])
                b.link(b.slot(run, 18), map)
                b.number(b.slot(map, 0), 1, 1)
                let vector = b.vector(1)
                b.link(b.slot(map, 1), vector)
                let entry = b.table(2, [0, 1])
                b.link(vector + 4, entry)
                let key = b.string("wght")
                b.link(b.slot(entry, 0), key)
                let axis = b.table(4, [0, 3])
                b.link(b.slot(entry, 1), axis)
                b.number(b.slot(axis, 0), 3, 1)
                b.number(b.slot(axis, 3), 555.5.bitPattern, 8)
            }
            b.link(vector + 4 * (index + 1), run)
            let range = b.table(2, [0, 1])
            b.link(b.slot(run, 0), range)
            b.number(b.slot(range, 0), start, 8)
            b.number(b.slot(range, 1), count, 8)
            if let spacing {
                let optional = b.table(2, [0, 1])
                b.link(b.slot(run, 7), optional)
                b.number(b.slot(optional, 0), 1, 1)
                b.number(b.slot(optional, 1), spacing.bitPattern, 8)
            }
        }
        return (b.data, formatted)
    }

    @Test func originalStylesSurviveReopeningWithoutPinningTheLabelOrDroppingRunSpacing() throws {
        let references = Value.object(["textStyle": .text("body"), "colorStyle": .text("accent"),
                                        "font": .object(["wght": .number(555.5)])])
        for length: UInt64 in [2, 6] {
            let value = Self.attributes(length: 6, [(0, length, 3)], styled: true)
            let ranges = Port(id: 17, name: "Text Attributes", defaultTable: value.table, type: 18, tag: 188)
            let graph = try imported([1: Self.text("abcdef", extra: [ranges])], data: value.data)
            let label = try #require(graph.layers[1])
            let node = try #require(graph.nodes[1])
            let document = Document(screen: Layer(kind: .screen, children: [label]), graph: Graph(nodes: [node]))
            let saved = try Document.decode(from: document.encoded())
            let layer = try #require(saved.layer(label.id))
            let styles = layer.value(.textStyles).arrayValue
            if length == 6 {
                #expect(styles.isEmpty)
                #expect(saved.graph.viewNode(layer: label.id)?.origamiTextSource?["style"] == references)
                #expect(layer.value(.characterSpacing) == .number(3))
            } else {
                let run = try #require(styles.first)
                #expect(run.arrayValue.last == references)
                let layout = OrigamiTextLayout("abcdef", styles: styles, font: FontBook.font(family: "", size: 20, weight: 400), family: "")
                #expect((layout.string.attribute(.kern, at: 0, effectiveRange: nil) as? NSNumber)?.doubleValue == 3)
                #expect(layout.string.attribute(.kern, at: 2, effectiveRange: nil) == nil)
            }
        }
    }

    @Test func builderKeepsLiteralRangeReferencesAndSpacingAfterReopening() throws {
        let value = Self.attributes(length: 6, [(1, 3, 4)], styled: true)
        let builder = OrigamiGraph.SourcePatch(builtin: 7207, prototype: "builtin.textStyleBuilder", name: "Builder",
            inputs: (1...100).map { Port(id: UInt64($0), name: "", defaultTable: $0 == 100 ? value.table : nil, type: 18) },
            outputs: [Port(id: 101, name: "Style", type: 18, tag: 1200)])
        let graph = try imported([1: builder], data: value.data)
        let node = try #require(graph.nodes[1])
        let document = PaperModel.Document(screen: Layer(kind: .screen), graph: Graph(nodes: [node]))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        let styles = try #require(runtime.outputValue(.init(node: node.id, port: "styles"))).arrayValue
        let run = try #require(styles.first)
        #expect(run.arrayValue.last == .object(["textStyle": .text("body"), "colorStyle": .text("accent"),
                                                "font": .object(["wght": .number(555.5)])]))
        let font = FontBook.font(family: "", size: 20, weight: 400)
        let layout = OrigamiTextLayout("abcdef", styles: styles, font: font, family: "")
        #expect(layout.string.attribute(.kern, at: 0, effectiveRange: nil) == nil)
        #expect((layout.string.attribute(.kern, at: 1, effectiveRange: nil) as? NSNumber)?.doubleValue == 4)
        #expect(layout.string.attribute(.kern, at: 4, effectiveRange: nil) == nil)
    }

    @Test func fractionalStyleControlsAndRenamedFaceSurviveReopening() throws {
        let source = Value.object(["name": .text("Georgia"), "wght": .number(450)])
        let style = PatchNode(kind: "textStyle", inputs: [
            "font": OrigamiTextFace.replacingName(in: source, with: "Georgia-Italic"),
            "start": .number(0.9), "length": .number(1.9), "spacing": .number(3),
            "transform": .number(1.9), "decoration": .number(2.9),
        ])
        let document = PaperModel.Document(screen: Layer(kind: .screen), graph: Graph(nodes: [style]))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        let styles = try #require(runtime.outputValue(.init(node: style.id, port: "style"))).arrayValue
        let run = try #require(styles.first).arrayValue
        #expect(run.last == .object(["font": .object(["name": .text("Georgia-Italic"), "wght": .number(450)])]))
        #expect(run[9] == .number(2))
        let font = FontBook.font(family: "", size: 20, weight: 400)
        let result = TextMeasurer.styledText("abc", styles: styles, font: font)
        #expect(result.string == "Abc")
        #expect((result.attribute(.kern, at: 0, effectiveRange: nil) as? NSNumber)?.doubleValue == 3)
        #expect(result.attribute(.kern, at: 1, effectiveRange: nil) == nil)
    }

    /// Saved and reopened: a range's own spacing (auto included) apart from none of its own.
    private func rangeSpacings(cabled: Bool) throws -> (layer: Layer, spacings: [Value]) {
        let value = Self.attributes(length: 6, [(0, 2, 3), (2, 2, nil), (4, 2, Self.auto)])
        let ranges = Port(id: 17, name: "Text Attributes", defaultTable: value.table, type: 18, tag: 188)
        var patches: [UInt64: OrigamiGraph.SourcePatch] = [1: Self.text("abcdef", spacing: 1, extra: [ranges])]
        if cabled { patches[2] = Self.value(2, 6) }
        let graph = try imported(patches, data: value.data, connections: cabled ? [(2, 22, 1, 13)] : [])
        let layer = try reopened(try #require(graph.layers[1]))
        return (layer, layer.value(.textStyles).arrayValue.map { $0.arrayValue[8] })
    }

    @Test func aRangeKeepsItsOwnSpacingAutoIncludedAndTakesTheLayersOtherwise() throws {
        let (layer, spacings) = try rangeSpacings(cabled: false)
        #expect(layer.value(.characterSpacing) == .number(1))
        #expect(spacings == [.number(3), OrigamiTextLayout.inheritedSpacing, .number(Self.auto)])
    }

    /// A cabled Character Spacing is pushed over every Text Attributes range, over an auto one too.
    @Test func aCabledSpacingIsEveryRangesSpacing() throws {
        let (layer, spacings) = try rangeSpacings(cabled: true)
        #expect(layer.value(.characterSpacing) == .number(1))
        #expect(spacings == Array(repeating: OrigamiTextLayout.inheritedSpacing, count: 3))
    }

    // MARK: Setting the text

    private static func range(_ start: Double, _ length: Double, spacing: Value, transform: Double) -> Value {
        .array([.number(start), .number(length), .text("System-Regular"), .number(20), .color(.black), .color(.clear),
                .color(.black), .number(0), spacing, .number(0), .number(transform)])
    }

    @Test func theLayersTypographyIsEveryRangesAndOnlyRangesWithoutSpacingTakeIts() throws {
        let font = FontBook.font(family: "", size: 20, weight: 400, italic: false)
        let layout = OrigamiTextLayout(
            "ab c\nd", styles: [
                Self.range(0, 1, spacing: .number(5), transform: 2),
                Self.range(1, 1, spacing: OrigamiTextLayout.inheritedSpacing, transform: 0),
                Self.range(2, 1, spacing: .number(Self.auto), transform: 0),
            ],
            font: font, family: "",
            typography: .init(characterSpacing: 2, lineHeight: 30, paragraphSpacing: 4, transform: 1)
        )
        let string = layout.string
        // The layer's Transform is drawn over each range's own.
        #expect(string.string == "AB C\nD")
        func kern(_ index: Int) -> Double? {
            (string.attribute(.kern, at: index, effectiveRange: nil) as? NSNumber)?.doubleValue
        }
        #expect(kern(0) == 5)
        #expect(kern(1) == 2)
        // A range whose own spacing is auto sets none, whatever the layer's.
        #expect(kern(2) == nil)
        #expect(kern(3) == 2)
        for index in [0, 1, 5] {
            let paragraph = try #require(string.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle)
            #expect(paragraph.minimumLineHeight == 30 && paragraph.maximumLineHeight == 30)
            #expect(paragraph.paragraphSpacing == 4)
        }

        // Auto spacing sets no kerning, and native text keeps each range's own Transform.
        let plain = OrigamiTextLayout("ab", styles: [], font: font, family: "")
        #expect(plain.string.attribute(.kern, at: 0, effectiveRange: nil) == nil)
        #expect(TextMeasurer.styledText("ab", styles: [Self.range(0, 1, spacing: .number(Self.auto), transform: 1)], font: font).string == "Ab")
    }
}
