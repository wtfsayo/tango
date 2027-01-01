import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@Suite struct OrigamiTextSizeImportTests {
    private static func measure(_ text: String, font: String, size: Double, box: Size2) -> Value {
        .size(OrigamiTextSize.measure(text, fontName: font, fontSize: size, characterSpacing: -10000,
                                      lineHeight: 0, paragraphSpacing: 0, box: box))
    }

    @Test func taggedAndUntaggedPatchesMeasureLoopsAndKeepEditsAfterReopening() throws {
        let imported = try OrigamiImport.load(Self.fixture())
        #expect(!imported.warnings.contains { $0.contains("omitted") || $0.contains("unsupported") }, "\(imported.warnings)")
        var document = imported.package.document
        let measures = document.graph.nodes.filter { $0.kind == "origamiTextSize" }
        let tagged = try #require(measures.first { $0.name == "Bubble" })
        let untagged = try #require(measures.first { $0.name == "Legacy" })
        let builder = try #require(document.graph.nodes.first { $0.kind == "loopBuilder" })
        let holder = try #require(document.graph.nodes.first { $0.kind == "value" })
        // A variable font's name, without its axes; the auto spacing survives as -10000.
        #expect(tagged.inputs["font"] == .text("HelveticaNeue-Bold"))
        #expect(tagged.inputs["box"] == .size(Size2(width: 120, height: 0)))
        #expect(tagged.inputs["fontSize"] == .number(24))
        #expect(tagged.inputs["characterSpacing"] == .number(-10000))
        // Without tags, ports follow the prototype's order.
        #expect(untagged.inputs["box"] == .size(Size2(width: 0, height: 10)))
        #expect(untagged.inputs["text"] == .text("Tag-free"))
        #expect(untagged.inputs["font"] == .text("System-Bold"))
        #expect(untagged.inputs["fontSize"] == .number(17))
        #expect(untagged.inputs["lineHeight"] == .number(30))

        let text = PortRef(node: tagged.id, port: "text")
        let size = PortRef(node: tagged.id, port: "size")
        #expect(document.graph.connection(into: text)?.from == PortRef(node: builder.id, port: "loop"))
        #expect(document.graph.connection(into: .init(node: holder.id, port: "value"))?.from == size)

        let box = Size2(width: 120, height: 0)
        let texts = ["Hi", "Hello World wraps", ""]
        let before = Runtime(document: document)
        before.tick(dt: 0)
        #expect(before.outputValues(size) == texts.map { Self.measure($0, font: "HelveticaNeue-Bold", size: 24, box: box) })
        #expect(before.outputValues(size).allSatisfy { $0.sizeValue.width <= 120 })
        #expect(before.outputValues(size)[1].sizeValue.height > before.outputValues(size)[0].sizeValue.height * 1.5)
        let legacy = try #require(before.outputValue(.init(node: untagged.id, port: "size"))?.sizeValue)
        #expect(legacy.height == 10)
        #expect(legacy.width > 0)

        document.graph.update(tagged.id) { $0.inputs["fontSize"] = .number(48) }
        let package = try DocumentPackage(fileWrapper: DocumentPackage(document: document, assets: [:]).fileWrapper())
        document = try PaperModel.Document.decode(from: package.document.encoded())
        #expect(document.graph.connection(into: text)?.from == PortRef(node: builder.id, port: "loop"))
        let after = Runtime(document: document)
        after.tick(dt: 0)
        #expect(after.outputValues(size) == texts.map { Self.measure($0, font: "HelveticaNeue-Bold", size: 48, box: box) })

        // The stored text applies again once the loop's cable is gone.
        document.graph.disconnect(input: text)
        let disconnected = Runtime(document: document)
        disconnected.tick(dt: 0)
        #expect(disconnected.outputValues(size) == [Self.measure("Stored", font: "HelveticaNeue-Bold", size: 48, box: box)])
    }

    private static func fixture() -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file()
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let patches = b.vector(4)
        b.link(b.slot(graph, 9), patches)

        enum Literal {
            case float(Double), integer(Int64), text(String), vec2(Double, Double), font([(String, Literal)])
        }
        func literal(_ value: Literal) -> Int {
            switch value {
            case let .float(number):
                return OrigamiFixture.numberValue(&b, number)
            case let .integer(number):
                let table = b.table(8, [0, 7])
                b.number(b.slot(table, 0), 6, 1)
                b.number(b.slot(table, 7), UInt64(bitPattern: number), 8)
                return table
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
            case let .font(entries):
                // A variable font: an UNSTRUCTURED map of its name and axis values.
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
                    default:
                        item = b.table(1, [0])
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
        patch(1, 10008, "Messages", [(11, 0, "", 11, 0, .text("Hi")), (12, 0, "", 11, 0, .text("Hello World wraps")), (13, 0, "", 11, 0, .text(""))],
              [(14, 0, "", 11, 0, nil)])
        // Tagged ports, in the order an edited file can keep them.
        patch(2, 7200, "Bubble", [
            (21, 3, "Box Size", 1, 2, .vec2(120, 0)),
            (22, 5, "Text", 11, 0, .text("Stored")),
            (23, 1, "Font Name", 13, 3, .font([("name", .text("HelveticaNeue-Bold")), ("wght", .float(300))])),
            (27, 8, "Paragraph Spacing", 0, 0, .float(0)),
            (24, 2, "Font Size", 0, 0, .float(24)),
            (25, 6, "Character Spacing", 0, 11, .integer(-10000)),
            (26, 7, "Line Height", 0, 0, .float(0)),
        ], [(28, 101, "Size", 1, 2, nil)])
        // A file without tags keeps the prototype's order.
        patch(3, 7200, "Legacy", [
            (31, 0, "", 1, 2, .vec2(0, 10)), (32, 0, "", 11, 0, .text("Tag-free")), (33, 0, "", 11, 0, .text("System-Bold")),
            (34, 0, "", 0, 0, .float(17)), (35, 0, "", 0, 11, .integer(-10000)), (36, 0, "", 0, 0, .float(30)), (37, 0, "", 0, 0, .float(0)),
        ], [(38, 0, "", 1, 2, nil)])
        patch(4, 4001, "Measured", [(41, 1, "", 1, 2, .vec2(0, 0))], [(42, 2, "", 1, 2, nil)])
        let cables = b.vector(2)
        b.link(b.slot(graph, 10), cables)
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (1, 14), to: (2, 22))
        OrigamiFixture.cable(&b, vector: cables, index: 1, from: (2, 28), to: (4, 41))
        return b.data
    }
}
