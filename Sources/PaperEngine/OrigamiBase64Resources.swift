import Foundation
import ImageIO
import simd

/// Temporary assets belong to one run of a prototype, never to the document on disk.
/// The host can supply the original bytes of a named document asset. A graph cannot
/// ask this store to open a path or URL.
package final class OrigamiBase64Resources {
    package var asset: ((String) -> Data?)?
    package private(set) var decoded: [String: Data] = [:]
    /// File I/O stays in the host. The output owns the staged file, not a global cache.
    package protocol ModelFile: Sendable {
        var url: URL { get }
    }

    // An output owns its lease. Never evict a picture still shown by a decoder
    // just because a different loop row is receiving a stream of new pictures.
    package final class Lease: Sendable {
        let name: String
        @MainActor package var modelFile: (any ModelFile)?
        init(_ name: String) { self.name = name }
    }
    private struct Entry {
        let name: String
        weak var lease: Lease?
    }
    private var order: [Entry] = []
    private var total = 0
    private let namespace = UUID().uuidString
    private var serial: UInt64 = 0

    package init() {}

    package func reset() {
        decoded.removeAll()
        order.removeAll()
        total = 0
    }

    func bytes(named name: String, as type: OrigamiBase64Type) -> Data? {
        guard !name.isEmpty, name.utf8.count <= 1024,
              let data = decoded[name] ?? asset?(name), data.count <= OrigamiBase64Type.byteLimit,
              Self.suffix(data, type: type) != nil else { return nil }
        return data
    }

    func keep(_ data: Data, as type: OrigamiBase64Type) -> Lease? {
        guard data.count <= OrigamiBase64Type.byteLimit, let suffix = Self.suffix(data, type: type) else { return nil }
        return keep(data, suffix: suffix)
    }

    func keepModel(_ data: Data) -> Lease? {
        guard data.count <= OrigamiBase64Type.byteLimit, Self.isTriangleMesh(data) else { return nil }
        return keep(data, suffix: "obj")
    }

    /// Never resolve a document path, a different kind of media, or an expired response.
    package func model(named name: String) -> (bytes: Data, lease: Lease)? {
        guard name.hasSuffix(".obj"), let bytes = decoded[name],
              let lease = order.first(where: { $0.name == name })?.lease else { return nil }
        return (bytes, lease)
    }

    @MainActor package func closeModelFiles() {
        for entry in order { entry.lease?.modelFile = nil }
    }

    private func keep(_ data: Data, suffix: String) -> Lease? {
        let ending = "." + suffix
        if let index = order.firstIndex(where: { $0.name.hasSuffix(ending) && decoded[$0.name] == data }) {
            let lease = order[index].lease ?? Lease(order[index].name)
            order[index].lease = lease
            return lease
        }
        while order.count >= 128 || total + data.count > 16 * 1024 * 1024 {
            guard let index = order.firstIndex(where: { $0.lease == nil }) else { return nil }
            let oldest = order.remove(at: index)
            total -= decoded.removeValue(forKey: oldest.name)!.count
        }
        serial &+= 1
        let name = "base64-\(namespace)-\(serial).\(suffix)"
        let lease = Lease(name)
        decoded[name] = data
        order.append(Entry(name: name, lease: lease))
        total += data.count
        return lease
    }

    // Only self-contained media can safely be handed to the host. In particular a
    // playlist or reference movie is not an embedded sound or video.
    private static func suffix(_ data: Data, type: OrigamiBase64Type) -> String? {
        switch type {
        case .image:
            guard let image = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(image) == 1,
                  let identifier = CGImageSourceGetType(image) as String?,
                  let suffix = ["public.png": "png", "public.jpeg": "jpg", "com.compuserve.gif": "gif",
                                "org.webmproject.webp": "webp", "public.heic": "heic", "public.tiff": "tiff"][identifier],
                  let info = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int,
                  let height = info[kCGImagePropertyPixelHeight] as? Int,
                  (1...8192).contains(width), (1...8192).contains(height), width * height <= 16_777_216 else { return nil }
            return suffix
        case .sound:
            if data.starts(with: "RIFF".utf8), data.dropFirst(8).starts(with: "WAVE".utf8) { return "wav" }
            if data.starts(with: "FORM".utf8), data.dropFirst(8).starts(with: "AIF".utf8) { return "aiff" }
            if data.starts(with: "ID3".utf8) || (data.first == 255 && (data.dropFirst().first ?? 0) & 0xe0 == 0xe0) { return "mp3" }
            return selfContainedMovie(data) ? "m4a" : nil
        case .video: return selfContainedMovie(data) ? "mp4" : nil
        default: return nil
        }
    }

    // Model I/O loads dependencies automatically. Accept only an ASCII OBJ subset
    // with no materials, sidecars, continuations or other directives. USD and USDZ
    // may reference files outside the response even when the archive itself is valid.
    private static func isTriangleMesh(_ data: Data) -> Bool {
        var vertices: [SIMD3<Float>] = []
        var hasFace = false
        var start = data.startIndex
        // Bound time spent on many tiny lines as well as bytes and line length.
        var linesLeft = 200_000
        while start < data.endIndex {
            guard linesLeft > 0 else { return false }
            linesLeft -= 1
            let end = data[start...].prefix(513).firstIndex(of: 10) ?? data.endIndex
            guard end - start <= 512 else { return false }
            var line = data[start..<end]
            start = end + 1
            if line.last == 13 { line = line.dropLast() }
            guard line.allSatisfy({ $0 == 9 || ((32...126).contains($0) && $0 != 92) }) else { return false }
            let fields = String(decoding: line, as: UTF8.self).split(maxSplits: 4, whereSeparator: { $0 == " " || $0 == "\t" })
            guard let command = fields.first, !command.hasPrefix("#") else { continue }
            guard fields.count == 4 else { return false }
            switch command {
            case "v":
                func coordinate(_ field: Substring) -> Float? {
                    guard field.utf8.count <= 32, field.utf8.allSatisfy({ "0123456789+-.Ee".utf8.contains($0) }),
                          let value = Float(field), abs(value) <= 1_000_000 else { return nil }
                    return value
                }
                guard let x = coordinate(fields[1]), let y = coordinate(fields[2]), let z = coordinate(fields[3]) else { return false }
                vertices.append(SIMD3(x, y, z))
            case "f":
                func vertex(_ field: Substring) -> SIMD3<Float>? {
                    guard field.first != "0", field.utf8.allSatisfy({ (48...57).contains($0) }),
                          let index = Int(field), index > 0, index <= vertices.count else { return nil }
                    return vertices[index - 1]
                }
                guard let a = vertex(fields[1]), let b = vertex(fields[2]), let c = vertex(fields[3]),
                      simd_length_squared(simd_cross(b - a, c - a)) > 0 else { return false }
                hasFace = true
            default: return false
            }
        }
        return hasFace
    }

    private static func selfContainedMovie(_ data: Data) -> Bool {
        // ISO BMFF: require a media payload, a movie box and local data references.
        // Reject extended/ambiguous reference tables and QuickTime reference movies.
        guard data.dropFirst(4).starts(with: "ftyp".utf8),
              data.range(of: Data("rmra".utf8)) == nil,
              data.range(of: Data("cmov".utf8)) == nil else { return false }
        func word(_ offset: Int) -> Int {
            data[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) }
        }
        var offset = data.startIndex, movie: Range<Int>?, payload = false
        while offset < data.endIndex {
            guard data.endIndex - offset >= 8 else { return false }
            let size = word(offset)
            guard size >= 8, size <= data.endIndex - offset else { return false }
            switch word(offset + 4) {
            case 0x6d6f6f76: // moov
                guard movie == nil else { return false }
                movie = offset + 8..<offset + size
            case 0x6d646174: payload = size > 8 // mdat
            case 0x66747970: // ftyp
                guard offset == data.startIndex, size >= 16 else { return false }
            case 0x66726565, 0x77696465, 0x736b6970: break // free, wide, skip
            default: return false
            }
            offset += size
        }
        guard payload, let movie else { return false }
        var start = movie.lowerBound, found = false
        let dref = Data("dref".utf8)
        while let tag = data.range(of: dref, in: start..<movie.upperBound) {
            let position = tag.lowerBound
            // One self-contained 'url ' entry, flags=1, with no location string.
            guard position >= movie.lowerBound + 4, movie.upperBound - position >= 24,
                  word(position - 4) == 28, word(position + 8) == 1, word(position + 12) == 12,
                  word(position + 16) == 0x75726c20, word(position + 20) == 1 else { return false }
            found = true
            start = position + 24
        }
        return found
    }
}
