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

    /// Stored resources carry [width, height, scale]. Only URL inputs can be loading,
    /// and the importer doesn't use this patch for those.
    static func origamiImageInfoRows(_ inputs: [[Value]], host: ((String) -> PictureMetadata?)?) -> [[Value]] {
        guard inputs.count == 2 else { return [] }
        let stored: [String: Value]
        if case let .object(table)? = inputs[1].first { stored = table } else { stored = [:] }
        return inputs[0].map { picture in
            let name = picture.textValue
            var metadata: PictureMetadata?
            if let entry = stored[name]?.arrayValue, entry.count == 3 {
                metadata = PictureMetadata(size: Size2(width: entry[0].numberValue, height: entry[1].numberValue),
                                           scale: entry[2].numberValue)
            } else if !name.isEmpty {
                metadata = host?(name)
            }
            return [.size(metadata?.size ?? .zero), .number(metadata?.scale ?? 0), .bool(false)]
        }
    }
}
