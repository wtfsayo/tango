import AVFoundation
import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperHost

@MainActor @Suite struct CameraClipsTests {
    private final class Run {
        let host: PrototypeHost
        let stream: NodeID
        var answers: [(Bool) -> Void] = []
        var video: String { host.runtime.outputValue(.init(node: stream, port: "video"))?.textValue ?? "" }

        init() throws {
            let node = PatchNode(kind: "origamiCameraStream", inputs: ["enable": .bool(true), "record": .bool(true),
                                                                         "frame": .text("capture:stream:forged")])
            stream = node.id
            host = PrototypeHost(package: .init(document: .init(graph: Graph(nodes: [node]))), sendsRequests: false)
            let context = try #require(CGContext(data: nil, width: 160, height: 96, bitsPerComponent: 8, bytesPerRow: 640,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: 0.5, alpha: 1)
            context.fill(.init(x: 0, y: 0, width: 160, height: 96))
            let picture = try #require(context.makeImage())
            host.pictures.captured = { _ in picture }
            host.cameraClips.requestAuthorization = { [weak self] answer in self?.answers.append(answer) }
        }

        func tick(_ frame: Int? = nil, live: Bool = true) {
            if let frame { host.runtime.setDevice("camera.stream", .text("capture:stream:\(frame)")) }
            host.tick(of: 1 / 60)
            host.cameraClips.sync(host, live: live)
        }

        func release() {
            var document = host.runtime.document
            document.graph.update(stream) { $0.inputs["record"] = .bool(false) }
            host.update(document: document)
            tick()
        }

        func settle() async throws {
            for _ in 0..<500 {
                tick()
                if host.runtime.cameraRecordingPending.isEmpty { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("The released camera request never retired")
        }
    }

    @Test func noReviewFromACableReplayOrHiddenHostAndNoRecordingAfterDenial() throws {
        let run = try Run()
        defer { run.host.stop() }
        run.tick()
        run.tick(1, live: false)
        run.host.isOnScreen = false
        run.tick(2)
        #expect(run.answers.isEmpty)
        run.host.isOnScreen = true
        run.tick(3)
        run.tick(4)
        #expect(run.answers.count == 1)
        let answer = try #require(run.answers.first)
        answer(false)
        run.tick(5)
        run.release()
        run.tick()
        #expect(run.video.isEmpty)
        #expect(run.host.runtime.cameraRecordingPending.isEmpty)
        #expect(run.answers.count == 1)
    }

    @Test func approvalNeverRecordsTheFrameAlreadyOnScreen() async throws {
        let run = try Run()
        defer { run.host.stop() }
        run.tick(1)
        run.tick(2)
        let answer = try #require(run.answers.first)
        answer(true)
        run.tick(2)
        run.release()
        try await run.settle()
        #expect(run.video.isEmpty)
    }

    @Test func hidingInvalidatesAnOutstandingAnswerAndCancelsAnApprovedClip() async throws {
        let run = try Run()
        defer { run.host.stop() }
        run.tick(1)
        let old = try #require(run.answers.first)
        run.host.isOnScreen = false
        run.host.isOnScreen = true
        run.tick(2)
        old(true)
        run.tick(3)
        #expect(run.answers.count == 2)
        let answer = try #require(run.answers.last)
        answer(true)
        run.tick(4)
        run.tick(5, live: false)
        run.release()
        try await run.settle()
        #expect(run.video.isEmpty)
    }

    @Test(arguments: [false, true]) func releasedClipPlaysOnlyInItsHostUntilRestartOrClose(restart: Bool) async throws {
        let run = try Run()
        defer { run.host.stop() }
        run.tick(1)
        let answer = try #require(run.answers.first)
        answer(true)
        run.tick(2)
        #expect(run.video.isEmpty)
        run.release()
        try await run.settle()
        let name = run.video
        #expect(name.hasPrefix("capture:video:"))
        let url = try #require(run.host.renderer.videoURL?(name))
        let other = try Run()
        defer { other.host.stop() }
        #expect(other.host.renderer.videoURL?(name) == nil)
        #expect(try await AVURLAsset(url: url).load(.isPlayable))
        if restart { run.host.restart() } else { run.host.stop() }
        #expect(run.host.renderer.videoURL?(name) == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
