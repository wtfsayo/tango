import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct OrigamiLoopImportTests {
    @Test func joinAndMutationsKeepIndependentResultsAfterEditingAndReopening() throws {
        let result = try OrigamiImport.load(Self.fixture())
        #expect(!result.warnings.contains { $0.contains("omitted") }, "\(result.warnings)")
        var document = result.package.document
        let join = try #require(document.graph.nodes.first { $0.kind == "loopJoin" })
        let replace = try #require(document.graph.nodes.first { $0.kind == "loopReplace" })
        let last = try #require(document.graph.nodes.first { $0.kind == "origamiLoopRemoveLast" })
        let remove = try #require(document.graph.nodes.first { $0.kind == "origamiLoopRemove" })
        #expect(join.inputCount == 3)
        #expect(join.inputs["loop1"] == .number(8))
        document.graph.update(join.id) { $0.inputs["loop1"] = .number(9) }
        document.graph.update(replace.id) { $0.inputs["index"] = .number(1) }
        let reopened = try PaperModel.Document.decode(from: document.encoded())
        #expect(reopened.graph.connections == document.graph.connections)
        let runtime = Runtime(document: reopened)
        func rows(_ node: PatchNode, _ port: String = "loop") -> [Value] {
            runtime.outputValues(.init(node: node.id, port: port))
        }
        runtime.tick(dt: 1 / 60)
        #expect(rows(join) == [0, 1, 2, 9, 0, 1, 2].map(Value.number))
        #expect(rows(last) == [0, 1, 2, 3, 4, 5].map(Value.number))
        #expect(rows(remove) == [0, 1, 9, 0, 1, 2].map(Value.number))
        #expect(rows(replace) == [0, 0, 1, 2, 2, 9, 0, 1, 2].map(Value.number))
        #expect(rows(replace, "index") == [0, 1, 2, 3, 4, 5, 6, 7, 8].map(Value.number))
        runtime.tick(dt: 1 / 60)
        #expect(rows(last) == [0, 1, 2, 3, 4, 5].map(Value.number))
        #expect(rows(remove, "index") == [0, 1, 2, 3, 4, 5].map(Value.number))
        var edited = reopened
        edited.graph.update(join.id) { $0.inputs["loop1"] = .number(42) }
        runtime.update(document: edited)
        runtime.tick(dt: 1 / 60)
        #expect(rows(remove) == [0, 1, 2, 42, 0, 1, 2].map(Value.number))
        #expect(rows(replace) == rows(join))
        // Only the joined values changed, not the index loop feeding Remove Last.
        #expect(rows(last) == [0, 1, 2, 3, 4, 5].map(Value.number))
    }

    @Test func namedLoopOutputsAndFilterCountsSurviveReopening() throws {
        let result = try OrigamiImport.load(Self.fixture())
        #expect(!result.warnings.contains { $0.contains("connection") })
        var document = result.package.document
        let filter = try #require(document.graph.nodes.first { $0.kind == "origamiLoopFilter" && $0.valueType == .number })
        let builder = try #require(document.graph.nodes.first { $0.kind == "loopBuilder" })
        document.graph.update(builder.id) { $0.inputs["value1"] = .number(9) }
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: filter.id, port: "loop")) == [.number(9)])
        #expect(runtime.outputValues(.init(node: filter.id, port: "index")) == [.number(0)])
    }

    @Test(arguments: [false, true])
    func taggedOperationsRetainWholeLoopsAcrossEditsAndReopening(prototypes: Bool) throws {
        let result = try OrigamiImport.load(Self.fixture(prototypes: prototypes))
        #expect(!result.warnings.contains { $0.contains("omitted") }, "\(result.warnings)")
        var document = result.package.document
        func node(_ kind: String) throws -> PatchNode {
            try #require(document.graph.nodes.first { $0.kind == kind })
        }
        let builder = try node("loopBuilder")
        let insert = try node("origamiLoopInsert")
        let append = try node("origamiLoopAppend")
        let select = try node("origamiLoopSelect")
        let shuffle = try node("origamiLoopShuffle")
        let any = try node("origamiLoopAny")
        let total = try #require(document.graph.nodes.first { $0.kind == "origamiLoopRunningTotal" && $0.valueType == .number })
        let vectorTotal = try #require(document.graph.nodes.first { $0.kind == "origamiLoopRunningTotal" && $0.valueType == .array })
        let sum = try node("origamiLoopSum")
        let count = try node("origamiLoopCount")
        let array = try node("origamiLoopToArray")
        let items = try node("origamiLoopOverArray")
        let reverse = try node("origamiLoopReverse")
        let unique = try node("origamiLoopDedupe")
        let source = try node("origamiLoop")
        document.graph.update(insert.id) { $0.inputs["index"] = .number(-1) }
        document.graph.update(builder.id) { $0.inputs["value0"] = .number(-1) }
        let reopened = try PaperModel.Document.decode(from: document.encoded())
        let runtime = Runtime(document: reopened)
        func rows(_ patch: PatchNode, _ port: String = "loop") -> [Value] {
            runtime.outputValues(.init(node: patch.id, port: port))
        }
        runtime.tick(dt: 0)
        #expect(rows(insert) == [0, 1, -1, 5, 2].map(Value.number))
        #expect(rows(append) == [0, 1, 2, -1, 5].map(Value.number))
        #expect(rows(select) == [2, 2].map(Value.number))
        #expect(rows(select, "index") == [0, 1].map(Value.number))
        #expect(rows(unique) == [.number(2)])
        #expect(rows(reverse) == [2, 1, 0].map(Value.number))
        #expect(rows(count, "count") == [.number(1)])
        #expect(rows(array, "array") == [.array([2, 1, 0].map(Value.number))])
        #expect(rows(items, "value") == [2, 1, 0].map(Value.number))
        #expect(rows(items, "index") == [0, 1, 2].map(Value.number))
        #expect(rows(total, "total") == [0, 2, 3].map(Value.number))
        #expect(rows(sum, "sum") == [.number(3)])
        #expect(rows(any, "any") == [.bool(true)])
        let shuffled = rows(shuffle)
        #expect(shuffled.map(\.numberValue).sorted() == [0, 1, 2])
        #expect(rows(shuffle, "index") == [0, 1, 2].map(Value.number))
        runtime.tick(dt: 1 / 60)
        #expect(rows(shuffle) == shuffled)
        document.graph.update(builder.id) { $0.inputs["value0"] = .number(1) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(rows(any, "any") == [.bool(false), .bool(true)])
        #expect(rows(select) == [1, 2].map(Value.number))
        #expect(rows(insert) == [0, 1, -1, 5, 2].map(Value.number))
        #expect(rows(append) == [0, 1, 2, -1, 5].map(Value.number))
        document.graph.update(source.id) { $0.inputs["count"] = .number(0) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(rows(select) == [0, 0].map(Value.number))
        #expect(rows(insert).isEmpty)
        #expect(rows(append).isEmpty)
        #expect(rows(items, "value").isEmpty)
        #expect(rows(any, "any") == [.bool(false)])
        #expect(rows(total, "total") == [.number(0)])
        #expect(rows(vectorTotal, "total") == [.array([.number(0), .number(0), .number(0)])])
        #expect(rows(sum, "sum") == [.number(0)])
    }

    private static func fixture(prototypes: Bool = false) -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file()
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let patches = b.vector(22)
        b.link(b.slot(graph, 9), patches)
        typealias Entry = (tag: UInt64, name: String, type: UInt64, subtype: UInt64, literal: Double?)
        let legacy: [UInt64: String] = [
            10001: "builtin.loop.sum", 10005: "builtin.loop.select", 10010: "builtin.loop.selectReorder",
            10012: "origami.LoopSum2", 10100: "builtin.loop.mutations.append", 10101: "builtin.loop.mutations.insert",
        ]
        func patch(_ id: UInt64, _ builtin: UInt64, _ inputs: [Entry], _ outputs: [Entry]) {
            let prototype = prototypes ? legacy[builtin] : nil
            let node = b.table(7, prototype == nil ? [0, 1, 5, 6] : [0, 2, 5, 6])
            b.link(patches + Int(id) * 4, node)
            b.number(b.slot(node, 0), id, 8)
            if let prototype {
                let name = b.string(prototype)
                b.link(b.slot(node, 2), name)
            } else {
                b.number(b.slot(node, 1), builtin, 2)
            }
            for (field, entries) in [(5, inputs), (6, outputs)] {
                let list = b.vector(entries.count)
                b.link(b.slot(node, field), list)
                for (i, entry) in entries.enumerated() {
                    let port = b.table(5, entry.literal == nil ? [0, 1, 2, 3] : [0, 1, 2, 3, 4])
                    b.link(list + (i + 1) * 4, port)
                    b.number(b.slot(port, 0), id * 100 + UInt64(field * 10 + i), 8)
                    b.number(b.slot(port, 1), entry.tag, 8)
                    let name = b.string(entry.name)
                    b.link(b.slot(port, 2), name)
                    let type = OrigamiFixture.typeInfo(&b, type: entry.type, subtype: entry.subtype)
                    b.link(b.slot(port, 3), type)
                    if let literal = entry.literal {
                        let value = OrigamiFixture.numberValue(&b, literal)
                        b.link(b.slot(port, 4), value)
                    }
                }
            }
        }
        let index: Entry = (100, "Index", 6, 1, nil)
        patch(1, 10000, [(1, "Count", 6, 0, 3)], [index])
        patch(2, 4021, [], [(100, "", 5, 1, nil)])
        patch(3, 10011, [(0, "", 0, 0, nil), (0, "", 0, 0, 8), (0, "", 0, 0, nil)], [(101, "Numbers", 0, 0, nil), index])
        func mutation(_ id: UInt64, _ builtin: UInt64, _ name: String) {
            patch(id, builtin, [(100, "Loop", 0, 0, nil), (200, "Value", 0, 0, 77), (300, "Index", 6, 0, 2), (400, name, 5, 1, nil)],
                  [(1000, "Loop", 0, 0, nil), (2000, "Index", 6, 1, nil)])
        }
        mutation(4, 10102, "Remove Last")
        mutation(5, 10103, "Remove")
        mutation(6, 10107, "Replace")
        patch(7, 10008, [(0, "", 0, 0, 2), (0, "", 0, 0, 5)], [index, (101, "Numbers", 0, 0, nil)])
        patch(8, 10005, [(100, "Input", 0, 0, nil), (200, "Include", 6, 0, nil)],
              [(1000, "Loop", 0, 0, nil), (2000, "Index", 6, 1, nil)])
        mutation(9, 10100, "Insert at End")
        mutation(10, 10101, "Insert")
        mutation(11, 10104, "Shuffle")
        patch(12, 10010, [(100, "Input", 0, 0, nil), (200, "Index Loop", 6, 0, nil)],
              [(1000, "Loop", 0, 0, nil), (2000, "Index", 6, 1, nil)])
        patch(13, 10006, [(100, "Loop", 5, 0, nil), (110, "Grouping", 6, 0, -1)], [(1000, "", 5, 0, nil)])
        patch(14, 10001, [(100, "Input", 0, 0, nil)], [(1000, "", 0, 0, nil)])
        patch(15, 10012, [(100, "", 0, 0, nil)], [(1000, "Sum", 0, 0, nil)])
        patch(16, 10007, [(100, "Loop", 0, 0, nil)], [(1000, "Array", 13, 0, nil)])
        patch(17, 10004, [(1, "Array", 13, 0, nil)], [(100, "Items", 13, 0, nil), (101, "Index", 6, 1, nil)])
        patch(18, 10105, [(100, "Loop", 0, 0, nil)], [(1000, "", 0, 0, nil)])
        mutation(19, 10106, "Dedupe")
        patch(20, 10009, [(100, "Loop", 6, 0, nil)], [(1000, "", 6, 0, nil)])
        patch(21, 10005, [(100, "Input", 2, 0, nil), (200, "Include", 6, 0, 0)],
              [(1000, "Loop", 2, 0, nil), (2000, "Index", 6, 1, nil)])
        patch(22, 10001, [(100, "Input", 2, 0, nil)], [(1000, "", 2, 0, nil)])
        let edges: [(UInt64, UInt64)] = [
            (160, 350), (160, 352), (361, 450), (360, 550), (360, 650),
            (160, 651), (260, 453), (260, 553), (260, 653), (761, 850), (160, 851),
            (160, 950), (761, 951), (260, 953), (160, 1050), (761, 1051), (260, 1053),
            (160, 1150), (260, 1153), (160, 1250), (761, 1251), (160, 1350), (761, 1351),
            (1860, 1450), (1860, 1550), (1860, 1650), (1660, 1750), (160, 1850), (1260, 1950), (1961, 2050),
            (2160, 2250),
        ]
        let cables = b.vector(edges.count)
        b.link(b.slot(graph, 10), cables)
        for (i, edge) in edges.enumerated() {
            OrigamiFixture.cable(&b, vector: cables, index: i, from: (edge.0 / 100, edge.0), to: (edge.1 / 100, edge.1))
        }
        return b.data
    }
}
