import AppKit
import ImageIO
import PaperModel
import UniformTypeIdentifiers

package enum PrototypeImport {
    static let origamiTypes = [
        UTType(filenameExtension: "origami"),
        UTType(importedAs: "com.facebook.diamond.composition", conformingTo: .package),
    ].compactMap { $0 }

    package nonisolated static func load(
        _ url: URL, sourceProfile: OrigamiImport.SourceProfile? = nil
    ) throws -> (package: DocumentPackage, warnings: [String]) {
        try load(url, sourceProfile: sourceProfile, observer: nil)
    }

    nonisolated static func load(
        _ url: URL, sourceProfile: OrigamiImport.SourceProfile? = nil,
        observer: ((OrigamiGraph) -> Void)?
    ) throws -> (package: DocumentPackage, warnings: [String]) {
        if url.pathExtension.lowercased() == "diamond" {
            let folder = try OrigamiComponentFolder.read(url)
            let graph = try OrigamiComponentGraph.instantiate(folder.graph)
            return try OrigamiImport.convert(graph, assets: folder.assets, scriptFiles: folder.assets,
                                             sourceProfile: sourceProfile ?? .displayP3, observer: observer)
        }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= 256 * 1024 * 1024 else {
            throw CocoaError(.fileReadTooLarge, userInfo: [NSURLErrorKey: url])
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        switch url.pathExtension.lowercased() {
        case "origami":
            if let sourceProfile {
                return try OrigamiImport.load(
                    data, sourceProfile: sourceProfile, preview: nil, observer: observer
                )
            }
            let base = url.deletingPathExtension()
            let preview = base.deletingLastPathComponent().appendingPathComponent(".\(base.lastPathComponent).png")
            return try OrigamiImport.load(
                data, sourceProfile: .displayP3, preview: preview, observer: observer
            )
        case "json": return try FigmaImport.load(data)
        default: throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSURLErrorKey: url])
        }
    }

    /// Origami's welcome projects can include a color-tagged preview. Only use it
    /// to disambiguate the two source profiles, never as a replacement for artwork.
    nonisolated static func matchesSRGB(_ url: URL, background: ColorValue, size: Size2) -> Bool {
        guard background.alpha == 1, size.width > 0, size.height > 0,
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink == false, let bytes = info.fileSize, bytes <= 16 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetType(source) == UTType.png.identifier as CFString,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyProfileName] != nil,
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(width), (1...8192).contains(height),
              abs(Double(width) - Double(height) * size.width / size.height) <= 1,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 128
              ] as CFDictionary),
              let bitmap = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        let wide = OrigamiImport.SourceProfile.displayP3.sRGBColor(background)
        var matches = 0
        for y in 0..<64 {
            for x in [0, 63] {
                let p = pixels.advanced(by: y * 256 + x * 4)
                guard p[3] == 255 else { continue }
                func distance(_ color: ColorValue) -> Double {
                    max(abs(Double(p[0]) - color.red * 255), abs(Double(p[1]) - color.green * 255),
                        abs(Double(p[2]) - color.blue * 255))
                }
                let error = distance(background)
                if error <= 3, error + 3 < distance(wide) { matches += 1 }
            }
        }
        return matches > 64
    }

    static func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "Import from Origami or Figma"
        panel.message = "Choose an Origami prototype, an Origami component (.diamond), or a Figma JSON export. Tango opens an editable copy."
        panel.allowedContentTypes = [.json] + origamiTypes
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
