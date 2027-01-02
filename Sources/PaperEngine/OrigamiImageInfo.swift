import Foundation
import PaperModel

/// How big a picture is and at what scale, as Origami's image resources say
/// (`ImageResource` in xplat/diamond/foundation/foundation/ImageResource.h).
public struct PictureMetadata: Sendable, Hashable {
    public var size: Size2
    public var scale: Double
    package var assetName: String?

    public init(size: Size2, scale: Double) {
        self.size = size
        self.scale = scale
    }
}

extension StandardPatches {
    static let origamiImageInfo = PatchDefinition(
        kind: "origamiImageInfo", name: "Image Info", category: .media,
        summary: "Reports the size and scale of each picture an imported Origami Image layer shows, and loads its URL once Allow Requests is on.",
        inputs: [PortSpec("image", "Image", .text), PortSpec("pictures", "Pictures", .json),
                 PortSpec(OrigamiImageURL.urlPort, "URL", .text, .text("")),
                 PortSpec(OrigamiImageURL.consentPort, "Allow Requests", .bool, .bool(false))],
        outputs: [PortSpec("size", "Natural Size", .size), PortSpec("scale", "Scale", .number),
                  PortSpec("loading", "Loading", .bool), PortSpec(OrigamiImageURL.pictureOutput, "Shown Image", .text)]
    )

    static let origamiResourceInfo = PatchDefinition(
        kind: "origamiResourceInfo", name: "Image Info", category: .media,
        summary: "Reports each picture’s size in points, scale and original name.",
        inputs: [PortSpec("image", "Image", .text), PortSpec("pictures", "Pictures", .json)],
        outputs: [PortSpec("size", "Size", .size), PortSpec("scale", "Scale", .number, .number(1)),
                  PortSpec("name", "Name", .text)]
    )

    /// The table of sizes and scales Origami stored for each picture, from the Pictures input.
    static func storedPictures(_ input: [Value]) -> [String: Value] {
        if case let .object(table)? = input.first { return table }
        return [:]
    }

    /// A picture's size in pixels and its Origami scale: the host's pixels when it has the
    /// picture, else the stored size (at no scale), and the stored scale whenever there is one.
    static func storedMetadata(_ name: String, in stored: [String: Value], host: ((String) -> PictureMetadata?)?) -> PictureMetadata? {
        let row = stored[name]
        // Pixels can change under the same filename. Scale is an Origami
        // resource property, not the display scale or the image's DPI.
        var metadata = name.isEmpty || row == .bool(false) ? nil : host?(name)
        if let entry = row?.arrayValue, entry.count >= 3 {
            let width = entry[0].numberValue, height = entry[1].numberValue, scale = entry[2].numberValue
            if metadata == nil, width > 0, height > 0 {
                metadata = PictureMetadata(size: Size2(width: width, height: height), scale: 0)
            }
            if scale.isFinite, scale > 0 { metadata?.scale = scale }
        }
        return metadata
    }

    // ImageInfoPatch.cpp reports points and defaults to 1×. The Image layer
    // reports pixels and defaults to 0×. Their third outputs also differ.
    static func origamiImageInfoRows(_ inputs: [[Value]], forLayer: Bool, host: ((String) -> PictureMetadata?)?) -> [[Value]] {
        guard inputs.count >= 2 else { return [] }
        let stored = storedPictures(inputs[1])
        return inputs[0].map { picture in
            let name = picture.textValue
            let metadata = storedMetadata(name, in: stored, host: host)
            if forLayer { return [.size(metadata?.size ?? .zero), .number(metadata?.scale ?? 0), .bool(false), picture] }
            guard let metadata, metadata.scale > 0 else { return [.size(.zero), .number(1), .text("")] }
            let size = Size2(width: (metadata.size.width / metadata.scale).clampedFinite,
                             height: (metadata.size.height / metadata.scale).clampedFinite)
            let original = stored[name]?.arrayValue.dropFirst(3).first?.textValue ?? metadata.assetName ?? ""
            return [.size(size), .number(metadata.scale), .text(original)]
        }
    }
}

/// An imported Origami Image layer's URL input (`LayerPorts::ImageURL`, 36), as
/// `ImageLayerPatch::evaluate` loads it (xplat/diamond/Engine/Engine/builtins/ImageLayerPatch.cpp,
/// adapted from Meta Platforms' source, Apache 2.0, see LICENSE-Origami). The layer's
/// Image Info patch runs it, one row per loop index:
///
/// - A URL that is new (the first evaluation, or a change) and not empty asks for the picture
///   with a GET and turns Loading on. The request that was waited for is dropped, so its
///   answer, if it still comes, is ignored. Natural Size and Scale keep their values meanwhile
///   (zero and 1 before anything was reported), and so does the picture shown.
/// - The answer's picture (`NetworkImage`, 37) is shown in place of Image, with its size in
///   pixels and the host's scale (zero and 1 when the host no longer has it). An answer that
///   is not a picture, a status outside 200–299 or a request that fails or is refused drops
///   it: Image is shown and measured again.
/// - A URL cleared to empty drops the picture (Image shows) and, unlike Origami, which keeps
///   waiting and shows a late answer, stops waiting too. A new Image, with the URL unchanged,
///   reports Image's size and scale though a loaded picture may still be shown, as in Origami.
/// - The runtime does no I/O: requests go to the host as any patch's,
///   so its rules (timeouts, refused addresses, pictures kept within bounds, nothing sent by
///   snapshots and pictures) apply. Allow Requests is Tango's: while off nothing is sent and
///   Image shows; a change to it counts as a change of URL.
public enum OrigamiImageURL {
    public static let urlPort = "url"
    /// The input that stands for the person's consent. Imported layers start with it off,
    /// and no Origami port or cable reaches it.
    public static let consentPort = "allowRequests"
    /// The picture the layer shows: the loaded one, else Image (`finalizeConfiguration`'s
    /// `networkImageID_ ?: imageID_`). Cabled into the view's Image.
    public static let pictureOutput = "picture"

    struct Row: Sendable, Equatable {
        var url: String
        var image: String
        var allowed: Bool
        var pending: UUID?
        /// The picture the answer gave.
        var network: String?
        /// Natural Size and Scale held since a request or an answer; nil follows Image.
        var held: PictureMetadata?
    }

    struct State: Sendable, Equatable {
        var rows: [Row] = []
    }

    /// The Origami Network Request's inputs with nothing set: a GET with no query, headers
    /// or body, which `prepare` checks the address of exactly as the patch does.
    private static let request: (inputs: [Value], url: Int) = {
        let ports = StandardPatches.origamiNetworkRequest.inputs
        return (ports.map { $0.defaultValue ?? .bool(false) }, ports.firstIndex { $0.id == "url" } ?? 0)
    }()

    static func evaluate(_ inputs: [[Value]], previous: [[Value]], state: inout State,
                         send: (NetworkRequest) -> Void, receive: (UUID) -> NetworkResponse?,
                         host: ((String) -> PictureMetadata?)?) -> [[Value]] {
        let stored = StandardPatches.storedPictures(inputs[1])
        let images = inputs[0], urls = inputs[2], consent = inputs[3]
        let count = images.isEmpty || urls.isEmpty || consent.isEmpty ? 0 : max(images.count, urls.count, consent.count)
        // A row taken off the end of the loop takes what it waited for with it.
        if state.rows.count > count { state.rows.removeLast(state.rows.count - count) }
        var rows: [[Value]] = []
        rows.reserveCapacity(count)
        for index in 0..<count {
            let image = images[index % images.count].textValue
            let url = urls[index % urls.count].textValue
            let allowed = consent[index % consent.count].boolValue
            let known = index < state.rows.count ? state.rows[index] : nil
            var row = known ?? Row(url: url, image: image, allowed: allowed)
            let urlChanged = known.map { $0.url != url || $0.allowed != allowed } ?? true
            let imageChanged = known.map { $0.image != image } ?? true
            row.url = url
            row.image = image
            row.allowed = allowed
            if urlChanged, !url.isEmpty {
                row.pending = nil
                if allowed {
                    var asked = request.inputs
                    asked[request.url] = .text(url)
                    if case let .success(prepared) = OrigamiNetworkRequest.prepare(asked) {
                        let request = NetworkRequest(url: prepared.url, method: prepared.method, body: prepared.body,
                                                     headers: prepared.headers)
                        row.pending = request.id
                        send(request)
                    }
                }
                if row.pending != nil {
                    if row.held == nil {
                        let last: [Value]? = known != nil && index < previous.count && previous[index].count >= 2 ? previous[index] : nil
                        row.held = PictureMetadata(size: last?[0].sizeValue ?? .zero, scale: last?[1].numberValue ?? 1)
                    }
                } else {
                    // Refused before anything was sent: as an answer that failed.
                    row.network = nil
                    row.held = nil
                }
            } else if imageChanged || urlChanged {
                if urlChanged {
                    row.network = nil
                    row.pending = nil
                }
                row.held = nil
            }
            if !urlChanged, let pending = row.pending, let response = receive(pending) {
                row.pending = nil
                let reply = ScriptReply(token: 0, response: response, id: pending)
                let answer = OrigamiNetworkRequest.read(reply, method: "GET", resultType: "Image")
                if answer.error == nil, case let .text(name)? = answer.result, !name.isEmpty {
                    row.network = name
                    let metadata = host?(name)
                    row.held = PictureMetadata(size: metadata?.size ?? .zero, scale: metadata?.scale ?? 1)
                } else {
                    row.network = nil
                    row.held = nil
                }
            }
            let measured = row.held ?? StandardPatches.storedMetadata(image, in: stored, host: host)
            rows.append([.size(measured?.size ?? .zero), .number(measured?.scale ?? 0), .bool(row.pending != nil),
                         .text(row.network ?? image)])
            if index < state.rows.count { state.rows[index] = row } else { state.rows.append(row) }
        }
        return rows
    }
}
