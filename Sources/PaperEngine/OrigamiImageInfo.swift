import Foundation
import PaperModel

/// How big a picture is and at what scale, as Origami's image resources say
/// (`ImageResource` in xplat/diamond/foundation/foundation/ImageResource.h).
public struct PictureMetadata: Sendable, Hashable {
    public var size: Size2
    public var scale: Double

    public init(size: Size2, scale: Double) {
        self.size = size
        self.scale = scale
    }
}

extension StandardPatches {
    static let origamiImageInfo = PatchDefinition(
        kind: "origamiImageInfo", name: "Image Info", category: .media,
        summary: "Reports the size and scale of each picture an imported Origami Image layer shows.",
        inputs: [PortSpec("image", "Image", .text), PortSpec("pictures", "Pictures", .json)],
        outputs: [PortSpec("size", "Natural Size", .size), PortSpec("scale", "Scale", .number),
                  PortSpec("loading", "Loading", .bool)]
    )

    static let origamiResourceInfo = PatchDefinition(
        kind: "origamiResourceInfo", name: "Image Info", category: .media,
        summary: "Reports each picture’s size in points, scale and original name.",
        inputs: origamiImageInfo.inputs,
        outputs: [PortSpec("size", "Size", .size), PortSpec("scale", "Scale", .number, .number(1)),
                  PortSpec("name", "Name", .text)]
    )

    // ImageInfoPatch.cpp reports points and defaults to 1×. The Image layer
    // reports pixels and defaults to 0×. Their third outputs also differ.
    static func origamiImageInfoRows(_ inputs: [[Value]], forLayer: Bool, host: ((String) -> PictureMetadata?)?) -> [[Value]] {
        guard inputs.count == 2 else { return [] }
        let stored: [String: Value]
        if case let .object(table)? = inputs[1].first { stored = table } else { stored = [:] }
        return inputs[0].map { picture in
            let name = picture.textValue
            var metadata: PictureMetadata?
            let entry = stored[name]?.arrayValue
            if let entry, entry.count >= 3 {
                metadata = PictureMetadata(size: Size2(width: entry[0].numberValue, height: entry[1].numberValue),
                                           scale: entry[2].numberValue)
            } else if !name.isEmpty {
                metadata = host?(name)
            }
            if forLayer { return [.size(metadata?.size ?? .zero), .number(metadata?.scale ?? 0), .bool(false)] }
            guard let metadata, metadata.scale > 0 else { return [.size(.zero), .number(1), .text("")] }
            let size = Size2(width: (metadata.size.width / metadata.scale).clampedFinite,
                             height: (metadata.size.height / metadata.scale).clampedFinite)
            let original = entry.flatMap { $0.count >= 4 ? $0[3].textValue : nil } ?? ""
            return [.size(size), .number(metadata.scale), .text(original)]
        }
    }
}
