import AVFAudio
import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperHost

/// A stream player that makes no sound: it keeps what it was handed, in order.
final class FakeStreamVoice: StreamVoice {
    let format: AVAudioFormat
    var isPlaying = false
    var onConfigurationChange: (() -> Void)?
    var configured = 0
    var enqueued: [AVAudioPCMBuffer] = []
    var completions: [@MainActor @Sendable () -> Void] = []
    var applied: [Double] = []
    var stopped = false
    var metered = false

    init(format: AVAudioFormat) { self.format = format }

    func configure() {
        configured += 1
        isPlaying = false
    }

    func enqueue(_ chunk: AVAudioPCMBuffer, completion: @escaping @MainActor @Sendable () -> Void) -> Bool {
        guard !stopped else { return false }
        enqueued.append(chunk)
        completions.append(completion)
        return true
    }

    func play() { if !stopped { isPlaying = true } }
    func pause() { isPlaying = false }
    func apply(volume: Double, pan: Double, pitch: Double, rate: Double) { applied = [volume, pan, pitch, rate] }
    func startMetering() { metered = true }
    func stopMetering() { metered = false }
    var metering: AudioMeteringInfo? { metered ? AudioMeteringInfo(peakPowerLevel: -3, averagePowerLevel: -9) : nil }

    func stop() {
        stopped = true
        isPlaying = false
    }
}

/// Raw Data Sound Players on the host, as DRStreamAudioPlayer.mm and DRViewRenderer.mm run them.
@Suite struct SoundStreamsTests {
    private let node = UUID()
    private var row0: OrigamiSoundPlayer { OrigamiSoundPlayer(node: node, row: 0) }
    private static let int16 = SoundStreamFormat(sampleType: "Int16", channels: 1, sampleRate: 16000)

    private static func pcm(_ samples: [Int16]) -> Data {
        var data = Data()
        for sample in samples { withUnsafeBytes(of: sample.littleEndian) { data.append(contentsOf: $0) } }
        return data
    }

    private func asked(_ row: Int = 0, _ samples: [Int16] = [], play: Bool = true,
                       format: SoundStreamFormat = SoundStreamsTests.int16, volume: Double = 1, pan: Double = 0) -> SoundPlayback {
        SoundPlayback(player: OrigamiSoundPlayer(node: node, row: row), sound: "", play: play, volume: volume, pan: pan,
                      stream: SoundStream(format: format, data: Self.pcm(samples)))
    }

    private final class Voices {
        var made: [FakeStreamVoice] = []
        func players() -> SoundPlayers {
            SoundPlayers(makeVoice: { _, _ in FakeSoundVoice() }, makeStreamVoice: { [self] format in
                let voice = FakeStreamVoice(format: format)
                made.append(voice)
                return voice
            })
        }
        func channel() -> StreamChannel {
            StreamChannel { [self] format in
                let voice = FakeStreamVoice(format: format)
                made.append(voice)
                return voice
            }
        }
    }

    private func frame(_ players: SoundPlayers, _ rows: [SoundPlayback], metered: Set<OrigamiSoundPlayer> = []) -> [OrigamiSoundPlayer: SoundStatus] {
        players.sync(rows, metered: metered) { _ in nil }
    }

    private static func samples(_ buffer: AVAudioPCMBuffer, channel: Int = 0) -> [Float] {
        guard let data = buffer.floatChannelData else { return [] }
        return (0..<Int(buffer.frameLength)).map { data[channel][$0] }
    }

    @Test func bytesBecomeFloatSamplesInTheirChannels() throws {
        // Interleaved Int16 stereo, scaled as AVAudioConverter does; a partial frame is dropped.
        var bytes = Self.pcm([16_384, -32_768, 0, 32_767])
        bytes.append(0x7F)
        let stereo = try #require(StreamChannel.buffer(SoundStream(
            format: SoundStreamFormat(sampleType: "Int16", channels: 2, sampleRate: 44_100), data: bytes)))
        #expect(stereo.format.channelCount == 2 && stereo.format.sampleRate == 44_100)
        #expect(Self.samples(stereo, channel: 0) == [0.5, 0])
        #expect(Self.samples(stereo, channel: 1) == [-1, Float(32_767) / 32_768])

        // Float32 as it is, except a sample that is not finite, which is silence.
        var floats = Data()
        for sample: Float in [0.25, .nan, -0.75, .infinity] {
            withUnsafeBytes(of: sample.bitPattern.littleEndian) { floats.append(contentsOf: $0) }
        }
        let mono = try #require(StreamChannel.buffer(SoundStream(
            format: SoundStreamFormat(sampleType: "Float32", channels: 1, sampleRate: 48_000), data: floats)))
        #expect(Self.samples(mono) == [0.25, 0, -0.75, 0])
        var doubles = Data(), ints = Data()
        withUnsafeBytes(of: (0.5 as Double).bitPattern.littleEndian) { doubles.append(contentsOf: $0) }
        withUnsafeBytes(of: Int32.min.littleEndian) { ints.append(contentsOf: $0) }
        #expect(StreamChannel.buffer(SoundStream(format: SoundStreamFormat(sampleType: "Float64", channels: 1, sampleRate: 8_000),
                                                 data: doubles)).map { Self.samples($0) } == [0.5])
        #expect(StreamChannel.buffer(SoundStream(format: SoundStreamFormat(sampleType: "Int32", channels: 1, sampleRate: 8_000),
                                                 data: ints)).map { Self.samples($0) } == [-1])

        // Nothing for an unknown sample type, a channel count or rate the engine cannot take,
        // or less than a frame.
        let some = Self.pcm([1, 2, 3, 4])
        for format in [SoundStreamFormat(sampleType: "Other", channels: 1, sampleRate: 16_000),
                       SoundStreamFormat(sampleType: "int16", channels: 1, sampleRate: 16_000),
                       SoundStreamFormat(sampleType: "Int16", channels: 0, sampleRate: 16_000),
                       SoundStreamFormat(sampleType: "Int16", channels: 3, sampleRate: 16_000),
                       SoundStreamFormat(sampleType: "Int16", channels: 1, sampleRate: 0),
                       SoundStreamFormat(sampleType: "Int16", channels: 1, sampleRate: .nan),
                       SoundStreamFormat(sampleType: "Int16", channels: 1, sampleRate: 1e12)] {
            #expect(StreamChannel.buffer(SoundStream(format: format, data: some)) == nil)
        }
        #expect(StreamChannel.buffer(SoundStream(format: Self.int16, data: Data([1]))) == nil)
    }

    @Test func playQueuesWhatArrivesInOrderAndOffPausesKeepingIt() throws {
        let voices = Voices(), players = voices.players()
        // Before any bytes there is no player.
        #expect(frame(players, [asked()]).isEmpty && players.count == 0)
        var status = frame(players, [asked(0, [1, 2], volume: 0.25, pan: -1)])
        let voice = try #require(voices.made.first)
        #expect(voice.format.sampleRate == 16_000 && voice.configured == 1)
        #expect(voice.isPlaying && voice.enqueued.map { Self.samples($0).count } == [2])
        #expect(status[row0] == SoundStatus(currentTime: 0, duration: 0, playing: true))
        // Volume is never applied: Origami's stream player holds its mixer at 1.
        #expect(voice.applied == [1, -1, 1, 1])
        // A frame with no new bytes queues nothing; new bytes go after the last.
        _ = frame(players, [asked()])
        _ = frame(players, [asked(0, [3, 4, 5])])
        #expect(voice.enqueued.map { Self.samples($0).count } == [2, 3])
        // Play off pauses and ignores what arrives; on again plays what waited.
        status = frame(players, [asked(0, [6], play: false)])
        #expect(!voice.isPlaying && voice.enqueued.count == 2)
        #expect(status[row0]?.playing == false)
        _ = frame(players, [asked()])
        #expect(voice.isPlaying && voice.enqueued.count == 2 && voice.configured == 1)
        // A player its row no longer asks for stops; so does every player when sound stops.
        #expect(frame(players, []).isEmpty)
        #expect(voice.stopped && players.count == 0)
        _ = frame(players, [asked(0, [1])])
        players.stop()
        #expect(voices.made[1].stopped && players.count == 0)
    }

    @Test func eachRowIsItsOwnPlayerAndBadFormatsGetNone() throws {
        let voices = Voices(), players = voices.players()
        // A format the host cannot play gives the row no player.
        let other = SoundStreamFormat(sampleType: "Other", channels: 1, sampleRate: 16_000)
        #expect(frame(players, [asked(0, [1], format: other)]).isEmpty && voices.made.isEmpty)
        // Rows take the same bytes independently, and only while their own Play is on.
        var status = frame(players, [asked(0, [1, 2]), asked(1, [1, 2], play: false)])
        #expect(voices.made.count == 1 && status.keys.map(\.row) == [0])
        status = frame(players, [asked(0, [3]), asked(1, [3])])
        #expect(voices.made.count == 2 && status.count == 2)
        #expect(voices.made[0].enqueued.count == 2 && voices.made[1].enqueued.count == 1)
        // A row repeated in one frame plays once, as the first.
        _ = frame(players, [asked(0, [4]), asked(0, [5, 6])])
        #expect(voices.made[0].enqueued.map { Self.samples($0).count } == [2, 1, 1])
        #expect(voices.made[1].stopped)
        // Sound and stream rows share the limit.
        let sounds = SoundPlayers(makeVoice: { _, _ in FakeSoundVoice() }, makeStreamVoice: { FakeStreamVoice(format: $0) })
        let eight = (1...8).map { SoundPlayback(player: OrigamiSoundPlayer(node: node, row: $0), sound: "a.wav", play: true) }
        status = sounds.sync(eight + [asked(0, [1])]) { _ in Data([1]) }
        #expect(sounds.count == SoundPlayers.limit && status[row0] == nil)
        sounds.stop()
        status = sounds.sync([asked(0, [1])] + eight) { _ in Data([1]) }
        #expect(sounds.count == SoundPlayers.limit && status[row0]?.playing == true)
        #expect(status[eight[7].player] == nil)
    }

    @Test func aNewFormatEmptiesTheQueueAndALateCompletionChangesNothing() throws {
        let voices = Voices(), channel = voices.channel()
        channel.update(asked(0, [1, 2]), metered: false)
        channel.update(asked(0, [3]), metered: false)
        let first = try #require(voices.made.first)
        #expect(channel.queued == 2 && channel.queuedBytes == 12)
        // What played frees its place.
        first.completions[0]()
        #expect(channel.queued == 1 && channel.queuedBytes == 4)
        // Another rate is a new graph, with nothing queued but the new bytes, still playing.
        let faster = SoundStreamFormat(sampleType: "Int16", channels: 1, sampleRate: 48_000)
        channel.update(asked(0, [4, 5, 6], format: faster), metered: false)
        let second = try #require(voices.made.last)
        #expect(first.stopped && voices.made.count == 2 && second.isPlaying)
        #expect(channel.queued == 1 && channel.queuedBytes == 12)
        first.completions[1]()
        #expect(channel.queued == 1 && channel.queuedBytes == 12)
        // The audio hardware changed: the graph is made again, empty, and plays on.
        second.onConfigurationChange?()
        #expect(second.configured == 2 && second.isPlaying && channel.queued == 0)
        second.completions[0]()
        #expect(channel.queued == 0 && channel.queuedBytes == 0)
    }

    @Test func whatWaitsIsBoundedInBuffersAndBytes() throws {
        let voices = Voices(), channel = voices.channel()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        func buffer(_ frames: Int) throws -> AVAudioPCMBuffer {
            let chunk = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            chunk.frameLength = AVAudioFrameCount(frames)
            return chunk
        }
        for _ in 0..<StreamChannel.maximumQueued { channel.add(try buffer(1)) }
        channel.add(try buffer(1))
        let voice = try #require(voices.made.first)
        #expect(voice.enqueued.count == StreamChannel.maximumQueued && channel.queued == StreamChannel.maximumQueued)
        voice.completions[0]()
        channel.add(try buffer(1))
        #expect(voice.enqueued.count == StreamChannel.maximumQueued + 1)

        let bytes = Voices(), large = bytes.channel()
        let quarter = StreamChannel.maximumQueuedBytes / 4 / MemoryLayout<Float>.size
        for _ in 0..<5 { large.add(try buffer(quarter)) }
        #expect(bytes.made.first?.enqueued.count == 4 && large.queuedBytes == StreamChannel.maximumQueuedBytes)
    }

    @Test func aPlayingRowIsMeasuredOnlyWhileAskedFor() throws {
        let voices = Voices(), players = voices.players()
        var status = frame(players, [asked(0, [1])], metered: [row0])
        let voice = try #require(voices.made.first)
        #expect(voice.metered && status[row0]?.metering == AudioMeteringInfo(peakPowerLevel: -3, averagePowerLevel: -9))
        status = frame(players, [asked()])
        #expect(!voice.metered && status[row0]?.metering == nil)
        _ = frame(players, [asked()], metered: [row0])
        status = frame(players, [asked(play: false)], metered: [row0])
        #expect(!voice.metered && status[row0]?.metering == nil)
    }

    @Test func theHostPlaysAGraphsStreamOnlyWhileAllowedAndOnScreen() throws {
        let format = Value.object(["sampleType": .text("Int16"), "channels": .number(1), "sampleRate": .number(16000)])
        let stream = PatchNode(kind: OrigamiSoundPlayback.rawDataKind, inputs: [
            "rawData": .text(Self.pcm([1]).base64EncodedString()), "format": format, "play": .bool(true),
        ])
        let meter = PatchNode(kind: OrigamiAudioMetering.kind)
        var doc = PaperModel.Document(graph: Graph(nodes: [stream, meter]))
        doc.graph.connect(from: .init(node: stream.id, port: "metering"), to: .init(node: meter.id, port: "metering"))
        doc = try DocumentPackage(fileWrapper: DocumentPackage(document: doc).fileWrapper()).document
        let voices = Voices()
        let host = PrototypeHost(package: DocumentPackage(document: doc), sendsRequests: false)
        host.sounds = voices.players()
        host.tick(of: 1.0 / 60)
        #expect(voices.made.isEmpty)
        // Bytes read on a frame nothing could play are gone, as a renderer that does not
        // handle playback drops its players (DRViewRenderer.mm, `updateWithSounds:`).
        host.playsSound = true
        host.tick(of: 1.0 / 60)
        #expect(voices.made.isEmpty)

        // Allowed, the bytes the graph hands on play; Audio Metering measures the row.
        doc.graph.update(stream.id) { $0.inputs["rawData"] = .text(Self.pcm([100, 200, 300]).base64EncodedString()) }
        host.update(document: doc)
        host.tick(of: 1.0 / 60)
        host.tick(of: 1.0 / 60)
        let voice = try #require(voices.made.first)
        #expect(voice.isPlaying && voice.enqueued.map { Self.samples($0) } == [[100, 200, 300].map { Float($0) / 32_768 }])
        #expect(voice.metered)
        #expect(host.runtime.soundMeteringRequests == [OrigamiSoundPlayer(node: stream.id, row: 0)])

        // Editing the Raw Data queues the new bytes after the old.
        doc.graph.update(stream.id) { $0.inputs["rawData"] = .text(Self.pcm([7]).base64EncodedString()) }
        host.update(document: doc)
        host.tick(of: 1.0 / 60)
        #expect(voice.enqueued.count == 2)

        // Off screen it stops at once; back on screen, unchanged Raw Data plays nothing new.
        host.isOnScreen = false
        #expect(voice.stopped && host.sounds.count == 0)
        host.isOnScreen = true
        host.tick(of: 1.0 / 60)
        #expect(voices.made.count == 1)

        // Starting over reads the graph's bytes afresh.
        host.restart()
        host.tick(of: 1.0 / 60)
        #expect(voices.made.count == 2 && voices.made[1].enqueued.count == 1)
        host.stop()
    }
}
