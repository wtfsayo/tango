import CoreGraphics
import Foundation
import Metal
import QuartzCore
import Testing
import PaperModel
import PaperEngine
@testable import PaperRender

@MainActor
enum OrigamiTestCompositor {
    /// Composites `layer` with Core Animation's Metal renderer into a BGRA8 sRGB texture,
    /// as the Viewer's window server and Origami's `DRCompositedLayerImage` do.
    static func composite(_ layer: CALayer, width: Int, height: Int) throws -> [UInt8] {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        let clearBuffer = try #require(queue.makeCommandBuffer())
        try #require(clearBuffer.makeRenderCommandEncoder(descriptor: pass)).endEncoding()
        clearBuffer.commit()

        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let renderer = CARenderer(mtlTexture: texture, options: [
            kCARendererColorSpace: colorSpace,
            kCARendererMetalCommandQueue: queue,
        ])
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderer.layer = layer
        renderer.bounds = bounds
        CATransaction.commit()
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(bounds)
        renderer.render()
        renderer.endFrame()
        renderer.layer = nil

        let bytesPerRow = width * 4
        let pixels = try #require(device.makeBuffer(length: bytesPerRow * height, options: .storageModeShared))
        let commandBuffer = try #require(queue.makeCommandBuffer())
        let blit = try #require(commandBuffer.makeBlitCommandEncoder())
        blit.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: width, height: height, depth: 1), to: pixels, destinationOffset: 0,
            destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: bytesPerRow * height
        )
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return Array(UnsafeBufferPointer(start: pixels.contents().assumingMemoryBound(to: UInt8.self), count: bytesPerRow * height))
    }
}

@MainActor
@Suite struct OrigamiShadowCompositingTests {
    @Test func importedHairlineBorderOnSquareClippedCardReachesTheCompositor() throws {
        var card = Layer(kind: .view, properties: [
            .position: .point(.zero), .size: .size(Size2(width: 40, height: 30.5)),
            .fill: .color(.white), .clips: .bool(true),
            .strokeColor: .color(ColorValue(white: 0, alpha: 0.05)), .strokeWidth: .number(0.5),
            .shadowColor: .color(ColorValue(white: 0, alpha: 0.2)), .shadowRadius: .number(2),
            .shadowOffset: .point(.zero),
        ])
        card.origamiTransform = true
        card.smoothCorners = false
        card.origamiBorderPosition = .center
        let root = Layer(kind: .screen, properties: [
            .size: .size(Size2(width: 40, height: 40)), .fill: .color(.white),
        ], children: [card])
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(ResolvedLayer(root))
        renderer.rootLayer.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
        let bytes = try OrigamiTestCompositor.composite(renderer.rootLayer, width: 40, height: 40)
        // BGRA rows, bottom-up. The border covers 1/4 of an edge pixel and 7/16 of a corner.
        func red(_ x: Int, _ y: Int) -> UInt8 { bytes[((39 - y) * 40 + x) * 4 + 2] }
        #expect(red(20, 0) == 252)
        #expect(red(0, 10) == 252)
        #expect(red(39, 10) == 252)
        #expect(red(0, 0) == 249)
        #expect(red(20, 10) == 255)
    }

    @Test func unequalCornersMaskTheFillAndChildrenTogether() throws {
        let child = Layer(kind: .view, properties: [
            .position: .point(Point2(x: 20, y: 20)), .size: .size(Size2(width: 70, height: 70)),
            .fill: .color(ColorValue(white: 1, alpha: 0.245)),
        ])
        var card = Layer(kind: .view, properties: [
            .position: .point(Point2(x: 5.5, y: 5.5)), .size: .size(Size2(width: 110, height: 110)),
            .fill: .color(ColorValue(white: 1, alpha: 127.0 / 255)), .clips: .bool(true),
            .cornerRadius: .number(55), .cornerRadii: .array([55, 55, 55, 20].map(Value.number)),
            .strokeColor: .color(.clear), .strokeWidth: .number(0.5),
        ], children: [child])
        card.origamiTransform = true
        card.smoothCorners = false
        card.origamiBorderPosition = .center
        let root = Layer(kind: .screen, properties: [
            .size: .size(Size2(width: 121, height: 121)),
            .fill: .color(ColorValue(red: 98.0 / 255, green: 212.0 / 255, blue: 144.0 / 255)),
        ], children: [card])
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(ResolvedLayer(root))
        renderer.rootLayer.frame = CGRect(x: 0, y: 0, width: 121, height: 121)
        let bytes = try OrigamiTestCompositor.composite(renderer.rootLayer, width: 121, height: 121)
        // Loop_Rating: a separate path fill darkens the child and overdraws the half-pixel edge.
        let center = (60 * 121 + 60) * 4
        let edge = (60 * 121 + 5) * 4
        #expect(bytes[center + 1] == 239)
        #expect(bytes[edge + 2] == 103)
    }

    @Test func repeatedRoundedShadowsKeepTheirInteriorColorAtAFractionalClip() throws {
        // Only part of the second card is visible. Core Animation can share a shadow
        // raster between the cards, depending on the path's control bounds.
        let cards = [668.0, 344, 20].map { y in
            var card = Layer(kind: .view, properties: [
                .position: .point(.init(x: 20, y: y)), .size: .size(.init(width: 335, height: 300)),
                .fill: .color(ColorValue(white: 1, alpha: 127.0 / 255)), .clips: .bool(true),
                .cornerRadius: .number(20), .strokeWidth: .number(0.5),
                .strokeColor: .color(ColorValue(white: 0, alpha: 0.05)),
                .shadowRadius: .number(1), .shadowOffset: .point(.zero),
                .shadowColor: .color(.black), .shadowOpacity: .number(0.1),
            ])
            card.origamiTransform = true
            card.origamiBorderPosition = .center
            card.smoothCorners = false
            return card
        }
        let scroll = Layer(kind: .view, properties: [
            .position: .point(.init(x: 0, y: -15)), .size: .size(.init(width: 375, height: 968)),
            .fill: .color(.clear), .clips: .bool(true),
        ], children: cards)
        let clip = Layer(kind: .view, properties: [
            .position: .point(.init(x: 0, y: 218.3125)), .size: .size(.init(width: 375, height: 604)),
            .fill: .color(.clear), .clips: .bool(true),
        ], children: [scroll])
        let root = Layer(kind: .screen, properties: [
            .size: .size(.init(width: 375, height: 667)),
            .fill: .color(ColorValue(red: 105.0 / 255, green: 93.0 / 255, blue: 234.0 / 255)),
        ], children: [clip])
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(ResolvedLayer(root))
        renderer.rootLayer.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
        func interior() throws -> ArraySlice<UInt8> {
            let bytes = try OrigamiTestCompositor.composite(renderer.rootLayer, width: 375, height: 667)
            let start = ((666 - 300) * 375 + 60) * 4
            return bytes[start..<(start + 255 * 4)]
        }
        let actual = try interior()
        // A native rounded rectangle casts the same interior shadow. Its stroke
        // contour differs at the corners, so compare only the flat middle.
        for card in cards {
            let caster = try #require(renderer.layer(for: card.id))
            caster.shadowPath = CGPath(roundedRect: caster.bounds, cornerWidth: 20, cornerHeight: 20, transform: nil)
        }
        let expected = try interior()
        #expect(actual == expected)
    }

    @Test func importedHardShadowKeepsColorAlphaSeparateAndStopsClippingWhenEnabled() throws {
        var card = Layer(kind: .view, properties: [
            .clips: .bool(true), .fill: .color(.white), .shadowOffset: .point(.init(x: 4, y: 2)),
            .shadowColor: .color(ColorValue(white: 0, alpha: 0.5)), .shadowOpacity: .number(0.75),
        ])
        card.origamiTransform = true
        var root = Layer(kind: .screen, children: [card])
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(root))
        let caster = try #require(renderer.layer(for: card.id))
        #expect(caster.shadowRadius == 0)
        #expect(caster.shadowOpacity == 0.75)
        #expect(caster.shadowColor?.alpha == 0.5)
        #expect(!caster.masksToBounds)
        root.children[0].set(.shadowOpacity, .number(0))
        renderer.render(ResolvedLayer(root))
        #expect(caster.shadowOpacity == 0)
        #expect(caster.masksToBounds)
        root.children[0].origamiTransform = nil
        root.children[0].set(.shadowOpacity, .number(1))
        renderer.render(ResolvedLayer(root))
        #expect(caster.shadowOpacity == 0)
    }

    @Test func importedGroupSwitchesBetweenCompositeAndBorderShadowsAsTrimChanges() throws {
        let child = Layer(kind: .view, properties: [
            .size: .size(Size2(width: 12, height: 12)), .fill: .color(.white),
        ])
        var group = Layer(kind: .view, properties: [
            .size: .size(Size2(width: 60, height: 48)), .clips: .bool(true),
            .fill: .color(.clear), .cornerRadius: .number(10),
            .strokeColor: .color(.white), .strokeWidth: .number(8),
            .strokeStart: .number(0.25), .strokeEnd: .number(0.25),
            .shadowColor: .color(.black), .shadowRadius: .number(3),
        ], children: [child])
        group.origamiTransform = true
        group.smoothCorners = false
        group.origamiBorderPosition = .inside
        var root = Layer(kind: .screen, properties: [
            .size: .size(Size2(width: 80, height: 80)),
        ], children: [group])
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(root))
        let caster = try #require(renderer.layer(for: group.id))
        #expect(caster.shadowOpacity > 0)
        #expect(caster.shadowPath == nil)

        root.children[0].set(.strokeEnd, .number(1))
        renderer.render(ResolvedLayer(root))
        let path = try #require(caster.shadowPath)
        #expect(path.boundingBoxOfPath == CGRect(x: 4, y: 4, width: 52, height: 40))

        root.children[0].origamiBorderPosition = .outside
        renderer.render(ResolvedLayer(root))
        #expect(caster.shadowPath?.boundingBoxOfPath == CGRect(x: -4, y: -4, width: 68, height: 56))

        root.children[0].set(.strokeEnd, .number(0.25))
        renderer.render(ResolvedLayer(root))
        #expect(caster.shadowPath == nil)
    }

    /// Origami gives a layer that clips and casts a shadow a wrapper that casts it and a
    /// content layer that clips and holds the fill and children. Between pixels, as in a
    /// scroll view that has come to rest at a fractional offset, Core Animation composites
    /// that content differently from a fill drawn on the caster itself.
    @Test func importedClippingShadowCardCompositesLikeOrigamisWrapperBetweenPixels() throws {
        let fill = ColorValue(white: 1, alpha: 0.4980392156862745)
        var label = Layer(name: "Label", kind: .view, properties: [
            .position: .point(Point2(x: 10, y: 40)),
            .size: .size(Size2(width: 20, height: 8)),
            .fill: .color(ColorValue(white: 1, alpha: 0.8)),
        ])
        label.origamiTransform = true
        var card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Point2(x: 10, y: 0)),
            .size: .size(Size2(width: 60, height: 60)),
            .fill: .color(fill), .cornerRadius: .number(12), .clips: .bool(true),
            .shadowColor: .color(ColorValue(white: 0, alpha: 0.1)), .shadowRadius: .number(1),
            .shadowOffset: .point(.zero),
        ], children: [label])
        card.origamiTransform = true
        card.smoothCorners = false
        var scroll = Layer(name: "Scroll View", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 10.5)),
            .size: .size(Size2(width: 80, height: 200)),
            .fill: .color(.clear), .clips: .bool(true),
        ], children: [card])
        scroll.origamiTransform = true
        let root = Layer(kind: .screen, properties: [
            .size: .size(Size2(width: 80, height: 80)),
            .fill: .color(ColorValue(red: 0.411765, green: 0.364706, blue: 0.917647)),
        ], children: [scroll])

        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.render(ResolvedLayer(root))
        let screenLayer = try #require(renderer.layer(for: root.id))
        let scrollLayer = try #require(renderer.layer(for: scroll.id))
        let cardLayer = try #require(renderer.layer(for: card.id))
        let labelLayer = try #require(renderer.layer(for: label.id))
        #expect(scrollLayer.frame.minY.rounded() != scrollLayer.frame.minY)
        renderer.rootLayer.frame = CGRect(x: 0, y: 0, width: 80, height: 80)
        let tango = try OrigamiTestCompositor.composite(renderer.rootLayer, width: 80, height: 80)

        // Origami's tree for the same layers (DRViewRenderer with a DRCARenderLayerHostPlan
        // that needs a wrapper layer).
        let origami = CALayer()
        origami.frame = renderer.rootLayer.frame
        origami.isGeometryFlipped = renderer.rootLayer.isGeometryFlipped
        let artboard = CALayer()
        artboard.frame = try #require(screenLayer.superlayer).convert(screenLayer.frame, to: renderer.rootLayer)
        artboard.backgroundColor = screenLayer.backgroundColor
        artboard.masksToBounds = true
        let clip = CALayer()
        clip.frame = try #require(scrollLayer.superlayer).convert(scrollLayer.frame, to: screenLayer)
        clip.masksToBounds = true
        let wrapper = CALayer()
        wrapper.frame = try #require(cardLayer.superlayer).convert(cardLayer.frame, to: scrollLayer)
        wrapper.shadowColor = cardLayer.shadowColor
        wrapper.shadowOpacity = cardLayer.shadowOpacity
        wrapper.shadowRadius = cardLayer.shadowRadius
        wrapper.shadowOffset = cardLayer.shadowOffset
        wrapper.shadowPath = cardLayer.shadowPath
        let content = CALayer()
        content.frame = wrapper.bounds
        content.backgroundColor = fill.cgColor
        content.cornerRadius = 12
        content.cornerCurve = .circular
        content.masksToBounds = true
        let inner = CALayer()
        inner.frame = try #require(labelLayer.superlayer).convert(labelLayer.frame, to: cardLayer)
        inner.backgroundColor = labelLayer.backgroundColor
        content.addSublayer(inner)
        wrapper.addSublayer(content)
        clip.addSublayer(wrapper)
        artboard.addSublayer(clip)
        origami.addSublayer(artboard)
        let reference = try OrigamiTestCompositor.composite(origami, width: 80, height: 80)

        let differing = stride(from: 0, to: reference.count, by: 4).filter {
            reference[$0] != tango[$0] || reference[$0 + 1] != tango[$0 + 1] || reference[$0 + 2] != tango[$0 + 2]
        }
        #expect(differing.isEmpty, "\(differing.count) pixels differ from Origami's wrapper and content layers")
    }
}
