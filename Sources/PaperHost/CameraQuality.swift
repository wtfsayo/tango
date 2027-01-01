import AVFoundation
import CoreMedia

/// The Quality imported Origami Camera patches ask of the camera, on the one camera a Tango
/// player runs, as `DRCaptureSession` configures a camera for it
/// (Apps/Diamond/Renderer/Renderer/MediaCapture/DRCaptureSession.mm): where several cameras
/// can run at once (always on a Mac, and on iPhones with `AVCaptureMultiCamSession`) Quality
/// picks one of the camera's frame sizes at 30 frames a second (`_configureQuality:`,
/// `formatFromQuality`); elsewhere it picks a session preset (`AVPresetFromCameraQuality`).
/// With no request the camera is configured as Tango's own camera is, with the photo preset.
public nonisolated enum CameraQuality {
    /// What a device format offers, for choosing one by Quality.
    public nonisolated struct Format: Equatable, Sendable {
        public var pixelFormat: FourCharCode
        public var width: Int32
        public var height: Int32
        public var multiCamSupported: Bool

        public init(pixelFormat: FourCharCode, width: Int32, height: Int32, multiCamSupported: Bool = true) {
            self.pixelFormat = pixelFormat
            self.width = width
            self.height = height
            self.multiCamSupported = multiCamSupported
        }
    }

    /// A format's range of frame rates, for choosing its frame duration.
    public nonisolated struct FrameRates: Equatable, Sendable {
        public var minFrameRate: Double
        public var maxFrameRate: Double
        /// The longest frame, which the slowest rate gives.
        public var maxFrameDuration: CMTime

        public init(minFrameRate: Double, maxFrameRate: Double, maxFrameDuration: CMTime) {
            self.minFrameRate = minFrameRate
            self.maxFrameRate = maxFrameRate
            self.maxFrameDuration = maxFrameDuration
        }
    }

    /// `AVPresetFromCameraQuality`: Low, Medium and High, and the photo preset for Full and
    /// any value outside 0–3, which Origami does not check.
    public static func preset(_ quality: Int) -> AVCaptureSession.Preset {
        switch quality {
        case 0: .low
        case 1: .medium
        case 2: .high
        default: .photo
        }
    }

    /// `formatFromQuality`: the formats in the best pixel format the camera has (4:2:0 bi-planar,
    /// else 4:2:2, else BGRA), one per frame size, smallest first, divided into Quality's four
    /// steps with integer division; only multi-camera formats count where `multiCamOnly`. Three
    /// or fewer sizes give the smallest at every Quality. Origami reads past the last size for a
    /// Quality above 3; here it is held to the sizes there are.
    public static func formatIndex(_ formats: [Format], quality: Int, multiCamOnly: Bool) -> Int? {
        func best(_ format: FourCharCode) -> Bool {
            format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        func secondBest(_ format: FourCharCode) -> Bool { format == kCVPixelFormatType_422YpCbCr8 }
        func failSafe(_ format: FourCharCode) -> Bool { format == kCVPixelFormatType_32BGRA }
        let candidates = formats.indices.filter { !multiCamOnly || formats[$0].multiCamSupported }
        var accepts: ((FourCharCode) -> Bool)?
        var secondUsed = false
        for index in candidates {
            let pixels = formats[index].pixelFormat
            if best(pixels) {
                accepts = best
                break
            } else if secondBest(pixels) && !secondUsed {
                accepts = secondBest
                secondUsed = true
            } else if !secondUsed {
                accepts = failSafe
            }
        }
        guard let accepts else { return nil }
        var seen: Set<[Int32]> = []
        var sizes: [Int] = []
        for index in candidates where accepts(formats[index].pixelFormat) {
            if seen.insert([formats[index].width, formats[index].height]).inserted { sizes.append(index) }
        }
        // `compareCMVideoDimensions` orders by width plus height.
        let ordered = sizes.enumerated().sorted {
            let a = formats[$0.element], b = formats[$1.element]
            let left = Int(a.width) + Int(a.height), right = Int(b.width) + Int(b.height)
            return left != right ? left < right : $0.offset < $1.offset
        }.map(\.element)
        guard ordered.count > 1 else { return ordered.first }
        let length = ordered.count - 1
        let step = length / 3
        let (index, overflow) = step.multipliedReportingOverflow(by: quality)
        return ordered[overflow ? (quality < 0 ? 0 : length) : min(max(index, 0), length)]
    }

    /// `closestAvailableFrameRateFromTarget`: the first range that tops out at the target
    /// (within 0.01) gives its longest frame; one that contains the target gives the target's.
    public static func frameDuration(_ ranges: [FrameRates], target: Double = 30) -> CMTime? {
        for range in ranges {
            if target - range.maxFrameRate >= -0.01 { return range.maxFrameDuration }
            if range.minFrameRate <= target, range.maxFrameRate >= target {
                return CMTimeMake(value: 100, timescale: Int32(target * 100))
            }
        }
        return ranges.first?.maxFrameDuration
    }

    /// Whether Quality picks frame sizes here rather than a preset (`supportsMultiCamera`).
    public static var picksFormats: Bool {
        #if os(iOS)
        AVCaptureMultiCamSession.isMultiCamSupported
        #else
        true
        #endif
    }

    /// Configures `device`, the camera `session` runs, for `quality`; nil restores Tango's own
    /// configuration. It blocks, so it runs on the queue that starts and stops `session`.
    public static func apply(_ quality: Int?, to session: AVCaptureSession, device: AVCaptureDevice) {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard let quality else {
            if session.sessionPreset != .photo, session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
            return
        }
        guard picksFormats else {
            let chosen = Self.preset(quality)
            if session.canSetSessionPreset(chosen) { session.sessionPreset = chosen }
            return
        }
        let formats = device.formats
        let described = formats.map { format in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            #if os(iOS)
            let multiCam = format.isMultiCamSupported
            #else
            let multiCam = true
            #endif
            return Format(pixelFormat: CMFormatDescriptionGetMediaSubType(format.formatDescription),
                          width: size.width, height: size.height, multiCamSupported: multiCam)
        }
        #if os(iOS)
        let multiCamOnly = true
        #else
        let multiCamOnly = false
        #endif
        guard let index = formatIndex(described, quality: quality, multiCamOnly: multiCamOnly),
              (try? device.lockForConfiguration()) != nil else { return }
        let format = formats[index]
        device.activeFormat = format
        // Origami holds the camera at 30 frames a second.
        let rates = format.videoSupportedFrameRateRanges.map {
            FrameRates(minFrameRate: $0.minFrameRate, maxFrameRate: $0.maxFrameRate, maxFrameDuration: $0.maxFrameDuration)
        }
        if let duration = frameDuration(rates) { device.activeVideoMaxFrameDuration = duration }
        device.unlockForConfiguration()
    }
}
