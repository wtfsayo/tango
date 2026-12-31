import Foundation
import PaperModel
import PaperEngine

nonisolated extension OrigamiGraph {
    func handlesMedia(_ source: SourcePatch) -> Bool {
        ["builtin.microphone", "builtin.audioMetering", "builtin.gps", "builtin.camera", "builtin.snapshot"].contains(source.prototype)
    }

    mutating func prepareMedia() throws {
        for id in patchOrder {
            guard let source = patches[id] else { continue }
            if source.builtin == 7005, var layer = layers[id], var view = nodes[id] {
                var emitter = SceneObject(shape: .particles)
                emitter.values["particle"] = .text("Sphere")
                emitter.values["spreadX"] = .number(4)
                emitter.values["spreadY"] = .number(4)
                emitter.values["spreadZ"] = .number(0.1)
                if let color = setting("Color Start", on: id) { emitter.values["color"] = color }
                if let image = setting("Image", on: id) { emitter.values["texture"] = image }
                var scene = SceneUse(objects: [emitter])
                scene.values["cameraOrthographic"] = .bool(true)
                layer.scene = scene
                layers[id] = layer
                view.scene = [SceneEntry(id: emitter.id, name: emitter.name, shape: emitter.shape)]
                nodes[id] = view
                var count = PatchNode(kind: "multiply", position: .init(x: view.position.x - 300, y: view.position.y))
                for input in source.inputs {
                    let port: String?
                    switch input.name {
                    case "Birthrate": port = "a"
                    case "Lifetime": port = "b"
                    default: port = nil
                    }
                    if let port {
                        routedInputs[id, default: [:]][input.id] = .init(node: count.id, port: port)
                        if let value = values[input.id] ?? input.defaultValue { count.inputs[port] = value }
                    }
                }
                let clock = PatchNode(kind: "time", position: .init(x: view.position.x - 300, y: view.position.y + 180),
                                      name: "Particle clock \(emitter.id)")
                generated += [count, clock]
                warnings.append("“\(layer.name)” uses a 3D particle emitter; its movement and appearance differ from Origami.")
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
            if source.prototype == "ios.Slider", var layer = layers[id], let view = nodes[id] {
                var track = Layer(name: "Track", kind: .view)
                track.set(.size, .size(.init(width: 300, height: 4)))
                track.set(.fill, .color(ColorValue(white: 0.75)))
                track.set(.cornerRadius, .number(2))
                track.set(.absolute, .bool(true))
                var thumb = Layer(name: "Thumb", kind: .ellipse)
                let size = setting("Thumb Size", on: id)?.numberValue ?? 28
                thumb.set(.size, .size(.init(width: size, height: size)))
                thumb.set(.fill, .color(ColorValue(white: 1)))
                thumb.set(.absolute, .bool(true))
                layer.children += [track, thumb]
                layers[id] = layer
                let trackNode = PatchNode.view(of: track.id)
                let thumbNode = PatchNode.view(of: thumb.id)
                var slider = PatchNode(kind: "origamiSlider", position: view.position)
                for input in source.inputs {
                    let port: String?
                    switch input.name {
                    case "Progress": port = "input"
                    case "Disabled": port = "disabled"
                    case "Thumb Size": port = "thumbSize"
                    default: port = nil
                    }
                    if let port {
                        routedInputs[id, default: [:]][input.id] = .init(node: slider.id, port: port)
                        if let value = values[input.id] ?? input.defaultValue { slider.inputs[port] = value }
                    }
                }
                for output in source.outputs {
                    if output.name == "Progress" { routedOutputs[id, default: [:]][output.id] = .init(node: slider.id, port: "progress") }
                    if output.name == "Scrubbing" { routedOutputs[id, default: [:]][output.id] = .init(node: slider.id, port: "scrubbing") }
                }
                generated += [trackNode, thumbNode, slider]
            }
            let kind: String
            switch source.prototype {
            case "builtin.microphone": kind = "origamiMicrophone"
            case "builtin.audioMetering": kind = "origamiAudioMeter"
            case "builtin.gps": kind = "origamiLocation"
            case "builtin.camera": kind = "camera"
            case "builtin.snapshot": kind = "origamiSnapshot"
            default: continue
            }
            var node = PatchNode(kind: kind, position: source.position ?? .zero, name: source.name.isEmpty ? nil : source.name)
            var mapped: [UInt64: String] = [:]
            let inputs: [String: String]
            let outputs: [String: String]
            switch source.prototype {
            case "builtin.microphone":
                inputs = ["Enable": "enable"]
                outputs = ["Metering": "metering"]
            case "builtin.audioMetering":
                inputs = ["Metering": "metering", "Resolution": "resolution", "Format": "format"]
                outputs = ["Volume": "volume", "Peak Volume": "peak"]
            case "builtin.gps":
                inputs = ["Override": "override"]
                outputs = ["Latitude": "latitude", "Longitude": "longitude", "Location Name": "name"]
            case "builtin.snapshot":
                inputs = ["Layer": "layer", "Sample": "sample"]
                outputs = ["Image": "image"]
                node.inputs["identity"] = .text(node.id.uuidString)
            default:
                inputs = ["Capture Image": "capture"]
                outputs = ["Image": "photo", "Stream": "stream"]
            }
            for port in source.inputs {
                guard let name = inputs[port.name] else { continue }
                mapped[port.id] = name
                if source.prototype == "builtin.snapshot", port.name == "Layer",
                   let target = targets[port.id], let layer = layers[target] {
                    node.inputs[name] = .text(layer.id.uuidString)
                } else if let value = values[port.id] ?? port.defaultValue { node.inputs[name] = value }
            }
            for port in source.outputs { if let name = outputs[port.name] { mapped[port.id] = name } }
            nodes[id] = node
            ports[id] = mapped
        }
        for (from, output, to, input) in connections {
            guard let camera = patches[from], camera.prototype == "builtin.camera",
                  camera.outputs.contains(where: { $0.id == output && $0.name == "Stream" }),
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

    mutating func connectMedia(screen: Layer, cables: inout [Connection]) throws {
        for id in patchOrder {
            guard let source = patches[id], let node = nodes[id] else { continue }
            switch source.prototype {
            case "ios.Slider":
                guard let layer = layers[id], layer.children.count >= 2,
                      let output = source.outputs.first(where: { $0.name == "Progress" }),
                      let slider = routedOutputs[id]?[output.id]?.node,
                      let track = generated.first(where: { $0.layerID == layer.children[layer.children.count - 2].id }),
                      let thumb = generated.first(where: { $0.layerID == layer.children.last?.id }) else { continue }
                let touch = PatchNode(kind: "interaction", position: .init(x: node.position.x - 300, y: node.position.y), layerID: layer.id)
                generated.append(touch)
                for name in ["down", "drag"] {
                    cables.append(Connection(from: .init(node: touch.id, port: name), to: .init(node: slider, port: name)))
                }
                cables.append(Connection(from: .init(node: node.id, port: "frameWidth"), to: .init(node: slider, port: "width")))
                cables.append(Connection(from: .init(node: node.id, port: "frameWidth"), to: .init(node: track.id, port: "width")))
                cables.append(Connection(from: .init(node: slider, port: "thumbX"), to: .init(node: thumb.id, port: "x")))
            case "builtin.microphone":
                let device = PatchNode(kind: "microphone", position: .init(x: node.position.x - 300, y: node.position.y))
                generated.append(device)
                for name in ["spectrum", "level", "peak"] {
                    cables.append(Connection(from: .init(node: device.id, port: name), to: .init(node: node.id, port: name)))
                }
            case "builtin.audioMetering":
                var loop = PatchNode(kind: "loopOverArray", position: .init(x: node.position.x + 300, y: node.position.y))
                loop.valueType = .number
                generated.append(loop)
                cables.append(Connection(from: .init(node: node.id, port: "bands"), to: .init(node: loop.id, port: "array")))
                for port in source.outputs {
                    if port.name == "Waveform Data" { routedOutputs[id, default: [:]][port.id] = .init(node: loop.id, port: "value") }
                    if port.name == "Index" { routedOutputs[id, default: [:]][port.id] = .init(node: loop.id, port: "index") }
                }
            case "builtin.gps":
                let device = PatchNode(kind: "location", position: .init(x: node.position.x - 300, y: node.position.y))
                generated.append(device)
                for name in ["latitude", "longitude"] {
                    cables.append(Connection(from: .init(node: device.id, port: name), to: .init(node: node.id, port: name)))
                }
            default: break
            }
            if source.builtin == 7005, let emitter = layers[id]?.scene?.objects.first,
               let birthrate = source.inputs.first(where: { $0.name == "Birthrate" }),
               let count = routedInputs[id]?[birthrate.id]?.node,
               let clock = generated.first(where: { $0.kind == "time" && $0.name == "Particle clock \(emitter.id)" }) {
                cables.append(Connection(from: .init(node: count, port: "result"),
                                         to: .init(node: node.id, port: SceneUse.portID(object: emitter.id, "count"))))
                cables.append(Connection(from: .init(node: clock.id, port: "time"),
                                         to: .init(node: node.id, port: SceneUse.portID(object: emitter.id, "time"))))
            }
            if source.builtin == 7020, let center = source.inputs.first(where: { $0.name == "Map Center" }),
               let map = routedInputs[id]?[center.id]?.node {
                cables.append(Connection(from: .init(node: node.id, port: "frameWidth"), to: .init(node: map, port: "width")))
                cables.append(Connection(from: .init(node: node.id, port: "frameHeight"), to: .init(node: map, port: "height")))
                cables.append(Connection(from: .init(node: map, port: "image"), to: .init(node: node.id, port: "image")))
            }
            guard source.builtin == 7007, let layer = layers[id] else { continue }
            let time = PatchNode(kind: "videoTime", position: .init(x: node.position.x + 300, y: node.position.y), layerID: layer.id)
            generated.append(time)
            for output in source.outputs {
                let name: String?
                switch output.name {
                case "Current Time": name = "time"
                case "Duration": name = "duration"
                case "Progress": name = "progress"
                case "Playing": name = "playing"
                case "Ended": name = "ended"
                default: name = nil
                }
                if let name { routedOutputs[id, default: [:]][output.id] = .init(node: time.id, port: name) }
            }
            var scrub = PatchNode(kind: "origamiVideoScrub", position: .init(x: node.position.x - 300, y: node.position.y))
            for input in source.inputs {
                let destination: String?
                switch input.name {
                case "Play": ports[id, default: [:]][input.id] = "playing"; destination = nil
                case "Rate": ports[id, default: [:]][input.id] = "playbackRate"; destination = nil
                case "Scrub": destination = "scrub"
                case "Scrub Time": destination = "time"
                default: destination = nil
                }
                if let destination {
                    routedInputs[id, default: [:]][input.id] = .init(node: scrub.id, port: destination)
                    if let value = values[input.id] ?? input.defaultValue { scrub.inputs[destination] = value }
                }
            }
            generated.append(scrub)
            cables.append(Connection(from: .init(node: scrub.id, port: "time"), to: .init(node: node.id, port: "time")))
        }
    }
}
