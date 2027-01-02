import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiEnumInputTests {
    private typealias Fixture = OrigamiStructureImportTests
    private let labels: [Fixture.Constant] = [.string("Off"), .string("On"), .string("Automatic")]

    @Test func choicesEditNumericValuesAcrossReopeningAndCables() throws {
        let file = Fixture.file([
            .init(id: 1, builtin: 4001, name: "Mode", inputs: [
                .init(id: 11, tag: 1, type: 6, literal: .integer(7), subtype: 2, enumOptions: labels),
            ], outputs: [.init(id: 12, tag: 2, type: 6, subtype: 2, enumOptions: [.string("Output")])]),
            .init(id: 2, builtin: 4001, name: "Destination", inputs: [
                .init(id: 21, tag: 1, type: 6, literal: .integer(1), subtype: 2, enumOptions: [.string("No"), .string("Yes")]),
            ], outputs: [.init(id: 22, tag: 2, type: 6)]),
        ], cables: [((1, 12), (2, 21))])
        let imported = try OrigamiImport.load(file).package.document
        let store = DocumentStore(package: .init(document: try PaperModel.Document.decode(from: imported.encoded())))
        let mode = try #require(store.document.graph.nodes.first { $0.name == "Mode" })
        let destination = try #require(store.document.graph.nodes.first { $0.name == "Destination" })
        let ports = store.registry.ports(for: mode)
        #expect(ports.input("value")?.options == ["Off", "On", "Automatic"])
        #expect(ports.output("value")?.options == [])
        #expect(mode.inputs["value"] == .number(7))
        #expect(store.registry.ports(for: destination).input("value")?.options == ["No", "Yes"])
        let operation: [String: Any] = ["op": "set_inputs", "patch": mode.id.uuidString, "inputs": ["value": "Automatic"]]
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [operation]])
        #expect(!result.isError, "\(result.text)")
        let edited = try PaperModel.Document.decode(from: store.document.encoded())
        let changed = try #require(edited.graph.node(mode.id))
        #expect(changed.inputs["value"] == .number(2))
        #expect(store.registry.ports(for: changed).input("value")?.options == ["Off", "On", "Automatic"])
        #expect(edited.graph.node(destination.id)?.inputs["value"] == .number(1))
        #expect(edited.graph.connection(into: .init(node: destination.id, port: "value"))?.from == PortRef(node: mode.id, port: "value"))
        let runtime = Runtime(document: edited)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: destination.id, port: "value")) == .number(2))
    }

    @Test func onlyMatchingNumericInputsReceiveChoices() throws {
        let file = Fixture.file([
            .init(id: 1, builtin: 7010, name: "Field", inputs: [
                .init(id: 11, tag: 304, type: 6, literal: .integer(1), subtype: 2, enumOptions: labels),
                .init(id: 12, tag: 306, type: 6, subtype: 1, enumOptions: labels),
                .init(id: 13, tag: 307, type: 6, subtype: 2, enumOptions: labels),
            ], outputs: []),
            .init(id: 2, builtin: 7106, name: "Faces", inputs: [
                .init(id: 21, tag: 4, type: 6, subtype: 2, enumOptions: labels),
            ], outputs: []),
            .init(id: 3, builtin: 4001, name: "Malformed", inputs: [
                .init(id: 31, tag: 1, type: 6, literal: .integer(2), subtype: 2, enumOptions: [.string("A"), .int(1), .string("B")]),
            ], outputs: [.init(id: 32, tag: 2, type: 6)]),
        ], cables: [])
        let document = try OrigamiImport.load(file).package.document
        let graph = try PaperModel.Document.decode(from: document.encoded()).graph
        let field = try #require(graph.nodes.first { $0.kind == "textInput" })
        let inputs = PatchRegistry.standard.ports(for: field)
        #expect(inputs.input("keyboardType")?.options == ["Off", "On", "Automatic"])
        #expect(field.inputs["keyboardType"] == .number(1))
        #expect(inputs.input("keyboardTheme")?.options == [])
        #expect(inputs.input("spellcheck")?.options == [])
        let faces = try #require(graph.nodes.first { $0.name == "Faces" })
        #expect(PatchRegistry.standard.ports(for: faces).input("quality")?.options == ["Low", "High"])
        let malformed = try #require(graph.nodes.first { $0.name == "Malformed" })
        #expect(PatchRegistry.standard.ports(for: malformed).input("value")?.options == [])
        #expect(malformed.inputs["value"] == .number(2))
    }

    @Test func replacingKindOrTypeDoesNotTransferChoicesToAnotherValueInput() throws {
        let file = Fixture.file([
            .init(id: 1, builtin: 4002, name: "Previous", inputs: [
                .init(id: 11, tag: 1, type: 6, subtype: 2, enumOptions: labels),
            ], outputs: [.init(id: 12, tag: 2, type: 6)]),
        ], cables: [])
        let store = DocumentStore(package: try OrigamiImport.load(file).package)
        var previous = try #require(store.document.graph.nodes.first { $0.name == "Previous" })
        #expect(store.registry.ports(for: previous).input("value")?.options == ["Off", "On", "Automatic"])
        store.setValueType(.text, node: previous.id)
        store.setValueType(.number, node: previous.id)
        let edited = try PaperModel.Document.decode(from: store.document.encoded())
        let retyped = try #require(edited.graph.node(previous.id))
        #expect(store.registry.ports(for: retyped).input("value")?.options == [])
        previous.kind = "value"
        #expect(store.registry.ports(for: previous).input("value")?.options == [])
    }

    @Test func sharedEditorDataCountsAgainstTheExpandedByteLimit() throws {
        var builder = OrigamiFixture.Builder()
        let port = builder.table(6, [5])
        let editor = Fixture.write(&builder, .map([("enumOptions", .array(labels))]))
        builder.link(builder.slot(port, 5), editor)
        let buffer = OrigamiFlatbuffer(data: builder.data)
        var budget = OrigamiFlatbuffer.EnumBudget(bytes: 49)
        #expect(try buffer.enumOptions(port, budget: &budget) == ["Off", "On", "Automatic"])
        #expect(throws: OrigamiImport.Error.invalidGraph) { try buffer.enumOptions(port, budget: &budget) }
    }
}
