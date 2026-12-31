import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiImportTests {
    @Test func importsAnEditableNestedView() throws {
        let result = try OrigamiImport.load(OrigamiFixture.graph())
        let group = try #require(result.package.document.screen.children.first)
        #expect(group.name == "Imported card")
        #expect(group.value(.opacity) == .number(0.4))
        let store = DocumentStore(package: result.package)
        store.setProperty(.opacity, of: group.id, to: .number(0.8))
        #expect(store.document.layer(group.id)?.value(.opacity) == .number(0.8))
        #expect(result.warnings.contains { $0.contains("layout") })
    }

    @Test func sharedControlsRemainAboveEveryImportedPage() throws {
        let document = try OrigamiImport.load(OrigamiFixture.pagesWithSharedControl()).package.document
        let runtime = Runtime(document: document)
        let control = try #require(document.screen.children.first { !$0.isPage })
        let pages = document.screen.pages
        #expect(pages.count == 2)
        for page in pages {
            runtime.startPage = page.id
            runtime.restart()
            runtime.tick(dt: 1.0 / 60)
            #expect(runtime.resolved.find(page.id)?.size == runtime.resolved.size)
            let point = try #require(ViewerSnapshot.center(of: control.id, in: runtime.resolved))
            let hits = runtime.resolved.hits(at: point).map(\.layer)
            #expect(hits.first == control.id)
            #expect(hits.contains(page.id))
        }
    }

    @Test func importedGraphDrivesTheView() throws {
        let result = try OrigamiImport.load(OrigamiFixture.graph())
        let layer = try #require(result.package.document.screen.children.first)
        let runtime = Runtime(document: result.package.document)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.resolved.find(layer.id)?.opacity == 0.5)
        runtime.tick(dt: 1.0 / 60)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func extraOperandsAffectTheImportedResult() throws {
        let result = try OrigamiImport.load(OrigamiFixture.graph(operandCount: 3))
        let layer = try #require(result.package.document.screen.children.first)
        let runtime = Runtime(document: result.package.document)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.resolved.find(layer.id)?.opacity == 0.75)
    }

    @Test func importsStoredZipAssetsAndRejectsBadChecksum() throws {
        let archive = OrigamiFixture.zip([
            ("Example.diamond/graph", OrigamiFixture.graph()),
            ("Example.diamond/resources/42.png", Data([1, 2, 3])),
        ])
        let result = try OrigamiImport.load(archive)
        #expect(result.package.assets["42.png"] == Data([1, 2, 3]))
        var corrupt = archive
        let payload = 30 + "Example.diamond/graph".utf8.count
        corrupt[payload + 4] = 0
        #expect(throws: OrigamiImport.Error.self) { try OrigamiImport.load(corrupt) }
    }

    @Test func importsSlicesAtTheirOwnOrigin() throws {
        let graph = OrigamiFixture.graph()
        let zip = OrigamiFixture.zip([("Example.diamond/graph", graph)])
        for file in [graph, zip] {
            let data = Data(repeating: 0xff, count: 37) + file
            let result = try OrigamiImport.load(data.dropFirst(37))
            #expect(result.package.document.screen.children.first?.name == "Imported card")
        }
    }

    @Test func rejectsMismatchedCableTypesWithoutLosingTheView() throws {
        let result = try OrigamiImport.load(OrigamiFixture.graph(property: "Background"))
        #expect(result.package.document.screen.children.first?.name == "Imported card")
        #expect(result.package.document.graph.connections.isEmpty)
        #expect(result.warnings.contains { $0.contains("number to color") })
    }

    @Test func rejectsTruncatedAndInvalidGraphs() {
        let graph = OrigamiFixture.graph()
        #expect(throws: OrigamiImport.Error.self) { try OrigamiImport.load(Data(graph.prefix(12))) }
        #expect(throws: OrigamiImport.Error.self) { try OrigamiImport.load(Data([0, 1, 2, 3])) }
        var corrupt = graph
        corrupt[0] = 0xff
        corrupt[1] = 0xff
        corrupt[2] = 0xff
        corrupt[3] = 0x7f
        #expect(throws: OrigamiImport.Error.self) { try OrigamiImport.load(corrupt) }
    }
}

/// Builds a small ORGM file without relying on another application's installation.
private enum OrigamiFixture {
    struct Builder {
        var data = Data([0, 0, 0, 0, 79, 82, 71, 77])

        mutating func number(_ offset: Int, _ value: UInt64, _ size: Int) {
            for index in 0..<size { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
        }
        mutating func table(_ fields: Int, _ present: [Int]) -> Int {
            let vtable = data.count
            data.append(Data(count: 4 + fields * 2))
            let object = data.count
            data.append(Data(count: 8 + fields * 8))
            number(vtable, UInt64(4 + fields * 2), 2)
            number(vtable + 2, UInt64(8 + fields * 8), 2)
            number(object, UInt64(object - vtable), 4)
            for index in present { number(vtable + 4 + index * 2, UInt64(8 + index * 8), 2) }
            return object
        }
        func slot(_ object: Int, _ index: Int) -> Int { object + 8 + index * 8 }
        mutating func link(_ location: Int, _ target: Int) { number(location, UInt64(target - location), 4) }
        mutating func vector(_ count: Int) -> Int {
            let start = data.count
            data.append(Data(count: 4 + count * 4))
            number(start, UInt64(count), 4)
            return start
        }
        mutating func string(_ text: String) -> Int {
            let start = data.count, bytes = Array(text.utf8)
            data.append(Data(count: 4))
            number(start, UInt64(bytes.count), 4)
            data.append(contentsOf: bytes)
            data.append(0)
            return start
        }
    }

    static func zip(_ entries: [(String, Data)]) -> Data {
        func little(_ value: UInt64, _ count: Int) -> Data {
            Data((0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        func crc(_ bytes: Data) -> UInt32 {
            var value: UInt32 = 0xffffffff
            for byte in bytes {
                value ^= UInt32(byte)
                for _ in 0..<8 { value = (value >> 1) ^ (value & 1 == 0 ? 0 : 0xedb88320) }
            }
            return value ^ 0xffffffff
        }
        var archive = Data(), directory = Data()
        for (path, content) in entries {
            let name = Data(path.utf8), offset = archive.count, sum = crc(content)
            archive.append(little(0x04034b50, 4))
            archive.append(little(20, 2))
            archive.append(little(0, 2))
            archive.append(little(0, 2))
            archive.append(Data(count: 4))
            archive.append(little(UInt64(sum), 4))
            archive.append(little(UInt64(content.count), 4))
            archive.append(little(UInt64(content.count), 4))
            archive.append(little(UInt64(name.count), 2))
            archive.append(little(0, 2))
            archive.append(name)
            archive.append(content)
            directory.append(little(0x02014b50, 4))
            directory.append(little(20, 2))
            directory.append(little(20, 2))
            directory.append(little(0, 2))
            directory.append(little(0, 2))
            directory.append(Data(count: 4))
            directory.append(little(UInt64(sum), 4))
            directory.append(little(UInt64(content.count), 4))
            directory.append(little(UInt64(content.count), 4))
            directory.append(little(UInt64(name.count), 2))
            directory.append(Data(count: 12))
            directory.append(little(UInt64(offset), 4))
            directory.append(name)
        }
        let start = archive.count
        archive.append(directory)
        archive.append(little(0x06054b50, 4))
        archive.append(Data(count: 4))
        archive.append(little(UInt64(entries.count), 2))
        archive.append(little(UInt64(entries.count), 2))
        archive.append(little(UInt64(directory.count), 4))
        archive.append(little(UInt64(start), 4))
        archive.append(little(0, 2))
        return archive
    }

    static func pagesWithSharedControl() -> Data {
        var b = Builder()
        let root = b.table(5, [4])
        b.number(0, UInt64(root), 4)
        let patch = b.table(11, [3, 9])
        b.link(b.slot(root, 4), patch)
        let patches = b.vector(3)
        b.link(b.slot(patch, 9), patches)
        let hierarchy = b.table(3, [1])
        b.link(b.slot(patch, 3), hierarchy)
        let children = b.vector(3)
        b.link(b.slot(hierarchy, 1), children)
        for (index, prototype) in ["ios.Screen", "desktop.Screen", "builtin.layer.layer"].enumerated() {
            let id = UInt64(index + 1)
            let child = b.table(3, [0])
            b.link(children + 4 * (index + 1), child)
            b.number(b.slot(child, 0), id, 8)
            let layer = b.table(11, [0, 1, 2])
            b.link(patches + 4 * (index + 1), layer)
            b.number(b.slot(layer, 0), id, 8)
            b.number(b.slot(layer, 1), 7000, 2)
            let kind = b.string(prototype)
            b.link(b.slot(layer, 2), kind)
        }
        return b.data
    }

    static func graph(property: String = "Opacity", operandCount: Int = 2) -> Data {
        var b = Builder()
        let root = b.table(5, [3, 4])
        b.number(0, UInt64(root), 4)
        let patch = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), patch)
        let patches = b.vector(2)
        b.link(b.slot(patch, 9), patches)
        let hierarchy = b.table(3, [1])
        b.link(b.slot(patch, 3), hierarchy)
        let children = b.vector(1)
        b.link(b.slot(hierarchy, 1), children)
        let layerHierarchy = b.table(3, [0])
        b.link(children + 4, layerHierarchy)
        b.number(b.slot(layerHierarchy, 0), 42, 8)
        let layer = b.table(11, [0, 1, 4, 5])
        b.link(patches + 4, layer)
        b.number(b.slot(layer, 0), 42, 8)
        b.number(b.slot(layer, 1), 7000, 2)
        let name = b.string("Imported card")
        b.link(b.slot(layer, 4), name)
        let inputs = b.vector(1)
        b.link(b.slot(layer, 5), inputs)
        let port = b.table(5, [0, 2])
        b.link(inputs + 4, port)
        b.number(b.slot(port, 0), 99, 8)
        let portName = b.string(property)
        b.link(b.slot(port, 2), portName)
        let map = b.table(1, [0])
        b.link(b.slot(root, 3), map)
        let entries = b.vector(1)
        b.link(b.slot(map, 0), entries)
        let entry = b.table(2, [0, 1])
        b.link(entries + 4, entry)
        b.number(b.slot(entry, 0), 99, 8)
        let value = b.table(2, [1])
        b.link(b.slot(entry, 1), value)
        b.number(b.slot(value, 1), Double(0.4).bitPattern, 8)
        let add = b.table(11, [0, 1, 5, 6])
        b.link(patches + 8, add)
        b.number(b.slot(add, 0), 43, 8)
        b.number(b.slot(add, 1), 1000, 2)
        let addInputs = b.vector(operandCount)
        b.link(b.slot(add, 5), addInputs)
        for index in 0..<operandCount {
            let input = b.table(5, [0, 2, 4])
            b.link(addInputs + 4 + index * 4, input)
            b.number(b.slot(input, 0), UInt64(100 + index), 8)
            let label = b.string("")
            b.link(b.slot(input, 2), label)
            let literal = b.table(2, [1])
            b.link(b.slot(input, 4), literal)
            b.number(b.slot(literal, 1), Double(0.25).bitPattern, 8)
        }
        let outputs = b.vector(1)
        b.link(b.slot(add, 6), outputs)
        let output = b.table(3, [0, 2])
        b.link(outputs + 4, output)
        b.number(b.slot(output, 0), 200, 8)
        let outputName = b.string("Result")
        b.link(b.slot(output, 2), outputName)
        let cables = b.vector(1)
        b.link(b.slot(patch, 10), cables)
        let cable = b.table(4, [0, 1, 2, 3])
        b.link(cables + 4, cable)
        b.number(b.slot(cable, 0), 43, 8)
        b.number(b.slot(cable, 1), 200, 8)
        b.number(b.slot(cable, 2), 42, 8)
        b.number(b.slot(cable, 3), 99, 8)
        return b.data
    }
}
