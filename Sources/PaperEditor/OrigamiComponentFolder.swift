import Darwin
import Foundation

/// The unpacked form of an Origami component (spec 7.9). Only the selected
/// directory is opened by path; all lookups inside it are single names.
nonisolated enum OrigamiComponentFolder {
    private static let invalid = OrigamiImport.Error.invalidArchive
    private static let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC

    static func read(_ url: URL) throws -> (graph: Data, assets: [String: Data]) {
        var path = url.path
        while path.last == "/" { path.removeLast() } // A trailing slash can dereference a directory link.
        guard url.isFileURL, [nil, "", "localhost"].contains(url.host),
              url.pathExtension.lowercased() == "diamond", !path.utf8.contains(0) else { throw invalid }
        let root = open(path, flags | O_DIRECTORY)
        guard root >= 0 else { throw invalid }
        defer { close(root) }

        var remaining = OrigamiArchive.limit
        let graph = try file("graph", in: root, expected: regularFile("graph", in: root), remaining: &remaining)
        let resources = openat(root, "resources", flags | O_DIRECTORY)
        guard resources >= 0 else {
            if errno == ENOENT { return (graph, [:]) }
            throw invalid
        }
        guard let directory = fdopendir(resources) else {
            close(resources)
            throw invalid
        }
        defer { closedir(directory) }

        var assets: [String: Data] = [:]
        var names = Set<String>()
        var count = 1 // The graph counts toward OrigamiArchive's 4,000 entries.
        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                guard errno == 0 else { throw invalid }
                break
            }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(validating: $0.prefix(length), as: UTF8.self)
            }
            guard let name else { throw invalid }
            if name == "." || name == ".." { continue }
            count += 1
            guard count <= 4000, !name.isEmpty,
                  !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 || "/\\:".unicodeScalars.contains($0) }),
                  names.insert(name.folding(options: .caseInsensitive, locale: nil)).inserted else { throw invalid }
            let expected = try regularFile(name, in: resources)
            // Don't open bookmarks, Finder metadata or unrelated files, even for a peek.
            guard isResource(name) else { continue }
            assets[name] = try file(name, in: resources, expected: expected, remaining: &remaining)
        }
        return (graph, assets)
    }

    private static func isResource(_ name: String) -> Bool {
        guard !name.hasPrefix(".") else { return false }
        if let id = UInt64(name) { return id != 0 && String(id) == name }
        return OrigamiGraph.resourceExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    // Check before opening a possible device, then check the opened file in case it changed.
    private static func regularFile(_ name: String, in directory: Int32) throws -> stat {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT && name == "graph" { throw OrigamiImport.Error.missingGraph }
            throw invalid
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw invalid }
        return info
    }

    private static func file(_ name: String, in directory: Int32, expected: stat, remaining: inout Int) throws -> Data {
        let fd = openat(directory, name, flags)
        guard fd >= 0 else { throw invalid }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_dev == expected.st_dev, info.st_ino == expected.st_ino,
              info.st_size >= 0, info.st_size <= remaining else { throw invalid }
        let bytes = try handle.read(upToCount: Int(info.st_size) + 1) ?? Data()
        guard bytes.count == info.st_size else { throw invalid }
        remaining -= bytes.count
        return bytes
    }
}
