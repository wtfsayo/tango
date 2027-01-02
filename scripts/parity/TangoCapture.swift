import AppKit
import CoreFoundation
import CoreGraphics
 import Foundation
 import QuartzCore
 import PaperModel
import PaperEngine
import PaperRender
import PaperHost
@testable import PaperEditor

private enum CaptureError: LocalizedError, Sendable {
    case arguments(String)
    case schedule(String)
    case input(String)
    case geometry(String)
    case render(String)
    case source(String)
    case roundtrip(String)

    var errorDescription: String? {
        switch self {
        case let .arguments(message), let .schedule(message), let .input(message),
             let .geometry(message), let .render(message), let .source(message),
             let .roundtrip(message):
            return message
        }
    }
}

private enum ScheduledAction {
    case input(InputEvent)
    case location(latitude: Double, longitude: Double)
    case microphone(AudioReading)
}

private struct ScheduledEvent {
    let action: ScheduledAction
    let json: [String: Any]
}

private struct ScheduledFrame {
    let dt: Double
    let events: [ScheduledEvent]
}

private enum StateGroups {
    static let gestures: Set<UInt64> = [7500, 7504, 7502]
    static let animations: Set<UInt64> = [4004, 4014, 4015, 4027, 4063, 4009]
}

private enum Handle: Sendable {
    case layer, image, rgba
}

/// A gesture or animation Origami evaluates inside a container, as imported here.
private struct NestedSource: Sendable {
    let patch: UInt64
    /// The expanded instances around the copy, outermost first.
    let enclosing: [UInt64]
    /// Each output's path key, `<root>.<local>[.<local>…]:<definition port>`, with its port here.
    let outputs: [(key: String, id: UInt64, handle: Handle?)]
}

private struct SourceIdentity: Sendable {
    let rootPatches: [UInt64]
    let layerSources: [LayerID: String]
    let builtins: [UInt64: UInt64]
    let outputs: [UInt64: [(id: UInt64, handle: Handle?)]]
    let snapshotSources: [String: UInt64]
    let nodes: [UInt64: PatchNode]
    let ports: [UInt64: [UInt64: String]]
    let routedOutputs: [UInt64: [UInt64: PortRef]]
    let nested: [NestedSource]
    /// Path keys of gesture and animation outputs in bodies Tango replaces or cannot expand.
    let skipped: [String]
    /// Path keys more than one copy claims. None of them is a value.
    let ambiguous: Set<String>
    /// The view each expanded instance's copies repeat with.
    let instanceLayers: [UInt64: LayerID]
    /// A nested gesture's target has no place in the report.
    let nestedGestures: Bool
    /// A container's body is not in the file or lies past the walk's bounds.
    let opaque: Bool
}

private struct PortBinding {
    let key: String
    let output: PortRef?
    let handle: Handle?
}

private struct NestedBinding {
    let key: String
    let output: PortRef?
    let handle: Handle?
    /// For each instance around the copy, the cabled Component Inputs that repeat it.
    let containers: [[PortRef]]
}

private struct FrameReport {
    let ports: [String: Any]
    let gestures: [[String: Any]]
    let animations: [[String: Any]]
    let unavailable: [String]
}

@main
struct TangoCapture {
    private static let frameRate60 = 1.0 / 60.0

    @MainActor
    static func main() throws {
        _ = NSApplication.shared
        var arguments = CommandLine.arguments
        let composited = arguments.count > 4 && arguments.last == "--composited"
        if composited { arguments.removeLast() }
        guard arguments.count == 4 || (arguments.count == 5 && arguments[4] == "--srgb") else {
            throw CaptureError.arguments("usage: tango-capture input.origami schedule.json NEW_OUTPUT_DIR [--srgb] [--composited]")
        }
        let srgb = arguments.count == 5
        let compositor = composited ? TangoCompositor() : nil
        if composited && compositor == nil { throw CaptureError.render("Metal compositor unavailable") }
        let input = URL(fileURLWithPath: arguments[1])
        guard input.pathExtension.lowercased() == "origami" else {
            throw CaptureError.arguments("input must be an .origami document: \(arguments[1])")
        }
        let scheduleURL = URL(fileURLWithPath: arguments[2])
        let outputDirectory = URL(fileURLWithPath: arguments[3], isDirectory: true)
        let seed = try paritySeedFromEnvironment()
        let schedule = try parseSchedule(scheduleURL)
        try prepareOutputDirectory(outputDirectory)
        let loaded = try loadImported(input, sourceProfile: srgb ? .sRGB : nil)
        let source = loaded.source
        // A killed renderer can leave its package behind. Keep it in the private
        // invocation, outside the frame directory that the parent validates.
        let scratch = outputDirectory.deletingLastPathComponent()
            .appendingPathComponent("reopen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            do { try FileManager.default.removeItem(at: scratch) }
            catch { fputs("Could not remove the reopened package: \(error)\n", stderr) }
        }
        let packageURL = scratch.appendingPathComponent("document.tango", isDirectory: true)
        // Atomic replacement would stage it outside the private directory.
        try loaded.package.fileWrapper().write(to: packageURL, options: [], originalContentsURL: nil)
        let package = try DocumentPackage(contentsOf: packageURL)
        guard package.document.graph.connections == loaded.package.document.graph.connections else {
            throw CaptureError.roundtrip("reopening the document package changed its connections")
        }
        let host = PrototypeHost(
            package: package, registry: parityRegistry(for: package, seed: seed),
            sendsRequests: false, reachesLocalNetwork: false, startsAtOnce: false
        )
        // Foundation can ignore TMPDIR under sandbox-exec. Render from the private
        // package instead of writing another copy of the movie to the host cache.
        let assets = packageURL.appendingPathComponent(DocumentPackage.assetsDirectoryName, isDirectory: true)
        host.renderer.videoURL = { source in
            guard package.assets[source] != nil else { return nil }
            return assets.appendingPathComponent(source)
        }
        let runtime = host.runtime
        let bindings = makePortBindings(
            source: source, document: package.document, registry: host.registry
        )
        let nestedBindings = makeNestedBindings(
            source: source, document: package.document, registry: host.registry
        )
        let gestureLayers = makeGestureLayers(source: source, document: package.document)
        var layoutSize: Size2?
        for (index, frame) in schedule.enumerated() {
            let dt = try actualDelta(for: frame.dt, index: index)
            try autoreleasepool {
                var focusConsumed = false
                for (eventIndex, event) in frame.events.enumerated() {
                    switch event.action {
                    case let .input(input):
                        switch input {
                        case .text:
                            guard runtime.isEditingText, !focusConsumed else {
                                throw CaptureError.input(
                                    "frame \(index) event \(eventIndex): text requires a focused field"
                                )
                            }
                        case .submit:
                            guard runtime.isEditingText, !focusConsumed else {
                                throw CaptureError.input(
                                    "frame \(index) event \(eventIndex): submit requires a focused field"
                                )
                            }
                            focusConsumed = true
                        default:
                            break
                        }
                        host.send(input)
                        if case let .touchBegan(id, _) = input {
                            // OrigamiCapture supplies an ordinary click throughout this touch.
                            host.send(.touchForce(id: id, 1))
                        }
                    case let .microphone(reading):
                        reading.publishMicrophone(to: runtime)
                    case let .location(latitude, longitude):
                        runtime.setDevice("location.latitude", .number(latitude))
                        runtime.setDevice("location.longitude", .number(longitude))
                        runtime.setDevice("location.available", .bool(true))
                    }
                }
                host.tick(of: dt)
                let current = runtime.resolved.size
                try validateScreen(current, context: "frame \(index) screen")
                if layoutSize.map({ $0 != current }) ?? true {
                    layoutSize = current
                    try layout(host: host, size: current)
                }
                host.renderCurrent()
                let width = Int(current.width.rounded())
                let height = Int(current.height.rounded())
                let image: CGImage?
                if let compositor {
                    image = compositor.picture(host: host, width: width, height: height)
                } else {
                    image = host.picture(scale: 1)
                }
                let rgba = try renderRGBA(image: image, width: width, height: height, index: index)
                let layers = try layerReport(
                    runtime.resolved, renderer: host.renderer, sources: source.layerSources, context: "frame \(index)"
                )
                let report = makeFrameReport(
                    runtime: runtime, source: source, bindings: bindings,
                    nestedBindings: nestedBindings, gestureLayers: gestureLayers
                )
                let object: [String: Any] = [
                    "width": width,
                    "height": height,
                    "dt": dt,
                    "events": frame.events.map(\.json),
                    "layers": layers,
                    "ports": report.ports,
                    "gestures": report.gestures,
                    "animations": report.animations,
                    "unavailable": report.unavailable,
                ]
                guard JSONSerialization.isValidJSONObject(object) else {
                    throw CaptureError.render("frame \(index): report is not valid JSON")
                }
                let json = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
                try rgba.write(to: outputDirectory.appendingPathComponent("\(index).rgba"), options: .withoutOverwriting)
                try json.write(to: outputDirectory.appendingPathComponent("\(index).json"), options: .withoutOverwriting)
            }
        }
    }

    private static func paritySeedFromEnvironment() throws -> UInt32? {
        guard let raw = ProcessInfo.processInfo.environment["TANGO_PARITY_SEED"] else {
            return nil
        }
        guard !raw.isEmpty, raw.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
              let seed = UInt32(raw) else {
            throw CaptureError.arguments(
                "TANGO_PARITY_SEED must be an unsigned decimal 0..4294967295, got \(raw)"
            )
        }
        return seed
    }

    @MainActor
    private static func parityRegistry(for package: DocumentPackage, seed: UInt32?) -> PatchRegistry {
        var registry = PrototypeHost.registry(for: package)
        if let seed {
            tango_parity_random_seed(seed)
            registry.register(.origamiRandom { tango_parity_random_unit() })
        }
        return registry
    }

    @MainActor
    private static func prepareOutputDirectory(_ url: URL) throws {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw CaptureError.arguments("output path is not a directory: \(url.path)")
            }
            let contents = try fileManager.contentsOfDirectory(atPath: url.path)
            guard contents.isEmpty else {
                throw CaptureError.arguments("output directory must be new or empty: \(url.path)")
            }
        } else {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    @MainActor
    private static func parseSchedule(_ url: URL) throws -> [ScheduledFrame] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw CaptureError.schedule("cannot read schedule: \(error)")
        }
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw CaptureError.schedule("invalid schedule JSON: \(error)")
        }
        guard let list = raw as? [Any], !list.isEmpty else {
            throw CaptureError.schedule("schedule must be a non-empty array of frames")
        }
        var frames: [ScheduledFrame] = []
        frames.reserveCapacity(list.count)
        var activeTouches = Set<Int>()
        for (frameIndex, item) in list.enumerated() {
            guard let frameObject = item as? [String: Any] else {
                throw CaptureError.schedule("frame \(frameIndex) is not an object")
            }
            guard Set(frameObject.keys) == Set(["dt", "events"]) else {
                throw CaptureError.schedule("frame \(frameIndex) must have exactly dt and events")
            }
            let dt = try number(frameObject["dt"], name: "frame \(frameIndex).dt")
            guard dt > 0 else {
                throw CaptureError.schedule("frame \(frameIndex).dt must be positive")
            }
            if frameIndex == 0 {
                guard abs(dt - frameRate60) <= 1e-12 else {
                    throw CaptureError.schedule("frame 0 dt must be 1/60, got \(dt)")
                }
            }
            guard let rawEvents = frameObject["events"] as? [Any] else {
                throw CaptureError.schedule("frame \(frameIndex).events must be an array")
            }
            if frameIndex == 0, !rawEvents.isEmpty {
                throw CaptureError.schedule("frame 0 must have no events")
            }
            var events: [ScheduledEvent] = []
            events.reserveCapacity(rawEvents.count)
            for (eventIndex, item) in rawEvents.enumerated() {
                let context = "frame \(frameIndex) event \(eventIndex)"
                guard let eventObject = item as? [String: Any],
                      let kind = eventObject["kind"] as? String else {
                    throw CaptureError.input("\(context): event must be an object with a string kind")
                }
                switch kind {
                case "down", "move", "up":
                    guard Set(eventObject.keys) == Set(["kind", "id", "x", "y"]) else {
                        throw CaptureError.input("\(context): \(kind) must have exactly kind, id, x, y")
                    }
                    let id = try positiveInteger(eventObject["id"], name: "\(context).id")
                    let x = try number(eventObject["x"], name: "\(context).x")
                    let y = try number(eventObject["y"], name: "\(context).y")
                    let point = Point2(x: x, y: y)
                    let input: InputEvent
                    switch kind {
                    case "down":
                        guard activeTouches.insert(id).inserted else {
                            throw CaptureError.input("\(context): touch \(id) is already down")
                        }
                        input = .touchBegan(id: id, point)
                    case "move":
                        guard activeTouches.contains(id) else {
                            throw CaptureError.input("\(context): touch \(id) is not down")
                        }
                        input = .touchChanged(id: id, point)
                    default:
                        guard activeTouches.remove(id) != nil else {
                            throw CaptureError.input("\(context): touch \(id) is not down")
                        }
                        input = .touchEnded(id: id, point)
                    }
                    events.append(ScheduledEvent(
                        action: .input(input), json: ["kind": kind, "id": id, "x": x, "y": y]
                    ))
                case "keyDown", "keyUp":
                    guard Set(eventObject.keys) == Set(["kind", "key"]) else {
                        throw CaptureError.input("\(context): \(kind) must have exactly kind and key")
                    }
                    guard let key = eventObject["key"] as? String, !key.isEmpty else {
                        throw CaptureError.input("\(context): \(kind).key must be a non-empty string")
                    }
                    let input: InputEvent = kind == "keyDown" ? .keyDown(key) : .keyUp(key)
                    events.append(ScheduledEvent(
                        action: .input(input), json: ["kind": kind, "key": key]
                    ))
                case "microphone":
                    guard Set(eventObject.keys) == ["kind", "level", "peak", "spectrum"],
                          let bins = eventObject["spectrum"] as? [Any], (1...AudioReading.points).contains(bins.count) else {
                        throw CaptureError.input("\(context): expected level, peak and 1 to \(AudioReading.points) spectrum bins")
                    }
                    let level = try number(eventObject["level"], name: "level")
                    let peak = try number(eventObject["peak"], name: "peak")
                    let spectrum = try bins.map { try number($0, name: "spectrum bin") }
                    guard (0...1).contains(level), (0...1).contains(peak),
                          spectrum.allSatisfy({ (0...1).contains($0) }) else {
                        throw CaptureError.input("\(context): microphone readings must be between 0 and 1")
                    }
                    let reading = AudioReading(level: level, peak: peak, spectrum: spectrum)
                    events.append(ScheduledEvent(action: .microphone(reading), json: eventObject))
                case "location":
                    guard Set(eventObject.keys) == Set(["kind", "latitude", "longitude"]) else {
                        throw CaptureError.input(
                            "\(context): location must have exactly kind, latitude, longitude"
                        )
                    }
                    let latitude = try number(eventObject["latitude"], name: "\(context).latitude")
                    let longitude = try number(eventObject["longitude"], name: "\(context).longitude")
                    guard latitude >= -90, latitude <= 90 else {
                        throw CaptureError.input("\(context).latitude must be between -90 and 90")
                    }
                    guard longitude >= -180, longitude <= 180 else {
                        throw CaptureError.input("\(context).longitude must be between -180 and 180")
                    }
                    events.append(ScheduledEvent(
                        action: .location(latitude: latitude, longitude: longitude),
                        json: ["kind": kind, "latitude": latitude, "longitude": longitude]
                    ))
                case "text":
                    guard Set(eventObject.keys) == Set(["kind", "text"]) else {
                        throw CaptureError.input("\(context): text must have exactly kind and text")
                    }
                    guard let text = eventObject["text"] as? String, !text.isEmpty else {
                        throw CaptureError.input("\(context): text.text must be a non-empty string")
                    }
                    events.append(ScheduledEvent(
                        action: .input(.text(text)), json: ["kind": kind, "text": text]
                    ))
                case "submit":
                    guard Set(eventObject.keys) == Set(["kind"]) else {
                        throw CaptureError.input("\(context): submit must have only kind")
                    }
                    events.append(ScheduledEvent(action: .input(.submit), json: ["kind": kind]))
                case "hover":
                    guard Set(eventObject.keys) == Set(["kind", "x", "y"]) else {
                        throw CaptureError.input("\(context): hover must have exactly kind, x, y")
                    }
                    let x = try number(eventObject["x"], name: "\(context).x")
                    let y = try number(eventObject["y"], name: "\(context).y")
                    events.append(ScheduledEvent(
                        action: .input(.hover(Point2(x: x, y: y))),
                        json: ["kind": kind, "x": x, "y": y]
                    ))
                case "hoverEnd":
                    guard Set(eventObject.keys) == Set(["kind"]) else {
                        throw CaptureError.input("\(context): hoverEnd must have only kind")
                    }
                    events.append(ScheduledEvent(
                        action: .input(.hover(nil)), json: ["kind": kind]
                    ))
                default:
                    throw CaptureError.input("\(context): unhandled event kind \(kind)")
                }
            }
            frames.append(ScheduledFrame(dt: dt, events: events))
        }
        return frames
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    @MainActor
    private static func number(_ value: Any?, name: String) throws -> Double {
        guard let number = value as? NSNumber, !isBoolean(number) else {
            throw CaptureError.input("\(name) must be a number")
        }
        let result = number.doubleValue
        guard result.isFinite else {
            throw CaptureError.input("\(name) must be finite")
        }
        return result
    }

    @MainActor
    private static func positiveInteger(_ value: Any?, name: String) throws -> Int {
        guard let number = value as? NSNumber, !isBoolean(number) else {
            throw CaptureError.input("\(name) must be a positive integer")
        }
        let result = number.doubleValue
        guard result.isFinite, result >= 1, result <= 9_007_199_254_740_991,
              result == result.rounded() else {
            throw CaptureError.input("\(name) must be a positive integer")
        }
        return Int(result)
    }

    @MainActor
    private static func actualDelta(for dt: Double, index: Int) throws -> Double {
        if index == 0 { return frameRate60 }
        let rounded = (dt * 1_000_000_000.0).rounded() / 1_000_000_000.0
        guard rounded.isFinite, rounded > 0 else {
            throw CaptureError.schedule("frame \(index) dt rounds to a non-positive step")
        }
        return rounded
    }

    @MainActor
    private static func validateScreen(_ size: Size2, context: String) throws {
        guard size.width.isFinite, size.height.isFinite,
              size.width >= 1, size.height >= 1,
              size.width <= 8192, size.height <= 8192,
              abs(size.width - size.width.rounded()) <= 1e-9,
              abs(size.height - size.height.rounded()) <= 1e-9 else {
            throw CaptureError.geometry(
                "\(context): screen must be whole points between 1 and 8192, got \(size.width) x \(size.height)"
            )
        }
    }

    @MainActor
    private static func layout(host: PrototypeHost, size: Size2) throws {
        host.layout(
            in: CGRect(x: 0, y: 0, width: size.width, height: size.height),
            fills: true, backingScale: 1
        )
        guard abs(host.scale - 1) <= 1e-9,
              abs(host.origin.x) <= 1e-9, abs(host.origin.y) <= 1e-9 else {
            throw CaptureError.geometry(
                "screen \(size.width) x \(size.height) did not fit at 1 pixel per point"
            )
        }
    }

    @MainActor
    private static func renderRGBA(image: CGImage?, width: Int, height: Int, index: Int) throws -> Data {
        guard let image else {
            throw CaptureError.render("frame \(index): picture failed")
        }
        guard image.width == width, image.height == height else {
            throw CaptureError.render(
                "frame \(index): picture is \(image.width)x\(image.height), expected \(width)x\(height)"
            )
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw CaptureError.render("frame \(index): sRGB color space unavailable")
        }
        let bytesPerRow = width * 4
        var data = Data(count: bytesPerRow * height)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: bytesPerRow, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else {
            throw CaptureError.render("frame \(index): could not create the RGBA bitmap")
        }
        return data
    }

    @MainActor
    private static func layerReport(
        _ root: ResolvedLayer, renderer: LayerRenderer, sources: [LayerID: String], context: String
    ) throws -> [[String: Any]] {
        var result: [[String: Any]] = []
        func append(_ live: CALayer, name: String, source: String, instance: Int, opacity: Double,
                    resolved: ResolvedLayer? = nil) throws {
            let position = live.position
            let bounds = live.bounds.size
            let anchor = live.anchorPoint
            let scale = resolved?.scaleAxes ?? SIMD3(repeating: 1)
            // Match OrigamiCapture's single-rounded subtraction from the rendered pivot position.
            let values: [String: Double] = [
                "x": Double(position.x).addingProduct(-Double(bounds.width), Double(anchor.x)),
                "y": Double(position.y).addingProduct(-Double(bounds.height), Double(anchor.y)),
                "z": resolved?.positionZ ?? Double(live.zPosition),
                "width": Double(bounds.width), "height": Double(bounds.height), "opacity": opacity,
                "pivotX": Double(anchor.x), "pivotY": Double(anchor.y), "pivotZ": resolved?.pivotZ ?? Double(live.anchorPointZ),
                "rotationX": resolved?.rotationX ?? 0, "rotationY": resolved?.rotationY ?? 0, "rotationZ": resolved?.rotation ?? 0,
                "scaleX": scale.x, "scaleY": scale.y, "scaleZ": scale.z,
            ]
            for (key, value) in values where !value.isFinite {
                throw CaptureError.geometry("\(context): layer \(name).\(key) is not finite")
            }
            var record: [String: Any] = values
            record["name"] = name
            record["source"] = source
            record["instance"] = instance
            result.append(record)
        }
        func walk(_ layer: ResolvedLayer) throws {
            // The renderer sanitizes nonfinite inputs. Keep rejecting them before reading its geometry.
            let origin = layer.origin
            let size = layer.size
            let pivot = layer.pivot
            guard origin.x.isFinite, origin.y.isFinite, size.width.isFinite, size.height.isFinite,
                  pivot.x.isFinite, pivot.y.isFinite else {
                throw CaptureError.geometry("\(context): layer \(layer.name) has nonfinite geometry")
            }
            // Masks need not be sublayers, and hidden copies leave gaps in the instance indices.
            guard let live = renderer.layer(for: layer.id, instance: layer.instance) else {
                throw CaptureError.geometry("\(context): no rendered layer for \(layer.name) instance \(layer.instance)")
            }
            try append(live, name: layer.name, source: sources[layer.id] ?? "", instance: layer.instance,
                       opacity: layer.opacity, resolved: layer)
            if layer.isPage, let push = renderer.importedPushLayers(for: layer.id, instance: layer.instance) {
                for (part, opacity) in [(push.backdrop, push.backdropOpacity), (push.shadow, push.shadowOpacity),
                                        (push.fill, push.fillOpacity)] {
                    guard let name = part.name, CATransform3DIsIdentity(part.transform) else {
                        throw CaptureError.geometry("\(context): unnamed or transformed push decoration on \(layer.name)")
                    }
                    try append(part, name: name, source: "", instance: layer.instance, opacity: opacity)
                }
            }
            for child in layer.paintOrder { try walk(child) }
        }
        for child in root.paintOrder { try walk(child) }
        return result
    }

    nonisolated private static func loadImported(
        _ url: URL, sourceProfile: OrigamiImport.SourceProfile?
    ) throws -> (package: DocumentPackage, source: SourceIdentity) {
        var captured: SourceIdentity?
        let result = try PrototypeImport.load(url, sourceProfile: sourceProfile, observer: { graph in
            let root = graph.rootPatches
            let rootIDs = root.keys.sorted()
            var outputs: [UInt64: [(id: UInt64, handle: Handle?)]] = [:]
            var snapshotSources: [String: UInt64] = [:]
            var builtins: [UInt64: UInt64] = [:]
            outputs.reserveCapacity(rootIDs.count)
            builtins.reserveCapacity(rootIDs.count)
            // The original port distinguishes text handles and determines the reference's VEC4 shape.
            func handle(_ port: OrigamiGraph.SourcePort) -> Handle? {
                switch (port.type, port.subtype) {
                case (13, 1): return .layer
                case (7, _): return .image
                // OrigamiCapture emits Position, Edges and Corner Radius as arrays, all other VEC4s as RGBA.
                case (3, 1), (3, 12), (3, 13): return nil
                case (3, _), (30, _): return .rgba
                default: return nil
                }
            }
            for id in rootIDs {
                guard let patch = root[id] else { continue }
                outputs[id] = patch.outputs.map { ($0.id, handle($0)) }
                if patch.prototype == "builtin.snapshot", let node = graph.nodes[id],
                   node.kind == "origamiSnapshot", node.inputs["identity"] == .text(node.id.uuidString) {
                    snapshotSources[node.id.uuidString] = id
                }
                builtins[id] = patch.builtin
            }
            guard let trace = graph.trace else { return }
            func key(_ path: [UInt64], _ port: UInt64) -> String {
                path.map { String($0) }.joined(separator: ".") + ":" + String(port)
            }
            var nested: [NestedSource] = []
            var skipped: [String] = []
            var claims: [String: Int] = [:]
            var instanceLayers: [UInt64: LayerID] = [:]
            var nestedGestures = false
            for (id, path) in trace.paths.sorted(by: { $0.key < $1.key }) {
                guard let patch = graph.patches[id] else { continue }
                let gesture = StateGroups.gestures.contains(patch.builtin)
                guard gesture || StateGroups.animations.contains(patch.builtin) else { continue }
                if gesture { nestedGestures = true }
                let enclosing = trace.enclosing[id] ?? []
                for instance in enclosing { instanceLayers[instance] = graph.layers[instance]?.id }
                // An expanded copy's fresh port stands for the definition's; a group member keeps its own.
                let ports = patch.outputs.map { port -> (key: String, id: UInt64, handle: Handle?) in
                    let output = key(path, trace.ports[port.id] ?? port.id)
                    claims[output, default: 0] += 1
                    return (output, port.id, handle(port))
                }
                nested.append(NestedSource(patch: id, enclosing: enclosing, outputs: ports))
            }
            for entry in trace.skipped {
                let gesture = StateGroups.gestures.contains(entry.builtin)
                guard gesture || StateGroups.animations.contains(entry.builtin) else { continue }
                if gesture { nestedGestures = true }
                for port in entry.outputs {
                    let output = key(entry.path, port)
                    claims[output, default: 0] += 1
                    skipped.append(output)
                }
            }
            var layerSources: [LayerID: String] = [:]
            for id in rootIDs {
                if let layer = graph.layers[id] { layerSources[layer.id] = String(id) }
            }
            captured = SourceIdentity(
                rootPatches: rootIDs,
                layerSources: layerSources,
                builtins: builtins,
                outputs: outputs,
                snapshotSources: snapshotSources,
                nodes: graph.nodes,
                ports: graph.ports,
                routedOutputs: graph.routedOutputs,
                nested: nested,
                skipped: skipped,
                ambiguous: Set(claims.filter { $0.value > 1 }.keys),
                instanceLayers: instanceLayers,
                nestedGestures: nestedGestures,
                opaque: !trace.opaque.isEmpty
            )
        })
        guard let source = captured else {
            throw CaptureError.source("source graph was not captured")
        }
        return (result.package, source)
    }

    @MainActor
    private static func makePortBindings(
        source: SourceIdentity, document: Document, registry: PatchRegistry
    ) -> [PortBinding] {
        var bindings: [PortBinding] = []
        for patchID in source.rootPatches {
            for (outputID, handle) in source.outputs[patchID] ?? [] {
                let key = "\(patchID):\(outputID)"
                var output = source.routedOutputs[patchID]?[outputID]
                if output == nil, let node = source.nodes[patchID],
                   let port = source.ports[patchID]?[outputID] {
                    output = PortRef(node: node.id, port: port)
                }
                if let output, let node = document.graph.node(output.node),
                   registry.ports(for: node).output(output.port) != nil {
                    bindings.append(PortBinding(key: key, output: output, handle: handle))
                } else {
                    bindings.append(PortBinding(key: key, output: nil, handle: nil))
                }
            }
        }
        return bindings
    }

    /// Binds each nested gesture and animation output to the port its copy has in the
    /// reopened document. A key several copies claim, or an output with no port, stays
    /// unavailable.
    @MainActor
    private static func makeNestedBindings(
        source: SourceIdentity, document: Document, registry: PatchRegistry
    ) -> [NestedBinding] {
        let graph = document.graph
        // The runtime repeats an instance's view once per row of a cabled Component Input.
        let cabled = Set(graph.connections.map(\.to))
        var repeaters: [LayerID: [PortRef]] = [:]
        for node in graph.nodes where node.kind == PatchKind.componentInput {
            let value = PortRef(node: node.id, port: "value")
            guard let layer = node.layerID, cabled.contains(value),
                  node.inputs["loops"]?.textValue != PatchKind.passLoopInside else { continue }
            repeaters[layer, default: []].append(value)
        }
        var bindings: [NestedBinding] = []
        for copy in source.nested {
            let containers = copy.enclosing.map { instance in
                source.instanceLayers[instance].flatMap { repeaters[$0] } ?? []
            }
            for (key, portID, handle) in copy.outputs {
                var output = source.routedOutputs[copy.patch]?[portID]
                if output == nil, let node = source.nodes[copy.patch],
                   let port = source.ports[copy.patch]?[portID] {
                    output = PortRef(node: node.id, port: port)
                }
                if let output, !source.ambiguous.contains(key), let node = graph.node(output.node),
                   registry.ports(for: node).output(output.port) != nil {
                    bindings.append(NestedBinding(key: key, output: output, handle: handle, containers: containers))
                } else {
                    bindings.append(NestedBinding(key: key, output: nil, handle: nil, containers: []))
                }
            }
        }
        return bindings
    }

    // Resolve static bindings once, from the graph that survived the package round trip.
    private static func makeGestureLayers(
        source: SourceIdentity, document: PaperModel.Document
    ) -> [UInt64: String] {
        let graph = document.graph
        var layers: [UInt64: String] = [:]
        for id in source.rootPatches {
            guard let kind = source.builtins[id], StateGroups.gestures.contains(kind),
                  let nodeID = source.nodes[id]?.id, let node = graph.node(nodeID),
                  let hitID = node.layerID else { continue }
            if kind == 7500, hitID == document.screen.id {
                layers[id] = "document"
                continue
            }
            guard kind == 7502 else {
                layers[id] = source.layerSources[hitID]
                continue
            }

            // The gesture owner and both dimensions must identify the same content.
            // A sibling can share the viewport without sharing the scroll.
            func dimensionView(width: String, height: String) -> LayerID? {
                var widthNode: NodeID?
                var heightNode: NodeID?
                for cable in graph.connections where cable.to.node == nodeID {
                    switch cable.to.port {
                    case width:
                        guard widthNode == nil, cable.from.port == "frameWidth" else { return nil }
                        widthNode = cable.from.node
                    case height:
                        guard heightNode == nil, cable.from.port == "frameHeight" else { return nil }
                        heightNode = cable.from.node
                    default: continue
                    }
                }
                guard let widthNode, widthNode == heightNode,
                      let view = graph.node(widthNode), view.kind == PatchKind.view else { return nil }
                return view.layerID
            }

            if node.kind == "scroll",
               dimensionView(width: "contentWidth", height: "contentHeight") == hitID,
               let viewport = document.screen.parent(of: hitID),
               dimensionView(width: "viewportWidth", height: "viewportHeight") == viewport.id {
                layers[id] = source.layerSources[hitID]
            }
        }
        return layers
    }

    @MainActor
    private static func makeFrameReport(
        runtime: Runtime, source: SourceIdentity, bindings: [PortBinding],
        nestedBindings: [NestedBinding], gestureLayers: [UInt64: String]
    ) -> FrameReport {
        var ports: [String: Any] = [:]
        var unavailable = Set<String>()
        for binding in bindings {
            guard let output = binding.output,
                  let json = jsonValues(runtime.outputValues(output), handle: binding.handle, source: source) else {
                unavailable.insert(binding.key)
                continue
            }
            ports[binding.key] = json
        }
        // How many copies of an instance run, as the runtime counts them: an empty
        // row list removes it, otherwise the longest wins.
        func copies(_ inputs: [PortRef]) -> Int {
            var known: Int?
            for input in inputs {
                let count = runtime.outputValues(input).count
                known = known == 0 || count == 0 ? 0 : max(known ?? 1, count)
            }
            return known ?? 1
        }
        // A path through several copies is ambiguous, and through none has no state.
        for binding in nestedBindings {
            guard let output = binding.output, binding.containers.allSatisfy({ copies($0) == 1 }),
                  let json = jsonValues(runtime.outputValues(output), handle: binding.handle, source: source) else {
                unavailable.insert(binding.key)
                continue
            }
            ports[binding.key] = json
        }
        unavailable.formUnion(source.skipped)
        func stateEntries(
            _ builtins: Set<UInt64>, nested: Bool, gestures: Bool
        ) -> (entries: [[String: Any]], incomplete: Bool) {
            var entries: [[String: Any]] = []
            var incomplete = nested
            for patchID in source.rootPatches {
                let kind = source.builtins[patchID] ?? 0
                guard builtins.contains(kind) else { continue }
                if source.nodes[patchID] == nil { incomplete = true }
                var state: [String: Any] = [:]
                for (portID, _) in source.outputs[patchID] ?? [] {
                    let key = "\(patchID):\(portID)"
                    if let value = ports[key] { state[key] = value }
                    else { incomplete = true }
                }
                if state.isEmpty { incomplete = true }
                var entry: [String: Any] = [
                    "source": String(patchID),
                    "kind": String(kind),
                    "state": state,
                ]
                if gestures {
                    var layer = gestureLayers[patchID]
                    if let node = source.nodes[patchID], let targets = runtime.cabledLayers(of: node.id) {
                        // The report has one target per gesture. Different rows cannot
                        // be represented by the first row or by the static attachment.
                        layer = nil
                        if let first = targets.first, let target = first, targets.allSatisfy({ $0 == target }) {
                            layer = target == runtime.resolved.id ? "document" : source.layerSources[target]
                        }
                    }
                    if let layer { entry["layer"] = layer }
                    else { incomplete = true }
                }
                entries.append(entry)
            }
            return (entries, incomplete)
        }
        let gestures = stateEntries(StateGroups.gestures, nested: source.nestedGestures || source.opaque, gestures: true)
        let animations = stateEntries(StateGroups.animations, nested: source.opaque, gestures: false)
        if gestures.incomplete { unavailable.insert("gestures") }
        if animations.incomplete { unavailable.insert("animations") }
        return FrameReport(
            ports: ports,
            gestures: gestures.entries,
            animations: animations.entries,
            unavailable: unavailable.sorted()
        )
    }

    private static func jsonValues(_ values: [Value], handle: Handle? = nil, source: SourceIdentity) -> [Any]? {
        var result: [Any] = []
        result.reserveCapacity(values.count)
        for value in values {
            guard let json = jsonValue(value, handle: handle, source: source) else { return nil }
            result.append(json)
        }
        return result
    }

    private static func jsonValue(_ value: Value, handle: Handle?, source: SourceIdentity) -> Any? {
        switch value {
        case let .number(number):
            guard number.isFinite else { return nil }
            return number
        case let .bool(flag):
            return flag
        case let .pulse(pulse):
            return pulse
        case let .text(text):
            if handle == .layer {
                if text.isEmpty { return "" }
                guard let id = UUID(uuidString: text), id.uuidString == text,
                      let target = source.layerSources[id] else { return nil }
                return "layer:\(target)"
            }
            // Resolve the producer, not the forwarding patch. Keep the actual capture generation.
            if handle == .image, text.hasPrefix("ai:snapshot:") {
                let parts = text.split(separator: ":", omittingEmptySubsequences: false)
                if parts.count == 4, let producer = source.snapshotSources[String(parts[2])],
                   let count = Int(parts[3]), count > 0, String(count) == parts[3] {
                    return "ai:snapshot:\(producer):\(count)"
                }
            }
            return text
        case let .point(point):
            guard point.x.isFinite, point.y.isFinite else { return nil }
            return ["x": point.x, "y": point.y]
        case let .size(size):
            guard size.width.isFinite, size.height.isFinite else { return nil }
            return ["width": size.width, "height": size.height]
        case let .color(color):
            guard color.red.isFinite, color.green.isFinite,
                  color.blue.isFinite, color.alpha.isFinite else { return nil }
            return ["red": color.red, "green": color.green, "blue": color.blue, "alpha": color.alpha]
        case let .array(items):
            if handle == .rgba {
                guard items.count == 4, case let .number(r) = items[0], case let .number(g) = items[1],
                      case let .number(b) = items[2], case let .number(a) = items[3],
                      r.isFinite, g.isFinite, b.isFinite, a.isFinite else { return nil }
                return ["red": r, "green": g, "blue": b, "alpha": a]
            }
            return jsonValues(items, source: source)
        case .object:
            return nil
        }
    }
}
