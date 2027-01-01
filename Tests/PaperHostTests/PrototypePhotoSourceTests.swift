import CoreGraphics
import Foundation
import ImageIO
import PaperEngine
import PaperGallery
import PaperModel
import Testing
import UniformTypeIdentifiers
@testable import PaperHost

@Suite struct PrototypePhotoSourceTests {
    private func jpeg() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 24, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let bytes = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2001:01:01 00:00:00"]
        ]
        CGImageDestinationAddImage(writer, try #require(context.makeImage()), properties as CFDictionary)
        try #require(CGImageDestinationFinalize(writer))
        return bytes as Data
    }

    @Test func confirmedSelectionsAndSafeDocumentFilesOnly() async throws {
        let bytes = try jpeg()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let source = PrototypePhotoSource()
        var snapshot: OrigamiPhotoLibrary?
        let assets = ["portrait.jpg": bytes, "library:spoof": bytes, "../outside.jpg": bytes,
                      "https://example.invalid/pic": bytes, "broken.png": Data([0]), "empty.mp4": Data()]
        let picked = ["library:confirmed": file, "not-picked.jpg": file]
        source.refresh(assets: assets, selected: picked) { snapshot = $0 }
        await source.scan?.value
        let library = try #require(snapshot)
        #expect(library.authorized)
        #expect(library.albums.map(\.title) == ["Prototype", "Selected"])
        #expect(library.albums.map(\.names) == [["portrait.jpg"], ["library:confirmed"]])
        #expect(library.assets.map(\.name) == ["portrait.jpg", "library:confirmed"])
        for item in library.assets {
            #expect(item.size == Size2(width: 12, height: 24))
            #expect(item.created == Date(timeIntervalSinceReferenceDate: 0).timeIntervalSince1970)
            #expect(!item.video)
        }
        #expect(source.poster(named: "portrait.jpg") == nil)
        source.refresh(assets: assets, selected: picked) { _ in Issue.record("Unchanged selection was published again") }
        await source.scan?.value
    }

    @Test func replacingOrCancellingAScanDiscardsItsResult() async throws {
        let source = PrototypePhotoSource()
        let assets = ["a.jpg": try jpeg()]
        var publications: [[String]] = []
        source.refresh(assets: assets, selected: [:]) { publications.append($0.assets.map(\.name)) }
        let previous = source.scan
        source.refresh(assets: ["a.jpg": Data()], selected: [:]) { publications.append($0.assets.map(\.name)) }
        await previous?.value
        await source.scan?.value
        source.refresh(assets: assets, selected: [:]) { publications.append($0.assets.map(\.name)) }
        let cancelled = source.scan
        source.cancel()
        await cancelled?.value
        #expect(publications == [[]])
    }

    @Test func hostIndexesOnDemandAndForgetsConfirmedSelectionsOnRestart() async throws {
        let bytes = try jpeg()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let button = PatchNode(kind: PatchKind.button)
        let picker = PatchNode(kind: "photoLibrary")
        var doc = Document(screen: Layer(kind: .screen), graph: Graph(nodes: [button, picker]))
        doc.graph.connect(from: .init(node: button.id, port: "pressed"), to: .init(node: picker.id, port: "choose"))
        let host = PrototypeHost(package: .init(document: doc, assets: ["card.jpg": bytes]), sendsRequests: false)
        defer { host.stop() }
        let runtime = host.runtime
        #expect(host.photoSource.scan == nil)
        let library = PatchNode(kind: "origamiPhotoLibrary")
        doc.graph.add(library)
        host.update(document: doc)
        func names() -> [Value] {
            runtime.tick(dt: 0)
            return runtime.outputValues(.init(node: library.id, port: "media"))
        }
        await host.photoSource.scan?.value
        #expect(names() == [.text("card.jpg")])
        let registered = host.photoPicker.registerPhotos([file, file])
        var pending: UUID?
        runtime.pickPhoto = { pending = $0 }
        runtime.press(control: button.id)
        runtime.tick(dt: 1 / 60)
        let request = try #require(pending)
        runtime.finishPickingPhotos(UUID(), names: [registered[1]])
        runtime.finishPickingPhotos(request, names: [registered[0]])
        await host.photoSource.scan?.value
        #expect(Set(names().map(\.textValue)) == ["card.jpg", registered[0]])
        host.update(document: doc, assets: [:], restartToken: 1)
        await host.photoSource.scan?.value
        #expect(names().isEmpty)
        host.update(document: doc, assets: ["other.jpg": bytes])
        let stale = try #require(host.photoSource.scan)
        doc.graph.remove(library.id)
        host.update(document: doc)
        await stale.value
        #expect(!runtime.origamiPhotoLibrary.authorized)
        #expect(host.photoSource.scan == nil)
    }

    @Test func moviePlaysOriginalAndMakesOnePosterOnlyOnDemand() async throws {
        let package = try #require(Gallery.item("video")).package()
        let name = "Sunset.mov"
        let data = try #require(package.assets[name])
        let source = PrototypePhotoSource()
        var item: OrigamiPhotoLibrary.Asset?
        source.refresh(assets: [name: data], selected: [:]) { item = $0.assets.first }
        await source.scan?.value
        let movie = try #require(item)
        #expect(movie.video && movie.name == name)
        #expect(movie.size == Size2(width: 480, height: 270))
        #expect(abs(movie.duration - 4) < 0.1)
        let url = try #require(source.movieURL(named: name))
        #expect(url.isFileURL)
        #expect(try Data(contentsOf: url) == data)
        #expect(source.generating == nil)
        var wakes = 0
        source.wake = { wakes += 1 }
        let pictures = PictureStore()
        pictures.moviePoster = source.poster(named:)
        for _ in 0..<3 { #expect(pictures.picture(named: name, assets: package.assets, registry: nil) == nil) }
        await source.generating?.value
        let poster = try #require(pictures.picture(named: name, assets: package.assets, registry: nil))
        #expect(poster.width == 480 && poster.height == 270)
        #expect(pictures.decodes == 0)
        #expect(wakes == 1)
        source.cancel()
        #expect(source.movieURL(named: name) == nil)
        #expect(source.poster(named: name) == nil)
        source.refresh(assets: [name: data], selected: [:]) { item = $0.assets.first }
        await source.scan?.value
        _ = source.poster(named: name)
        let pending = try #require(source.generating)
        source.cancel()
        await pending.value
        #expect(wakes == 1)
    }
}
