import PaperModel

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

    public init(
        player: OrigamiSoundPlayer, sound: String, play: Bool = false, reset: Bool = false, loop: Bool = false,
        volume: Double = 1, rate: Double = 1, pitch: Double = 1, pan: Double = 0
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
    }
}

/// What a host's player last reported for one Sound Player row: Origami's timed asset info
/// (`DeviceClient::soundManagerDidUpdateSoundPlayer`), plus whether it is playing, which
/// only decides whether the patch asks for the next frame.
public struct SoundStatus: Sendable, Equatable {
    public var currentTime: Double
    public var duration: Double
    public var playing: Bool

    public init(currentTime: Double, duration: Double, playing: Bool) {
        self.currentTime = currentTime
        self.duration = duration
        self.playing = playing
    }
}

/// Origami's Sound Player (builtin 7102, SOUND variant) and the Sound Player Settings
/// component (origami.SoundPlayerSettings).
public enum OrigamiSoundPlayback {
    public static let kind = "origamiSoundPlayer"
    public static let settingsKind = "origamiSoundPlayerSettings"

    /// One frame of a Sound Player: each row's Current Time and Duration, what each row asks
    /// of its player, and whether a player is still playing.
    public struct Frame: Sendable, Equatable {
        public var rows: [[Value]]
        public var playback: [SoundPlayback]
        public var wantsNextFrame: Bool
    }

    /// Runs a Sound Player over its whole loop. Origami evaluates it every frame
    /// (`PATCH_PROTOTYPE_ALWAYS_NEEDS_EVALUATE`): Current Time and Duration are read back
    /// from the player as it last reported (`ctx.timedAsset`), 0 while it has none.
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
            if case let .object(settings) = input(4) {
                if let rate = settings["Rate"] { playback.rate = OrigamiJSON.number(rate) }
                if let pitch = settings["Pitch"] { playback.pitch = OrigamiJSON.number(pitch) }
                if let volume = settings["Volume"] { playback.volume = OrigamiJSON.number(volume) }
                if let pan = settings["Pan"] { playback.pan = OrigamiJSON.number(pan) }
            }
            frame.playback.append(playback)
            let reported = status[player]
            frame.rows.append([.number(reported?.currentTime ?? 0), .number(reported?.duration ?? 0)])
            if reported?.playing == true { frame.wantsNextFrame = true }
        }
        return frame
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
                      PortSpec("duration", "Duration", .number, .number(0))]
        ).wholeLoop { ctx in
            guard let node = ctx.node else { return }
            ctx.outputs = OrigamiSoundPlayback.evaluate(ctx.inputs, node: node, status: [:]).rows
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
