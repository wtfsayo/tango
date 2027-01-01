import Foundation
import PaperModel

/// The three photo library patches of Diamond's photo_library_patches.h, by Tango kind.
public enum OrigamiPhotoKind: String, Sendable {
    case library = "origamiPhotoLibrary", albums = "origamiPhotoAlbums", media = "origamiPhotoMediaInfo"
}

extension StandardPatches {
    // PhotoLibraryPatch / PhotoAlbumsPatch / PhotoMediaInfoPatch::prototypePatch. Their INTEGER
    // enums stay numbers, so cables and codes outside the choices behave as in Origami; the
    // options name the codes from 0.
    static let origamiPhotoLibrary: [PatchDefinition] = {
        let order = PortSpec("order", "Order", .number, .number(0), options: OrigamiPhotoLibrary.orders)
        let index = PortSpec("index", "Index", .number)
        let error = PortSpec("error", "Error", .bool)
        return [
            PatchDefinition(
                kind: OrigamiPhotoKind.library.rawValue, name: "Photo Library", category: .device,
                summary: "Lists the photos and videos this prototype was given, filtered by album and type and sorted.",
                inputs: [PortSpec("sortBy", "Sort By", .number, .number(1), options: OrigamiPhotoLibrary.librarySorts), order,
                         PortSpec("mediaType", "Media Type", .number, .number(0), options: OrigamiPhotoLibrary.mediaTypes),
                         PortSpec("album", "Album", .text)],
                outputs: [index, PortSpec("media", "Photo Media", .text), error]),
            PatchDefinition(
                kind: OrigamiPhotoKind.albums.rawValue, name: "Photo Albums", category: .device,
                summary: "Lists the albums of the photos this prototype was given, with titles, covers and counts.",
                inputs: [PortSpec("sortBy", "Sort By", .number, .number(0), options: OrigamiPhotoLibrary.albumSorts), order],
                outputs: [index, PortSpec("title", "Title", .text), PortSpec("cover", "Cover Image", .text),
                          PortSpec("count", "Count", .number), error]),
            PatchDefinition(
                kind: OrigamiPhotoKind.media.rawValue, name: "Photo Library Media", category: .media,
                summary: "Gets the image, video, pixel size and favorite flag of a photo library item.",
                inputs: [PortSpec("asset", "Asset", .text)],
                outputs: [PortSpec("image", "Image", .text), PortSpec("video", "Video", .text),
                          PortSpec("naturalSize", "Natural Size", .size), PortSpec("playable", "isPlayable", .bool),
                          PortSpec("favorite", "isFavorite", .bool)]),
        ]
    }()
}

/// The media supplied to one prototype, as Diamond's PhotoLibrary holds it (foundation/PhotoLibrary.h).
/// An asset's name is its identifier and the Tango image or video asset name cables carry.
/// Everything the patches look up is indexed once here, so evaluating only filters and sorts.
package struct OrigamiPhotoLibrary: Sendable, Equatable {
    package struct Asset: Sendable, Equatable {
        package let name: String
        /// Pixel width and height.
        package let size: Size2
        package let video: Bool
        /// Seconds.
        package let duration: Double
        /// Seconds since 1970.
        package let created: Double
        package let favorite: Bool

        package init(name: String, size: Size2, video: Bool = false, duration: Double = 0, created: Double = 0, favorite: Bool = false) {
            self.name = name
            self.size = size
            self.video = video
            self.duration = duration
            self.created = created
            self.favorite = favorite
        }

        /// DRPhotoLibrary's _unixEpochTimeFromDate: whole seconds, as a uint64_t.
        fileprivate var seconds: Double { Self.seconds(created) }

        fileprivate static func seconds(_ time: Double) -> Double {
            time.isFinite ? max(0, time.rounded(.down)) : 0
        }
    }

    package struct Album: Sendable, Equatable {
        package let title: String
        /// Asset names, in the album's order.
        package let names: [String]

        package init(title: String, names: [String]) {
            self.title = title
            self.names = names
        }
    }

    package let assets: [Asset]
    package let albums: [Album]
    package let authorized: Bool

    /// What a prototype sees before it is given any media: Error on, every loop empty.
    package static let unavailable = OrigamiPhotoLibrary(assets: [], albums: [], authorized: false)

    package static let librarySorts = ["None", "Creation Date", "Size", "Duration"]
    package static let albumSorts = ["Name", "Count", "Start Date", "End Date"]
    package static let orders = ["Ascending", "Descending"]
    package static let mediaTypes = ["All", "Photos", "Videos"]

    /// PhotoLibrary::allAssets: every asset once, in identifier (name byte) order.
    private let all: [Asset]
    /// PhotoLibrary::assetsByAlbum. A title shared by several albums holds the last one's assets.
    private let byAlbum: [String: [Asset]]
    /// PhotoLibrary::albums, in the order supplied.
    private let albumInfo: [AlbumInfo]

    private struct AlbumInfo: Sendable {
        let title: String
        let count: Int
        let start, end: Double
    }

    package init(assets: [Asset], albums: [Album], authorized: Bool) {
        self.assets = assets
        self.albums = albums
        self.authorized = authorized
        // A denied library is never filled in: DRPhotoLibrary only fetches once authorized.
        guard authorized else {
            all = []
            byAlbum = [:]
            albumInfo = []
            return
        }
        var named: [String: Asset] = [:]
        named.reserveCapacity(assets.count)
        for asset in assets where named[asset.name] == nil { named[asset.name] = asset }
        all = named.values.sorted { Self.precedes($0.name, $1.name) }
        var byAlbum: [String: [Asset]] = [:]
        var info: [AlbumInfo] = []
        info.reserveCapacity(albums.count)
        for album in albums {
            let members = album.names.compactMap { named[$0] }
            byAlbum[album.title] = members
            // PHAssetCollection's estimated count and date range, for the media it holds here.
            let dates = members.lazy.map(\.seconds)
            info.append(AlbumInfo(title: album.title, count: members.count, start: dates.min() ?? 0, end: dates.max() ?? 0))
        }
        self.byAlbum = byAlbum
        albumInfo = info
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.authorized == rhs.authorized && lhs.assets == rhs.assets && lhs.albums == rhs.albums
    }

    /// std::string's operator<: byte by byte.
    private static func precedes(_ a: String, _ b: String) -> Bool {
        a.utf8.lexicographicallyPrecedes(b.utf8)
    }

    /// Outputs as columns, one per output port in declaration order. Inputs are columns
    /// per input port; the library patches read only row 0, Photo Library Media every row.
    package func columns(_ kind: OrigamiPhotoKind, inputs: [[Value]]) -> [[Value]] {
        func first(_ port: Int) -> Value? { inputs.indices.contains(port) ? inputs[port].first : nil }
        switch kind {
        case .library:
            return library(sort: Self.enumeration(first(0), Self.librarySorts), ascending: Self.enumeration(first(1), Self.orders) == 0,
                           mediaType: Self.enumeration(first(2), Self.mediaTypes), album: first(3)?.textValue ?? "")
        case .albums:
            return albumColumns(sort: Self.enumeration(first(0), Self.albumSorts), ascending: Self.enumeration(first(1), Self.orders) == 0)
        case .media:
            return media(inputs.first ?? [])
        }
    }

    /// An Origami enum input: the value read as an Integer, then as a uint8_t enum. An empty
    /// loop is Diamond's null value, 0. A choice's name is also read as its code.
    package static func enumeration(_ value: Value?, _ options: [String]) -> Int {
        let number: Double
        switch value {
        case let .number(n)?: number = n
        case let .bool(b)?: number = b ? 1 : 0
        case let .text(text)?:
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if let index = options.firstIndex(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) { return index }
            number = Double(trimmed) ?? 0
        default: number = 0
        }
        return OrigamiAnimation.integer(number) & 255
    }

    /// Sorts indices by a precomputed key. Ascending (0) puts the largest first, as Diamond's Rank does.
    private static func ordered<Key: Comparable>(_ keys: [Key], ascending: Bool) -> [Int] {
        keys.indices.sorted { ascending ? keys[$0] > keys[$1] : keys[$0] < keys[$1] }
    }

    // _requestedLibraryAssets.
    private func library(sort: Int, ascending: Bool, mediaType: Int, album: String) -> [[Value]] {
        let error: [Value] = [.bool(!authorized)]
        let source = album.isEmpty ? all : byAlbum[album] ?? []
        let selected: [Asset]
        switch mediaType {
        case 0: selected = source
        case 1: selected = source.filter { !$0.video }
        case 2: selected = source.filter(\.video)
        default: selected = []
        }
        let order: [Int]
        switch sort {
        case 1: order = Self.ordered(selected.map(\.seconds), ascending: ascending)
        // Natural size is a FloatVec2: its area is a Float.
        case 2: order = Self.ordered(selected.map { Float($0.size.width) * Float($0.size.height) }, ascending: ascending)
        case 3: order = Self.ordered(selected.map(\.duration), ascending: ascending)
        default: order = Array(selected.indices)
        }
        let kept = order.prefix(StandardPatches.origamiLoopLimit)
        var index: [Value] = [], media: [Value] = []
        index.reserveCapacity(kept.count)
        media.reserveCapacity(kept.count)
        for (position, item) in kept.enumerated() {
            index.append(.number(Double(position)))
            media.append(.text(selected[item].name))
        }
        return [index, media, error]
    }

    // _orderedAlbums and PhotoAlbumsPatch::evaluate.
    private func albumColumns(sort: Int, ascending: Bool) -> [[Value]] {
        let info = albumInfo
        let order: [Int]
        switch sort {
        case 0: order = info.indices.sorted {
            ascending ? Self.precedes(info[$1].title, info[$0].title) : Self.precedes(info[$0].title, info[$1].title)
        }
        case 1: order = Self.ordered(info.map(\.count), ascending: ascending)
        case 2: order = Self.ordered(info.map(\.start), ascending: ascending)
        case 3: order = Self.ordered(info.map(\.end), ascending: ascending)
        default: order = Array(info.indices)
        }
        let kept = order.prefix(StandardPatches.origamiLoopLimit)
        var columns: [[Value]] = Array(repeating: [], count: 4)
        for index in columns.indices { columns[index].reserveCapacity(kept.count) }
        for (position, item) in kept.enumerated() {
            let album = info[item]
            columns[0].append(.number(Double(position)))
            columns[1].append(.text(album.title))
            // Covers are matched by title, so albums sharing one show the same cover.
            columns[2].append(.text(byAlbum[album.title]?.first?.name ?? ""))
            columns[3].append(.number(Double(album.count)))
        }
        return columns + [[.bool(!authorized)]]
    }

    // PhotoMediaInfoPatch::evaluate. The loop count is at least 1, so an empty loop reads
    // the null asset. As in Diamond, the lookup is std::lower_bound over allAssets without
    // an equality check: an unknown name describes the next asset up in name order, while
    // Image and Video still carry the name that came in.
    private func media(_ assets: [Value]) -> [[Value]] {
        let count = min(max(assets.count, 1), StandardPatches.origamiLoopLimit)
        var columns: [[Value]] = Array(repeating: [], count: 5)
        for index in columns.indices { columns[index].reserveCapacity(count) }
        for row in 0..<count {
            let name = assets.isEmpty ? "" : assets[row].textValue
            var low = 0, high = all.count
            while low < high {
                let middle = (low + high) / 2
                if Self.precedes(all[middle].name, name) { low = middle + 1 } else { high = middle }
            }
            let asset = low < all.count ? all[low] : nil
            columns[0].append(.text(asset == nil ? "" : name))
            columns[1].append(.text(asset?.video == true ? name : ""))
            columns[2].append(.size(asset?.size ?? .zero))
            columns[3].append(.bool(asset?.video ?? false))
            columns[4].append(.bool(asset?.favorite ?? false))
        }
        return columns
    }
}
