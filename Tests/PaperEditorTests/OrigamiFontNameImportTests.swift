import CoreText
import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// An Origami Text Layer's or Text Input's Font Name (LayerPorts::FontName) is a font value:
/// a face name, or a variable font's map of its "name" and its axes. Stored or cabled, the
/// text takes the name (`fontNameFromValue`) as Tango's family, weight and italic.
@MainActor
@Suite struct OrigamiFontNameImportTests {
    @Test func storedFontValuesSetEachFaceAndSurviveReopening() throws {
        let imported = try OrigamiImport.load(Self.fixture(), sourceProfile: .sRGB)
        #expect(!imported.warnings.contains { $0.contains("Font Name") || $0.contains("unsupported") || $0.contains("omitted") },
                "\(imported.warnings)")
        let package = try DocumentPackage(fileWrapper: DocumentPackage(document: imported.package.document, assets: [:]).fileWrapper())
        let document = try PaperModel.Document.decode(from: package.document.encoded())
        func face(_ name: String) throws -> [Value] {
            let layer = try #require(document.screen.flattened.first { $0.name == name }, "\(name)")
            return [layer.value(.fontFamily), layer.value(.fontWeight), layer.value(.italic)]
        }
        // A variable font takes its name's face; its wght axis is not a weight.
        #expect(try face("Variable") == [.text("Helvetica Neue"), .number(700), .bool(true)])
        let store = DocumentStore(package: package)
        let toolbox = AssistantToolbox(store: store)
        let variable = try #require(document.screen.flattened.first { $0.name == "Variable" })
        let source = try #require(toolbox.describe(variable, in: document)["origami_text"] as? [String: Any])
        let descriptor = try #require(source["font"] as? [String: Any])
        #expect(descriptor["name"] as? String == "HelveticaNeue-BoldItalic")
        #expect(descriptor["wght"] as? Int == 700)
        let patches = try #require(toolbox.describe()["patches"] as? [[String: Any]])
        let measure = try #require(patches.first { $0["kind"] as? String == "origamiTextSize" })
        let measuredSource = try #require(measure["origami_text"] as? [String: Any])
        #expect((measuredSource["font"] as? [String: Any])?["wdth"] as? Int == 95)
        // A face name kept as an UNSTRUCTURED string, and a Text Input's variable font.
        #expect(try face("Plain") == [.text("Georgia"), .number(400), .bool(true)])
        #expect(try face("Field") == [.text("Avenir"), .number(800), .bool(false)])
        #expect(document.screen.flattened.first { $0.name == "Field" }?.kind == .textField)
        // Without a name, or without a value at all, the face is the system's.
        #expect(try face("Unnamed") == [.text(""), .number(400), .bool(false)])
        #expect(try face("Undefined") == [.text(""), .number(400), .bool(false)])
        // A STRING stored on the same port reads as before.
        #expect(try face("Cabled") == [.text(""), .number(400), .bool(false)])
    }

    @Test func aCabledFontDrivesTheTextItsRangesAndTextSizeAfterReopeningAndEditing() throws {
        let imported = try OrigamiImport.load(Self.fixture(), sourceProfile: .sRGB)
        var document = imported.package.document
        let graph = document.graph
        let faces = graph.nodes.filter { $0.kind == "origamiFontFace" }
        // One Font Face serves every cable from the same output.
        #expect(faces.count == 1)
        let face = try #require(faces.first)
        let holder = try #require(graph.nodes.first { $0.kind == "origamiJSONValue" })
        let measure = try #require(graph.nodes.first { $0.kind == "origamiTextSize" })
        let label = try #require(document.screen.flattened.first { $0.name == "Cabled" })
        let view = try #require(graph.nodes.first { $0.layerID == label.id })
        #expect(holder.inputs["value"] == .object(["name": .text("HelveticaNeue-Bold"), "wght": .number(650)]))
        #expect(graph.connection(into: .init(node: face.id, port: "font"))?.from == PortRef(node: holder.id, port: "value"))
        for (output, property) in [("family", LayerProperty.fontFamily), ("weight", .fontWeight), ("italic", .italic)] {
            #expect(graph.connection(into: .init(node: view.id, port: property.rawValue))?.from == PortRef(node: face.id, port: output))
        }
        #expect(graph.connection(into: .init(node: measure.id, port: "font"))?.from == PortRef(node: face.id, port: "name"))
        // The whole-text range its Background makes takes the text's face, not the stored one.
        let styles = label.value(.textStyles).arrayValue
        #expect(styles.count == 1 && styles.first?.arrayValue[2] == OrigamiTextLayout.inheritedFace)

        func check(_ document: PaperModel.Document, name: String, family: String, weight: Double, italic: Bool) throws {
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let live = try #require(Self.find(label.id, in: runtime.resolved))
            #expect(live.value(.fontFamily) == .text(family))
            #expect(live.value(.fontWeight) == .number(weight))
            #expect(live.value(.italic) == .bool(italic))
            let size = runtime.outputValue(.init(node: measure.id, port: "size"))
            #expect(size == .size(OrigamiTextSize.measure("Hello", fontName: name, fontSize: 24, characterSpacing: -10000,
                                                          lineHeight: 0, paragraphSpacing: 0, box: Size2(width: 0, height: 0))))
            // The range is drawn in the face the cable gives, at the range's size.
            let font = FontBook.font(family: family, size: 20, weight: weight, italic: italic)
            let layout = OrigamiTextLayout("Cabled", styles: live.value(.textStyles).arrayValue, font: font, family: family)
            let drawn = layout.string.attribute(NSAttributedString.Key(kCTFontAttributeName as String), at: 0, effectiveRange: nil)
            let expected = CTFontCopyPostScriptName(font) as String
            #expect(CTFontCopyPostScriptName(drawn as! CTFont) as String == expected)
        }
        try check(document, name: "HelveticaNeue-Bold", family: "Helvetica Neue", weight: 700, italic: false)

        let package = try DocumentPackage(fileWrapper: DocumentPackage(document: document, assets: [:]).fileWrapper())
        document = try PaperModel.Document.decode(from: package.document.encoded())
        try check(document, name: "HelveticaNeue-Bold", family: "Helvetica Neue", weight: 700, italic: false)

        // Edited after reopening: another variable font, then a face name on its own.
        document.graph.update(holder.id) { $0.inputs["value"] = .object(["name": .text("Georgia-BoldItalic"), "wght": .number(300)]) }
        try check(document, name: "Georgia-BoldItalic", family: "Georgia", weight: 700, italic: true)
        document.graph.update(holder.id) { $0.inputs["value"] = .text("Avenir-LightOblique") }
        try check(document, name: "Avenir-LightOblique", family: "Avenir", weight: 300, italic: true)
        // A map without a name, and a point, which Origami keeps as a map, name no face.
        document.graph.update(holder.id) { $0.inputs["value"] = .object(["wght": .number(900)]) }
        try check(document, name: "", family: "", weight: 400, italic: false)
        document.graph.update(holder.id) { $0.inputs["value"] = .point(Point2(x: 1, y: 2)) }
        try check(document, name: "", family: "", weight: 400, italic: false)
    }

    @Test func styleBuilderKeepsStoredAndLiveDescriptorsOnTheDrawnRangesAfterReopening() throws {
        let imported = try OrigamiImport.load(Self.fixture(), sourceProfile: .sRGB)
        let package = try DocumentPackage(fileWrapper: imported.package.fileWrapper())
        var document = try PaperModel.Document.decode(from: package.document.encoded())
        let label = try #require(document.screen.flattened.first { $0.name == "Plain" })
        let holder = try #require(document.graph.nodes.first { $0.kind == "origamiJSONValue" })
        let stored = Value.object(["name": .text("Georgia-Italic"), "wdth": .number(85)])

        func check(_ font: Value, name: String, family: String, weight: Double) throws {
            document.graph.update(holder.id) { $0.inputs["value"] = font }
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let live = try #require(Self.find(label.id, in: runtime.resolved))
            let styles = live.value(.textStyles).arrayValue
            try #require(styles.count == 2)
            let first = styles[0].arrayValue, second = styles[1].arrayValue
            try #require(first.count == 12 && second.count >= 11)
            #expect(first[2] == .text("Georgia-Italic"))
            #expect(first[11] == .object(["font": stored]))
            #expect(second[2] == .text(name))
            if case .object = font {
                #expect(second.last == .object(["font": font]))
            } else {
                #expect(second.count == 11)
            }
            let base = FontBook.font(family: "", size: 20, weight: 400)
            let layout = OrigamiTextLayout("Plain", styles: styles, font: base, family: "")
            let key = NSAttributedString.Key(kCTFontAttributeName as String)
            let drawn = layout.string.attribute(key, at: 2, effectiveRange: nil) as! CTFont
            let expected = FontBook.font(family: family, size: 20, weight: weight)
            #expect(CTFontCopyPostScriptName(drawn) as String == CTFontCopyPostScriptName(expected) as String)
        }

        for axis in [250.0, 850.0] {
            try check(.object(["name": .text("HelveticaNeue-Bold"), "axes": .object(["wght": .number(axis)])]),
                      name: "HelveticaNeue-Bold", family: "Helvetica Neue", weight: 700)
        }
        try check(.text("Avenir-Light"), name: "Avenir-Light", family: "Avenir", weight: 300)
    }

    @Test func fontValuesReadAsOrigamiReadsThem() {
        #expect(OrigamiTextFace.name(from: .object(["name": .text("Nunito"), "wght": .number(700)])) == "Nunito")
        #expect(OrigamiTextFace.name(from: .text("HelveticaNeue-Light")) == "HelveticaNeue-Light")
        #expect(OrigamiTextFace.name(from: .object(["wdth": .number(100)])) == "")
        #expect(OrigamiTextFace.name(from: .color(.black)) == "")
        #expect(OrigamiTextFace.name(from: OrigamiJSON.undefined) == "")
    }

    private static func find(_ id: LayerID, in node: ResolvedLayer) -> ResolvedLayer? {
        if node.id == id { return node }
        for child in node.children {
            if let found = find(id, in: child) { return found }
        }
        return nil
    }

    private enum Entry { case text(String), float(Double) }
    private enum Literal {
        case float(Double), text(String), vec2(Double, Double), color(Double, Double, Double, Double)
        /// An UNSTRUCTURED map, a variable font.
        case font([(String, Entry)])
        /// An UNSTRUCTURED string, a face name.
        case face(String)
        /// An UNSTRUCTURED value without its value: UNDEFINED.
        case undefined
    }

    /// Text Layers (7002) with a variable font, a face name and two malformed fonts, a Text
    /// Input (7010), and a text whose Font Name a JSON Value cables, as it does a Text Size's.
    private static func fixture() -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file()
        let graph = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), graph)
        let hierarchy = b.table(3, [1])
        b.link(b.slot(graph, 3), hierarchy)
        let order: [UInt64] = [1, 2, 3, 4, 5, 6]
        let children = b.vector(order.count)
        b.link(b.slot(hierarchy, 1), children)
        for (index, id) in order.enumerated() {
            let entry = b.table(3, [0])
            b.link(children + 4 + index * 4, entry)
            b.number(b.slot(entry, 0), id, 8)
        }
        let patches = b.vector(11)
        b.link(b.slot(graph, 9), patches)

        func literal(_ value: Literal) -> Int {
            switch value {
            case let .float(number):
                return OrigamiFixture.numberValue(&b, number)
            case let .text(text):
                let table = b.table(9, [0, 8])
                b.number(b.slot(table, 0), 11, 1)
                let string = b.string(text)
                b.link(b.slot(table, 8), string)
                return table
            case let .vec2(x, y):
                let table = b.table(4, [0, 2])
                b.number(b.slot(table, 0), 1, 1)
                b.number(b.slot(table, 2), x.bitPattern, 8)
                b.number(b.slot(table, 3), y.bitPattern, 8)
                return table
            case let .color(red, green, blue, alpha):
                let table = b.table(8, [0, 4])
                b.number(b.slot(table, 0), 30, 1)
                for (offset, component) in [red, green, blue, alpha].enumerated() {
                    b.number(b.slot(table, 4) + offset * 8, component.bitPattern, 8)
                }
                return table
            case .undefined:
                let table = b.table(11, [0])
                b.number(b.slot(table, 0), 13, 1)
                return table
            case let .face(name):
                let table = b.table(11, [0, 10])
                b.number(b.slot(table, 0), 13, 1)
                let item = b.table(6, [0, 5])
                b.number(b.slot(item, 0), 6, 1)
                b.link(b.slot(table, 10), item)
                let string = b.string(name)
                b.link(b.slot(item, 5), string)
                return table
            case let .font(entries):
                let table = b.table(11, [0, 10])
                b.number(b.slot(table, 0), 13, 1)
                let map = b.table(2, [0, 1])
                b.number(b.slot(map, 0), 1, 1)
                b.link(b.slot(table, 10), map)
                let list = b.vector(entries.count)
                b.link(b.slot(map, 1), list)
                for (index, (key, value)) in entries.enumerated() {
                    let entry = b.table(2, [0, 1])
                    b.link(list + 4 * (index + 1), entry)
                    let name = b.string(key)
                    b.link(b.slot(entry, 0), name)
                    let item: Int
                    switch value {
                    case let .text(text):
                        item = b.table(6, [0, 5])
                        b.number(b.slot(item, 0), 6, 1)
                        let string = b.string(text)
                        b.link(b.slot(item, 5), string)
                    case let .float(number):
                        item = b.table(4, [0, 3])
                        b.number(b.slot(item, 0), 3, 1)
                        b.number(b.slot(item, 3), number.bitPattern, 8)
                    }
                    b.link(b.slot(entry, 1), item)
                }
                return table
            }
        }
        typealias Spec = (id: UInt64, tag: UInt64, name: String, type: UInt64, subtype: UInt64, value: Literal?)
        func patch(_ id: UInt64, _ builtin: UInt64, _ name: String, _ inputs: [Spec], _ outputs: [Spec]) {
            let node = b.table(7, [0, 1, 4, 5, 6])
            b.link(patches + Int(id) * 4, node)
            b.number(b.slot(node, 0), id, 8)
            b.number(b.slot(node, 1), builtin, 2)
            let label = b.string(name)
            b.link(b.slot(node, 4), label)
            for (side, ports) in [(5, inputs), (6, outputs)] {
                let list = b.vector(ports.count)
                b.link(b.slot(node, side), list)
                for (index, spec) in ports.enumerated() {
                    let port = b.table(5, spec.value == nil ? [0, 1, 2, 3] : [0, 1, 2, 3, 4])
                    b.link(list + 4 * (index + 1), port)
                    b.number(b.slot(port, 0), spec.id, 8)
                    b.number(b.slot(port, 1), spec.tag, 8)
                    let title = b.string(spec.name)
                    b.link(b.slot(port, 2), title)
                    let info = OrigamiFixture.typeInfo(&b, type: spec.type, subtype: spec.subtype)
                    b.link(b.slot(port, 3), info)
                    if let value = spec.value {
                        let stored = literal(value)
                        b.link(b.slot(port, 4), stored)
                    }
                }
            }
        }
        func text(_ id: UInt64, _ builtin: UInt64, _ name: String, font: Literal, extra: [Spec] = []) {
            let ports: [Spec] = [
                (id * 10 + 1, 12, "Text", 11, 0, .text(name)),
                (id * 10 + 2, 16, id == 1 || id == 6 ? "" : "Font Name", 13, 3, font),
                (id * 10 + 3, 17, "Font Size", 0, 0, .float(20)),
            ]
            patch(id, builtin, name, ports + extra, [])
        }
        text(1, 7002, "Variable", font: .font([("name", .text("HelveticaNeue-BoldItalic")), ("wght", .float(700))]))
        text(2, 7002, "Plain", font: .face("Georgia-Italic"), extra: [(24, 189, "Style Override", 18, 0, nil)])
        text(3, 7010, "Field", font: .font([("wdth", .float(90)), ("name", .text("Avenir-Heavy"))]))
        text(4, 7002, "Unnamed", font: .font([("wght", .float(300))]))
        text(5, 7002, "Undefined", font: .undefined)
        text(6, 7002, "Cabled", font: .text("System-Regular"),
             extra: [(64, 6, "Background Color", 30, 0, .color(1, 1, 0, 1))])
        patch(7, 4001, "Face", [(71, 1, "", 13, 3, .font([("name", .text("HelveticaNeue-Bold")), ("wght", .float(650))]))],
              [(72, 2, "", 13, 3, nil)])
        patch(8, 7200, "Measure", [
            (81, 3, "Box Size", 1, 2, .vec2(0, 0)),
            (82, 5, "Text", 11, 0, .text("Hello")),
            (83, 1, "Font Name", 13, 3, .font([("name", .text("System-Regular")), ("wdth", .float(95))])),
            (84, 2, "Font Size", 0, 0, .float(24)),
        ], [(85, 101, "Size", 1, 2, nil)])
        func style(_ id: UInt64, start: Double, font: Literal) {
            patch(id, 7206, "Text Style", [
                (id * 10 + 3, 16, "Face", 13, 3, font),
                (id * 10 + 1, 1100, "Offset", 6, 0, .float(start)),
                (id * 10 + 4, 17, "Points", 0, 0, .float(20)),
                (id * 10 + 2, 1101, "Count", 6, 0, .float(2)),
            ], [(id * 10 + 5, 1200, "Style", 18, 0, nil)])
        }
        style(9, start: 0, font: .font([("name", .text("Georgia-Italic")), ("wdth", .float(85))]))
        style(10, start: 2, font: .face("System-Regular"))
        patch(11, 7207, "Text Style Builder", [(111, 0, "", 18, 0, nil), (112, 0, "", 18, 0, nil)],
              [(113, 1200, "Style", 18, 0, nil)])
        let cables = b.vector(6)
        b.link(b.slot(graph, 10), cables)
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (7, 72), to: (6, 62))
        OrigamiFixture.cable(&b, vector: cables, index: 1, from: (7, 72), to: (8, 83))
        OrigamiFixture.cable(&b, vector: cables, index: 2, from: (7, 72), to: (10, 103))
        OrigamiFixture.cable(&b, vector: cables, index: 3, from: (9, 95), to: (11, 111))
        OrigamiFixture.cable(&b, vector: cables, index: 4, from: (10, 105), to: (11, 112))
        OrigamiFixture.cable(&b, vector: cables, index: 5, from: (11, 113), to: (2, 24))
        return b.data
    }
}
