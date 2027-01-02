import CoreGraphics
import Foundation
import ImageIO
import QuartzCore
import UniformTypeIdentifiers

/// An animated GIF's frames, each with how long it shows: what an imported Image view plays
/// while its prototype runs (Origami's `-[DRImage unpackAnimatedImagesIfNeeded:]`,
/// `DRImage.mm`). The still picture the view shows otherwise is the file's first frame,
/// decoded as any picture is; these frames only move over it.
package nonisolated final class AnimatedImage {
    /// Every frame ImageIO could decode, in order.
    package let frames: [CGImage]
    /// When each frame stops showing, in seconds from the start of a loop.
    package let endTimes: [Double]
    /// How long one loop lasts: the sum of the frames' delays.
    package let duration: Double
    /// What the decoded frames cost to keep, in bytes.
    package let cost: Int

    /// Used when a GIF frame carries no delay (`kDRImageDefaultGIFFrameDelay`).
    package static let defaultDelay = 0.1
    /// Shorter GIF frame delays are raised to this (`kDRImageMinimumGIFFrameDelay`).
    package static let minimumDelay = 0.016
    /// The most frames one picture plays; a longer file stays still.
    package static let mostFrames = 1024
    /// The most bytes one picture's decoded frames may hold; a larger file stays still
    /// rather than decoding every frame of it at once.
    package static let mostBytes = 64 * 1024 * 1024
    /// The widest or tallest frame played.
    package static let mostSide = 4096

    private init(frames: [CGImage], endTimes: [Double], cost: Int) {
        self.frames = frames
        self.endTimes = endTimes
        duration = endTimes.last ?? 0
        self.cost = cost
    }

    /// A GIF file's bytes as frames, or nil when they are not a GIF of two frames or more
    /// that fits the limits: such a file shows its still picture.
    package static func decode(_ data: Data) -> AnimatedImage? {
        // Only GIF files move (`ImageFormat::GIF`, DRMediaManagerImpl.mm); every other
        // picture is passed over without ImageIO reading it.
        guard data.count > 6, data.starts(with: "GIF8".utf8),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              (CGImageSourceGetType(source) as String?) == UTType.gif.identifier else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 1, count <= mostFrames,
              let first = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (first[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (first[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0, width <= mostSide, height <= mostSide,
              width * height * 4 * count <= mostBytes else { return nil }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        var frames: [CGImage] = []
        var endTimes: [Double] = []
        frames.reserveCapacity(count)
        endTimes.reserveCapacity(count)
        var total = 0.0
        var cost = 0
        for index in 0..<count {
            // A frame ImageIO cannot decode is left out, with its delay.
            guard let frame = CGImageSourceCreateImageAtIndex(source, index, options) else { continue }
            cost += max(frame.bytesPerRow * frame.height, frame.width * frame.height * 4)
            guard cost <= mostBytes else { return nil }
            frames.append(frame)
            total += delay(of: source, at: index)
            endTimes.append(total)
        }
        guard frames.count > 1, total.isFinite, total > 0 else { return nil }
        return AnimatedImage(frames: frames, endTimes: endTimes, cost: cost)
    }

    /// A frame's delay: the unclamped one the file gives, else the clamped one, else 0.1 s;
    /// never under 0.016 s (`DRImageGIFFrameDelay`).
    private static func delay(of source: CGImageSource, at index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let given = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue
            ?? (gif?[kCGImagePropertyGIFDelayTime] as? NSNumber)?.doubleValue
        let delay = given.flatMap { $0.isFinite ? $0 : nil } ?? defaultDelay
        return max(delay, minimumDelay)
    }

    /// The frame showing `phase` seconds into a loop.
    package func frame(at phase: Double) -> Int {
        guard phase.isFinite, phase > 0 else { return 0 }
        var low = 0, high = endTimes.count - 1
        while low < high {
            let middle = (low + high) / 2
            if endTimes[middle] > phase { high = middle } else { low = middle + 1 }
        }
        return low
    }

    /// How far into a loop `elapsed` seconds of playing are.
    package func phase(after elapsed: Double) -> Double {
        guard elapsed.isFinite, elapsed > 0, duration > 0 else { return 0 }
        return elapsed.truncatingRemainder(dividingBy: duration)
    }

    /// The looping, discrete `contents` animation that plays the frames, begun at `beginTime`
    /// in the layer's time. Each frame starts where the one before it ends: a discrete
    /// keyframe animation takes one more key time than values, the last 1.
    package func animation(beginTime: CFTimeInterval) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = frames
        animation.keyTimes = ([0] + endTimes.map { $0 / duration }).map { NSNumber(value: $0) }
        animation.duration = duration
        animation.calculationMode = .discrete
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        animation.repeatCount = .infinity
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        animation.beginTime = beginTime
        return animation
    }
}
