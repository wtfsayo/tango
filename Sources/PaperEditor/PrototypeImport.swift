import AppKit
import PaperModel
import UniformTypeIdentifiers

package enum PrototypeImport {
    package nonisolated static func load(
        _ url: URL, sourceProfile: OrigamiImport.SourceProfile = .displayP3
    ) throws -> (package: DocumentPackage, warnings: [String]) {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= 256 * 1024 * 1024 else {
            throw CocoaError(.fileReadTooLarge, userInfo: [NSURLErrorKey: url])
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        switch url.pathExtension.lowercased() {
        case "origami": return try OrigamiImport.load(data, sourceProfile: sourceProfile)
        case "json": return try FigmaImport.load(data)
        default: throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSURLErrorKey: url])
        }
    }

    static func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "Import from Origami or Figma"
        panel.message = "Choose an Origami prototype or a Figma JSON export. Tango opens an editable copy."
        panel.allowedContentTypes = [.json, UTType(filenameExtension: "origami") ?? .data]
        panel.prompt = "Import"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { await open(url) }
        }
    }

    private static func open(_ url: URL) async {
        let name = url.deletingPathExtension().lastPathComponent
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let copy = folder.appendingPathComponent("Import.tango")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            let warnings = try await Task.detached(priority: .userInitiated) {
                let result = try load(url)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                try result.package.write(to: copy)
                return result.warnings
            }.value
            _ = try NSDocumentController.shared.duplicateDocument(withContentsOf: copy, copying: false, displayName: name)
            if !warnings.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Some details changed during import"
                alert.informativeText = "The original file is unchanged. Review these differences before saving your copy."
                let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 410, height: 160))
                scroll.hasVerticalScroller = true
                let text = NSTextView(frame: scroll.contentView.bounds)
                text.isEditable = false
                text.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                text.string = warnings.joined(separator: "\n\n")
                scroll.documentView = text
                alert.accessoryView = scroll
                alert.addButton(withTitle: "View Prototype")
                alert.runModal()
            }
        } catch {
            NSApp.presentError(error)
        }
    }
}
