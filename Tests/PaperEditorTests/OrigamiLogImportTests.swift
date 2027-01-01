import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@Suite struct OrigamiLogImportTests {
    typealias Patch = OrigamiStructureImportTests.SourcePatch
    typealias Port = OrigamiStructureImportTests.SourcePort

    @Test func taggedLogFollowsBothCablesAfterReopeningAndUsesWholePortDirtiness() throws {
        let data = OrigamiStructureImportTests.file([
            Patch(id: 1, builtin: 10008, name: "Words", inputs: [
                Port(id: 11, tag: 0, type: 11, literal: .text("one")), Port(id: 12, tag: 0, type: 11, literal: .text("two")),
                Port(id: 13, tag: 0, type: 11, literal: .text("three")),
            ], outputs: [Port(id: 14, tag: 0, type: 11)]),
            Patch(id: 2, builtin: 10008, name: "Mask", inputs: [
                Port(id: 21, tag: 0, type: 5, literal: .bool(true)), Port(id: 22, tag: 0, type: 5, literal: .bool(false)),
            ], outputs: [Port(id: 23, tag: 0, type: 5)]),
            Patch(id: 3, builtin: 1020, name: "Watch", inputs: [
                Port(id: 31, tag: 2, type: 11, literal: .text("stored")), Port(id: 32, tag: 1, type: 5, literal: .bool(false)),
            ], outputs: []),
        ], cables: [((1, 14), (3, 31)), ((2, 23), (3, 32))])
        let imported = try OrigamiImport.load(data)
        #expect(!imported.warnings.contains { $0.contains("omitted") || $0.contains("unsupported") }, "\(imported.warnings)")
        let package = try DocumentPackage(fileWrapper: imported.package.fileWrapper())
        let store = DocumentStore(package: package)
        let graph = store.runtimeDocument.graph
        let log = try #require(graph.nodes.first { $0.kind == "origamiLog" })
        let words = try #require(graph.nodes.first { $0.name == "Words" })
        let mask = try #require(graph.nodes.first { $0.name == "Mask" })
        #expect(log.name == "Watch" && log.valueType == .text)
        #expect(log.inputs["enable"] == .bool(false) && log.inputs["value"] == .text("stored"))
        #expect(graph.connection(into: .init(node: log.id, port: "enable"))?.from == PortRef(node: mask.id, port: "loop"))
        #expect(graph.connection(into: .init(node: log.id, port: "value"))?.from == PortRef(node: words.id, port: "loop"))
        let runtime = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = runtime
        func tick() -> [PrototypeLog.Entry] {
            let before = store.prototypeLog.lastSequence
            runtime.update(document: store.runtimeDocument)
            store.runningPrototype(runtime) { runtime.tick(dt: 0) }
            return store.prototypeLog.entries(after: before).filter { $0.node == log.id }
        }
        let first = tick()
        #expect(first.map(\.row) == [0, 2])
        #expect(first.map(\.message) == ["one", "three"])
        #expect(tick().isEmpty)
        // The only changed value is on a disabled row. Both enabled rows are still dirty.
        store.setLiteral(.text("second"), node: words.id, port: "value1")
        #expect(tick().map(\.message) == ["one", "three"])
        store.setLiteral(.bool(true), node: mask.id, port: "value1")
        #expect(tick().isEmpty)
        store.setLiteral(.text("first"), node: words.id, port: "value0")
        #expect(tick().map(\.message) == ["first", "second", "three"])
        // Only Enable grows. Value wraps, but previously existing rows are not dirty.
        store.apply("Grow mask") { document in
            document.graph.update(mask.id) {
                $0.inputCount = 4
                $0.inputs["value2"] = .bool(true)
                $0.inputs["value3"] = .bool(true)
            }
        }
        let added = tick()
        #expect(added.map(\.row) == [3] && added.map(\.message) == ["first"])
    }

    @Test func emptyLoopsReadAsFalseAndSuccessivePulsesAreBothDirty() throws {
        let empty = PatchNode(kind: "loop", inputs: ["count": .number(0)])
        let button = PatchNode(kind: PatchKind.button)
        let muted = PatchNode(kind: "origamiLog", inputs: ["value": .number(123)])
        let zero = PatchNode(kind: "origamiLog")
        let pulse = PatchNode(kind: "origamiLog", valueType: .bool)
        var graph = Graph(nodes: [empty, button, muted, zero, pulse])
        graph.connect(from: .init(node: empty.id, port: "index"), to: .init(node: muted.id, port: "enable"))
        graph.connect(from: .init(node: empty.id, port: "index"), to: .init(node: zero.id, port: "value"))
        graph.connect(from: .init(node: button.id, port: "pressed"), to: .init(node: pulse.id, port: "value"))
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(graph: graph)))
        let runtime = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = runtime
        store.runningPrototype(runtime) {
            runtime.tick(dt: 0)
            for _ in 0..<2 {
                runtime.press(control: button.id)
                runtime.tick(dt: 0)
            }
            runtime.tick(dt: 0)
        }
        let entries = store.prototypeLog.entries
        #expect(!entries.contains { $0.node == muted.id })
        #expect(entries.filter { $0.node == zero.id }.map(\.message) == ["0"])
        let pulses = entries.filter { $0.node == pulse.id }
        #expect(pulses.map(\.message) == ["false", "true", "false"])
        let on = try #require(pulses.first { $0.message == "true" })
        #expect(on.last - on.first == 1)
    }

    @Test func variantsPreserveConsoleTypesAndFormattingAndUnknownTypesWarn() throws {
        typealias Literal = OrigamiStructureImportTests.Literal
        func log(_ id: UInt64, _ type: UInt64, _ value: Literal?) -> Patch {
            Patch(id: id, builtin: 1020, name: "Probe \(id)", inputs: [
                Port(id: id * 10, tag: 1, type: 5), Port(id: id * 10 + 1, tag: 2, type: type, literal: value),
            ], outputs: [])
        }
        let long = String(repeating: "z", count: PrototypeLog.messageLimit + 42)
        let data = OrigamiStructureImportTests.file([
            log(1, 0, .number(1.234567)), log(2, 1, .point(2, 3.25)), log(3, 2, .vector(1, 2, 3)),
            log(4, 5, .bool(true)), log(5, 6, .integer(17)), log(6, 13, .json(.map([("id", .int(1))]))),
            log(7, 11, .text(long)), log(8, 255, nil),
        ], cables: [])
        let imported = try OrigamiImport.load(data)
        #expect(imported.warnings.contains { $0.contains("Probe 8") && $0.contains("omitted") })
        let store = DocumentStore(package: try DocumentPackage(fileWrapper: imported.package.fileWrapper()))
        let runtime = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = runtime
        store.runningPrototype(runtime) { runtime.tick(dt: 0) }
        let lines = store.prototypeLog.entries.filter { $0.kind == .log }
        #expect(lines.count == 7)
        let messages = Dictionary(grouping: lines, by: { $0.valueType ?? "" }).mapValues { $0.map(\.message) }
        #expect(messages["FLOAT"] == ["1.23457"])
        #expect(messages["VEC2"] == ["2, 3.25"])
        #expect(messages["VEC3"] == ["1, 2, 3"])
        #expect(messages["BOOLEAN"] == ["true"])
        #expect(messages["INTEGER"] == ["17"])
        #expect(messages["UNSTRUCTURED"] == ["unstructured"])
        #expect(messages["STRING"] == [String(long.prefix(PrototypeLog.messageLimit))])
        #expect(lines.first { $0.valueType == "STRING" }?.length == long.count)
    }
}
