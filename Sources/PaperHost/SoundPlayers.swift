@preconcurrency import AVFAudio
import Foundation
import PaperEngine

/// What one Sound Player row plays through: an `AVAudioEngine` graph (`AudioEngineVoice`)
/// in a running prototype, a stand-in in tests. Each call is one DRAudioPlayer.mm step.
protocol SoundVoice: AnyObject {
    /// Whether the sound could be read (`_file`). One that could not plays nothing.
    var isLoaded: Bool { get }
    /// The sound's length in seconds, 0 when it could not be read.
    var duration: Double { get }
    var isPlaying: Bool { get }
    /// Seconds the player node has played, which does not start over with each play
    /// (`-playerTime`).
    var playerTime: Double { get }
    /// Told when the audio hardware changed and the graph must be configured again.
    var onConfigurationChange: (() -> Void)? { get set }
    /// Configures the graph afresh (`_setupAudioEngine`, `_configureAudioEngine`): a new,
    /// paused player with the whole sound scheduled once, with no options. The sound is
    /// read once, when the voice is made; reading the same bytes again changes nothing.
    func configure()
    func schedule(loops: Bool, interrupts: Bool, completion: (@MainActor @Sendable () -> Void)?)
    func play()
    func pause()
    func apply(volume: Double, pan: Double, pitch: Double, rate: Double)
    /// Lets go of the graph for good.
    func stop()
}

/// One Sound Player row's player: DRAudioPlayer.mm's `_updateAudioEngineWithSoundSettings`
/// step for step, over a `SoundVoice`. Origami's metering is not ported.
final class SoundChannel {
    let sound: String
    let data: Data
    let voice: SoundVoice
    private var lastPlay = false
    private var lastLoop = false
    private var lastReset = false
    private var hasFinishedPlaying = false
    /// `_scheduledOptions`: what the last play scheduled, until it finished; nil for nothing.
    private var scheduled: Options?
    /// Counts what was scheduled with a completion, so one that finishes late (it arrives
    /// on the main actor after the audio thread) never clears a newer schedule of the same
    /// options.
    private var scheduleCount = 0
    private var playerTimeAtLastPlay = 0.0
    private(set) var currentTime = 0.0

    struct Options: Equatable {
        var loops: Bool
    }

    /// The tolerance DRAudioPlayer ends a pass that stopped looping within.
    static let tolerance = 1.0 / 60.0

    init(sound: String, data: Data, voice: SoundVoice) {
        self.sound = sound
        self.data = data
        self.voice = voice
        voice.onConfigurationChange = { [weak self] in self?.configurationChanged() }
        reset()
    }

    var status: SoundStatus {
        SoundStatus(currentTime: currentTime, duration: voice.duration, playing: voice.isPlaying)
    }

    /// `_reset`.
    private func reset() {
        lastPlay = false
        lastLoop = false
        lastReset = false
        playerTimeAtLastPlay = 0
        currentTime = 0
        hasFinishedPlaying = false
        rebuild()
    }

    /// A new player node holds none of what the old one had scheduled, and the old one's
    /// completions are stale.
    private func rebuild() {
        scheduled = nil
        scheduleCount += 1
        voice.configure()
    }

    /// The audio hardware changed (`AVAudioEngineConfigurationChangeNotification`): the graph
    /// is configured again, and a sound that held Play plays on from the start of a pass.
    private func configurationChanged() {
        rebuild()
        guard lastPlay else { return }
        scheduleAndPlay(Options(loops: lastLoop), pausing: false)
    }

    private func scheduleAndPlay(_ options: Options, pausing: Bool) {
        playerTimeAtLastPlay = voice.playerTime
        if pausing { voice.pause() }
        scheduled = options
        scheduleCount += 1
        let count = scheduleCount
        // When the scheduled sound finishes, nothing is left to continue.
        voice.schedule(loops: options.loops, interrupts: true) { [weak self] in
            if let self, self.scheduleCount == count, self.scheduled == options { self.scheduled = nil }
        }
        if !pausing { voice.play() }
    }

    /// `_updateAudioEngineWithSoundSettings` for an enabled renderer: a host that may not
    /// play sound has no channels at all (`ISoundManager::processResponse`).
    func update(_ settings: SoundPlayback) {
        // A player that could not read its sound does nothing.
        guard voice.isLoaded else { return }
        if !voice.isPlaying, settings.play, lastLoop || !hasFinishedPlaying {
            voice.play()
        }
        voice.apply(volume: settings.volume, pan: settings.pan, pitch: settings.pitch, rate: settings.rate)

        let resetRising = !lastReset && settings.reset
        let playRising = !lastPlay && settings.play
        let playFalling = lastPlay && !settings.play
        let stillPlaying = lastPlay && !playFalling
        if resetRising { reset() }
        let loopRising = !lastLoop && settings.loop
        let playOnReset = resetRising && stillPlaying
        if loopRising || playRising || playOnReset { hasFinishedPlaying = false }
        if loopRising { voice.schedule(loops: true, interrupts: false, completion: nil) }
        if playRising || playOnReset {
            let options = Options(loops: lastLoop || loopRising)
            // Nothing scheduled, other options, or a reset: schedule again. Otherwise the
            // paused sound resumes where it was.
            if scheduled != options || playOnReset { scheduleAndPlay(options, pausing: true) }
            voice.play()
        } else if playFalling {
            voice.pause()
        }

        // The current time; a sound that finished keeps its last.
        if voice.isPlaying {
            let played = voice.playerTime - playerTimeAtLastPlay
            let duration = voice.duration
            currentTime = Self.wrapped(played, duration)
            if !(lastLoop || loopRising) {
                // Not looping (or Loop switched off while playing): the pass that is playing
                // ends it, found within a frame's tolerance, as the audio API reports no end.
                let tolerance = Self.tolerance
                if played >= duration || duration - played <= tolerance,
                   abs(currentTime - duration) <= tolerance || currentTime <= tolerance {
                    reset()
                    hasFinishedPlaying = true
                }
            }
        }
        lastPlay = settings.play
        lastLoop = settings.loop
        lastReset = settings.reset
    }

    /// `std::max(0., std::fmod(time, duration))`, whose NaN (a duration of 0) is 0.
    static func wrapped(_ time: Double, _ duration: Double) -> Double {
        let remainder = fmod(time, duration)
        return remainder > 0 ? remainder : 0
    }
}

/// The players of a running prototype's Sound Players, one per patch and loop row, as
/// Origami's ISoundManager keeps them: made when a row first names a sound the host has,
/// made again when it names another, and let go of when a frame no longer asks for it.
/// Only the document's sounds play (and sounds generated under a name the host can look
/// up); a name neither holds has no player, as Origami gives a missing resource none.
public final class SoundPlayers {
    /// At most this many play at once; a row past them has no player until one goes.
    public static let limit = 8
    private var channels: [OrigamiSoundPlayer: SoundChannel] = [:]
    private let makeVoice: (_ name: String, _ data: Data) -> SoundVoice

    public init() {
        makeVoice = { name, data in AudioEngineVoice(name: name, data: data) }
    }

    init(makeVoice: @escaping (_ name: String, _ data: Data) -> SoundVoice) {
        self.makeVoice = makeVoice
    }

    /// How many players there are.
    public var count: Int { channels.count }

    /// Follows one frame's Sound Players and returns what each player reports
    /// (`ISoundManager::processSoundSettings`). A row a frame repeats (a copy of a body that
    /// runs per copy) is played once, as the first. Players this frame no longer asks for,
    /// or asks to play another sound, stop before any new one is made.
    public func sync(_ playback: [SoundPlayback], sound: (String) -> Data?) -> [OrigamiSoundPlayer: SoundStatus] {
        guard !playback.isEmpty || !channels.isEmpty else { return [:] }
        var asked: [OrigamiSoundPlayer: String] = [:]
        for settings in playback where asked[settings.player] == nil {
            asked[settings.player] = settings.sound
        }
        for (player, channel) in channels {
            // Replacing an asset can keep its name. Unchanged Data shares its storage.
            if asked[player] == channel.sound, sound(channel.sound) == channel.data { continue }
            channel.voice.stop()
            channels[player] = nil
        }
        var status: [OrigamiSoundPlayer: SoundStatus] = [:]
        for settings in playback where asked.removeValue(forKey: settings.player) != nil {
            let channel: SoundChannel
            if let existing = channels[settings.player] {
                channel = existing
            } else {
                guard !settings.sound.isEmpty, channels.count < Self.limit, let data = sound(settings.sound) else { continue }
                channel = SoundChannel(sound: settings.sound, data: data, voice: makeVoice(settings.sound, data))
                channels[settings.player] = channel
            }
            channel.update(settings)
            status[settings.player] = channel.status
        }
        return status
    }

    /// Lets go of every player: the prototype started over, went off screen or may no
    /// longer play sound.
    public func stop() {
        for channel in channels.values { channel.voice.stop() }
        channels.removeAll()
    }
}

/// DRAudioPlayer.mm's graph: the whole sound read into a buffer (so it can loop), played
/// through a time-pitch unit for Rate and Pitch, with Pan on the player and Volume on the
/// engine's main mixer: [ SOUND ] -> [ PITCH/RATE ] -> [ OUTPUT ].
final class AudioEngineVoice: SoundVoice {
    /// The most a sound may take decoded, in bytes; a longer one is not played.
    static let maximumBytes: Int64 = 32 << 20
    private var buffer: AVAudioPCMBuffer?
    private var engine: AVAudioEngine?
    private var player = AVAudioPlayerNode()
    private var timePitch = AVAudioUnitTimePitch()
    private var observer: NSObjectProtocol?
    var onConfigurationChange: (() -> Void)?
    private(set) var duration = 0.0

    /// Reads the sound once: its bytes go to a temporary file, which `AVAudioFile` needs
    /// and which is deleted as soon as it is read, so nothing is kept on disk.
    init(name: String, data: Data) {
        guard Int64(data.count) <= Self.maximumBytes else { return }
        let suffix = (name as NSString).pathExtension.filter { $0.isLetter || $0.isNumber }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("Tango sound \(UUID().uuidString)" + (suffix.isEmpty ? "" : ".\(suffix)"))
        defer { try? FileManager.default.removeItem(at: file) }
        guard (try? data.write(to: file)) != nil, let audio = try? AVAudioFile(forReading: file) else { return }
        let format = audio.processingFormat
        // Bounded before it is allocated: the processing format is 32-bit float per channel.
        let frames = audio.length
        guard frames > 0, format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0,
              frames <= Self.maximumBytes / (4 * Int64(format.channelCount)),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        audio.framePosition = 0
        guard (try? audio.read(into: buffer)) != nil else { return }
        self.buffer = buffer
        duration = Double(frames) / format.sampleRate
    }

    isolated deinit {
        stop()
    }

    var isLoaded: Bool { buffer != nil }
    var isPlaying: Bool { engine != nil && player.isPlaying }

    var playerTime: Double {
        guard engine != nil, let nodeTime = player.lastRenderTime, nodeTime.isHostTimeValid || nodeTime.isSampleTimeValid,
              let time = player.playerTime(forNodeTime: nodeTime), time.sampleRate > 0 else { return 0 }
        let seconds = Double(time.sampleTime) / time.sampleRate
        // It can be slightly negative.
        return seconds.isFinite ? max(0, seconds) : 0
    }

    func configure() {
        guard let buffer else { return }
        // Disconnected and detached rather than made again, as Origami does.
        let engine: AVAudioEngine
        if let existing = self.engine {
            engine = existing
            player.pause()
            engine.disconnectNodeOutput(player)
            engine.disconnectNodeOutput(timePitch)
            engine.detach(player)
            engine.detach(timePitch)
            engine.reset()
        } else {
            engine = AVAudioEngine()
            self.engine = engine
        }
        player = AVAudioPlayerNode()
        engine.attach(player)
        timePitch = AVAudioUnitTimePitch()
        engine.attach(timePitch)
        do {
            try engine.connectNode(player, to: timePitch, format: buffer.format)
            try engine.connectNode(timePitch, to: engine.mainMixerNode, format: buffer.format)
        } catch {
            stop()
            return
        }
        player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        engine.prepare()
        player.prepare(withFrameCount: buffer.frameLength)
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let observer = self.observer { NotificationCenter.default.removeObserver(observer) }
                self.observer = nil
                self.onConfigurationChange?()
            }
        }
    }

    func schedule(loops: Bool, interrupts: Bool, completion: (@MainActor @Sendable () -> Void)?) {
        guard engine != nil, let buffer else { return }
        var options: AVAudioPlayerNodeBufferOptions = []
        if interrupts { options.insert(.interrupts) }
        if loops { options.insert(.loops) }
        guard let completion else {
            player.scheduleBuffer(buffer, at: nil, options: options, completionHandler: nil)
            return
        }
        // Called on the audio thread: the player hears it on the main actor.
        player.scheduleBuffer(buffer, at: nil, options: options) { @Sendable in
            Task { @MainActor in completion() }
        }
    }

    func play() {
        guard let engine else { return }
        do {
            if !engine.isRunning { try engine.start() }
            try player.playAudio()
        } catch {
            stop()
        }
    }

    func pause() {
        guard engine != nil else { return }
        player.pause()
    }

    /// Origami hands Settings to the audio units unchecked; a value that is not a finite
    /// 32-bit number is not handed on, and the last one stays.
    func apply(volume: Double, pan: Double, pitch: Double, rate: Double) {
        guard let engine else { return }
        func finite(_ value: Double) -> Float? {
            let float = Float(value)
            return float.isFinite ? float : nil
        }
        if let volume = finite(volume) { engine.mainMixerNode.outputVolume = volume }
        if let pan = finite(pan) { player.pan = pan }
        if let pitch = finite(pitch) { timePitch.pitch = pitch }
        if let rate = finite(rate) { timePitch.rate = rate }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        onConfigurationChange = nil
        guard let engine else { return }
        player.stop()
        engine.stop()
        self.engine = nil
    }
}
