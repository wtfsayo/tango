import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiInputLimitsTests {
    private typealias Fixture = OrigamiStructureImportTests

    @Test func fieldsAndScrubbingLimitEditsNotSavedOrCabledValues() throws {
        let file = Fixture.file([
            .init(id: 1, builtin: 4001, name: "Driver", inputs: [
                .init(id: 11, tag: 1, type: 0, literal: .number(1.5)),
            ], outputs: [.init(id: 12, tag: 2, type: 0, maximum: .number(1))]),
            .init(id: 2, builtin: 1007, name: "Range", inputs: [
                .init(id: 21, tag: 1, type: 0, literal: .number(3), minimum: .number(0), maximum: .number(1)),
                .init(id: 22, tag: 2, type: 0, literal: .number(-2), minimum: .number(0)),
                .init(id: 23, tag: 3, type: 0, literal: .number(5), maximum: .integer(8)),
            ], outputs: [.init(id: 24, tag: 100, type: 0)]),
        ], cables: [((1, 12), (2, 21))])
        let imported = try OrigamiImport.load(file).package.document
        let store = DocumentStore(package: .init(document: try PaperModel.Document.decode(from: imported.encoded())))
        let driver = try #require(store.document.graph.nodes.first { $0.name == "Driver" })
        let range = try #require(store.document.graph.nodes.first { $0.name == "Range" })
        let ports = store.registry.ports(for: range)
        #expect(store.registry.ports(for: driver).output("value")?.limits == nil)
        #expect(ports.input("progress")?.limits == PortLimits(minimum: 0, maximum: 1))
        #expect(ports.input("start")?.limits == PortLimits(minimum: 0, maximum: nil))
        #expect(ports.input("end")?.limits == PortLimits(minimum: nil, maximum: 8))
        #expect(range.inputs["start"] == .number(-2))
        let response = AssistantToolbox(store: store).call("get_document", input: [:])
        let json = try JSONSerialization.jsonObject(with: Data(response.text.utf8)) as? [String: Any]
        let patches = try #require(json?["patches"] as? [[String: Any]])
        let metadata = try #require(patches.first { $0["kind"] as? String == range.kind }?["input_metadata"] as? [String: [String: Double]])
        #expect(metadata == ["progress": ["min": 0, "max": 1], "start": ["min": 0], "end": ["max": 8]])
        #expect(patches.first { $0["kind"] as? String == driver.kind }?["input_metadata"] == nil)
        store.setLiteral(.number(-10), node: range.id, port: "start", limitingEdits: true)
        store.setLiteral(.number(20), node: range.id, port: "end", interactive: true, limitingEdits: true)
        store.endInteractive("Scrub End")
        let edited = try PaperModel.Document.decode(from: store.document.encoded())
        let changed = try #require(edited.graph.node(range.id))
        #expect(changed.inputs["start"] == .number(0))
        #expect(changed.inputs["end"] == .number(8))
        #expect(changed.inputs["progress"] == .number(3))
        #expect(store.registry.ports(for: changed) == ports)
        let progress = PortRef(node: range.id, port: "progress")
        #expect(edited.graph.connection(into: progress)?.from == PortRef(node: driver.id, port: "value"))
        let runtime = Runtime(document: edited)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: range.id, port: "value")) == .number(12))

        // The agent writes the decoded literal, not a simulated keystroke in the Inspector.
        let operation: [String: Any] = ["op": "set_inputs", "patch": range.id.uuidString, "inputs": ["end": 17]]
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [operation]])
        #expect(!result.isError, "\(result.text)")
        #expect(store.document.graph.node(range.id)?.inputs["end"] == .number(17))
    }

    @Test func routedNumbersRetainOptionsWithoutRestrictingThePicker() throws {
        let file = Fixture.file([
            .init(id: 1, builtin: 7010, name: "Field", inputs: [
                .init(id: 11, tag: 304, type: 6, literal: .integer(7), subtype: 2,
                      enumOptions: [.string("Off"), .string("On")], maximum: .integer(0)),
                .init(id: 12, tag: 306, type: 6, minimum: .integer(-2)),
                .init(id: 13, tag: 307, type: 6, maximum: .number(3)),
            ], outputs: []),
            .init(id: 2, builtin: 7106, name: "Faces", inputs: [
                .init(id: 21, tag: 4, type: 6, subtype: 2, enumOptions: [.string("Other")], minimum: .integer(1)),
            ], outputs: []),
        ], cables: [])
        let store = DocumentStore(package: try OrigamiImport.load(file).package)
        let field = try #require(store.document.graph.nodes.first { $0.kind == "textInput" })
        let ports = store.registry.ports(for: field)
        #expect(field.inputs["keyboardType"] == .number(7))
        #expect(ports.input("keyboardType")?.options == ["Off", "On"])
        #expect(ports.input("keyboardType")?.limits == PortLimits(minimum: nil, maximum: 0))
        let patches = try #require(AssistantToolbox(store: store).describe()["patches"] as? [[String: Any]])
        let metadata = try #require(patches.first { $0["kind"] as? String == field.kind }?["input_metadata"] as? [String: [String: Any]])
        #expect(metadata["keyboardType"]?["options"] as? [String] == ["Off", "On"])
        #expect(metadata["keyboardType"]?["max"] as? Double == 0)
        #expect(ports.input("keyboardTheme")?.limits == PortLimits(minimum: -2, maximum: nil))
        #expect(ports.input("spellcheck")?.limits == nil)
        store.setLiteral(.number(1), node: field.id, port: "keyboardType", limitingEdits: true)
        let document = try PaperModel.Document.decode(from: store.document.encoded())
        let reopened = try #require(document.graph.node(field.id))
        #expect(reopened.inputs["keyboardType"] == .number(1))
        #expect(store.registry.ports(for: reopened) == ports)
        let faces = try #require(document.graph.nodes.first { $0.name == "Faces" })
        #expect(store.registry.ports(for: faces).input("quality")?.options == ["Low", "High"])
    }

    @Test func arithmeticLimitsFollowTheExactOperandNotItsNeighbors() throws {
        let file = Fixture.file([.init(id: 1, builtin: 1001, name: "Difference", inputs: [
            .init(id: 11, tag: 0, type: 6, literal: .integer(10)),
            .init(id: 12, tag: 0, type: 6, literal: .integer(2), minimum: .integer(-1), maximum: .integer(1)),
            .init(id: 13, tag: 0, type: 6, literal: .integer(3), minimum: .integer(3), maximum: .integer(3)),
        ], outputs: [.init(id: 14, tag: 1, type: 6)])], cables: [])
        let store = DocumentStore(package: try OrigamiImport.load(file).package)
        let node = try #require(store.document.graph.nodes.first { $0.kind == "origamiSubtract" })
        let ports = store.registry.ports(for: node)
        #expect(ports.input("value0")?.limits == nil)
        #expect(ports.input("value1")?.limits == PortLimits(minimum: -1, maximum: 1))
        #expect(ports.input("value2")?.limits == PortLimits(minimum: 3, maximum: 3))
        store.setLiteral(.number(-8), node: node.id, port: "value1", limitingEdits: true)
        let runtime = Runtime(document: try PaperModel.Document.decode(from: store.document.encoded()))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: node.id, port: "result")) == .number(8))
    }

    @Test func malformedMetadataCannotImposeAnImpossibleRange() throws {
        let file = Fixture.file([
            .init(id: 1, builtin: 1007, name: "Range", inputs: [
                .init(id: 11, tag: 1, type: 0, literal: .number(2), minimum: .number(9), maximum: .number(1)),
                .init(id: 12, tag: 2, type: 0, minimum: .number(.nan), maximum: .number(2.25)),
                .init(id: 13, tag: 3, type: 0, minimum: .bool(true), maximum: .number(.infinity)),
            ], outputs: [.init(id: 14, tag: 100, type: 0)]),
        ], cables: [])
        let document = try OrigamiImport.load(file).package.document
        let graph = try PaperModel.Document.decode(from: document.encoded()).graph
        let range = try #require(graph.nodes.first { $0.name == "Range" })
        let ports = PatchRegistry.standard.ports(for: range)
        #expect(range.inputs["progress"] == .number(2))
        #expect(ports.input("progress")?.limits == nil)
        #expect(ports.input("start")?.limits == PortLimits(minimum: nil, maximum: 2.25))
        #expect(ports.input("end")?.limits == nil)

        // An explicit Value binding still needs a valid runtime clamp.
        let invalid = Fixture.file([.init(id: 1, builtin: 4001, name: "Value", inputs: [
            .init(id: 11, tag: 1, type: 0, minimum: .number(9), maximum: .number(1)),
        ], outputs: [.init(id: 12, tag: 2, type: 0)])], cables: [])
        #expect(throws: OrigamiImport.Error.invalidGraph) { try OrigamiImport.load(invalid) }
    }

    @Test func publicationUsesInnerLimitsAndReplacingTheInterfaceClearsThem() throws {
        let file = Fixture.file([.init(id: 1, builtin: 4002, name: "Previous", inputs: [
            .init(id: 11, tag: 1, type: 0, minimum: .number(-0.5), maximum: .number(0.5)),
        ], outputs: [.init(id: 12, tag: 2, type: 0)])], cables: [])
        var document = try OrigamiImport.load(file).package.document
        var previous = try #require(document.graph.nodes.first { $0.name == "Previous" })
        let card = Layer(name: "Card", kind: .view)
        document.screen.children.append(card)
        document.graph.update(previous.id) { $0.home = card.id }
        let store = DocumentStore(package: .init(document: try PaperModel.Document.decode(from: document.encoded())))
        let holder = try #require(store.viewNode(for: card.id))
        let published = try #require(store.publish(.init(node: previous.id, port: "value"), output: false))
        store.setLiteral(.number(2), node: holder.id, port: published, limitingEdits: true)
        #expect(store.document.graph.node(previous.id)?.inputs["value"] == .number(0.5))
        store.setValueType(.text, node: previous.id)
        store.setValueType(.number, node: previous.id)
        let retyped = try #require(store.document.graph.node(previous.id))
        #expect(store.registry.ports(for: retyped).input("value")?.limits == nil)
        previous.kind = "value"
        #expect(store.registry.ports(for: previous).input("value")?.limits == nil)
    }
}
