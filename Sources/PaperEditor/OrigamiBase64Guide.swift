import PaperEngine

extension PatchGuide {
    static let origamiBase64: [String: PatchGuide] = {
        var guides: [String: PatchGuide] = [:]
        let queue = "When the input changes again, finish the previous value first. Off replaces pending work."
        let loading = "On while a result is pending. The previous result stays available until then."
        let text = "Standard Base64 text with padding, without a data URL prefix or line breaks."
        for type in OrigamiBase64Type.allCases where type != .json {
            let data: String
            let tip: String
            switch type {
            case .text, .json:
                data = "UTF-8 text or JSON. Choose the type in the Inspector."
                tip = "Connect Encode to Decode with both set to Text. For JSON, Encode uses Origami’s JSON to Text formatting, including 1 and 0 for booleans."
            case .raw:
                data = "Raw bytes, which Tango carries as Base64 text rather than UTF-8."
                tip = "Use Raw Data for binary values that aren’t readable text. Both patches validate the bytes and return padded Base64."
            case .image:
                data = "An image asset name, not a file path or URL."
                tip = "Connect the decoded name to an Image view. Use a raster image up to 8,192 pixels on each side and 16 megapixels overall."
            case .sound:
                data = "A sound asset name, not a file path or URL."
                tip = "Use embedded audio such as WAV or MP3. A playlist can’t supply the sound."
            case .video:
                data = "The temporary name of a self-contained MP4 video."
                tip = "Connect the name to a Video view. Playlists and movies that reference other files aren’t supported."
            }
            let limits = "Invalid input clears the result. The limit is 4 MiB before Base64 encoding, with a smaller 256 KiB budget for JSON."
            let tags = ["base64", "binary", "origami", type.label.lowercased()]
            if type != .video {
                guides[type.kind(encode: true)] = PatchGuide(
                    "Encodes each new value as Base64 on the next frame. \(limits)", tip: tip,
                    inputs: ["data": data, "queue": queue], outputs: ["loading": loading, "text": text], tags: tags + ["btoa"])
            }
            guides[type.kind(encode: false)] = PatchGuide(
                "Decodes each new Base64 string on the next frame. \(limits)", tip: tip,
                inputs: ["text": text, "queue": queue], outputs: ["loading": loading, "data": data], tags: tags + ["atob"])
        }
        return guides
    }()
}
