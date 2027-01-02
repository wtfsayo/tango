import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import PaperHost

@MainActor @Suite struct CameraClipWriterTests {
    private func frame(width: Int = 160, height: Int = 96, blueTop: Bool = false) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: blueTop ? 0 : 1, green: 0, blue: blueTop ? 1 : 0, alpha: 1)
        context.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        return try #require(context.makeImage())
    }

    private func pixel(_ image: CGImage, x: Int, fromTop y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: -x, y: y + 1 - image.height, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (bytes[0], bytes[1], bytes[2])
    }

    private func finish(_ writer: CameraClipWriter) async -> URL? {
        await withCheckedContinuation { continuation in
            writer.finish { continuation.resume(returning: $0) }
        }
    }

    private nonisolated func decode(_ asset: AVURLAsset, tick: Int64) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: CMTime(value: tick, timescale: 600)).image
    }

    @Test func silentMoviePreservesTimeOrientationAndChangingAspectRatio() async throws {
        let writer = CameraClipWriter()
        let landscape = try frame()
        let portrait = try frame(width: 96, height: 160, blueTop: true)
        writer.append(landscape, at: 500)
        for stale in [499, 500, 500.0001] { writer.append(portrait, at: stale) }
        writer.append(portrait, at: 500.5)
        writer.append(landscape, at: 500.25)
        writer.append(portrait, at: 501)
        let result = await finish(writer)
        let url = try #require(result)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(url.pathExtension == "mov")
        let asset = AVURLAsset(url: url)
        let playable = try await asset.load(.isPlayable)
        let duration = try await asset.load(.duration).seconds
        let audio = try await asset.loadTracks(withMediaType: .audio)
        #expect(playable)
        #expect(audio.isEmpty)
        #expect(duration > 1 && duration < 1.1)
        let first = try await decode(asset, tick: 0)
        #expect(first.width == 160 && first.height == 96)
        let top = try pixel(first, x: 80, fromTop: 16)
        let bottom = try pixel(first, x: 80, fromTop: 80)
        #expect(top.r > 180 && top.b < 70 && top.g < 70)
        #expect(bottom.g > 180 && bottom.r < 70 && bottom.b < 70)
        let changed = try await decode(asset, tick: 300)
        let center = try pixel(changed, x: 80, fromTop: 16)
        let margin = try pixel(changed, x: 16, fromTop: 16)
        #expect(center.b > 180 && center.r < 70 && center.g < 70)
        #expect(margin.r < 40 && margin.g < 40 && margin.b < 40)
    }

    @Test func singleFrameSurvivesWriterAndTransfersOwnershipOnce() async throws {
        var writer: CameraClipWriter? = CameraClipWriter()
        writer?.append(try frame(), at: 0)
        let result = await finish(try #require(writer))
        let url = try #require(result)
        defer { try? FileManager.default.removeItem(at: url) }
        writer?.append(try frame(blueTop: true), at: 1)
        let second = await finish(try #require(writer))
        #expect(second == nil)
        writer?.cancel()
        writer = nil
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        #expect(duration > 0 && duration < 0.1)
        let image = try await decode(asset, tick: 0)
        let top = try pixel(image, x: 80, fromTop: 16)
        #expect(top.r > 180 && top.b < 70)
    }

    @Test func capsDimensionsAndTimeline() async throws {
        let writer = CameraClipWriter()
        let picture = try frame(width: 160, height: 1600)
        writer.append(picture, at: 0)
        writer.append(picture, at: 29.99)
        writer.append(picture, at: 30)
        writer.append(picture, at: .greatestFiniteMagnitude)
        let result = await finish(writer)
        let url = try #require(result)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        #expect(duration >= 29.99 && duration <= 30)
        let image = try await decode(asset, tick: 0)
        #expect(image.width == 128 && image.height == 1280)
    }

    @Test func emptyOrInvalidInputLeavesNoFile() async throws {
        let writer = CameraClipWriter()
        let picture = try frame()
        for time in [Double.nan, .infinity, -.infinity, -1] { writer.append(picture, at: time) }
        let result = await finish(writer)
        #expect(result == nil)
        #expect(!FileManager.default.fileExists(atPath: writer.url.path))
    }

    @Test(arguments: [false, true]) func cancellationWinsBeforeDelivery(duringFinish: Bool) async throws {
        let writer = CameraClipWriter()
        let picture = try frame()
        writer.append(picture, at: 0)
        if !duringFinish { writer.cancel() }
        let result: URL? = await withCheckedContinuation { continuation in
            writer.finish { continuation.resume(returning: $0) }
            if duringFinish { writer.cancel() }
            writer.append(picture, at: 1)
        }
        #expect(result == nil)
        #expect(!FileManager.default.fileExists(atPath: writer.url.path))
    }
}
