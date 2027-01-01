import PaperModel

/// Video Stream (Origami 7012, spec 7.7) runs on the player's clock. A graph can
/// supply an address but not permission. Never emit a bare URL or an asset name.
package enum VideoStream {
    private static let prefix = "tango:video-stream:"

    package static func isSource(_ source: String) -> Bool { source.hasPrefix(prefix) }

    package static func address(_ source: String) -> String? {
        isSource(source) ? String(source.dropFirst(prefix.count)) : nil
    }

    static let definition = PatchDefinition(
        kind: "origamiVideoStream", name: "Video Stream", category: .media,
        summary: "Supplies a stream and seek commands to a Video view. Review the address in the Video inspector before playback.",
        inputs: [PortSpec("url", "URL", .text), PortSpec("scrub", "Scrub", .bool), PortSpec("scrubTime", "Scrub Time", .number)],
        outputs: [PortSpec("video", "Video", .text), PortSpec("time", "Time", .number, .number(-1))]
    ) { ctx in
        ctx.outputs[0] = .text(prefix + ctx.text(0))
        ctx.outputs[1] = .number(ctx.bool(1) ? max(0, ctx.number(2)) : -1)
    }

    /// Read per instance, not by URL: two players for one stream can be at different times.
    package struct Reading: Sendable {
        package let time: Double
        package let duration: Double
        package let size: Size2
        package let ended: Bool

        package init(time: Double, duration: Double, size: Size2, ended: Bool = false) {
            self.duration = duration.isFinite ? max(0, duration) : 0
            self.time = time.isFinite ? min(max(0, time), self.duration) : 0
            self.size = size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0 ? size : .zero
            self.ended = ended
        }
    }

    static func advance(_ node: inout ResolvedLayer, reading: Reading?) -> Bool {
        let enabled = node.value(.visible).boolValue
        let moving = enabled && reading != nil && node.value(.playing).boolValue
            && node.value(.time).numberValue < 0 && Runtime.videoRate(node.value(.playbackRate).numberValue) != 0
            && (reading?.ended != true || node.value(.loops).boolValue)
        node.playhead = Playhead(time: enabled ? reading?.time ?? 0 : 0, isPlaying: moving)
        return moving
    }

    static func row(_ node: ResolvedLayer, reading: Reading?) -> [Value] {
        guard node.value(.visible).boolValue, let reading else {
            return [.number(0), .number(0), .number(0), .bool(false), .pulse(false), .size(.zero)]
        }
        return [.number(reading.time), .number(reading.duration),
                .number(reading.duration > 0 ? reading.time / reading.duration : 0),
                .bool(node.playhead?.isPlaying == true), .pulse(false), .size(reading.size)]
    }
}
