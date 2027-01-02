import AppKit
import Darwin
import PaperModel
import UniformTypeIdentifiers

/// The only way a file URL enters an MCP document request. Tests substitute the
/// panels and the window, not the package readers, writer or publication step.
struct AgentFilePanels {
    var open: () -> URL? = {
        let panel = NSOpenPanel()
        panel.title = "Open a Copy for an Agent"
        panel.message = "Choose a local prototype or Origami component. The agent can read and edit the untitled copy, including its assets."
        panel.allowedContentTypes = [.tango, .tangoPrototype] + PrototypeImport.origamiTypes
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open Copy"
        return panel.runModal() == .OK ? panel.url : nil
    }
    var save: (String) -> URL? = { name in
        let panel = NSSavePanel()
        panel.title = "Save a Copy for an Agent"
        panel.message = "An agent asked to save a copy of “\(name)”. Choose a new local file. Existing files won’t be replaced."
        panel.allowedContentTypes = [.tango]
        panel.nameFieldStringValue = "Copy.tango"
        panel.prompt = "Save Copy"
        return panel.runModal() == .OK ? panel.url : nil
    }
    var duplicate: (URL, String) throws -> DocumentStore? = { url, name in
        PaperDocument.beginCaptureLoaded()
        defer { PaperDocument.endCaptureLoaded() }
        _ = try NSDocumentController.shared.duplicateDocument(withContentsOf: url, copying: false, displayName: name)
        return PaperDocument.endCaptureLoaded()?.store
    }
}

struct AgentFileRequest {
    struct Target {
        let id: String
        let store: DocumentStore
        let revision: Int

        func check(_ documents: OpenDocuments) throws {
            guard documents.all.contains(where: { $0.entry.id == id && $0.store === store }),
                  store.documentRevision == revision else {
                throw AssistantToolbox.Problem("Document closed or revision mismatch. Read list_documents and get_document before saving a copy.")
            }
        }
    }

    let target: Target?
    let job: AgentFileJob

    init(_ name: String, _ args: [String: Any], documents: OpenDocuments, panels: AgentFilePanels) throws {
        if name == "open_document" {
            guard let url = panels.open() else { throw AssistantToolbox.Problem("Open cancelled.") }
            target = nil
            job = AgentFileJob(url: url, snapshot: nil)
        } else {
            guard let id = args["document"] as? String,
                  let document = documents.all.first(where: { $0.entry.id == id }) else {
                throw AssistantToolbox.Problem("Use an exact open document ID from list_documents.")
            }
            guard args["documentRevision"] != nil else {
                throw AssistantToolbox.Problem("Pass documentRevision from get_document.")
            }
            let revision = try AgentServer.pageNumber("documentRevision", in: args, default: -1, range: 0...Int.max)
            let selected = Target(id: id, store: document.store, revision: revision)
            try selected.check(documents)
            guard let url = panels.save(document.entry.name) else { throw AssistantToolbox.Problem("Save cancelled.") }
            // AppKit runs a nested event loop while the panel is open.
            try selected.check(documents)
            target = selected
            job = AgentFileJob(url: url, snapshot: document.store.package)
        }
    }
}

/// Only value types cross to the worker. Stage a save beside its destination so
/// publication is one exclusive rename, even on a different volume from /tmp.
nonisolated struct AgentFileJob: Sendable {
    let url: URL
    let snapshot: DocumentPackage?

    func stage() throws -> AgentFileStage {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let parent = url.deletingLastPathComponent()
        let volume = snapshot == nil ? url : parent
        guard try volume.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let package: DocumentPackage
        var warnings = 0
        if let snapshot {
            guard url.pathExtension.lowercased() == DocumentPackage.fileExtension,
                  !parent.resolvingSymlinksInPath().pathComponents.contains(where: { $0.lowercased().hasSuffix(".tango") })
            else { throw CocoaError(.fileWriteInvalidFileName) }
            package = snapshot
        } else {
            switch url.pathExtension.lowercased() {
            case DocumentPackage.fileExtension:
                try checkPackage()
                package = try DocumentPackage(contentsOf: url)
            case DocumentPackage.archiveFileExtension:
                package = try DocumentPackage(archiveContentsOf: url)
            case "origami", "diamond":
                let imported = try PrototypeImport.load(url)
                package = imported.package
                warnings = imported.warnings.count
            default: throw CocoaError(.fileReadUnsupportedScheme)
            }
        }
        let base = snapshot == nil ? FileManager.default.temporaryDirectory : parent
        let folder = base.appendingPathComponent(".Tango-\(UUID().uuidString)", isDirectory: true)
        let staged = AgentFileStage(package: folder.appendingPathComponent("Copy.tango"),
                                    size: package.document.screen.value(.size).sizeValue, warningCount: warnings)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try package.write(to: staged.package)
            return staged
        } catch {
            staged.remove()
            throw error
        }
    }

    /// Bound a loose package before FileWrapper loads its contents, as for .tangoz.
    private func checkPackage() throws {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let root = try url.resourceValues(forKeys: keys)
        guard root.isDirectory == true, root.isSymbolicLink == false,
              let entries = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var remaining = DocumentPackage.archiveMostBytes
        var files = 0
        for case let entry as URL in entries {
            let info = try entry.resourceValues(forKeys: keys)
            guard info.isSymbolicLink == false else { throw CocoaError(.fileReadCorruptFile) }
            if info.isDirectory == true { continue }
            files += 1
            guard info.isRegularFile == true, files <= DocumentPackage.archiveMostFiles + 1,
                  let size = info.fileSize, (0...remaining).contains(size) else { throw CocoaError(.fileReadTooLarge) }
            remaining -= size
        }
    }
}

nonisolated struct AgentFileStage: Sendable {
    let package: URL
    let size: Size2
    let warningCount: Int

    func remove() { try? FileManager.default.removeItem(at: package.deletingLastPathComponent()) }

    func publish(at destination: URL) throws {
        guard renamex_np(package.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST {
                throw AssistantToolbox.Problem("That destination already exists. Choose a new name for the copy.")
            }
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
