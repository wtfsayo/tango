import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@Suite struct OrigamiTextOperationsImportTests {
    @Test func editedCaseFlowsThroughTextAndBooleanCablesAfterReopening() throws {
        let imported = try OrigamiImport.load(Self.fixture())
        var document = imported.package.document
        func node(_ kind: String) throws -> PatchNode {
            try #require(document.graph.nodes.first { $0.kind == kind })
        }
        let transform = try node("origamiTextTransform")
        let prefix = try node("origamiTextPrefix")
        let replace = try node("origamiTextReplace")
        let split = try node("origamiTextSplitByToken")
        let suffix = try node("origamiTextSuffix")
        let sensitive = PortRef(node: replace.id, port: "caseSensitive")
        let rows = PortRef(node: split.id, port: "text")
        let ends = PortRef(node: suffix.id, port: "result")
        let before = Runtime(document: document)
        before.tick(dt: 0)
        #expect(before.outputValues(rows) == [.text("x"), .text("x"), .text("")])
        #expect(before.outputValues(ends) == [.bool(false), .bool(false), .bool(false)])

        let index = try #require(document.graph.nodes.firstIndex { $0.id == transform.id })
        document.graph.nodes[index].inputs["transform"] = .number(0)
        document = try PaperModel.Document.decode(from: document.encoded())
        #expect(document.graph.connection(into: sensitive)?.from == PortRef(node: prefix.id, port: "result"))
        #expect(document.graph.connection(into: .init(node: suffix.id, port: "text"))?.from == rows)
        let after = Runtime(document: document)
        after.tick(dt: 0)
        #expect(after.outputValues(rows) == [.text("ÄA"), .text("ÄA"), .text("")])
        #expect(after.outputValues(ends) == [.bool(true), .bool(true), .bool(false)])

        // The cable overrides the saved input without destroying its value.
        document.graph.disconnect(input: .init(node: transform.id, port: "text"))
        let disconnected = Runtime(document: document)
        disconnected.tick(dt: 0)
        #expect(disconnected.outputValues(rows) == [.text("BACKUP")])
    }

    private static func fixture() -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file([3, 4])
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let patches = b.vector(6)
        b.link(b.slot(graph, 9), patches)

        func literal(_ value: Value, type: UInt64) -> Int {
            let field = type == 11 ? 8 : type == 6 ? 7 : 6
            let table = b.table(9, [0, field])
            b.number(b.slot(table, 0), type, 1)
            if type == 11 {
                let string = b.string(value.textValue)
                b.link(b.slot(table, field), string)
            } else {
                b.number(b.slot(table, field), UInt64(value.numberValue.whole), type == 6 ? 8 : 1)
            }
            return table
        }
        // Preserve an explicit Transform value in the document map over the prototype's 0.
        let map = b.table(1, [0]), entries = b.vector(1), entry = b.table(2, [0, 1])
        b.link(b.slot(root, 3), map)
        b.link(b.slot(map, 0), entries)
        b.link(entries + 4, entry)
        b.number(b.slot(entry, 0), 202, 8)
        let lowercase = literal(.number(1), type: 6)
        b.link(b.slot(entry, 1), lowercase)

        typealias Input = (UInt64, String, Value)
        func patch(_ id: UInt64, _ builtin: UInt64, _ name: String, _ inputs: [Input], output: UInt64, boolean: Bool = false) {
            let patch = b.table(7, [0, 1, 4, 5, 6])
            b.link(patches + Int(id) * 4, patch)
            b.number(b.slot(patch, 0), id, 8)
            b.number(b.slot(patch, 1), builtin, 2)
            let label = b.string(name)
            b.link(b.slot(patch, 4), label)
            for side in [5, 6] {
                let ports: [Input] = side == 5 ? inputs : [(output, "", boolean ? .bool(false) : .text(""))]
                let vector = b.vector(ports.count)
                b.link(b.slot(patch, side), vector)
                for (index, spec) in ports.enumerated() {
                    let (tag, title, value) = spec
                    let port = b.table(5, [0, 1, 2, 3, 4])
                    b.link(vector + (index + 1) * 4, port)
                    b.number(b.slot(port, 0), id * 100 + (side == 5 ? tag : 99), 8)
                    b.number(b.slot(port, 1), tag, 8)
                    let label = b.string(title)
                    b.link(b.slot(port, 2), label)
                    let type: UInt64 = value.type == .text ? 11 : value.type == .number ? 6 : 5
                    let info = OrigamiFixture.typeInfo(&b, type: type, subtype: title == "Transform" ? 2 : 0)
                    b.link(b.slot(port, 3), info)
                    let stored = literal(value, type: type)
                    b.link(b.slot(port, 4), stored)
                }
            }
        }
        patch(1, 7202, "Trim Text", [(10, "Text", .text("~Äa|äA|!")), (12, "Count", .number(6)), (11, "Position", .number(1))], output: 100)
        patch(2, 7205, "Text Transform", [(1, "Text", .text("backup")), (2, "Transform", .number(0))], output: 3)
        patch(3, 7203, "Text Starts With", [(1, "Text", .text("")), (2, "Prefix", .text("Ä"))], output: 3, boolean: true)
        patch(4, 7208, "Text Replace", [(1, "Text", .text("")), (2, "Find", .text("Äa")), (3, "Replace", .text("x")), (4, "Case Sensitive", .bool(true))], output: 5)
        patch(5, 7209, "Split Text", [(10, "Text", .text("")), (11, "Token", .text("|"))], output: 100)
        patch(6, 7204, "Text Ends With", [(1, "Text", .text("")), (2, "Suffix", .text("A"))], output: 3, boolean: true)
        let links: [(UInt64, UInt64, UInt64)] = [(1, 2, 201), (2, 3, 301), (2, 4, 401), (3, 4, 404), (4, 5, 510), (5, 6, 601)]
        let cables = b.vector(links.count)
        b.link(b.slot(graph, 10), cables)
        for (index, link) in links.enumerated() {
            OrigamiFixture.cable(&b, vector: cables, index: index, from: (link.0, link.0 * 100 + 99), to: (link.1, link.2))
        }
        return b.data
    }
}
