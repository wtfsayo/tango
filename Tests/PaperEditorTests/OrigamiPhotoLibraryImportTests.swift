import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor @Suite struct OrigamiPhotoLibraryImportTests {
    private typealias Asset = OrigamiPhotoLibrary.Asset
    private typealias Port = OrigamiStructureImportTests.SourcePort

    private static let beach = Asset(name: "Beach", size: Size2(width: 4032, height: 3024), created: 300, favorite: true)
    private static let clip = Asset(name: "Clip", size: Size2(width: 1920, height: 1080), video: true, duration: 12.5, created: 500)
    private static let alps = Asset(name: "Alps", size: Size2(width: 800, height: 600), created: 100)
    private static let reel = Asset(name: "reel", size: Size2(width: 720, height: 1280), video: true, duration: 30, created: 400)

    private func values(_ runtime: Runtime, _ node: PatchNode, _ port: String) -> [Value] {
        runtime.outputValues(.init(node: node.id, port: port))
    }

    @Test func taggedReorderedPortsRunFromSuppliedMediaThroughEditsAndReopen() throws {
        let data = OrigamiStructureImportTests.file([
            .init(id: 1, builtin: 7110, name: "Library", inputs: [
                Port(id: 14, tag: 304, type: 11, literal: .text("Trips")),
                Port(id: 11, tag: 301, type: 6, literal: .integer(2), subtype: 2),
                Port(id: 13, tag: 303, type: 6, literal: .integer(0), subtype: 2),
                Port(id: 12, tag: 302, type: 6, literal: .integer(1), subtype: 2),
            ], outputs: [Port(id: 17, tag: 203, type: 5), Port(id: 16, tag: 202, type: 23), Port(id: 15, tag: 201, type: 6, subtype: 1)]),
            .init(id: 2, builtin: 7115, name: "Info", inputs: [Port(id: 21, tag: 100, type: 23)], outputs: [
                Port(id: 22, tag: 201, type: 1, subtype: 2), Port(id: 23, tag: 204, type: 7), Port(id: 24, tag: 205, type: 8),
                Port(id: 26, tag: 203, type: 5), Port(id: 25, tag: 202, type: 5),
            ]),
        ], cables: [((1, 16), (2, 21))])
        let result = try OrigamiImport.load(data)
        #expect(!result.warnings.contains { $0.contains("omitted") })
        let store = DocumentStore(package: result.package)
        let library = try #require(store.document.graph.nodes.first { $0.name == "Library" })
        let info = try #require(store.document.graph.nodes.first { $0.name == "Info" })
        #expect(library.kind == OrigamiPhotoKind.library.rawValue && info.kind == OrigamiPhotoKind.media.rawValue)
        #expect(library.inputs["sortBy"] == .number(2) && library.inputs["order"] == .number(1))
        #expect(library.inputs["mediaType"] == .number(0) && library.inputs["album"] == .text("Trips"))
        #expect(store.document.graph.connections.contains(.init(from: .init(node: library.id, port: "media"),
                                                                to: .init(node: info.id, port: "asset"))))

        let runtime = Runtime(document: store.document)
        _ = runtime.tick(dt: 0)
        // Nothing supplied yet: no access, empty loops.
        #expect(values(runtime, library, "error") == [.bool(true)])
        #expect(values(runtime, library, "media").isEmpty)

        let supplied = OrigamiPhotoLibrary(assets: [Self.beach, Self.clip, Self.alps, Self.reel],
                                           albums: [.init(title: "Trips", names: ["Clip", "Alps", "Beach"])], authorized: true)
        runtime.origamiPhotoLibrary = supplied
        _ = runtime.tick(dt: 0)
        // Size, Descending: smallest pixel area first.
        #expect(values(runtime, library, "media") == [.text("Alps"), .text("Clip"), .text("Beach")])
        #expect(values(runtime, library, "index") == [.number(0), .number(1), .number(2)])
        #expect(values(runtime, library, "error") == [.bool(false)])
        #expect(values(runtime, info, "image") == [.text("Alps"), .text("Clip"), .text("Beach")])
        #expect(values(runtime, info, "video") == [.text(""), .text("Clip"), .text("")])
        #expect(values(runtime, info, "naturalSize") == [.size(Self.alps.size), .size(Self.clip.size), .size(Self.beach.size)])
        #expect(values(runtime, info, "playable") == [.bool(false), .bool(true), .bool(false)])
        #expect(values(runtime, info, "favorite") == [.bool(false), .bool(false), .bool(true)])

        // A late edit to a setting, then to the supplied media.
        store.setLiteral(.number(2), node: library.id, port: "mediaType")
        runtime.update(document: store.document)
        _ = runtime.tick(dt: 0)
        #expect(values(runtime, library, "media") == [.text("Clip")])
        runtime.origamiPhotoLibrary = OrigamiPhotoLibrary(
            assets: supplied.assets, albums: [.init(title: "Trips", names: ["reel", "Clip"])], authorized: true)
        _ = runtime.tick(dt: 0)
        #expect(values(runtime, library, "media") == [.text("reel"), .text("Clip")])
        #expect(values(runtime, info, "playable") == [.bool(true), .bool(true)])
        runtime.origamiPhotoLibrary = .unavailable
        _ = runtime.tick(dt: 0)
        #expect(values(runtime, library, "error") == [.bool(true)])
        #expect(values(runtime, library, "media").isEmpty)

        let document = try PaperModel.Document.decode(from: store.document.encoded())
        let reopened = try #require(document.graph.nodes.first { $0.id == library.id })
        #expect(reopened.inputs["mediaType"] == .number(2) && reopened.inputs["sortBy"] == .number(2))
        let again = Runtime(document: document)
        again.origamiPhotoLibrary = supplied
        _ = again.tick(dt: 0)
        #expect(values(again, library, "media") == [.text("Clip")])
        #expect(values(again, info, "video") == [.text("Clip")])
    }

    @Test func unnamedPortsKeepNumericEnumCablesFromAlbumsAcrossSourceChanges() throws {
        let data = OrigamiStructureImportTests.file([
            .init(id: 1, builtin: 7114, name: "Albums", inputs: [
                Port(id: 11, tag: 0, type: 6, literal: .integer(1), subtype: 2), Port(id: 12, tag: 0, type: 6, literal: .integer(0), subtype: 2),
            ], outputs: [Port(id: 13, tag: 0, type: 6, subtype: 1), Port(id: 14, tag: 0, type: 11), Port(id: 15, tag: 0, type: 7),
                         Port(id: 16, tag: 0, type: 6), Port(id: 17, tag: 0, type: 5)]),
            .init(id: 2, builtin: 7110, name: "Filtered", inputs: [
                Port(id: 21, tag: 0, type: 6, literal: .integer(0), subtype: 2), Port(id: 22, tag: 0, type: 6, literal: .integer(0), subtype: 2),
                Port(id: 23, tag: 0, type: 6, literal: .integer(0), subtype: 2), Port(id: 24, tag: 0, type: 11, literal: .text("")),
            ], outputs: [Port(id: 25, tag: 0, type: 6, subtype: 1), Port(id: 26, tag: 0, type: 23), Port(id: 27, tag: 0, type: 5)]),
        ], cables: [((1, 16), (2, 23)), ((1, 14), (2, 24))])
        let result = try OrigamiImport.load(data)
        #expect(!result.warnings.contains { $0.contains("omitted") })
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let albums = try #require(document.graph.nodes.first { $0.name == "Albums" })
        let filtered = try #require(document.graph.nodes.first { $0.name == "Filtered" })
        #expect(albums.inputs["sortBy"] == .number(1) && albums.inputs["order"] == .number(0))
        #expect(document.graph.connections.contains(.init(from: .init(node: albums.id, port: "count"),
                                                          to: .init(node: filtered.id, port: "mediaType"))))
        #expect(document.graph.connections.contains(.init(from: .init(node: albums.id, port: "title"),
                                                          to: .init(node: filtered.id, port: "album"))))

        let runtime = Runtime(document: document)
        runtime.origamiPhotoLibrary = OrigamiPhotoLibrary(
            assets: [Self.beach, Self.clip, Self.alps, Self.reel],
            albums: [.init(title: "Stills", names: ["Beach"]), .init(title: "Trips", names: ["Clip", "Beach", "reel"])],
            authorized: true)
        _ = runtime.tick(dt: 0)
        // Count, Ascending: Trips (3) first, so row 0 sends Album Trips and Media Type 3, which matches nothing.
        #expect(values(runtime, albums, "title") == [.text("Trips"), .text("Stills")])
        #expect(values(runtime, albums, "cover") == [.text("Clip"), .text("Beach")])
        #expect(values(runtime, albums, "count") == [.number(3), .number(1)])
        #expect(values(runtime, filtered, "media").isEmpty)
        #expect(values(runtime, filtered, "error") == [.bool(false)])

        // A name with no supplied asset isn't counted, so Trips still counts 3.
        runtime.origamiPhotoLibrary = OrigamiPhotoLibrary(
            assets: [Self.beach, Self.clip, Self.alps, Self.reel],
            albums: [.init(title: "Stills", names: ["Beach"]), .init(title: "Trips", names: ["Clip", "Alps", "reel", "Gone"])],
            authorized: true)
        _ = runtime.tick(dt: 0)
        #expect(values(runtime, albums, "count") == [.number(3), .number(1)])
        runtime.origamiPhotoLibrary = OrigamiPhotoLibrary(
            assets: [Self.beach, Self.clip, Self.alps, Self.reel],
            albums: [.init(title: "Stills", names: ["Beach"]), .init(title: "Trips", names: ["reel", "Alps"])],
            authorized: true)
        _ = runtime.tick(dt: 0)
        // Trips now holds two items, so the cabled Media Type 2 keeps its videos.
        #expect(values(runtime, albums, "title") == [.text("Trips"), .text("Stills")])
        #expect(values(runtime, filtered, "media") == [.text("reel")])
        #expect(values(runtime, filtered, "index") == [.number(0)])
    }

    @Test func outOfRangeCodesAndNamedPortsSurviveImportAndReopen() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1, 2]
        graph.patches[1] = .init(builtin: 0, prototype: "builtin.photoLibrary", name: "", inputs: [
            .init(id: 11, name: "Order", defaultValue: .number(256), type: 6, subtype: 2),
            .init(id: 12, name: "Sort By", defaultValue: .number(259), type: 6, subtype: 2),
            .init(id: 13, name: "Media Type", defaultValue: .number(-1), type: 6, subtype: 2),
        ], outputs: [.init(id: 14, name: "Photo Media", defaultValue: nil, type: 23),
                     .init(id: 15, name: "Error", defaultValue: nil, type: 5)])
        graph.patches[2] = .init(builtin: 0, prototype: "builtin.photoMediaInfo", name: "Info", inputs: [
            .init(id: 21, name: "Asset", defaultValue: .number(0), type: 23),
        ], outputs: [.init(id: 22, name: "isFavorite", defaultValue: nil, type: 5),
                     .init(id: 23, name: "Natural Size", defaultValue: nil, type: 1, subtype: 2)])
        #expect(graph.handlesPhotoLibrary(try #require(graph.patches[1])))
        graph.preparePhotoLibrary()
        let library = try #require(graph.nodes[1])
        let info = try #require(graph.nodes[2])
        #expect(library.kind == OrigamiPhotoKind.library.rawValue && library.name == nil)
        #expect(graph.ports[1] == [11: "order", 12: "sortBy", 13: "mediaType", 14: "media", 15: "error"])
        #expect(graph.ports[2] == [21: "asset", 22: "favorite", 23: "naturalSize"])
        #expect(info.inputs["asset"] == nil)

        let document = try PaperModel.Document.decode(from: PaperModel.Document(graph: Graph(nodes: [library, info])).encoded())
        let reopened = try #require(document.graph.nodes.first { $0.id == library.id })
        #expect(reopened.inputs == ["order": .number(256), "sortBy": .number(259), "mediaType": .number(-1)])
        let runtime = Runtime(document: document)
        runtime.origamiPhotoLibrary = OrigamiPhotoLibrary(assets: [Self.beach, Self.clip, Self.reel], albums: [], authorized: true)
        _ = runtime.tick(dt: 0)
        // Media Type −1 reads as 255, which matches nothing.
        #expect(values(runtime, library, "media").isEmpty)
        // An unconnected Asset reads the first name: Beach's flags and size.
        #expect(values(runtime, info, "favorite") == [.bool(true)])
        #expect(values(runtime, info, "naturalSize") == [.size(Self.beach.size)])
        var edited = document
        let index = try #require(edited.graph.nodes.firstIndex { $0.id == library.id })
        edited.graph.nodes[index].inputs["mediaType"] = .number(0)
        runtime.update(document: edited)
        _ = runtime.tick(dt: 0)
        // Sort By 259 is 3 Duration; Order 256 is 0 Ascending, longest first.
        #expect(values(runtime, library, "media") == [.text("reel"), .text("Clip"), .text("Beach")])
    }
}
