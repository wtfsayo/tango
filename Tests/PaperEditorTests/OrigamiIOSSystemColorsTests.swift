import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@MainActor
@Suite struct OrigamiIOSSystemColorsTests {
    @Test func appearanceFollowsTheDeviceOnlyThroughACable() throws {
        var graph = Graph()
        let device = graph.add(PatchNode(kind: "origamiDeviceInfo"))
        let fixed = graph.add(PatchNode(kind: "origamiIOSSystemColors", inputs: ["color": .number(20)]))
        let adaptive = graph.add(PatchNode(kind: "origamiIOSSystemColors", inputs: ["color": .number(20)]))
        graph.connect(from: .init(node: device, port: "appearance"), to: .init(node: adaptive, port: "appearance"))
        let document = try PaperModel.Document.decode(from: PaperModel.Document(graph: graph).encoded())
        let runtime = Runtime(document: document)
        func fill(_ alpha: Double) -> Value {
            .color(ColorValue(red: 120.0 / 255, green: 120.0 / 255, blue: 128.0 / 255, alpha: alpha))
        }
        for dark in [false, true, false] {
            runtime.setDevice("device.dark", .bool(dark))
            runtime.tick(dt: 0)
            #expect(runtime.outputValue(.init(node: fixed, port: "color")) == fill(0.2))
            #expect(runtime.outputValue(.init(node: adaptive, port: "color")) == fill(dark ? 0.36 : 0.2))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
    func everyColorAndAppearanceMatchesReopenedStockGraph() throws {
        let folder = try #require(try OrigamiFixture.stockFolders()["ios.iOSSystemColors"])
        let (source, imported) = try OrigamiFixture.stock(in: folder, drivingInputs: true)
        let instance = try #require(source.rootPatches[42])
        let definition = try #require(PatchRegistry.standard.library.first { $0.name == "iOS System Colors" })
        let native = PatchNode(kind: definition.kind)
        try #require(!imported.graph.nodes.contains { $0.kind == native.kind })
        let ports = PatchRegistry.standard.ports(for: native)
        try #require(ports.inputs.map(\.name) == instance.inputs.map(\.name))
        try #require(ports.outputs.map(\.name) == instance.outputs.map(\.name))
        let output = try #require(instance.outputs.first)
        #expect(ports.outputs[0].type == output.signalType)
        #expect(ports.outputs[0].defaultValue == output.defaultValue)
        let reference = try #require(source.routedOutputs[42]?[output.id])
        let result = PortRef(node: native.id, port: ports.outputs[0].id)
        var document = imported
        document.graph.add(native)
        var drivers: [NodeID] = []
        var budget = OrigamiFlatbuffer.EnumBudget()
        for (index, input) in instance.inputs.enumerated() {
            let port = ports.inputs[index]
            #expect(port.type == input.signalType)
            #expect(port.defaultValue == input.defaultValue)
            let table = try #require(input.enumPort)
            try #require(try source.buffer.enumOptions(table, budget: &budget) == port.options)
            let driver = try #require(source.nodes[OrigamiFixture.stockDriver(index).patch])
            drivers.append(driver.id)
            document.graph.connect(from: .init(node: driver.id, port: "value"), to: .init(node: native.id, port: port.id))
        }
        document = try PaperModel.Document.decode(from: document.encoded())
        let runtime = Runtime(document: document)
        func compare(_ color: Double, _ appearance: Double) throws {
            document.graph.update(drivers[0]) { $0.inputs["value"] = .number(color) }
            document.graph.update(drivers[1]) { $0.inputs["value"] = .number(appearance) }
            runtime.update(document: document)
            for dark in [false, true] {
                runtime.setDevice("device.dark", .bool(dark))
                runtime.tick(dt: 0)
                let expected = try #require(runtime.outputValue(reference))
                #expect(runtime.outputValue(result) == expected, "Color \(color), appearance \(appearance), device dark \(dark)")
            }
        }
        for color in ports.inputs[0].options.indices {
            for appearance in ports.inputs[1].options.indices {
                try compare(Double(color), Double(appearance))
            }
        }
        try compare(-1, 2)
        try compare(100, -1)
        try compare(8.999999, 0.999999)
    }
}
