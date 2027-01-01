import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@Suite struct OrigamiImageImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    /// A minimal ORGM buffer: root and component ResourceInfoF entries and one ValueF
    /// that references the root picture, the way Origami stores an Image port's value.
    private struct Fixture {
        var data = Data([0, 0, 0, 0, 79, 82, 71, 77])
        var pictureValue = 0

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
        mutating func info(id: UInt64, type: UInt64, width: UInt64, height: UInt64, scale: Double) -> Int {
            let info = table(7, [0, 1, 4, 5, 6])
            number(slot(info, 0), id, 8)
            number(slot(info, 1), type, 1)
            number(slot(info, 4), width, 8)
            number(slot(info, 5), height, 8)
            number(slot(info, 6), scale.bitPattern, 8)
            return info
        }

        init() {
            let root = table(15, [2, 11])
            number(0, UInt64(root), 4)
            let resources = vector(2)
            link(slot(root, 2), resources)
            let picture = info(id: 11, type: 7, width: 750, height: 750, scale: 2)
            link(resources + 4, picture)
            let clip = info(id: 13, type: 8, width: 1920, height: 1080, scale: 1)
            link(resources + 8, clip)
            let components = table(1, [0])
            link(slot(root, 11), components)
            let entries = vector(1)
            link(slot(components, 0), entries)
            let entry = table(2, [0, 1])
            link(entries + 4, entry)
            let key = string("component.Card")
            link(slot(entry, 0), key)
            let container = table(3, [2])
            link(slot(entry, 1), container)
            let map = table(1, [0])
            link(slot(container, 2), map)
            let pairs = vector(1)
            link(slot(map, 0), pairs)
            let pair = table(2, [0, 1])
            link(pairs + 4, pair)
            number(slot(pair, 0), 12, 8)
            let component = info(id: 12, type: 7, width: 23, height: 37, scale: 2)
            link(slot(pair, 1), component)
            pictureValue = value(referencing: 11)
        }

        mutating func value(referencing resource: UInt64) -> Int {
            let value = table(8, [0, 7])
            number(slot(value, 0), 7, 1)
            number(slot(value, 7), resource, 8)
            return value
        }
    }

    private static let imageID: UInt64 = 7019

    private func imageGraph(_ data: Data = Data(), url: Value? = nil) -> OrigamiGraph {
        var graph = OrigamiGraph(data: data, assets: [:])
        let layer = Layer(name: "Photo", kind: .image)
        graph.patches = [
            Self.imageID: .init(
                builtin: 7019, prototype: "builtin.layer.image", name: "Photo",
                inputs: [Port(id: 90, name: "URL", defaultValue: url ?? .text(""), type: 11, tag: 36),
                         Port(id: 91, name: "Image", type: 7, tag: 9)],
                outputs: [Port(id: 92, name: "", type: 7, tag: 37),
                          Port(id: 93, name: "Natural Size", type: 1, subtype: 2, tag: 1004),
                          Port(id: 94, name: "Scale", type: 0, tag: 1003),
                          Port(id: 95, name: "Loading", type: 5, tag: 2001)]
            ),
        ]
        graph.patchOrder = [Self.imageID]
        graph.layers[Self.imageID] = layer
        graph.nodes[Self.imageID] = PatchNode(kind: PatchKind.view, position: .zero, layerID: layer.id)
        return graph
    }

    private func outputs(_ graph: OrigamiGraph) throws -> [UInt64: Value] {
        // Save and reopen the generated patches before running them.
        let saved = try JSONEncoder().encode(Graph(nodes: graph.generated, connections: []))
        let reopened = try JSONDecoder().decode(Graph.self, from: saved)
        let runtime = Runtime(document: Document(graph: reopened))
        runtime.tick(dt: 0)
        var result: [UInt64: Value] = [:]
        for (port, ref) in graph.routedOutputs[Self.imageID] ?? [:] {
            result[port] = runtime.outputValues(ref).first
        }
        return result
    }

    @Test func resourceTablesKeepTheSizeOriginStoredForEachPicture() throws {
        let fixture = Fixture()
        let resources = try OrigamiGraph(data: fixture.data, assets: [:]).imageResources()
        #expect(resources[11] == OrigamiImageResource(type: 7, size: Size2(width: 750, height: 750), scale: 2))
        #expect(resources[12] == OrigamiImageResource(type: 7, size: Size2(width: 23, height: 37), scale: 2))
        #expect(resources[13]?.type == 8)
    }

    @Test func storedPictureReportsItsNaturalSizeScaleAndLoading() throws {
        let fixture = Fixture()
        var graph = imageGraph(fixture.data)
        graph.valueTables[91] = fixture.pictureValue
        try graph.prepareMedia()
        let values = try outputs(graph)
        #expect(values[93] == .size(Size2(width: 750, height: 750)))
        #expect(values[94] == .number(2))
        #expect(values[95] == .bool(false))
        #expect(values[92] == nil)
        #expect(graph.generated.allSatisfy { $0.kind == "value" })
    }

    @Test func missingOrNonImagePictureReportsZeroSizeAndScale() throws {
        var empty = imageGraph()
        try empty.prepareMedia()
        let none = try outputs(empty)
        #expect(none[93] == .size(.zero))
        #expect(none[94] == .number(0))
        #expect(none[95] == .bool(false))

        var fixture = Fixture()
        let video = fixture.value(referencing: 13)
        var graph = imageGraph(fixture.data)
        graph.valueTables[91] = video
        try graph.prepareMedia()
        let values = try outputs(graph)
        #expect(values[93] == .size(.zero))
        #expect(values[94] == .number(0))
    }

    @Test func pictureWithoutStoredSizeStaysUnrouted() throws {
        var fixture = Fixture()
        let unknown = fixture.value(referencing: 99)
        var graph = imageGraph(fixture.data)
        graph.valueTables[91] = unknown
        graph.connections = [(Self.imageID, 93, 1, 1)]
        try graph.prepareMedia()
        #expect(graph.routedOutputs[Self.imageID]?[93] == nil)
        #expect(graph.routedOutputs[Self.imageID]?[94] == nil)
        #expect(graph.routedOutputs[Self.imageID]?[95] != nil)
        #expect(graph.warnings.contains { $0.contains("without stored size information") })
    }

    /// Component_Viewfinder: the Image loop grows as the Camera's pictures are appended, and
    /// Origami reports a size, a scale and Loading for each of them.
    @Test func cabledPictureIsReportedForEachPictureOfItsLoop() throws {
        let fixture = Fixture()
        var graph = imageGraph(fixture.data)
        graph.resourceNames = [11: "11.png", 12: "12.png", 13: "13.mov"]
        graph.connections = [(1, 1, Self.imageID, 91), (Self.imageID, 94, 2, 2)]
        try graph.prepareMedia()
        #expect(graph.warnings.isEmpty)
        let routes = try #require(graph.routedOutputs[Self.imageID])
        let info = try #require(graph.generated.first { $0.kind == "origamiImageInfo" })
        #expect(routes[93] == PortRef(node: info.id, port: "size"))
        #expect(routes[94] == PortRef(node: info.id, port: "scale"))
        #expect(routes[95] == PortRef(node: info.id, port: "loading"))
        #expect(graph.generated.count == 1)
        let imageInput = try #require(graph.imageInfoInputs[Self.imageID])

        var names = PatchNode(kind: "loopOverArray", position: .zero, valueType: .text)
        names.inputs["array"] = .array(["11.png", "", "13.mov", "capture:1", "0", "capture:2"].map(Value.text))
        let saved = try JSONEncoder().encode(Graph(
            nodes: [names] + graph.generated,
            connections: [Connection(from: PortRef(node: names.id, port: "value"), to: imageInput)]
        ))
        let runtime = Runtime(document: Document(graph: try JSONDecoder().decode(Graph.self, from: saved)))
        runtime.pictureMetadata = { $0 == "capture:1" ? PictureMetadata(size: Size2(width: 640, height: 480), scale: 1) : nil }
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(routes[93]!) == [
            .size(Size2(width: 750, height: 750)), .size(.zero), .size(.zero),
            .size(Size2(width: 640, height: 480)), .size(.zero), .size(.zero),
        ])
        #expect(runtime.outputValues(routes[94]!) == [2, 0, 0, 1, 0, 0].map(Value.number))
        #expect(runtime.outputValues(routes[95]!) == Array(repeating: .bool(false), count: 6))
    }

    @Test func cabledPictureWithoutStoredSizesKeepsOnlyLoading() throws {
        let fixture = Fixture()
        var graph = imageGraph(fixture.data)
        // Picture 12 is not in the archive: a value naming it reads as no picture.
        graph.resourceNames = [11: "11.png"]
        graph.connections = [(1, 1, Self.imageID, 91), (Self.imageID, 94, 2, 2)]
        try graph.prepareMedia()
        #expect(graph.routedOutputs[Self.imageID]?[93] == nil)
        #expect(graph.routedOutputs[Self.imageID]?[94] == nil)
        #expect(try outputs(graph)[95] == .bool(false))
        #expect(graph.warnings.contains { $0.contains("without stored size information") })

        var unsized = imageGraph()
        unsized.resourceNames = [40: "40.png"]
        unsized.connections = [(1, 1, Self.imageID, 91)]
        try unsized.prepareMedia()
        #expect(unsized.routedOutputs[Self.imageID]?[93] == nil)
        #expect(unsized.routedOutputs[Self.imageID]?[95] != nil)
    }

    @Test func urlKeepsNothing() throws {
        var remote = imageGraph(url: .text("https://example.com/photo.png"))
        try remote.prepareMedia()
        #expect(remote.routedOutputs[Self.imageID] == nil)
        #expect(remote.generated.isEmpty)
        #expect(remote.warnings.isEmpty)
    }

    // Point TANGO_ORIGAMI_EXAMPLES at Origami's WelcomeWindowExternal directory.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"] != nil))
    func hoverExampleRoutesEveryImageLayersMetadata() throws {
        let path = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"])
        let url = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("Interaction_Hover.origami")
        var imported: OrigamiGraph?
        let result = try OrigamiImport.load(Data(contentsOf: url), sourceProfile: .displayP3, preview: nil) { imported = $0 }
        let graph = try #require(imported)
        let runtime = Runtime(document: result.package.document)
        runtime.tick(dt: 0)
        let expected: [(patch: UInt64, size: UInt64, scale: UInt64, loading: UInt64, width: Double, height: Double)] = [
            (14288733967211226404, 15016947684977607725, 14093819425880197280, 16621950204252763350, 64, 64),
            (15870986926816240710, 14586102597675500879, 15680860226053474754, 13306073437288341305, 23, 37),
            (9171340242628793177, 7595893438814073424, 8834844850799673053, 1777569832576067025, 64, 64),
        ]
        for image in expected {
            let routes = try #require(graph.routedOutputs[image.patch])
            #expect(runtime.outputValues(try #require(routes[image.size])).first == .size(Size2(width: image.width, height: image.height)))
            #expect(runtime.outputValues(try #require(routes[image.scale])).first == .number(2))
            #expect(runtime.outputValues(try #require(routes[image.loading])).first == .bool(false))
        }
    }
}
