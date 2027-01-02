import Foundation
import PaperModel

/// The destination retained with a photo's AVFoundation settings ID until its callback.
package enum CameraPhoto: Sendable, Equatable {
    case native
    case image(UUID, CameraFacing)

    package func publish(_ name: String, to runtime: Runtime) {
        switch self {
        case .native:
            runtime.setDevice("camera.photo", .text(name))
            runtime.deviceEvent("camera.captured")
        case let .image(request, _):
            runtime.receiveCameraImage(request, name: name)
        }
    }
}

/// MicrophonePatch::evaluateType in media_capture_patches.cpp reads both switches at
/// the same loop index. Tango uses the capture request only to gate live metering.
enum OrigamiMicrophone {
    static let enable = 0
    static let record = 4

    // Origami’s Metering output always names a source. A packed reading has at least
    // two numbers; this one-item marker distinguishes a missing sample from no cable.
    static let missingReading = Value.array([.text("origami-microphone")])

    static func evaluate(_ ctx: inout EvalContext, imported: Bool) {
        guard ctx.bool(enable), ctx.bool(record) else {
            ctx.outputs[0] = imported ? missingReading : .array([])
            return
        }
        let spectrum = ctx.inputs[1].arrayValue
        let level = ctx.number(2)
        let peak = ctx.number(3)
        // A microphone that has not produced samples yet is absent, not silent.
        guard level != 0 || peak != 0 || !spectrum.isEmpty else {
            ctx.outputs[0] = imported ? missingReading : .array([])
            return
        }
        ctx.outputs[0] = .array([.number(level), .number(peak)] + spectrum)
    }

    /// Use the evaluated rows, including on cache hits. An empty input leaves no rows;
    /// an active row needs the device even before its first reading arrives.
    static func requestsDevice(_ inputs: [[Value]], rows: Range<Int>) -> Bool {
        let enabled = inputs[enable]
        let recording = inputs[record]
        return rows.contains { row in
            enabled[row % enabled.count].boolValue && recording[row % recording.count].boolValue
        }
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

    /// The camera a Camera port names: CameraType after Origami's integer conversion, 0
    /// Front-Facing and 1 Rear-Facing; anything else is no camera (`CameraPatch::evaluate`).
    static func facing(_ camera: Double) -> CameraFacing? {
        guard camera.isFinite else { return nil }
        return CameraFacing(rawValue: OrigamiAnimation.integer(camera))
    }

    /// One item's Stream. `running` is the camera the player's one session runs (its
    /// `camera.facing`), nil where nothing says: an item asking for the other camera gets
    /// no frame of it, only the live placeholder, as Origami's stream of a camera that
    /// sends no frames.
    static func stream(enabled: Bool, camera: Double, frame: String, running: CameraFacing? = nil) -> String {
        guard enabled else { return disabled }
        guard let facing = facing(camera) else { return invalidDirection }
        if let running, running != facing { return live }
        return frame.isEmpty ? live : frame
    }

    /// The request belongs to the row's state slot, including inside a repeated component.
    struct Capture: Sendable {
        let id = UUID()
        let facing: CameraFacing
    }

    /// CameraPatch keeps both the current request and the last released request.
    /// Starting again does not preempt a clip still being finalized; releasing again does.
    struct Recording: Sendable {
        private(set) var active: Capture?
        private(set) var pending: Capture?

        mutating func step(facing: CameraFacing?, held: Bool, completion: String?) -> String? {
            if active?.facing != facing { active = nil }
            if pending?.facing != facing { pending = nil }
            if held, let facing {
                if active == nil { active = Capture(facing: facing) }
            } else if let active {
                pending = active
                self.active = nil
                return nil
            }
            guard pending != nil, let completion else { return nil }
            pending = nil
            return completion.isEmpty ? nil : completion
        }
    }

    struct State: Sendable {
        var image: Capture?
        var recording = Recording()
    }

    /// What the Camera patches ask of the player's camera: which one, and its Quality.
    struct Request: Equatable {
        var facing: CameraFacing
        var quality: Int
    }

    /// The camera and Quality the Camera patches ask for, as `CameraPatch::evaluate` adds
    /// them to the media capture settings and `DRCaptureSession`'s
    /// `updateSessionWithMediaCaptures:` keeps the highest Quality per camera
    /// (Apps/Diamond/Renderer/Renderer/MediaCapture/DRCaptureSession.mm): only an enabled
    /// loop item whose Camera is 0 or 1 asks, with Quality unchecked (0 Low, 1 Medium, 2
    /// High, 3 Full). Tango's player runs one session, one camera at a time, so when both
    /// are asked for it keeps the front one and lets the rear go, as `DRCaptureSession`
    /// does where several cameras cannot run at once ("Disabling the rear camera"). nil
    /// when no item asks. `inputs` are each Camera Stream's input loops in port order:
    /// Enable, Camera, Live Stream, Capture Image, Quality, Record Video.
    static func request(_ streams: [[[Value]]]) -> Request? {
        var front: Int?
        var rear: Int?
        for inputs in streams where inputs.count > 4 {
            // Loop lifting: the longest loop sets the count and an empty one empties it.
            let count = inputs.contains(where: \.isEmpty) ? 0 : (inputs.map(\.count).max() ?? 0)
            for row in 0..<count {
                func value(_ port: Int) -> Value { inputs[port][row % inputs[port].count] }
                guard value(0).boolValue, let facing = facing(value(1).numberValue) else { continue }
                let quality = OrigamiAnimation.integer(value(4).numberValue)
                switch facing {
                case .front: front = max(front ?? quality, quality)
                case .rear: rear = max(rear ?? quality, quality)
                }
            }
        }
        if let front { return Request(facing: .front, quality: front) }
        return rear.map { Request(facing: .rear, quality: $0) }
    }
}

/// An imported Origami Location (builtin 7113, `LocationPatch::evaluate` in
/// xplat/diamond/Engine/Engine/builtins/LocationPatch.cpp, Apache License 2.0, see
/// LICENSE-Origami). Each row's Override picks a preset, or 0 the device's own location,
/// and only a row that picks 0 asks for the device (`setNeedsGPS`): a loop of presets
/// never starts location services. Until they are authorized (Tango's `location.available`)
/// such a row is 0, 0 and no name, as Origami's is.
public enum OrigamiLocation {
    public static let kind = "origamiLocation"

    /// `defaultLocations`, taken from Xcode's location scenarios. Origami keeps them as
    /// floats; 0 ("None") stands for the device.
    package static let presets: [(name: String, latitude: Float, longitude: Float)] = [
        ("None", 0, 0), ("London, England", 51.50998, -0.1337),
        ("Johannesburg, South Africa", -26.2041028, 28.0473051), ("Moscow, Russia", 55.755786, 37.617633),
        ("Mumbai, India", 19.0176147, 72.8561644), ("Tokyo, Japan", 35.7020691, 139.7753269),
        ("Sydney, Australia", -33.8634, 151.211), ("Hong Kong, China", 22.284681, 114.158177),
        ("Honolulu, HI, USA", 21.2827778, -157.8294444), ("San Francisco, CA, USA", 37.7873589, -122.408227),
        ("Menlo Park, CA, USA", 37.4846, -122.1495), ("Mexico City, Mexico", 19.4354778, -99.1364789),
        ("New York, NY", 40.759211, -73.984638), ("Rio de Janeiro, Brazil", -22.9035393, -43.2095869),
    ]

    /// Runs the patch over its Override loop: one row per item (none for an empty loop),
    /// Latitude, Longitude and Name. `needsDevice` is on when any row read the device.
    /// Override converts as Origami's Integer does (`OrigamiAnimation.integer`). A number
    /// outside the presets (negative, too large or not finite), which Origami's enum never
    /// offers and its engine would index out of bounds, gives 0, 0 and no name, and never
    /// asks for the device.
    ///
    /// Inputs: Override, then Device Latitude and Device Longitude. Documents imported before
    /// the patch read the device itself cable a Location patch into those two; `wired` marks
    /// one cabled from anything else, whose values a device row shows as they come.
    package static func evaluate(
        _ inputs: [[Value]], wired: (latitude: Bool, longitude: Bool), device: [String: Value]
    ) -> (rows: [[Value]], needsDevice: Bool) {
        let overrides = inputs.first ?? []
        let available = device["location.available"]?.boolValue == true
        var needsDevice = false
        func coordinate(_ slot: Int, wired: Bool, key: String, row: Int) -> Value {
            if wired {
                let loop = inputs.indices.contains(slot) ? inputs[slot] : []
                return .number(loop.isEmpty ? 0 : loop[row % loop.count].numberValue)
            }
            needsDevice = true
            // Only once authorized: until then, or after refusal, Origami reports 0.
            return .number(available ? device[key]?.numberValue ?? 0 : 0)
        }
        var rows: [[Value]] = []
        rows.reserveCapacity(overrides.count)
        for (row, value) in overrides.enumerated() {
            let number = value.numberValue
            let index = number.isFinite && number >= 0 ? OrigamiAnimation.integer(number) : -1
            if index == 0 {
                // Tango's players report no place name for the device (Origami's `currentLocationName`).
                rows.append([coordinate(1, wired: wired.latitude, key: "location.latitude", row: row),
                             coordinate(2, wired: wired.longitude, key: "location.longitude", row: row), .text("")])
            } else if presets.indices.contains(index) {
                let place = presets[index]
                rows.append([.number(Double(place.latitude)), .number(Double(place.longitude)), .text(place.name)])
            } else {
                rows.append([.number(0), .number(0), .text("")])
            }
        }
        return (rows, needsDevice)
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

/// An imported Origami Snapshot (builtin 7109).
public enum OrigamiSnapshot {
    public static let kind = "origamiSnapshot"

    /// The request a row waits on: one per Sample, so every capture has a picture of its own
    /// and a row that was dropped and made again never names an earlier row's picture.
    struct Request: Sendable {
        let id = UUID()
    }

    /// The name the host keeps a completed request's picture under.
    public static func name(for request: UUID) -> String { "ai:snapshot:\(request.uuidString)" }
}

/// Where a patch's row runs, as Origami's patch index path keys a row's host work
/// (SnapshotPatch.cpp: `PatchIndexPathSharedAsyncPromiseKey(ctx.patchIndexPathAtLoopIndex(loopIndex))`):
/// the node (each component instance has its own), the component copy, and the row. Rows
/// and copies that share an Identity literal still name their own pictures and requests.
package struct OrigamiMediaPath: Sendable, Hashable {
    var node: NodeID?
    /// The copy's `CopyFrame` ID, unique while it lives, and its position in the run.
    var copyID: Int?
    var copyIndex: Int?
    var row = 0

    /// `identity` with the path after it.
    func key(_ identity: String) -> String {
        var key = identity
        if let node { key += "/\(node.uuidString)" }
        if let copyID { key += "/c\(copyID)" }
        return key + "/r\(row)"
    }

    /// Which repetition of a view this row names: its copy's inside a component copy, its
    /// row otherwise. A view shown once is the same at every index (`LayerRenderer.snapshot`).
    var instance: Int { copyIndex ?? row }
}

extension StandardPatches {
    struct OrigamiSliderState: Sendable {
        var value: Double
        var lastInput: Double
        var base: Double
        var wasDown: Bool
        var tap: (start: Double, target: Double, time: Double)?
    }

    /// Origami's `VideoLayerPatchState`, with the last Video value seen standing in for the
    /// engine's dirty flag on that port.
    struct OrigamiVideoClockState: Sendable {
        var usesPlayerClock = false
        var playing = false
        var currentTime = 0.0
        var lastTime = 0.0
        var video: String?
    }

    static let origamiMedia: [PatchDefinition] = [
        VideoStream.definition,
        PatchDefinition(
            kind: "origamiVideoInfo", name: "Video Info", category: .media,
            summary: "Reads a video’s duration and current time from the previous frame.",
            inputs: [PortSpec(OrigamiLayerTarget.port, "Layer", .text, .text(""))],
            outputs: [PortSpec("duration", "Duration", .number), PortSpec("time", "Current Time", .number)]
        ),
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
                let name = "ai:camera-sample:\(ctx.mediaPath.key(ctx.text(3))):\(UUID().uuidString)"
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
                     PortSpec("quality", "Quality", .number, .number(1)), PortSpec("record", "Record Video", .bool)],
            outputs: [PortSpec("stream", "Stream", .text), PortSpec("image", "Image", .text),
                      PortSpec("video", "Video", .text)]
        ) { ctx in
            let running = ctx.runningCamera
            ctx.outputs[0] = .text(OrigamiCameraStream.stream(enabled: ctx.bool(0), camera: ctx.number(1), frame: ctx.text(2), running: running))
            var state = ctx.state as? OrigamiCameraStream.State ?? .init()
            let requested = OrigamiCameraStream.facing(ctx.number(1))
            let facing = running == nil || running == requested ? requested : nil
            // Disable releases the movie but cancels a still. Neither clears a good output.
            let held = ctx.bool(0) && ctx.inputs.indices.contains(5) && ctx.bool(5)
            if let video = state.recording.step(facing: facing, held: held, completion: ctx.cameraVideo) {
                ctx.outputs[2] = .text(video)
            }
            if ctx.bool(0), let facing {
                if state.image?.facing != facing {
                    state.image = nil
                } else if let name = ctx.cameraImage {
                    ctx.outputs[1] = .text(name)
                    state.image = nil
                }
                if ctx.pulse(3) {
                    let capture = OrigamiCameraStream.Capture(facing: facing)
                    state.image = capture
                    ctx.effects.append(.captureImage(capture.id, facing))
                }
            } else {
                state.image = nil
            }
            ctx.state = state.image == nil && state.recording.active == nil && state.recording.pending == nil ? nil : state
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
            // Cancellation follows the row. Pictures must outlive a restart or row reuse.
            let id = ctx.mediaPath.key(ctx.text(5))
            let name = "ai:map:\(id):\(UUID().uuidString)"
            ctx.outputs[0] = .text(name)
            ctx.effects.append(.mapSnapshot(id: id, name: name, center: ctx.point(0), span: ctx.point(1),
                                            size: .init(width: ctx.number(2), height: ctx.number(3)), showPOI: ctx.bool(4)))
        },
        PatchDefinition(
            kind: OrigamiSnapshot.kind, name: "Snapshot", category: .media,
            summary: "Captures the selected view when Sample pulses.",
            inputs: [PortSpec("layer", "Layer", .text), PortSpec("sample", "Sample", .pulse),
                     PortSpec("identity", "Identity", .text)],
            outputs: [PortSpec("image", "Image", .text)]
        ) { ctx in
            // SnapshotPatch.cpp: each loop index requests on its own Sample, cancelling the
            // request it still waited on, and captures the layer its Layer loop names at that
            // index (`layerPatchIndexPathFromLoop`); an empty Layer is the root. Image keeps the
            // last capture until the host completes the request (COMPLETED), and an error
            // (ERROR) empties it. An answer to a request the row no longer waits on is ignored.
            if ctx.pulse(1) {
                let request = OrigamiSnapshot.Request()
                ctx.state = request
                ctx.effects.append(.snapshot(layer: ctx.text(0), instance: ctx.mediaPath.instance, request: request.id))
            } else if let result = ctx.snapshotResult {
                ctx.outputs[0] = .text(result.succeeded ? OrigamiSnapshot.name(for: result.request) : "")
                ctx.state = nil
                ctx.tookSnapshotResult = true
            }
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
        // The runtime runs it over its whole loop (`OrigamiLocation.evaluate`), reading the
        // device only for rows that ask for it.
        PatchDefinition(
            kind: OrigamiLocation.kind, name: "Location Override", category: .device,
            summary: "Chooses the device location or a simulated location.",
            inputs: [PortSpec("override", "Override", .number, options: OrigamiLocation.presets.map(\.name)),
                     PortSpec("latitude", "Device Latitude", .number), PortSpec("longitude", "Device Longitude", .number)],
            outputs: [PortSpec("latitude", "Latitude", .number), PortSpec("longitude", "Longitude", .number),
                      PortSpec("name", "Name", .text)]
        ),
        PatchDefinition(
            kind: "origamiMicrophone", name: "Microphone Metering", category: .media,
            summary: "Passes live microphone readings to Audio Metering while Enable and Record are on. No audio is saved.",
            // Standalone Tango patches and older documents meter on Enable alone.
            // The Origami importer writes the source’s Record default explicitly.
            inputs: [PortSpec("enable", "Enable", .bool), PortSpec("spectrum", "Spectrum", .array),
                     PortSpec("level", "Level", .number), PortSpec("peak", "Peak", .number),
                     PortSpec("record", "Record", .bool, .bool(true))],
            outputs: [PortSpec("metering", "Metering", .array)]
        ) { ctx in
            OrigamiMicrophone.evaluate(&ctx, imported: false)
        },
        OrigamiAudioMetering.definition,
        OrigamiVideoMetering.definition,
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
                PortSpec("scrubbing", "Scrubbing", .bool), PortSpec("duration", "Duration", .number),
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
            ctx.outputs[3] = ctx.inputs[3]
        },
        // Origami's synchronous Video File clock: `_calculatePlayingTime` and
        // `VideoLayerPatch::evaluate` in xplat/diamond/Engine/Engine/builtins/video_patches.cpp
        // (Apache License 2.0, see LICENSE-Origami). Enable, Video and Rate pass through to
        // the video view, and Playing drives it, so the picture follows this time exactly.
        PatchDefinition(
            kind: "origamiVideoClock", name: "Video Clock", category: .media,
            summary: "Drives video from the prototype clock or the player. Scrubbing overrides both clocks.",
            inputs: [
                PortSpec("enabled", "Enable", .bool, .bool(true)),
                PortSpec("video", "Video", .text),
                PortSpec("play", "Play", .bool, .bool(true)),
                PortSpec("rate", "Rate", .number, .number(1)),
                PortSpec("loop", "Loop", .bool, .bool(true)),
                PortSpec("scrub", "Scrub", .bool),
                PortSpec("scrubTime", "Scrub Time", .number),
                PortSpec("duration", "Duration", .number),
                PortSpec("playback", "Playback", .number, .number(0)),
                PortSpec("playerTime", "Player Time", .number),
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
            state.usesPlayerClock = ctx.number(8).rounded(.towardZero) == 1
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
                if !scrub && state.usesPlayerClock {
                    currentTime = min(max(0, ctx.number(9)), duration)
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
