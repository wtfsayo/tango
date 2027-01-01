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
        #expect(renderer.importedPushLayers(for: pushed.id) == nil)
        #expect(native[39 * 4 + 2] == 255)
        #expect(native[39 * 4] == 0)
    }

    @Test func pushReadbackTracksThePaintedInstanceAndSurvivesOnlyWhileActive() throws {
        var page = Layer.newPage(name: "Push")
        var content = Layer(kind: .view, properties: [.absolute: .bool(true)])
        content.origamiTransform = true
        content.screenContent = true
        page.children = [content]
        var root = Layer(kind: .screen, properties: [.size: .size(Size2(width: 81, height: 61))], children: [page])
        let renderer = LayerRenderer()
        let edge = 9.9
        var tree = ResolvedLayer(root, loops: [content.id: [.position: [.point(Point2(x: edge, y: 0))]]],
                                 repeats: [page.id: 2]).laidOut()
        var push = ImportedPush(progress: 0.1, presenting: true)
        push.edge = edge
        tree.children[1].importedPush = push
        renderer.render(tree)

        #expect(renderer.importedPushLayers(for: page.id) == nil)
        let live = try #require(renderer.importedPushLayers(for: page.id, instance: 1))
        let placeholder = try #require(renderer.layer(for: content.id, instance: 1))
        let host = try #require(placeholder.superlayer)
        #expect(live.backdrop.superlayer === host)
        #expect(live.shadow.superlayer === host)
        #expect(live.fill.superlayer === live.shadow)
        #expect(live.gradient.superlayer === live.fill)
        #expect(live.backdrop.name == "Push Background")
        #expect(live.shadow.name == "Push Gradient")
        #expect(live.fill.name == "Gradient Fill")
        for layer in [live.backdrop, live.shadow, live.fill] {
            #expect(layer.anchorPoint == CGPoint(x: 0.5, y: 0.5))
        }
        #expect(live.backdrop.frame == CGRect(x: 0, y: 0, width: 81, height: 61))
        // Subtract the width before rounding, independently of the placeholder's Yoga position.
        #expect(live.shadow.frame == CGRect(x: Double(Float(-0.1)), y: 0, width: 10, height: 61))
        #expect(live.fill.frame == live.shadow.bounds)
        #expect(live.gradient.frame == live.fill.bounds)
        #expect(live.backdropOpacity == 0.1 * 0.19)
        #expect(live.shadowOpacity == 0.81)
        #expect(live.fillOpacity == 1)
        #expect(live.backdrop.opacity == Float(live.backdropOpacity))
        #expect(live.shadow.opacity == Float(live.shadowOpacity))
        #expect(live.fill.opacity == Float(live.fillOpacity))

        tree.children[1].importedPush = ImportedPush(progress: 0.1, presenting: false)
        renderer.render(tree)
        #expect(live.shadowOpacity == 0.19)

        root.children[0].page = false
        renderer.render(ResolvedLayer(root, loops: [:], repeats: [page.id: 2]).laidOut())
        #expect(renderer.layer(for: page.id, instance: 1) != nil)
        #expect(renderer.importedPushLayers(for: page.id, instance: 1) == nil)
        #expect(live.backdrop.superlayer == nil)
        #expect(live.shadow.superlayer == nil)
    }

    @Test func pushShadowRidesTheSlidingContentOfAnImportedScreen() throws {
        var under = Layer.newPage(name: "Under")
        under.set(.fill, .color(ColorValue(red: 0, green: 0, blue: 1)))
        // The screen stays in place; its Sublayer Placeholder slides in it.
        var pushed = Layer.newPage(name: "Push")
        pushed.set(.fill, .color(.clear))
        var content = Layer(name: "Sublayer Placeholder", kind: .view, properties: [
            .absolute: .bool(true), .widthMode: .text("Grow"), .heightMode: .text("Grow"), .fill: .color(.white),
        ])
        content.origamiTransform = true
        content.screenContent = true
        pushed.children = [content]
        let root = Layer(kind: .screen, properties: [.size: .size(Size2(width: 80, height: 60))], children: [under, pushed])
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        var tree = ResolvedLayer(root, overrides: [content.id: [.position: .point(Point2(x: 40, y: 0))]]).laidOut()
        #expect(tree.children[1].frame.minX == 0)
        #expect(tree.children[1].children.first?.frame.minX == 40)
        tree.children[1].importedPush = ImportedPush(progress: 0.5, presenting: true)
        renderer.render(tree)
        let image = try #require(renderer.snapshot(layer: root.id))
        let context = try #require(CGContext(data: nil, width: 80, height: 1, bitsPerComponent: 8, bytesPerRow: 320,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: -30, width: 80, height: 60))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let row = Array(UnsafeBufferPointer(start: bytes, count: 320))
        let blue = row[10 * 4 + 2]
        #expect((230...242).contains(blue))
        #expect(row[29 * 4 + 2] == blue)
        #expect(row[39 * 4] < 12)
        #expect(row[39 * 4 + 2] < blue)
        #expect(row[40 * 4...40 * 4 + 3].allSatisfy { $0 == 255 })

        // Move the page independently of its content. The dimmer starts at the
        // page's edge and fades with the page, not with the moving placeholder.
        tree.children[1].overrides[.position] = .point(Point2(x: 20, y: 0))
        tree.children[1].overrides[.opacity] = .number(0.5)
        renderer.render(tree)
        let shifted = try #require(renderer.snapshot(layer: root.id))
        context.draw(shifted, in: CGRect(x: 0, y: -30, width: 80, height: 60))
        #expect(bytes[10 * 4 + 2] == 255)
        #expect(bytes[30 * 4 + 2] > blue)
        #expect(bytes[30 * 4 + 2] < 255)

        // A transparent settled screen still dims the previous page within its clip.
        tree.children[1].overrides[.opacity] = .number(1)
        tree.children[1].children[0].overrides[.position] = .point(.zero)
        tree.children[1].children[0].overrides[.fill] = .color(.clear)
        tree.children[1].importedPush = ImportedPush(progress: 1, presenting: true)
        renderer.render(tree)
        let settled = try #require(renderer.snapshot(layer: root.id))
        context.draw(settled, in: CGRect(x: 0, y: -30, width: 80, height: 60))
        #expect(bytes[10 * 4 + 2] == 255)
        #expect(bytes[30 * 4 + 2] < blue)
        #expect(bytes[30 * 4 + 2] == bytes[70 * 4 + 2])
    }
}
