import AVFoundation
import Foundation
import PaperEngine
import Testing
@testable import PaperHost

@Suite struct VideoMeteringTests {
    private func firstReading(_ tap: VideoAudioTap) async throws -> AudioMeteringInfo {
        let deadline = ContinuousClock.now + .seconds(2)
        while tap.reading == nil, ContinuousClock.now < deadline { await Task.yield() }
        return try #require(tap.reading)
    }

    @Test(arguments: [false, true])
    func stereoUsesBothChannelsButOnlyTheFirstForTheSpectrum(interleaved: Bool) async throws {
        let tap = try #require(VideoAudioTap())
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                                channels: 2, interleaved: interleaved))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048))
        pcm.frameLength = 2048
        let channels = try #require(pcm.floatChannelData)
        for i in 0..<2048 {
            channels[0][i * pcm.stride] = 0.25 * Float(sin(2 * .pi * 32 * Double(i) / 1024))
            channels[1][i * pcm.stride] = i < 1024 ? 0.5 : 1
        }
        tap.prepare(maximum: 2048, format: format.streamDescription.pointee)
        // The source returned only half of the request. The second half must not
        // affect either the FFT size or the peak, even if the buffers are larger.
        tap.capture(pcm.mutableAudioBufferList, frames: 1024)
        let reading = try await firstReading(tap)
        let peak = try #require(reading.peakPowerLevel), average = try #require(reading.averagePowerLevel)
        #expect(abs(peak + 6.0206) < 0.01)
        let meanSquare: Float = (0.25 * 0.25 / 2 + 0.5 * 0.5) / 2
        let expectedAverage = 10 * log10(meanSquare)
        #expect(abs(average - expectedAverage) < 0.01)
        #expect(reading.fft.count == 512)
        #expect(reading.fft.indices.max { reading.fft[$0] < reading.fft[$1] } == 32)
        #expect(channels[1][0] == 0.5 && channels[1][1024 * pcm.stride] == 1)
        tap.reset()
        #expect(tap.reading == nil)
    }

    // AVAssetReader drives the same mix and callbacks as the player without opening
    // an audio output. Keep the reader alive while the first buffer is analysed.
    @Test func offlineMixPassesThroughTheSourceAndMeasuresIt() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96_000))
        pcm.frameLength = pcm.frameCapacity
        let samples = try #require(pcm.floatChannelData?[0])
        for index in 0..<Int(pcm.frameLength) { samples[index] = index % 64 < 32 ? 0.25 : -0.25 }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: pcm)
        file.close()

        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try #require(tracks.first)
        let item = AVPlayerItem(asset: asset)
        var session: VideoMeter? = VideoMeter(item: item, track: track)
        let tap = try #require(session?.tap)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
            AVNumberOfChannelsKey: 1, AVSampleRateKey: 48_000,
        ])
        output.audioMix = try #require(item.audioMix)
        // The reader keeps the old mix alive beyond detachment, just as an in-flight
        // render can. Its eventual reading cannot reach a new session on the same item.
        session = nil
        #expect(item.audioMix == nil)
        let replacement = VideoMeter(item: item, track: track)
        let reader = try AVAssetReader(asset: asset)
        let provider = reader.outputProvider(for: output)
        try reader.start()
        defer { reader.cancelReading() }
        let first = try await provider.next()
        let buffer = try #require(first)
        let prefix = try buffer.withUnsafeSampleBuffer { sample in
            let data = try #require(sample.dataBuffer)
            var floats = [Float](repeating: 0, count: 64)
            let status = floats.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
            }
            #expect(status == noErr)
            return floats
        }
        #expect(prefix.elementsEqual(UnsafeBufferPointer(start: samples, count: 64)))
        let reading = try await firstReading(tap)
        let peak = try #require(reading.peakPowerLevel), average = try #require(reading.averagePowerLevel)
        #expect(abs(peak + 12.0412) < 0.01 && abs(average + 12.0412) < 0.01)
        let newTap = try #require(replacement.tap)
        #expect(newTap.reading == nil)
    }
}
