import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@MainActor @Suite struct OrigamiSpeechSynthesisImportTests {
    @Test func reorderedUnnamedPortsStayLiveAfterEditingAndReopening() throws {
        typealias Fixture = OrigamiStructureImportTests
        let data = Fixture.file([
            .init(id: 1, builtin: 4001, name: "Trigger", inputs: [.init(id: 11, tag: 1, type: 5, subtype: 1)],
                  outputs: [.init(id: 12, tag: 2, type: 5, subtype: 1)]),
            .init(id: 2, builtin: 7121, name: "Narration", inputs: [
                .init(id: 24, tag: 4, type: 6, literal: .integer(7), subtype: 2),
                .init(id: 23, tag: 3, type: 5, subtype: 1),
                .init(id: 21, tag: 1, type: 11, literal: .text("Bonjour")),
                .init(id: 22, tag: 2, type: 5, literal: .bool(true))
            ], outputs: [.init(id: 27, tag: 22, type: 6), .init(id: 25, tag: 20, type: 11), .init(id: 26, tag: 21, type: 6)]),
            .init(id: 3, builtin: 4001, name: "Word", inputs: [.init(id: 31, tag: 1, type: 11)],
                  outputs: [.init(id: 32, tag: 2, type: 11)]),
            .init(id: 4, builtin: 4001, name: "Offset", inputs: [.init(id: 41, tag: 1, type: 6)],
                  outputs: [.init(id: 42, tag: 2, type: 6)]),
            .init(id: 5, builtin: 4001, name: "Count", inputs: [.init(id: 51, tag: 1, type: 6)],
                  outputs: [.init(id: 52, tag: 2, type: 6)])
        ], cables: [((1, 12), (2, 23)), ((2, 25), (3, 31)), ((2, 26), (4, 41)), ((2, 27), (5, 51))])
        let imported = try OrigamiImport.load(data)
        let store = DocumentStore(package: imported.package)
        let speech = try #require(store.document.graph.nodes.first { $0.kind == "origamiSpeechSynthesis" })
        #expect(speech.inputs["language"] == .number(7))
        #expect(speech.inputs["text"] == .text("Bonjour"))
        store.setLiteral(.text("Olá mundo"), node: speech.id, port: "text")
        store.setLiteral(.number(10), node: speech.id, port: "language")
        var doc = store.document
        let trigger = try #require(doc.graph.nodes.first { $0.name == "Trigger" })
        let button = doc.graph.add(PatchNode(kind: PatchKind.button))
        doc.graph.connect(from: .init(node: button, port: "pressed"), to: .init(node: trigger.id, port: "value"))
        let reopened = try DocumentPackage(fileWrapper: DocumentPackage(document: doc).fileWrapper())
        let runtime = Runtime(document: reopened.document)
        func read(_ name: String) throws -> Value? {
            let node = try #require(reopened.document.graph.nodes.first { $0.name == name })
            return runtime.outputValue(.init(node: node.id, port: "value"))
        }
        runtime.tick(dt: 0)
        let request = try #require(runtime.speechSynthesis.requests.values.first)
        #expect(request.text == "Olá mundo")
        #expect(request.language == "pt-BR")
        #expect(request.play)
        request.highlight(NSRange(location: 4, length: 5))
        runtime.tick(dt: 0)
        #expect(try read("Word") == .text("mundo"))
        #expect(try read("Offset") == .number(4))
        #expect(try read("Count") == .number(5))
        runtime.press(control: button)
        runtime.tick(dt: 0)
        #expect(try read("Word") == .text(""))
        #expect(try read("Count") == .number(0))
    }
}
