import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@MainActor
@Suite struct OrigamiPeekPopTests {
    @Test func pressureRampAndReleaseAfterAuthoringAndReopening() throws {
        let items = PatchRegistry.standard.library.map(LibraryItem.patch)
        let match = try #require(LibraryItem.search("pressure", in: items).first { $0.name == "Peek Pop" })
        guard case let .patch(definition) = match else { Issue.record("Expected a patch"); return }
        var graph = Graph()
        let id = graph.add(PatchNode(kind: definition.kind))
        var document = try PaperModel.Document.decode(from: PaperModel.Document(graph: graph).encoded())
        let runtime = Runtime(document: document)
        func frame(_ force: Double, reset: Bool = false, enabled: Bool = true,
                   peek: Double, pop: Double, peeking: Bool, popped: Bool) {
            document.graph.update(id) {
                $0.inputs["force"] = .number(force)
                $0.inputs["reset"] = .bool(reset)
                $0.inputs["enablePop"] = .bool(enabled)
            }
            runtime.update(document: document)
            runtime.tick(dt: 1 / 60)
            func output(_ port: String) -> Value? { runtime.outputValue(.init(node: id, port: port)) }
            #expect(output("peekProgress") == .number(peek))
            #expect(output("poppedProgress") == .number(pop))
            #expect(output("peeking") == .bool(peeking))
            #expect(output("popped") == .bool(popped))
        }
        frame(1, peek: 0, pop: 0, peeking: false, popped: false)
        frame(2, peek: 0.5, pop: 0, peeking: false, popped: false)
        frame(3, peek: 1, pop: 0, peeking: false, popped: false)
        frame(4.825, peek: 1, pop: 0.5, peeking: true, popped: false)
        frame(6.65, peek: 1, pop: 1, peeking: true, popped: false)
        frame(7, enabled: false, peek: 1, pop: 1, peeking: true, popped: false)
        // Enabling under pressure and Reset rise together. Turn On wins.
        frame(7, reset: true, peek: 1, pop: 1, peeking: true, popped: true)
        frame(0.1, enabled: false, peek: 1, pop: 0, peeking: true, popped: true)
        frame(0, reset: true, peek: 1, pop: 0, peeking: true, popped: false)
        frame(0, peek: 0, pop: 0, peeking: false, popped: false)
        frame(7, peek: 1, pop: 1, peeking: true, popped: true)
        frame(7, reset: true, peek: 1, pop: 1, peeking: true, popped: false)
        frame(8, peek: 1, pop: 1, peeking: true, popped: false)
        frame(6, peek: 1, pop: 3 / (6.65 - 3), peeking: true, popped: false)
        frame(7, peek: 1, pop: 1, peeking: true, popped: true)
        frame(-1, peek: 0, pop: 0, peeking: false, popped: true)
    }

    @Test func loopRowsStartIndependentlyAndThresholdEditsApplyOnTheSameFrame() {
        var graph = Graph()
        let loop = graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([.number(7), .number(2)])], valueType: .number))
        let id = graph.add(PatchNode(kind: "origamiPeekPop"))
        graph.connect(from: .init(node: loop, port: "value"), to: .init(node: id, port: "force"))
        var document = PaperModel.Document(graph: graph)
        let runtime = Runtime(document: document)
        func values(_ port: String) -> [Value] { runtime.outputValues(.init(node: id, port: port)) }
        runtime.tick(dt: 0)
        #expect(values("peeking") == [.bool(true), .bool(false)])
        #expect(values("popped") == [.bool(true), .bool(false)])
        #expect(values("peekProgress") == [.number(1), .number(0.5)])
        document.graph.update(loop) { $0.inputs["array"] = .array([.number(0), .number(2)]) }
        document.graph.update(id) { $0.inputs["peekForce"] = .number(1); $0.inputs["popForce"] = .number(1) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(values("peeking") == [.bool(false), .bool(true)])
        #expect(values("popped") == [.bool(true), .bool(true)])
        #expect(values("peekProgress") == [.number(0), .number(1)])
        #expect(values("poppedProgress") == [.number(0), .number(0)])
    }

    @Test func subEpsilonSpanIsEmptyButAnEpsilonSpanStillHasProgress() {
        // ProgressPatch::evaluate tests abs(end - start) < epsilon, not equality.
        var graph = Graph()
        let id = graph.add(PatchNode(kind: "origamiPeekPop", inputs: [
            "peekForce": .number(0), "popForce": .number(Double.ulpOfOne / 2), "force": .number(Double.ulpOfOne / 2),
        ]))
        var document = PaperModel.Document(graph: graph)
        let runtime = Runtime(document: document)
        let progress = PortRef(node: id, port: "poppedProgress")
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(progress) == .number(0))
        document.graph.update(id) { $0.inputs["popForce"] = .number(Double.ulpOfOne) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(progress) == .number(0.5))
    }

    @Test func importedProgressUsesSourceTagsAndEpsilonWithoutChangingNativeProgress() throws {
        let half = Double.ulpOfOne / 2
        let bytes = OrigamiStructureImportTests.file([
            .init(id: 1, builtin: 1008, name: "Measured", inputs: [
                .init(id: 11, tag: 2, type: 0, literal: .number(half)),
                .init(id: 12, tag: 3, type: 0, literal: .number(half)),
                .init(id: 13, tag: 1, type: 0, literal: .number(0)),
            ], outputs: [.init(id: 14, tag: 100, type: 0)]),
            .init(id: 2, builtin: 4001, name: "Readout", inputs: [.init(id: 21, tag: 1, type: 0)],
                  outputs: [.init(id: 22, tag: 2, type: 0)]),
        ], cables: [((1, 14), (2, 21))])
        var imported = try OrigamiImport.load(bytes).package.document
        let native = imported.graph.add(PatchNode(kind: "progress", inputs: ["value": .number(half), "end": .number(half)]))
        var document = try PaperModel.Document.decode(from: imported.encoded())
        let measured = try #require(document.graph.nodes.first { $0.name == "Measured" })
        let readout = try #require(document.graph.nodes.first { $0.name == "Readout" })
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: native, port: "progress")) == .number(1))
        let output = PortRef(node: readout.id, port: "value")
        #expect(runtime.outputValue(output) == .number(0))
        for (end, expected) in [(2 * half, 0.5), (-half, 0.0), (-2 * half, -0.5)] {
            document.graph.update(measured.id) { $0.inputs["end"] = .number(end) }
            runtime.update(document: document)
            runtime.tick(dt: 0)
            #expect(runtime.outputValue(output) == .number(expected))
        }
    }

    // Run the expanded stock body and the native patch side by side from the same
    // five Value patches. Only the fixture needs the external Origami library.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil), arguments: [0.0, 7.0])
    func reopenedStockMatchesEveryFrame(initialForce: Double) throws {
        let folder = try #require(try OrigamiFixture.stockFolders()["origami.PeekPop"])
        let (source, imported) = try OrigamiFixture.stock(in: folder, drivingInputs: true)
        let instance = try #require(source.rootPatches[42])
        let routes = try #require(source.routedOutputs[42])
        try #require(!imported.graph.nodes.contains { $0.kind == "origamiPeekPop" })
        var graph = imported.graph
        let native = PatchNode(kind: "origamiPeekPop")
        let ports = PatchRegistry.standard.ports(for: native)
        try #require(instance.inputs.map(\.name) == ports.inputs.map(\.name))
        try #require(instance.outputs.map(\.name) == ports.outputs.map(\.name))
        graph.add(native)
        var drivers: [String: NodeID] = [:]
        for (index, input) in ports.inputs.enumerated() {
            let published = instance.inputs[index]
            #expect(published.signalType == input.type)
            #expect(published.defaultValue == input.defaultValue)
            let driver = try #require(source.nodes[OrigamiFixture.stockDriver(index).patch])
            drivers[input.id] = driver.id
            graph.connect(from: .init(node: driver.id, port: "value"), to: .init(node: native.id, port: input.id))
        }
        let pairs = try ports.outputs.enumerated().map { index, output in
            let published = instance.outputs[index]
            #expect(published.signalType == output.type)
            return (PortRef(node: native.id, port: output.id), try #require(routes[published.id]))
        }
        graph.update(try #require(drivers["force"])) { $0.inputs["value"] = .number(initialForce) }
        var document = imported
        document.graph = graph
        document = try PaperModel.Document.decode(from: document.encoded())
        let runtime = Runtime(document: document)
        var frame = 0
        func step(_ changes: [String: Value], frames: Int = 1) throws {
            for (port, value) in changes {
                let driver = try #require(drivers[port])
                document.graph.update(driver) { $0.inputs["value"] = value }
            }
            runtime.update(document: document)
            for _ in 0..<frames {
                runtime.tick(dt: 1 / 60)
                for (actual, reference) in pairs {
                    let expected = try #require(runtime.outputValue(reference))
                    #expect(runtime.outputValue(actual) == expected, "Frame \(frame), \(actual.port), edits: \(changes)")
                }
                frame += 1
            }
        }
        try step([:], frames: 2)
        try step(["force": .number(0), "reset": .bool(true)])
        try step(["reset": .bool(false)])
        for force in [0.5, 1, 2, 3, 3.01, 4.825, 6.65, 7, 6, 0.1, 0] {
            try step(["force": .number(force)], frames: 2)
        }
        try step(["reset": .bool(true), "enablePop": .bool(false)])
        try step(["force": .number(8), "reset": .bool(false)], frames: 3)
        try step(["enablePop": .bool(true), "reset": .bool(true)], frames: 2)
        try step(["reset": .bool(false)])
        try step(["reset": .bool(true)], frames: 2)
        try step(["popForce": .number(9)])
        try step(["popForce": .number(7)])
        try step(["force": .number(0)], frames: 2)
        try step(["reset": .bool(false)])
        try step(["force": .number(2)])
        try step(["peekForce": .number(1.5), "popForce": .number(2.5)])
        try step(["peekForce": .number(1), "popForce": .number(1)])
        try step(["force": .number(-1)])
        try step(["peekForce": .number(0.5), "popForce": .number(0.25), "force": .number(0.375)])
        try step(["peekForce": .number(0), "popForce": .number(Double.ulpOfOne / 2), "force": .number(Double.ulpOfOne / 2)])
        try step(["popForce": .number(Double.ulpOfOne)])
    }
}
