import PaperEngine

extension PatchGuide {
    static let origamiPhotoLibrary: [String: PatchGuide] = {
        let source = "Uses only the pictures and videos supplied to this prototype, never the rest of the device’s library, and never asks for access."
        let error = "On while the prototype has no photo access. The loops are then empty."
        let order = "0 Ascending puts the largest value first. 1 Descending puts the smallest first. Any code other than 0 sorts as Descending."
        let settings = "Only the first value of each input counts."
        let tags = ["photos", "photo library", "camera roll", "gallery", "origami"]
        return [
            OrigamiPhotoKind.library.rawValue: PatchGuide(
                "Lists the supplied photos and videos as a loop, optionally from one album and of one type, sorted. \(settings) At most 1,000 items. \(source)",
                tip: "Connect Photo Media to an Image view in a loop. For a video, pass it through Photo Library Media first.",
                inputs: ["sortBy": "0 None keeps name order, or the album’s order. 1 Creation Date, 2 Size (pixel area) or 3 Duration. Other codes don’t sort.",
                         "order": order,
                         "mediaType": "0 All, 1 Photos or 2 Videos. Other codes match nothing.",
                         "album": "The exact title of an album. Empty lists everything. An unknown title gives empty loops."],
                outputs: ["index": "Each item’s position, from 0.", "media": "Each item’s asset name.", "error": error],
                tags: tags + ["album", "videos", "sort", "filter"]),
            OrigamiPhotoKind.albums.rawValue: PatchGuide(
                "Lists the supplied albums as parallel loops. \(settings) At most 1,000 albums. \(source)",
                tip: "Send a Title to Photo Library’s Album to show that album. For A to Z, sort by Name with Order 1 Descending.",
                inputs: ["sortBy": "0 Name (case-sensitive, by character code), 1 Count, 2 Start Date or 3 End Date. Other codes keep the supplied order.",
                         "order": order],
                outputs: ["index": "Each album’s position, from 0.", "title": "Each album’s title.",
                          "cover": "The first item in each album, or empty. Albums sharing a title show the last one’s cover.",
                          "count": "How many supplied items each album holds.", "error": error],
                tags: tags + ["albums", "collections", "covers"]),
            OrigamiPhotoKind.media.rawValue: PatchGuide(
                "Describes each photo library item that arrives, one result per loop index. As in Origami, an empty or unknown name reads the next item up in name order: Image and Video keep the name that came in, while the size and flags describe that item. \(source)",
                tip: "Connect Photo Library’s Photo Media to Asset, then Image to an Image view and Video to a Video view.",
                inputs: ["asset": "An asset name from Photo Library or Photo Albums."],
                outputs: ["image": "The asset name for a photo or video, whose poster frame shows.",
                          "video": "The asset name for a video, otherwise empty.",
                          "naturalSize": "The original size in pixels.",
                          "playable": "On for a video.", "favorite": "On for a favorite.",
                ],
                tags: tags + ["media", "video", "favorite", "natural size"]),
        ]
    }()
}
