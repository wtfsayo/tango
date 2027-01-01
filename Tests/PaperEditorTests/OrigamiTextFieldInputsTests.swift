import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// ios.TextField as Origami ships it, with a root Value patch cabled into each published
/// input. Point TANGO_ORIGAMI_SYSTEM_PATCHES at Origami's Apps/Diamond/Patches directory.
///
/// The component publishes two Backgrounds: the first (tag 5639185067974707509) is bound to
/// the Text Field group's Background, the second (tag 6) to its Display Text's. Character
/// Spacing (180) is bound to the Display Text, the Placeholder text and the Text Size that
/// measures it; Secure Text (23300) picks the Option Picker's bullets for what is displayed;
/// Spellcheck Bar (28400) is the Text Input's Enable Spellcheck (307).
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
struct OrigamiTextFieldInputsTests {
    static let fieldBackground: UInt64 = 5_639_185_067_974_707_509
    static let textBackground: UInt64 = 6
    static let characterSpacing: UInt64 = 180
    static let secureText: UInt64 = 23300
    static let spellcheckBar: UInt64 = 28400
    static let beginEditing: UInt64 = 301

    /// Whether what arrives at `target` comes from `start`, directly or through generated adapters.
    private func feeds(_ start: PortRef, _ target: PortRef, in graph: Graph) -> Bool {
        var frontier = [target]
        for _ in 0..<4 where !frontier.isEmpty {
            let sources = frontier.compactMap { graph.connection(into: $0)?.from }
            if sources.contains(start) { return true }
            frontier = sources.flatMap { from in graph.connections.filter { $0.to.node == from.node }.map(\.to) }
        }
        return false
    }

    @Test func stockFieldKeepsBothBackgroundsSpacingSecureTextAndSpellcheckAfterReopening() throws {
        let folder = try #require(OrigamiFixture.stockFolders()["ios.TextField"])
        let (source, imported) = try OrigamiFixture.stock(in: folder, drivingInputs: true)
        let instance = try #require(source.rootPatches.first { $0.value.prototype == "ios.TextField" })
        let inputs = instance.value.inputs
        func driver(_ tag: UInt64) throws -> (patch: UInt64, start: PortRef) {
            let index = try #require(inputs.firstIndex { $0.tag == tag }, "tag \(tag)")
            let driver = OrigamiFixture.stockDriver(index)
            let node = try #require(source.nodes[driver.patch])
            let port = try #require(source.ports[driver.patch]?[driver.output])
            return (driver.patch, PortRef(node: node.id, port: port))
        }
        let view = try #require(source.nodes[instance.key])
        let layerID = try #require(view.layerID)
        let spellcheckPort = try #require(inputs.first { $0.tag == Self.spellcheckBar })
        let field = try #require(source.routedInputs[instance.key]?[spellcheckPort.id])
        #expect(field.port == "spellcheck")
        let textOutput = try #require(instance.value.outputs.first { $0.name == "Text" })
        let typedText = try #require(source.routedOutputs[instance.key]?[textOutput.id])

        // Each input lands on its own port: the two Backgrounds no longer share the fill.
        let routes: [(tag: UInt64, target: PortRef)] = [
            (Self.fieldBackground, PortRef(node: view.id, port: LayerProperty.fill.rawValue)),
            (Self.textBackground, PortRef(node: view.id, port: LayerProperty.textBackground.rawValue)),
            (Self.characterSpacing, PortRef(node: view.id, port: LayerProperty.characterSpacing.rawValue)),
            (Self.secureText, PortRef(node: view.id, port: LayerProperty.secureText.rawValue)),
            (Self.spellcheckBar, field),
        ]
        var document = try PaperModel.Document.decode(from: imported.encoded())
        let registry = PatchRegistry.standard
        for route in routes {
            let root = try driver(route.tag)
            #expect(!source.warnings.contains { $0.contains("patch \(root.patch) ") }, "tag \(route.tag): \(source.warnings)")
            #expect(feeds(root.start, route.target, in: document.graph), "tag \(route.tag) → \(route.target.port)")
        }

        // Edit each driver, save and reopen.
        let red = ColorValue(red: 1, green: 0, blue: 0), blue = ColorValue(red: 0, green: 0, blue: 1)
        let edits: [(tag: UInt64, value: Value)] = [
            (Self.fieldBackground, .color(red)), (Self.textBackground, .color(blue)),
            (Self.characterSpacing, .number(4)), (Self.secureText, .bool(true)), (Self.spellcheckBar, .bool(true)),
        ]
        for edit in edits {
            let start = try driver(edit.tag).start
            let node = try #require(document.graph.node(start.node))
            let type = try #require(registry.ports(for: node).input("value")?.type)
            let value = try #require(edit.value.coerced(to: type), "tag \(edit.tag) takes \(type)")
            document.graph.update(start.node) { $0.inputs["value"] = value }
        }
        // A button stands in for a tap: it pulses Begin Editing through its driver.
        let begin = try driver(Self.beginEditing).start.node
        let button = document.graph.add(PatchNode(kind: PatchKind.button))
        document.graph.connect(from: .init(node: button, port: "pressed"), to: .init(node: begin, port: "value"))
        let endTag = try #require(inputs.first { $0.name == "End Editing" }?.tag)
        let end = try driver(endTag).start.node
        let dismiss = document.graph.add(PatchNode(kind: PatchKind.button))
        document.graph.connect(from: .init(node: dismiss, port: "pressed"), to: .init(node: end, port: "value"))
        let reopened = try PaperModel.Document.decode(from: document.encoded())
        let layer = try #require(reopened.screen.find(layerID))
        for property in [LayerProperty.textBackground, .secureText, .characterSpacing] {
            #expect(layer.applicable.contains(property), "\(property) shows in the Inspector")
        }

        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 1 / 60)
        var shown = try #require(runtime.resolved.find(layerID))
        #expect(shown.value(.fill) == .color(red))
        #expect(shown.value(.textBackground) == .color(blue))
        #expect(shown.value(.characterSpacing) == .number(4))
        #expect(shown.value(.secureText) == .bool(true))
        #expect(runtime.inputValues(field) == [.bool(true)])
        #expect(!runtime.keyboardSpellcheck)

        runtime.press(control: button)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.isEditingText)
        #expect(runtime.keyboardSpellcheck)
        runtime.send(.text("hunter2"))
        runtime.tick(dt: 1 / 60)
        shown = try #require(runtime.resolved.find(layerID))
        #expect(shown.value(.text) == .text("hunter2"))
        #expect(shown.fieldDisplayText == "•••••••")
        #expect(runtime.outputValue(typedText) == .text("•••••••"))

        let mask = try driver(Self.secureText).start.node
        let spelling = try driver(Self.spellcheckBar).start.node
        var changed = reopened
        changed.graph.update(mask) { $0.inputs["value"] = .bool(false) }
        changed.graph.update(spelling) { $0.inputs["value"] = .bool(false) }
        runtime.update(document: changed)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(typedText) == .text("hunter2"))
        #expect(runtime.keyboardSpellcheck)
        runtime.send(.submit)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.isEditingText && runtime.keyboardSpellcheck)
        runtime.press(control: dismiss)
        runtime.tick(dt: 1 / 60)
        #expect(!runtime.isEditingText && !runtime.keyboardSpellcheck)
        runtime.press(control: button)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.isEditingText && !runtime.keyboardSpellcheck)
    }
}
