import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperHost

/// Audio Metering on a Sound Player: DEFFTAnalyzer's spectrum and the levels of what the
/// player's mixer outputs, measured only while an Audio Metering patch reads the row and it
/// plays. Every reading here comes from the real analysis of a local, deterministic signal.
@Suite struct SoundMeteringTests {
    /// 8192 frames of a sine exactly on an FFT bin, amplitude 0.5: peak −6.02 dB, RMS −9.03 dB.
    static let frames = 8192
    static func sine(bin: Int) -> [Float] {
        (0..<frames).map { 0.5 * Float(sin(2 * Double.pi * Double(bin) * Double($0) / Double(frames))) }
    }
    /// Bin 186: about 1001 Hz at 44.1 kHz.
    static let bin = 186
    static let tone = sine(bin: bin)

    private let node = UUID()
    private var row0: OrigamiSoundPlayer { OrigamiSoundPlayer(node: node, row: 0) }

    private func asked(play: Bool = true) -> SoundPlayback {
        SoundPlayback(player: row0, sound: "a.wav", play: play)
    }

    @Test func theSpectrumIsOrigamisAnalysisAndTheLevelsAreTheSignals() throws {
        let meter = try #require(SoundMeter())
        #expect(meter.reading == nil)
        // Two channels: the levels span both, the spectrum reads the first.
        let quiet = Self.tone.map { $0 / 4 }
        meter.analyze(frames: Self.frames, channels: 2) { channel, destination in
            for (index, sample) in (channel == 0 ? Self.tone : quiet).enumerated() { destination[index] = sample }
            return true
        }
        let reading = try #require(meter.reading)
        let peak = try #require(reading.peakPowerLevel), average = try #require(reading.averagePowerLevel)
        #expect(abs(peak - 20 * log10(0.5)) < 0.01)
        // Mean square over both channels: (0.125 + 0.125 / 16) / 2.
        #expect(abs(average - 10 * log10(Float((0.125 + 0.125 / 16) / 2))) < 0.01)
        // N/2 bins in power dB: the sine's bin, its Hann neighbours 6 dB down, −128 dB at rest.
        #expect(reading.fft.count == Self.frames / 2)
        #expect(reading.fft.indices.max { reading.fft[$0] < reading.fft[$1] } == Self.bin)
        #expect(abs(reading.fft[Self.bin] - 24.2597) < 0.05)
        #expect(abs(reading.fft[Self.bin - 1] - 18.2391) < 0.05)
        #expect(abs(reading.fft[Self.bin + 1] - 18.2391) < 0.05)
        #expect(reading.fft.allSatisfy { $0 >= -128.01 })
        #expect(reading.fft[1000] < -90)
    }

    @Test func silenceIsTheFloorAndUnusableBuffersLeaveTheReading() throws {
        let meter = try #require(SoundMeter())
        meter.analyze(frames: 1024, channels: 1) { _, destination in
            destination.update(repeating: 0, count: 1024)
            return true
        }
        let silent = try #require(meter.reading)
        // Silence is quiet, never a missing number Audio Metering would read as 0 dB.
        #expect(silent.peakPowerLevel == SoundMeter.levelFloor && silent.averagePowerLevel == SoundMeter.levelFloor)
        #expect(silent.fft.count == 512 && silent.fft.allSatisfy { abs($0 + 128) < 0.01 })
        // Too long, too short or unreadable: nothing new is published.
        meter.analyze(frames: SoundMeter.maximumFrames + 1, channels: 1) { _, _ in true }
        meter.analyze(frames: 1, channels: 1) { _, _ in true }
        meter.analyze(frames: 1024, channels: 1) { _, _ in false }
        #expect(meter.reading == silent)
    }

    @Test func onlyAPlayingRowThatIsAskedForIsMeasured() throws {
        let voices = FakeVoices(), players = voices.players()
        let library = ["a.wav": Data([1])]
        // Not asked for: no tap, no analysis, no reading.
        var status = players.sync([asked()]) { library[$0] }
        let voice = try #require(voices.made.first)
        #expect(voice.meteringStarts == 0 && voice.meter == nil && status[row0]?.metering == nil)
        voice.deliver([Self.tone])
        #expect(voice.meter == nil)

        // Asked for while playing: the tap goes on, but nothing is read before its first buffer.
        status = players.sync([asked()], metered: [row0]) { library[$0] }
        #expect(voice.meteringStarts == 1)
        #expect(status[row0]?.metering == nil)
        voice.deliver([Self.tone])
        status = players.sync([asked()], metered: [row0]) { library[$0] }
        let measured = try #require(status[row0]?.metering)
        #expect(abs((measured.averagePowerLevel ?? 0) - 10 * log10(0.125)) < 0.01)
        #expect(voice.meteringStarts == 1)

        // No longer asked for: the tap and the analysis go at once.
        status = players.sync([asked()]) { library[$0] }
        #expect(voice.meter == nil && status[row0]?.metering == nil)
        // A paused row is not measured though it is asked for; playing again starts afresh.
        _ = players.sync([asked()], metered: [row0]) { library[$0] }
        #expect(voice.meteringStarts == 2)
        status = players.sync([asked(play: false)], metered: [row0]) { library[$0] }
        #expect(voice.meter == nil && status[row0]?.metering == nil)
        status = players.sync([asked()], metered: [row0]) { library[$0] }
        #expect(voice.meteringStarts == 3 && status[row0]?.metering == nil)
        // The row's player going takes its metering with it.
        players.stop()
        #expect(voice.stopped)
    }

    @Test func aHostFeedsAudioMeteringFromTheSoundPlayerItPlays() throws {
        let sound = PatchNode(kind: OrigamiSoundPlayback.kind, inputs: ["sound": .text("tone.wav"), "play": .bool(true)])
        let meter = PatchNode(kind: OrigamiAudioMetering.kind, inputs: ["resolution": .number(3), "format": .number(1)])
        var doc = PaperModel.Document(graph: Graph(nodes: [sound, meter]))
        doc.graph.connect(from: .init(node: sound.id, port: "metering"), to: .init(node: meter.id, port: "metering"))
        let voices = FakeVoices()
        let host = PrototypeHost(package: DocumentPackage(document: doc, assets: ["tone.wav": Data([1, 2, 3])]), sendsRequests: false)
        host.sounds = voices.players()
        host.playsSound = true
        let volume = PortRef(node: meter.id, port: "volume"), peak = PortRef(node: meter.id, port: "peak")
        let bands = PortRef(node: meter.id, port: "bands")
        let player = OrigamiSoundPlayer(node: sound.id, row: 0)

        host.tick(of: 1.0 / 60)
        let voice = try #require(voices.made.first)
        #expect(host.runtime.soundMeteringRequests == [player])
        #expect(voice.isPlaying && voice.meteringStarts == 1)
        // Until the tap's first buffer the meter reads nothing, and it never makes a level up.
        #expect(host.runtime.outputValue(volume) == .number(0))

        // Bin 20 of 4096 is 108 Hz at Origami's nominal 22050 Hz span: the 0–250 Hz band.
        voice.deliver([Self.sine(bin: 20)])
        host.tick(of: 1.0 / 60)
        host.tick(of: 1.0 / 60)
        #expect(abs(host.runtime.outputValue(volume)!.numberValue - 10 * log10(0.125)) < 0.01)
        #expect(abs(host.runtime.outputValue(peak)!.numberValue - 20 * log10(0.5)) < 0.01)
        let levels = host.runtime.outputValue(bands)!.arrayValue.map(\.numberValue)
        #expect(levels.count == 3)
        #expect(levels[0] > levels[1] + 5 && levels[0] > levels[2] + 5)
        #expect(host.needsAnotherFrame)

        // Cutting the cable stops the request, and with it the tap and its analysis.
        doc.graph.disconnect(input: .init(node: meter.id, port: "metering"))
        host.update(document: doc)
        host.tick(of: 1.0 / 60)
        #expect(host.runtime.soundMeteringRequests.isEmpty)
        #expect(voice.meter == nil)
        #expect(host.runtime.outputValue(volume) == .number(0))
        host.stop()
    }
}
