import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@MainActor
@Suite struct OrigamiArcTransitionTests {
    @Test func authoredArcPassesThroughMiddleAndExtrapolates() throws {
        let definition = try #require(PatchRegistry.standard.library.first { $0.name == "Arc Transition" })
        var graph = Graph()
        let id = graph.add(PatchNode(kind: definition.kind, inputs: [
            "start": .number(2), "middle": .number(10), "end": .number(-6),
        ]))
        var document = try PaperModel.Document.decode(from: PaperModel.Document(graph: graph).encoded())
        let runtime = Runtime(document: document)
        func check(_ progress: Double, _ expected: Double) {
            document.graph.update(id) { $0.inputs["progress"] = .number(progress) }
            runtime.update(document: document)
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValue(.init(node: id, port: "value")) == .number(expected), "Progress: \(progress)")
        }
        check(0, 2)
        check(0.25, 8)
        check(0.5, 10)
        check(0.75, 6)
        check(1, -6)
        check(-0.25, -8)
        check(1.25, -26)
        check(.greatestFiniteMagnitude, -6)
        check(-Double.greatestFiniteMagnitude, 2)

        // Coincident endpoints still make a full arc. A flat half stays flat even outside the range.
        document.graph.update(id) { $0.inputs["end"] = .number(2) }
        check(0.75, 8)
        document.graph.update(id) { $0.inputs["middle"] = .number(2) }
        check(-1, 2)
        check(0.5, 2)
        check(2, 2)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
    func reopenedStockAndNativeShareDrivers() throws {
        let folder = try #require(try OrigamiFixture.stockFolders()["origami.ArcTransition"])
        let (source, imported) = try OrigamiFixture.stock(in: folder, drivingInputs: true)
        let instance = try #require(source.rootPatches[42])
        let output = try #require(instance.outputs.first)
        let reference = try #require(source.routedOutputs[42]?[output.id])
        let native = PatchNode(kind: "origamiArcTransition")
        try #require(!imported.graph.nodes.contains { $0.kind == native.kind })
        let ports = PatchRegistry.standard.ports(for: native)
        try #require(instance.inputs.map(\.name) == ports.inputs.map(\.name))
        #expect(instance.outputs.count == 1)
        #expect(output.signalType == .number)
        var document = imported
        document.graph.add(native)
        var drivers: [NodeID] = []
        for (index, input) in ports.inputs.enumerated() {
            let published = instance.inputs[index]
            #expect(published.signalType == input.type)
            #expect(published.defaultValue == input.defaultValue)
            let driver = try #require(source.nodes[OrigamiFixture.stockDriver(index).patch])
            drivers.append(driver.id)
            document.graph.connect(from: .init(node: driver.id, port: "value"), to: .init(node: native.id, port: input.id))
        }
        document = try PaperModel.Document.decode(from: document.encoded())
        let runtime = Runtime(document: document)
        let actual = PortRef(node: native.id, port: "value")
        let samples: [Double] = [-0.25, 0, 1e-18, 0.21, 0.5.nextDown, 0.5, 0.5.nextUp, 0.8, 1, 1.25, 1e200]
        let arcs: [(Double, Double, Double)] = [
            (0, 0, 1), (2, 10, -6), (-3, 7, -3), (8, -2, -2), (9, 9, 9), (0, 1e30, -1),
        ]
        for (start, middle, end) in arcs {
            for p in samples {
                for (driver, value) in zip(drivers, [p, start, middle, end]) {
                    document.graph.update(driver) { $0.inputs["value"] = .number(value) }
                }
                runtime.update(document: document)
                runtime.tick(dt: 1 / 60)
                let expected = try #require(runtime.outputValue(reference))
                #expect(runtime.outputValue(actual) == expected, "Progress \(p), values \(start), \(middle), \(end)")
            }
        }
    }
}
