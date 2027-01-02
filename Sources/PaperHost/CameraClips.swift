import Foundation
import PaperEngine
import QuartzCore

/// Only live players call sync. A graph can ask to record but cannot supply the frames,
/// approve a request, choose a destination or read back a file URL.
package final class CameraClips {
    package static let title = "Let this prototype record camera video?"
    package static let message = "The prototype can replay up to 30 seconds of silent video from this recording. Clips stay on this device and aren’t saved in the document."
    package var requestAuthorization: ((@escaping (Bool) -> Void) -> Void)?
    private var question: UUID?
    private var reviewed: Set<UUID> = []
    private var denied = false
    private var writers: [UUID: CameraClipWriter] = [:]
    private var finishing: Set<UUID> = []
    private var lastFrame = ""
    private var clips: [(name: String, url: URL)] = []

    func url(named name: String) -> URL? { clips.first { $0.name == name }?.url }

    package func sync(_ host: PrototypeHost, live: Bool) {
        let runtime = host.runtime
        let active = runtime.cameraRecordingRequests
        let pending = runtime.cameraRecordingPending
        guard !active.isEmpty || !pending.isEmpty || !writers.isEmpty || !reviewed.isEmpty else { return }
        guard live, host.isOnScreen, !host.isStopped else { suspend(); return }
        for (id, writer) in writers where active[id] == nil {
            if !pending.contains(id) {
                writer.cancel()
                writers[id] = nil
                finishing.remove(id)
            } else if finishing.insert(id).inserted {
                writer.finish { [weak self, weak host] url in
                    guard let self, let host, self.finishing.remove(id) != nil,
                          host.runtime.cameraRecordingPending.contains(id) else {
                        if let url { try? FileManager.default.removeItem(at: url) }
                        return
                    }
                    self.writers[id] = nil
                    let name = url.map { self.keep($0) } ?? ""
                    host.runtime.receiveCameraVideo(id, name: name)
                    host.onWake?()
                }
            }
        }
        for id in pending where writers[id] == nil { runtime.receiveCameraVideo(id, name: "") }
        reviewed.formIntersection(active.keys)
        guard !active.isEmpty else { question = nil; return }
        let frame = runtime.cameraFrameName
        guard frame != lastFrame, frame.hasPrefix("capture:stream:"),
              let image = host.pictures.captured?(frame) else { return }
        lastFrame = frame
        let now = CACurrentMediaTime()
        for (id, writer) in writers where active[id] != nil { writer.append(image, at: now) }
        guard !denied, question == nil, let requestAuthorization, writers.count < 4,
              active.keys.contains(where: { !reviewed.contains($0) }) else { return }
        // One decision covers only the rows already asking. Never feed a pre-consent frame.
        let ids = Array(active.keys.lazy.filter { !self.reviewed.contains($0) }.prefix(4 - writers.count))
        reviewed.formUnion(ids)
        let token = UUID()
        question = token
        requestAuthorization { [weak self, weak host] allowed in
            guard let self, self.question == token, let host else { return }
            self.question = nil
            guard allowed else { self.denied = true; return }
            self.lastFrame = host.runtime.cameraFrameName
            for id in ids where host.runtime.cameraRecordingRequests[id] != nil {
                self.writers[id] = CameraClipWriter()
            }
        }
    }

    private func keep(_ url: URL) -> String {
        let name = "capture:video:\(UUID().uuidString)"
        clips.append((name, url))
        if clips.count > 5 { try? FileManager.default.removeItem(at: clips.removeFirst().url) }
        return name
    }

    package func suspend() {
        question = nil
        reviewed.removeAll()
        finishing.removeAll()
        for writer in writers.values { writer.cancel() }
        writers.removeAll()
        lastFrame = ""
    }

    func reset() {
        suspend()
        denied = false
        for clip in clips { try? FileManager.default.removeItem(at: clip.url) }
        clips.removeAll()
    }

    isolated deinit { reset() }
}
