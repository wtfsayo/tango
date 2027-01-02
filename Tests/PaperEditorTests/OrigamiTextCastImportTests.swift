import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct OrigamiTextCastImportTests {
    @Test func textRowsKeepTheirLabelsWhileDrivingSwitchesNumbersAndCounts() throws {
        let result = try OrigamiImport.load(Self.fixture())
        #expect(!result.warnings.contains { $0.contains("omitted") }, "\(result.warnings)")
        let store = DocumentStore(package: result.package)
        let graph = store.document.graph
        let builder = try #require(graph.nodes.first { $0.kind == "loopBuilder" })
        let filter = try #require(graph.nodes.first { $0.kind == "origamiLoopFilter" })
        let enabled = try #require(graph.nodes.first { $0.name == "Enable" })
        let numbers = try #require(graph.nodes.first { $0.name == "Numbers" })
        let count = try #require(graph.nodes.first { $0.kind == "origamiLoopCount" })
        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: enabled.id, port: "value")) == [false, true, true, true, true, true].map(Value.bool))
        #expect(runtime.outputValues(.init(node: numbers.id, port: "value")) == [0, 0, 1, 2.9, 0.25, 1].map(Value.number))
        #expect(runtime.inputValues(.init(node: filter.id, port: "include")) == [0, 0, 1, 2, 0, 1].map(Value.number))
        #expect(runtime.outputValues(.init(node: filter.id, port: "loop")) == ["false", "2.9", "2.9", "12pt"].map(Value.text))
        #expect(runtime.outputValue(.init(node: count.id, port: "count")) == .number(6))

        store.setLiteral(.text("1.999999"), node: builder.id, port: "value0")
        store.setLiteral(.text(""), node: builder.id, port: "value2")
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        let replay = Runtime(document: reopened)
        replay.tick(dt: 0)
        #expect(replay.outputValues(.init(node: filter.id, port: "loop")) == ["1.999999", "1.999999", "2.9", "2.9", "12pt"].map(Value.text))
        #expect(replay.outputValues(.init(node: enabled.id, port: "value")) == [true, true, false, true, true, true].map(Value.bool))
        #expect(replay.outputValue(.init(node: count.id, port: "count")) == .number(6))
    }

    @Test func stringAdditionDrivesBothDimensionAxesAndTheirModesAfterReopen() throws {
        let store = DocumentStore(package: try OrigamiImport.load(Self.fixture()).package)
        let layer = try #require(store.document.screen.children.first)
        let size = try #require(store.document.graph.nodes.first { $0.kind == "makeSize" })
        let join = try #require(store.document.graph.nodes.first { $0.kind == "joinText" })
        let input = try #require(store.document.graph.nodes.first { $0.name == "Amount" })
        store.setLiteral(.number(33.333333), node: input.id, port: "value")
        let runtime = Runtime(document: try PaperModel.Document.decode(from: store.document.encoded()))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: join.id, port: "text")) == .text("33.33333%"))
        let fraction = 33.33333 / 100
        #expect(runtime.outputValue(.init(node: size.id, port: "size")) == .size(.init(width: fraction, height: fraction)))
        #expect(runtime.resolved.find(layer.id)?.value(.widthMode) == .text("Percent"))
        #expect(runtime.resolved.find(layer.id)?.value(.heightMode) == .text("Percent"))
        store.setLiteral(.text(""), node: join.id, port: "b")
        runtime.update(document: store.document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: size.id, port: "size")) == .size(.init(width: 33.33333, height: 33.33333)))
        let laidOut = Double(Float(33.33333))
        #expect(runtime.resolved.find(layer.id)?.size == Size2(width: laidOut, height: laidOut))
        #expect(runtime.resolved.find(layer.id)?.value(.widthMode) == .text("Fixed"))
        #expect(runtime.resolved.find(layer.id)?.value(.heightMode) == .text("Fixed"))
    }

    @Test func equalAmountsStillCompareTheirLiveModesPerRow() throws {
        let store = DocumentStore(package: try OrigamiImport.load(Self.fixture()).package)
        let builder = try #require(store.document.graph.nodes.first { $0.kind == "loopBuilder" })
        let comparison = try #require(store.document.graph.nodes.first { $0.name == "Fixed Zero" })
        for (index, text) in ["0", "0%", "1", "0%", "0", "0"].enumerated() {
            store.setLiteral(.text(text), node: builder.id, port: "value\(index)")
        }
        let runtime = Runtime(document: try PaperModel.Document.decode(from: store.document.encoded()))
        runtime.tick(dt: 0)
        let result = PortRef(node: comparison.id, port: "result")
        #expect(runtime.outputValues(result) == [true, false, false, false, true, true].map(Value.bool))
        store.setLiteral(.text("0"), node: builder.id, port: "value1")
        runtime.update(document: store.document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(result) == [true, true, false, false, true, true].map(Value.bool))
    }

    private static func fixture() -> Data {
        var b = OrigamiFixture.Builder()
        let (graph, patches) = OrigamiFixture.boundSizeGraph(&b, count: 12)
        typealias Entry = (tag: UInt64, type: UInt64, name: String, text: String?)
        func patch(_ id: UInt64, _ builtin: UInt64, _ name: String, _ inputs: [Entry], _ outputs: [Entry]) {
            let node = b.table(7, [0, 1, 4, 5, 6])
            b.link(patches + Int(id - 41) * 4, node)
            b.number(b.slot(node, 0), id, 8)
            b.number(b.slot(node, 1), builtin, 2)
            let label = b.string(name)
            b.link(b.slot(node, 4), label)
            for (side, entries) in [(5, inputs), (6, outputs)] {
                let list = b.vector(entries.count)
                b.link(b.slot(node, side), list)
                for (i, entry) in entries.enumerated() {
                    let port = b.table(5, entry.text == nil ? [0, 1, 2, 3] : [0, 1, 2, 3, 4])
                    b.link(list + 4 * (i + 1), port)
                    b.number(b.slot(port, 0), id * 100 + UInt64(side * 10 + i), 8)
                    b.number(b.slot(port, 1), entry.tag, 8)
                    let name = b.string(entry.name)
                    b.link(b.slot(port, 2), name)
                    let info = OrigamiFixture.typeInfo(&b, type: entry.type)
                    b.link(b.slot(port, 3), info)
                    if let text = entry.text {
                        let value = b.table(9, [0, 8])
                        b.link(b.slot(port, 4), value)
                        b.number(b.slot(value, 0), 11, 1)
                        let string = b.string(text)
                        b.link(b.slot(value, 8), string)
                    }
                }
            }
        }
        patch(44, 10008, "Loop Builder", ["", "0", "false", "2.9", "25%", "12pt"].map { (0, 11, "", $0) },
              [(100, 6, "Index", nil), (101, 11, "Texts", nil)])
        patch(45, 10005, "Loop Filter", [(100, 11, "Input", nil), (200, 6, "Include", nil)],
              [(1000, 11, "Loop", nil), (2000, 6, "Index", nil)])
        patch(46, 4001, "Enable", [(1, 5, "Enable", nil)], [(2, 5, "", nil)])
        patch(47, 4001, "Numbers", [(1, 0, "", nil)], [(2, 0, "", nil)])
        patch(48, 10009, "Loop Count", [(100, 6, "Loop", nil)], [(101, 6, "Count", nil)])
        patch(49, 4001, "Amount", [(1, 0, "", nil)], [(2, 0, "", nil)])
        patch(50, 1000, "+", [(0, 11, "", nil), (0, 11, "", "%")], [(1, 11, "", nil)])
        patch(51, 8000, "Size", [(2, 16, "H", nil), (1, 16, "W", nil)], [(3, 17, "", nil)])
        patch(52, 4001, "Receiver", [(1, 11, "", nil)], [(2, 11, "", nil)])
        patch(53, 3000, "Fixed Zero", [(0, 16, "", nil), (0, 16, "", nil)], [(1, 5, "", nil)])
        let edges: [(UInt64, UInt64)] = [(4461, 4550), (4461, 4551), (4461, 5250), (5260, 4650), (4461, 4750),
                                         (4461, 4850), (4960, 5050), (5060, 5150), (5060, 5151), (4461, 5350)]
        let cables = b.vector(edges.count + 2)
        b.link(b.slot(graph, 10), cables)
        for (index, edge) in edges.enumerated() {
            OrigamiFixture.cable(&b, vector: cables, index: index, from: (edge.0 / 100, edge.0), to: (edge.1 / 100, edge.1))
        }
        OrigamiFixture.cable(&b, vector: cables, index: edges.count, from: (51, 5160), to: (43, 100))
        OrigamiFixture.cable(&b, vector: cables, index: edges.count + 1, from: (43, 101), to: (42, 99))
        return b.data
    }
}
