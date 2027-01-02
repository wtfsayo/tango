import Darwin
import Foundation
import Testing
@testable import PaperEditor

@Suite struct OrigamiComponentFolderTests {
    private func withFolder(_ body: (URL) throws -> Void) throws {
        let manager = FileManager.default
        let parent = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = parent.appendingPathComponent("Button.diamond", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: parent) }
        try Data([1, 2, 3]).write(to: folder.appendingPathComponent("graph"))
        try body(folder)
    }

    @Test func graphAloneAndDirectResources() throws {
        try withFolder { folder in
            try Data([4]).write(to: folder.appendingPathComponent("preview.png"))
            let light = try OrigamiComponentFolder.read(folder)
            #expect(light.graph == Data([1, 2, 3]))
            #expect(light.assets.isEmpty)

            let resources = folder.appendingPathComponent("resources", isDirectory: true)
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: false)
            let files = ["12.PNG": Data([0, 255]), "13": Data([1]), "legacy.js": Data([2]), "a.json": Data()]
            for (name, bytes) in files { try bytes.write(to: resources.appendingPathComponent(name)) }
            for name in ["12.PNG.BOOKMARK", ".hidden.png", "notes.txt"] {
                try Data([5]).write(to: resources.appendingPathComponent(name))
            }
            let loaded = try OrigamiComponentFolder.read(folder)
            #expect(loaded.graph == light.graph)
            #expect(loaded.assets == files)
        }
    }

    @Test(arguments: ["", "graph", "resources", "resources/12.png"])
    func refusesLinksAtEveryLevel(path: String) throws {
        try withFolder { folder in
            let manager = FileManager.default
            let resources = folder.appendingPathComponent("resources", isDirectory: true)
            try manager.createDirectory(at: resources, withIntermediateDirectories: false)
            try Data([4]).write(to: resources.appendingPathComponent("12.png"))
            let item = path.isEmpty ? folder : folder.appendingPathComponent(path)
            let outside = folder.deletingLastPathComponent().appendingPathComponent("outside")
            try manager.moveItem(at: item, to: outside)
            try manager.createSymbolicLink(at: item, withDestinationURL: outside)
            #expect(throws: OrigamiImport.Error.invalidArchive) { try OrigamiComponentFolder.read(folder) }
        }
    }

    @Test func rejectsMissingGraphAndNonDirectoryResources() throws {
        try withFolder { folder in
            try Data().write(to: folder.appendingPathComponent("resources"))
            #expect(throws: OrigamiImport.Error.invalidArchive) { try OrigamiComponentFolder.read(folder) }
            try FileManager.default.removeItem(at: folder.appendingPathComponent("graph"))
            #expect(throws: OrigamiImport.Error.missingGraph) { try OrigamiComponentFolder.read(folder) }
        }
    }

    @Test func rejectsSpecialFilesAndInvalidNames() throws {
        try withFolder { folder in
            let manager = FileManager.default
            let resources = folder.appendingPathComponent("resources", isDirectory: true)
            try manager.createDirectory(at: resources, withIntermediateDirectories: false)
            let file = resources.appendingPathComponent("1.png")
            try #require(mkfifo(file.path, 0o600) == 0)
            #expect(throws: OrigamiImport.Error.invalidArchive) { try OrigamiComponentFolder.read(folder) }
            try manager.removeItem(at: file)
            try manager.createDirectory(at: file, withIntermediateDirectories: false)
            #expect(throws: OrigamiImport.Error.invalidArchive) { try OrigamiComponentFolder.read(folder) }
            try manager.removeItem(at: file)
            try Data([1]).write(to: resources.appendingPathComponent("..\\escape.png"))
            #expect(throws: OrigamiImport.Error.invalidArchive) { try OrigamiComponentFolder.read(folder) }
        }
    }

    @Test func rejectsCaseFoldedAssetCollisions() throws {
        try withFolder { folder in
            let resources = folder.appendingPathComponent("resources", isDirectory: true)
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: false)
            // APFS can distinguish these even on a case-insensitive volume.
            try Data([1]).write(to: resources.appendingPathComponent("Straße.png"))
            let other = resources.appendingPathComponent("STRASSE.png")
            guard !FileManager.default.fileExists(atPath: other.path) else { return }
            try Data([2]).write(to: other)
            #expect(throws: OrigamiImport.Error.invalidArchive) { try OrigamiComponentFolder.read(folder) }
        }
    }

    @Test func resourceBudgetIncludesGraph() throws {
        try withFolder { folder in
            let resources = folder.appendingPathComponent("resources", isDirectory: true)
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: false)
            let file = resources.appendingPathComponent("12.png")
            try Data().write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(OrigamiArchive.limit))
            try handle.close()
            #expect(throws: OrigamiImport.Error.invalidArchive) { try OrigamiComponentFolder.read(folder) }
        }
    }
}
