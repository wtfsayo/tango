import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import PaperEngine
import PaperModel

/// Spec 7.7: only the prototype's own files and selections confirmed by the picker.
/// The host starts this on demand. No Photos access, even to obtain metadata.
final class PrototypePhotoSource {
    var wake: (() -> Void)?
    private var inputs: Inputs?
    private(set) var scan: Task<Void, Never>?
    private var movies: [String: URL] = [:]
    private var posters: [URL: CGImage] = [:]
    private var requested: Set<URL> = []
    private var queue: [URL] = []
    private(set) var generating: Task<Void, Never>?

    isolated deinit { cancel() }

    func cancel() {
        scan?.cancel()
        generating?.cancel()
        scan = nil
        generating = nil
        inputs = nil
        movies.removeAll()
        posters.removeAll()
        requested.removeAll()
        queue.removeAll()
    }

    func refresh(assets: [String: Data], selected: [String: URL], publish: @escaping (OrigamiPhotoLibrary) -> Void) {
        let next = Inputs(assets: assets, selected: selected)
        guard inputs?.matches(next) != true else { return }
        cancel()
        inputs = next
        scan = Task { [weak self] in
            guard let result = await next.read(), !Task.isCancelled, let self else { return }
            self.scan = nil
            self.movies = result.movies
            publish(result.library)
        }
    }

    func movieURL(named name: String) -> URL? { movies[name] }

    /// Outer nil: not a movie, use PictureStore. Inner nil: don't try to decode movie
    /// bytes as a still. Ask for each distinct first frame at most once, one at a time.
    func poster(named name: String) -> CGImage?? {
        guard let url = movies[name] else { return nil }
        if requested.insert(url).inserted {
            queue.append(url)
            if generating == nil {
                generating = Task { [weak self] in
                    while !Task.isCancelled, let url = self?.queue.first {
                        let image = await Inputs.poster(url)
                        guard !Task.isCancelled, let self else { return }
                        self.queue.removeFirst()
                        if let image {
                            self.posters[url] = image
                            self.wake?()
                        }
                    }
                    if !Task.isCancelled { self?.generating = nil }
                }
            }
        }
        return .some(posters[url])
    }

    private nonisolated struct Inputs: Sendable {
        let assets: [String: Data]
        let selected: [String: URL]
        typealias Asset = OrigamiPhotoLibrary.Asset

        // Holding the previous Data makes a storage comparison safe across edits,
        // without comparing a movie byte by byte on the main actor.
        func matches(_ other: Inputs) -> Bool {
            guard assets.count == other.assets.count, selected == other.selected else { return false }
            return assets.allSatisfy { name, data in
                guard let next = other.assets[name], next.count == data.count else { return false }
                if data.count <= 16 { return data == next }
                return data.withUnsafeBytes { a in next.withUnsafeBytes { a.baseAddress == $0.baseAddress } }
            }
        }

        @concurrent func read() async -> (library: OrigamiPhotoLibrary, movies: [String: URL])? {
            guard !Task.isCancelled else { return nil }
            var items: [Asset] = [], albums: [OrigamiPhotoLibrary.Album] = []
            var movies: [String: URL] = [:]
            var movieBytes = 512 << 20
            for name in assets.keys.sorted().prefix(512) {
                guard !Task.isCancelled else { return nil }
                guard !name.isEmpty, name.utf8.count <= 255, !name.hasPrefix("."),
                      !name.contains(where: { "/\\:\0".contains($0) }), let data = assets[name] else { continue }
                let suffix = (name as NSString).pathExtension.lowercased()
                if ["mov", "mp4", "m4v"].contains(suffix) {
                    // Bound both staged files and the worst case of every poster being shown.
                    guard movies.count < 16, data.count <= movieBytes,
                          data.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) else { continue }
                    movieBytes -= data.count
                    guard let url = try? Self.stage(data, name: name), let item = await Self.movie(url, name: name) else { continue }
                    movies[name] = url
                    items.append(item)
                } else if data.count <= 64 << 20, let source = CGImageSourceCreateWithData(data as CFData, nil),
                          let item = Self.photo(source, name: name) {
                    items.append(item)
                }
            }
            if !items.isEmpty { albums.append(.init(title: "Prototype", names: items.map(\.name))) }
            let start = items.count
            for name in selected.keys.sorted().prefix(512) {
                guard !Task.isCancelled else { return nil }
                guard name.hasPrefix("library:"), name.utf8.count <= 255, let url = selected[name],
                      url.isFileURL, url.host?.isEmpty != false,
                      let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= 64 << 20,
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let item = Self.photo(source, name: name) else { continue }
                items.append(item)
            }
            if items.count > start { albums.append(.init(title: "Selected", names: items[start...].map(\.name))) }
            return (.init(assets: items, albums: albums, authorized: true), movies)
        }

        private static func photo(_ source: CGImageSource, name: String) -> Asset? {
            guard let type = CGImageSourceGetType(source) as String?,
                  ["public.jpeg", "public.png", "public.heic", "public.heif", "public.tiff", "public.avif",
                   "com.compuserve.gif", "org.webmproject.webp", "com.microsoft.bmp"].contains(type),
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  var w = info[kCGImagePropertyPixelWidth] as? Double,
                  var h = info[kCGImagePropertyPixelHeight] as? Double,
                  w > 0, h > 0, w <= 16384, h <= 16384, w * h <= 64_000_000 else { return nil }
            if (5...8).contains(info[kCGImagePropertyOrientation] as? Int ?? 1) { swap(&w, &h) }
            let exif = info[kCGImagePropertyExifDictionary] as? [CFString: Any]
            var created: Double = 0
            if let original = exif?[kCGImagePropertyExifDateTimeOriginal] as? String {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "yyyy:MM:dd HH:mm:ssZZZZZ"
                let offset = exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String ?? "Z"
                created = formatter.date(from: original + offset)?.timeIntervalSince1970 ?? 0
            }
            return Asset(name: name, size: Size2(width: w, height: h), created: created)
        }

        // Use VideoFiles' content address, but keep hashing and writing off the main actor.
        private static func stage(_ data: Data, name: String) throws -> URL {
            let digest = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
            try Task.checkCancellation()
            return try VideoFiles.stage(data, key: VideoFiles.fileName(digest: digest, for: name))
        }

        private static func localAsset(_ url: URL) -> AVURLAsset {
            AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        }

        private static func movie(_ url: URL, name: String) async -> Asset? {
            let asset = localAsset(url)
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let natural = try? await track.load(.naturalSize), let transform = try? await track.load(.preferredTransform),
                  let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0,
                  (try? await asset.load(.isPlayable)) == true else { return nil }
            let shown = CGRect(origin: .zero, size: natural).applying(transform)
            guard shown.width > 0, shown.height > 0, shown.width <= 16384, shown.height <= 16384 else { return nil }
            let creation = try? await asset.load(.creationDate)
            let date = try? await creation?.load(.dateValue)
            return Asset(name: name, size: Size2(width: shown.width, height: shown.height), video: true,
                         duration: seconds, created: date?.timeIntervalSince1970 ?? 0)
        }

        @concurrent static func poster(_ url: URL) async -> CGImage? {
            let generator = AVAssetImageGenerator(asset: localAsset(url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 768, height: 768)
            return try? await generator.image(at: .zero).image
        }
    }
}
