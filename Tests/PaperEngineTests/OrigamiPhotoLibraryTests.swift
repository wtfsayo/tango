import Foundation
import PaperModel
import Testing
@testable import PaperEngine

@Suite struct OrigamiPhotoLibraryTests {
    private typealias Asset = OrigamiPhotoLibrary.Asset

    private static let beach = Asset(name: "Beach", size: Size2(width: 4032, height: 3024), created: 300.9, favorite: true)
    private static let clip = Asset(name: "Clip", size: Size2(width: 1920, height: 1080), video: true, duration: 12.5, created: 500)
    private static let alps = Asset(name: "Alps", size: Size2(width: 800, height: 600), created: 100)
    private static let reel = Asset(name: "reel", size: Size2(width: 720, height: 1280), video: true, duration: 30, created: 400)

    private static let library = OrigamiPhotoLibrary(
        assets: [beach, clip, alps, reel],
        albums: [.init(title: "Trips", names: ["Clip", "Alps", "Missing"]),
                 .init(title: "family", names: ["Beach"]),
                 .init(title: "Empty", names: [])],
        authorized: true)

    private func names(_ columns: [[Value]], _ port: Int = 1) -> [String] { columns[port].map(\.textValue) }

    @Test func defaultSettingsListNewestFirstWithIndices() {
        // Sort By 1 Creation Date, Order 0 Ascending: largest first, as Diamond's Rank.
        let out = Self.library.columns(.library, inputs: [[.number(1)], [.number(0)], [.number(0)], [.text("")]])
        #expect(names(out) == ["Clip", "reel", "Beach", "Alps"])
        #expect(out[0] == [.number(0), .number(1), .number(2), .number(3)])
        #expect(out[2] == [.bool(false)])
        let oldest = Self.library.columns(.library, inputs: [[.number(1)], [.number(1)], [.number(0)], [.text("")]])
        #expect(names(oldest) == ["Alps", "Beach", "reel", "Clip"])
    }

    @Test func filtersByTypeAndAlbumAndSortsBySizeOrDuration() {
        let photos = Self.library.columns(.library, inputs: [[.number(2)], [.number(0)], [.number(1)], [.text("")]])
        #expect(names(photos) == ["Beach", "Alps"])
        let videos = Self.library.columns(.library, inputs: [[.number(3)], [.number(1)], [.number(2)], [.text("")]])
        #expect(names(videos) == ["Clip", "reel"])
        // None keeps the album's order; unknown names in an album are left out.
        let trips = Self.library.columns(.library, inputs: [[.number(0)], [.number(0)], [.number(0)], [.text("Trips")]])
        #expect(names(trips) == ["Clip", "Alps"])
        // Titles match exactly: another case is another album, which has nothing.
        let wrongCase = Self.library.columns(.library, inputs: [[.number(1)], [.number(0)], [.number(0)], [.text("trips")]])
        #expect(wrongCase[0].isEmpty && wrongCase[1].isEmpty && wrongCase[2] == [.bool(false)])
        // None on the whole library is identifier order: names byte by byte.
        let unsorted = Self.library.columns(.library, inputs: [[.number(0)], [.number(0)], [.number(0)], [.text("")]])
        #expect(names(unsorted) == ["Alps", "Beach", "Clip", "reel"])
    }

    @Test func enumCodesWrapLikeUInt8AndOutOfRangeCodesKeepOrigamisResults() {
        let inputs: (Value, Value, Value) -> [[Value]] = { [[$0], [$1], [$2], [.text("")]] }
        // 257 reads as 1 Creation Date, −1 reads as 255: any Order but 0 is Descending.
        #expect(names(Self.library.columns(.library, inputs: inputs(.number(257), .number(-1), .number(0))))
                == ["Alps", "Beach", "reel", "Clip"])
        // 1.7 truncates to 1 (Photos); 0.999 stays 0 (All) rather than rounding to 1.
        #expect(names(Self.library.columns(.library, inputs: inputs(.number(0), .number(0), .number(1.7)))) == ["Alps", "Beach"])
        #expect(names(Self.library.columns(.library, inputs: inputs(.number(0), .number(0), .number(0.999)))).count == 4)
        // Media Type 3 matches nothing; Sort By 4 leaves the supplied order.
        #expect(Self.library.columns(.library, inputs: inputs(.number(0), .number(0), .number(3)))[1].isEmpty)
        #expect(names(Self.library.columns(.library, inputs: inputs(.number(4), .number(0), .number(0))))
                == ["Alps", "Beach", "Clip", "reel"])
        // An empty loop is Diamond's null value: Sort By 0, not its default 1.
        #expect(names(Self.library.columns(.library, inputs: [[], [], [], []])) == ["Alps", "Beach", "Clip", "reel"])
        // Only row 0 of a loop counts.
        #expect(names(Self.library.columns(.library, inputs: [[.number(1), .number(0)], [.number(1)], [.number(0)], [.text("")]]))
                == ["Alps", "Beach", "reel", "Clip"])
    }

    @Test func deniedAndEmptyLibrariesReportErrorOnlyWhenDenied() {
        let denied = OrigamiPhotoLibrary(assets: [Self.beach], albums: [.init(title: "Trips", names: ["Beach"])], authorized: false)
        for kind in [OrigamiPhotoKind.library, .albums] {
            let out = denied.columns(kind, inputs: [[.number(1)], [.number(0)], [.number(0)], [.text("")]])
            #expect(out.last == [.bool(true)])
            #expect(out.dropLast().allSatisfy { $0.isEmpty })
            let empty = OrigamiPhotoLibrary(assets: [], albums: [], authorized: true)
                .columns(kind, inputs: [[.number(1)], [.number(0)], [.number(0)], [.text("")]])
            #expect(empty.last == [.bool(false)])
            #expect(empty.dropLast().allSatisfy { $0.isEmpty })
        }
        #expect(OrigamiPhotoLibrary.unavailable.columns(.library, inputs: [[], [], [], []]).last == [.bool(true)])
        let media = denied.columns(.media, inputs: [[.text("Beach")]])
        #expect(media == [[.text("")], [.text("")], [.size(.zero)], [.bool(false)], [.bool(false)]])
    }

    @Test func albumsSortByNameCountAndDatesWithCoversAndCounts() {
        let library = OrigamiPhotoLibrary(
            assets: [Self.beach, Self.clip, Self.alps, Self.reel],
            albums: [.init(title: "Trips", names: ["Clip", "Alps"]), .init(title: "family", names: ["Beach", "reel", "Clip"]),
                     .init(title: "Empty", names: [])],
            authorized: true)
        // Name with Ascending is Z to A by character code: lowercase after uppercase.
        let byName = library.columns(.albums, inputs: [[.number(0)], [.number(0)]])
        #expect(names(byName) == ["family", "Trips", "Empty"])
        #expect(byName[0] == [.number(0), .number(1), .number(2)])
        #expect(byName[2] == [.text("Beach"), .text("Clip"), .text("")])
        #expect(byName[3] == [.number(3), .number(2), .number(0)])
        #expect(byName[4] == [.bool(false)])
        #expect(names(library.columns(.albums, inputs: [[.number(0)], [.number(1)]])) == ["Empty", "Trips", "family"])
        #expect(names(library.columns(.albums, inputs: [[.number(1)], [.number(1)]])) == ["Empty", "Trips", "family"])
        // Start Date: Trips starts at 100, family at 300 (whole seconds); an empty album counts as 0.
        #expect(names(library.columns(.albums, inputs: [[.number(2)], [.number(0)]])) == ["family", "Trips", "Empty"])
        // End Date: both end at 500; ties keep the supplied order.
        #expect(names(library.columns(.albums, inputs: [[.number(3)], [.number(1)]])) == ["Empty", "Trips", "family"])
        #expect(names(library.columns(.albums, inputs: [[.number(9)], [.number(0)]])) == ["Trips", "family", "Empty"])
    }

    @Test func albumsSharingATitleShowTheLastOnesCoverAndMedia() {
        let library = OrigamiPhotoLibrary(
            assets: [Self.beach, Self.alps],
            albums: [.init(title: "Same", names: ["Beach"]), .init(title: "Same", names: ["Alps", "Beach"])],
            authorized: true)
        let albums = library.columns(.albums, inputs: [[.number(4)], [.number(0)]])
        #expect(albums[2] == [.text("Alps"), .text("Alps")])
        #expect(albums[3] == [.number(1), .number(2)])
        #expect(names(library.columns(.library, inputs: [[.number(0)], [.number(0)], [.number(0)], [.text("Same")]])) == ["Alps", "Beach"])
    }

    @Test func mediaInfoDescribesEachRowAndKeepsOrigamisLookup() {
        let out = Self.library.columns(.media, inputs: [[.text("Beach"), .text("Clip"), .text("Bz"), .text("zzz")]])
        #expect(out[0] == [.text("Beach"), .text("Clip"), .text("Bz"), .text("")])
        #expect(out[1] == [.text(""), .text("Clip"), .text("Bz"), .text("")])
        // "Bz" is unknown: std::lower_bound lands on the next name up, "Clip".
        #expect(out[2] == [.size(Self.beach.size), .size(Self.clip.size), .size(Self.clip.size), .size(.zero)])
        #expect(out[3] == [.bool(false), .bool(true), .bool(true), .bool(false)])
        #expect(out[4] == [.bool(true), .bool(false), .bool(false), .bool(false)])
        // The loop count is at least one: an empty loop reads the null asset, the first name.
        let empty = Self.library.columns(.media, inputs: [[]])
        #expect(empty == [[.text("")], [.text("")], [.size(Self.alps.size)], [.bool(false)], [.bool(false)]])
    }

    @Test func resultsStopAtOrigamisLoopLimit() {
        let assets = (0..<1_200).map { Asset(name: String(format: "P%04d", $0), size: Size2(width: 1, height: 1), created: Double($0)) }
        let library = OrigamiPhotoLibrary(assets: assets, albums: [], authorized: true)
        let out = library.columns(.library, inputs: [[.number(1)], [.number(0)], [.number(0)], [.text("")]])
        #expect(out[1].count == 1_000 && out[0].count == 1_000)
        #expect(out[1].first == .text("P1199") && out[1].last == .text("P0200"))
        #expect(library.columns(.media, inputs: [assets.map { .text($0.name) }])[0].count == 1_000)
    }

    @Test func duplicateNamesKeepTheFirstAndEqualityIgnoresIndexes() {
        let first = Asset(name: "A", size: Size2(width: 2, height: 2))
        let library = OrigamiPhotoLibrary(assets: [first, Asset(name: "A", size: Size2(width: 9, height: 9), video: true)],
                                          albums: [], authorized: true)
        #expect(library.columns(.library, inputs: [[.number(0)], [.number(0)], [.number(0)], [.text("")]])[1] == [.text("A")])
        #expect(library.columns(.media, inputs: [[.text("A")]])[2] == [.size(first.size)])
        #expect(library == OrigamiPhotoLibrary(assets: library.assets, albums: [], authorized: true))
        #expect(library != OrigamiPhotoLibrary(assets: library.assets, albums: [], authorized: false))
    }
}
