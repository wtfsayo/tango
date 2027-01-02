import Foundation
import PaperModel

/// Origami's `AudioStreamingFormat` (foundation/audio_streaming_info.h) as the Raw Data Sound
/// Player reads it from the first value of its Format loop: the object's `sampleType`
/// (`asString`), `channels` (`asInteger`) and `sampleRate` (`asFloat`), with "", 0 and 0 for
/// a missing key or a Format that is not an object (SoundPlayerPatch.cpp). Nothing is checked
/// here; a host plays only a format it can make (`StreamChannel` in PaperHost).
public struct SoundStreamFormat: Sendable, Hashable {
    /// "Float32", "Float64", "Int16" or "Int32" (AVAudioPCMBuffer+Convert.mm); anything else
    /// plays nothing.
    public var sampleType: String
    public var channels: Int
    public var sampleRate: Double

    public init(sampleType: String = "", channels: Int = 0, sampleRate: Double = 0) {
        self.sampleType = sampleType
        self.channels = channels
        self.sampleRate = sampleRate
    }
}

/// What a Raw Data row hands its player this frame (`SoundPlaybackType::RAW_DATA`): the format
/// and the bytes to queue, which are the Raw Data loop's values joined in order on a frame the
/// Raw Data changed (`isDirtyAtLoopIndex(AudioRawData, 0)`), and none on any other.
public struct SoundStream: Sendable, Equatable {
    public var format: SoundStreamFormat
    public var data: Data

    public init(format: SoundStreamFormat, data: Data = Data()) {
        self.format = format
        self.data = data
    }
}

/// What one Sound Player row asks its player this frame: Origami's `SoundSettings` for a
/// SOUND resource (SoundPlayerPatch.cpp, `evaluateType<Type::SOUND>`). The runtime gathers
/// every row's each frame (`Runtime.soundPlayback`) and the host's players follow them
/// (`SoundPlayers` in PaperHost), as Origami's renderer does with `addPlayingSoundSettings`.
/// A row that is missing from a frame has no player: it left the loop, or its patch went.
public struct SoundPlayback: Sendable, Equatable {
    /// The patch and loop row, Origami's `playerPath`.
    public let player: OrigamiSoundPlayer
    /// The document sound the row names; empty for none. The host plays only sounds the
    /// document holds (or generated under a name it can look up); any other plays nothing.
    public var sound: String
    /// On plays and off pauses. The player acts on its edges (DRAudioPlayer.mm).
    public var play: Bool
    /// Reset arrived this frame (`isDirtyAtLoopIndex(Reset) && value`).
    public var reset: Bool
    public var loop: Bool
    /// Settings' keys, as `Unstructured::asFloat` reads them; missing keys keep Volume 1,
    /// Rate 1, Pitch 1 and Pan 0. No range is enforced, as in Origami.
    public var volume: Double
    public var rate: Double
    public var pitch: Double
    public var pan: Double
    /// The Raw Data variant's stream; nil for a row that plays a document sound. A stream
    /// row has no sound, Reset or Loop.
    public var stream: SoundStream?

    public init(
        player: OrigamiSoundPlayer, sound: String, play: Bool = false, reset: Bool = false, loop: Bool = false,
        volume: Double = 1, rate: Double = 1, pitch: Double = 1, pan: Double = 0, stream: SoundStream? = nil
    ) {
        self.player = player
        self.sound = sound
        self.play = play
        self.reset = reset
        self.loop = loop
        self.volume = volume
        self.rate = rate
        self.pitch = pitch
        self.pan = pan
        self.stream = stream
    }
}

/// What a host's player last reported for one Sound Player row: Origami's timed asset info
/// (`DeviceClient::soundManagerDidUpdateSoundPlayer`), plus whether it is playing, which
/// only decides whether the patch asks for the next frame, and its audio metering
/// (`ISoundPlayer::audioMeteringInfo`), which a host measures only for a row an Audio
/// Metering patch asked for (`Runtime.soundMeteringRequests`) while it plays.
public struct SoundStatus: Sendable, Equatable {
    public var currentTime: Double
    public var duration: Double
    public var playing: Bool
    public var metering: AudioMeteringInfo?

    public init(currentTime: Double, duration: Double, playing: Bool, metering: AudioMeteringInfo? = nil) {
        self.currentTime = currentTime
        self.duration = duration
        self.playing = playing
        self.metering = metering
    }
}

/// Origami's Sound Player (builtin 7102, SOUND variant) and the Sound Player Settings
/// component (origami.SoundPlayerSettings).
public enum OrigamiSoundPlayback {
    public static let kind = "origamiSoundPlayer"
    public static let settingsKind = "origamiSoundPlayerSettings"
    /// The RAW_DATA variant of builtin 7102 (SoundPlayerPatch.h, `isStreamingVariant`).
    public static let rawDataKind = "origamiSoundPlayerRawData"

    /// One frame of a Sound Player: each row's Current Time, Duration and Metering, what each row asks
    /// of its player, and whether a player is still playing.
    public struct Frame: Sendable, Equatable {
        public var rows: [[Value]]
        public var playback: [SoundPlayback]
        public var wantsNextFrame: Bool
    }

    /// Runs a Sound Player over its whole loop. Origami evaluates it every frame
    /// (`PATCH_PROTOTYPE_ALWAYS_NEEDS_EVALUATE`): Current Time and Duration are read back
    /// from the player as it last reported (`ctx.timedAsset`), 0 while it has none; Metering
    /// names the row's own player (`OrigamiSoundMetering`), as Origami's is its PatchIndexPath.
    /// Inputs: Sound, Play, Reset, Loop, Settings.
    public static func evaluate(_ inputs: [[Value]], node: NodeID, status: [OrigamiSoundPlayer: SoundStatus]) -> Frame {
        let count = inputs.count < 5 || inputs.contains(where: \.isEmpty) ? 0 : inputs.map(\.count).max() ?? 1
        var frame = Frame(rows: [], playback: [], wantsNextFrame: false)
        frame.rows.reserveCapacity(count)
        frame.playback.reserveCapacity(count)
        for row in 0..<count {
            func input(_ index: Int) -> Value { inputs[index][row % inputs[index].count] }
            let player = OrigamiSoundPlayer(node: node, row: row)
            var playback = SoundPlayback(player: player, sound: sound(input(0)), play: input(1).boolValue,
                                         reset: input(2).pulseValue, loop: input(3).boolValue)
            read(settings: input(4), into: &playback)
            frame.playback.append(playback)
            let reported = status[player]
            frame.rows.append([.number(reported?.currentTime ?? 0), .number(reported?.duration ?? 0),
                               .text(OrigamiSoundMetering.reference(player))])
            if reported?.playing == true { frame.wantsNextFrame = true }
        }
        return frame
    }

    /// Runs the Raw Data variant over its whole loop (`evaluateType<Type::RAW_DATA>`).
    /// Inputs: Raw Data, Format, Play, Settings. Raw Data and Format pass through
    /// (`PortLoopBehavior::InputPassthrough`), so Play and Settings set the rows; every row
    /// is a player of its own and is handed the same stream: the whole Raw Data loop joined,
    /// on a frame it changed (`fresh`), and the first Format. Its only output is Metering.
    /// Nothing is reported back, so it asks for no frames of its own.
    public static func evaluateStream(_ inputs: [[Value]], node: NodeID, fresh: Bool) -> Frame {
        var frame = Frame(rows: [], playback: [], wantsNextFrame: false)
        guard inputs.count >= 4 else { return frame }
        let plays = inputs[2], settings = inputs[3]
        let count = plays.isEmpty || settings.isEmpty ? 0 : max(plays.count, settings.count)
        guard count > 0 else { return frame }
        let format = streamFormat(inputs[1].first ?? OrigamiJSON.undefined)
        // The bytes are read only when a row will queue them: a player takes a stream only
        // while Play is on (DRStreamAudioPlayer.mm, `updateSoundSettings`).
        let taken = fresh && (0..<count).contains { plays[$0 % plays.count].boolValue }
        let stream = SoundStream(format: format, data: taken ? streamBytes(inputs[0]) : Data())
        frame.rows.reserveCapacity(count)
        frame.playback.reserveCapacity(count)
        for row in 0..<count {
            let player = OrigamiSoundPlayer(node: node, row: row)
            var playback = SoundPlayback(player: player, sound: "", play: plays[row % plays.count].boolValue, stream: stream)
            read(settings: settings[row % settings.count], into: &playback)
            frame.playback.append(playback)
            frame.rows.append([.text(OrigamiSoundMetering.reference(player))])
        }
        return frame
    }

    /// Settings' keys, as `Unstructured::asFloat` reads them; a missing key keeps its default.
    private static func read(settings value: Value, into playback: inout SoundPlayback) {
        guard case let .object(settings) = value else { return }
        if let rate = settings["Rate"] { playback.rate = OrigamiJSON.number(rate) }
        if let pitch = settings["Pitch"] { playback.pitch = OrigamiJSON.number(pitch) }
        if let volume = settings["Volume"] { playback.volume = OrigamiJSON.number(volume) }
        if let pan = settings["Pan"] { playback.pan = OrigamiJSON.number(pan) }
    }

    /// `AudioStreamingFormat` from Format's first value (`asUnstructuredRefOrCopy().asMap()`).
    static func streamFormat(_ value: Value) -> SoundStreamFormat {
        let fields = OrigamiJSON.object(value)
        var format = SoundStreamFormat()
        if let type = fields["sampleType"] { format.sampleType = OrigamiJSON.text(type) }
        if let channels = fields["channels"] {
            // `AsIntegerVisitor`: text through `stringToInteger`, a number truncated.
            if case let .text(text) = channels {
                format.channels = OrigamiJSON.integer(OrigamiJSON.parseFloat(text))
            } else {
                format.channels = OrigamiJSON.number(channels).rounded(.towardZero).whole
            }
        }
        if let rate = fields["sampleRate"] { format.sampleRate = OrigamiJSON.number(rate) }
        return format
    }

    /// The Raw Data loop's bytes joined in order (`RawData::appendWithMove`). Raw Data is
    /// Base64 text on a Tango cable: a value that is not valid Base64 adds nothing. The whole
    /// is held to `OrigamiBase64Type.byteLimit`, as every Raw Data value is; a loop that
    /// joins to more hands on nothing that frame rather than a cut-off stream.
    static func streamBytes(_ loop: [Value]) -> Data {
        var data = Data()
        var room = OrigamiBase64Type.byteLimit
        for case let .text(text) in loop where !text.isEmpty {
            guard let bytes = OrigamiBase64Type.raw.decodedBytes(text) else { continue }
            guard bytes.count <= room else { return Data() }
            room -= bytes.count
            data.append(bytes)
        }
        return data
    }

    /// A Sound value is the name of a document sound. Anything else is the empty sound,
    /// as the Sound patch makes of a value that is not media.
    static func sound(_ value: Value) -> String {
        if case let .text(name) = value { return name }
        return ""
    }

    /// Sound Player Settings' inputs in Origami's order, with the bounds their TypeInfo
    /// holds (components.json); Origami casts a value to them on its way into the body.
    static let settings: [(key: String, id: String, bounds: ClosedRange<Double>, standard: Double)] = [
        ("Volume", "volume", 0...1, 1),
        ("Rate", "rate", 0.03125...32, 1),
        ("Pitch", "pitch", -2400...2400, 1),
        ("Pan", "pan", -1...1, 0),
    ]
}

extension StandardPatches {
    static let origamiSoundPlayers: [PatchDefinition] = [
        // The runtime runs it every frame (`OrigamiSoundPlayback.evaluate`) and hands its
        // rows to the host; evaluated on its own it reports no player.
        PatchDefinition(kind: OrigamiSoundPlayback.kind, name: "Sound Player", category: .device,
            summary: "Plays, pauses, loops and rewinds one of the document's sounds, and reports where it is.",
            inputs: [PortSpec("sound", "Sound", .text, .text("")), PortSpec("play", "Play", .bool, .bool(false)),
                     PortSpec("reset", "Reset", .pulse), PortSpec("loop", "Loop", .bool, .bool(false)),
                     PortSpec("settings", "Settings", .json, OrigamiJSON.undefined)],
            outputs: [PortSpec("currentTime", "Current Time", .number, .number(0)),
                      PortSpec("duration", "Duration", .number, .number(0)),
                      PortSpec("metering", "Metering", .text, .text(""))]
        ).wholeLoop { ctx in
            guard let node = ctx.node else { return }
            ctx.outputs = OrigamiSoundPlayback.evaluate(ctx.inputs, node: node, status: [:]).rows
        },
        // The Raw Data variant. The runtime runs it every frame (`OrigamiSoundPlayback.evaluateStream`)
        // and hands its rows to the host; evaluated on its own it queues nothing.
        PatchDefinition(kind: OrigamiSoundPlayback.rawDataKind, name: "Sound Player Raw Data", category: .device,
            summary: "Plays raw audio samples, written as Base64, in the order they arrive while Play is on.",
            inputs: [PortSpec("rawData", "Raw Data", .text, .text("")),
                     PortSpec("format", "Format", .json, OrigamiJSON.undefined),
                     PortSpec("play", "Play", .bool, .bool(false)),
                     PortSpec("settings", "Settings", .json, OrigamiJSON.undefined)],
            outputs: [PortSpec("metering", "Metering", .text, .text(""))]
        ).wholeLoop { ctx in
            guard let node = ctx.node else { return }
            ctx.outputs = OrigamiSoundPlayback.evaluateStream(ctx.inputs, node: node, fresh: false).rows
        },
        PatchDefinition(kind: OrigamiSoundPlayback.settingsKind, name: "Sound Player Settings", category: .device,
            summary: "Bundles volume, rate, pitch and pan into the Settings a Sound Player reads.",
            inputs: OrigamiSoundPlayback.settings.map { PortSpec($0.id, $0.key, .number, .number($0.standard)) },
            outputs: [PortSpec("settings", "Settings", .json)]
        ) { ctx in
            var object: [String: Value] = [:]
            for (index, setting) in OrigamiSoundPlayback.settings.enumerated() {
                object[setting.key] = .number(ctx.number(index).clampedFinite(setting.bounds))
            }
            ctx.outputs[0] = .object(object)
        },
    ]
}
