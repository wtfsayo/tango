import Foundation
import Observation
import PaperEngine

/// Owned by one host, never the document. Neither a graph edit nor an incoming cable
/// can grant access. Even after approval, never consult generated, photo or file assets.
@Observable package final class VideoStreamAccess {
    private let enabled: Bool
    private var approved: [String: URL] = [:]

    init(enabled: Bool) { self.enabled = enabled }

    package var sources: [String] { Array(approved.keys) }

    package func candidate(_ source: String) -> URL? {
        guard enabled, let text = VideoStream.address(source),
              let url = URL(string: text, encodingInvalidCharacters: false),
              PrototypeNetwork.isAllowedURL(url), PrototypeNetwork.restrictedRefusal(for: url) == nil,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    package func url(for source: String, playingVideo: Bool) -> URL? {
        playingVideo ? approved[source] : nil
    }

    fileprivate func setAllowed(_ allowed: Bool, for source: String) {
        approved[source] = allowed ? candidate(source) : nil
    }
}

extension PrototypeHost {
    /// Redraw even when paused: revocation must release an existing AVPlayer immediately,
    /// not wait for a new source, a prototype restart or another input event.
    package func setStreamAllowed(_ allowed: Bool, for source: String) {
        videoStreams.setAllowed(allowed, for: source)
        if !allowed { renderCurrent(waits: false) }
        runtime.setNeedsFrame()
        onWake?()
    }
}
