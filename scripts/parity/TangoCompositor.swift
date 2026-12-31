import CoreGraphics
import Foundation
import Metal
import PaperHost
import QuartzCore

/// Composites Tango's live layer tree with Metal-backed Core Animation rendering.
/// Adapted from Origami's `DRCompositedLayerImage`, copyright Meta Platforms, Inc. and
/// affiliates and licensed under the Apache License 2.0 (see LICENSE-Origami).
/// Source: Apps/Diamond/Renderer/Renderer/CoreAnimation/DRCompositedLayerImage.mm in
/// https://github.com/facebookincubator/origami-oss.
@MainActor
final class TangoCompositor {
    private let device: MTLDevice
    private let queue: MTLCommandQueue

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
    }

    /// Draws `host.layer` as it stands at one pixel per point into a BGRA8 sRGB image.
    /// `host.renderCurrent` must already have drawn the frame; `host.renderer.rootLayer`
    /// is already geometry-flipped, so nothing here flips the layer tree.
    func picture(host: PrototypeHost, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let pixelBounds = CGRect(x: 0, y: 0, width: width, height: height)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let clearBuffer = queue.makeCommandBuffer(),
              let clear = clearBuffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        clear.endEncoding()
        clearBuffer.commit()

        let renderer = CARenderer(mtlTexture: texture, options: [
            kCARendererColorSpace: colorSpace,
            kCARendererMetalCommandQueue: queue,
        ])
        let frame = host.layer.frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.layer.frame = pixelBounds
        renderer.layer = host.layer
        renderer.bounds = pixelBounds
        CATransaction.commit()
        CATransaction.flush()

        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(pixelBounds)
        renderer.render()
        renderer.endFrame()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderer.layer = nil
        host.layer.frame = frame
        CATransaction.commit()

        let bytesPerRow = width * 4
        guard let pixels = device.makeBuffer(length: bytesPerRow * height, options: .storageModeShared),
              let commandBuffer = queue.makeCommandBuffer(),
              let blit = commandBuffer.makeBlitCommandEncoder() else { return nil }
        blit.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: width, height: height, depth: 1),
            to: pixels, destinationOffset: 0,
            destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: bytesPerRow * height
        )
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed, commandBuffer.error == nil else { return nil }
        let rawSource = pixels.contents()

        // Core Animation renders bottom-up; images go top-down.
        var data = Data(count: bytesPerRow * height)
        let copied = data.withUnsafeMutableBytes { destination -> Bool in
            guard let bytes = destination.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            let source = rawSource.assumingMemoryBound(to: UInt8.self)
            for row in 0..<height {
                _ = memcpy(bytes + row * bytesPerRow, source + (height - 1 - row) * bytesPerRow, bytesPerRow)
            }
            return true
        }
        guard copied, let provider = CGDataProvider(data: data as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
            .union(.byteOrder32Little)
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: bitmapInfo,
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }
}
