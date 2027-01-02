import Accelerate
import AVFAudio
import PaperEngine
import Synchronization

/// The metering of one Sound Player's output, measured from the buffers a tap on its engine's
/// main mixer hands over, as DRAudioPlayer.mm installs one (bus 0, 8192 frames) while the
/// player plays and an Audio Metering patch asks for it.
///
/// The spectrum is Origami's `DEFFTAnalyzer::performFFTOnBuffer` step for step
/// (Apps/Diamond/Utils/Utils/DEFFTAnalyzer.mm, copyright Meta Platforms, Inc. and affiliates,
/// Apache License 2.0, see LICENSE-Origami): a normalized Hann window over the first channel,
/// a radix-2 real FFT of 2^round(log2 N) points over buffers sized for 16384 frames, scaled
/// by 40/N, the Nyquist term zeroed, squared magnitudes plus 1.5849e-13, in power dB.
///
/// The levels are not Origami's: it reads the mixer unit's post-fader meters
/// (`kMultiChannelMixerParam_PostPeakHoldLevel` and `_PostAveragePower`), which AVAudioEngine
/// does not expose as public API. Here Peak is the largest magnitude of the buffer's samples
/// and Average its RMS over every channel, both in dB with a floor of −120, so silence reads
/// as quiet rather than as no number (which Audio Metering would turn into 0 dB). They come
/// with each analysed buffer rather than every render cycle, and none before the first.
///
/// `analyze` runs on the tap's thread, never the audio render thread; its working buffers
/// are allocated once, and the reading it publishes is swapped under a lock it only tries,
/// so the tap never waits for the main actor.
nonisolated final class SoundMeter: @unchecked Sendable {
    /// `MAX_BUFFER_SIZE`: longer buffers are not analysed.
    static let maximumFrames = 16_384
    /// The tap's buffer size in DRAudioPlayer.mm.
    static let tapFrames: AVAudioFrameCount = 8192
    /// `kAdjust0DB`, which makes the quietest bin −128 dB.
    static let adjust0dB: Float = 1.5849e-13
    static let levelFloor: Float = -120

    private let setup: FFTSetup
    private let samples: UnsafeMutablePointer<Float>
    private let window: UnsafeMutablePointer<Float>
    private let transfer: UnsafeMutablePointer<Float>
    private let working: UnsafeMutablePointer<Float>
    private let real: UnsafeMutablePointer<Float>
    private let imaginary: UnsafeMutablePointer<Float>
    /// `_N`, `_N2` and `_log2n` of the last buffer.
    private var frames = 0
    private var half = 0
    private var log2n: vDSP_Length = 0
    private let latest = Mutex<AudioMeteringInfo?>(nil)

    init?() {
        let log2n = vDSP_Length(log2(Double(Self.maximumFrames)).rounded())
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        self.setup = setup
        func buffer(_ count: Int) -> UnsafeMutablePointer<Float> {
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: count)
            pointer.initialize(repeating: 0, count: count)
            return pointer
        }
        samples = buffer(Self.maximumFrames)
        window = buffer(Self.maximumFrames)
        transfer = buffer(Self.maximumFrames)
        working = buffer(Self.maximumFrames)
        real = buffer(Self.maximumFrames / 2)
        imaginary = buffer(Self.maximumFrames / 2)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        for pointer in [samples, window, transfer, working, real, imaginary] { pointer.deallocate() }
    }

    /// The last analysed buffer's reading; nil before the first.
    var reading: AudioMeteringInfo? { latest.withLock { $0 } }

    /// One tapped buffer. Only 32-bit float samples are read, as DEFFTAnalyzer reads a
    /// Sound Player's (the mixer's output is always float); anything else is skipped.
    func analyze(_ buffer: AVReadOnlyAudioPCMBuffer) {
        let count = buffer.frameLength, stride = buffer.stride
        analyze(frames: count, channels: Int(buffer.format.channelCount)) { channel, destination in
            switch buffer.channelData(channel) {
            case let .float(data):
                for index in 0..<count { destination[index] = data[index * stride] }
                return true
            default:
                return false
            }
        }
    }

    /// Analyses `channels` channels of `count` frames; `fill` writes one channel's samples
    /// and returns false when it cannot. Nothing is published for a buffer that is empty,
    /// too long or unreadable.
    func analyze(frames count: Int, channels: Int, fill: (_ channel: Int, _ destination: UnsafeMutablePointer<Float>) -> Bool) {
        guard count >= 2, count <= Self.maximumFrames, channels > 0 else { return }
        var peak: Float = 0
        var squares: Float = 0
        var spectrum: [Float] = []
        for channel in 0..<channels {
            guard fill(channel, samples) else { return }
            var channelPeak: Float = 0, channelSquares: Float = 0
            vDSP_maxmgv(samples, 1, &channelPeak, vDSP_Length(count))
            vDSP_svesq(samples, 1, &channelSquares, vDSP_Length(count))
            peak = max(peak, channelPeak)
            squares += channelSquares
            // DEFFTAnalyzer reads channel 0 only.
            if channel == 0 { spectrum = transform(count) }
        }
        let info = AudioMeteringInfo(
            peakPowerLevel: Self.decibels(power: peak * peak),
            averagePowerLevel: Self.decibels(power: squares / Float(count * channels)),
            fft: spectrum
        )
        // A reader holding the lock only copies; this buffer's reading is dropped, not waited for.
        _ = latest.withLockIfAvailable { $0 = info }
    }

    /// Power in dB, held to the floor; a power that is not a positive number is the floor.
    static func decibels(power: Float) -> Float {
        guard power > 0, power.isFinite else { return levelFloor }
        return max(levelFloor, 10 * log10(power))
    }

    /// `performFFTOnBuffer` over `samples`, which hold channel 0.
    private func transform(_ count: Int) -> [Float] {
        if count != frames {
            frames = count
            half = count / 2
            log2n = vDSP_Length(log2(Double(count)).rounded())
        }
        let length = vDSP_Length(count), halfLength = vDSP_Length(half)
        // `_cleanBuffers`: without it, NaNs creep in.
        for pointer in [window, transfer, working] { pointer.update(repeating: 0, count: Self.maximumFrames) }
        real.update(repeating: 0, count: Self.maximumFrames / 2)
        imaginary.update(repeating: 0, count: Self.maximumFrames / 2)

        vDSP_hann_window(window, length, Int32(vDSP_HANN_NORM))
        vDSP_vmul(samples, 1, window, 1, transfer, 1, length)
        var split = DSPSplitComplex(realp: real, imagp: imaginary)
        transfer.withMemoryRebound(to: DSPComplex.self, capacity: Self.maximumFrames / 2) {
            vDSP_ctoz($0, 2, &split, 1, halfLength)
        }
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
        // 40 rather than 1 or 10, which Origami found too low for prototypes.
        var scale = Float(40.0 / Double(count))
        vDSP_vsmul(real, 1, &scale, real, 1, halfLength)
        vDSP_vsmul(imaginary, 1, &scale, imaginary, 1, halfLength)
        imaginary[0] = 0
        vDSP_zvmags(&split, 1, working, 1, halfLength)
        var adjust = Self.adjust0dB
        vDSP_vsadd(working, 1, &adjust, working, 1, halfLength)
        var one: Float = 1
        vDSP_vdbcon(working, 1, &one, working, 1, halfLength, 0)
        return Array(UnsafeBufferPointer(start: working, count: half))
    }
}
