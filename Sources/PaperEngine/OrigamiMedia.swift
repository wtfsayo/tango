import Foundation
import PaperModel

/// Audio metering math adapted from Origami's `getAveragePowersFromFFT` and `AudioMeteringPatch`,
/// copyright Meta Platforms, Inc. and affiliates and licensed under the Apache License 2.0
/// (see LICENSE-Origami).
/// Sources: xplat/diamond/utils/utils/audio.cpp and
/// xplat/diamond/Engine/Engine/builtins/AudioMeteringPatch.cpp in
/// https://github.com/facebookincubator/origami-oss.
private enum OrigamiAudioMetering {
    static let sampleRate: Float = 22050

    /// Origami's `DEConvertDecibelsToLinearGain`.
    static func linearGain(decibels: Float) -> Float {
        guard decibels == 0 || decibels.isNormal else { return 0 }
        return powf(10, decibels / 20)
    }

    /// Origami's `zeroValueIfNonsensical`.
    static func zeroIfNonsensical(_ value: Float) -> Float {
        value == 0 || value.isNormal ? value : 0
    }

    /// Origami's `_computeAveragePowersInFrequencyRange`.
    private static func appendAveragePowers(
        from lower: Float, to upper: Float, subdivisions: Int, of buffer: [Float], into averages: inout [Float]
    ) {
        guard !buffer.isEmpty, subdivisions > 0 else { return }
        let sliceSize = (upper - lower) / Float(subdivisions)
        for i in 0..<subdivisions {
            // Bounds are percentages of the sample rate, floored into buffer indices.
            let percentRange = (
                (lower + Float(i) * sliceSize) / sampleRate,
                (lower + Float(i + 1) * sliceSize) / sampleRate
            )
            let start = min(max(Int((percentRange.0 * Float(buffer.count)).rounded(.down)), 0), buffer.count - 1)
            let end = min(max(Int((percentRange.1 * Float(buffer.count)).rounded(.down)), start), buffer.count)
            var average: Float = 0
            for sampleIndex in start..<end {
                average += buffer[sampleIndex]
            }
            // Ranges can be too narrow for a bin; Origami uses the bin at the lower bound.
            if end > start {
                average /= Float(end - start)
            } else {
                average = buffer[start]
            }
            averages.append(average)
        }
    }

    /// Origami's `getAveragePowersFromFFT`.
    static func averagePowersFromFFT(_ fft: [Float], frequencyRangeCount: Int) -> [Float] {
        var averages: [Float] = []
        averages.reserveCapacity(max(0, frequencyRangeCount))
        if frequencyRangeCount < 10 {
            let subdivisions = Int((Float(frequencyRangeCount) / 3).rounded(.down))
            appendAveragePowers(from: 0, to: 250, subdivisions: subdivisions, of: fft, into: &averages)
            appendAveragePowers(from: 250, to: 4000, subdivisions: subdivisions, of: fft, into: &averages)
            appendAveragePowers(
                from: 4000, to: 6000, subdivisions: subdivisions + (frequencyRangeCount % 3), of: fft, into: &averages
            )
        } else {
            appendAveragePowers(from: 20, to: 22000, subdivisions: frequencyRangeCount, of: fft, into: &averages)
        }
        return averages
    }
}

/// An imported Origami Camera patch's Stream. Origami's Stream is never empty: it names the
/// live feed while Enable is on and Camera is 0 or 1, and otherwise a placeholder stream
/// (`CameraPatch::evaluate` in xplat/diamond/Engine/Engine/builtins/media_capture_patches.cpp;
/// the ids in xplat/diamond/foundation/foundation/media_capture.h). Tango's camera names its
/// latest frame, and nothing before one arrives, so a feed without a frame is a placeholder too.
enum OrigamiCameraStream {
    static let disabled = "capture:stream:origami-disabled"
    static let invalidDirection = "capture:stream:origami-invalid-direction"
    static let live = "capture:stream:origami-live"

    /// What a Video File layer showing a camera stream reports as its Natural Size when the
    /// stream has no frame or the layer is paused (`DRVideoLayer`'s
    /// `updateForStream:streamController:freeze:scale:` in
    /// Apps/Diamond/Renderer/Renderer/CoreAnimation/DRVideoLayer.mm).
    static let defaultSize = Size2(width: 1920, height: 1080)

    static func isPlaceholder(_ name: String) -> Bool {
        name == disabled || name == invalidDirection || name == live
    }

    static func stream(enabled: Bool, camera: Double, frame: String) -> String {
        guard enabled else { return disabled }
        guard camera.isFinite else { return invalidDirection }
        let type = OrigamiAnimation.integer(camera)
        // CameraType: 0 Front-Facing, 1 Rear-Facing; Tango has one camera for both.
        guard type == 0 || type == 1 else { return invalidDirection }
        return frame.isEmpty ? live : frame
    }

    /// The Quality the Camera patches ask of the camera, as `CameraPatch::evaluate` adds
    /// it to the media capture settings and `DRCaptureSession`'s
    /// `updateSessionWithMediaCaptures:` keeps the highest (Apps/Diamond/Renderer/Renderer/
    /// MediaCapture/DRCaptureSession.mm): only an enabled loop item whose Camera is 0 or 1
    /// asks, with Quality unchecked (0 Low, 1 Medium, 2 High, 3 Full). Tango has one camera
    /// for both directions, so it takes the highest of all. `inputs` are each Camera
    /// Stream's input loops in port order: Enable, Camera, Live Stream, Capture Image, Quality.
    static func requestedQuality(_ streams: [[[Value]]]) -> Int? {
        var highest: Int?
        for inputs in streams where inputs.count > 4 {
            // Loop lifting: the longest loop sets the count and an empty one empties it.
            let count = inputs.contains(where: \.isEmpty) ? 0 : (inputs.map(\.count).max() ?? 0)
            for row in 0..<count {
                func value(_ port: Int) -> Value { inputs[port][row % inputs[port].count] }
                let camera = value(1).numberValue
                guard value(0).boolValue, camera.isFinite else { continue }
                let type = OrigamiAnimation.integer(camera)
                guard type == 0 || type == 1 else { continue }
                let quality = OrigamiAnimation.integer(value(4).numberValue)
                highest = max(highest ?? quality, quality)
            }
        }
        return highest
    }
}

/// Images, unlike video, repeat at their natural point size for ContentMode::TILE.
public enum OrigamiImageFillStyle {
    public static func contentMode(_ value: Double) -> String {
        switch Int8(truncatingIfNeeded: OrigamiAnimation.integer(value)) {
        case 0: "Fill"
        case 1: "Fit"
        case 3: "Tile"
        default: "Stretch"
        }
    }
}

/// Origami's Fill Style (`LayerPorts::ContentMode`, tag 26) on a Video File layer, as its
/// Content Mode: `ContentMode(Integer(value))` keeps the low byte of the integer, since
/// `ContentMode` is an `int8_t` enum (render_layer_enums_generated.h), and
/// `DRContentModeToVideoGravity` and `rectFromRectWithContentMode` stretch everything but
/// 0 Fill (RESIZE_ASPECT_FILL) and 1 Fit (RESIZE_ASPECT), Tile included
/// (Apps/Diamond/RendererBase/RendererBase/DRContentMode.mm, foundation/content_mode.cpp).
public enum OrigamiVideoFillStyle {
    public static func contentMode(_ value: Double) -> String {
        switch Int8(truncatingIfNeeded: OrigamiAnimation.integer(value)) {
        case 0: "Fill"
        case 1: "Fit"
        default: "Stretch"
        }
    }
}

extension StandardPatches {
    struct OrigamiSliderState: Sendable {
        var value: Double
        var lastInput: Double
        var base: Double
        var wasDown: Bool
        var tap: (start: Double, target: Double, time: Double)?
    }

    // LocationPatch.cpp stores only the presets as floats. Override zero uses live device values.
    private static let locationPresets: [(name: String, latitude: Float, longitude: Float)] = [
        ("None", 0, 0), ("London, England", 51.50998, -0.1337),
        ("Johannesburg, South Africa", -26.2041028, 28.0473051), ("Moscow, Russia", 55.755786, 37.617633),
        ("Mumbai, India", 19.0176147, 72.8561644), ("Tokyo, Japan", 35.7020691, 139.7753269),
        ("Sydney, Australia", -33.8634, 151.211), ("Hong Kong, China", 22.284681, 114.158177),
        ("Honolulu, HI, USA", 21.2827778, -157.8294444), ("San Francisco, CA, USA", 37.7873589, -122.408227),
        ("Menlo Park, CA, USA", 37.4846, -122.1495), ("Mexico City, Mexico", 19.4354778, -99.1364789),
        ("New York, NY", 40.759211, -73.984638), ("Rio de Janeiro, Brazil", -22.9035393, -43.2095869),
    ]

    /// Origami's `VideoLayerPatchState`, with the last Video value seen standing in for the
    /// engine's dirty flag on that port.
    struct OrigamiVideoClockState: Sendable {
        var playing = false
        var currentTime = 0.0
        var lastTime = 0.0
        var video: String?
    }

    static let origamiMedia: [PatchDefinition] = [
        VideoStream.definition,
        OrigamiKeyframes1.definition,
        PatchDefinition(
            kind: "origamiCameraSample", name: "Sample Camera", category: .media,
            summary: "Samples the current camera frame while Sample is on and keeps it on release.",
            inputs: [PortSpec("value", "Value", .text), PortSpec("sample", "Sample", .bool),
                     PortSpec("reset", "Reset", .pulse), PortSpec("identity", "Identity", .text)],
            outputs: [PortSpec("value", "Value", .text)]
        ) { ctx in
            if ctx.bool(1), OrigamiCameraStream.isPlaceholder(ctx.text(0)) {
                // Sample and Hold keeps the stream itself; a placeholder has no frame to freeze.
                ctx.outputs[0] = .text(ctx.text(0))
            } else if ctx.bool(1), !ctx.text(0).isEmpty {
                let count = (ctx.state(as: Int.self) ?? 0) + 1
                ctx.state = count
                let name = "ai:camera-sample:\(ctx.text(3)):\(count)"
                ctx.effects.append(.freezeImage(source: ctx.text(0), name: name))
                ctx.outputs[0] = .text(name)
            } else if ctx.bool(1) || ctx.pulse(2) {
                ctx.outputs[0] = .text("")
            }
        },
        PatchDefinition(
            kind: "origamiCameraStream", name: "Camera Stream", category: .media,
            summary: "An imported Origami Camera's Stream: the live camera while enabled, otherwise the placeholder stream Origami shows.",
            inputs: [PortSpec("enable", "Enable", .bool), PortSpec("camera", "Camera", .number),
                     PortSpec("frame", "Live Stream", .text), PortSpec("capture", "Capture Image", .pulse),
                     // CameraPatch's Quality defaults to Medium (media_capture_patches.cpp).
                     PortSpec("quality", "Quality", .number, .number(1))],
            outputs: [PortSpec("stream", "Stream", .text)]
        ) { ctx in
            ctx.outputs[0] = .text(OrigamiCameraStream.stream(enabled: ctx.bool(0), camera: ctx.number(1), frame: ctx.text(2)))
            if ctx.bool(0), ctx.pulse(3) { ctx.effects.append(.capturePhoto) }
        },
        PatchDefinition(
            kind: "origamiImageFillStyle", name: "Image Fill Style", category: .media,
            summary: "An imported Image's Fill Style number as the view's Content Mode: 0 Fill, 1 Fit, 2 Stretch, 3 Tile.",
            inputs: [PortSpec("style", "Fill Style", .number)],
            outputs: [PortSpec("mode", "Content Mode", .text, .text("Fill"))]
        ) { ctx in
            ctx.outputs[0] = .text(OrigamiImageFillStyle.contentMode(ctx.number(0)))
        },
        PatchDefinition(
            kind: "origamiVideoFillStyle", name: "Video Fill Style", category: .media,
            summary: "An imported Video File's Fill Style number as the view's Content Mode: 0 Fill, 1 Fit, anything else Stretch.",
            inputs: [PortSpec("style", "Fill Style", .number)],
            outputs: [PortSpec("mode", "Content Mode", .text, .text("Fill"))]
        ) { ctx in
            ctx.outputs[0] = .text(OrigamiVideoFillStyle.contentMode(ctx.number(0)))
        },
        PatchDefinition(
            kind: "origamiMap", name: "Map", category: .media,
            summary: "Draws a map centered at the specified latitude and longitude.",
            inputs: [PortSpec("center", "Map Center", .point, .point(.init(x: 36.4585911, y: -92.913428))),
                     PortSpec("span", "Map Span", .point, .point(.init(x: 0.0647711474, y: 0.0868023957))),
                     PortSpec("width", "Width", .number, .number(300)), PortSpec("height", "Height", .number, .number(300)),
                     PortSpec("showPOI", "Show POI", .bool, .bool(true)), PortSpec("identity", "Identity", .text)],
            outputs: [PortSpec("image", "Image", .text)]
        ) { ctx in
            let count = (ctx.state(as: Int.self) ?? 0) + 1
            ctx.state = count
            let id = ctx.text(5)
            let name = "ai:map:\(id):\(count)"
            ctx.outputs[0] = .text(name)
            ctx.effects.append(.mapSnapshot(id: id, name: name, center: ctx.point(0), span: ctx.point(1),
                                            size: .init(width: ctx.number(2), height: ctx.number(3)), showPOI: ctx.bool(4)))
        },
        PatchDefinition(
            kind: "origamiSnapshot", name: "Snapshot", category: .media,
            summary: "Captures the selected view when Sample pulses.",
            inputs: [PortSpec("layer", "Layer", .text), PortSpec("sample", "Sample", .pulse),
                     PortSpec("identity", "Identity", .text)],
            outputs: [PortSpec("image", "Image", .text)]
        ) { ctx in
            guard ctx.pulse(1), !ctx.text(0).isEmpty else { return }
            let count = (ctx.state(as: Int.self) ?? 0) + 1
            ctx.state = count
            let name = "ai:snapshot:\(ctx.text(2)):\(count)"
            ctx.outputs[0] = .text(name)
            ctx.effects.append(.snapshot(layer: ctx.text(0), name: name))
        },
        PatchDefinition(
            kind: "origamiSlider", name: "Slider", category: .input,
            summary: "Tracks a slider's input and a drag on its track.",
            inputs: [PortSpec("input", "Progress", .number, .number(0.5)), PortSpec("disabled", "Disabled", .bool),
                     PortSpec("down", "Down", .bool), PortSpec("drag", "Drag", .point),
                     PortSpec("width", "Width", .number, .number(300)), PortSpec("thumbSize", "Thumb Size", .number, .number(28)),
                     PortSpec("trackHeight", "Track Height", .number, .number(4)),
                     PortSpec("tap", "Track Tap", .pulse), PortSpec("tapPosition", "Tap Position", .point)],
            outputs: [PortSpec("progress", "Progress", .number), PortSpec("scrubbing", "Scrubbing", .bool),
                      PortSpec("thumbX", "Thumb X", .number), PortSpec("fillSize", "Fill Size", .size),
                      PortSpec("height", "Track Height", .number), PortSpec("thumb", "Thumb Size", .size)]
        ) { ctx in
            let input = ctx.number(0).clampedFinite(0...1)
            let width = max(0, ctx.number(4)), diameter = max(0, ctx.number(5)), height = max(0, ctx.number(6))
            let travel = max(0, width - diameter)
            let previous = ctx.state(as: OrigamiSliderState.self)
            var state = previous ?? OrigamiSliderState(value: input, lastInput: input, base: input, wasDown: false)
            let down = ctx.bool(2) && !ctx.bool(1)
            if input != state.lastInput {
                state.tap = nil
                state.value = input
                state.lastInput = input
            }
            if down && travel > 0 {
                state.tap = nil
                if !state.wasDown { state.base = state.value }
                state.value = (state.base + ctx.inputs[3].pointValue.x / travel).clampedFinite(0...1)
            } else if ctx.pulse(7), !ctx.bool(1), travel > 0 {
                let target = (0.5 + ctx.inputs[8].pointValue.x / travel).clampedFinite(0...1)
                state.tap = (state.value, target, ctx.time)
            }
            // The stock Classic Animation (curve 8, half a second) drives both
            // the thumb position and the Progress patch that reads that position.
            if let tap = state.tap {
                let fraction = (ctx.time - tap.time) / 0.5
                if fraction >= 1 {
                    state.value = tap.target
                    state.tap = nil
                } else {
                    state.value = OrigamiAnimation.ease(8, tap.start, tap.target, fraction)
                }
            }
            state.wasDown = down
            ctx.state = state
            // Layer Info has no size on the first tick. The component resets the drag
            // one tick later, after layout supplies the track width.
            let first = previous == nil
            ctx.wantsNextFrame = first || state.tap != nil
            let progress = first ? 0 : state.value
            let offset = first ? diameter / 2 : (progress - 0.5) * travel
            ctx.outputs = [.number(progress), .bool(down), .number(offset),
                           .size(.init(width: width * progress, height: height)), .number(height),
                           .size(.init(width: diameter, height: diameter))]
        },
        PatchDefinition(
            kind: "origamiLocation", name: "Location Override", category: .device,
            summary: "Chooses the device location or a simulated location.",
            inputs: [PortSpec("override", "Override", .number), PortSpec("latitude", "Device Latitude", .number),
                     PortSpec("longitude", "Device Longitude", .number)],
            outputs: [PortSpec("latitude", "Latitude", .number), PortSpec("longitude", "Longitude", .number),
                      PortSpec("name", "Name", .text)]
        ) { ctx in
            let index = min(locationPresets.count - 1, max(0, ctx.number(0).whole))
            if index == 0 {
                ctx.outputs = [.number(ctx.number(1)), .number(ctx.number(2)), .text("")]
            } else {
                let place = locationPresets[index]
                ctx.outputs = [.number(Double(place.latitude)), .number(Double(place.longitude)), .text(place.name)]
            }
        },
        PatchDefinition(
            kind: "origamiMicrophone", name: "Microphone Metering", category: .media,
            summary: "Packages the live microphone spectrum and levels for an audio meter.",
            inputs: [PortSpec("enable", "Enable", .bool), PortSpec("spectrum", "Spectrum", .array),
                     PortSpec("level", "Level", .number), PortSpec("peak", "Peak", .number)],
            outputs: [PortSpec("metering", "Metering", .array)]
        ) { ctx in
            let spectrum = ctx.inputs[1].arrayValue
            let level = ctx.number(2)
            let peak = ctx.number(3)
            // A microphone that has not produced samples yet is absent, not silent.
            let hasSamples = level != 0 || peak != 0 || !spectrum.isEmpty
            guard ctx.bool(0), hasSamples else { ctx.outputs[0] = .array([]); return }
            ctx.outputs[0] = .array([.number(level), .number(peak)] + spectrum)
        },
        PatchDefinition(
            kind: "origamiAudioMeter", name: "Audio Metering", category: .media,
            summary: "Measures microphone volume and frequency bands at a chosen resolution.",
            inputs: [PortSpec("metering", "Metering", .array), PortSpec("resolution", "Resolution", .number, .number(3)),
                     PortSpec("format", "Format", .number)],
            outputs: [PortSpec("volume", "Volume", .number), PortSpec("peak", "Peak Volume", .number),
                      PortSpec("bands", "Frequency Bands", .array), PortSpec("indices", "Band Indices", .array)]
        ) { ctx in
            let data = ctx.inputs[0].arrayValue
            let resolution = min(512, max(3, ctx.number(1).whole))
            let outputAsPercent = ctx.number(2).whole != 1
            func zeroBands() {
                let zeros = Value.array(Array(repeating: .number(0), count: resolution))
                ctx.outputs[2] = zeros
                ctx.outputs[3] = zeros
            }

            // No metering from the microphone: Origami clears every output to zero.
            guard data.count >= 2 else {
                ctx.outputs[0] = .number(0)
                ctx.outputs[1] = .number(0)
                zeroBands()
                return
            }

            func output(fromDecibels decibels: Float) -> Double {
                let level = OrigamiAudioMetering.zeroIfNonsensical(decibels)
                return Double(outputAsPercent ? OrigamiAudioMetering.linearGain(decibels: level) : level)
            }

            // Tango reports level and peak normalized 0...1, corresponding to -50...0 dB.
            ctx.outputs[0] = .number(output(fromDecibels: Float((data[0].numberValue - 1) * 50)))
            ctx.outputs[1] = .number(output(fromDecibels: Float((data[1].numberValue - 1) * 50)))

            // Tango spectrum bins are linear amplitude; Origami's FFT averaging works in dB.
            let spectrum = data[2...].map { Float(20 * log10(max(0.00001, $0.numberValue))) }
            let averages = OrigamiAudioMetering.averagePowersFromFFT(spectrum, frequencyRangeCount: resolution)
            if averages.isEmpty {
                // Microphone connected but no FFT data: Origami emits resolution zeros.
                zeroBands()
            } else {
                ctx.outputs[2] = .array(averages.map { .number(output(fromDecibels: $0)) })
                ctx.outputs[3] = .array(averages.indices.map { .number(Double($0)) })
            }
        },
        PatchDefinition(
            kind: "origamiParticleSettings", name: "Particle System", category: .animation,
            summary: "Settings for an imported Origami particle emitter: birthrate, lifetime, velocity, angle, acceleration, colour fade and size change over each particle's life.",
            inputs: [
                PortSpec("birthrate", "Birthrate", .number, .number(50)),
                PortSpec("lifetime", "Lifetime", .number, .number(2)),
                PortSpec("velocity", "Velocity", .number, .number(200)),
                PortSpec("velocityVariance", "Velocity Variance", .number, .number(50)),
                PortSpec("angle", "Angle", .number, .number(90)),
                PortSpec("angleRange", "Angle Range", .number, .number(45)),
                PortSpec("acceleration", "Acceleration", .point, .point(Point2(x: 0, y: 100))),
                PortSpec("sizeRange", "Size Range", .number, .number(0.5)),
                PortSpec("sizeDelta", "Size Delta", .number, .number(-0.01)),
                PortSpec("colorStart", "Color Start", .color, .color(ColorValue(red: 1, green: 1, blue: 1, alpha: 1))),
                PortSpec("colorEnd", "Color End", .color, .color(ColorValue(red: 0, green: 0, blue: 0, alpha: -1))),
                PortSpec("randomSeed", "Random Seed", .number, .number(0)),
                PortSpec("scale", "Scale", .number, .number(1)),
            ],
            outputs: [PortSpec("settings", "Settings", .text)]
        ) { ctx in
            let acceleration = ctx.point(6)
            let settings = OrigamiParticleSettings(
                birthrate: ctx.number(0), lifetime: ctx.number(1),
                velocity: ctx.number(2), velocityVariance: ctx.number(3),
                angle: ctx.number(4), angleRange: ctx.number(5),
                accelerationX: acceleration.x, accelerationY: acceleration.y,
                sizeRange: ctx.number(7), sizeDelta: ctx.number(8),
                colorStart: ctx.inputs[9].colorValue, colorEnd: ctx.inputs[10].colorValue,
                randomSeed: ctx.number(11), scale: ctx.number(12)
            ).emitting(after: ctx.state(as: OrigamiParticleSettings.self), at: ctx.frameCount == 1 ? 0 : ctx.time)
            ctx.state = settings
            ctx.outputs[0] = .text(settings.encoded)
        },
        PatchDefinition(
            kind: "origamiVideoScrub", name: "Video Scrub", category: .media,
            summary: "Seeks to the supplied time while scrubbing and holds the last seek afterward.",
            inputs: [
                PortSpec("scrub", "Scrub", .bool), PortSpec("time", "Scrub Time", .number),
                PortSpec("playerTime", "Player Time", .number), PortSpec("duration", "Duration", .number),
            ],
            outputs: [
                PortSpec("time", "Time", .number), PortSpec("currentTime", "Current Time", .number),
                PortSpec("scrubbing", "Scrubbing", .bool),
            ]
        ) { ctx in
            let scrubbing = ctx.bool(0)
            let seek = scrubbing ? ctx.number(1) : ctx.state(as: Double.self) ?? 0
            ctx.state = seek
            ctx.outputs[0] = .number(seek)
            // VideoLayerPatch::evaluate reads the asynchronous player only outside a scrub.
            // Publish the target immediately, without feeding player time back as a new seek.
            // DRAVPlayerLayer.currentTime is zero until ready, then bounded by length.
            let current = scrubbing ? seek : ctx.number(2)
            ctx.outputs[1] = .number(max(0, min(current, ctx.number(3))))
            ctx.outputs[2] = .bool(scrubbing)
        },
        // Origami's synchronous Video File clock: `_calculatePlayingTime` and
        // `VideoLayerPatch::evaluate` in xplat/diamond/Engine/Engine/builtins/video_patches.cpp
        // (Apache License 2.0, see LICENSE-Origami). Enable, Video and Rate pass through to
        // the video view, and Playing drives it, so the picture follows this time exactly.
        PatchDefinition(
            kind: "origamiVideoClock", name: "Video Clock", category: .media,
            summary: "Keeps a synchronous Origami video's time on the prototype's clock: it starts where it is, holds while paused or scrubbing, and wraps or stops at the ends.",
            inputs: [
                PortSpec("enabled", "Enable", .bool, .bool(true)),
                PortSpec("video", "Video", .text),
                PortSpec("play", "Play", .bool, .bool(true)),
                PortSpec("rate", "Rate", .number, .number(1)),
                PortSpec("loop", "Loop", .bool, .bool(true)),
                PortSpec("scrub", "Scrub", .bool),
                PortSpec("scrubTime", "Scrub Time", .number),
                PortSpec("duration", "Duration", .number),
            ],
            outputs: [
                PortSpec("time", "Current Time", .number),
                PortSpec("duration", "Duration", .number),
                PortSpec("playing", "Playing", .bool),
                PortSpec("rate", "Rate", .number, .number(1)),
                PortSpec("enabled", "Enable", .bool, .bool(true)),
                PortSpec("video", "Video", .text),
                PortSpec("ended", "Ended", .pulse),
            ]
        ) { ctx in
            var state = ctx.state(as: OrigamiVideoClockState.self) ?? OrigamiVideoClockState()
            let now = ctx.time
            let enabled = ctx.bool(0)
            let video = ctx.text(1)
            let rate = ctx.number(3)
            let videoChanged = state.video != video
            state.video = video
            var playing = false
            var currentTime = 0.0
            var lastTime = 0.0
            var duration = 0.0
            // Tango's own: a pulse when playing carries the time onto an end, not when a
            // scrub, a seek or the first frame of playing puts it there.
            var ended = false
            if enabled {
                let play = ctx.bool(2)
                let scrub = ctx.bool(5)
                duration = ctx.number(7)
                playing = state.playing
                currentTime = state.currentTime
                if scrub {
                    playing = false
                    // std::clamp(scrubTime, 0, duration).
                    let scrubTime = ctx.number(6)
                    currentTime = scrubTime < 0 ? 0 : duration < scrubTime ? duration : scrubTime
                } else if play && rate != 0 {
                    // The first frame it plays holds the time where it is.
                    let advanced = playing
                    let before = currentTime
                    if playing {
                        currentTime += (now - state.lastTime) * rate
                    } else {
                        playing = true
                    }
                    if rate > 0 {
                        if duration > 0 && currentTime >= duration {
                            ended = advanced && before < duration
                            currentTime = ctx.bool(4) ? 0 : duration
                        }
                    } else if rate < 0 {
                        if currentTime <= 0 {
                            ended = advanced && before > 0
                            currentTime = ctx.bool(4) ? duration : 0
                        }
                    }
                } else {
                    playing = false
                }
                lastTime = now
                // A new video starts at its beginning.
                if !scrub && videoChanged {
                    currentTime = 0
                    ended = false
                }
            }
            state.playing = playing
            state.currentTime = currentTime
            state.lastTime = lastTime
            ctx.state = state
            ctx.outputs[0] = .number(currentTime)
            ctx.outputs[1] = .number(duration)
            ctx.outputs[2] = .bool(playing)
            ctx.outputs[3] = .number(rate)
            ctx.outputs[4] = .bool(enabled)
            ctx.outputs[5] = .text(video)
            ctx.outputs[6] = .pulse(ended)
            // Origami schedules the next frame only while it plays.
            ctx.wantsNextFrame = playing
        },
    ]
}
