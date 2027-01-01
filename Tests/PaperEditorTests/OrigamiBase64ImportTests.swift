import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor @Suite struct OrigamiBase64ImportTests {
    @Test func unnamedReorderedPortsKeepBothCablesThroughEditsAndReopen() throws {
        let data = OrigamiStructureImportTests.file([
            .init(id: 1, builtin: 11004, name: "Sender", inputs: [
                .init(id: 12, tag: 1002, type: 5, literal: .bool(true)),
                .init(id: 11, tag: 1001, type: 11, literal: .text("café")),
            ], outputs: [.init(id: 14, tag: 2001, type: 11), .init(id: 13, tag: 2000, type: 5)]),
            .init(id: 2, builtin: 11005, name: "Receiver", inputs: [
                .init(id: 22, tag: 1002, type: 5), .init(id: 21, tag: 1001, type: 11),
            ], outputs: [.init(id: 24, tag: 2001, type: 11), .init(id: 23, tag: 2000, type: 5)]),
        ], cables: [((1, 14), (2, 21)), ((1, 13), (2, 22))])
        let result = try OrigamiImport.load(data)
        let store = DocumentStore(package: result.package)
        let sender = try #require(store.document.graph.nodes.first { $0.name == "Sender" })
        let receiver = try #require(store.document.graph.nodes.first { $0.name == "Receiver" })
        #expect(sender.inputs["queue"] == .bool(true))
        #expect(store.document.graph.connections.contains(.init(from: .init(node: sender.id, port: "loading"),
                                                                to: .init(node: receiver.id, port: "queue"))))
        let runtime = Runtime(document: store.document)
        let encoded = PortRef(node: sender.id, port: "text")
        let decoded = PortRef(node: receiver.id, port: "data")
        #expect(runtime.settle(within: 0.2))
        #expect(runtime.outputValue(encoded) == .text("Y2Fmw6k="))
        #expect(runtime.outputValue(decoded) == .text("café"))
        store.setLiteral(.text("東京"), node: sender.id, port: "data")
        runtime.update(document: store.document)
        #expect(runtime.settle(within: 0.2))
        #expect(runtime.outputValue(encoded) == .text("5p2x5Lqs"))
        #expect(runtime.outputValue(decoded) == .text("東京"))
        let reopened = Runtime(document: try PaperModel.Document.decode(from: store.document.encoded()))
        #expect(reopened.settle(within: 0.2))
        #expect(reopened.outputValue(decoded) == .text("東京"))
    }

    @Test func jsonUsesOrigamiFormattingAndRemainsStructured() throws {
        let data = OrigamiStructureImportTests.file([
            .init(id: 1, builtin: 11004, name: "Object", inputs: [
                .init(id: 11, tag: 1001, type: 13, literal: .json(.map([("z", .bool(true)), ("a", .string("été"))]))),
            ], outputs: [.init(id: 12, tag: 2001, type: 11)]),
            .init(id: 2, builtin: 11005, name: "Read", inputs: [.init(id: 21, tag: 1001, type: 11)],
                  outputs: [.init(id: 22, tag: 2001, type: 13)]),
            .init(id: 3, builtin: 9003, name: "Field", inputs: [
                .init(id: 31, tag: 1, type: 13), .init(id: 32, tag: 2, type: 11, literal: .text("a")),
            ], outputs: [.init(id: 33, tag: 10, type: 11)]),
        ], cables: [((1, 12), (2, 21)), ((2, 22), (3, 31))])
        let result = try OrigamiImport.load(data)
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let sender = try #require(document.graph.nodes.first { $0.name == "Object" })
        let field = try #require(document.graph.nodes.first { $0.name == "Field" })
        let runtime = Runtime(document: document)
        #expect(runtime.settle(within: 0.2))
        let pretty = "{\n  \"a\": \"été\",\n  \"z\": 1\n}"
        #expect(runtime.outputValue(.init(node: sender.id, port: "text")) == .text(Data(pretty.utf8).base64EncodedString()))
        #expect(runtime.outputValue(.init(node: field.id, port: "value")) == .text("été"))
    }

    @Test func archivedRawDataPreservesNonTextBytes() throws {
        var builder = OrigamiFixture.Builder()
        let literal = builder.table(20, [0, 19])
        builder.number(builder.slot(literal, 0), 28, 1)
        let payload = builder.table(1, [0])
        builder.link(builder.slot(literal, 19), payload)
        let bytes = builder.data.count
        builder.data.append(contentsOf: [3, 0, 0, 0, 0, 255, 128])
        builder.link(builder.slot(payload, 0), bytes)
        var graph = OrigamiGraph(data: builder.data, assets: [:])
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 11004, prototype: "builtin.data.base64.encode", name: "Binary", inputs: [
            .init(id: 11, name: "", defaultValue: nil, defaultTable: literal, type: 28, tag: 1001),
        ], outputs: [.init(id: 12, name: "", defaultValue: nil, type: 11, tag: 2001)])
        try graph.prepareBase64()
        let patch = try #require(graph.nodes[1])
        let document = PaperModel.Document(graph: Graph(nodes: [patch]))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        #expect(runtime.settle(within: 0.2))
        #expect(runtime.outputValue(.init(node: patch.id, port: "text")) == .text("AP+A"))
    }

    @Test(arguments: [false, true]) func largeDecodeInputSurvivesReopeningButOtherStringsStayBounded(override: Bool) throws {
        let message = String(repeating: "abc", count: 5_000)
        let encoded = Data(message.utf8).base64EncodedString()
        func file(builtin: UInt64, text: String) -> Data {
            var b = OrigamiFixture.Builder()
            let root = b.file(override ? [3, 4] : [4])
            let body = OrigamiStructureImportTests.body(&b, [
                .init(id: 1, builtin: builtin, name: "Payload", inputs: [
                    .init(id: 11, tag: 1001, type: 11, literal: .text(override ? "QQ==" : text)),
                ], outputs: [.init(id: 12, tag: 2001, type: 11)]),
            ], cables: [])
            b.link(b.slot(root, 4), body)
            if override {
                let map = b.table(1, [0])
                b.link(b.slot(root, 3), map)
                let entries = b.vector(1)
                b.link(b.slot(map, 0), entries)
                let entry = b.table(2, [0, 1])
                b.link(entries + 4, entry)
                b.number(b.slot(entry, 0), 11, 8)
                let value = OrigamiStructureImportTests.Literal.text(text).write(&b)
                b.link(b.slot(entry, 1), value)
            }
            return b.data
        }
        let result = try OrigamiImport.load(file(builtin: 11005, text: encoded))
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let receiver = try #require(document.graph.nodes.first { $0.name == "Payload" })
        let runtime = Runtime(document: document)
        #expect(runtime.settle(within: 0.2))
        #expect(runtime.outputValue(.init(node: receiver.id, port: "data")) == .text(message))
        #expect(throws: OrigamiImport.Error.self) { try OrigamiImport.load(file(builtin: 11004, text: encoded)) }
        let oversized = String(repeating: "A", count: ((OrigamiBase64Type.byteLimit + 2) / 3) * 4 + 1)
        #expect(throws: OrigamiImport.Error.self) { try OrigamiImport.load(file(builtin: 11005, text: oversized)) }
    }

    @Test func videoIsDecodeOnly() throws {
        let data = OrigamiStructureImportTests.file([
            .init(id: 1, builtin: 11004, name: "Unsupported", inputs: [.init(id: 11, tag: 1001, type: 8)],
                  outputs: [.init(id: 12, tag: 2001, type: 11)]),
            .init(id: 2, builtin: 11005, name: "Movie", inputs: [.init(id: 21, tag: 1001, type: 11)],
                  outputs: [.init(id: 22, tag: 2001, type: 8)]),
        ], cables: [])
        let result = try OrigamiImport.load(data)
        #expect(result.warnings.contains { $0.contains("Unsupported") && $0.contains("omitted") })
        #expect(!result.package.document.graph.nodes.contains { $0.name == "Unsupported" })
        #expect(result.package.document.graph.nodes.contains { $0.kind == "origamiBase64DecodeVideo" })
    }
}
