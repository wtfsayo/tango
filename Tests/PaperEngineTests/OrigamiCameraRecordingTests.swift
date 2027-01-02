import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Spec 7.7. Only names cross the host boundary; no devices or files are involved.
@Suite struct OrigamiCameraRecordingTests {
    @Test func releaseAndDisableFinishIndependentlyOfTheShutter() throws {
        var graph = Graph()
        let stream = graph.add(PatchNode(kind: "origamiCameraStream", inputs: ["enable": .bool(true)]))
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("s")]))
        graph.connect(from: .init(node: key, port: "pressed"), to: .init(node: stream, port: "capture"))
        let cable = graph.add(PatchNode(kind: "value", inputs: ["value": .text("not a frame")], valueType: .text))
        graph.connect(from: .init(node: cable, port: "value"), to: .init(node: stream, port: "frame"))
        var document = PaperModel.Document(graph: graph)
        let runtime = Runtime(document: document)
        let video = PortRef(node: stream, port: "video")
        let image = PortRef(node: stream, port: "image")
        func change(_ port: String, _ value: Bool) {
            document.graph.update(stream) { $0.inputs[port] = .bool(value) }
            runtime.update(document: document)
            runtime.tick(dt: 0)
        }
        runtime.tick(dt: 0)
        #expect(runtime.cameraRecordingRequests.isEmpty)
        #expect(runtime.outputValue(video) == .text(""))
        #expect(runtime.cameraFrameName.isEmpty)
        #expect(runtime.outputValue(.init(node: stream, port: "stream")) == .text("not a frame"))
        runtime.setDevice("camera.stream", .text("capture:stream:1"))
        change("record", true)
        #expect(runtime.cameraFrameName == "capture:stream:1")
        let first = try #require(runtime.cameraRecordingRequests.keys.first)
        runtime.receiveCameraVideo(first, name: "premature")
        runtime.send(.keyDown("s"))
        runtime.tick(dt: 0)
        let photos = runtime.takeEffects().compactMap { effect -> UUID? in
            guard case let .captureImage(id, .front) = effect else { return nil }
            return id
        }
        let photo = try #require(photos.first)
        #expect(photo != first)
        #expect(runtime.cameraRecordingRequests == [first: .front])
        #expect(runtime.cameraRecordingPending.isEmpty)
        runtime.receiveCameraImage(photo, name: "still")
        change("record", false)
        #expect(runtime.outputValue(image) == .text("still"))
        #expect(runtime.outputValue(video) == .text(""))
        #expect(runtime.cameraRecordingRequests.isEmpty)
        #expect(runtime.cameraRecordingPending == [first])
        change("record", true)
        let second = try #require(runtime.cameraRecordingRequests.keys.first)
        #expect(first != second)
        runtime.receiveCameraVideo(first, name: "clip")
        runtime.receiveCameraVideo(first, name: "duplicate")
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(video) == .text("clip"))
        #expect(runtime.cameraRecordingPending.isEmpty)
        #expect(runtime.cameraRecordingRequests == [second: .front])
        change("enable", false)
        #expect(runtime.cameraRecordingRequests.isEmpty)
        #expect(runtime.cameraRecordingPending == [second])
        #expect(!runtime.capabilities.contains(.camera))
        runtime.receiveCameraVideo(second, name: "")
        runtime.tick(dt: 0)
        #expect(runtime.cameraRecordingPending.isEmpty)
        #expect(runtime.outputValue(video) == .text("clip"))
        change("enable", true)
        let third = try #require(runtime.cameraRecordingRequests.keys.first)
        change("enable", false)
        runtime.receiveCameraVideo(third, name: "disabled")
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(video) == .text("disabled"))
        #expect(runtime.outputValue(image) == .text("still"))
    }

    @Test func switchingCameraAndRestartDiscardUnfinishedRequests() throws {
        var graph = Graph()
        let stream = graph.add(PatchNode(kind: "origamiCameraStream", inputs: ["enable": .bool(true), "record": .bool(true)]))
        var document = PaperModel.Document(graph: graph)
        let runtime = Runtime(document: document)
        func select(_ camera: Double) {
            document.graph.update(stream) { $0.inputs["camera"] = .number(camera) }
            runtime.update(document: document)
            runtime.tick(dt: 0)
        }
        select(2)
        #expect(runtime.cameraRecordingRequests.isEmpty)
        select(0)
        let front = try #require(runtime.cameraRecordingRequests.keys.first)
        select(1)
        let rear = try #require(runtime.cameraRecordingRequests.keys.first)
        #expect(front != rear)
        #expect(runtime.cameraRecordingRequests == [rear: .rear])
        #expect(runtime.cameraRecordingPending.isEmpty)
        runtime.setDevice("camera.facing", .number(0))
        runtime.tick(dt: 0)
        #expect(runtime.cameraRecordingRequests.isEmpty)
        #expect(runtime.cameraRecordingPending.isEmpty)
        select(0)
        let fresh = try #require(runtime.cameraRecordingRequests.keys.first)
        #expect(fresh != front)
        document.graph.update(stream) { $0.inputs["record"] = .bool(false) }
        select(0)
        #expect(runtime.cameraRecordingPending == [fresh])
        runtime.receiveCameraVideo(fresh, name: "old facing")
        select(1)
        #expect(runtime.cameraRecordingPending.isEmpty)
        document.graph.update(stream) { $0.inputs["record"] = .bool(true) }
        select(0)
        let before = try #require(runtime.cameraRecordingRequests.keys.first)
        runtime.restart()
        #expect(runtime.cameraRecordingRequests.isEmpty)
        runtime.tick(dt: 0)
        let after = try #require(runtime.cameraRecordingRequests.keys.first)
        #expect(before != after)
        document.graph.update(stream) { $0.inputs["record"] = .bool(false) }
        select(0)
        runtime.receiveCameraVideo(after, name: "before restart")
        runtime.restart()
        #expect(runtime.cameraRecordingPending.isEmpty)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: stream, port: "video")) == .text(""))
    }

    @Test func idleAndRemovedRowsAcrossLoopsAndCopies() throws {
        for copies in [false, true] {
            var graph = Graph()
            let loop = graph.add(PatchNode(kind: "loopOverArray", valueType: .bool))
            let stream = graph.add(PatchNode(kind: "origamiCameraStream", inputs: ["enable": .bool(true)]))
            var source = PortRef(node: loop, port: "value")
            if copies {
                let body = UUID()
                graph.update(stream) { $0.origamiBodies = [body] }
                var input = PatchNode(kind: PatchKind.componentInput, inputs: ["loops": .text(PatchKind.repeatComponent)], valueType: .bool)
                input.origamiBodies = [body]
                let boundary = graph.add(input)
                graph.connect(from: source, to: .init(node: boundary, port: "value"))
                source = .init(node: boundary, port: "value")
            }
            graph.connect(from: source, to: .init(node: stream, port: "record"))
            var document = PaperModel.Document(graph: graph)
            let runtime = Runtime(document: document)
            let video = PortRef(node: stream, port: "video")
            func record(_ held: [Bool]) {
                document.graph.update(loop) { $0.inputs["array"] = .array(held.map(Value.bool)) }
                runtime.update(document: document)
                runtime.tick(dt: 0)
            }
            record([true, false])
            let first = try #require(runtime.cameraRecordingRequests.keys.first)
            record([true, true])
            let second = try #require(runtime.cameraRecordingRequests.keys.first { $0 != first })
            for _ in 0..<3 { runtime.tick(dt: 0) }
            #expect(runtime.cameraRecordingRequests == [first: .front, second: .front])
            record([false, false])
            for _ in 0..<3 { runtime.tick(dt: 0) }
            #expect(runtime.cameraRecordingPending == [first, second])
            runtime.receiveCameraVideo(second, name: "right")
            runtime.tick(dt: 0)
            #expect(runtime.outputValues(video) == [.text(""), .text("right")])
            #expect(runtime.cameraRecordingPending == [first])
            record([false, true])
            let removed = try #require(runtime.cameraRecordingRequests.keys.first)
            record([])
            #expect(runtime.outputValues(video).isEmpty)
            #expect(runtime.cameraRecordingRequests.isEmpty)
            #expect(runtime.cameraRecordingPending.isEmpty)
            #expect(!runtime.capabilities.contains(.camera))
            record([false, false])
            runtime.receiveCameraVideo(first, name: "no longer pending")
            runtime.receiveCameraVideo(removed, name: "removed")
            runtime.tick(dt: 0)
            #expect(runtime.outputValues(video) == [.text(""), .text("")])
        }
    }

    @Test func newestReleaseSupersedesAnUnfinishedMovie() throws {
        var row = OrigamiCameraStream.Recording()
        _ = row.step(facing: .front, held: true, completion: nil)
        _ = row.step(facing: .front, held: false, completion: nil)
        let first = try #require(row.pending?.id)
        _ = row.step(facing: .front, held: true, completion: nil)
        let second = try #require(row.active?.id)
        #expect(second != first)
        let discarded = row.step(facing: .front, held: false, completion: "first")
        #expect(discarded == nil)
        #expect(row.pending?.id == second)
        let published = row.step(facing: .front, held: false, completion: "second")
        #expect(published == "second")
        #expect(row.pending == nil)
    }
}
