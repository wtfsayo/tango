import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@Suite struct OrigamiDataFileTests {
    private typealias Fixture = OrigamiStructureImportTests
    private static let colors = #"{"Light":{"Blue":{"W":1,"X":0,"Y":0.47843137254901963,"Z":1}},"Dark":{"Blue":{"W":1,"X":0.039215686274509803,"Y":0.51764705882352946,"Z":1}}}"#

    /// A logic-only definition with its own resource and value maps. As in iOS System Colors,
    /// both lookups output JSON; only the group output asks for a legacy color.
    private func archive(_ text: String?, type: UInt64 = 14, stored: Bool = true) -> Data {
        let id: UInt64 = 11_260_383_563_340_257_244
        var b = Fixture.Builder()
        let root = b.file([4, 11])
        let graph = b.table(10, [9])
        b.link(b.slot(root, 4), graph)
        let list = b.vector(1)
        b.link(b.slot(graph, 9), list)
        let instance = b.table(12, [0, 2, 11])
        b.link(list + 4, instance)
        b.number(b.slot(instance, 0), 70, 8)
        b.number(b.slot(instance, 11), 5, 2)
        let name = b.string("ios.iOSSystemColors")
        b.link(b.slot(instance, 2), name)

        func entry(_ owner: Int, _ slot: Int) -> Int {
            let map = b.table(1, [0])
            b.link(b.slot(owner, slot), map)
            let list = b.vector(1)
            b.link(b.slot(map, 0), list)
            let pair = b.table(2, [0, 1])
            b.link(list + 4, pair)
            return pair
        }
        let component = entry(root, 11)
        let key = b.string("ios.iOSSystemColors")
        b.link(b.slot(component, 0), key)
        let definition = b.table(3, stored ? [0, 1, 2] : [0, 2])
        b.link(b.slot(component, 1), definition)
        let resource = entry(definition, 2)
        b.number(b.slot(resource, 0), id, 8)
        let info = b.table(9, [1, 8])
        b.link(b.slot(resource, 1), info)
        b.number(b.slot(info, 1), type, 1)
        let filename = b.string("System Colors.json")
        b.link(b.slot(info, 8), filename)
        if stored {
            let value = entry(definition, 1)
            b.number(b.slot(value, 0), 11, 8)
            let table = Fixture.Literal.dataFile(id).write(&b)
            b.link(b.slot(value, 1), table)
        }
        func lookup(_ patch: UInt64, _ name: String, _ key: String) -> Fixture.SourcePatch {
            .init(id: patch, builtin: 9003, name: name, inputs: [
                .init(id: patch * 10 + 1, tag: 1, type: 13),
                .init(id: patch * 10 + 2, tag: 2, type: 11, literal: .text(key)),
            ], outputs: [.init(id: patch * 10 + 3, tag: 10, type: 13)])
        }
        let body = Fixture.body(&b, [
            .init(id: 1, builtin: 9009, name: "Palette", inputs: [
                .init(id: 11, tag: 10, type: 14, literal: .dataFile(stored ? 0 : id)),
            ], outputs: [.init(id: 12, tag: 100, type: 13)]),
            lookup(2, "Appearance", "Light"), lookup(3, "Swatch", "Blue"),
            .init(id: 4, builtin: 4001, name: "Color", inputs: [.init(id: 41, tag: 1, type: 3, subtype: 4)],
                  outputs: [.init(id: 42, tag: 2, type: 3, subtype: 4)]),
            lookup(5, "Notch", "notch"), lookup(6, "Device", "device"),
            .init(id: 7, builtin: 4001, name: "Width", inputs: [.init(id: 71, tag: 1, type: 16)],
                  outputs: [.init(id: 72, tag: 2, type: 16)]),
            .init(id: 8, builtin: 4001, name: "Model", inputs: [.init(id: 81, tag: 1, type: 11)],
                  outputs: [.init(id: 82, tag: 2, type: 11)]),
        ], cables: [((1, 12), (2, 21)), ((2, 23), (3, 31)), ((3, 33), (4, 41)),
                    ((2, 23), (5, 51)), ((2, 23), (6, 61)), ((5, 53), (7, 71)), ((6, 63), (8, 81))])
        b.link(b.slot(definition, 0), body)
        var files = [("Test.diamond/graph", b.data)]
        if let text { files.append(("Test.diamond/resources/\(id).json", Data(text.utf8))) }
        return OrigamiFixture.zip(files)
    }

    @Test func embeddedLookupsRemainEditable() throws {
        let result = try OrigamiImport.load(archive(Self.colors), sourceProfile: .sRGB)
        #expect(!result.warnings.contains { $0.contains("omitted") || $0.contains("not found") })
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        func node(_ name: String) throws -> PatchNode { try #require(document.graph.nodes.first { $0.name == name }) }
        let file = try node("Palette"), appearance = try node("Appearance"), color = try node("Color")
        #expect(file.inputs["resource"] == .text(Self.colors))
        let runtime = Runtime(document: document)
        func output(_ patch: PatchNode) -> Value? { runtime.outputValue(.init(node: patch.id, port: "value")) }
        runtime.tick(dt: 1 / 60)
        let light = try #require(output(color)?.colorValue)
        #expect(light.red == 0 && abs(light.green - 122.0 / 255) < 1e-12 && light.blue == 1 && light.alpha == 1)
        document.graph.update(appearance.id) { $0.inputs["key"] = .text("Dark") }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        let dark = try #require(output(color)?.colorValue)
        #expect(abs(dark.red - 10.0 / 255) < 1e-12 && abs(dark.green - 132.0 / 255) < 1e-12)
        #expect(dark.blue == 1 && dark.alpha == 1)
        document.graph.update(file.id) { $0.inputs["resource"] = .text(#"{"iPhone10,3":{"device":"iPhone X","notch":208}}"#) }
        document.graph.update(appearance.id) { $0.inputs["key"] = .text("iPhone10,3") }
        runtime.update(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 1 / 60)
        #expect(output(color) == .color(.clear))
        #expect(try output(node("Width")) == .number(208))
        #expect(try output(node("Model")) == .text("iPhone X"))
    }

    @Test func defaultResourceAndDisplayProfile() throws {
        let document = try OrigamiImport.load(archive(Self.colors, stored: false)).package.document
        let color = try #require(document.graph.nodes.first { $0.name == "Color" })
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        let expected = OrigamiColorSpace.displayP3.color(fromSource: .init(red: 0, green: 122.0 / 255, blue: 1))
        #expect(runtime.outputValue(.init(node: color.id, port: "value")) == .color(expected))
    }

    @Test func missingWrongTypeAndMalformedFiles() throws {
        for data in [archive(nil), archive(Self.colors, type: 7), archive("not JSON")] {
            let result = try OrigamiImport.load(data)
            #expect(result.warnings.contains { $0.contains("JSON File") })
            let file = try #require(result.package.document.graph.nodes.first { $0.kind == "origamiDataFile" })
            let runtime = Runtime(document: result.package.document)
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValue(.init(node: file.id, port: "contents")) == OrigamiJSON.undefined)
        }
    }

    @Test func loopOfFilesKeepsArraysAndInvalidRows() throws {
        let rows = PatchNode(kind: "loopBuilder", inputs: ["value0": .text("[1,2]"), "value1": .text("invalid"),
                                                          "value2": .text("false")], valueType: .text, inputCount: 3)
        let file = PatchNode(kind: "origamiDataFile")
        var graph = Graph(nodes: [rows, file])
        graph.connect(from: .init(node: rows.id, port: "loop"), to: .init(node: file.id, port: "resource"))
        let runtime = Runtime(document: PaperModel.Document(graph: graph))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(.init(node: file.id, port: "contents")) == [
            .array([.number(1), .number(2)]), OrigamiJSON.undefined, .bool(false),
        ])
    }
}
