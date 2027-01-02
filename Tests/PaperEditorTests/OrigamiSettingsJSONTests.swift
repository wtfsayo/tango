import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@MainActor
@Suite struct OrigamiSettingsJSONTests {
    private let accent = Value.color(ColorValue(red: 0.75, green: 0.125, blue: 0.5, alpha: 0.25))
    private let accentChannels = Value.object([
        "X": .number(0.75), "Y": .number(0.125), "Z": .number(0.5), "W": .number(0.25),
    ])

    @Test func libraryPatchStoresChannelsAndRejectsIncompatibleCables() throws {
        let definition = try #require(PatchRegistry.standard.library.first { $0.name == "Settings JSON" })
        var graph = Graph()
        let settings = graph.add(PatchNode(kind: definition.kind))
        let result = PortRef(node: settings, port: "json")
        let runtime = Runtime(document: PaperModel.Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(result) == .object([
            "Foo": .number(1), "Bar": .object(["X": .number(1), "Y": .number(1), "Z": .number(1), "W": .number(1)]),
        ]))

        graph.update(settings) { $0.inputs = ["foo": .number(-7.75), "bar": accent] }
        let wrong = graph.add(PatchNode(kind: "value", inputs: ["value": .text("invalid")], valueType: .text))
        let text = PortRef(node: wrong, port: "value")
        for id in ["foo", "bar"] {
            let input = PortRef(node: settings, port: id)
            #expect(!runtime.registry.canConnect(from: text, to: input, in: graph))
            graph.connect(from: text, to: input)
        }
        let reopened = try PaperModel.Document.decode(from: PaperModel.Document(graph: graph).encoded())
        runtime.update(document: reopened)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(result) == .object(["Foo": .number(-7), "Bar": accentChannels]))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
    func editedLiteralsAndCabledLoopsMatchReopenedStock() throws {
        let folder = try #require(try OrigamiFixture.stockFolders()["origami.SettingsJSON"])
        let (source, imported) = try OrigamiFixture.stock(in: folder, drivingInputs: true)
        let instance = try #require(source.rootPatches[42])
        let output = try #require(instance.outputs.first { $0.tag == 100 })
        let stock = try #require(source.routedOutputs[42]?[output.id])
        let native = PatchNode(kind: "origamiSettingsJSON", inputs: ["foo": .number(8.999999), "bar": accent])
        try #require(!imported.graph.nodes.contains { $0.kind == native.kind })
        let ports = PatchRegistry.standard.ports(for: native)
        try #require(ports.inputs.map(\.name) == instance.inputs.map(\.name))
        try #require(ports.inputs.map(\.type) == instance.inputs.compactMap(\.signalType))
        try #require(ports.outputs.map(\.name) == instance.outputs.map(\.name))
        try #require(ports.outputs.map(\.type) == [.json] && output.type == 13)
        let result = PortRef(node: native.id, port: "json")
        var document = imported
        document.graph.add(native)
        let foo = try #require(source.nodes[OrigamiFixture.stockDriver(0).patch]).id
        let bar = try #require(source.nodes[OrigamiFixture.stockDriver(1).patch]).id
        let defaults = Runtime(document: try PaperModel.Document.decode(from: imported.encoded()))
        defaults.tick(dt: 0)
        let white = Value.object(["X": .number(1), "Y": .number(1), "Z": .number(1), "W": .number(1)])
        #expect(defaults.outputValue(stock) == .object(["Foo": .number(1), "Bar": white]))
        document.graph.update(foo) { $0.inputs["value"] = .number(8.999999) }
        document.graph.update(bar) { $0.inputs["value"] = accent }

        func compare(_ expected: [Value]) throws {
            let reopened = try PaperModel.Document.decode(from: document.encoded())
            let runtime = Runtime(document: reopened)
            runtime.tick(dt: 0)
            #expect(runtime.outputValues(stock) == expected)
            #expect(runtime.outputValues(result) == expected)
        }
        try compare([.object(["Foo": .number(9), "Bar": accentChannels])])

        document.graph.connect(from: .init(node: foo, port: "value"), to: .init(node: native.id, port: "foo"))
        document.graph.connect(from: .init(node: bar, port: "value"), to: .init(node: native.id, port: "bar"))
        let colors = document.graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .color(.clear), "value1": accent],
                                                  valueType: .color, inputCount: 2))
        document.graph.connect(from: .init(node: colors, port: "loop"), to: .init(node: bar, port: "value"))
        let clear = Value.object(["X": .number(0), "Y": .number(0), "Z": .number(0), "W": .number(0)])
        try compare([.object(["Foo": .number(9), "Bar": clear]), .object(["Foo": .number(9), "Bar": accentChannels])])

        let indices = document.graph.add(PatchNode(kind: "loopBuilder", inputs: [
            "value0": .number(-5.75), "value1": .number(12), "value2": .number(3.25),
        ], valueType: .number, inputCount: 3))
        document.graph.connect(from: .init(node: indices, port: "loop"), to: .init(node: foo, port: "value"))
        try compare([
            .object(["Foo": .number(-5), "Bar": clear]), .object(["Foo": .number(12), "Bar": accentChannels]),
            .object(["Foo": .number(3), "Bar": clear]),
        ])
    }
}
