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
    /// Starts measuring what the voice plays (DRAudioPlayer.mm's tap on the main mixer);
    /// nothing while it already does, or with no graph or output.
    func startMetering()
    /// Removes the tap and lets go of the analysis and its last reading.
    func stopMetering()
    /// The last measured buffer's levels and spectrum; nil while not metering and before
    /// the first buffer after metering started.
    var metering: AudioMeteringInfo? { get }
    /// Lets go of the graph for good.
    func stop()
}

/// One Sound Player row's player: DRAudioPlayer.mm's `_updateAudioEngineWithSoundSettings`
/// step for step, over a `SoundVoice`, metering included: the voice measures only while it
/// plays and an Audio Metering patch asks for the row, and a pause, a rewind or a new graph
/// stops it (`_pause`, `_reset`, `_setEnableMetering:NO`). Unlike DRAudioPlayer, whose
/// setter skips removing the tap when its flag is already off, no longer asking always
/// removes it, so nothing is analysed for a patch that stopped reading.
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
    /// `_audioMeteringInfo`: this frame's reading, nil when the row is not measured.
    private(set) var metering: AudioMeteringInfo?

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
        SoundStatus(currentTime: currentTime, duration: voice.duration, playing: voice.isPlaying, metering: metering)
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
        voice.stopMetering()
        voice.configure()
    }

    /// `_pause`: a paused player is not measured.
    private func pause() {
        voice.pause()
        voice.stopMetering()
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
        if pausing { pause() }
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
    /// play sound has no channels at all (`ISoundManager::processResponse`). `metered` is
    /// `needsAudioMetering`: an Audio Metering patch read this row last frame.
    func update(_ settings: SoundPlayback, metered: Bool) {
        // A player that could not read its sound does nothing.
        guard voice.isLoaded else { return }
        if !voice.isPlaying, settings.play, lastLoop || !hasFinishedPlaying {
            voice.play()
        }
        // `_setEnableMetering:(needsAudioMetering && play)`: only off acts here; the tap
        // goes on below, once the player plays.
        if !(metered && settings.play) { voice.stopMetering() }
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
            pause()
        }

        // A playing row that is asked for is measured; its reading is whatever the last
        // analysed buffer held, none before the first.
        if voice.isPlaying, metered {
            voice.startMetering()
            metering = voice.metering
        } else {
            metering = nil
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
/// Raw Data rows play what their graph hands them (`StreamChannel`), kept by row in the
/// same way (DRViewRenderer.mm, `_streamPlayers`); they share the limit.
public final class SoundPlayers {
    /// At most this many play at once; a row past them has no player until one goes.
    public static let limit = 8
    private var channels: [OrigamiSoundPlayer: SoundChannel] = [:]
    private var streams: [OrigamiSoundPlayer: StreamChannel] = [:]
    private let makeVoice: (_ name: String, _ data: Data) -> SoundVoice
    private let makeStreamVoice: (AVAudioFormat) -> StreamVoice

    public init() {
        makeVoice = { name, data in AudioEngineVoice(name: name, data: data) }
        makeStreamVoice = { AudioEngineVoice(stream: $0) }
    }

    init(
        makeVoice: @escaping (_ name: String, _ data: Data) -> SoundVoice,
        makeStreamVoice: @escaping (AVAudioFormat) -> StreamVoice = { AudioEngineVoice(stream: $0) }
    ) {
        self.makeVoice = makeVoice
        self.makeStreamVoice = makeStreamVoice
    }

    /// How many players there are.
    public var count: Int { channels.count + streams.count }

    /// Follows one frame's Sound Players and returns what each player reports
    /// (`ISoundManager::processSoundSettings`). A row a frame repeats (a copy of a body that
    /// runs per copy) is played once, as the first. Players this frame no longer asks for,
    /// or asks to play another sound, stop before any new one is made.
    /// `metered` is the rows an Audio Metering patch read (`Runtime.soundMeteringRequests`);
    /// only those are measured.
    public func sync(
        _ playback: [SoundPlayback], metered: Set<OrigamiSoundPlayer> = [], sound: (String) -> Data?
    ) -> [OrigamiSoundPlayer: SoundStatus] {
        guard !playback.isEmpty || count > 0 else { return [:] }
        var asked: [OrigamiSoundPlayer: SoundPlayback] = [:]
        for settings in playback where asked[settings.player] == nil {
            asked[settings.player] = settings
        }
        for (player, channel) in channels {
            // Replacing an asset can keep its name. Unchanged Data shares its storage.
            if let settings = asked[player], settings.stream == nil, settings.sound == channel.sound,
               sound(channel.sound) == channel.data { continue }
            channel.voice.stop()
            channels[player] = nil
        }
        for (player, channel) in streams where asked[player]?.stream == nil {
            channel.stop()
            streams[player] = nil
        }
        var status: [OrigamiSoundPlayer: SoundStatus] = [:]
        for settings in playback where asked.removeValue(forKey: settings.player) != nil {
            if let stream = settings.stream {
                let channel: StreamChannel
                if let existing = streams[settings.player] {
                    channel = existing
                } else {
                    // A row is given a player once it has something to play; before that
                    // Origami's has no graph and does nothing (DRStreamAudioPlayer.mm).
                    guard settings.play, !stream.data.isEmpty, count < Self.limit else { continue }
                    channel = StreamChannel(makeVoice: makeStreamVoice)
                }
                channel.update(settings, metered: metered.contains(settings.player))
                // Bytes it could not play (an unknown format) leave it without a graph.
                guard channel.hasVoice else { continue }
                streams[settings.player] = channel
                status[settings.player] = channel.status
                continue
            }
            let channel: SoundChannel
            if let existing = channels[settings.player] {
                channel = existing
            } else {
                guard !settings.sound.isEmpty, count < Self.limit, let data = sound(settings.sound) else { continue }
                channel = SoundChannel(sound: settings.sound, data: data, voice: makeVoice(settings.sound, data))
                channels[settings.player] = channel
            }
            channel.update(settings, metered: metered.contains(settings.player))
            status[settings.player] = channel.status
        }
        return status
    }

    /// Lets go of every player: the prototype started over, went off screen or may no
    /// longer play sound.
    public func stop() {
        for channel in channels.values { channel.voice.stop() }
        channels.removeAll()
        for channel in streams.values { channel.stop() }
        streams.removeAll()
    }
}

/// DRAudioPlayer.mm's graph: the whole sound read into a buffer (so it can loop), played
/// through a time-pitch unit for Rate and Pitch, with Pan on the player and Volume on the
/// engine's main mixer: [ SOUND ] -> [ PITCH/RATE ] -> [ OUTPUT ]. A stream voice
/// (DRStreamAudioPlayer.mm) has the same graph in its stream's format and plays the
/// buffers it is handed, in order, instead of one sound.
final class AudioEngineVoice: SoundVoice, StreamVoice {
    /// The most a sound may take decoded, in bytes; a longer one is not played.
    static let maximumBytes: Int64 = 32 << 20
    private var buffer: AVAudioPCMBuffer?
    private var streamFormat: AVAudioFormat?
    private var engine: AVAudioEngine?
    private var player = AVAudioPlayerNode()
    private var timePitch = AVAudioUnitTimePitch()
    private var observer: NSObjectProtocol?
    /// The analysis behind the main mixer's tap, only while one is installed.
    private var meter: SoundMeter?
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

    /// A voice for a stream in `format`, with nothing to play until buffers are enqueued.
    init(stream format: AVAudioFormat) {
        streamFormat = format
    }

    isolated deinit {
        stop()
    }

    var isLoaded: Bool { buffer != nil || streamFormat != nil }
    var isPlaying: Bool { engine != nil && player.isPlaying }

    var playerTime: Double {
        guard engine != nil, let nodeTime = player.lastRenderTime, nodeTime.isHostTimeValid || nodeTime.isSampleTimeValid,
              let time = player.playerTime(forNodeTime: nodeTime), time.sampleRate > 0 else { return 0 }
        let seconds = Double(time.sampleTime) / time.sampleRate
        // It can be slightly negative.
        return seconds.isFinite ? max(0, seconds) : 0
    }

    func configure() {
        guard let format = buffer?.format ?? streamFormat else { return }
        // Disconnected and detached rather than made again, as Origami does.
        let engine: AVAudioEngine
        if let existing = self.engine {
            engine = existing
            stopMetering()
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
            try engine.connectNode(player, to: timePitch, format: format)
            try engine.connectNode(timePitch, to: engine.mainMixerNode, format: format)
        } catch {
            stop()
            return
        }
        if let buffer {
            player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        }
        engine.prepare()
        if let buffer { player.prepare(withFrameCount: buffer.frameLength) }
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

    /// Queues one of a stream's buffers after those already queued (`_scheduleBuffer`).
    /// False when there is no graph to queue it on; the completion then never comes.
    func enqueue(_ chunk: AVAudioPCMBuffer, completion: @escaping @MainActor @Sendable () -> Void) -> Bool {
        guard engine != nil, streamFormat != nil else { return false }
        // Called on the audio thread, once the buffer was played or the player stopped.
        player.scheduleBuffer(chunk, at: nil, options: []) { @Sendable in
            Task { @MainActor in completion() }
        }
        return true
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

    var metering: AudioMeteringInfo? { meter?.reading }

    /// A tap on the main mixer's output, which carries Volume, as DRAudioPlayer.mm's. Its
    /// buffers arrive on the tap's own thread, where `SoundMeter` analyses them.
    func startMetering() {
        guard meter == nil, let engine else { return }
        let mixer = engine.mainMixerNode
        let format = mixer.outputFormat(forBus: 0)
        // No output device (a format with no rate or channels) has nothing to measure.
        guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0,
              let meter = SoundMeter() else { return }
        do {
            try mixer.installAudioTap(onBus: 0, bufferSize: SoundMeter.tapFrames, format: format) { buffer, _ in
                meter.analyze(buffer)
            }
            self.meter = meter
        } catch {
            return
        }
    }

    func stopMetering() {
        guard meter != nil else { return }
        engine?.mainMixerNode.removeTap(onBus: 0)
        meter = nil
    }

    func stop() {
        stopMetering()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        onConfigurationChange = nil
        guard let engine else { return }
        player.stop()
        engine.stop()
        self.engine = nil
    }
}
