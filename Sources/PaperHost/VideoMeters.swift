import AVFoundation
import MediaToolbox
import PaperEngine
import PaperRender
import Synchronization

/// One tap per requested, rendered copy. No file lookup: the renderer owns playback,
/// and a replacement item under the same name never inherits its predecessor's reading.
final class VideoMeters {
    private var active: [ResolvedLayer.Hit: VideoMeter] = [:]

    func sync(_ requests: Set<ResolvedLayer.Hit>, renderer: LayerRenderer) {
        for hit in active.keys where !requests.contains(hit) { active[hit] = nil }
        for hit in requests {
            let item = renderer.meteringItem(for: hit)
            if active[hit]?.item === item { continue }
            active[hit] = nil
            if let item {
                // A ready local item already knows its selected tracks. Cache even a silent
                // movie so we don't look for its soundtrack again on every display frame.
                let track = item.tracks.first { $0.isEnabled && $0.assetTrack?.mediaType == .audio }
                active[hit] = VideoMeter(item: item, track: track?.assetTrack)
            }
        }
    }

    func reading(for hit: ResolvedLayer.Hit, renderer: LayerRenderer) -> AudioMeteringInfo? {
        guard let meter = active[hit], meter.item === renderer.meteringItem(for: hit) else { return nil }
        return meter.tap?.reading
    }

    func stop() { active.removeAll() }
}

final class VideoMeter {
    let item: AVPlayerItem
    let tap: VideoAudioTap?
    private let mix: AVAudioMix?

    init(item: AVPlayerItem, track: AVAssetTrack?) {
        self.item = item
        guard item.audioMix == nil, let track, let tap = VideoAudioTap(), let mix = tap.mix(for: track) else {
            self.tap = nil
            self.mix = nil
            return
        }
        self.tap = tap
        item.audioMix = mix
        self.mix = item.audioMix
    }

    isolated deinit {
        if let mix, item.audioMix === mix { item.audioMix = nil }
    }
}

/// AVFoundation may continue delivering audio after the mix has been removed. The
/// tap retains only this analysis state, never the host, player, item or mix.
nonisolated final class VideoAudioTap: @unchecked Sendable {
    private let meter: SoundMeter
    private let work: DispatchSourceUserDataAdd
    private let pending = Mutex<PCM?>(nil)
    private let latest = Mutex<(ContinuousClock.Instant, AudioMeteringInfo)?>(nil)

    init?() {
        guard let meter = SoundMeter() else { return nil }
        self.meter = meter
        work = DispatchSource.makeUserDataAddSource(queue: DispatchQueue(label: "tango.video.meter"))
        work.setEventHandler { [weak self] in self?.analyze() }
        work.activate()
    }

    deinit { work.cancel() }

    var reading: AudioMeteringInfo? {
        latest.withLock { value in
            guard let (time, reading) = value, time.duration(to: .now) < .milliseconds(500) else { return nil }
            return reading
        }
    }

    private static func state(_ tap: MTAudioProcessingTap) -> VideoAudioTap {
        Unmanaged<VideoAudioTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }

    fileprivate func mix(for track: AVAssetTrack) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(self).toOpaque(),
            init: { _, client, storage in
                storage.pointee = Unmanaged<VideoAudioTap>.fromOpaque(client!).retain().toOpaque()
            },
            finalize: { tap in
                Unmanaged<VideoAudioTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, maximum, format in
                VideoAudioTap.state(tap).prepare(maximum: maximum, format: format.pointee)
            },
            unprepare: { tap in VideoAudioTap.state(tap).reset() },
            process: { tap, frames, _, buffers, count, flags in
                // Always pull and pass through the source, including short reads and EOS,
                // even for formats we cannot measure. Never edit the player's samples.
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flags, nil, count) == noErr else {
                    count.pointee = 0
                    flags.pointee = 0
                    return
                }
                VideoAudioTap.state(tap).capture(buffers, frames: count.pointee)
            }
        )
        var processor: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(nil, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &processor) == noErr,
              let processor else { return nil }
        let input = AVMutableAudioMixInputParameters(track: track)
        input.audioTapProcessor = processor
        let mix = AVMutableAudioMix()
        mix.inputParameters = [input]
        return mix
    }

    // Only prepare allocates the mailbox. The real-time callback copies at most one
    // buffer into it, dropping a measurement if the FFT worker is still using it.
    private nonisolated struct PCM: Sendable {
        let channels: Int
        let planar: Bool
        var samples: [Float]
        var frames = 0
        var time = ContinuousClock.now

        init?(maximum: Int, format: AudioStreamBasicDescription) {
            channels = Int(format.mChannelsPerFrame)
            planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
            guard maximum > 0, (1...32).contains(channels), format.mFormatID == kAudioFormatLinearPCM,
                  format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
                  format.mBitsPerChannel == 32, format.mBytesPerFrame == (planar ? 1 : channels) * 4 else { return nil }
            samples = Array(repeating: 0, count: min(maximum, SoundMeter.maximumFrames) * channels)
        }

        mutating func copy(_ buffers: UnsafeMutableAudioBufferListPointer, count: Int) -> Bool {
            let stride = planar ? 1 : channels
            guard count >= 2, count <= samples.count / channels,
                  buffers.count == (planar ? channels : 1) else { return false }
            let size = count * stride
            for buffer in buffers {
                guard buffer.mNumberChannels == stride, buffer.mDataByteSize >= size * 4, buffer.mData != nil else { return false }
            }
            samples.withUnsafeMutableBufferPointer { destination in
                for index in buffers.indices {
                    let source = buffers[index].mData!.assumingMemoryBound(to: Float.self)
                    destination.baseAddress!.advanced(by: index * size).update(from: source, count: size)
                }
            }
            frames = count
            time = .now
            return true
        }
    }

    func prepare(maximum: Int, format: AudioStreamBasicDescription) {
        pending.withLock { $0 = PCM(maximum: maximum, format: format) }
        latest.withLock { $0 = nil }
    }

    func reset() {
        pending.withLock { $0 = nil }
        latest.withLock { $0 = nil }
    }

    func capture(_ buffers: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        if pending.withLockIfAvailable({ $0?.copy(UnsafeMutableAudioBufferListPointer(buffers), count: frames) == true }) == true {
            work.add(data: 1)
        }
    }

    private func analyze() {
        pending.withLock { slot in
            guard let pcm = slot, pcm.frames > 0 else { return }
            slot?.frames = 0
            meter.analyze(frames: pcm.frames, channels: pcm.channels) { channel, destination in
                let stride = pcm.planar ? 1 : pcm.channels
                let start = pcm.planar ? channel * pcm.frames : channel
                for index in 0..<pcm.frames { destination[index] = pcm.samples[start + index * stride] }
                return true
            }
            if let info = meter.reading { latest.withLock { $0 = (pcm.time, info) } }
        }
    }
}
