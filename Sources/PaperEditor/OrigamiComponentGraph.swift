import Foundation

/// A standalone Diamond component is a definition, not a document. Give it one instance
/// so the normal importer expands its published interface and body together (spec 7.3, 7.9).
nonisolated enum OrigamiComponentGraph {
    static func instantiate(_ data: Data) throws -> Data {
        guard data.count <= OrigamiArchive.limit, data.dropFirst(4).prefix(4).elementsEqual("ORGM".utf8) else {
            throw OrigamiImport.Error.invalidGraph
        }
        let input = OrigamiFlatbuffer(data: data.startIndex == 0 ? data : Data(data))
        let file = try input.reference(0)
        guard file >= 8, let definition = try input.table(file, 4) else { throw OrigamiImport.Error.invalidGraph }
        let compatibility = try input.scalar(file, 0, 4), version = try input.scalar(file, 1, 4)
        try OrigamiFlatbuffer.checkVersion(Int32(bitPattern: UInt32(version)), compatibility: Int32(bitPattern: UInt32(compatibility)))
        let builtin = try input.scalar(definition, 1, 2)
        guard try input.scalar(definition, 11, 2) == 2, builtin == 0 || builtin == 7000,
              let prototype = try input.string(definition, 2), !prototype.isEmpty else { throw OrigamiImport.Error.invalidGraph }

        // Check the targets we relink while offsets are still relative to the source.
        // OrigamiGraph decodes the body and the contents of each resource on load.
        func tables(_ parent: Int, _ field: Int) throws -> [Int] {
            let entries = try input.vector(parent, field)
            for entry in entries { _ = try input.field(entry, 0) }
            return entries
        }
        let dependencies = try tables(file, 14)
        // componentDefinitions admits 10,000 external components including this one.
        guard dependencies.count < 10_000 else { throw OrigamiImport.Error.invalidGraph }
        for field in [2, 9, 15] { _ = try tables(file, field) }
        for field in [5, 13] { _ = try input.string(file, field) }
        for field in [3, 6, 10, 11, 12] {
            if let table = try input.table(file, field) { _ = try input.field(table, 0) }
        }
        for field in [5, 6, 9, 10] { _ = try tables(definition, field) }
        _ = try input.string(definition, 4)
        if let hierarchy = try input.table(definition, 3) { _ = try tables(hierarchy, 1) }
        if let reference = try input.table(definition, 13) { _ = try input.field(reference, 0) }

        var prefix = Prefix()
        let root = prefix.table(16, at: 0)
        prefix.set(root, 0, compatibility)
        prefix.set(root, 1, version)
        let graph = prefix.table(12, at: prefix.slot(root, 4))
        prefix.set(graph, 0, 1)
        prefix.set(graph, 11, 1) // ROOT
        let instanceID: UInt64 = 2
        let hierarchy = prefix.table(3, at: prefix.slot(graph, 3))
        let children = prefix.vector(builtin == 7000 ? 1 : 0, at: prefix.slot(hierarchy, 1))
        if builtin == 7000 {
            let layer = prefix.table(3, at: children)
            prefix.set(layer, 0, instanceID)
        }
        let patches = prefix.vector(1, at: prefix.slot(graph, 9))
        let instance = prefix.table(14, at: patches)
        prefix.set(instance, 0, instanceID)
        prefix.set(instance, 1, builtin)
        prefix.set(instance, 11, 5) // COMPONENT_INSTANCE
        let external = prefix.vector(1 + dependencies.count, at: prefix.slot(root, 14))
        let component = prefix.table(3, at: external)
        let container = prefix.table(3, at: prefix.slot(component, 0))

        // Keep the source payload intact: all its internal relative offsets still work.
        let base = prefix.data.count
        guard base <= OrigamiArchive.limit - data.count else { throw OrigamiImport.Error.invalidGraph }
        for field in [2, 5, 6, 9, 10, 11, 12, 13, 15] {
            if let target = try input.table(file, field) { prefix.link(prefix.slot(root, field), base + target) }
        }
        for field in [2, 4, 5, 6, 13] {
            if let target = try input.table(definition, field) { prefix.link(prefix.slot(instance, field), base + target) }
        }
        prefix.link(prefix.slot(container, 0), base + definition)
        if let values = try input.table(file, 3) { prefix.link(prefix.slot(container, 1), base + values) }
        for (index, dependency) in dependencies.enumerated() {
            prefix.link(external + 4 * (index + 1), base + dependency)
        }
        prefix.data.append(data)
        return prefix.data
    }

    /// Only writes forward links within the archive limit. Eight-byte slots keep every
    /// scalar aligned; the vtable advertises just the fields written by the wrapper.
    struct Prefix {
        var data = Data([0, 0, 0, 0, 79, 82, 71, 77])

        mutating func write<T: FixedWidthInteger>(_ value: T, at offset: Int) {
            data.withUnsafeMutableBytes { $0.storeBytes(of: value.littleEndian, toByteOffset: offset, as: T.self) }
        }

        mutating func link(_ offset: Int, _ target: Int) { write(UInt32(target - offset), at: offset) }

        struct Table {
            let object: Int
            let vtable: Int
        }

        mutating func table(_ fields: Int, at offset: Int) -> Table {
            let length = 4 + 2 * fields, size = 8 + 8 * fields
            let table = (data.count + length + 7) & ~7
            let vtable = table - length
            data.count = table + size
            link(offset, table)
            write(UInt16(length), at: vtable)
            write(UInt16(size), at: vtable + 2)
            write(UInt32(length), at: table)
            return Table(object: table, vtable: vtable)
        }

        mutating func slot(_ table: Table, _ field: Int) -> Int {
            let relative = 8 + 8 * field
            write(UInt16(relative), at: table.vtable + 4 + 2 * field)
            return table.object + relative
        }

        mutating func set(_ table: Table, _ field: Int, _ value: UInt64) {
            write(value, at: slot(table, field))
        }

        mutating func vector(_ count: Int, at offset: Int) -> Int {
            let start = data.count
            data.count += 4 * (1 + count)
            link(offset, start)
            write(UInt32(count), at: start)
            return start + 4
        }
    }
}
