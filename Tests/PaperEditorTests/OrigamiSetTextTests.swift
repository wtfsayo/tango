import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiSetTextTests {
    private struct Field {
        var document: PaperModel.Document
        let layer: LayerID
        let input: NodeID
        let setText: PortRef
        let text: PortRef
        let viewText: PortRef

        init() throws {
            var source = OrigamiGraph(data: Data(), assets: [:])
            source.patchOrder = [1]
            source.patches[1] = .init(builtin: 7010, prototype: "builtin.layer.textInput", name: "Field", inputs: [
                .init(id: 11, name: "Text", defaultValue: .text("Seed"), type: 11, tag: 12),
                .init(id: 12, name: "Replace", type: 5, subtype: 1, tag: 303),
                .init(id: 13, name: "Keyboard Type", defaultValue: .number(4), type: 6, subtype: 2, tag: 304),
            ], outputs: [.init(id: 14, name: "Text", type: 11, tag: 1001)])
            try source.createNodes()
            var cables: [Connection] = []
            source.connectPresentation(cables: &cables)
            let field = try #require(source.layers[1])
            let view = try #require(source.nodes[1])
            layer = field.id
            text = try #require(source.routedOutputs[1]?[14])
            input = text.node
            setText = try #require(source.routedInputs[1]?[12])
            viewText = PortRef(node: view.id, port: try #require(source.ports[1]?[11]))
            document = PaperModel.Document(screen: Layer(kind: .screen, children: [field]),
                                           graph: Graph(nodes: source.generated + [view], connections: cables))
        }

        mutating func button(_ port: String) -> NodeID {
            let id = document.graph.add(PatchNode(kind: PatchKind.button))
            document.graph.connect(from: .init(node: id, port: "pressed"), to: .init(node: input, port: port))
            return id
        }

        func reopen() throws -> Runtime {
            Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        }
    }

    @Test func setTextSamplesTheLiveCableAndWinsOverTypingAndReturn() throws {
        var field = try Field()
        let set = field.button(field.setText.port)
        let begin = field.button("focus"), end = field.button("dismiss"), clear = field.button("clear")
        let info = field.document.graph.add(PatchNode(kind: "textInputInfo"))
        let source = field.document.graph.add(PatchNode(kind: "value", inputs: ["value": .text("First")], valueType: .text))
        field.document.graph.connect(from: .init(node: source, port: "value"), to: field.viewText)
        let runtime = try field.reopen()
        func tick() { runtime.tick(dt: 1 / 60) }
        func edit(_ string: String) {
            var document = runtime.document
            document.graph.update(source) { $0.inputs["value"] = .text(string) }
            runtime.update(document: document)
        }
        func expectText(_ string: String) {
            #expect(runtime.outputValue(field.text) == .text(string))
            #expect(runtime.resolved.find(field.layer)?.value(.text) == .text(string))
        }
        tick()
        expectText("First")
        edit("Second")
        runtime.press(control: begin)
        tick()
        edit("Third")
        tick()
        expectText("Second")
        runtime.send(.text("!"))
        tick()
        expectText("Second!")
        var document = runtime.document
        document.graph.update(field.input) { $0.inputs["keyboardType"] = .number(7) }
        runtime.update(document: document)
        runtime.send(.text("ignored"))
        runtime.send(.submit)
        runtime.press(control: set)
        tick()
        expectText("Third")
        #expect(runtime.outputValue(.init(node: field.input, port: "submitted")) == .pulse(false))
        #expect(runtime.isEditingText)
        #expect(runtime.outputValue(.init(node: info, port: "keyboardType")) == .number(4))
        edit("Fourth")
        runtime.press(control: set)
        tick()
        expectText("Fourth")
        #expect(runtime.outputValue(.init(node: info, port: "keyboardType")) == .number(7))
        runtime.press(control: clear)
        tick()
        #expect(runtime.resolved.find(field.layer)?.value(.text) == .text(""))
        #expect(runtime.outputValue(field.text) == .text("Fourth"))
        tick()
        expectText("")
        runtime.press(control: end)
        runtime.press(control: set)
        tick()
        expectText("Fourth")
        #expect(!runtime.isEditingText)
        edit("Fifth")
        tick()
        expectText("Fourth")
        runtime.restart()
        tick()
        expectText("Fifth")
    }

    @Test func onlyPulsedRowsLatchAndRemovedRowsLoseState() throws {
        var field = try Field()
        let button = field.document.graph.add(PatchNode(kind: PatchKind.button))
        let pulses = field.document.graph.add(PatchNode(kind: "loopBuilder", valueType: .pulse, inputCount: 2))
        field.document.graph.connect(from: .init(node: button, port: "pressed"), to: .init(node: pulses, port: "value1"))
        field.document.graph.connect(from: .init(node: pulses, port: "loop"), to: field.setText)
        let runtime = try field.reopen()
        runtime.press(control: button)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(field.text) == [.text("Seed"), .text("Seed")])
        var document = runtime.document
        document.screen.children[0].set(.text, .text("Next"))
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(field.text) == [.text("Next"), .text("Seed")])
        #expect(runtime.resolved.children.map { $0.value(.text) } == [.text("Next"), .text("Seed")])
        #expect(!runtime.isEditingText)
        var single = document
        single.graph.disconnect(input: field.setText)
        runtime.update(document: single)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(field.text) == [.text("Next")])
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(field.text) == [.text("Next"), .text("Next")])
    }

    @Test func scalarSetSamplesEachTextRowAndFocusGoesToOneRow() throws {
        var field = try Field()
        let set = field.button(field.setText.port)
        let focus = field.button("focus")
        let texts = field.document.graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .text("A"), "value1": .text("B"),
        ], valueType: .text, inputCount: 2))
        field.document.graph.connect(from: .init(node: texts, port: "loop"), to: field.viewText)
        let runtime = try field.reopen()
        runtime.press(control: focus)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: field.input, port: "editing")) == [.bool(true), .bool(false)])
        runtime.send(.text("!"))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(field.text) == [.text("A!"), .text("B")])
        var document = runtime.document
        document.graph.update(texts) { $0.inputs = ["value0": .text(""), "value1": .text("C")] }
        runtime.update(document: document)
        runtime.press(control: set)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(field.text) == [.text(""), .text("C")])
        document.graph.update(texts) { $0.inputs["value1"] = .text("D") }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.resolved.children.map { $0.value(.text) } == [.text(""), .text("C")])
    }

    @Test func nativeTextCableKeepsControlDuringTyping() throws {
        let layer = Layer(kind: .textField)
        let input = PatchNode(kind: "textInput", layerID: layer.id)
        #expect(PatchRegistry.standard.ports(for: input).input("setText") == nil)
        let view = PatchNode.view(of: layer.id)
        var graph = Graph(nodes: [input, view])
        let button = graph.add(PatchNode(kind: PatchKind.button))
        let source = graph.add(PatchNode(kind: "value", inputs: ["value": .text("Driven")], valueType: .text))
        graph.connect(from: .init(node: button, port: "pressed"), to: .init(node: input.id, port: "focus"))
        graph.connect(from: .init(node: source, port: "value"), to: .init(node: view.id, port: "text"))
        let runtime = Runtime(document: PaperModel.Document(screen: Layer(kind: .screen, children: [layer]), graph: graph))
        runtime.press(control: button)
        runtime.tick(dt: 0)
        runtime.send(.text("typed"))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: input.id, port: "text")) == .text("typed"))
        #expect(runtime.resolved.find(layer.id)?.value(.text) == .text("Driven"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
    func materialFieldReceivesItsBindingAfterReopen() throws {
        let (graph, imported) = try OrigamiFixture.stock("material.TextField")
        let field = try #require(graph.patches.first { $0.value.builtin == 7010 })
        let port = try #require(field.value.inputs.first { $0.tag == 303 })
        let cable = try #require(graph.connections.first { $0.2 == field.key && $0.3 == port.id })
        #expect(graph.patches[cable.0]?.prototype == "builtin.layer.binding")
        let binding = try #require(graph.nodes[cable.0])
        let set = try #require(graph.routedInputs[field.key]?[port.id])
        let view = try #require(graph.nodes[field.key])
        var document = try PaperModel.Document.decode(from: imported.encoded())
        #expect(document.graph.connection(into: set)?.from == PortRef(node: binding.id, port: "value"))
        // Replace the two sources before the binding patches, leaving both imported cables intact.
        let text = try #require(document.graph.connection(into: .init(node: view.id, port: "text"))?.from)
        let button = document.graph.add(PatchNode(kind: PatchKind.button))
        document.graph.connect(from: .init(node: button, port: "pressed"), to: .init(node: binding.id, port: "value"))
        document.graph.disconnect(input: .init(node: text.node, port: "value"))
        document.graph.update(text.node) { $0.inputs["value"] = .text("Sampled") }
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.press(control: button)
        runtime.tick(dt: 1 / 60)
        document.graph.update(text.node) { $0.inputs["value"] = .text("Next") }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        let output = PortRef(node: set.node, port: "text")
        #expect(runtime.outputValue(output) == .text("Sampled"))
        runtime.press(control: button)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(output) == .text("Next"))
    }
}
