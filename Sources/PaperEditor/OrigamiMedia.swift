import Foundation
import PaperModel
import PaperEngine

nonisolated extension OrigamiGraph.SourcePort {
    var isFillStyle: Bool { tag == 26 || (tag == 0 && name.lowercased() == "fill style") }

    // LayerPorts in foundation/layer_ports.h. The three prototypes share the transport
    // controls, but not the resource, volume or choice of clock.
    nonisolated enum PlaybackInput {
        case enable, video, play, scrub, scrubTime, rate, loop, volume, playback, url

        var property: LayerProperty? {
            switch self {
            case .enable: .visible
            case .video: .video
            case .play: .playing
            case .rate: .playbackRate
            case .loop: .loops
            case .volume: .volume
            case .scrub, .scrubTime, .playback, .url: nil
            }
        }
    }

    func playbackInput(on builtin: UInt64) -> PlaybackInput? {
        switch tag {
        case 1: .enable
        case 23 where builtin == 7007, 505 where builtin == 7021: .video
        case 141: .play
        case 142: .scrub
        case 143: .scrubTime
        case 144: .rate
        case 145: .loop
        case 146 where builtin != 7021: .volume
        case 147 where builtin == 7007: .playback
        case 148 where builtin == 7012: .url
        case 0:
            switch name.lowercased() {
            case "enable", "visible": .enable
            case "video", "animation", "lottie", "lottie animation": builtin == 7012 ? nil : .video
            case "play", "playing": .play
            case "scrub": .scrub
            case "scrub time": .scrubTime
            case "rate", "playback rate": .rate
            case "loop": .loop
            case "volume" where builtin != 7021: .volume
            case "playback", "playback type": builtin == 7007 ? .playback : nil
            case "url" where builtin == 7012: .url
            default: nil
            }
        default: nil
        }
    }

    // LayerPorts::VideoOutputPortTags, also used by LottiePatch::Ports.
    var playbackOutput: String? {
        switch (tag, name) {
        case (1001, _), (0, "Current Time"): "time"
        case (1002, _), (0, "Duration"): "duration"
        case (1004, _), (0, "Natural Size"): "size"
        case (0, "Progress"): "progress"
        case (0, "Playing"): "playing"
        case (0, "Ended"): "ended"
        default: nil
        }
    }
}

nonisolated extension OrigamiGraph {
    func handlesMedia(_ source: SourcePatch) -> Bool {
        source.builtin == 7105 || isAccentColor(source) || isAudioMetering(source) || isLocation(source)
            || isMicrophone(source) || isCamera(source) || isVideoInfo(source) || isSnapshot(source)
    }

    private func isVideoInfo(_ source: SourcePatch) -> Bool {
        source.builtin == 7101 || (source.builtin == 0 && source.prototype == "builtin.layer.videoInfo")
    }

    /// Origami's Snapshot: builtin 7109 (SNAPSHOT in builtins_generated.h), prototype builtin.snapshot.
    private func isSnapshot(_ source: SourcePatch) -> Bool {
        source.builtin == 7109 || source.prototype == "builtin.snapshot"
    }

    /// SnapshotPatch::Ports (LayerID 100, Sample 2; Image 12) or, untagged, by name.
    private func snapshotPort(_ port: SourcePort, input: Bool) -> String? {
        switch (input, port.tag, port.name) {
        case (true, 100, _), (true, 0, "Layer"): "layer"
        case (true, 2, _), (true, 0, "Sample"): "sample"
        case (false, 12, _), (false, 0, "Image"): "image"
        default: nil
        }
    }

    private func isCamera(_ source: SourcePatch) -> Bool {
        source.builtin == 7103 || source.prototype == "builtin.camera"
    }

    // CameraPatch in media_capture_patches.cpp. Video (11) is a recording, not a still.
    private func cameraOutput(_ port: SourcePort) -> String? {
        switch (port.tag, port.name) {
        case (10, _), (0, "Stream"): "stream"
        case (11, _), (0, "Video"): "video"
        case (12, _), (0, "Image"): "image"
        default: nil
        }
    }

    /// Origami's Location: builtin 7113 (GPS in builtins_generated.h), prototype builtin.gps.
    func isLocation(_ source: SourcePatch) -> Bool {
        source.builtin == 7113 || source.prototype == "builtin.gps"
    }

    /// A Location port's Tango port, by LocationPatch::Ports (LocationOverride 1; Latitude 10,
    /// Longitude 11, LocationName 12) or, untagged, by name.
    func locationPort(_ port: SourcePort, input: Bool) -> String? {
        switch (input, port.tag, port.name) {
        case (true, 1, _), (true, 0, "Override"): "override"
        case (false, 10, _), (false, 0, "Latitude"): "latitude"
        case (false, 11, _), (false, 0, "Longitude"): "longitude"
        case (false, 12, _), (false, 0, "Name"): "name"
        default: nil
        }
    }

    private func isMicrophone(_ source: SourcePatch) -> Bool {
        source.builtin == 7104 || source.prototype == "builtin.microphone"
    }

    /// MicrophonePatch in media_capture_patches.cpp. Only untagged ports use names.
    private func microphonePort(_ port: SourcePort, input: Bool) -> String? {
        switch (input, port.tag, port.name) {
        case (true, 1, _), (true, 0, "Enable"): "enable"
        case (true, 3, _), (true, 0, "Record"): "record"
        case (false, 20, _), (false, 0, "Metering"): "metering"
        default: nil
        }
    }

    /// Origami's Audio Metering: builtin 7111 (AUDIO_METERING in builtins_generated.h).
    func isAudioMetering(_ source: SourcePatch) -> Bool {
        source.builtin == 7111 || source.prototype == "builtin.audioMetering"
    }

    /// An Audio Metering port's Tango port, by AudioMeteringPatch::Ports (Input 1,
    /// FrequencyRangeCount 2, OutputFormat 3; PeakPower 10, AveragePower 11) or, untagged,
    /// by name. Index (20) and Waveform Data (21) come out of loops (`connectMedia`).
    func audioMeteringPort(_ port: SourcePort, input: Bool) -> String? {
        switch (input, port.tag, port.name) {
        case (true, 1, _), (true, 0, "Metering"): "metering"
        case (true, 2, _), (true, 0, "Resolution"): "resolution"
        case (true, 3, _), (true, 0, "Format"): "format"
        case (false, 11, _), (false, 0, "Volume"): "volume"
        case (false, 10, _), (false, 0, "Peak Volume"): "peak"
        default: nil
        }
    }

    mutating func prepareMedia(pictures: [UInt64: OrigamiImageResource] = [:]) throws {
        for id in patchOrder {
            guard let source = patches[id] else { continue }
            if isAccentColor(source) {
                try prepareAccentColor(id, source)
                continue
            }
            if isVideoInfo(source) {
                var node = PatchNode(kind: "origamiVideoInfo", position: source.position ?? .zero,
                                     name: source.name.isEmpty ? nil : source.name)
                if let input = source.inputs.first(where: { $0.tag == 100 || ($0.tag == 0 && $0.name == "Layer") }) {
                    ports[id, default: [:]][input.id] = OrigamiLayerTarget.port
                    if let target = targets[input.id], target != 0 {
                        if let layer = layers[target] {
                            node.inputs[OrigamiLayerTarget.port] = .text(layer.id.uuidString)
                        } else {
                            node.inputs[OrigamiLayerTarget.port] = .text("missing")
                            warnings.append("“\(source.name)” names missing view \(target). Video Info keeps its cables.")
                        }
                    }
                }
                for output in source.outputs {
                    switch (output.tag, output.name) {
                    case (1001, _), (0, "Current Time"): ports[id, default: [:]][output.id] = "time"
                    case (1002, _), (0, "Duration"): ports[id, default: [:]][output.id] = "duration"
                    default: continue
                    }
                }
                nodes[id] = node
                continue
            }
            if source.builtin == 7105 {
                var node = PatchNode(kind: "origamiResourceInfo", position: source.position ?? .zero,
                                     name: source.name.isEmpty ? nil : source.name)
                node.inputs["pictures"] = .object(storedPictures(pictures, forLayer: false))
                if let input = source.inputs.first(where: { $0.tag == 100 || ($0.tag == 0 && $0.name == "Image") }) {
                    ports[id, default: [:]][input.id] = "image"
                    node.inputs["image"] = values[input.id] ?? input.defaultValue
                }
                for output in source.outputs {
                    switch (output.tag, output.name) {
                    case (1001, _), (0, "Size"): ports[id, default: [:]][output.id] = "size"
                    case (1002, _), (0, "Scale"): ports[id, default: [:]][output.id] = "scale"
                    case (1003, _), (0, "Name"): ports[id, default: [:]][output.id] = "name"
                    default: continue
                    }
                }
                nodes[id] = node
                continue
            }
            if source.builtin == 7019 { try prepareImageOutputs(id, resources: pictures) }
            if source.builtin == 7005, var layer = layers[id], var view = nodes[id] {
                let particlePorts: [String: String] = [
                    "Birthrate": "birthrate", "Lifetime": "lifetime",
                    "Velocity": "velocity", "Velocity Variance": "velocityVariance",
                    "Angle": "angle", "Angle Range": "angleRange",
                    "Acceleration": "acceleration",
                    "Size Range": "sizeRange", "Size Delta": "sizeDelta",
                    "Color Start": "colorStart", "Color End": "colorEnd",
                    "Random Seed": "randomSeed", "Scale": "scale",
                ]
                func number(_ name: String, _ fallback: Double) -> Double {
                    setting(name, on: id)?.numberValue ?? fallback
                }
                let acceleration = setting("Acceleration", on: id)?.pointValue ?? Point2(x: 0, y: 100)
                let settings = OrigamiParticleSettings(
                    birthrate: number("Birthrate", 50), lifetime: number("Lifetime", 2),
                    velocity: number("Velocity", 200), velocityVariance: number("Velocity Variance", 50),
                    angle: number("Angle", 90), angleRange: number("Angle Range", 45),
                    accelerationX: acceleration.x, accelerationY: acceleration.y,
                    sizeRange: number("Size Range", 0.5), sizeDelta: number("Size Delta", -0.01),
                    colorStart: setting("Color Start", on: id)?.colorValue ?? OrigamiParticleSettings.defaults.colorStart,
                    colorEnd: setting("Color End", on: id)?.colorValue ?? OrigamiParticleSettings.defaults.colorEnd,
                    randomSeed: number("Random Seed", 0), scale: number("Scale", 1)
                )
                var emitter = SceneObject(shape: .particles)
                emitter.values[OrigamiParticleSettings.markerKey] = .text("1")
                emitter.values["scatterMask"] = .text(settings.encoded)
                if let color = setting("Color Start", on: id) { emitter.values["color"] = color }
                var scene = SceneUse(objects: [emitter])
                scene.values["cameraOrthographic"] = .bool(true)
                // A Particle System has no Size port. Its origin emits particles; only the sprites have extent.
                layer.set(.size, .size(.zero))
                layer.scene = scene
                layers[id] = layer
                view.scene = [SceneEntry(id: emitter.id, name: emitter.name, shape: emitter.shape)]
                nodes[id] = view
                var controls = PatchNode(kind: "origamiParticleSettings",
                                         position: .init(x: view.position.x - 300, y: view.position.y),
                                         name: "Particle settings \(emitter.id)")
                controls.inputs["birthrate"] = .number(settings.birthrate)
                controls.inputs["lifetime"] = .number(settings.lifetime)
                controls.inputs["velocity"] = .number(settings.velocity)
                controls.inputs["velocityVariance"] = .number(settings.velocityVariance)
                controls.inputs["angle"] = .number(settings.angle)
                controls.inputs["angleRange"] = .number(settings.angleRange)
                controls.inputs["acceleration"] = .point(Point2(x: settings.accelerationX, y: settings.accelerationY))
                controls.inputs["sizeRange"] = .number(settings.sizeRange)
                controls.inputs["sizeDelta"] = .number(settings.sizeDelta)
                controls.inputs["colorStart"] = .color(settings.colorStart)
                controls.inputs["colorEnd"] = .color(settings.colorEnd)
                controls.inputs["randomSeed"] = .number(settings.randomSeed)
                controls.inputs["scale"] = .number(settings.scale)
                for input in source.inputs {
                    if let port = particlePorts[input.name] {
                        routedInputs[id, default: [:]][input.id] = .init(node: controls.id, port: port)
                    }
                }
                let clock = PatchNode(kind: "time", position: .init(x: view.position.x - 300, y: view.position.y + 180),
                                      name: "Particle clock \(emitter.id)")
                generated += [controls, clock]
                // ParticleLayerPatch's Effects (tag 39) already filter the view containing the sprites.
                warnings.append("“\(layer.name)” uses an editable particle emitter; its random variation is a deterministic approximation of Origami's.")
            }
            if source.builtin == 7020, var layer = layers[id], let view = nodes[id] {
                layer.kind = .image
                layers[id] = layer
                var map = PatchNode(kind: "origamiMap", position: view.position)
                map.inputs["identity"] = .text(map.id.uuidString)
                for input in source.inputs {
                    let name: String?
                    switch input.name {
                    case "Map Center": name = "center"
                    case "Map Span": name = "span"
                    case "Show POI": name = "showPOI"
                    default: name = nil
                    }
                    if let name {
                        routedInputs[id, default: [:]][input.id] = .init(node: map.id, port: name)
                        if let value = values[input.id] ?? input.defaultValue { map.inputs[name] = value }
                    }
                }
                generated.append(map)
            }
            let meters = isAudioMetering(source)
            let locates = isLocation(source)
            let microphone = isMicrophone(source)
            let snapshot = isSnapshot(source)
            let prototype = isCamera(source) ? "builtin.camera" : microphone ? "builtin.microphone"
                : snapshot ? "builtin.snapshot" : source.prototype
            let kind: String
            switch meters ? "builtin.audioMetering" : locates ? "builtin.gps" : prototype {
            case "builtin.microphone": kind = "origamiMicrophone"
            case "builtin.audioMetering": kind = OrigamiAudioMetering.kind
            // It reads the device itself, and only for rows whose Override is 0.
            case "builtin.gps": kind = OrigamiLocation.kind
            case "builtin.camera": kind = "camera"
            case "builtin.snapshot": kind = "origamiSnapshot"
            default: continue
            }
            var node = PatchNode(kind: kind, position: source.position ?? .zero, name: source.name.isEmpty ? nil : source.name)
            var mapped: [UInt64: String] = [:]
            if snapshot { node.inputs["identity"] = .text(node.id.uuidString) }
            // Both Sound and Raw Data default Record to off, unlike Tango’s direct meter.
            if microphone { node.inputs["record"] = .bool(false) }
            func mappedPort(_ port: SourcePort, input: Bool) -> String? {
                if microphone { return microphonePort(port, input: input) }
                if meters { return audioMeteringPort(port, input: input) }
                if locates { return locationPort(port, input: input) }
                if snapshot { return snapshotPort(port, input: input) }
                return nil
            }
            for port in source.inputs {
                guard let name = mappedPort(port, input: true) else { continue }
                mapped[port.id] = name
                // Metering names a source only through its cable; its literal is the empty path.
                if meters, name == "metering" { continue }
                if snapshot, name == "layer" {
                    // An unwritten Layer is IDInvalid, the empty path: the root. Under a cable a
                    // stored view is kept, so disconnecting the cable captures it again.
                    let cabled = connections.contains { $0.2 == id && $0.3 == port.id }
                    let stored = targets[port.id] ?? (valueTables[port.id] == nil ? 0 : nil)
                    let title = source.name.isEmpty ? source.prototype : source.name
                    if let stored, stored != 0, let layer = layers[stored] {
                        node.inputs[name] = .text(layer.id.uuidString)
                    } else if cabled {
                        continue
                    } else if stored == 0 {
                        node.inputs[name] = .text("")
                    } else {
                        node.inputs[name] = .text("missing")
                        warnings.append("“\(title)” captures a view that is not in the document. Its Snapshot captures nothing.")
                    }
                } else if let value = values[port.id] ?? port.defaultValue { node.inputs[name] = value }
            }
            for port in source.outputs {
                if let name = mappedPort(port, input: false) { mapped[port.id] = name }
            }
            if kind == "camera" {
                // Origami's Stream always names a stream, a placeholder while Enable is off or
                // Camera is not 0 or 1 (CameraPatch's Ports: Enable 1, CameraType 2, Quality 5,
                // Stream 10, in Engine/builtins/media_capture_patches.cpp). Quality reaches the
                // player's camera through the stream's requests (`DeviceEffect.cameraQuality`).
                var stream = PatchNode(kind: "origamiCameraStream", position: .init(x: node.position.x + 300, y: node.position.y))
                if !source.bodies.isEmpty { stream.origamiBodies = source.bodies }
                for port in source.inputs {
                    let name: String
                    if port.tag == 1 || (port.tag == 0 && port.name == "Enable") {
                        name = "enable"
                    } else if port.tag == 2 || (port.tag == 0 && port.name == "Camera") {
                        name = "camera"
                    } else if port.tag == 3 || (port.tag == 0 && port.name == "Record Video") {
                        name = "record"
                    } else if port.tag == 4 || (port.tag == 0 && port.name == "Capture Image") {
                        name = "capture"
                    } else if port.tag == 5 || (port.tag == 0 && port.name == "Quality") {
                        name = "quality"
                    } else {
                        continue
                    }
                    routedInputs[id, default: [:]][port.id] = .init(node: stream.id, port: name)
                    if let value = values[port.id] ?? port.defaultValue { stream.inputs[name] = value }
                }
                for port in source.outputs {
                    guard let name = cameraOutput(port) else { continue }
                    routedOutputs[id, default: [:]][port.id] = .init(node: stream.id, port: name)
                }
                generated.append(stream)
            }
            nodes[id] = node
            ports[id] = mapped
        }
        for (from, output, to, input) in connections {
            guard let camera = patches[from], isCamera(camera),
                  camera.outputs.contains(where: { $0.id == output && cameraOutput($0) == "stream" }),
                  let source = patches[to], source.builtin == 4006,
                  source.inputs.contains(where: { $0.id == input && $0.name == "Value" }),
                  var node = nodes[to] else { continue }
            node.kind = "origamiCameraSample"
            node.valueType = nil
            node.inputs["identity"] = .text(node.id.uuidString)
            for port in source.inputs {
                let mapped: String?
                switch port.name {
                case "Value": mapped = "value"
                case "Sample": mapped = "sample"
                case "Reset": mapped = "reset"
                default: mapped = nil
                }
                if let mapped {
                    ports[to, default: [:]][port.id] = mapped
                    if let value = values[port.id] ?? port.defaultValue { node.inputs[mapped] = value }
                }
            }
            for port in source.outputs { ports[to, default: [:]][port.id] = "value" }
            nodes[to] = node
        }
    }

    // ios.Slider measures the padded track, not the outer view. Keep the track, fill,
    // touch target and thumb as separate editable layers, as in the component graph.
    mutating func prepareSliders(cables: inout [Connection]) {
        for id in patchOrder {
            guard let source = patches[id], source.prototype == "ios.Slider",
                  var layer = layers[id], let view = nodes[id] else { continue }
            func part(_ name: String, width: Double, height: Double, kind: LayerKind = .view) -> Layer {
                var child = Layer(name: name, kind: kind)
                child.origamiTransform = true
                child.smoothCorners = false
                child.set(.anchor, .point(.init(x: 0.5, y: 0.5)))
                child.set(.size, .size(.init(width: width, height: height)))
                return child
            }
            let height = setting("Track Height", on: id)?.numberValue ?? 4
            let diameter = setting("Thumb Size", on: id)?.numberValue ?? 28
            var rail = part("Slider Track", width: 0, height: 44)
            rail.set(.widthMode, .text("Grow"))
            rail.set(.heightMode, .text("Grow"))
            var track = part("Track", width: 0, height: height)
            track.origamiRectangle = true
            track.set(.absolute, .bool(true))
            track.set(.widthMode, .text("Grow"))
            track.set(.cornerRadius, .number(99999))
            track.set(.fill, setting("Track Color", on: id) ?? .color(ColorValue(white: 0.75)))
            var fill = part("Fill", width: 0, height: height)
            fill.origamiRectangle = true
            fill.set(.anchor, .point(.init(x: 0, y: 0.5)))
            fill.set(.cornerRadius, .number(99999))
            fill.set(.fill, setting("Track Tint", on: id) ?? .color(ColorValue(white: 1)))
            var target = part("Thumb Touch Target", width: 44, height: 44)
            var shadow = part("Thumb Shadow", width: diameter, height: diameter)
            var thumb = part("Thumb", width: diameter, height: diameter)
            // ios.Slider centers the group's stroke but puts the rectangle's
            // stroke outside. Each shadow follows its own stroke centerline.
            shadow.origamiBorderPosition = .center
            thumb.origamiRectangle = true
            thumb.origamiBorderPosition = .outside
            thumb.set(.fill, setting("Thumb Color", on: id) ?? .color(ColorValue(white: 1)))
            func style(_ child: inout Layer, radius: Double, alpha: Double) {
                child.set(.cornerRadius, .number(999999))
                child.set(.strokeWidth, .number(0.5))
                child.set(.strokeColor, .color(ColorValue(white: 0, alpha: 0.04)))
                child.set(.shadowColor, .color(.black))
                child.set(.shadowOpacity, .number(alpha))
                child.set(.shadowRadius, .number(radius))
                child.set(.shadowOffset, .point(.init(x: 0, y: 3)))
            }
            style(&shadow, radius: 8, alpha: 0.15)
            style(&thumb, radius: 1, alpha: 0.06)
            shadow.children = [thumb]
            target.children = [shadow]
            rail.children = [track, fill, target]
            layer.set(.layout, .text("Stack"))
            layer.set(.axis, .text("Horizontal"))
            layer.set(.paddingHorizontal, .number(16))
            layer.set(.alignment, .text("Center"))
            layer.set(.spacing, .number(8))
            // Imported stacks flow in reverse paint order. An empty image is disabled
            // in the source, removing both its 24 points and the adjacent gap.
            layer.children.append(rail)

            let railNode = PatchNode.view(of: rail.id), trackNode = PatchNode.view(of: track.id)
            let fillNode = PatchNode.view(of: fill.id), targetNode = PatchNode.view(of: target.id)
            let shadowNode = PatchNode.view(of: shadow.id), thumbNode = PatchNode.view(of: thumb.id)
            var touch = PatchNode.interaction(on: target.id)
            touch.origamiInteraction = true
            var tap = PatchNode.interaction(on: rail.id)
            tap.origamiInteraction = true
            func at(_ column: Double, _ row: Double) -> Point2 {
                .init(x: view.position.x + column * 300, y: view.position.y + row * 264)
            }
            touch.position = at(-2, 0)
            tap.position = at(-2, 1)
            let disabled = PatchNode(kind: "value", position: at(-5, 0), name: "Disabled",
                                     inputs: ["value": setting("Disabled", on: id) ?? .bool(false)], valueType: .bool)
            let enabled = PatchNode(kind: "not", position: at(-4, 0))
            let tapEnabled = PatchNode(kind: "and", position: at(-3, 1), name: "Tap to Set",
                                       inputs: ["a": setting("Tap to Set", on: id) ?? .bool(false)])
            // Interaction resets its centred position to zero on the tap frame.
            let position = PatchNode(kind: "origamiDelayOne", position: at(-1, 1), valueType: .point)
            var slider = PatchNode(kind: "origamiSlider", position: view.position)
            for input in source.inputs {
                let destination: PortRef
                switch input.name {
                case "Track Color": destination = .init(node: trackNode.id, port: "fill")
                case "Track Tint": destination = .init(node: fillNode.id, port: "fill")
                case "Thumb Color": destination = .init(node: thumbNode.id, port: "fill")
                case "Progress": destination = .init(node: slider.id, port: "input")
                case "Disabled": destination = .init(node: disabled.id, port: "value")
                case "Tap to Set": destination = .init(node: tapEnabled.id, port: "a")
                case "Min Glyph", "Max Glyph":
                    var image = part(input.name, width: 24, height: 24, kind: .image)
                    image.set(.contentMode, .text("Fit"))
                    let minimum = input.name == "Min Glyph"
                    if minimum { layer.children.append(image) } else { layer.children.insert(image, at: 0) }
                    let row = minimum ? 2.0 : 3.0
                    let glyph = PatchNode.view(of: image.id, position: at(0, row))
                    let picture = PatchNode(kind: "value", position: at(-3, row), name: input.name,
                                            inputs: ["value": values[input.id] ?? input.defaultValue ?? .text("")], valueType: .text)
                    let length = PatchNode(kind: "textLength", position: at(-2, row))
                    let present = PatchNode(kind: "not", position: at(-1, row))
                    generated += [glyph, picture, length, present]
                    wire(picture, "value", glyph, "image")
                    wire(picture, "value", length, "text")
                    wire(length, "empty", present, "value")
                    wire(present, "result", glyph, "visible")
                    destination = .init(node: picture.id, port: "value")
                case "Thumb Size": destination = .init(node: slider.id, port: "thumbSize")
                case "Track Height": destination = .init(node: slider.id, port: "trackHeight")
                default: continue
                }
                routedInputs[id, default: [:]][input.id] = destination
                if destination.node == slider.id {
                    slider.inputs[destination.port] = values[input.id] ?? input.defaultValue
                }
            }
            layers[id] = layer
            for output in source.outputs where output.name == "Progress" || output.name == "Scrubbing" {
                routedOutputs[id, default: [:]][output.id] = .init(node: slider.id, port: output.name.lowercased())
            }
            generated += [railNode, trackNode, fillNode, targetNode, shadowNode, thumbNode,
                          disabled, enabled, tapEnabled, touch, tap, position, slider]
            func wire(_ from: PatchNode, _ out: String, _ to: PatchNode, _ input: String) {
                cables.append(.init(from: .init(node: from.id, port: out), to: .init(node: to.id, port: input)))
            }
            wire(disabled, "value", slider, "disabled")
            wire(disabled, "value", enabled, "value")
            wire(enabled, "result", touch, "enabled")
            wire(enabled, "result", tapEnabled, "b")
            wire(tapEnabled, "result", tap, "enabled")
            wire(tap, "tap", slider, "tap")
            wire(tap, "position", position, "value")
            wire(position, "value", slider, "tapPosition")
            wire(touch, "down", slider, "down")
            wire(touch, "drag", slider, "drag")
            wire(railNode, "frameWidth", slider, "width")
            wire(slider, "thumbX", targetNode, "x")
            wire(slider, "fillSize", fillNode, "size")
            wire(slider, "height", trackNode, "height")
            wire(slider, "thumb", shadowNode, "size")
            wire(slider, "thumb", thumbNode, "size")
        }
    }

    mutating func connectMedia(screen: Layer, cables: inout [Connection]) throws {
        for id in patchOrder {
            guard let source = patches[id], let node = nodes[id] else { continue }
            let prototype = isCamera(source) ? "builtin.camera" : isMicrophone(source) ? "builtin.microphone" : source.prototype
            switch isAudioMetering(source) ? "builtin.audioMetering" : prototype {
            case "builtin.microphone":
                let device = PatchNode(kind: "microphone", position: .init(x: node.position.x - 300, y: node.position.y))
                generated.append(device)
                for name in ["spectrum", "level", "peak"] {
                    cables.append(Connection(from: .init(node: device.id, port: name), to: .init(node: node.id, port: name)))
                }
            case "builtin.audioMetering":
                var loop = PatchNode(kind: "loopOverArray", position: .init(x: node.position.x + 300, y: node.position.y))
                loop.valueType = .number
                var indexLoop = PatchNode(kind: "loopOverArray", position: .init(x: node.position.x + 300, y: node.position.y + 120))
                indexLoop.valueType = .number
                generated += [loop, indexLoop]
                cables.append(Connection(from: .init(node: node.id, port: "bands"), to: .init(node: loop.id, port: "array")))
                cables.append(Connection(from: .init(node: node.id, port: "indices"), to: .init(node: indexLoop.id, port: "array")))
                // FFT 21 and FFTIndex 20, or untagged, by name.
                for port in source.outputs {
                    switch (port.tag, port.name) {
                    case (21, _), (0, "Waveform Data"): routedOutputs[id, default: [:]][port.id] = .init(node: loop.id, port: "value")
                    case (20, _), (0, "Index"): routedOutputs[id, default: [:]][port.id] = .init(node: indexLoop.id, port: "value")
                    default: break
                    }
                }
            case "builtin.camera":
                if let stream = routedOutputs[id]?.values.first?.node ?? routedInputs[id]?.values.first?.node {
                    cables.append(Connection(from: .init(node: node.id, port: "stream"), to: .init(node: stream, port: "frame")))
                }
            default: break
            }
            if source.builtin == 7005, let emitter = layers[id]?.scene?.objects.first,
               let clock = generated.first(where: { $0.kind == "time" && $0.name == "Particle clock \(emitter.id)" }) {
                if let controls = generated.first(where: { $0.kind == "origamiParticleSettings" && $0.name == "Particle settings \(emitter.id)" }) {
                    cables.append(Connection(from: .init(node: controls.id, port: "settings"),
                                             to: .init(node: node.id, port: SceneUse.portID(object: emitter.id, "scatterMask"))))
                }
                cables.append(Connection(from: .init(node: clock.id, port: "time"),
                                         to: .init(node: node.id, port: SceneUse.portID(object: emitter.id, "time"))))
            }
            if source.builtin == 7020, let center = source.inputs.first(where: { $0.name == "Map Center" }),
               let map = routedInputs[id]?[center.id]?.node {
                cables.append(Connection(from: .init(node: node.id, port: "frameWidth"), to: .init(node: map, port: "width")))
                cables.append(Connection(from: .init(node: node.id, port: "frameHeight"), to: .init(node: map, port: "height")))
                cables.append(Connection(from: .init(node: map, port: "image"), to: .init(node: node.id, port: "image")))
            }
            // An Image layer with a URL shows what its Image Info chooses: the loaded picture,
            // else Image (`prepareImageOutputs`).
            if source.builtin == 7019, let url = Self.imageURLPort(source), let info = routedInputs[id]?[url.id]?.node {
                cables.append(Connection(from: .init(node: info, port: OrigamiImageURL.pictureOutput),
                                         to: .init(node: node.id, port: LayerProperty.image.rawValue)))
            }
            if source.builtin == 7013 {
                try connectKeyframes1(id, source: source, node: node, cables: &cables)
                continue
            }
            guard source.builtin == 7007 || source.builtin == 7012 || source.builtin == 7019 || source.builtin == 7021,
                  let layer = layers[id] else { continue }
            // Fill Style (LayerPorts::ContentMode, tag 26) is a number in Origami and a named
            // Content Mode in Tango: a cable reaches the view through the adapter that names it.
            if let style = source.inputs.first(where: \.isFillStyle),
               connections.contains(where: { $0.2 == id && $0.3 == style.id }) {
                let kind = layer.kind == .image ? "origamiImageFillStyle" : "origamiVideoFillStyle"
                var adapter = PatchNode(kind: kind, position: .init(x: node.position.x - 300, y: node.position.y - 120))
                if let value = (values[style.id] ?? style.defaultValue)?.numberValue { adapter.inputs["style"] = .number(value) }
                generated.append(adapter)
                routedInputs[id, default: [:]][style.id] = .init(node: adapter.id, port: "style")
                cables.append(Connection(from: .init(node: adapter.id, port: "mode"),
                                         to: .init(node: node.id, port: LayerProperty.contentMode.rawValue)))
            }
            guard layer.kind.hasPlayhead else { continue }
            let time = PatchNode(kind: "videoTime", position: .init(x: node.position.x + 300, y: node.position.y), layerID: layer.id)
            generated.append(time)
            if source.builtin == 7012 {
                connectVideoStream(id, source: source, node: node, layer: layer, time: time, cables: &cables)
                continue
            }
            // Only Video File publishes LayerPorts::AudioMetering. HLS writes an
            // internal loop but does not list it among its three prototype outputs.
            if source.builtin == 7007,
               let output = source.outputs.first(where: {
                   $0.tag == 1005 || ($0.tag == 0 && $0.name == "Metering")
               }), connections.contains(where: { $0.0 == id && $0.1 == output.id })
                || componentOutputs.values.contains(where: { outputs in
                    outputs.values.contains { $0.patch == id && $0.port == output.id }
                }) {
                var reader = PatchNode(kind: OrigamiVideoMetering.kind,
                                       position: .init(x: time.position.x, y: time.position.y + 240), layerID: layer.id)
                if !source.bodies.isEmpty { reader.origamiBodies = source.bodies }
                generated.append(reader)
                routedOutputs[id, default: [:]][output.id] = .init(node: reader.id, port: "metering")
            }
            // Playback (LayerPorts::PlaybackType, tag 147): 0 is Synchronous, where Origami's
            // engine keeps the time; the default, Asynchronous, follows the player, as Tango's
            // own videos do.
            if source.builtin == 7007, let playbackType = source.inputs.first(where: { $0.playbackInput(on: source.builtin) == .playback }) {
                if connections.contains(where: { $0.2 == id && $0.3 == playbackType.id })
                    || (values[playbackType.id] ?? playbackType.defaultValue)?.numberValue == 0 {
                    connectVideoClock(id, source: source, node: node, time: time, cables: &cables)
                    continue
                }
            }
            var scrub = PatchNode(kind: "origamiVideoScrub", position: .init(x: node.position.x - 300, y: node.position.y))
            for output in source.outputs {
                guard let port = output.playbackOutput else { continue }
                // Keep both readings on the same side of a scrub feedback edge.
                let route: PortRef = switch port {
                case "time": .init(node: scrub.id, port: "currentTime")
                case "duration": .init(node: scrub.id, port: port)
                default: .init(node: time.id, port: port)
                }
                routedOutputs[id, default: [:]][output.id] = route
            }
            for input in source.inputs {
                let destination: String
                switch input.playbackInput(on: source.builtin) {
                case .scrub: destination = "scrub"
                case .scrubTime: destination = "time"
                default: continue
                }
                routedInputs[id, default: [:]][input.id] = .init(node: scrub.id, port: destination)
                scrub.inputs[destination] = values[input.id] ?? input.defaultValue
            }
            generated.append(scrub)
            cables.append(Connection(from: .init(node: time.id, port: "time"), to: .init(node: scrub.id, port: "playerTime")))
            cables.append(Connection(from: .init(node: time.id, port: "duration"), to: .init(node: scrub.id, port: "duration")))
            cables.append(Connection(from: .init(node: scrub.id, port: "time"), to: .init(node: node.id, port: "time")))
        }
    }

    /// HLSLayerPatch (video_patches.cpp) never uses Video File’s prototype clock or
    /// substitutes the scrub target for Current Time. All three outputs come from the player.
    private mutating func connectVideoStream(
        _ id: UInt64, source: SourcePatch, node: PatchNode, layer: Layer, time: PatchNode, cables: inout [Connection]
    ) {
        var stream = PatchNode(kind: "origamiVideoStream", position: .init(x: node.position.x - 300, y: node.position.y))
        for input in source.inputs {
            let port: String
            switch input.playbackInput(on: source.builtin) {
            case .url: port = "url"
            case .scrub: port = "scrub"
            case .scrubTime: port = "scrubTime"
            default: continue
            }
            routedInputs[id, default: [:]][input.id] = .init(node: stream.id, port: port)
            stream.inputs[port] = values[input.id] ?? input.defaultValue
        }
        generated.append(stream)
        for port in ["video", "time"] {
            cables.append(Connection(from: .init(node: stream.id, port: port), to: .init(node: node.id, port: port)))
        }
        for output in source.outputs {
            guard let port = output.playbackOutput, port == "time" || port == "duration" || port == "size" else { continue }
            routedOutputs[id, default: [:]][output.id] = .init(node: time.id, port: port)
        }
        warnings.append("“\(layer.name)” needs permission in the Video inspector for each public HTTPS stream. Shared players and snapshots don’t load streams. An invalid address stops playback. Speed is limited to 16×, and reverse playback and seeking depend on the stream.")
    }

    /// A cabled Playback can change clocks mid-flight. Both modes share the last
    /// time and playing state, as in VideoLayerPatch::evaluate.
    private mutating func connectVideoClock(
        _ id: UInt64, source: SourcePatch, node: PatchNode, time: PatchNode, cables: inout [Connection]
    ) {
        var clock = PatchNode(kind: "origamiVideoClock", position: .init(x: node.position.x - 300, y: node.position.y))
        for output in source.outputs {
            guard let port = output.playbackOutput else { continue }
            let usesClock = port == "time" || port == "duration" || port == "playing"
            routedOutputs[id, default: [:]][output.id] = .init(node: usesClock ? clock.id : time.id, port: port)
        }
        for input in source.inputs {
            let destination: String
            // Inputs the view itself reads, which reach it through the clock when cabled.
            var passesThrough = false
            switch input.playbackInput(on: source.builtin) {
            case .enable: destination = "enabled"; passesThrough = true
            case .video: destination = "video"; passesThrough = true
            case .play: destination = "play"
            case .rate: destination = "rate"
            case .loop: destination = "loop"
            case .scrub: destination = "scrub"
            case .scrubTime: destination = "scrubTime"
            case .playback: destination = "playback"
            default: continue
            }
            let connected = connections.contains(where: { $0.2 == id && $0.3 == input.id })
            if connected {
                if destination == "playback" {
                    cables.append(Connection(from: .init(node: time.id, port: "time"), to: .init(node: clock.id, port: "playerTime")))
                    clock.inputs["playback"] = values[input.id] ?? input.defaultValue ?? .number(1)
                }
                if passesThrough {
                    guard let viewPort = ports[id]?[input.id] else { continue }
                    cables.append(Connection(from: .init(node: clock.id, port: destination), to: .init(node: node.id, port: viewPort)))
                }
                routedInputs[id, default: [:]][input.id] = .init(node: clock.id, port: destination)
            }
            // Disconnecting a control restores its saved value. An uncabled video
            // lives on the view itself and needs no duplicate on the clock.
            if destination != "playback", destination != "video" || connected,
               let value = values[input.id] ?? input.defaultValue {
                let type: PortType = switch destination {
                case "video": .text
                case "rate", "scrubTime": .number
                default: .bool
                }
                clock.inputs[destination] = value.coerced(to: type)
            }
        }
        generated.append(clock)
        cables.append(Connection(from: .init(node: time.id, port: "duration"), to: .init(node: clock.id, port: "duration")))
        let drives: [(output: String, property: LayerProperty)] = [("time", .time), ("playing", .playing), ("rate", .playbackRate)]
        for (output, property) in drives {
            cables.append(Connection(from: .init(node: clock.id, port: output), to: .init(node: node.id, port: property.rawValue)))
        }
    }
}
