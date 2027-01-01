import PaperModel

/// One of Origami's Sound Players: a patch and, for a loop, its row. Each plays on its own,
/// as Origami keys its players by patch index path (ISoundManager.cpp).
public struct OrigamiSoundPlayer: Sendable, Hashable {
    public let node: NodeID
    public let row: Int

    public init(node: NodeID, row: Int) {
        self.node = node
        self.row = row
    }
}

/// What the stock Sound Kit's Sound Player asks one player to do, as DRAudioPlayer.mm
/// does it. Only document sounds are named; the player looks each one up in the
/// document's assets.
public enum OrigamiSound: Sendable, Equatable {
    /// Plays the sound from its start: Play rose, or Reset pulsed while Play held.
    case play(name: String, volume: Double)
    /// Play fell: the sound stops where it is.
    case pause
    /// The Volume of a sound that holds Play changed.
    case volume(Double)
    /// The player is gone: its sound changed or emptied, its row left the loop, or the
    /// patch was deleted or started over.
    case stop
}

/// The imported stock Sound Kit (origami.SoundKit.diamond).
public enum OrigamiSoundKit {
    public static let kind = "origamiSoundKit"
    /// Its Delay's Duration with Style 2 (Decreasing): Play holds for 4 seconds after
    /// each pulse, and a rise passes at once.
    public static let hold = 4.0
    public static let delayStyle = 2.0
}

/// What one Sound Kit remembers: per loop row, its Delay and its player.
struct OrigamiSoundKitState: Sendable {
    struct Row: Sendable {
        /// The player's sound; empty when there is none (ISoundManager removes it).
        var sound = ""
        /// DRAudioPlayer's `_lastPlay` and `_lastReset`.
        var lastPlay = false
        var lastReset = false
        /// The volume the player was last given.
        var volume = 0.0
        /// The Delay's last input and output, and when its fall to 0 was queued.
        var delayInput: Double?
        var held = 0.0
        var fallQueued: Double?
    }

    var rows: [Row] = []

    /// Stops every player this patch still has.
    func stopping(_ node: NodeID) -> [DeviceEffect] {
        rows.indices.compactMap { row in
            rows[row].sound.isEmpty ? nil : .origamiSound(OrigamiSoundPlayer(node: node, row: row), .stop)
        }
    }
}

extension StandardPatches {
    static let origamiSounds: [PatchDefinition] = [
        PatchDefinition(kind: OrigamiSoundKit.kind, name: "Sound Kit", category: .device,
            summary: "Plays one of the interface sounds an imported Origami Sound Kit carries.",
            inputs: [PortSpec("sound", "Sound", .number), PortSpec("play", "Play", .pulse),
                     PortSpec("volume", "Volume", .number, .number(0.05)), PortSpec("sounds", "Sounds", .array)]
        ).wholeLoop { ctx in
            guard let node = ctx.node else { return }
            var state = ctx.state(as: OrigamiSoundKitState.self) ?? OrigamiSoundKitState()
            // The Option Picker's sound inputs, in order. A missing one is an empty sound.
            let choices = ctx.first(3)?.arrayValue ?? []
            let loops = ctx.inputs.prefix(3)
            let count = loops.contains(where: \.isEmpty) ? 0 : loops.map(\.count).max() ?? 1
            for row in count..<max(count, state.rows.count) where !state.rows[row].sound.isEmpty {
                ctx.effects.append(.origamiSound(OrigamiSoundPlayer(node: node, row: row), .stop))
            }
            state.rows.removeLast(max(0, state.rows.count - count))
            while state.rows.count < count { state.rows.append(OrigamiSoundKitState.Row()) }
            var waiting = false
            for row in 0..<count {
                func input(_ index: Int) -> Value { loops[index][row % loops[index].count] }
                let player = OrigamiSoundPlayer(node: node, row: row)
                var current = state.rows[row]
                // Option Picker: an INTEGER option, held to its inputs.
                let option = OrigamiAnimation.integer(input(0).numberValue)
                let sound = choices.isEmpty ? "" : choices[min(max(option, 0), choices.count - 1)].textValue
                // Play feeds Reset directly and Play through the Delay, whose rise passes at once.
                let pulse = input(1).pulseValue
                let value = pulse ? 1.0 : 0.0
                if current.delayInput.map({ $0 != value }) ?? true {
                    current.delayInput = value
                    if value < current.held {
                        current.fallQueued = ctx.time
                    } else {
                        current.fallQueued = nil
                        current.held = value
                    }
                }
                if let queued = current.fallQueued, queued + OrigamiSoundKit.hold <= ctx.time {
                    current.held = 0
                    current.fallQueued = nil
                }
                waiting = waiting || current.fallQueued != nil
                // The published Volume is bounded 0–1, and Origami casts a value to those
                // bounds on its way into the body (CopyPortValueUtils.cpp).
                let volume = input(2).numberValue.clampedFinite(0...1)
                // Another sound is another player, which starts with Play low.
                if sound != current.sound {
                    if !current.sound.isEmpty { ctx.effects.append(.origamiSound(player, .stop)) }
                    current.sound = sound
                    current.lastPlay = false
                    current.lastReset = false
                }
                let play = current.held != 0
                if !sound.isEmpty {
                    let resetRising = !current.lastReset && pulse
                    let playRising = !current.lastPlay && play
                    let playFalling = current.lastPlay && !play
                    if playRising || (resetRising && current.lastPlay && !playFalling) {
                        ctx.effects.append(.origamiSound(player, .play(name: sound, volume: volume)))
                        current.volume = volume
                    } else if playFalling {
                        ctx.effects.append(.origamiSound(player, .pause))
                    } else if play, volume != current.volume {
                        ctx.effects.append(.origamiSound(player, .volume(volume)))
                        current.volume = volume
                    }
                    current.lastPlay = play
                    current.lastReset = pulse
                }
                state.rows[row] = current
            }
            ctx.wantsNextFrame = waiting
            ctx.state = state
        },
    ]
}
