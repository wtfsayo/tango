import Foundation
import PaperModel

/// JSON2LottiePatch.cpp and LottieResource.cpp (Meta Platforms, Inc. and affiliates,
/// Apache 2.0, see LICENSE-Origami). Media cables carry text in Tango. Keep the resource
/// on its cable rather than adding a file to the document or a process-wide resource cache.
/// The clock only reads the short header; only a renderer taking a new source needs bytes.
package struct OrigamiLottie {
    private static let prefix = "tango-lottie:"
    package static let byteLimit = 16 * 1024 * 1024
    package let size: Size2
    package let duration: Double
    private let payload: Substring

    package init?(_ source: String) {
        guard source.hasPrefix(Self.prefix), let end = source.utf8.prefix(160).firstIndex(of: 10),
              end.samePosition(in: source) != nil else { return nil }
        let fields = source[..<end].dropFirst(Self.prefix.count).split(separator: ":")
        guard fields.count == 4, let w = Double(fields[1]), let h = Double(fields[2]), let seconds = Double(fields[3]),
              w.isFinite, w > 0, h.isFinite, h > 0, seconds.isFinite, seconds > 0 else { return nil }
        size = Size2(width: w, height: h)
        duration = seconds
        payload = source[source.index(after: end)...]
    }

    /// Text can also arrive by way of an ordinary text patch. Check it at the point of
    /// use too, before handing a composition to the image and font providers.
    package var data: Data? {
        guard payload.utf8.count <= Self.byteLimit else { return nil }
        let bytes = Data(payload.utf8)
        guard let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              Self.selfContained(object) else { return nil }
        return bytes
    }

    private static func selfContained(_ object: [String: Any]) -> Bool {
        if let assets = object["assets"] as? [Any] {
            for case let asset as [String: Any] in assets {
                if let directory = asset["u"] as? String, !directory.isEmpty { return false }
                if let path = asset["p"] as? String, !path.isEmpty,
                   !["data:image/png;base64,", "data:image/jpeg;base64,", "data:image/webp;base64,"].contains(where: path.hasPrefix) {
                    return false
                }
            }
        }
        if let fonts = object["fonts"] as? [String: Any], let list = fonts["list"] as? [Any] {
            for case let font as [String: Any] in list {
                if let path = font["fPath"] as? String, !path.isEmpty { return false }
            }
        }
        return true
    }

    static func source(_ json: Value) -> String? {
        guard case let .object(fields) = json, let width = fields["w"], let height = fields["h"],
              let fr = fields["fr"], let ip = fields["ip"], let op = fields["op"] else { return nil }
        // Unstructured::asInteger truncates numeric values directly. Text goes through
        // stringToInteger, which rounds away conversion noise before truncating.
        func integer(_ value: Value) -> Double {
            if case let .text(text) = value { return Double(OrigamiJSON.integer(OrigamiJSON.parseFloat(text))) }
            return OrigamiJSON.number(value).rounded(.towardZero)
        }
        let w = OrigamiJSON.number(width), h = OrigamiJSON.number(height)
        let seconds = (integer(op) - integer(ip)) / integer(fr)
        guard w.isFinite, w > 0, h.isFinite, h > 0, seconds.isFinite, seconds > 0 else { return nil }
        let object = fields.mapValues(OrigamiScriptRuntime.foundation)
        guard selfContained(object), let data = try? JSONSerialization.data(withJSONObject: object),
              data.count <= byteLimit else { return nil }
        // Diamond assigns a new resource identity even to identical items in one loop.
        return "\(prefix)\(UUID().uuidString):\(w):\(h):\(seconds)\n" + String(decoding: data, as: UTF8.self)
    }
}
