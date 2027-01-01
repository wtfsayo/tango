import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import PaperHost

/// How an imported Origami Camera's Quality configures the camera (`DRCaptureSession`).
@Suite struct CameraQualityTests {
    private typealias Format = CameraQuality.Format
    private let yuv = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    private let full = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange

    private func sizes(_ formats: [Format], _ quality: Int, multiCamOnly: Bool = false) -> [Int32]? {
        CameraQuality.formatIndex(formats, quality: quality, multiCamOnly: multiCamOnly).map { [formats[$0].width, formats[$0].height] }
    }

    /// `AVPresetFromCameraQuality`: Full and anything unchecked take the photo preset.
    @Test func presetsFollowQuality() {
        #expect(CameraQuality.preset(0) == .low)
        #expect(CameraQuality.preset(1) == .medium)
        #expect(CameraQuality.preset(2) == .high)
        for quality in [3, 4, -1] { #expect(CameraQuality.preset(quality) == .photo) }
    }

    /// `formatFromQuality`: one format per size in the best pixel format, smallest first,
    /// Quality's four steps taken with integer division.
    @Test func qualityPicksAFrameSizeFromSmallToLarge() {
        let formats = [
            Format(pixelFormat: kCVPixelFormatType_32BGRA, width: 320, height: 240),
            Format(pixelFormat: yuv, width: 1920, height: 1080),
            Format(pixelFormat: full, width: 640, height: 480),
            Format(pixelFormat: yuv, width: 3840, height: 2160),
            Format(pixelFormat: full, width: 1920, height: 1080),
            Format(pixelFormat: yuv, width: 1280, height: 720),
        ]
        #expect(sizes(formats, 0) == [640, 480])
        #expect(sizes(formats, 1) == [1280, 720])
        #expect(sizes(formats, 2) == [1920, 1080])
        #expect(CameraQuality.formatIndex(formats, quality: 2, multiCamOnly: false) == 1)
        #expect(sizes(formats, 3) == [3840, 2160])
        // Origami reads past the sizes there are; Tango holds Quality to them.
        #expect(sizes(formats, 9) == [3840, 2160])
        #expect(sizes(formats, -4) == [640, 480])

        // Three sizes or fewer: the smallest at every Quality.
        let three = Array(formats.prefix(3)) + [Format(pixelFormat: yuv, width: 1280, height: 720)]
        for quality in 0...3 { #expect(sizes(three, quality) == [640, 480]) }

        // Seven sizes: steps of two.
        let seven = (1...7).map { Format(pixelFormat: yuv, width: Int32($0 * 100), height: Int32($0 * 100)) }
        #expect((0...3).map { sizes(seven, $0)?[0] } == [100, 300, 500, 700])
    }

    @Test func thePixelFormatFallsBackAndMultiCameraFormatsCountWhereAsked() {
        let packed = [
            Format(pixelFormat: kCVPixelFormatType_422YpCbCr8, width: 640, height: 480),
            Format(pixelFormat: kCVPixelFormatType_32BGRA, width: 1280, height: 720),
        ]
        #expect(sizes(packed, 3) == [640, 480])
        let bgra = [Format(pixelFormat: kCVPixelFormatType_32BGRA, width: 1280, height: 720)]
        #expect(sizes(bgra, 1) == [1280, 720])
        #expect(CameraQuality.formatIndex([], quality: 1, multiCamOnly: false) == nil)

        let phone = [
            Format(pixelFormat: yuv, width: 4032, height: 3024, multiCamSupported: false),
            Format(pixelFormat: yuv, width: 1920, height: 1080),
        ]
        #expect(sizes(phone, 3, multiCamOnly: true) == [1920, 1080])
        #expect(sizes(phone, 3, multiCamOnly: false) == [1920, 1080])
    }

    /// `closestAvailableFrameRateFromTarget` at Origami's 30 frames a second.
    @Test func theFrameDurationHoldsThirtyFramesASecond() {
        let slow = CMTime(value: 1, timescale: 1)
        #expect(CameraQuality.frameDuration([.init(minFrameRate: 1, maxFrameRate: 30, maxFrameDuration: slow)]) == slow)
        #expect(CameraQuality.frameDuration([.init(minFrameRate: 1, maxFrameRate: 30.005, maxFrameDuration: slow)]) == slow)
        #expect(CameraQuality.frameDuration([.init(minFrameRate: 1, maxFrameRate: 60, maxFrameDuration: slow)])
                == CMTime(value: 100, timescale: 3000))
        let fast = CMTime(value: 1, timescale: 60)
        #expect(CameraQuality.frameDuration([.init(minFrameRate: 60, maxFrameRate: 120, maxFrameDuration: fast)]) == fast)
        #expect(CameraQuality.frameDuration([]) == nil)
    }
}
