import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@MainActor
@Suite struct OrigamiMaterialEaseCurvesTests {
    @Test func authoredCurvesRetargetAndKeepTimeAcrossEquivalentPresets() throws {
        var graph = Graph()
        let two = graph.add(PatchNode(kind: "origamiMaterial2EaseCurves", inputs: ["duration": .number(0.5), "type": .number(1)]))
        let three = graph.add(PatchNode(kind: "origamiMaterial3EaseCurves", inputs: ["duration": .number(0), "easing": .number(1)]))
        var document = try PaperModel.Document.decode(from: PaperModel.Document(graph: graph).encoded())
        let runtime = Runtime(document: document)
        func progress(_ id: NodeID) -> Value? { runtime.outputValue(.init(node: id, port: "progress")) }
        func frames(_ count: Int) {
            runtime.update(document: document)
            for _ in 0..<count { runtime.tick(dt: 0.0625) }
        }
        frames(1)
        for id in [two, three] { document.graph.update(id) { $0.inputs["number"] = .number(1) } }
        frames(2)
        // Long 2 lasts the same 0.5 s as Emphasized; Standard and Emphasized share handles.
        document.graph.update(three) { $0.inputs["duration"] = .number(15); $0.inputs["easing"] = .number(4) }
        frames(3)
        let decelerate = OrigamiBezier(x1: 0, y1: 0, x2: 0.2, y2: 1)
        let emphasized = OrigamiBezier(x1: 0.2, y1: 0, x2: 0, y2: 1)
        #expect(progress(two) == .number(decelerate.progress(0.5)))
        #expect(progress(three) == .number(emphasized.progress(0.5)))
        #expect(runtime.outputValue(.init(node: three, port: "path")) == .point(emphasized.point(0.5)))
        document.graph.update(two) { $0.inputs["number"] = .number(-2); $0.inputs["duration"] = .number(0) }
        frames(1)
        #expect(progress(two) == .number(-2))
        frames(3)
        #expect(progress(three) == .number(1))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil), arguments: [2, 3])
    func stockAndNativeThroughTime(version: Int) throws {
        let folder = try #require(try OrigamiFixture.stockFolders()["material.Material\(version)EaseCurves"])
        let (source, imported) = try OrigamiFixture.stock(in: folder, drivingInputs: true)
        let instance = try #require(source.rootPatches[42])
        let definition = try #require(PatchRegistry.standard.library.first { $0.name == "Material \(version) Ease Curves" })
        let native = PatchNode(kind: definition.kind)
        try #require(!imported.graph.nodes.contains { $0.kind == native.kind })
        let ports = PatchRegistry.standard.ports(for: native)
        try #require(ports.inputs.map(\.name) == instance.inputs.map(\.name))
        try #require(ports.outputs.map(\.name) == instance.outputs.map(\.name))
        var document = imported
        document.graph.add(native)
        var drivers: [NodeID] = []
        var budget = OrigamiFlatbuffer.EnumBudget()
        for (index, port) in ports.inputs.enumerated() {
            let input = instance.inputs[index]
            #expect(input.signalType == port.type)
            #expect(input.defaultValue == port.defaultValue)
            if let table = input.enumPort {
                #expect(try source.buffer.enumOptions(table, budget: &budget) == port.options)
            }
            let driver = try #require(source.nodes[OrigamiFixture.stockDriver(index).patch])
            drivers.append(driver.id)
            document.graph.connect(from: .init(node: driver.id, port: "value"), to: .init(node: native.id, port: port.id))
        }
        var comparisons: [(PortRef, PortRef)] = []
        for (port, output) in zip(ports.outputs, instance.outputs) {
            #expect(output.signalType == port.type)
            let reference = try #require(source.routedOutputs[42]?[output.id])
            comparisons.append((PortRef(node: native.id, port: port.id), reference))
        }
        document = try PaperModel.Document.decode(from: document.encoded())
        let runtime = Runtime(document: document)
        func drive(_ number: Double, _ duration: Double, _ curve: Double, frames: Int = 4) throws {
            for (driver, value) in zip(drivers, [number, duration, curve]) {
                document.graph.update(driver) { $0.inputs["value"] = .number(value) }
            }
            runtime.update(document: document)
            for frame in 0..<frames {
                runtime.tick(dt: 1 / 64)
                for (actual, reference) in comparisons {
                    let expected = try #require(runtime.outputValue(reference))
                    #expect(runtime.outputValue(actual) == expected, "\(number), \(duration), \(curve), frame \(frame)")
                }
            }
        }
        try drive(-3, 1, 0)
        try drive(8, 1, 0)
        try drive(8, 1, 2)
        try drive(8, 0, 2)
        let durations: [Double] = version == 2 ? [0.4, 0.25, 0.5, 0.125, 0, -1] : (0..<22).map { Double($0) }
        for (index, duration) in durations.enumerated() {
            try drive(index.isMultiple(of: 2) ? 5 : -4, duration, Double(index % ports.inputs[2].options.count))
        }
        try drive(1, -2, -1)
        try drive(2, 1.99, 1.999999)
        try drive(0, version == 2 ? 0.25 : 80, 80, frames: 68)
    }
}
