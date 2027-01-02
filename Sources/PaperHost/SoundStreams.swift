@preconcurrency import AVFAudio
import Foundation
import PaperEngine

/// What one Raw Data Sound Player row plays through: an `AudioEngineVoice` made for its
/// stream's format in a running prototype, a stand-in in tests.
protocol StreamVoice: AnyObject {
    var isPlaying: Bool { get }
    /// Told when the audio hardware changed and the graph must be configured again.
    var onConfigurationChange: (() -> Void)? { get set }
    /// Configures the graph afresh: a new, paused player with nothing queued.
    func configure()
    /// Queues a buffer after those already queued; false when it could not. The completion
    /// comes on the main actor once the buffer was played, or the player let go of it.
    func enqueue(_ chunk: AVAudioPCMBuffer, completion: @escaping @MainActor @Sendable () -> Void) -> Bool
    func play()
    func pause()
    func apply(volume: Double, pan: Double, pitch: Double, rate: Double)
    func startMetering()
    func stopMetering()
    var metering: AudioMeteringInfo? { get }
    /// Lets go of the graph for good.
    func stop()
}

/// One Raw Data Sound Player row's player: DRStreamAudioPlayer.mm's `updateSoundSettings`
/// step for step over a `StreamVoice`. While Play is on, the bytes a frame hands it are one
/// buffer in the stream's format, played after those before it; a buffer in another format
/// empties the queue and makes the graph again (`_setupAudioBufferWithFormat`). Play on plays
/// and off pauses, keeping what is queued; there is no Reset or Loop, no time and no end.
/// Volume is never read: Origami's stream player holds its mixer at 1. Pan, Pitch and Rate
/// apply as for a sound. It is measured as a sound player is.
///
/// Where Tango differs, it is bounded or safer: what waits to play is held to
/// `maximumQueued` buffers and `maximumQueuedBytes` decoded, and a buffer past either is
/// dropped (Origami's queue grows without end); every buffer is queued on the player as it
/// comes rather than one at a time from the last one's completion, so the stream has no gap
/// between buffers; a frame is one sample of every channel, interleaved, and a partial frame
/// at the end is dropped (Origami counts samples as frames, so stereo plays its samples and
/// then as long again of buffer it never wrote); and a sample that is not finite plays as 0.
final class StreamChannel {
    private let makeVoice: (AVAudioFormat) -> StreamVoice
    private var voice: StreamVoice?
    /// `_bufferFormat`: the format of what is queued.
    private var format: AVAudioFormat?
    private var lastPlay = false
    /// Counts each queue: a completion from an emptied one changes nothing.
    private var generation = 0
    private(set) var queued = 0
    private(set) var queuedBytes = 0
    /// `_audioMeteringInfo`: this frame's reading, nil when the row is not measured.
    private(set) var metering: AudioMeteringInfo?

    /// At most this many buffers wait to play, as many as a WebSocket keeps between frames.
    static let maximumQueued = 256
    /// At most this many decoded bytes wait to play, as much as one decoded sound may take.
    static let maximumQueuedBytes = Int(AudioEngineVoice.maximumBytes)
    /// The sample rates a stream may have. Origami hands any rate on to the audio engine;
    /// Tango plays only those hardware and files use.
    static let sampleRates: ClosedRange<Double> = 1_000...384_000

    init(makeVoice: @escaping (AVAudioFormat) -> StreamVoice) {
        self.makeVoice = makeVoice
    }

    var hasVoice: Bool { voice != nil }

    var status: SoundStatus {
        SoundStatus(currentTime: 0, duration: 0, playing: voice?.isPlaying ?? false, metering: metering)
    }

    /// `updateSoundSettings` for an enabled renderer: a host that may not play sound has no
    /// players at all. `metered` is `needsAudioMetering`.
    func update(_ settings: SoundPlayback, metered: Bool) {
        if settings.play, let stream = settings.stream, let buffer = Self.buffer(stream) {
            add(buffer)
        }
        // No graph yet (`_player` is nil): nothing to play, pause or measure.
        guard let voice else {
            lastPlay = settings.play
            metering = nil
            return
        }
        // Origami's stream player never sets `_hasFinishedPlaying`, so Play on always plays.
        if !voice.isPlaying, settings.play { voice.play() }
        if !(metered && settings.play) { voice.stopMetering() }
        voice.apply(volume: 1, pan: settings.pan, pitch: settings.pitch, rate: settings.rate)
        let playRising = !lastPlay && settings.play
        let playFalling = lastPlay && !settings.play
        if playRising {
            voice.play()
        } else if playFalling {
            voice.pause()
            voice.stopMetering()
        }
        if voice.isPlaying, metered {
            voice.startMetering()
            metering = voice.metering
        } else {
            metering = nil
        }
        lastPlay = settings.play
    }

    func stop() {
        voice?.stop()
        voice = nil
        format = nil
        forgetQueue()
        metering = nil
    }

    private func forgetQueue() {
        generation += 1
        queued = 0
        queuedBytes = 0
    }

    /// Queues a buffer after those waiting, as `_setupAudioBufferWithFormat` does once the
    /// bytes are a buffer.
    func add(_ buffer: AVAudioPCMBuffer) {
        if voice == nil || format?.isEqual(buffer.format) != true {
            voice?.stop()
            let made = makeVoice(buffer.format)
            made.onConfigurationChange = { [weak self] in self?.configurationChanged() }
            made.configure()
            voice = made
            format = buffer.format
            forgetQueue()
        }
        let size = Int(buffer.frameLength) * Int(buffer.format.channelCount) * MemoryLayout<Float>.size
        guard let voice, queued < Self.maximumQueued, queuedBytes + size <= Self.maximumQueuedBytes else { return }
        let generation = self.generation
        let added = voice.enqueue(buffer) { [weak self] in
            guard let self, self.generation == generation else { return }
            self.queued -= 1
            self.queuedBytes -= size
        }
        guard added else { return }
        queued += 1
        queuedBytes += size
    }

    /// The audio hardware changed: the graph is made again, with what was queued on the old
    /// player gone, and plays on if Play holds.
    private func configurationChanged() {
        forgetQueue()
        voice?.configure()
        if lastPlay { voice?.play() }
    }

    /// A stream's bytes as one buffer of 32-bit float samples, one channel after the other
    /// (`_audioStreamingFormatToAVAudioFormat` and the conversions after it): interleaved
    /// little-endian samples of `sampleType`, integers scaled to ±1 as AVAudioConverter does.
    /// nil for no whole frame, an unknown sample type, or a channel count or rate the audio
    /// engine cannot take (AVAudioFormat makes no format for more than two channels).
    static func buffer(_ stream: SoundStream) -> AVAudioPCMBuffer? {
        let format = stream.format
        let type: SampleType
        switch format.sampleType {
        case "Float32": type = .float32
        case "Float64": type = .float64
        case "Int16": type = .int16
        case "Int32": type = .int32
        default: return nil
        }
        guard (1...2).contains(format.channels), sampleRates.contains(format.sampleRate) else { return nil }
        let channels = format.channels
        let width = type.width
        let frames = stream.data.count / (width * channels)
        guard frames > 0,
              let audio = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: AVAudioChannelCount(channels)),
              let buffer = AVAudioPCMBuffer(pcmFormat: audio, frameCapacity: AVAudioFrameCount(frames)),
              let output = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        stream.data.withUnsafeBytes { bytes in
            for frame in 0..<frames {
                for channel in 0..<channels {
                    let offset = (frame * channels + channel) * width
                    let sample: Float
                    switch type {
                    case .int16:
                        sample = Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self))) / 32_768
                    case .int32:
                        sample = Float(Double(Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int32.self))) / 2_147_483_648)
                    case .float32:
                        sample = Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
                    case .float64:
                        sample = Float(Double(bitPattern: UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))))
                    }
                    output[channel][frame] = sample.isFinite ? sample : 0
                }
            }
        }
        return buffer
    }

    /// The sample types AVAudioPCMBuffer+Convert.mm names (`stringToAVAudioCommonFormat`).
    private enum SampleType {
        case float32, float64, int16, int32

        var width: Int {
            switch self {
            case .int16: 2
            case .float32, .int32: 4
            case .float64: 8
            }
        }
    }
}
