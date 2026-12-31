import CoreGraphics
import QuartzCore
import Testing
import PaperModel
import PaperEngine
@testable import PaperRender

@Suite struct OrigamiScreenPushRenderingTests {
    @Test func pushDimsOnlyTheUnderlyingScreenAndKeepsPageClipping() throws {
        var under = Layer.newPage(name: "Under")
        under.set(.fill, .color(ColorValue(red: 0, green: 0, blue: 1)))
        var pushed = Layer.newPage(name: "Push")
        // This red strip would cover the edge shadow if push disabled page clipping.
        pushed.children = [Layer(kind: .view, properties: [
            .position: .point(Point2(x: -10, y: 0)), .size: .size(Size2(width: 10, height: 60)),
            .fill: .color(ColorValue(red: 1, green: 0, blue: 0)),
        ])]
        let root = Layer(kind: .screen, properties: [.size: .size(Size2(width: 80, height: 60))], children: [under, pushed])
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        func render(_ push: ImportedPush?, at offset: Double) throws -> [UInt8] {
            var tree = ResolvedLayer(root, overrides: [pushed.id: [.position: .point(Point2(x: offset, y: 0))]]).laidOut()
            tree.children[1].importedPush = push
            renderer.render(tree)
            let image = try #require(renderer.snapshot(layer: root.id))
            let context = try #require(CGContext(data: nil, width: 80, height: 1, bitsPerComponent: 8, bytesPerRow: 320,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: -30, width: 80, height: 60))
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            return Array(UnsafeBufferPointer(start: bytes, count: 320))
        }
        let arriving = try render(ImportedPush(progress: 0.5, presenting: true), at: 40)
        let leaving = try render(ImportedPush(progress: 0.5, presenting: false), at: 40)
        for row in [arriving, leaving] {
            let blue = row[10 * 4 + 2]
            #expect((230...242).contains(blue))
            #expect(row[29 * 4 + 2] == blue)
            #expect(row[39 * 4] < 12)
            #expect(row[39 * 4 + 2] < blue)
            #expect(row[40 * 4...40 * 4 + 3].allSatisfy { $0 == 255 })
        }
        #expect(leaving[39 * 4 + 2] < arriving[39 * 4 + 2])
        let settled = try render(ImportedPush(progress: 1, presenting: true), at: 0)
        #expect(settled.allSatisfy { $0 == 255 })
        let native = try render(nil, at: 40)
        #expect(native[39 * 4 + 2] == 255)
        #expect(native[39 * 4] == 0)
    }
}
