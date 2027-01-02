import Foundation
import PaperModel

/// What a host measured of one Sound Player or Video File row, in decibels: Origami's
/// `AudioMeteringInfo` (xplat/diamond/foundation/foundation/audio_metering_info.h). A host
/// reports one only while the row plays and an Audio Metering patch asks for it; nothing
/// here is ever made up by the engine.
public struct AudioMeteringInfo: Sendable, Equatable {
    /// The loudest level of the last measured stretch, in dB (0 is full scale).
    public var peakPowerLevel: Float?
    /// The average (RMS) level of the last measured stretch, in dB.
    public var averagePowerLevel: Float?
    /// The spectrum in dB, low to high, as DEFFTAnalyzer's `outputFFT`; empty until the first
    /// analysed buffer.
    public var fft: [Float]

    public init(peakPowerLevel: Float?, averagePowerLevel: Float?, fft: [Float] = []) {
        self.peakPowerLevel = peakPowerLevel
        self.averagePowerLevel = averagePowerLevel
        self.fft = fft
    }
}

/// A Sound Player's Metering output (SoundPlayerPatch::Ports::AudioMetering, tag 20): the
/// row's own player, as Origami hands on the player's PatchIndexPath. It is a name, not a
/// reading; Audio Metering looks the player's reading up by it.
public enum OrigamiSoundMetering {
    static let prefix = "origami-sound-metering:"

    public static func reference(_ player: OrigamiSoundPlayer) -> String {
        prefix + player.node.uuidString + "/" + String(player.row)
    }

    /// The player a reference names; nil for anything else (a microphone's readings, an
    /// empty or edited text).
    public static func player(_ reference: String) -> OrigamiSoundPlayer? {
        guard let (node, row) = meteringPath(reference, prefix: prefix) else { return nil }
        return OrigamiSoundPlayer(node: node, row: row)
    }
}

private func meteringPath(_ reference: String, prefix: String) -> (UUID, Int)? {
    guard reference.hasPrefix(prefix), let slash = reference.firstIndex(of: "/"),
          let id = UUID(uuidString: String(reference[..<slash].dropFirst(prefix.count))),
          let row = Int(reference[reference.index(after: slash)...]), row >= 0 else { return nil }
    return (id, row)
}

/// VideoLayerPatch publishes a path even before the player has delivered any audio.
/// The layer and its rendered instance, not the asset name, identify that player.
package enum OrigamiVideoMetering {
    package static let kind = "origamiVideoMetering"
    private static let prefix = "origami-video-metering:"

    static func reference(_ layer: LayerID, instance: Int) -> Value {
        .text(prefix + layer.uuidString + "/" + String(instance))
    }

    static func player(_ reference: String) -> ResolvedLayer.Hit? {
        guard let (layer, instance) = meteringPath(reference, prefix: prefix) else { return nil }
        return .init(layer: layer, instance: instance)
    }

    static let definition = PatchDefinition(
        kind: kind, name: "Video Metering", category: .media,
        summary: "Identifies each copy of a Video File for Audio Metering.",
        outputs: [PortSpec("metering", "Metering", .text)]
    )
}

/// Origami's Audio Metering (builtin 7111, `builtin.audioMetering`) and the metering math it
/// uses, adapted from `AudioMeteringPatch`, `DEConvertDecibelsToLinearGain` and
/// `getAveragePowersFromFFT`, copyright Meta Platforms, Inc. and affiliates and licensed under
/// the Apache License 2.0 (see LICENSE-Origami).
/// Sources: xplat/diamond/Engine/Engine/builtins/AudioMeteringPatch.cpp and
/// xplat/diamond/utils/utils/audio.cpp in https://github.com/facebookincubator/origami-oss.
public enum OrigamiAudioMetering {
    public static let kind = "origamiAudioMeter"
    static let sampleRate: Float = 22050
    /// `kAudioMeteringMaxDroppedFrames`: frames without a reading that keep the last outputs.
    static let maximumDroppedFrames = 3
    /// Origami leaves Resolution unchecked; a band count past this would only repeat bins,
    /// so it is held here to keep a typed or cabled value from allocating without bound.
    static let maximumResolution = 512

    /// `DEConvertDecibelsToLinearGain`.
    static func linearGain(decibels: Float) -> Float {
        guard decibels == 0 || decibels.isNormal else { return 0 }
        return powf(10, decibels / 20)
    }

    /// `zeroValueIfNonsensical`.
    static func zeroIfNonsensical(_ value: Float) -> Float {
        value == 0 || value.isNormal ? value : 0
    }

    /// `_computeAveragePowersInFrequencyRange`.
    private static func appendAveragePowers(
        from lower: Float, to upper: Float, subdivisions: Int, of buffer: [Float], into averages: inout [Float]
    ) {
        guard !buffer.isEmpty, subdivisions > 0 else { return }
        let sliceSize = (upper - lower) / Float(subdivisions)
        for i in 0..<subdivisions {
            // Bounds are percentages of the sample rate, floored into buffer indices.
            let percentRange = (
                (lower + Float(i) * sliceSize) / sampleRate,
                (lower + Float(i + 1) * sliceSize) / sampleRate
            )
            let start = min(max(Int((percentRange.0 * Float(buffer.count)).rounded(.down)), 0), buffer.count - 1)
            let end = min(max(Int((percentRange.1 * Float(buffer.count)).rounded(.down)), start), buffer.count)
            var average: Float = 0
            for sampleIndex in start..<end {
                average += buffer[sampleIndex]
            }
            // Ranges can be too narrow for a bin; Origami uses the bin at the lower bound.
            if end > start {
                average /= Float(end - start)
            } else {
                average = buffer[start]
            }
            averages.append(average)
        }
    }

    /// `getAveragePowersFromFFT`.
    static func averagePowersFromFFT(_ fft: [Float], frequencyRangeCount: Int) -> [Float] {
        var averages: [Float] = []
        averages.reserveCapacity(max(0, frequencyRangeCount))
        if frequencyRangeCount < 10 {
            let subdivisions = Int((Float(frequencyRangeCount) / 3).rounded(.down))
            appendAveragePowers(from: 0, to: 250, subdivisions: subdivisions, of: fft, into: &averages)
            appendAveragePowers(from: 250, to: 4000, subdivisions: subdivisions, of: fft, into: &averages)
            appendAveragePowers(
                from: 4000, to: 6000, subdivisions: subdivisions + (frequencyRangeCount % 3), of: fft, into: &averages
            )
        } else {
            appendAveragePowers(from: 20, to: 22000, subdivisions: frequencyRangeCount, of: fft, into: &averages)
        }
        return averages
    }

    /// One frame of an Audio Metering patch over its whole loop.
    struct Frame {
        /// Volume, Peak Volume, Frequency Bands and Band Indices per row.
        var rows: [[Value]]
        /// Per row, frames in a row without a reading (`AudioMeteringPatchState`).
        var dropped: [Int]
        /// The Sound Player rows whose readings were asked for (`setAudioMeteringRequest`).
        var requests: [OrigamiSoundPlayer]
        var videoRequests: [ResolvedLayer.Hit] = []
        /// Track a player continuously, or finish an imported microphone’s hold.
        var wantsNextFrame: Bool
    }

    /// `AudioMeteringPatch::evaluate`. Inputs: Metering, Resolution, Format. Metering is a
    /// Sound Player or Video File reference, or an imported Microphone's packed readings
    /// (`origamiMicrophone`). `previous` is last frame's rows: a row that misses a reading
    /// keeps them for up to three frames. Like Origami's FFT and FFTIndex loops, Frequency
    /// Bands and Band Indices are one value that each row replaces whole, so every row
    /// shows the last one written.
    static func evaluate(
        _ inputs: [[Value]], previous: [[Value]], dropped: [Int],
        videoMetering: ((ResolvedLayer.Hit) -> AudioMeteringInfo?)? = nil,
        metering: (OrigamiSoundPlayer) -> AudioMeteringInfo?
    ) -> Frame {
        let count = inputs.count < 3 || inputs.contains(where: \.isEmpty) ? 0 : inputs.map(\.count).max() ?? 1
        var frame = Frame(rows: [], dropped: Array(dropped.prefix(count)), requests: [], wantsNextFrame: false)
        while frame.dropped.count < count { frame.dropped.append(0) }
        frame.rows.reserveCapacity(count)
        var bands = previous.first.flatMap { $0.count > 2 ? $0[2] : nil } ?? .array([])
        var indices = previous.first.flatMap { $0.count > 3 ? $0[3] : nil } ?? .array([])
        for row in 0..<count {
            func input(_ index: Int) -> Value { inputs[index][row % inputs[index].count] }
            let resolution = min(max(OrigamiAnimation.integer(input(1).numberValue), 0), maximumResolution)
            let outputAsPercent = OrigamiAnimation.integer(input(2).numberValue) == 0
            let last = row < previous.count ? previous[row] : []
            var volume = last.first ?? .number(0)
            var peak = last.count > 1 ? last[1] : .number(0)
            // Sized to Resolution whether or not there is data.
            func zeroBands() {
                let zeros = Value.array(Array(repeating: .number(0), count: resolution))
                bands = zeros
                indices = zeros
            }
            func missingReading() {
                // Before the first sample there is no spectrum to hold. Downstream
                // loops still need one zero for each band, just as after expiry.
                if row == 0 && dropped.isEmpty { zeroBands() }
                if frame.dropped[row] < maximumDroppedFrames {
                    frame.dropped[row] += 1
                    frame.wantsNextFrame = true
                } else {
                    volume = .number(0)
                    peak = .number(0)
                    zeroBands()
                }
            }
            func output(fromDecibels decibels: Float) -> Value {
                let level = zeroIfNonsensical(decibels)
                return .number(Double(outputAsPercent ? linearGain(decibels: level) : level))
            }
            func write(spectrum: [Float]) {
                let averages = averagePowersFromFFT(spectrum, frequencyRangeCount: resolution)
                if averages.isEmpty {
                    // A source with levels but no spectrum yet.
                    zeroBands()
                } else {
                    bands = .array(averages.map { output(fromDecibels: $0) })
                    indices = .array(averages.indices.map { .number(Double($0)) })
                }
            }

            func track(_ info: AudioMeteringInfo?) {
                frame.wantsNextFrame = true
                if let info {
                    frame.dropped[row] = 0
                    // A level the source does not report is 0 in either format.
                    volume = info.averagePowerLevel.map(output(fromDecibels:)) ?? .number(0)
                    peak = info.peakPowerLevel.map(output(fromDecibels:)) ?? .number(0)
                    write(spectrum: info.fft)
                } else {
                    missingReading()
                }
            }

            let source = input(0)
            if case let .text(reference) = source, let player = OrigamiSoundMetering.player(reference) {
                frame.requests.append(player)
                track(metering(player))
            } else if case let .text(reference) = source, let hit = OrigamiVideoMetering.player(reference) {
                frame.videoRequests.append(hit)
                track(videoMetering?(hit))
            } else if source == OrigamiMicrophone.missingReading {
                // Origami keeps the Metering path even when recording stops. The host
                // can stop immediately; the meter alone advances the dropped frames.
                missingReading()
            } else if case let .array(data) = source, data.count >= 2 {
                frame.dropped[row] = 0
                // An imported Microphone's readings: level and peak normalized 0...1 for
                // -50...0 dB, then linear spectrum bins.
                volume = output(fromDecibels: Float((data[0].numberValue - 1) * 50))
                peak = output(fromDecibels: Float((data[1].numberValue - 1) * 50))
                // Origami's FFT averaging works in dB.
                write(spectrum: data[2...].map { Float(20 * log10(max(0.00001, $0.numberValue))) })
            } else {
                // No source: zeros on the same frame, with no hold.
                volume = .number(0)
                peak = .number(0)
                zeroBands()
            }
            frame.rows.append([volume, peak, .array([]), .array([])])
        }
        for row in frame.rows.indices {
            frame.rows[row][2] = bands
            frame.rows[row][3] = indices
        }
        return frame
    }

    static let definition = PatchDefinition(
        kind: OrigamiAudioMetering.kind, name: "Audio Metering", category: .media,
        summary: "Measures volume and frequency bands from a Sound Player, Video File, or imported microphone.",
        inputs: [PortSpec("metering", "Metering", .json), PortSpec("resolution", "Resolution", .number, .number(3)),
                 PortSpec("format", "Format", .number)],
        outputs: [PortSpec("volume", "Volume", .number), PortSpec("peak", "Peak Volume", .number),
                  PortSpec("bands", "Frequency Bands", .array), PortSpec("indices", "Band Indices", .array)]
    ).wholeLoop { ctx in
        // The runtime runs it every frame with the host's readings; on its own it has none.
        let frame = OrigamiAudioMetering.evaluate(
            ctx.inputs, previous: ctx.outputs, dropped: ctx.state(as: [Int].self) ?? []
        ) { _ in nil }
        ctx.outputs = frame.rows
        ctx.state = frame.dropped
        ctx.wantsNextFrame = frame.wantsNextFrame
    }
}
