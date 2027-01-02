import Foundation
import PaperModel
import PaperEngine
import UniformTypeIdentifiers

/// The size Origami stored for an image resource when it was added to the document.
nonisolated struct OrigamiImageResource: Equatable {
    /// ResourceInfoF.resourceType; only IMAGE (7) is a picture.
    var type: UInt64
    var size: Size2
    var scale: Double
    var name = ""

    static let imageType: UInt64 = 7
}

nonisolated extension OrigamiGraph {
    /// The main file uses the resource ID and the declared extension, or, in
    /// older archives, the original name. A same-ID preview isn't the main file.
    static let resourceExtensions: Set<String> = [
        "jpg", "png", "gif", "jpeg", "tiff", "tif", "webp", "hdr", "exr", "mp4", "mov", "m4v", "mp3", "aif",
        "aiff", "wav", "m4a", "json", "js", "kf", "lottie", "jlottie", "arexport", "dae", "usdz",
    ]

    /// Only files directly in resources/ can supply executable source. Prefer that
    /// directory even when a sidecar elsewhere has the resource's exact ID.
    func resourceFile(main: String, original: String, script: Bool) -> String? {
        func match(in files: [String: Data]) -> String? {
            if files[main] != nil { return main }
            return !original.isEmpty && files[original] != nil ? original : nil
        }
        return match(in: scriptFiles) ?? (script ? nil : match(in: assets))
    }

    mutating func readResources(_ root: Int, definitions: ComponentDefinitions) throws -> [UInt64: OrigamiImageResource] {
        var resources: [UInt64: OrigamiImageResource] = [:]
        func add(_ id: UInt64, _ info: Int) throws {
            guard id != 0 else { return }
            let type = try buffer.scalar(info, 1, 1)
            if type != OrigamiImageResource.imageType { nonImageResources.insert(id) }
            let name = try buffer.string(info, 8) ?? ""
            // Root and component resource maps share one ID space and resources/ directory.
            // Never select one script by traversal order if declarations disagree.
            if let previous = resources[id] {
                if (type == 15 || previous.type == 15), type != previous.type || name != previous.name {
                    resourceNames[id] = nil
                    warnings.append("Conflicting declarations for script resource \(id). The resource was omitted.")
                }
                return
            }
            guard resources.count < 100_000 else { throw OrigamiImport.Error.invalidGraph }
            let ext = (name as NSString).pathExtension
            let main = Self.resourceExtensions.contains(ext.lowercased()) ? "\(id).\(ext)" : String(id)
            if let file = resourceFile(main: main, original: name, script: type == 15) { resourceNames[id] = file }
            else { warnings.append("Resource \(id) was not found in the archive.") }
            let width = try buffer.scalar(info, 4, 8), height = try buffer.scalar(info, 5, 8)
            guard width <= 1 << 32, height <= 1 << 32 else { throw OrigamiImport.Error.invalidGraph }
            resources[id] = OrigamiImageResource(
                type: type,
                size: Size2(width: Double(width), height: Double(height)),
                scale: try buffer.field(info, 6).map { try buffer.double($0) } ?? 0,
                name: name
            )
        }
        for info in try buffer.vector(root, 2) { try add(buffer.scalar(info, 0, 8), info) }
        for container in definitions.containers {
            guard let map = try buffer.table(container, 2) else { continue }
            for entry in try buffer.vector(map, 0) {
                if let info = try buffer.table(entry, 1) { try add(buffer.scalar(entry, 0, 8), info) }
            }
        }
        // Some archives still have the main resource but no ResourceInfoF.
        // Only an unambiguous ID.extension in resources/ is usable. Never
        // substitute a preview or override a declared (but missing) main file.
        var ambiguous = Set<UInt64>()
        for name in scriptFiles.keys {
            let file = name as NSString
            guard !file.pathExtension.isEmpty, let id = UInt64(file.deletingPathExtension), id != 0,
                  file.deletingPathExtension == String(id), resources[id] == nil,
                  assets[name] != nil, !ambiguous.contains(id),
                  UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true else { continue }
            if resourceNames[id] != nil {
                resourceNames[id] = nil
                ambiguous.insert(id)
                warnings.append("Several pictures match resource \(id). None was selected.")
            } else {
                resourceNames[id] = name
            }
        }
        return resources
    }

    /// Store once on the screen: a cable or edit can select any asset, including in a loop.
    func storeImageMetadata(_ resources: [UInt64: OrigamiImageResource], on screen: inout Layer) {
        var scales: [String: Double] = [:], names: [String: String] = [:]
        for (id, name) in resourceNames {
            guard let picture = resources[id], picture.type == OrigamiImageResource.imageType else { continue }
            if picture.scale.isFinite, picture.scale > 0 { scales[name] = picture.scale }
            names[name] = picture.name
        }
        screen.origamiImageScales = scales.isEmpty ? nil : scales
        screen.origamiImageNames = names.isEmpty ? nil : names
    }

    /// Each row stands alone. Pictures without a declaration can still be
    /// measured by the host; a missing file must not disable its neighbours.
    func storedPictures(_ resources: [UInt64: OrigamiImageResource], forLayer: Bool) -> [String: Value] {
        var table: [String: Value] = [:]
        for (id, name) in resourceNames {
            guard let resource = resources[id] else { continue }
            table[name] = resource.pictureEntry(forLayer: forLayer)
        }
        return table
    }

    /// The Image layer's URL input (`LayerPorts::ImageURL`), by tag or, untagged, by name.
    static func imageURLPort(_ source: SourcePatch) -> SourcePort? {
        source.inputs.first { $0.tag == 36 || ($0.tag == 0 && ($0.name == "URL" || $0.name == "Image URL")) }
    }

    /// The view owns the editable image. Its attached reader follows that
    /// property, including a loop on the Image cable.
    ///
    /// A layer with a stored or cabled URL (`ImageLayerPatch::evaluate`) is lowered onto the
    /// same reader: the URL and its cable go to the reader's URL, Image stays the picture shown
    /// until one loads (a cable into Image moves to the reader too), and `connectMedia` cables
    /// the reader's Shown Image into the view. Allow Requests is always written off, so an
    /// imported document loads nothing until the person turns it on.
    mutating func prepareImageOutputs(_ id: UInt64, resources: [UInt64: OrigamiImageResource]) throws {
        guard let source = patches[id], let layer = layers[id], let view = nodes[id] else { return }
        func input(_ tag: UInt64, _ names: Set<String>) -> SourcePort? {
            source.inputs.first { $0.tag == tag || ($0.tag == 0 && names.contains($0.name)) }
        }
        func output(_ tag: UInt64, _ name: String) -> SourcePort? {
            source.outputs.first { $0.tag == tag || ($0.tag == 0 && $0.name == name) }
        }
        func cabled(_ port: SourcePort?) -> Bool {
            guard let port else { return false }
            return connections.contains { $0.2 == id && $0.3 == port.id }
        }
        func used(_ ports: [SourcePort?]) -> Bool {
            ports.contains { port in port.map { port in connections.contains { $0.0 == id && $0.1 == port.id } } ?? false }
        }
        let naturalSize = output(1004, "Natural Size"), scale = output(1003, "Scale"), loading = output(2001, "Loading")
        let url = Self.imageURLPort(source), image = input(9, ["Image"])
        let address = url.flatMap { values[$0.id] ?? $0.defaultValue }?.textValue ?? ""
        let remote = cabled(url) || !address.isEmpty
        let wired = cabled(image)
        var pictures: [String: Value] = [:]
        var shown: String?
        if let image {
            ports[id, default: [:]][image.id] = LayerProperty.image.rawValue
            let literal = values[image.id] ?? image.defaultValue
            var name = literal?.textValue ?? ""
            if let raw = valueTables[image.id] ?? image.defaultTable,
               [6, 7, 8, 9, 27].contains(try buffer.scalar(raw, 0, 1)) {
                let reference = try buffer.scalar(raw, 7, 8)
                if literal == nil { name = resourceNames[reference] ?? "" }
                if !wired, reference != 0, name.isEmpty, used([naturalSize, scale]) {
                    warnings.append("“\(layer.name)” references a missing picture. Natural Size and Scale are zero until an image is available.")
                }
                if !wired, name == resourceNames[reference], let resource = resources[reference] {
                    pictures[name] = resource.pictureEntry(forLayer: true)
                }
            }
            layers[id]?.set(.image, .text(name))
            shown = name
        }
        guard remote || naturalSize != nil || scale != nil || loading != nil else { return }
        if wired { pictures = storedPictures(resources, forLayer: true) }
        var info = PatchNode(kind: "origamiImageInfo", position: Point2(x: view.position.x + 300, y: view.position.y),
                             name: "\(layer.name) Image Info", inputs: ["pictures": .object(pictures)], layerID: layer.id)
        if !source.bodies.isEmpty { info.origamiBodies = source.bodies }
        if remote {
            info.inputs[OrigamiImageURL.urlPort] = .text(address)
            // Consent stays with the person: nothing imported switches it on.
            info.inputs[OrigamiImageURL.consentPort] = .bool(false)
            if let url { routedInputs[id, default: [:]][url.id] = PortRef(node: info.id, port: OrigamiImageURL.urlPort) }
            if let image, wired {
                routedInputs[id, default: [:]][image.id] = PortRef(node: info.id, port: "image")
            } else if let shown {
                // The fallback is the reader's own, editable beside its URL.
                info.inputs["image"] = .text(shown)
            }
        }
        generated.append(info)
        func route(_ output: SourcePort?, _ name: String) {
            if let output { routedOutputs[id, default: [:]][output.id] = PortRef(node: info.id, port: name) }
        }
        route(loading, "loading")
        route(naturalSize, "size")
        route(scale, "scale")
    }
}

nonisolated private extension OrigamiImageResource {
    func pictureEntry(forLayer: Bool) -> Value {
        // Even if the host can draw a movie poster, it is not an image resource.
        guard type == Self.imageType else { return .bool(false) }
        var fields: [Value] = [.number(size.width), .number(size.height), .number(scale)]
        if !forLayer { fields.append(.text(name)) }
        return .array(fields)
    }
}
