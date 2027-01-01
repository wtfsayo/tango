import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Date & Time Formatter (builtin 5009, DateTimeFormatterPatch.cpp) keeps its Format
/// and Custom Format, cuts the time to whole seconds and formats it with strftime in UTC.
@Suite struct OrigamiDateTimeFormatterImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    /// Ports as Component_Video's formatter spells them: Format is an Integer enum (type 6).
    private func formatter(_ id: UInt64) -> OrigamiGraph.SourcePatch {
        .init(builtin: 5009, prototype: "builtin.time.formatter", name: "Date & Time Formatter",
              inputs: [Port(id: id * 10 + 1, name: "Time", defaultValue: .number(0), type: 0, tag: 1),
                       Port(id: id * 10 + 2, name: "Format", defaultValue: .number(0), type: 6, tag: 2),
                       Port(id: id * 10 + 3, name: "Custom Format", defaultValue: .text(""), type: 11, tag: 3)],
              outputs: [Port(id: id * 10 + 4, name: "", type: 11, tag: 1001)])
    }

    @Test func formatsKeepTheirSettingsAndCutTheTimeToWholeSeconds() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [1: formatter(1), 2: formatter(2), 3: formatter(3), 4: formatter(4)]
        graph.patchOrder = [1, 2, 3, 4]
        // Media Time, the Format saved in Component_Video; 1 is left at Origami's default.
        graph.values = [11: .number(19.6795), 12: .number(11),
                        21: .number(19.6795),
                        31: .number(3_700.9), 32: .number(13), 33: .text("%H|%M|%S"),
                        41: .number(1_459_468_800), 42: .number(9)]
        try graph.createNodes()
        let nodes = try [1, 2, 3, 4].map { try #require(graph.nodes[$0]) }
        #expect(nodes.allSatisfy { $0.kind == "origamiDateTimeFormatter" })
        #expect(graph.ports[1]?[12] == "format" && graph.ports[1]?[13] == "customFormat" && graph.ports[1]?[14] == "text")
        #expect(nodes[1].inputs["format"] == .number(0))

        let document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen), graph: Graph(nodes: nodes))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        let texts = nodes.map { runtime.outputValues(.init(node: $0.id, port: "text")) }
        // Component_Video shows 00:19 for its 19.6795-second scrub, not 00:20.
        #expect(texts == [[.text("00:19")], [.text("12:00 AM")], [.text("01|01|40")], [.text("April 1, 2016")]])
    }

    @Test func nativeElapsedTimeKeepsTotalMinutesPastAnHour() throws {
        let node = PatchNode(kind: "elapsedTime", inputs: ["time": .number(3_725.2)])
        let document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen), graph: Graph(nodes: [node]))
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: node.id, port: "text")) == [.text("62:05")])
    }
}
