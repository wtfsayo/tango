import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@MainActor
@Suite struct OrigamiGridLayoutTests {
    @Test func loopWrapsAtColumnsAndReflowsAfterReopening() throws {
        let definition = try #require(PatchRegistry.standard.library.first { $0.name == "Grid Layout" })
        var graph = Graph()
        let loop = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(6)]))
        let grid = graph.add(PatchNode(kind: definition.kind))
        graph.connect(from: .init(node: loop, port: "index"), to: .init(node: grid, port: "index"))
        var document = try PaperModel.Document.decode(from: PaperModel.Document(graph: graph).encoded())
        let runtime = Runtime(document: document)
        let position = PortRef(node: grid, port: "position"), size = PortRef(node: grid, port: "size")
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(position) == [
            .point(.init(x: 4, y: 2)), .point(.init(x: 96, y: 2)), .point(.init(x: 188, y: 2)),
            .point(.init(x: 280, y: 2)), .point(.init(x: 4, y: 104)), .point(.init(x: 96, y: 104)),
        ])
        #expect(runtime.outputValues(size) == Array(repeating: Value.size(.init(width: 90, height: 100)), count: 6))

        document.graph.update(loop) { $0.inputs["count"] = .number(3) }
        document.graph.update(grid) {
            $0.inputs = ["columns": .number(2), "position": .point(.init(x: -4.5, y: 7.25)),
                         "width": .number(105.5), "itemHeight": .number(10.25), "padding": .number(1.5)]
        }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(position) == [
            .point(.init(x: -4.5, y: 7.25)), .point(.init(x: 49, y: 7.25)), .point(.init(x: -4.5, y: 19)),
        ])
        #expect(runtime.outputValues(size) == Array(repeating: Value.size(.init(width: 52, height: 10.25)), count: 3))
    }

    @Test func negativeColumnCanReflectTheLowestIndex() {
        let grid = PatchNode(kind: "origamiGridLayout", inputs: [
            "index": .number(Double(Int.min).nextDown), "columns": .number(-1), "itemHeight": .number(1), "padding": .number(0),
        ])
        let runtime = Runtime(document: PaperModel.Document(graph: Graph(nodes: [grid])))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: grid.id, port: "position"))?.pointValue.y == -Double(Int.min))
    }

    @Test func fractionalRowAndColumnUseDifferentConversions() throws {
        var graph = Graph()
        let grid = graph.add(PatchNode(kind: "origamiGridLayout", inputs: [
            "index": .number(6.75), "columns": .number(2.5), "position": .point(.init(x: -4.5, y: 7.25)),
            "width": .number(105.5), "itemHeight": .number(10.25), "padding": .number(1.5),
        ]))
        let runtime = Runtime(document: PaperModel.Document(graph: graph))
        runtime.tick(dt: 0)
        // Row 6 ÷ 2 = 3, column trunc(6.75 mod 2.5) = 1, width trunc(103.25 ÷ 2.5) = 41.
        #expect(runtime.outputValue(.init(node: grid, port: "position")) == .point(.init(x: 38, y: 42.5)))
        #expect(runtime.outputValue(.init(node: grid, port: "size")) == .size(.init(width: 41, height: 10.25)))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
    func reopenedStockAndNativeShareDrivers() throws {
        let folder = try #require(try OrigamiFixture.stockFolders()["origami.GridLayout"])
        let (source, imported) = try OrigamiFixture.stock(in: folder, drivingInputs: true)
        let instance = try #require(source.rootPatches[42])
        let native = PatchNode(kind: "origamiGridLayout")
        try #require(!imported.graph.nodes.contains { $0.kind == native.kind })
        let ports = PatchRegistry.standard.ports(for: native)
        try #require(instance.inputs.map(\.name) == ports.inputs.map(\.name))
        try #require(instance.outputs.map(\.name) == ports.outputs.map(\.name))
        var document = imported
        document.graph.add(native)
        var drivers: [NodeID] = []
        for (index, port) in ports.inputs.enumerated() {
            let published = instance.inputs[index]
            #expect(published.signalType == port.type)
            #expect(published.defaultValue == port.defaultValue)
            let driver = try #require(source.nodes[OrigamiFixture.stockDriver(index).patch])
            drivers.append(driver.id)
            document.graph.connect(from: .init(node: driver.id, port: "value"), to: .init(node: native.id, port: port.id))
        }
        var outputs: [(PortRef, PortRef)] = []
        for (published, port) in zip(instance.outputs, ports.outputs) {
            #expect(published.signalType == port.type)
            let reference = try #require(source.routedOutputs[42]?[published.id])
            outputs.append((reference, PortRef(node: native.id, port: port.id)))
        }
        document = try PaperModel.Document.decode(from: document.encoded())
        let runtime = Runtime(document: document)
        func check(_ rows: Int, _ sample: String) {
            runtime.update(document: document)
            runtime.tick(dt: 1 / 60)
            for (reference, actual) in outputs {
                let expected = runtime.outputValues(reference)
                #expect(expected.count == rows, "\(sample), \(reference)")
                #expect(runtime.outputValues(actual) == expected, "\(sample), \(actual)")
            }
        }
        check(1, "Defaults")
        let samples: [(Double, Double, Point2, Double, Double, Double)] = [
            (5, 4, .init(x: 4, y: 2), 367, 100, 2),
            (6.75, 2.5, .init(x: -4.5, y: 7.25), 105.5, 10.25, 1.5),
            (-7.25, 3, .zero, 240, 23.125, -2.75),
            (3.999999, 2, .zero, 199.999998, 11, 0),
            (5, 0, .init(x: 12, y: -14), 300, 20, 3),
            (8, 0.5, .zero, 18, -20, 0.5),
            (9, -3, .zero, 104, 48, 7),
            (13, 4, .zero, 3, 20, 10),
        ]
        for (index, columns, origin, width, height, padding) in samples {
            let values: [Value] = [.number(index), .number(columns), .point(origin), .number(width), .number(height), .number(padding)]
            for (driver, value) in zip(drivers, values) {
                document.graph.update(driver) { $0.inputs["value"] = value }
            }
            check(1, "\(values)")
        }
        // Vary height as well as index so both stock branches carry the loop.
        let loop = document.graph.add(PatchNode(kind: "loop", inputs: ["count": .number(9)]))
        for driver in [drivers[0], drivers[4]] {
            document.graph.connect(from: .init(node: loop, port: "index"), to: .init(node: driver, port: "value"))
        }
        document = try PaperModel.Document.decode(from: document.encoded())
        check(9, "Loop")
    }
}
