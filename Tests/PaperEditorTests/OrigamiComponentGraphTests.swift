import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiComponentGraphTests {
    private func echo(version: Int32 = 132, compatibility: Int32 = 130, kind: UInt64 = 2) -> Data {
        var b = OrigamiFixture.Builder()
        let file = b.file([4], version: version, compatibility: compatibility)
        let patch = b.table(12, [0, 2, 5, 6, 10, 11])
        b.link(b.slot(file, 4), patch)
        b.number(b.slot(patch, 0), 100, 8)
        b.number(b.slot(patch, 11), kind, 2)
        let prototype = b.string("test.Echo")
        b.link(b.slot(patch, 2), prototype)
        for (field, name) in [(5, "Amount"), (6, "Echo")] {
            let ports = b.vector(1)
            b.link(b.slot(patch, field), ports)
            let port = b.table(5, field == 5 ? [0, 2, 3, 4] : [0, 2, 3])
            b.link(ports + 4, port)
            b.number(b.slot(port, 0), UInt64(100 + field), 8)
            let label = b.string(name)
            b.link(b.slot(port, 2), label)
            let type = OrigamiFixture.typeInfo(&b, type: 0)
            b.link(b.slot(port, 3), type)
            if field == 5 {
                let value = OrigamiFixture.numberValue(&b, 37)
                b.link(b.slot(port, 4), value)
            }
        }
        let cables = b.vector(1)
        b.link(b.slot(patch, 10), cables)
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (100, 105), to: (100, 106))
        return b.data
    }

    @Test func logicDefinitionPublishesItsInputWithoutAddingAView() throws {
        let slice = (Data([0]) + echo(version: 135, compatibility: 132)).dropFirst()
        let data = try OrigamiComponentGraph.instantiate(slice)
        var source = OrigamiGraph(data: data, assets: [:], sourceProfile: .sRGB)
        let document = try source.load(retainSource: true)
        #expect(document.screen.children.isEmpty)
        let instance = try #require(source.rootPatches.first)
        #expect(instance.value.prototype == "test.Echo")
        #expect(instance.value.inputs.first?.name == "Amount")
        let output = try #require(source.routedOutputs[instance.key]?[106])
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(output) == .number(37))
    }

    @Test func layerUsesItsEmbeddedDependencyAndStoredOpacity() throws {
        var b = OrigamiFixture.Builder()
        let file = b.file([2, 3, 4, 14])
        let resources = b.vector(1)
        b.link(b.slot(file, 2), resources)
        let resource = b.table(9, [0, 1, 8])
        b.link(resources + 4, resource)
        b.number(b.slot(resource, 0), 77, 8)
        b.number(b.slot(resource, 1), 7, 1)
        let name = b.string("Card.png")
        b.link(b.slot(resource, 8), name)
        func body(_ b: inout OrigamiFixture.Builder, _ name: String, child: String, kind: UInt64) -> Int {
            let patch = b.table(12, kind == 4 ? [0, 1, 2, 3, 5, 9, 10, 11] : [0, 1, 2, 3, 9, 11])
            b.number(b.slot(patch, 0), 100, 8)
            b.number(b.slot(patch, 1), 7000, 2)
            b.number(b.slot(patch, 11), 2, 2)
            let prototype = b.string(name)
            b.link(b.slot(patch, 2), prototype)
            let hierarchy = b.table(2, [1])
            b.link(b.slot(patch, 3), hierarchy)
            let layers = b.vector(1)
            b.link(b.slot(hierarchy, 1), layers)
            let layer = b.table(1, [0])
            b.link(layers + 4, layer)
            b.number(b.slot(layer, 0), 101, 8)
            let patches = b.vector(1)
            b.link(b.slot(patch, 9), patches)
            let view = b.table(12, [0, 1, 2, 4, 5, 11])
            b.link(patches + 4, view)
            b.number(b.slot(view, 0), 101, 8)
            b.number(b.slot(view, 1), 7000, 2)
            b.number(b.slot(view, 11), kind, 2)
            for field in [2, 4] {
                let text = b.string(child)
                b.link(b.slot(view, field), text)
            }
            func opacityInput(_ parent: Int, id: UInt64) {
                let inputs = b.vector(1)
                b.link(b.slot(parent, 5), inputs)
                let opacity = b.table(4, [0, 2, 3])
                b.link(inputs + 4, opacity)
                b.number(b.slot(opacity, 0), id, 8)
                let label = b.string("Opacity")
                b.link(b.slot(opacity, 2), label)
                let type = OrigamiFixture.typeInfo(&b, type: 0)
                b.link(b.slot(opacity, 3), type)
            }
            opacityInput(view, id: 102)
            if kind == 4 {
                opacityInput(patch, id: 103)
                let cables = b.vector(1)
                b.link(b.slot(patch, 10), cables)
                OrigamiFixture.cable(&b, vector: cables, index: 0, from: (100, 103), to: (101, 102))
            }
            return patch
        }
        let card = body(&b, "test.Card", child: "test.Face", kind: 5)
        b.link(b.slot(file, 4), card)
        let external = b.vector(1)
        b.link(b.slot(file, 14), external)
        let dependency = b.table(1, [0])
        b.link(external + 4, dependency)
        let container = b.table(1, [0])
        b.link(b.slot(dependency, 0), container)
        let face = body(&b, "test.Face", child: "builtin.layer.layer", kind: 4)
        b.link(b.slot(container, 0), face)
        let map = b.table(1, [0])
        b.link(b.slot(file, 3), map)
        let entries = b.vector(1)
        b.link(b.slot(map, 0), entries)
        let entry = b.table(2, [0, 1])
        b.link(entries + 4, entry)
        b.number(b.slot(entry, 0), 102, 8)
        let value = OrigamiFixture.numberValue(&b, 0.375)
        b.link(b.slot(entry, 1), value)

        let data = try OrigamiComponentGraph.instantiate(b.data)
        var source = OrigamiGraph(data: data, assets: ["Card.png": Data()], sourceProfile: .sRGB)
        let document = try source.load(retainSource: true)
        #expect(source.resourceNames[77] == "Card.png")
        let layer = try #require(document.screen.children.first)
        #expect(layer.value(.opacity) == .number(0.375))
        #expect(source.patches.values.contains { $0.prototype == "builtin.layer.layer" })
    }

    @Test func rejectsIncompatibleVersionsBeforeRewriting() {
        #expect(throws: OrigamiImport.Error.formatTooOld) { try OrigamiComponentGraph.instantiate(echo(version: 124)) }
        #expect(throws: OrigamiImport.Error.formatTooNew) { try OrigamiComponentGraph.instantiate(echo(compatibility: 133)) }
    }

    @Test func rejectsNonDefinitionsAndBrokenOffsets() throws {
        let graph = echo()
        var badMagic = graph
        badMagic[4] = 0
        var pastEnd = graph
        let input = OrigamiFlatbuffer(data: graph)
        let root = try input.reference(0)
        let definition = try #require(try input.table(root, 4))
        let inputs = try #require(try input.field(definition, 5))
        pastEnd[inputs + 3] = 255
        for data in [Data(), badMagic, pastEnd, graph.dropLast(), echo(kind: 1), echo(kind: 5)] {
            #expect(throws: OrigamiImport.Error.invalidGraph) { try OrigamiComponentGraph.instantiate(data) }
        }
    }
}
