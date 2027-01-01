import Foundation
import PaperModel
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
    private static let resourceExtensions: Set<String> = [
        "jpg", "png", "gif", "jpeg", "tiff", "tif", "webp", "mp4", "mov", "m4v", "mp3", "aif",
        "aiff", "wav", "m4a", "json", "js", "kf", "lottie", "jlottie", "arexport", "dae", "usdz",
    ]

    mutating func readResources(_ root: Int, definitions: ComponentDefinitions) throws -> [UInt64: OrigamiImageResource] {
        var resources: [UInt64: OrigamiImageResource] = [:]
        func add(_ id: UInt64, _ info: Int) throws {
            guard id != 0 else { return }
            let type = try buffer.scalar(info, 1, 1)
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
            let files = type == 15 ? scriptFiles : assets
            if files[main] != nil { resourceNames[id] = main }
            else if !name.isEmpty, files[name] != nil { resourceNames[id] = name }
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
        return resources
    }

    /// Store once on the screen: a cable or edit can select any asset, including in a loop.
    func imageScales(_ resources: [UInt64: OrigamiImageResource]) -> [String: Double]? {
        var scales: [String: Double] = [:]
        for (id, name) in resourceNames {
            guard let picture = resources[id], picture.type == OrigamiImageResource.imageType,
                  picture.scale.isFinite, picture.scale > 0 else { continue }
            scales[name] = picture.scale
        }
        return scales.isEmpty ? nil : scales
    }

    /// A missing picture and an empty input both become the empty name. Don't publish
    /// sizes if a cable could refer to a picture whose metadata we can't recover.
    func storedPictures(_ resources: [UInt64: OrigamiImageResource], forLayer: Bool = true) -> [String: Value]? {
        if forLayer && resources.contains(where: { $0.value.type == OrigamiImageResource.imageType && resourceNames[$0.key] == nil }) {
            return nil
        }
        var table: [String: Value] = [:]
        for (id, name) in resourceNames {
            guard let resource = resources[id] else {
                let type = name.split(separator: ".").last.flatMap { UTType(filenameExtension: String($0)) }
                if forLayer && type?.conforms(to: .image) == true { return nil }
                continue
            }
            guard resource.type == OrigamiImageResource.imageType else { continue }
            var fields: [Value] = [.number(resource.size.width), .number(resource.size.height), .number(resource.scale)]
            if !forLayer { fields.append(.text(resource.name)) }
            table[name] = .array(fields)
        }
        return table
    }

    /// Static pictures become editable values. A cabled Image needs the same loop as the
    /// view, so the wiring pass sends its picture to Image Info as well.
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
        let url = input(36, ["URL", "Image URL"]), image = input(9, ["Image"])
        let address = url.flatMap { values[$0.id] ?? $0.defaultValue }?.textValue ?? ""
        if cabled(url) || !address.isEmpty {
            if used([naturalSize, scale, loading]) {
                warnings.append("“\(layer.name)” loads its picture from a URL; its Natural Size, Scale and Loading outputs were not imported.")
            }
            return
        }
        if cabled(image) {
            let pictures = storedPictures(resources)
            let info = PatchNode(kind: "origamiImageInfo", position: Point2(x: view.position.x + 300, y: view.position.y),
                                 name: "\(layer.name) Image Info", inputs: ["pictures": .object(pictures ?? [:])])
            generated.append(info)
            imageInfoInputs[id] = PortRef(node: info.id, port: "image")
            func route(_ output: SourcePort?, _ name: String) {
                if let output { routedOutputs[id, default: [:]][output.id] = PortRef(node: info.id, port: name) }
            }
            route(loading, "loading")
            if pictures != nil {
                route(naturalSize, "size")
                route(scale, "scale")
            } else if used([naturalSize, scale]) {
                warnings.append("“\(layer.name)” gets its picture from a cable, and the document has a picture without stored size information; its Natural Size and Scale outputs were not imported.")
            }
            return
        }
        var row = 0.0
        func constant(_ port: SourcePort?, _ type: PortType, _ value: Value) {
            guard let port else { return }
            let node = PatchNode(kind: "value", position: Point2(x: view.position.x + 300, y: view.position.y + row * 80),
                                 name: "\(layer.name) \(port.name)", inputs: ["value": value], valueType: type)
            row += 1
            generated.append(node)
            routedOutputs[id, default: [:]][port.id] = PortRef(node: node.id, port: "value")
        }
        constant(loading, .bool, .bool(false))
        // A resource value (ValueF type 7, 8, 9 or 27) names its resource in field 7, as readValues reads it.
        var picture = OrigamiImageResource(type: OrigamiImageResource.imageType, size: .zero, scale: 0)
        if let raw = image.flatMap({ valueTables[$0.id] ?? $0.defaultTable }),
           [7, 8, 9, 27].contains(try buffer.scalar(raw, 0, 1)) {
            let reference = try buffer.scalar(raw, 7, 8)
            if reference != 0 {
                guard let resource = resources[reference] else {
                    if used([naturalSize, scale]) {
                        warnings.append("“\(layer.name)” uses a picture without stored size information; its Natural Size and Scale outputs were not imported.")
                    }
                    return
                }
                // Anything but an image resource reads as no picture (resourceIsImage).
                if resource.type == OrigamiImageResource.imageType { picture = resource }
            }
        }
        constant(naturalSize, .size, .size(picture.size))
        constant(scale, .number, .number(picture.scale))
    }
}
