import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperHost

/// A player that makes no sound: the test moves its clock, and while it is metered the test
/// hands its tap a signal, which the real `SoundMeter` analyses.
final class FakeSoundVoice: SoundVoice {
    var isLoaded = true
    var duration = 2.0
    var isPlaying = false
    var playerTime = 0.0
    var onConfigurationChange: (() -> Void)?
    var configured = 0
    var schedules: [(loops: Bool, interrupts: Bool)] = []
    var completions: [@MainActor @Sendable () -> Void] = []
    var applied: [Double] = []
    var stopped = false
    /// The analysis behind the tap, only while metering, as `AudioEngineVoice` keeps it.
    private(set) var meter: SoundMeter?
    private(set) var meteringStarts = 0

    func startMetering() {
        guard meter == nil else { return }
        meter = SoundMeter()
        meteringStarts += 1
    }

    func stopMetering() { meter = nil }
    var metering: AudioMeteringInfo? { meter?.reading }

    /// The tap's next buffer: one array of samples per channel. Nothing reaches a voice
    /// that is not metered.
    func deliver(_ channels: [[Float]]) {
        guard let meter, let frames = channels.first?.count else { return }
        meter.analyze(frames: frames, channels: channels.count) { channel, destination in
            for (index, sample) in channels[channel].enumerated() { destination[index] = sample }
            return true
        }
    }

    func configure() {
        configured += 1
        isPlaying = false
        playerTime = 0
    }

    func schedule(loops: Bool, interrupts: Bool, completion: (@MainActor @Sendable () -> Void)?) {
        schedules.append((loops, interrupts))
        if let completion { completions.append(completion) }
    }

    func play() { isPlaying = true }
    func pause() { isPlaying = false }
    func apply(volume: Double, pan: Double, pitch: Double, rate: Double) { applied = [volume, pan, pitch, rate] }

    func stop() {
        stopped = true
        isPlaying = false
    }

    /// Time passes for the player, which counts it only while it plays.
    func advance(_ seconds: Double) {
        if isPlaying { playerTime += seconds }
    }
}

/// Every voice a `SoundPlayers` made, in order.
final class FakeVoices {
    var made: [FakeSoundVoice] = []
    var loaded = true

    func players() -> SoundPlayers {
        SoundPlayers { [self] _, _ in
            let voice = FakeSoundVoice()
            voice.isLoaded = loaded
            // One that could not read its sound knows no length.
            if !loaded { voice.duration = 0 }
            made.append(voice)
            return voice
        }
    }
}

/// The host's players follow DRAudioPlayer.mm and ISoundManager.cpp.
@Suite struct SoundPlayersTests {
    private let node = UUID()
    private var row0: OrigamiSoundPlayer { OrigamiSoundPlayer(node: node, row: 0) }
    private let library: [String: Data] = ["a.wav": Data([1]), "b.wav": Data([2])]

    private func frame(_ players: SoundPlayers, _ rows: [SoundPlayback]) -> [OrigamiSoundPlayer: SoundStatus] {
        players.sync(rows) { library[$0] }
    }

    private func asked(_ row: Int = 0, _ sound: String = "a.wav", play: Bool = true, reset: Bool = false, loop: Bool = false) -> SoundPlayback {
        SoundPlayback(player: OrigamiSoundPlayer(node: node, row: row), sound: sound, play: play, reset: reset, loop: loop)
    }

    @Test func playPausesAndResumesWhereItWas() throws {
        let voices = FakeVoices(), players = voices.players()
        var status = frame(players, [asked()])
        let voice = try #require(voices.made.first)
        #expect(voice.isPlaying)
        #expect(voice.schedules.map(\.interrupts) == [true])
        #expect(status[row0] == SoundStatus(currentTime: 0, duration: 2, playing: true))
        voice.advance(0.5)
        status = frame(players, [asked()])
        #expect(status[row0]?.currentTime == 0.5)
        // Play off pauses; the time it reached stays.
        status = frame(players, [asked(play: false)])
        #expect(!voice.isPlaying)
        #expect(status[row0] == SoundStatus(currentTime: 0.5, duration: 2, playing: false))
        voice.advance(3)
        // Play on again resumes what was scheduled, without scheduling it again.
        _ = frame(players, [asked()])
        voice.advance(0.25)
        status = frame(players, [asked()])
        #expect(voice.schedules.count == 1)
        #expect(status[row0]?.currentTime == 0.75)
    }

    @Test func aSoundThatEndedStaysStoppedUntilPlayRisesAgain() throws {
        let voices = FakeVoices(), players = voices.players()
        _ = frame(players, [asked()])
        let voice = try #require(voices.made.first)
        voice.advance(2)
        var status = frame(players, [asked()])
        // At the end it rewinds: a new player, Current Time 0, not playing.
        #expect(status[row0] == SoundStatus(currentTime: 0, duration: 2, playing: false))
        #expect(voice.configured == 2)
        status = frame(players, [asked()])
        #expect(!voice.isPlaying)
        // Play off and on plays it again from the start.
        _ = frame(players, [asked(play: false)])
        status = frame(players, [asked()])
        #expect(voice.isPlaying)
        #expect(voice.schedules.count == 2)
        voice.advance(0.5)
        #expect(frame(players, [asked()])[row0]?.currentTime == 0.5)
    }

    @Test func loopingWrapsAndSwitchingLoopOffEndsThePass() throws {
        let voices = FakeVoices(), players = voices.players()
        _ = frame(players, [asked(loop: true)])
        let voice = try #require(voices.made.first)
        // Loop rising queues a looping pass; Play rising schedules one that loops too.
        #expect(voice.schedules.map { [$0.loops, $0.interrupts] } == [[true, false], [true, true]])
        voice.advance(2.5)
        var status = frame(players, [asked(loop: true)])
        #expect(status[row0] == SoundStatus(currentTime: 0.5, duration: 2, playing: true))
        voice.advance(1)
        status = frame(players, [asked(loop: false)])
        #expect(status[row0]?.currentTime == 1.5)
        #expect(voice.isPlaying)
        voice.advance(0.5)
        status = frame(players, [asked(loop: false)])
        #expect(status[row0] == SoundStatus(currentTime: 0, duration: 2, playing: false))
    }

    @Test func resetRewindsAndPlaysAgainOnlyWhilePlayHolds() throws {
        let voices = FakeVoices(), players = voices.players()
        _ = frame(players, [asked()])
        let voice = try #require(voices.made.first)
        voice.advance(1.2)
        var status = frame(players, [asked(reset: true)])
        #expect(voice.isPlaying)
        #expect(status[row0]?.currentTime == 0)
        #expect(voice.schedules.count == 2)
        voice.advance(0.3)
        status = frame(players, [asked()])
        #expect(status[row0]?.currentTime == 0.3)
        // With Play off, Reset rewinds and it stays paused at 0.
        _ = frame(players, [asked(play: false)])
        status = frame(players, [asked(play: false, reset: true)])
        #expect(!voice.isPlaying)
        #expect(status[row0]?.currentTime == 0)
        status = frame(players, [asked()])
        #expect(voice.isPlaying)
        #expect(voice.schedules.count == 3)
    }

    @Test func aLateCompletionNeverClearsANewerSchedule() throws {
        let voices = FakeVoices(), players = voices.players()
        _ = frame(players, [asked()])
        let voice = try #require(voices.made.first)
        voice.advance(0.5)
        // Reset while playing schedules again; the first schedule's completion comes late.
        _ = frame(players, [asked(reset: true)])
        #expect(voice.completions.count == 2)
        voice.completions[0]()
        _ = frame(players, [asked(play: false)])
        _ = frame(players, [asked()])
        // What is scheduled still stands: the pause resumes it.
        #expect(voice.schedules.count == 2)
        // Its own completion means nothing is left: the next play schedules again.
        voice.completions[1]()
        _ = frame(players, [asked(play: false)])
        _ = frame(players, [asked()])
        #expect(voice.schedules.count == 3)
    }

    @Test func playersFollowTheRowsAndTheSoundsTheyName() throws {
        let voices = FakeVoices(), players = voices.players()
        // A name the host does not have, or none, has no player and reports nothing.
        #expect(frame(players, [asked(0, "gone.wav"), asked(1, "")]).isEmpty)
        #expect(players.count == 0 && voices.made.isEmpty)
        var status = frame(players, [asked(0, "a.wav"), asked(1, "b.wav")])
        #expect(status.count == 2 && voices.made.count == 2)
        let (first, second) = (voices.made[0], voices.made[1])
        // Another sound is another player; the old one stops first.
        status = frame(players, [asked(0, "a.wav"), asked(1, "a.wav")])
        #expect(second.stopped && !first.stopped)
        #expect(voices.made.count == 3)
        // A row no frame asks for loses its player.
        status = frame(players, [asked(0, "a.wav")])
        #expect(voices.made[2].stopped)
        #expect(players.count == 1 && status.keys.map(\.row) == [0])
        // Settings reach the player each frame.
        var row = asked(0, "a.wav")
        row.volume = 0.5
        row.pan = -1
        row.pitch = 100
        row.rate = 2
        _ = frame(players, [row])
        #expect(first.applied == [0.5, -1, 100, 2])
        players.stop()
        #expect(first.stopped && players.count == 0)
        #expect(frame(players, []).isEmpty)
    }

    @Test func replacingOrRemovingBytesUnderTheSameNameStopsTheOldVoice() throws {
        let voices = FakeVoices(), players = voices.players()
        _ = frame(players, [asked()])
        let first = try #require(voices.made.first)
        first.advance(1)
        let status = players.sync([asked()]) { _ in Data([9]) }
        #expect(first.stopped)
        #expect(status[row0]?.currentTime == 0)
        let replacement = try #require(voices.made.last)
        #expect(replacement.isPlaying)
        #expect(players.sync([asked()]) { _ in nil }.isEmpty)
        #expect(replacement.stopped)
    }

    @Test func atMostEightPlayAndAFreedPlaceIsTakenInTheSameFrame() {
        let voices = FakeVoices(), players = voices.players()
        let nine = (0..<9).map { asked($0, "a.wav") }
        var status = frame(players, nine)
        #expect(players.count == SoundPlayers.limit)
        #expect(status[OrigamiSoundPlayer(node: node, row: 8)] == nil)
        status = frame(players, Array(nine.dropFirst()))
        #expect(voices.made[0].stopped)
        #expect(status[OrigamiSoundPlayer(node: node, row: 8)]?.playing == true)
        #expect(players.count == SoundPlayers.limit)
    }

    @Test func aSoundThatCannotBeReadPlaysNothingAndReportsZero() {
        let voices = FakeVoices(), players = voices.players()
        voices.loaded = false
        let status = frame(players, [asked()])
        #expect(status[row0] == SoundStatus(currentTime: 0, duration: 0, playing: false))
        #expect(voices.made.first?.isPlaying == false)
        #expect(voices.made.first?.schedules.isEmpty == true)
    }

    // MARK: The host

    private func makeHost(_ doc: PaperModel.Document, voices: FakeVoices) -> PrototypeHost {
        let host = PrototypeHost(package: DocumentPackage(document: doc, assets: ["tone.wav": Data([1, 2, 3])]), sendsRequests: false)
        host.sounds = voices.players()
        return host
    }

    @Test func theHostPlaysOnlyWhileAllowedAndStopsOnRestartOffScreenAndRemoval() throws {
        let sound = PatchNode(kind: OrigamiSoundPlayback.kind, inputs: ["sound": .text("tone.wav"), "play": .bool(true)])
        let doc = PaperModel.Document(graph: Graph(nodes: [sound]))
        let voices = FakeVoices()
        let host = makeHost(doc, voices: voices)
        let currentTime = PortRef(node: sound.id, port: "currentTime")
        host.tick(of: 1.0 / 60)
        #expect(voices.made.isEmpty)
        host.playsSound = true
        host.tick(of: 1.0 / 60)
        let voice = try #require(voices.made.first)
        #expect(voice.isPlaying)
        // The report reaches Current Time on the next frame, and frames keep coming.
        voice.advance(0.5)
        host.tick(of: 1.0 / 60)
        host.tick(of: 1.0 / 60)
        #expect(host.runtime.outputValue(currentTime) == .number(0.5))
        #expect(host.runtime.outputValue(PortRef(node: sound.id, port: "duration")) == .number(2))
        #expect(host.needsAnotherFrame)

        // Off screen it stops at once and stays silent.
        host.isOnScreen = false
        #expect(voice.stopped && host.sounds.count == 0)
        host.tick(of: 1.0 / 60)
        #expect(voices.made.count == 1)
        #expect(host.runtime.outputValue(currentTime) == .number(0))
        host.isOnScreen = true
        host.tick(of: 1.0 / 60)
        #expect(voices.made.count == 2 && voices.made[1].isPlaying)

        host.restart()
        #expect(voices.made[1].stopped && host.sounds.count == 0)
        host.tick(of: 1.0 / 60)
        #expect(voices.made.count == 3 && voices.made[2].isPlaying)

        host.playsSound = false
        #expect(voices.made[2].stopped)
        host.tick(of: 1.0 / 60)
        #expect(voices.made.count == 3)

        host.playsSound = true
        host.tick(of: 1.0 / 60)
        #expect(voices.made.count == 4)
        var removed = doc
        removed.graph.remove(sound.id)
        host.update(document: removed)
        host.tick(of: 1.0 / 60)
        #expect(voices.made[3].stopped && host.sounds.count == 0)

        host.stop()
    }
}
