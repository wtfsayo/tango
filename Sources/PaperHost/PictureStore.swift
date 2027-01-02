import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import PaperEngine
import PaperModel
import PaperRender

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// The pictures a running prototype shows, by the name a view's `image` gives: the
/// document's assets, pictures a Network Request or an AI patch brought (which live with
/// whoever runs the prototype, not in the document), photos the Camera took, and the files
/// of extensions. A renderer's `imageProvider` asks here.
public final class PictureStore {
    public init() {}

    private var fields: [String: (CGImage, SceneHeightField)] = [:]

    /// Only the Surface Sample patch needs CPU access to a relief map.
    func heightField(_ name: String, assets: [String: Data]) -> SceneHeightField? {
        guard let image = asset(named: name, in: assets) else { return nil }
        if let (source, field) = fields[name], source === image { return field }
        let w = image.width, h = image.height
        guard w > 0, h > 0, w <= 4096, h <= 4096,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var samples = [UInt8](repeating: 0, count: w*h)
        withExtendedLifetime(context) {
            for i in samples.indices { samples[i] = bytes[4*i] }
        }
        guard let field = SceneHeightField(width: w, height: h, samples: samples) else { return nil }
        if fields.count >= 4 { fields.removeAll() }
        fields[name] = (image, field)
        return field
    }

    // MARK: Decoding

    /// A picture file's bytes as a picture, or nil when they are not one. A photo whose
    /// file says it is stored turned (EXIF orientation, as a phone's camera writes it) is
    /// turned upright, on both platforms: `UIImage.cgImage` hands back the pixels as stored.
    public nonisolated static func decode(_ data: Data) -> CGImage? {
        if let upright = uprightIfTurned(data) { return upright }
        #if canImport(AppKit)
        return NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        return UIImage(data: data)?.cgImage
        #endif
    }

    /// The picture drawn upright when its file says it is stored turned, or nil when it is
    /// not turned (or ImageIO cannot read it).
    nonisolated static func uprightIfTurned(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue, orientation > 1, orientation <= 8,
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, width > 0, height > 0
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// What a decoded picture costs to keep, in bytes.
    nonisolated static func cost(of picture: CGImage?) -> Int {
        guard let picture else { return 0 }
        return max(picture.bytesPerRow * picture.height, picture.width * picture.height * 4)
    }

    // MARK: Finding a picture

    /// Photos the Camera patch took (`capture:N`) that the host's device services keep
    /// themselves (the Mac's `DeviceServices`). A host can keep them here instead
    /// (`keepPhoto`), so they last as long as the prototype rather than the view showing it.
    public var libraryPhoto: ((String) -> CGImage?)?
    /// Outer nil means this isn't a movie. A pending poster must not fall through to image decoding.
    var moviePoster: ((String) -> CGImage??)?
    public var captured: ((String) -> CGImage?)?
    weak var generated: OrigamiBase64Resources?

    /// How many photos are kept; past it the oldest goes.
    public static let mostPhotos = 5
    private var photos: [String: CGImage] = [:]
    private var photoOrder: [String] = []
    private var photoCount = 0

    /// Keeps a photo the Camera patch took, and gives the name its Photo output carries.
    public func keepPhoto(_ image: CGImage) -> String {
        photoCount += 1
        let name = "capture:\(photoCount)"
        photos[name] = image
        photoOrder.append(name)
        while photoOrder.count > Self.mostPhotos {
            photos.removeValue(forKey: photoOrder.removeFirst())
        }
        return name
    }

    /// The picture `name` stands for, or nil.
    public func picture(named name: String, assets: [String: Data], registry: PatchRegistry?) -> CGImage? {
        if let poster = moviePoster?(name) { return poster }
        // Photos taken by the Camera patch live with the host, not in the document.
        if name.hasPrefix("capture:") { return photos[name] ?? captured?(name) }
        // So do pictures a Network Request fetched or an AI patch made.
        if name.hasPrefix("fetched:") || name.hasPrefix("ai:") { return kept(named: name) }
        if name.hasPrefix("library:") {
            if let cached = kept(named: name) { return cached }
            guard let image = libraryPhoto?(name) else { return nil }
            keep(image, named: name)
            return image
        }
        // A picture a view of an extension draws is one of the extension's own files.
        if let image = ExtensionImages.image(name, in: registry) { return image }
        return asset(named: name, in: assets)
    }

    /// The size and scale of a picture that lives with the host, for an imported Origami
    /// Image layer's Natural Size and Scale: a photo the Camera took, a picture a Network
    /// Request fetched or an AI patch made, a library photo, a file of an extension. Its size
    /// is in pixels. Snapshots keep their capture scale; network pictures assume 1×.
    /// Document assets share the renderer's upright, byte-sensitive decode cache.
    public func metadata(named name: String, assets: [String: Data] = [:], registry: PatchRegistry?) -> PictureMetadata? {
        let picture: CGImage?
        var assetName: String?
        if name.hasPrefix("capture:") {
            picture = photos[name] ?? captured?(name)
        } else if name.hasPrefix("fetched:") || name.hasPrefix("ai:") {
            // Looked up without touching: asking for a size is not showing the picture.
            picture = keptPictures[name]?.picture
        } else if name.hasPrefix("library:") || name.hasPrefix("ext:") {
            picture = self.picture(named: name, assets: [:], registry: registry)
        } else {
            picture = asset(named: name, in: assets)
            if generated?.decoded[name] == nil { assetName = name }
        }
        guard let picture else { return nil }
        var metadata = PictureMetadata(size: Size2(width: Double(picture.width), height: Double(picture.height)),
                                       scale: keptPictures[name]?.scale ?? 1)
        metadata.assetName = assetName
        return metadata
    }

    // MARK: Assets

    private var decoded: [String: (data: Data, picture: CGImage?, cost: Int)] = [:]
    /// The decoded assets, the one shown longest ago first.
    private var decodedOrder: [String] = []
    private var decodedBytes = 0
    /// How many decoded assets are remembered at most.
    static let mostDecoded = 256
    /// How many bytes of decoded assets are remembered at most; past it the one shown
    /// longest ago goes first. A picture larger than this alone is still kept, alone.
    static let mostDecodedBytes = 256 * 1024 * 1024

    /// How many times an asset's bytes were made into a picture; for tests.
    private(set) var decodes = 0
    /// How many bytes the decoded assets hold now; for tests.
    var decodedCost: Int { decodedBytes }

    /// An asset of the document as a picture. A renderer asks on every frame it draws, so
    /// the bytes are decoded once and again only when the asset's bytes change.
    public func asset(named name: String, in assets: [String: Data]) -> CGImage? {
        guard let data = generated?.decoded[name] ?? assets[name] else { return nil }
        return cachedAsset(name, data: data, assets: assets)
    }

    /// Effect masks use only packaged bytes, even if a generated picture has the same name.
    package func documentAsset(named name: String, in assets: [String: Data]) -> CGImage? {
        guard let data = assets[name] else { return nil }
        return cachedAsset(name, data: data, assets: assets)
    }

    private func cachedAsset(_ name: String, data: Data, assets: [String: Data]) -> CGImage? {
        if let known = decoded[name], known.data.count == data.count,
           Self.sameStorage(known.data, data) || known.data == data {
            Self.touch(name, in: &decodedOrder)
            return known.picture
        }
        // Pictures of assets the document no longer has are let go.
        if decoded.count > assets.count + (generated?.decoded.count ?? 0) {
            for gone in decoded.keys where assets[gone] == nil && generated?.decoded[gone] == nil { forgetDecoded(gone) }
        }
        forgetDecoded(name)
        decodes += 1
        let picture = Self.decode(data)
        let cost = Self.cost(of: picture)
        decoded[name] = (data, picture, cost)
        decodedOrder.append(name)
        decodedBytes += cost
        // The one shown longest ago goes first, one at a time: never all at once, which made
        // every picture of a large document decode again on the next frame.
        while decodedOrder.count > 1, decodedOrder.count > Self.mostDecoded || decodedBytes > Self.mostDecodedBytes {
            forgetDecoded(decodedOrder[0])
        }
        return picture
    }

    private func forgetDecoded(_ name: String) {
        guard let gone = decoded.removeValue(forKey: name) else { return }
        decodedBytes -= gone.cost
        decodedOrder.removeAll { $0 == name }
    }

    private static func touch(_ name: String, in order: inout [String]) {
        guard order.last != name, let index = order.firstIndex(of: name) else { return }
        order.remove(at: index)
        order.append(name)
    }

    // MARK: Animated assets

    private var animations: [String: (data: Data, animation: AnimatedImage?)] = [:]
    /// The animated assets, the one shown longest ago first.
    private var animationOrder: [String] = []
    private var animationBytes = 0
    /// How many animated assets' frames are remembered at most.
    static let mostAnimations = 32
    /// How many bytes of frames are remembered at most; past it the one shown longest ago
    /// goes first. One picture's frames never hold more than `AnimatedImage.mostBytes`.
    static let mostAnimationBytes = 128 * 1024 * 1024
    /// How many times an asset's bytes were read for frames; for tests.
    private(set) var animationDecodes = 0
    /// How many bytes the remembered frames hold now; for tests.
    var animationCost: Int { animationBytes }

    /// The frames of the animated GIF a document asset holds, or nil for any other picture,
    /// or one that lives with the host. Only the packaged bytes move: a picture a patch made
    /// under the same name is shown still. A renderer asks on every frame, so the bytes are
    /// read once and again only when they change.
    package func animatedAsset(named name: String, in assets: [String: Data]) -> AnimatedImage? {
        guard let data = assets[name], data.starts(with: "GIF8".utf8),
              !Self.livesWithHost(name), generated?.decoded[name] == nil, moviePoster?(name) == nil else { return nil }
        if let known = animations[name], known.data.count == data.count,
           Self.sameStorage(known.data, data) || known.data == data {
            Self.touch(name, in: &animationOrder)
            return known.animation
        }
        // Frames of assets the document no longer has are let go.
        if animations.count > assets.count {
            for gone in animations.keys where assets[gone] == nil { forgetAnimation(gone) }
        }
        forgetAnimation(name)
        animationDecodes += 1
        let animation = AnimatedImage.decode(data)
        animations[name] = (data, animation)
        animationOrder.append(name)
        animationBytes += animation?.cost ?? 0
        while animationOrder.count > 1,
              animationOrder.count > Self.mostAnimations || animationBytes > Self.mostAnimationBytes {
            forgetAnimation(animationOrder[0])
        }
        return animation
    }

    private func forgetAnimation(_ name: String) {
        guard let gone = animations.removeValue(forKey: name) else { return }
        animationBytes -= gone.animation?.cost ?? 0
        animationOrder.removeAll { $0 == name }
    }

    /// Names `picture(named:)` finds with the host, never among the document's assets.
    private static func livesWithHost(_ name: String) -> Bool {
        ["capture:", "fetched:", "ai:", "library:", "ext:"].contains { name.hasPrefix($0) }
    }

    private nonisolated static func sameStorage(_ a: Data, _ b: Data) -> Bool {
        a.withUnsafeBytes { first in b.withUnsafeBytes { second in first.baseAddress == second.baseAddress } }
    }

    // MARK: Kept pictures

    private var keptPictures: [String: (picture: CGImage, cost: Int, scale: Double)] = [:]
    private var keptOrder: [String] = []
    private var keptBytes = 0
    /// How many fetched and made pictures are kept; the one shown longest ago goes first.
    public static let mostKept = 64
    /// How many bytes of fetched and made pictures are kept at most, the same way.
    public static let mostKeptBytes = 192 * 1024 * 1024
    /// How many bytes the kept pictures hold now; for tests.
    var keptCost: Int { keptBytes }

    /// A kept picture, which now counts as just shown.
    public func kept(named name: String) -> CGImage? {
        guard let entry = keptPictures[name] else { return nil }
        Self.touch(name, in: &keptOrder)
        return entry.picture
    }

    /// Lets a kept picture go now, rather than when the store is full.
    func forgetKept(named name: String) {
        guard let gone = keptPictures.removeValue(forKey: name) else { return }
        keptBytes -= gone.cost
        keptOrder.removeAll { $0 == name }
    }

    public func keep(_ picture: CGImage, named name: String, scale: Double = 1) {
        if let old = keptPictures.removeValue(forKey: name) {
            keptBytes -= old.cost
            keptOrder.removeAll { $0 == name }
        }
        let cost = Self.cost(of: picture)
        keptPictures[name] = (picture, cost, scale)
        keptOrder.append(name)
        keptBytes += cost
        while keptOrder.count > 1, keptOrder.count > Self.mostKept || keptBytes > Self.mostKeptBytes {
            let first = keptOrder.removeFirst()
            if let gone = keptPictures.removeValue(forKey: first) { keptBytes -= gone.cost }
        }
    }

    /// What a Network Request patch is told of an answer. One labelled a picture is kept
    /// under the name the patch's Image output gives; one labelled a picture that is not
    /// one (a broken file, an error mislabelled) reaches the patch as text, rather than as
    /// an Image naming nothing.
    public func settle(_ response: NetworkResponse, for id: UUID, keepsPicture: Bool = true) -> NetworkResponse {
        var response = response
        guard keepsPicture, response.error == nil,
              response.headers["content-type"]?.lowercased().hasPrefix("image/") == true else { return response }
        if let picture = Self.decode(response.body) {
            keep(picture, named: NetworkRequest.pictureName(for: id))
        } else {
            response.headers["content-type"] = "application/octet-stream"
        }
        return response
    }
}

/// The pictures that views of extensions draw. A drawing names one as
/// `ext:<extension id>/<path>`, and it is looked for among that extension's files only.
public enum ExtensionImages {
    /// Decoded pictures by what is in their file, so two files of the same length (an
    /// extension changed in place, its version not) are never mistaken for each other.
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = mostBytes
        return cache
    }()
    /// How many bytes of decoded pictures are kept at most.
    static let mostBytes = 64 * 1024 * 1024

    /// The digest of each file last asked for, by extension and path, with its bytes (an
    /// extension's files are small, and holding them keeps their memory from being used for
    /// other bytes): a drawing asks every frame, and they are hashed again only when they change.
    private static var digests: [String: (data: Data, digest: String)] = [:]

    static func digest(of data: Data, at place: String) -> String {
        if let known = digests[place], known.data.count == data.count,
           known.data.withUnsafeBytes({ first in data.withUnsafeBytes { first.baseAddress == $0.baseAddress } }) {
            return known.digest
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if digests.count >= 512 { digests.removeAll() }
        digests[place] = (data, digest)
        return digest
    }

    public static func image(_ name: String, in registry: PatchRegistry?) -> CGImage? {
        guard name.hasPrefix("ext:"), let registry else { return nil }
        let rest = name.dropFirst(4)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let id = String(rest[..<slash]), path = String(rest[rest.index(after: slash)...])
        guard let member = registry.extensions.member(id), member.isAvailable, let data = member.package.files[path] else { return nil }
        let key = digest(of: data, at: "\(id)/\(path)") as NSString
        if let known = cache.object(forKey: key) { return known }
        guard let image = PictureStore.decode(data) else { return nil }
        cache.setObject(image, forKey: key, cost: PictureStore.cost(of: image))
        return image
    }
}
