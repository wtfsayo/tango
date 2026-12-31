import Foundation
import Compression

/// A bounded reader for the stored and deflated ZIP entries used by Origami documents.
nonisolated struct OrigamiArchive {
    static let limit = 256 * 1024 * 1024
    let data: Data

    func read() throws -> [String: Data] {
        guard data.count <= Self.limit, data.count >= 22 else { throw OrigamiImport.Error.invalidArchive }
        func number(_ offset: Int, _ count: Int) throws -> Int {
            guard offset >= 0, count >= 0, offset <= data.count - count else { throw OrigamiImport.Error.invalidArchive }
            var result = 0
            for i in 0..<count { result |= Int(data[data.startIndex + offset + i]) << (8 * i) }
            return result
        }
        let first = max(0, data.count - 65557)
        var end: Int?
        for i in stride(from: data.count - 22, through: first, by: -1) {
            if try number(i, 4) == 0x06054b50, i + 22 + (try number(i + 20, 2)) == data.count { end = i; break }
        }
        guard let end, try number(end + 4, 2) == 0, try number(end + 6, 2) == 0 else { throw OrigamiImport.Error.invalidArchive }
        let count = try number(end + 10, 2), size = try number(end + 12, 4), start = try number(end + 16, 4)
        guard count == (try number(end + 8, 2)), count <= 4000, start <= end, size == end - start else { throw OrigamiImport.Error.invalidArchive }
        var entries: [String: Data] = [:], offset = start, total = 0
        var regions: [Range<Int>] = []
        for _ in 0..<count {
            guard try number(offset, 4) == 0x02014b50 else { throw OrigamiImport.Error.invalidArchive }
            let flags = try number(offset + 8, 2), method = try number(offset + 10, 2)
            let crc = try number(offset + 16, 4), compressed = try number(offset + 20, 4), length = try number(offset + 24, 4)
            let nameLength = try number(offset + 28, 2), extra = try number(offset + 30, 2), comment = try number(offset + 32, 2)
            let local = try number(offset + 42, 4)
            guard flags & 1 == 0, method == 0 || method == 8, length <= Self.limit - total,
                  offset <= end - 46, nameLength + extra + comment <= end - offset - 46 else { throw OrigamiImport.Error.invalidArchive }
            let nameData = data.subdata(in: (offset + 46)..<(offset + 46 + nameLength))
            guard let name = String(data: nameData, encoding: .utf8), !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"),
                  !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
                  name.split(separator: "/", omittingEmptySubsequences: false).dropLast(name.hasSuffix("/") ? 1 : 0).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  entries[name] == nil, try number(local, 4) == 0x04034b50,
                  try number(local + 6, 2) == flags, try number(local + 8, 2) == method else { throw OrigamiImport.Error.invalidArchive }
            let localName = try number(local + 26, 2), localExtra = try number(local + 28, 2)
            guard local <= start - 30, localName + localExtra <= start - local - 30 else { throw OrigamiImport.Error.invalidArchive }
            let body = local + 30 + localName + localExtra
            guard localName == nameLength, data.subdata(in: (local + 30)..<(local + 30 + localName)) == nameData,
                  compressed <= start - body else { throw OrigamiImport.Error.invalidArchive }
            let region = local..<(body + compressed)
            guard !regions.contains(where: { $0.overlaps(region) }) else { throw OrigamiImport.Error.invalidArchive }
            regions.append(region)
            let bytes: Data
            if method == 0 {
                guard compressed == length else { throw OrigamiImport.Error.invalidArchive }
                bytes = data.subdata(in: body..<(body + compressed))
            } else {
                guard length > 0 else { throw OrigamiImport.Error.invalidArchive }
                var output = Data(count: length)
                let written = output.withUnsafeMutableBytes { dst in
                    data.withUnsafeBytes { src in
                        compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, length,
                                                  src.bindMemory(to: UInt8.self).baseAddress!.advanced(by: body), compressed,
                                                  nil, COMPRESSION_ZLIB)
                    }
                }
                guard written == length else { throw OrigamiImport.Error.invalidArchive }
                bytes = output
            }
            var checksum: UInt32 = 0xffffffff
            for byte in bytes {
                checksum ^= UInt32(byte)
                for _ in 0..<8 { checksum = (checksum >> 1) ^ (checksum & 1 == 0 ? 0 : 0xedb88320) }
            }
            guard Int(checksum ^ 0xffffffff) == crc else { throw OrigamiImport.Error.invalidArchive }
            entries[name] = bytes
            total += length
            offset += 46 + nameLength + extra + comment
        }
        guard offset == end else { throw OrigamiImport.Error.invalidArchive }
        return entries
    }
}
