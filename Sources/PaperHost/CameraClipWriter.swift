import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

/// One granted capture (spec 7.7). Only the host supplies frames; this never opens a device.
@MainActor final class CameraClipWriter {
    private typealias Frame = (image: CGImage, tick: Int64)
    private let frames: AsyncStream<Frame>.Continuation
    private let encoding: Task<Bool, Never>
    let url: URL
    private var origin: Double?
    private var lastTick: Int64 = -1
    private var finishing = false
    private var cancelled = false

    init() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        self.url = url
        // Preserve the first picture (and thus the time origin and dimensions) under load.
        let (stream, continuation) = AsyncStream<Frame>.makeStream(bufferingPolicy: .bufferingOldest(3))
        frames = continuation
        encoding = Task.detached(priority: .userInitiated) {
            do {
                try await Self.encode(stream, to: url)
                return true
            } catch {
                try? FileManager.default.removeItem(at: url)
                return false
            }
        }
    }

    func append(_ image: CGImage, at seconds: Double) {
        guard !finishing, !cancelled, seconds.isFinite, seconds >= 0,
              image.width > 0, image.height > 0, !image.isMask else { return }
        let start = origin ?? seconds
        origin = start
        let elapsed = seconds - start
        guard elapsed >= 0, elapsed < 30 else { return }
        let tick = Int64((elapsed * 600).rounded())
        guard tick > lastTick, tick < 18_000 else { return }
        lastTick = tick
        frames.yield((image, tick))
    }

    /// The first finish drains accepted frames and transfers the file to the recipient.
    /// Cancellation wins until delivery, even if AVFoundation has already closed the file.
    func finish(_ done: @escaping @MainActor (URL?) -> Void) {
        guard !finishing else { done(nil); return }
        finishing = true
        frames.finish()
        Task {
            guard await encoding.value else { done(nil); return }
            if cancelled {
                try? FileManager.default.removeItem(at: url)
                done(nil)
            } else {
                done(url)
            }
        }
    }

    func cancel() {
        cancelled = true
        encoding.cancel()
        frames.finish()
    }

    deinit {
        encoding.cancel()
        frames.finish()
    }

    private nonisolated static func encode(_ frames: AsyncStream<Frame>, to url: URL) async throws {
        var iterator = frames.makeAsyncIterator()
        guard let first = await iterator.next() else { throw CocoaError(.fileWriteUnknown) }
        try Task.checkCancellation()
        let scale = min(1, 1280 / Double(max(first.image.width, first.image.height)))
        // H.264 needs even dimensions. Keep the first frame's canvas if the camera rotates.
        let width = max(2, Int(Double(first.image.width) * scale / 2) * 2)
        let height = max(2, Int(Double(first.image.height) * scale / 2) * 2)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false],
        ])
        guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: .init(
            pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA), size: .init(width: width, height: height)
        ))
        try writer.start()
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        guard let pool = receiver.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        var next: Frame? = first
        var lastTick: Int64 = 0
        while let frame = next {
            try Task.checkCancellation()
            var buffer = try pool.makeMutablePixelBuffer()
            try buffer.accessUnsafeMutableRawPlaneBytes { planes in
                let plane = planes[0]
                guard let context = CGContext(
                    data: plane.bytes.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: plane.properties.bytesPerRow, space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                ) else { throw CocoaError(.fileWriteUnknown) }
                let bounds = CGRect(x: 0, y: 0, width: width, height: height)
                context.setFillColor(gray: 0, alpha: 1)
                context.fill(bounds)
                let size = CGSize(width: frame.image.width, height: frame.image.height)
                context.draw(frame.image, in: AVMakeRect(aspectRatio: size, insideRect: bounds))
            }
            let picture = CVReadOnlyPixelBuffer(buffer)
            try await receiver.append(picture, with: CMTime(value: frame.tick, timescale: 600))
            lastTick = frame.tick
            next = await iterator.next()
            // Give even a single picture a measurable sample interval without drawing it twice.
            if next == nil, lastTick == 0, !Task.isCancelled {
                try await receiver.append(picture, with: CMTime(value: 10, timescale: 600))
            }
        }
        try Task.checkCancellation()
        writer.endSession(atSourceTime: CMTime(value: min(lastTick + 20, 18_000), timescale: 600))
        receiver.finish()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}
