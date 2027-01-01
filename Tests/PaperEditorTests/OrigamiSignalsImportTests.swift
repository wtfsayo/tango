import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Option Picker and Repeating Pulse import as patches that keep their source
/// cardinality and timing (builtins 4000 and 4008).
@Suite struct OrigamiSignalsImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    private func imported(_ patches: [UInt64: OrigamiGraph.SourcePatch], values: [UInt64: Value] = [:]) throws -> OrigamiGraph {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = patches
        graph.patchOrder = patches.keys.sorted()
        graph.values = values
        try graph.createNodes()
        try graph.prepareSignals()
        return graph
    }

    @Test func importedKeyboardMatchesRawKeysPerCopyAfterReopening() throws {
        let source = try imported([
            1: .init(builtin: 5004, prototype: "builtin.keyboard", name: "Keyboard",
                     inputs: [Port(id: 11, name: "Key", type: 11)],
                     outputs: [Port(id: 12, name: "Down", type: 5)]),
        ])
        let keyboard = try #require(source.nodes[1])
        let input = try #require(source.ports[1]?[11])
        let output = try #require(source.ports[1]?[12])
        let keys = [" ", "\r", "\u{F700}", "A", "a", "", "é", "e\u{301}"]
        let values = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ("value\($0.offset)", Value.text($0.element)) })
        let loop = PatchNode(kind: "loopBuilder", inputs: values, valueType: .text, inputCount: keys.count)
        var graph = Graph(nodes: [keyboard, loop])
        graph.connect(from: .init(node: loop.id, port: "loop"), to: .init(node: keyboard.id, port: input))
        let doc = PaperModel.Document(graph: graph)
        let runtime = Runtime(document: try PaperModel.Document.decode(from: doc.encoded()))
        func down() -> [Value] {
            runtime.tick(dt: 1 / 60)
            return runtime.outputValues(.init(node: keyboard.id, port: output))
        }
        let idle = Array(repeating: Value.bool(false), count: keys.count)
        #expect(down() == idle)
        for (index, key) in keys.enumerated() {
            runtime.send(.keyDown(key))
            var expected = idle
            if !key.isEmpty { expected[index] = .bool(true) }
            #expect(down() == expected)
            #expect(down() == expected)
            runtime.send(.keyUp(key))
            #expect(down() == idle)
        }
    }

    @Test func propertyCombinerInterpolatesAtFullProgress() throws {
        let source = try imported([
            1: .init(builtin: 4018, prototype: "builtin.combiner", name: "Position",
                     inputs: [Port(id: 11, name: "Progress", defaultValue: .number(0), type: 0, tag: 1),
                              Port(id: 12, name: "Position X", type: 0, tag: 3),
                              Port(id: 13, name: "Type", defaultValue: .number(0), type: 6, tag: 4),
                              Port(id: 14, name: "Start Value", defaultValue: .number(100), type: 0, tag: 2)],
                     outputs: [Port(id: 15, name: "", type: 0, tag: 100)]),
        ], values: [11: .number(1), 12: .number(0.1)])
        let combiner = try #require(source.nodes[1])
        let output = try #require(source.ports[1]?[15])
        #expect(source.warnings.isEmpty)
        let runtime = Runtime(document: PaperModel.Document(graph: Graph(nodes: [combiner])))
        runtime.tick(dt: 0)
        // The subtraction rounds before adding the start back, unlike returning 0.1 directly.
        #expect(runtime.outputValue(.init(node: combiner.id, port: output)) == .number(0.09999999999999432))
    }

    @Test func fixedDimensionCombinerKeepsEditableOffsetAndProgress() throws {
        let source = try imported([
            1: .init(builtin: 4018, prototype: "builtin.combiner", name: "Size",
                     inputs: [Port(id: 11, name: "Progress", type: 0, tag: 1),
                              Port(id: 12, name: "Start Value", type: 16, tag: 2),
                              Port(id: 13, name: "Size H", type: 16, tag: 3),
                              Port(id: 14, name: "Type", type: 6, tag: 4)],
                     outputs: [Port(id: 15, name: "", type: 16, tag: 100)]),
        ], values: [12: .number(40), 13: .number(12), 14: .number(0)])
        var combiner = try #require(source.nodes[1])
        let mode = try #require(source.ports[1]?[14])
        let progress = try #require(source.ports[1]?[11])
        let output = try #require(source.ports[1]?[15])
        combiner.inputs[mode] = .number(1)
        var graph = Graph(nodes: [combiner])
        let driver = graph.add(PatchNode(kind: "value", inputs: ["value": .number(1.5)]))
        graph.connect(from: .init(node: driver, port: "value"), to: .init(node: combiner.id, port: progress))
        let document = PaperModel.Document(graph: graph)
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: combiner.id, port: output)) == .number(58))
    }

    @Test func gameControllerSignalsRemainEditableAfterReopening() throws {
        let outputs = [
            Port(id: 11, name: "L1", type: 5), Port(id: 12, name: "R1", type: 5),
            Port(id: 13, name: "L3", type: 5), Port(id: 14, name: "R3", type: 5),
            Port(id: 15, name: "Home", type: 5), Port(id: 16, name: "Menu", type: 5),
            Port(id: 17, name: "Options", type: 5, subtype: 1),
            Port(id: 18, name: "Acceleration", type: 2), Port(id: 19, name: "Rotation Rate", type: 2),
        ]
        let source = try imported([
            1: .init(builtin: 5012, prototype: "builtin.gameController", name: "Game Controller",
                     inputs: [], outputs: outputs),
        ])
        let controller = try #require(source.nodes[1])
        let ports = PatchRegistry.standard.ports(for: controller)
        for output in outputs {
            let key = try #require(source.ports[1]?[output.id])
            let port = try #require(ports.output(key))
            #expect(port.name == output.name)
            #expect(port.type == output.signalType)
        }
        let acceleration = try #require(source.ports[1]?[18])
        let split = PatchNode(kind: "split3D")
        let cable = Connection(from: .init(node: controller.id, port: acceleration), to: .init(node: split.id, port: "vector"))
        let document = PaperModel.Document(graph: Graph(nodes: [controller, split], connections: [cable]))
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        #expect(runtime.hardwareRequests[controller.id] == .controller(index: 0))
        let reading: Value = .array([.number(0.1), .number(0.2), .number(-1.5)])
        runtime.setDevice(HardwareRequest.key(controller.id, acceleration), reading)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: split.id, port: "z")) == [.number(-1.5)])
    }

    @Test func simultaneousPulsesSelectFirstImportedOptionButLastNativeOption() throws {
        let source = try imported([
            1: .init(builtin: 4012, prototype: "builtin.indexSwitch", name: "Option Switch",
                     inputs: (0..<4).map { Port(id: UInt64(11 + $0), name: "Set to \($0)", type: 5, subtype: 1) },
                     outputs: [Port(id: 15, name: "Option", type: 6)]),
        ])
        let selection = try #require(source.nodes[1])
        let option = try #require(source.ports[1]?[15])
        var graph = Graph(nodes: [selection])
        let native = graph.add(PatchNode(kind: "optionSwitch", inputCount: 4))
        let single = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("a")]))
        let simultaneous = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("b")]))
        for index in 1...3 {
            let port = try #require(source.ports[1]?[UInt64(11 + index)])
            let pulse = PortRef(node: index == 3 ? single : simultaneous, port: "pressed")
            graph.connect(from: pulse, to: .init(node: selection.id, port: port))
            graph.connect(from: pulse, to: .init(node: native, port: "set\(index)"))
        }
        let runtime = Runtime(document: PaperModel.Document(graph: graph))
        runtime.tick(dt: 0)
        runtime.send(.keyDown("a"))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: selection.id, port: option)) == .number(3))
        runtime.send(.keyUp("a"))
        runtime.send(.keyDown("b"))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: selection.id, port: option)) == .number(1))
        #expect(runtime.outputValue(.init(node: native, port: "option")) == .number(2))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: selection.id, port: option)) == .number(1))
    }

    @Test(arguments: [25, 30, 41, 100, 101])
    func widePickerRetainsItsLastChoiceAfterReopening(count: Int) throws {
        let option = Port(id: 1, name: "Index", defaultValue: .number(Double(count - 1)), type: 6, tag: 1)
        let choices = (0..<count).map { Port(id: UInt64(2 + $0), name: "", defaultValue: .number(Double($0)), type: 0) }
        let graph = try imported([
            1: .init(builtin: 4000, prototype: "builtin.multiplexer", name: "Hue",
                     inputs: [option] + choices, outputs: [Port(id: 200, name: "", type: 0, tag: 2)])
        ])
        #expect(graph.warnings.contains { $0.contains("more inputs") } == (count > 100))
        let picker = try #require(graph.nodes[1])
        let last = min(count, 100) - 1
        var document = PaperModel.Document(graph: Graph(nodes: [picker]))
        document.graph.update(picker.id) { $0.inputs["value\(last)"] = .number(42.25) }
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: picker.id, port: "value")) == .number(42.25))
    }

    @Test func optionPickerAndRepeatingPulseImportAsTheirOrigamiPatches() throws {
        let graph = try imported([
            1: .init(builtin: 4000, prototype: "builtin.multiplexer", name: "Option Picker",
                     inputs: [Port(id: 11, name: "Option", defaultValue: .number(0), type: 6),
                              Port(id: 12, name: "", defaultValue: .number(0), type: 6),
                              Port(id: 13, name: "", defaultValue: .number(0), type: 6)],
                     outputs: [Port(id: 14, name: "", defaultValue: .number(0), type: 6)]),
            2: .init(builtin: 4000, prototype: "builtin.multiplexer", name: "Text Option Picker",
                     inputs: [Port(id: 31, name: "Option", defaultValue: .number(0), type: 6),
                              Port(id: 32, name: "", defaultValue: .text(""), type: 11),
                              Port(id: 33, name: "", defaultValue: .text(""), type: 11)],
                     outputs: [Port(id: 34, name: "", defaultValue: .text(""), type: 11)]),
            3: .init(builtin: 4008, prototype: "builtin.repeatingPulse", name: "Repeating Pulse",
                     inputs: [Port(id: 41, name: "Frequency", defaultValue: .number(1), type: 0)],
                     outputs: [Port(id: 42, name: "", defaultValue: .bool(false), type: 5, subtype: 1)]),
            4: .init(builtin: 4005, prototype: "builtin.pulse", name: "Pulse",
                     inputs: [Port(id: 51, name: "On / Off", defaultValue: .bool(false), type: 5)],
                     outputs: [Port(id: 52, name: "Turned On", defaultValue: .bool(false), type: 5, subtype: 1),
                               Port(id: 53, name: "Turned Off", defaultValue: .bool(false), type: 5, subtype: 1)]),
        ], values: [33: .text("Second"), 41: .number(0.25), 51: .bool(true)])

        let picker = try #require(graph.nodes[1])
        #expect(picker.kind == "origamiOptionPicker" && picker.valueType == .number)
        #expect(picker.inputCount == 2)
        #expect(graph.ports[1]?[11] == "option" && graph.ports[1]?[12] == "value0"
            && graph.ports[1]?[13] == "value1" && graph.ports[1]?[14] == "value")
        #expect(picker.inputs["option"] == .number(0))
        #expect(picker.inputs["value0"] == .number(0) && picker.inputs["value1"] == .number(0))

        let text = try #require(graph.nodes[2])
        #expect(text.kind == "origamiOptionPicker" && text.valueType == .text)
        #expect(text.inputs["value0"] == .text("") && text.inputs["value1"] == .text("Second"))

        let pulse = try #require(graph.nodes[3])
        #expect(pulse.kind == "origamiRepeatingPulse")
        #expect(graph.ports[3]?[41] == "interval" && graph.ports[3]?[42] == "pulse")
        #expect(pulse.inputs["interval"] == .number(0.25))

        let edge = try #require(graph.nodes[4])
        #expect(edge.kind == "origamiPulse")
        #expect(graph.ports[4]?[51] == "value" && graph.ports[4]?[52] == "turnedOn" && graph.ports[4]?[53] == "turnedOff")
        #expect(edge.inputs["value"] == .bool(true))
    }
}

// Point TANGO_ORIGAMI_EXAMPLES at Origami's WelcomeWindowExternal directory.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"] != nil))
struct OrigamiLoopIndexImportTests {
    private func openLoopIndex() throws -> Runtime {
        let path = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"])
        let file = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("Loop_Index.origami")
        let document = try OrigamiImport.load(Data(contentsOf: file)).package.document
        let runtime = Runtime(document: document)
        runtime.advance(seconds: 0.1)
        return runtime
    }

    private func cards(_ runtime: Runtime) throws -> [ResolvedLayer] {
        let page = try #require(runtime.resolved.children.first?.children.first { $0.isScreenContent })
        let layout = try #require(page.children.first)
        return layout.children.filter { $0.name == "Card" }
    }

    @Test func loopIndexAlternatesItsPickerRowCountWithTheRepeatingPulse() throws {
        let runtime = try openLoopIndex()
        let picker = try #require(runtime.document.graph.nodes.first { $0.kind == "origamiOptionPicker" })
        let pulse = try #require(runtime.document.graph.nodes.first { $0.kind == "origamiRepeatingPulse" })
        #expect(pulse.inputs["interval"] == .number(1))

        // The first pulse turns the switch on; the scalar option selects only the scalar input.
        #expect(runtime.outputValues(.init(node: picker.id, port: "value")) == [.number(0)])
        #expect(try cards(runtime).map(\.instance) == [0])

        // The next pulse turns it off; the loop option selects the six-item loop.
        runtime.advance(seconds: 1.1)
        #expect(runtime.outputValues(.init(node: picker.id, port: "value")) == (0..<6).map { Value.number(Double($0)) })
        let looped = try cards(runtime)
        #expect(looped.map(\.instance) == Array(0..<6))
        #expect(Set(looped.map(\.origin)).count == 6)

        // And back to one centered card.
        runtime.advance(seconds: 1.1)
        #expect(runtime.outputValues(.init(node: picker.id, port: "value")) == [.number(0)])
        #expect(try cards(runtime).map(\.instance) == [0])
    }
}
