import Foundation
import PaperEngine
import PaperModel
import QuartzCore

extension LayerRenderer {
    /// Look up the previous render's player only. Reading a patch output must never
    /// create a player, request a poster, or fetch a playlist.
    package func streamReading(for node: ResolvedLayer) -> VideoStream.Reading? {
        guard playsVideo, let player = videoPlayer(for: node.id, instance: node.instance) else { return nil }
        return player.reading(for: node.value(.video).textValue)
    }

    func showStream(_ node: ResolvedLayer, entry: VideoEntry) {
        // Check every render, including when the source hasn't changed: the user can
        // revoke access while playing or paused. There is no still-image fallback.
        guard playsVideo, node.kind == .video, node.value(.visible).boolValue,
              let url = videoURL?(entry.source), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false else {
            entry.player?.stop()
            entry.player = nil
            entry.picture.contents = nil
            entry.glyph.isHidden = true
            return
        }
        if entry.player == nil {
            let player = VideoPlayer(url: url, streamSource: entry.source)
            player.picture = entry.picture
            player.glyph = entry.glyph
            player.onStreamChange = { [weak self] in self?.onStreamChange?() }
            player.onFrame = { [weak entry] in entry?.effects?.redraw() }
            entry.glyph.isHidden = false
            entry.player = player
        }
        entry.player?.followStream(node)
    }
}
