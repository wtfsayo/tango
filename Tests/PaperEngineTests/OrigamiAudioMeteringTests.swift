import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Audio Metering reading a Sound Player as AudioMeteringPatch.cpp does: the Sound Player's
/// Metering names its row's player, the patch asks the host for that player's reading each
/// frame, holds the last outputs for three frames without one, and clears them on the fourth.
/// The readings here stand in for what a host measured (PaperHost's `SoundMeteringTests`
/// measure real signals); the engine itself never makes one up.
@Suite struct OrigamiAudioMeteringTests {
    private func reopened(_ doc: PaperModel.Document) throws -> PaperModel.Document {
        try DocumentPackage(fileWrapper: DocumentPackage(document: doc).fileWrapper()).document
    }

    /// 512 bins rising a tenth of a dB each from −100 dB.
    private static let ramp: [Float] = (0..<512).map { -100 + Float($0) / 10 }

    @Test func aSoundPlayerNamesItsRowAndAudioMeteringReadsItsReadingAfterReopening() throws {
        let player = PatchNode(kind: OrigamiSoundPlayback.kind, inputs: ["sound": .text("tone.wav"), "play": .bool(true)])
        let meter = PatchNode(kind: OrigamiAudioMetering.kind, inputs: ["resolution": .number(5), "format": .number(1)])
        var doc = PaperModel.Document(graph: Graph(nodes: [player, meter]))
        doc.graph.connect(from: .init(node: player.id, port: "metering"), to: .init(node: meter.id, port: "metering"))
        doc = try reopened(doc)
        #expect(doc.graph.connections.count == 1)
        let runtime = Runtime(document: doc)
        let row = OrigamiSoundPlayer(node: player.id, row: 0)
        let volume = PortRef(node: meter.id, port: "volume"), peak = PortRef(node: meter.id, port: "peak")
        let bands = PortRef(node: meter.id, port: "bands"), indices = PortRef(node: meter.id, port: "indices")

        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: player.id, port: "metering")) == .text(OrigamiSoundMetering.reference(row)))
        #expect(OrigamiSoundMetering.player(OrigamiSoundMetering.reference(row)) == row)
        // Tracking a source asks for its reading and for the next frame, reading or not.
        #expect(runtime.soundMeteringRequests == [row])
        #expect(runtime.needsAnotherFrame)
        #expect(runtime.outputValue(volume) == .number(0))
        #expect(runtime.outputValue(bands) == .array(Array(repeating: .number(0), count: 5)))

        runtime.setSoundStatus([row: SoundStatus(currentTime: 0.1, duration: 3, playing: true,
                                                 metering: AudioMeteringInfo(peakPowerLevel: -6, averagePowerLevel: -12, fft: Self.ramp))])
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValue(volume) == .number(-12))
        #expect(runtime.outputValue(peak) == .number(-6))
        // Resolution 5: one band 0–250 Hz, one 250–4000 Hz, three 4000–6000 Hz, each the mean
        // of its floored bin range at the nominal 22050 Hz span: [0, 5), [5, 92), [92, 108),
        // [108, 123), [123, 139).
        let expected = [-99.8, -95.2, -90.05, -88.5, -86.95]
        let read = runtime.outputValue(bands)!.arrayValue.map(\.numberValue)
        #expect(read.count == 5)
        for (band, value) in zip(read, expected) { #expect(abs(band - value) < 0.01) }
        #expect(runtime.outputValue(indices) == .array((0..<5).map { .number(Double($0)) }))

        // Percent is linear gain, 10^(dB / 20); any Format but 0 is decibels.
        doc.graph.update(meter.id) {
            $0.inputs["format"] = .number(0.9)
            $0.inputs["resolution"] = .number(5.9)
        }
        runtime.update(document: doc)
        runtime.tick(dt: 1.0 / 60)
        #expect(abs(runtime.outputValue(volume)!.numberValue - pow(10, -12.0 / 20)) < 0.00001)
        #expect(runtime.outputValue(bands)?.arrayValue.count == 5)
        doc.graph.update(meter.id) { $0.inputs["format"] = .number(2) }
        runtime.update(document: doc)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValue(volume) == .number(-12))

        // Three frames without a reading keep the outputs; the fourth clears them to
        // Resolution zeros.
        runtime.setSoundStatus([row: SoundStatus(currentTime: 0.2, duration: 3, playing: true)])
        for _ in 0..<3 {
            runtime.tick(dt: 1.0 / 60)
            #expect(runtime.outputValue(volume) == .number(-12))
            #expect(runtime.outputValue(bands)!.arrayValue.count == 5)
        }
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValue(volume) == .number(0) && runtime.outputValue(peak) == .number(0))
        #expect(runtime.outputValue(bands) == .array(Array(repeating: .number(0), count: 5)))
        #expect(runtime.outputValue(indices) == .array(Array(repeating: .number(0), count: 5)))

        // A reading again resets the count; levels before any spectrum leave the bands zero.
        runtime.setSoundStatus([row: SoundStatus(currentTime: 0.3, duration: 3, playing: true,
                                                 metering: AudioMeteringInfo(peakPowerLevel: -3, averagePowerLevel: nil))])
        runtime.tick(dt: 1.0 / 60)
        // A level the source does not report is 0, not a converted 0 dB.
        #expect(runtime.outputValue(volume) == .number(0))
        #expect(runtime.outputValue(peak) == .number(-3))
        #expect(runtime.outputValue(bands) == .array(Array(repeating: .number(0), count: 5)))

        // Cut the cable: zeros that same frame, and nothing asked of the host.
        doc.graph.disconnect(input: .init(node: meter.id, port: "metering"))
        runtime.update(document: doc)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.soundMeteringRequests.isEmpty)
        #expect(runtime.outputValue(peak) == .number(0))
        runtime.restart()
        #expect(runtime.soundMeteringRequests.isEmpty)
    }

    @Test func invalidLevelsAndResolutionsFollowOrigami() {
        func frame(_ resolution: Double, format: Double = 1, info: AudioMeteringInfo?) -> OrigamiAudioMetering.Frame {
            let reference = OrigamiSoundMetering.reference(OrigamiSoundPlayer(node: UUID(), row: 0))
            return OrigamiAudioMetering.evaluate([[.text(reference)], [.number(resolution)], [.number(format)]],
                                                 previous: [], dropped: []) { _ in info }
        }
        // A level that is not a number reads as 0 dB, so 1 in Percent.
        let nonsense = frame(3, format: 0, info: AudioMeteringInfo(peakPowerLevel: .nan, averagePowerLevel: .infinity, fft: [-40]))
        #expect(nonsense.rows.first?[0] == .number(1) && nonsense.rows.first?[1] == .number(1))
        // Resolution 0 is no band; 1 and 2 are all 4000–6000 Hz; a negative one is none and
        // a huge one is held to 512.
        #expect(frame(0, info: AudioMeteringInfo(peakPowerLevel: 0, averagePowerLevel: 0, fft: Self.ramp)).rows.first?[2] == .array([]))
        let two = frame(2, info: AudioMeteringInfo(peakPowerLevel: 0, averagePowerLevel: 0, fft: Self.ramp)).rows.first?[2].arrayValue ?? []
        #expect(two.count == 2 && two[0].numberValue > -91 && two[0].numberValue < two[1].numberValue)
        #expect(frame(-4, info: AudioMeteringInfo(peakPowerLevel: 0, averagePowerLevel: 0, fft: Self.ramp)).rows.first?[2] == .array([]))
        #expect(frame(1e12, info: AudioMeteringInfo(peakPowerLevel: 0, averagePowerLevel: 0, fft: Self.ramp)).rows.first?[2].arrayValue.count
                == OrigamiAudioMetering.maximumResolution)
        // Text that names no player is no source at all: zeros, nothing asked.
        let text = OrigamiAudioMetering.evaluate([[.text("origami-sound-metering:nope")], [.number(3)], [.number(0)]],
                                                 previous: [], dropped: []) { _ in nil }
        #expect(text.requests.isEmpty && !text.wantsNextFrame)
        #expect(text.rows == [[.number(0), .number(0), .array([.number(0), .number(0), .number(0)]),
                               .array([.number(0), .number(0), .number(0)])]])
    }

    @Test func missingMicrophoneReadingsHoldOnlyTheirOwnRowsAndExpireWithoutPlayerRequests() {
        let reading = Value.array([.number(1), .number(1), .number(1), .number(1)])
        let missing = OrigamiMicrophone.missingReading
        func next(_ sources: [Value], after previous: OrigamiAudioMetering.Frame? = nil) -> OrigamiAudioMetering.Frame {
            OrigamiAudioMetering.evaluate([sources, [.number(3)], [.number(0)]],
                                          previous: previous?.rows ?? [], dropped: previous?.dropped ?? []) { _ in nil }
        }
        let initial = next([missing])
        let silent = Value.array([.number(0), .number(0), .number(0)])
        #expect(initial.rows == [[.number(0), .number(0), silent, silent]])
        let live = next([reading, reading], after: initial)
        let interrupted = next([missing, missing], after: live)
        var frame = next([missing, reading], after: interrupted)
        #expect(frame.dropped == [2, 0])
        frame = next([missing, missing], after: frame)
        #expect(frame.rows == live.rows)
        #expect(frame.wantsNextFrame && frame.requests.isEmpty)
        frame = next([missing, missing], after: frame)
        #expect(frame.rows.map { $0[0] } == [.number(0), .number(1)])
        #expect(frame.rows.map { $0[1] } == [.number(0), .number(1)])
        #expect(frame.wantsNextFrame)
        frame = next([missing, missing], after: frame)
        frame = next([missing, missing], after: frame)
        let zeros = Value.array([.number(0), .number(0), .number(0)])
        #expect(frame.rows.allSatisfy { $0 == [.number(0), .number(0), zeros, zeros] })
        #expect(!frame.wantsNextFrame && frame.requests.isEmpty)
        let native = next([.array([])], after: live)
        #expect(native.rows == [[.number(0), .number(0), zeros, zeros]])
        #expect(!native.wantsNextFrame)
    }

    @Test func eachLoopRowHoldsOnItsOwnButTheBandsAreTheLastRows() {
        let first = OrigamiSoundPlayer(node: UUID(), row: 0), second = OrigamiSoundPlayer(node: UUID(), row: 0)
        let inputs: [[Value]] = [[.text(OrigamiSoundMetering.reference(first)), .text(OrigamiSoundMetering.reference(second))],
                                 [.number(3)], [.number(1)]]
        let loud = AudioMeteringInfo(peakPowerLevel: -1, averagePowerLevel: -2, fft: [Float](repeating: -10, count: 64))
        let quiet = AudioMeteringInfo(peakPowerLevel: -20, averagePowerLevel: -30, fft: [Float](repeating: -50, count: 64))
        var frame = OrigamiAudioMetering.evaluate(inputs, previous: [], dropped: []) { $0 == first ? loud : quiet }
        #expect(frame.requests == [first, second])
        #expect(frame.rows.map { $0[0] } == [.number(-2), .number(-30)])
        // Both rows show the last row's bands, as Origami's FFT loop is replaced by each item.
        #expect(frame.rows.allSatisfy { $0[2] == .array(Array(repeating: .number(-50), count: 3)) })
        // The second row loses its reading: it holds its volume and the bands stay the last
        // written, the first row's this time.
        frame = OrigamiAudioMetering.evaluate(inputs, previous: frame.rows, dropped: frame.dropped) { $0 == first ? loud : nil }
        #expect(frame.rows.map { $0[0] } == [.number(-2), .number(-30)])
        #expect(frame.dropped == [0, 1])
        #expect(frame.rows.allSatisfy { $0[2] == .array(Array(repeating: .number(-10), count: 3)) })
    }
}
