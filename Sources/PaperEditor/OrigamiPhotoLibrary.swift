import PaperModel
import PaperEngine

// Origami's Photo Library (7110), Photo Albums (7114) and Photo Library Media (7115) become
// the patches of OrigamiPhotoKind. Ports are matched by the tags in photo_library_patches.h,
// then by their names, then by their order in each prototype for a document without either.
nonisolated extension OrigamiGraph {
    private typealias PhotoPort = (tag: UInt64, name: String, port: String)

    private static func photoKind(_ source: SourcePatch) -> OrigamiPhotoKind? {
        switch (source.builtin, source.prototype) {
        case (7110, _), (0, "builtin.photoLibrary"): .library
        case (7114, _), (0, "builtin.photoAlbums"): .albums
        case (7115, _), (0, "builtin.photoMediaInfo"): .media
        default: nil
        }
    }

    /// Each prototype's inputs and outputs, in its order.
    private static func photoPorts(_ kind: OrigamiPhotoKind) -> (inputs: [PhotoPort], outputs: [PhotoPort]) {
        let order: PhotoPort = (302, "Order", "order")
        let index: PhotoPort = (201, "Index", "index")
        switch kind {
        case .library:
            return ([(301, "Sort By", "sortBy"), order, (303, "Media Type", "mediaType"), (304, "Album", "album")],
                    [index, (202, "Photo Media", "media"), (203, "Error", "error")])
        case .albums:
            return ([(301, "Sort By", "sortBy"), order],
                    [index, (202, "Title", "title"), (203, "Cover Image", "cover"), (204, "Count", "count"), (205, "Error", "error")])
        case .media:
            return ([(100, "Asset", "asset")],
                    [(204, "Image", "image"), (205, "Video", "video"), (201, "Natural Size", "naturalSize"),
                     (202, "isPlayable", "playable"), (203, "isFavorite", "favorite")])
        }
    }

    private static func photoPort(_ port: SourcePort, at index: Int, in ports: [PhotoPort]) -> PhotoPort? {
        if port.tag != 0 { return ports.first { $0.tag == port.tag } }
        if !port.name.isEmpty { return ports.first { $0.name == port.name } }
        return ports.indices.contains(index) ? ports[index] : nil
    }

    func handlesPhotoLibrary(_ source: SourcePatch) -> Bool {
        Self.photoKind(source) != nil
    }

    mutating func preparePhotoLibrary() {
        var unplaced = 0
        for id in patchOrder {
            guard let source = patches[id], let kind = Self.photoKind(source) else { continue }
            var node = PatchNode(kind: kind.rawValue, name: source.name.isEmpty ? nil : source.name)
            if let position = source.position {
                node.position = position
            } else {
                node.position = .init(x: Double(unplaced % 5) * 360, y: Double(unplaced / 5) * 360)
                unplaced += 1
            }
            let known = Self.photoPorts(kind)
            var mapped: [UInt64: String] = [:]
            for (index, port) in source.inputs.enumerated() {
                guard let entry = Self.photoPort(port, at: index, in: known.inputs) else { continue }
                mapped[port.id] = entry.port
                let value = values[port.id] ?? port.defaultValue
                switch entry.port {
                case "album":
                    if let text = value?.coerced(to: .text) { node.inputs["album"] = text }
                case "asset":
                    // A Photo Library Asset can't be typed in Origami: only a cable brings one.
                    break
                default:
                    // Enum codes stay numbers, including ones outside the named choices.
                    if let number = value?.coerced(to: .number) { node.inputs[entry.port] = number }
                }
            }
            for (index, port) in source.outputs.enumerated() {
                if let entry = Self.photoPort(port, at: index, in: known.outputs) { mapped[port.id] = entry.port }
            }
            nodes[id] = node
            ports[id] = mapped
        }
    }
}
