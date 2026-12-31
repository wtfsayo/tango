import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@Suite struct OrigamiMediaImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    @Test func audioMeterRoutesBandIndexThroughItsOwnLoop() throws {
        let micID: UInt64 = 1
        let meterID: UInt64 = 2
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [
            micID: .init(
                builtin: 8000, prototype: "builtin.microphone", name: "Microphone",
                inputs: [Port(id: 11, name: "Enable", defaultValue: .bool(true), type: 5),
                         Port(id: 12, name: "Record", defaultValue: .bool(false), type: 5)],
                outputs: [Port(id: 13, name: "Metering", type: 0)]
            ),
            meterID: .init(
                builtin: 8001, prototype: "builtin.audioMetering", name: "Audio Metering",
                inputs: [Port(id: 21, name: "Metering", type: 0),
                         Port(id: 22, name: "Resolution", defaultValue: .number(3), type: 0),
                         Port(id: 23, name: "Format", defaultValue: .number(0), type: 0)],
                outputs: [Port(id: 24, name: "Volume", type: 0),
                          Port(id: 25, name: "Peak Volume", type: 0),
                          Port(id: 26, name: "Index", type: 0),
                          Port(id: 27, name: "Waveform Data", type: 0)]
            ),
        ]
        graph.patchOrder = [micID, meterID]
        graph.connections = [(micID, 13, meterID, 21)]
        try graph.prepareMedia()

        let micNode = try #require(graph.nodes[micID])
        let meterNode = try #require(graph.nodes[meterID])
        var cables: [Connection] = []
        try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
        let waveform = try #require(graph.routedOutputs[meterID]?[27])
        let index = try #require(graph.routedOutputs[meterID]?[26])
        var connections = cables
        connections.append(Connection(
            from: PortRef(node: micNode.id, port: "metering"), to: PortRef(node: meterNode.id, port: "metering")
        ))
        let runtime = Runtime(document: Document(
            graph: Graph(nodes: Array(graph.nodes.values) + graph.generated, connections: connections)
        ))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(index) == [.number(0), .number(0), .number(0)])
        #expect(runtime.outputValues(waveform) == [.number(0), .number(0), .number(0)])

        runtime.setDevice("microphone.spectrum", .array([0.1, 0.3, 0.4, 0.6, 0.8, 1.0].map(Value.number)))
        runtime.setDevice("microphone.level", .number(1))
        runtime.setDevice("microphone.peak", .number(1))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(index) == [.number(0), .number(1), .number(2)])
        let bands = runtime.outputValues(waveform).map(\.numberValue)
        #expect(bands.count == 3)
        for (band, expected) in zip(bands, [0.1, 0.1, 0.3]) {
            #expect(abs(band - expected) < 0.00001)
        }
    }
}
