import PaperModel

/// Video Keyframes (7013, spec 7.7). Metadata follows Keyframes1Patch.cpp and
/// Unstructured::asInteger (Meta Platforms, Inc. and affiliates, Apache 2.0;
/// see LICENSE-Origami). DRViewRenderer.mm reads the player’s time, not the
/// requested seek. DRKeyframes1Layer.mm in the open build always returns zero.
enum OrigamiKeyframes1 {
    private struct Playback: Sendable {
        let data: Value
        var duration = 0.0
        var size = Size2.zero
        var time = 0.0
        var playing = false

        init(_ data: Value) {
            self.data = data
            guard case let .object(map) = data,
                  let rate = map["frame_rate"], let frames = map["animation_frame_count"],
                  case let .array(canvas)? = map["canvas_size"], canvas.count >= 2 else { return }
            let fps = Self.integer(rate), count = Self.integer(frames)
            let width = OrigamiJSON.number(canvas[0]), height = OrigamiJSON.number(canvas[1])
            guard fps > 0, count > 0, width.isFinite, height.isFinite, width > 0, height > 0 else { return }
            duration = count / fps
            size = Size2(width: width, height: height)
        }

        private static func integer(_ value: Value) -> Double {
            let n = OrigamiJSON.number(value)
            if case .text = value { return Double(OrigamiJSON.integer(n)) }
            return n < Double(Int64.max) ? n.rounded(.towardZero) : 0
        }
    }

    static let definition = PatchDefinition(
        kind: "origamiKeyframes1", name: "Video Keyframes", category: .media,
        summary: "Reads Duration and Natural Size from legacy Vector Data. Turn on Simulate Playback to drive Current Time without drawing the animation.",
        inputs: [
            PortSpec("enabled", "Enable", .bool, .bool(true)),
            PortSpec("vectorData", "Vector Data", .json, OrigamiJSON.undefined),
            PortSpec("play", "Play", .bool, .bool(true)),
            PortSpec("fillStyle", "Fill Style", .number, options: ["Fill", "Fit", "Stretch"]),
            PortSpec("loop", "Loop", .bool, .bool(true)),
            PortSpec("scrub", "Scrub", .bool),
            PortSpec("scrubTime", "Scrub Time", .number),
            PortSpec("simulate", "Simulate Playback", .bool),
        ],
        outputs: [
            PortSpec("time", "Current Time", .number),
            PortSpec("duration", "Duration", .number),
            PortSpec("size", "Natural Size", .size),
            PortSpec("enabled", "Enable", .bool, .bool(true)),
        ]
    ) { ctx in
        let data = ctx.inputs[1]
        var player: Playback
        if let previous = ctx.state(as: Playback.self), previous.data == data {
            player = previous
        } else {
            player = Playback(data)
        }
        let enabled = ctx.bool(0)
        // Tango-only clock. Scrubbing takes precedence over Play, as in
        // DRViewRenderer. Disable resets time, not metadata from the dictionary.
        let simulate = enabled && ctx.bool(7) && player.duration > 0
        let play = simulate && !ctx.bool(5) && ctx.bool(2)
        if !simulate {
            player.time = 0
        } else if ctx.bool(5) {
            player.time = min(player.duration, max(0, ctx.number(6)))
        } else if play {
            if player.playing { player.time += ctx.dt }
            if player.time >= player.duration {
                player.time = ctx.bool(4) ? player.time.truncatingRemainder(dividingBy: player.duration) : player.duration
            }
        }
        player.playing = play && player.time < player.duration
        ctx.wantsNextFrame = player.playing
        ctx.outputs[0] = .number(player.time)
        ctx.outputs[1] = .number(player.duration)
        ctx.outputs[2] = .size(player.size)
        ctx.outputs[3] = .bool(enabled)
        ctx.state = player
    }
}
