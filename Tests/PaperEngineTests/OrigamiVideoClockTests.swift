import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// An imported synchronous Origami Video File: the Video Clock keeps the time as Origami's
/// `_calculatePlayingTime` does (Engine/builtins/video_patches.cpp), and the video view's
/// playhead is exactly that time.
@Suite struct OrigamiVideoClockTests {
    let frame = 1.0 / 60.0

    struct Setup {
        var document: Document
        let video: LayerID
        let clock: NodeID
        let videoTime: NodeID
    }

    func make(_ inputs: [String: Value] = [:]) -> Setup {
        var video = Layer.new(.video, name: "Clip")
        video.set(.video, .text("clip.mov"))
        var screen = Layer(kind: .screen, children: [video])
        screen.set(.size, .size(Size2(width: 390, height: 844)))
        var document = Document(screen: screen)
        // A document already has its layers' view patches; a second would be dropped on save.
        let view = document.graph.viewNode(layer: video.id)!.id
        let time = document.graph.add(PatchNode(kind: PatchKind.videoTime, layerID: video.id))
        let clock = document.graph.add(PatchNode(kind: "origamiVideoClock", inputs: inputs))
        document.graph.connect(from: PortRef(node: time, port: "duration"), to: PortRef(node: clock, port: "duration"))
        let drives: [(output: String, property: LayerProperty)] = [("time", .time), ("playing", .playing), ("rate", .playbackRate)]
        for (output, property) in drives {
            document.graph.connect(from: PortRef(node: clock, port: output), to: PortRef(node: view, port: property.rawValue))
        }
        return Setup(document: document, video: video.id, clock: clock, videoTime: time)
    }

    @Test func clockReadbackCannotKeepRemovedCopiesAlive() throws {
        var setup = make(["play": .bool(false)])
        let view = try #require(setup.document.graph.viewNode(layer: setup.video))
        let loop = setup.document.graph.add(PatchNode(kind: "loopOverArray",
            inputs: ["array": .array([.number(1), .number(2), .number(3)])], valueType: .number))
        let source = PortRef(node: loop, port: "value")
        let rate = PortRef(node: setup.clock, port: "rate")
        let x = PortRef(node: view.id, port: "x")
        setup.document.graph.connect(from: source, to: x)
        let runtime = Runtime(document: setup.document)
        func copies() -> Int {
            runtime.update(document: setup.document)
            for _ in 0..<4 { runtime.tick(dt: frame) }
            return runtime.resolved.children.filter { $0.id == setup.video }.count
        }
        #expect(copies() == 3)
        setup.document.graph.disconnect(input: x)
        setup.document.graph.connect(from: source, to: rate)
        #expect(copies() == 3)
        setup.document.graph.disconnect(input: rate)
        #expect(copies() == 1)
        #expect(runtime.outputValues(.init(node: setup.clock, port: "time")).count == 1)
    }

    func set(_ runtime: Runtime, _ setup: inout Setup, _ inputs: [String: Value]) {
        setup.document.graph.update(setup.clock) { node in
            for (port, value) in inputs { node.inputs[port] = value }
        }
        runtime.update(document: setup.document)
    }

    func time(_ runtime: Runtime, _ setup: Setup) -> Double {
        runtime.outputValue(PortRef(node: setup.clock, port: "time"))?.numberValue ?? .nan
    }

    func playing(_ runtime: Runtime, _ setup: Setup) -> Bool {
        runtime.outputValue(PortRef(node: setup.clock, port: "playing"))?.boolValue ?? false
    }

    func playhead(_ runtime: Runtime, _ setup: Setup) -> Playhead? { runtime.resolved.find(setup.video)?.playhead }

    func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    @Test func theFirstFrameItPlaysHoldsTheTimeAndThePlayheadIsTheClock() {
        let setup = make()
        let runtime = Runtime(document: setup.document)
        runtime.setVideoDuration(4, for: "clip.mov")
        runtime.tick(dt: frame)
        #expect(time(runtime, setup) == 0)
        #expect(playing(runtime, setup))
        #expect(playhead(runtime, setup) == Playhead(time: 0, isPlaying: true))
        runtime.tick(dt: frame)
        #expect(near(time(runtime, setup), frame))
        runtime.tick(dt: frame)
        #expect(near(time(runtime, setup), 2 * frame))
        // Nothing more than the clock's time: the view does not move it on again.
        #expect(near(playhead(runtime, setup)?.time ?? .nan, 2 * frame))
        #expect(playhead(runtime, setup)?.isPlaying == true)
        #expect(runtime.needsAnotherFrame)
        #expect(runtime.outputValue(PortRef(node: setup.clock, port: "duration")) == .number(4))
    }

    @Test func pausingHoldsTheTimeAndResumingHoldsOneMoreFrame() {
        var setup = make()
        let runtime = Runtime(document: setup.document)
        runtime.setVideoDuration(4, for: "clip.mov")
        for _ in 0..<3 { runtime.tick(dt: frame) }
        #expect(near(time(runtime, setup), 2 * frame))
        set(runtime, &setup, ["play": .bool(false)])
        for _ in 0..<5 { runtime.tick(dt: frame) }
        #expect(near(time(runtime, setup), 2 * frame))
        #expect(!playing(runtime, setup))
        #expect(playhead(runtime, setup)?.isPlaying == false)
        set(runtime, &setup, ["play": .bool(true)])
        runtime.tick(dt: frame)
        #expect(near(time(runtime, setup), 2 * frame))
        #expect(playing(runtime, setup))
        runtime.tick(dt: frame)
        #expect(near(time(runtime, setup), 3 * frame))
        // A rate of zero pauses as well.
        set(runtime, &setup, ["rate": .number(0)])
        runtime.tick(dt: frame)
        #expect(near(time(runtime, setup), 3 * frame))
        #expect(!playing(runtime, setup))
    }

    @Test func scrubbingWhilePlayingHoldsAtTheScrubTimeAndPlaysOnFromIt() {
        var setup = make()
        let runtime = Runtime(document: setup.document)
        runtime.setVideoDuration(4, for: "clip.mov")
        for _ in 0..<3 { runtime.tick(dt: frame) }
        set(runtime, &setup, ["scrub": .bool(true), "scrubTime": .number(1.5)])
        runtime.tick(dt: frame)
        #expect(time(runtime, setup) == 1.5)
        #expect(!playing(runtime, setup))
        #expect(playhead(runtime, setup) == Playhead(time: 1.5, isPlaying: false))
        // Play is still on, but a scrub holds.
        runtime.tick(dt: frame)
        #expect(time(runtime, setup) == 1.5)
        // Kept within the video.
        set(runtime, &setup, ["scrubTime": .number(9)])
        runtime.tick(dt: frame)
        #expect(time(runtime, setup) == 4)
        set(runtime, &setup, ["scrubTime": .number(-1)])
        runtime.tick(dt: frame)
        #expect(time(runtime, setup) == 0)
        set(runtime, &setup, ["scrubTime": .number(1.5)])
        runtime.tick(dt: frame)
        set(runtime, &setup, ["scrub": .bool(false)])
        runtime.tick(dt: frame)
        #expect(time(runtime, setup) == 1.5)
        #expect(playing(runtime, setup))
        runtime.tick(dt: frame)
        #expect(near(time(runtime, setup), 1.5 + frame))
    }

    @Test func scrubbingBeforeTheDurationIsKnownHoldsAtZero() {
        let setup = make(["scrub": .bool(true), "scrubTime": .number(2)])
        let runtime = Runtime(document: setup.document)
        runtime.tick(dt: frame)
        #expect(time(runtime, setup) == 0)
        runtime.setVideoDuration(4, for: "clip.mov")
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        #expect(time(runtime, setup) == 2)
    }

    @Test func atTheEndItJumpsToTheStartWhenLoopingAndStaysOtherwise() {
        for loop in [true, false] {
            let setup = make(["loop": .bool(loop)])
            let runtime = Runtime(document: setup.document)
            runtime.setVideoDuration(0.04, for: "clip.mov")
            for _ in 0..<3 { runtime.tick(dt: frame) }
            #expect(near(time(runtime, setup), 2 * frame))
            runtime.tick(dt: frame)
            // Exactly to the start, not on by what was left over.
            #expect(time(runtime, setup) == (loop ? 0 : 0.04))
            #expect(playing(runtime, setup))
            runtime.tick(dt: frame)
            #expect(near(time(runtime, setup), loop ? frame : 0.04))
            #expect(runtime.needsAnotherFrame)
        }
    }

    @Test func playingBackwardFromTheStartJumpsToTheEndWhenLooping() {
        for loop in [true, false] {
            let setup = make(["loop": .bool(loop), "rate": .number(-1)])
            let runtime = Runtime(document: setup.document)
            runtime.setVideoDuration(2, for: "clip.mov")
            // The first frame the Video port is new (dirty), so the time starts at zero
            // after the wrap, as Origami's does.
            runtime.tick(dt: frame)
            #expect(time(runtime, setup) == 0)
            // Then a step back from zero wraps exactly to the end, and plays on from there.
            runtime.tick(dt: frame)
            #expect(time(runtime, setup) == (loop ? 2 : 0))
            runtime.tick(dt: frame)
            #expect(near(time(runtime, setup), loop ? 2 - frame : 0))
            #expect(playhead(runtime, setup)?.isPlaying == true)
        }
    }

    @Test func withNoDurationItPlaysOnWithNoEnd() {
        let setup = make()
        let runtime = Runtime(document: setup.document)
        for _ in 0..<121 { runtime.tick(dt: frame) }
        #expect(near(time(runtime, setup), 2))
        #expect(runtime.outputValue(PortRef(node: setup.clock, port: "duration")) == .number(0))
    }

    /// Video Time's Ended, one frame after the clock carried the time onto an end.
    func endedPulses(_ runtime: Runtime, _ setup: Setup, frames: Int) -> [Int] {
        (0..<frames).compactMap { index in
            runtime.tick(dt: frame)
            return runtime.outputValue(PortRef(node: setup.videoTime, port: "ended"))?.pulseValue == true ? index : nil
        }
    }

    @Test func videoTimeEndedPulsesOnceForEachEndPlayingReaches() {
        // 0.04 s: the fourth frame carries the time past the end (3/60), the seventh again.
        let looping = make()
        let runtime = Runtime(document: looping.document)
        runtime.setVideoDuration(0.04, for: "clip.mov")
        #expect(endedPulses(runtime, looping, frames: 8) == [4, 7])

        // Held at the end, it ends once.
        let once = make(["loop": .bool(false)])
        let stops = Runtime(document: once.document)
        stops.setVideoDuration(0.04, for: "clip.mov")
        #expect(endedPulses(stops, once, frames: 8) == [4])

        // Backward past the start, once the first frame has held it.
        let backward = make(["loop": .bool(false), "rate": .number(-1), "scrub": .bool(true), "scrubTime": .number(0.02)])
        var setup = backward
        let reverse = Runtime(document: setup.document)
        reverse.setVideoDuration(0.04, for: "clip.mov")
        reverse.tick(dt: frame)
        set(reverse, &setup, ["scrub": .bool(false)])
        #expect(endedPulses(reverse, setup, frames: 5) == [3])
    }

    @Test func scrubbingOrResumingAtAnEndDoesNotPulseEnded() {
        var setup = make(["loop": .bool(false), "scrub": .bool(true), "scrubTime": .number(0.04)])
        let runtime = Runtime(document: setup.document)
        runtime.setVideoDuration(0.04, for: "clip.mov")
        #expect(endedPulses(runtime, setup, frames: 2).isEmpty)
        set(runtime, &setup, ["scrub": .bool(false)])
        #expect(endedPulses(runtime, setup, frames: 3).isEmpty)
        #expect(time(runtime, setup) == 0.04)
        set(runtime, &setup, ["play": .bool(false)])
        #expect(endedPulses(runtime, setup, frames: 2).isEmpty)
        set(runtime, &setup, ["play": .bool(true)])
        #expect(endedPulses(runtime, setup, frames: 3).isEmpty)
    }

    @Test func onlyTheClocksCurrentTimeHoldsTheViewsPlayhead() {
        var setup = make()
        let view = setup.document.graph.viewNode(layer: setup.video)!.id
        // Another output of the clock into Time is an ordinary jump: the view plays on from it.
        setup.document.graph.connect(from: PortRef(node: setup.clock, port: "rate"), to: PortRef(node: view, port: "time"))
        let runtime = Runtime(document: setup.document)
        runtime.setVideoDuration(4, for: "clip.mov")
        runtime.tick(dt: frame)
        #expect(near(playhead(runtime, setup)?.time ?? .nan, 1 + frame))
    }

    @Test func disablingResetsAndANewVideoStartsAtZero() {
        var setup = make()
        let runtime = Runtime(document: setup.document)
        runtime.setVideoDuration(4, for: "clip.mov")
        for _ in 0..<4 { runtime.tick(dt: frame) }
        set(runtime, &setup, ["enabled": .bool(false)])
        runtime.tick(dt: frame)
        #expect(time(runtime, setup) == 0)
        #expect(!playing(runtime, setup))
        #expect(runtime.outputValue(PortRef(node: setup.clock, port: "duration")) == .number(0))
        set(runtime, &setup, ["enabled": .bool(true)])
        runtime.tick(dt: frame)
        #expect(time(runtime, setup) == 0)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        #expect(near(time(runtime, setup), 2 * frame))
        set(runtime, &setup, ["video": .text("other.mov")])
        runtime.tick(dt: frame)
        #expect(time(runtime, setup) == 0)
        #expect(playing(runtime, setup))
    }
}
