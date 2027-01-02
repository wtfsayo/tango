import PaperModel

/// The order in render_haptic.fbs, not Tango’s native Haptic Feedback styles.
public enum OrigamiHaptic: Int, Sendable {
    case vibrate = 0, selection, impactLight, impactMedium, impactHeavy
    case success, warning, error, alignment, levelChange, custom
}

extension StandardPatches {
    // The published Type of Haptic iOS drives an Option Picker, skipping both Mac entries.
    private static let phoneTypes: [(type: OrigamiHaptic, label: String)] = [
        (.selection, "Selection"), (.impactLight, "Impact Light"), (.impactMedium, "Impact Medium"),
        (.impactHeavy, "Impact Heavy"), (.success, "Notification Success"), (.warning, "Notification Warning"),
        (.error, "Notification Error"), (.custom, "Custom Pattern"),
    ]
    private static let trackpadTypes = ["Alignment", "Level Change"]
    private static let playerTypes = ["Vibrate"] + phoneTypes.dropLast().map { "\($0.label) (iOS)" }
        + trackpadTypes.map { "\($0) (macOS)" } + ["Custom Pattern (iOS)"]

    static let origamiHaptics: [PatchDefinition] = [
        PatchDefinition(kind: "origamiHapticiOS", name: "Haptic iOS", category: .device,
            summary: "Plays a selection, impact, notification or custom haptic pattern.",
            inputs: [PortSpec("play", "Play", .pulse), PortSpec("type", "Type", .number, options: phoneTypes.map(\.label)),
                     PortSpec("file", "File", .json, OrigamiJSON.undefined)]
        ) { ctx in
            guard ctx.pulse(0) else { return }
            let index = min(max(OrigamiJSON.integer(ctx.number(1)), 0), phoneTypes.count - 1)
            let type = phoneTypes[index].type
            ctx.effects.append(.origamiHaptic(type, pattern: type == .custom ? ctx.inputs[2] : nil))
        },
        PatchDefinition(kind: "origamiHapticmacOS", name: "Haptic macOS", category: .device,
            summary: "Plays alignment or level change feedback on a supported trackpad.",
            inputs: [PortSpec("play", "Play", .pulse), PortSpec("type", "Type", .number, options: trackpadTypes)]
        ) { ctx in
            guard ctx.pulse(0) else { return }
            // The stock graph adds 8 to Type before the Haptic Player.
            let index = OrigamiJSON.integer(ctx.number(1)) + 8
            guard let type = OrigamiHaptic(rawValue: index), type == .alignment || type == .levelChange else { return }
            ctx.effects.append(.origamiHaptic(type))
        },
        PatchDefinition(kind: "origamiVibrate", name: "Vibrate", category: .device,
            summary: "Vibrates a supported phone once per pulse.",
            inputs: [PortSpec("play", "", .pulse)]
        ) { ctx in
            if ctx.pulse(0) { ctx.effects.append(.origamiHaptic(.vibrate)) }
        },
        PatchDefinition(kind: "origamiHapticPlayer", name: "Haptic Player", category: .device,
            summary: "Requests feedback and reports the frame of the Play pulse.",
            inputs: [PortSpec("type", "Type", .number, options: playerTypes), PortSpec("play", "Play", .pulse),
                     PortSpec("ahap", "AHAP", .json, OrigamiJSON.undefined)],
            outputs: [PortSpec("playedFrame", "Played Frame", .number, .number(-1))]
        ) { ctx in
            let play = ctx.pulse(1)
            ctx.outputs[0] = .number(play ? Double(ctx.frameCount) : 0)
            guard play, ctx.number(0).isFinite, let type = OrigamiHaptic(rawValue: OrigamiJSON.integer(ctx.number(0))) else { return }
            ctx.effects.append(.origamiHaptic(type, pattern: type == .custom ? ctx.inputs[2] : nil))
        },
    ]
}
