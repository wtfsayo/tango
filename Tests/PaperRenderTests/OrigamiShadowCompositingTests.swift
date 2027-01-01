import CoreGraphics
import Foundation
import Metal
import QuartzCore
import Testing
import PaperModel
import PaperEngine
@testable import PaperRender

@MainActor
@Suite struct OrigamiShadowCompositingTests {
    /// Composites `layer` with Core Animation's Metal renderer into a BGRA8 sRGB texture,
    /// as the Viewer's window server and Origami's `DRCompositedLayerImage` do.
    private func composite(_ layer: CALayer, width: Int, height: Int) throws -> [UInt8] {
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
        let tango = try composite(renderer.rootLayer, width: 80, height: 80)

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
        let reference = try composite(origami, width: 80, height: 80)

        let differing = stride(from: 0, to: reference.count, by: 4).filter {
            reference[$0] != tango[$0] || reference[$0 + 1] != tango[$0 + 1] || reference[$0 + 2] != tango[$0 + 2]
        }
        #expect(differing.isEmpty, "\(differing.count) pixels differ from Origami's wrapper and content layers")
    }
}
