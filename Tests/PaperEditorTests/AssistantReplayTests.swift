import AppKit
import AVFoundation
import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperFixtures
import PaperModel
@testable import PaperEditor

/// The Viewer showing what the assistant does when it tries the prototype.
@Suite struct AssistantReplayTests {
    private let frame = ViewerSnapshot.frameLength

    private func cardStore() -> DocumentStore {
        DocumentStore(package: DocumentPackage(document: SampleDocuments.card().document))
    }

    private func viewer(_ store: DocumentStore) -> ViewerView {
        let screen = store.document.screen.value(.size).sizeValue
        let view = ViewerView(store: store, sendsRequests: false)
        view.fillsWindow = true
        view.frame = NSRect(x: 0, y: 0, width: screen.width, height: screen.height)
        view.layoutSubtreeIfNeeded()
        return view
    }

    /// Exercise the same playing state as the Viewer panel without showing a window.
    private func attach(_ view: ViewerView) -> NSWindow {
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        return window
    }

    @Test func shorterClipsPreserveGestureTiming() throws {
        let start = Point2(x: 0, y: 200)
        let end = Point2(x: 240, y: 200)
        let scripts: [[ViewerSnapshot.Step]] = [
            [.drag(from: start, to: end, seconds: 2)],
            [.wait(0.13), .down(start), .move(to: end, seconds: 2), .up()],
            [.mouseButtons(.right, at: start), .mouseMove(to: end, seconds: 2), .mouseButtons([], at: end)],
            [.pinch(at: start, scale: 2, rotation: 90, seconds: 2, pan: end)],
        ]
        let tree = Runtime(document: cardStore().runtimeDocument).resolved
        for script in scripts {
            let steps = (script + [.look]).map(ViewerSnapshot.DynamicStep.concrete)
            var playback = ViewerSnapshot.Playback(steps: steps, limit: 0.5)
            var short: [ViewerSnapshot.Beat] = []
            while let beat = playback.next(in: tree) { short.append(beat) }
            let full = ViewerSnapshot.beats(for: script + [.look], limit: 2.5)
            #expect(timeline(short) == Array(timeline(full).prefix(30)))
            #expect(playback.hasUnfinishedSteps)
        }
        let drag = ViewerSnapshot.beats(for: scripts[0], limit: 0.5)
        #expect(events(drag).last == .touchMoved(Point2(x: 58, y: 200)))
        // A huge requested duration generates only the budgeted frames.
        let long = ViewerSnapshot.beats(for: [.drag(from: start, to: end, seconds: 1e6)], limit: 0.5)
        #expect(frames(long).count == 30)
    }

    @Test func recordingReportsAnInterruptedGestureEvenWhenItIsTheLastStep() async throws {
        let input: [String: Any] = ["seconds": 0.5, "samples": 2, "steps": [
            ["do": "drag", "from": ["x": 0, "y": 200], "to": ["x": 240, "y": 200], "seconds": 2],
        ]]
        let (result, clip) = try await AssistantRecording(store: cardStore(), input: input).run()
        #expect(result.text.contains("before the script finished"))
        #expect(result.text.contains("Scripted touches at 0.500s: (58, 200)"))
        let review = try await clip.review(["review": [0.2]])
        #expect(review.text.contains("Scripted touches at 0.200s: (22, 200)"))
    }

    @Test func recordingTracksTheDesktopPointerWithoutInventingAFinger() async throws {
        let steps: [[String: Any]] = [
            ["do": "mouseButtons", "buttons": ["right"], "view": "Button"],
            ["do": "mouseForce", "value": 3],
            ["do": "mouseMove", "to": ["x": 50, "y": 60], "seconds": 0.1],
            ["do": "scrollWheel", "dx": 0, "dy": 2, "at": ["x": 30, "y": 20]],
        ]
        let recording = try AssistantRecording(store: playground(), input: ["steps": steps, "seconds": 0.3, "samples": 2])
        let (result, clip) = try await recording.run()
        #expect(result.text.contains("Scripted pointer at 0.300s: (30, 20)"))
        #expect(clip.frames.allSatisfy { $0.scriptedFingers.isEmpty })
        let review = try await clip.review(["review": [1.0 / 30]])
        #expect(review.text.contains("Scripted pointer at 0.033s: (200, 200)"))
    }

    @Test func scriptedTracesReportThePatchThatTookTheDrag() throws {
        let pad = Layer(name: "Pad", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 0)), .size: .size(Size2(width: 200, height: 200)),
        ])
        let pan = PatchNode(kind: PatchKind.pan, layerID: pad.id)
        let screen = Layer(name: "Screen", kind: .screen, children: [pad])
        let document = PaperModel.Document(screen: screen, graph: Graph(nodes: [pan]))
        let store = DocumentStore(package: DocumentPackage(document: document))
        let toolbox = AssistantToolbox(store: store)
        let steps: [[String: Any]] = [["do": "drag", "view": "Pad", "by": ["x": 60, "y": 0], "seconds": 0.2]]
        let result = toolbox.call("gesture_trace", input: ["steps": steps])
        try #require(!result.isError, "\(result.text)")
        let report = try #require(try JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
        let gestures = try #require(report["gestures"] as? [[String: Any]])
        #expect(gestures.contains { $0["action"] as? String == "began" && $0["owner"] as? String == pan.id.uuidString })
        #expect(store.document == document)
        #expect(toolbox.call("gesture_trace", input: ["frames": -1]).isError)
    }

    @Test func chatCannotReplayEvenAValidSavedInputID() throws {
        let store = cardStore()
        let spring = try #require(store.document.graph.patches.first { $0.kind == "spring" })
        let live = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = live
        live.tick(dt: frame)
        _ = try InteractionReplay.run("record_interaction", input: ["action": "start"], store: store, other: nil)
        live.send(.touchDown(Point2(x: 100, y: 100)))
        live.tick(dt: frame)
        let saved = try InteractionReplay.run("record_interaction", input: ["action": "stop"], store: store, other: nil)
        let id = try #require(saved["recording"] as? String)
        let toolbox = AssistantToolbox(store: store)
        for name in ["watch_values", "motion_trace", "gesture_trace"] {
            let result = toolbox.call(name, input: ["recording": id, "ports": [["node": spring.id.uuidString, "port": "value"]]])
            #expect(result.isError && result.text.contains("scripted steps"))
            #expect(!result.text.contains(id))
        }
    }

    @Test func recordingReturnsTimedFramesAndKeepsTheMovieInChat() async throws {
        let store = cardStore()
        let before = store.fullDocument
        let view = viewer(store)
        let closed = cardHeight(view)
        let transport = FakeTransport()
        let session = AssistantSession(store: store) { transport }
        await session.send("Check the card motion")
        let input: [String: Any] = ["seconds": 0.5, "samples": 4, "steps": [["do": "tap", "view": "Card"]]]
        transport.onMessage?(["type": "tool_call", "id": "film", "name": "record_prototype", "input": input])
        #expect(session.status.contains("Recording"))
        await eventually { !transport.sent("tool_result").isEmpty }
        let result = try #require(transport.sent("tool_result").first)
        let text = try #require(result["text"] as? String)
        #expect(result["id"] as? String == "film")
        #expect(result["isError"] as? Bool == false, "\(text)")
        #expect(text.contains("0.000s, 0.167s, 0.333s, 0.500s"))
        #expect(result["imageMediaTypes"] as? [String] == Array(repeating: "image/jpeg", count: 4))
        let images = try #require(result["images"] as? [String])
        #expect(images.count == 4 && images.first != images.last)
        for image in images {
            let data = try #require(Data(base64Encoded: image))
            #expect(NSBitmapImageRep(data: data) != nil)
        }
        let clip = try #require(session.entries.last?.clip)
        #expect(!text.contains(clip.url.path))
        #expect(text.contains("Largest frame-to-frame change"))
        #expect(!text.contains("before the script finished"))
        transport.onMessage?(["type": "tool_call", "id": "review", "name": "record_prototype",
                              "input": ["review": [0.3, 0.11, 0.1]]])
        await eventually { transport.sent("tool_result").count >= 2 }
        let review = try #require(transport.sent("tool_result").last)
        #expect(review["id"] as? String == "review")
        #expect((review["text"] as? String)?.contains("0.100s, 0.300s") == true)
        #expect((review["images"] as? [String])?.count == 2)
        #expect(session.entries.compactMap(\.clip) == [clip])
        let asset = AVURLAsset(url: clip.url)
        let playable = try await asset.load(.isPlayable)
        let duration = try await asset.load(.duration)
        #expect(playable && abs(duration.seconds - 0.5) < 0.05)
        #expect(store.fullDocument == before && !view.isReplaying && cardHeight(view) == closed)
    }

    @Test func liveRecordingObservesWithoutRestartingOrSteppingTheViewer() async throws {
        let store = cardStore()
        let view = viewer(store)
        let closed = cardHeight(view)
        let card = try #require(view.runtime.resolved.children.first { $0.name == "Card" })
        view.tap(at: Point2(x: card.position.x + card.size.width / 2, y: card.position.y + card.size.height / 2))
        for _ in 0..<180 { view.advance(by: frame) }
        let window = attach(view)
        defer { window.contentView = nil }
        let open = cardHeight(view)
        #expect(open > closed)
        // A newer but paused Viewer must not mask the playing one.
        let other = viewer(store)
        other.setActive(false)
        defer { other.stop() }
        let firstFrame = view.runtime.frameCount
        #expect(firstFrame > other.runtime.frameCount)
        let capture = try AssistantRecording(store: store, input: ["seconds": 0.25, "samples": 2])
        let (result, clip) = try await capture.run()
        #expect(result.text.contains("Live Viewer") && result.images.count == 2)
        #expect(FileManager.default.fileExists(atPath: clip.url.path))
        #expect(cardHeight(view) == open)
        let first = try #require(clip.frames.first)
        #expect(first.runtimeFrame >= firstFrame)
        #expect(clip.frames.allSatisfy { $0.runtimeFrame <= view.runtime.frameCount })
        let review = try await clip.review(["review": [0]])
        #expect(review.text.contains("Runtime frame numbers in the same order: \(first.runtimeFrame)."))
    }

    @Test func pausedViewerRejectsLiveCaptureAndDefaultsToFreshPlayback() async throws {
        let store = cardStore()
        let view = viewer(store)
        let window = attach(view)
        defer { window.contentView = nil }
        view.setActive(false)
        #expect(throws: AssistantToolbox.Problem.self) {
            try AssistantRecording(store: store, input: ["live": true])
        }
        let (result, _) = try await AssistantRecording(store: store, input: ["seconds": 0.25]).run()
        #expect(result.text.contains("Fresh simulation"))
        #expect(!view.isPlaying)
    }

    @Test func liveRecordingStopsIfItsViewerPauses() async throws {
        let store = cardStore()
        let view = viewer(store)
        let window = attach(view)
        defer { window.contentView = nil }
        let recording = try AssistantRecording(store: store, input: ["live": true, "seconds": 0.5])
        // Pause on the main actor as soon as capture yields.
        let pause = Task { view.setActive(false) }
        await #expect(throws: AssistantToolbox.Problem.self) { try await recording.run() }
        await pause.value
        #expect(!view.isPlaying)
    }

    @Test func recordingRejectsInvalidRunsAndStopsWithTheAnswer() async throws {
        let store = cardStore()
        let invalid: [[String: Any]] = [
            ["live": true], ["live": true, "steps": [["do": "look"]]], ["seconds": 1000],
            ["samples": 2.5], ["steps": [["do": "tap", "view": "missing"]]], ["steps": "tap"],
        ]
        for input in invalid {
            #expect(throws: AssistantToolbox.Problem.self) { try AssistantRecording(store: store, input: input) }
        }
        let view = viewer(store)
        let window = attach(view)
        defer { window.contentView = nil }
        let transport = FakeTransport()
        let session = AssistantSession(store: store) { transport }
        await session.send("Watch this")
        transport.onMessage?(["type": "tool_call", "id": "live", "name": "record_prototype",
                              "input": ["live": true, "seconds": 0.25]])
        try await Task.sleep(for: .milliseconds(40))
        session.stop()
        try await Task.sleep(for: .milliseconds(300))
        #expect(transport.sent("tool_result").isEmpty && session.entries.allSatisfy { $0.clip == nil })
        #expect(!view.isReplaying)
    }

    private func events(_ beats: [ViewerSnapshot.Beat]) -> [InputEvent] {
        beats.flatMap { beat -> [InputEvent] in
            if case let .frame(frame) = beat { return frame.events }
            return []
        }
    }

    private func cardHeight(_ view: ViewerView) -> Double {
        view.runtime.resolved.children.first { $0.name == "Card" }?.size.height ?? 0
    }

    private func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!
    }

    private func frames(_ beats: [ViewerSnapshot.Beat]) -> [ViewerSnapshot.Frame] {
        beats.compactMap { beat -> ViewerSnapshot.Frame? in
            if case let .frame(frame) = beat { return frame }
            return nil
        }
    }

    /// What the prototype is sent in each sixtieth of a second of its own time.
    private func timeline(_ beats: [ViewerSnapshot.Beat]) -> [[InputEvent]] {
        frames(beats).flatMap { frame -> [[InputEvent]] in
            frame.ticks == 0 ? [] : [frame.events] + Array(repeating: [], count: frame.ticks - 1)
        }
    }

    @Test func pacingNeverMovesThePrototypesOwnTime() {
        let scripts: [[ViewerSnapshot.Step]] = [
            [.tap(Point2(x: 100, y: 200)), .tap(Point2(x: 150, y: 200)), .look],
            [.tap(Point2(x: 100, y: 200)), .wait(0.5), .tap(Point2(x: 300, y: 600)), .wait(7), .look],
            [.drag(from: Point2(x: 10, y: 10), to: Point2(x: 10, y: 70), seconds: 0.1), .look,
             .pinch(at: Point2(x: 100, y: 100), scale: 2, rotation: 90, seconds: 0.1),
             .hover(Point2(x: 5, y: 5)), .tap(Point2(x: 9, y: 9)), .type("hey"), .submit, .deleteBackward, .look],
            [.down(Point2(x: 1, y: 1)), .wait(0.6), .move(to: Point2(x: 90, y: 1), seconds: 0.2), .up(), .look],
            [.wait(40), .tap(Point2(x: 1, y: 1)), .look],
            // Two fingers, each its own: down one after the other, moved, lifted in turn.
            [.down(Point2(x: 100, y: 100)), .down(Point2(x: 200, y: 100), finger: 2), .look,
             .move(to: Point2(x: 260, y: 140), seconds: 0.2, finger: 2), .move(to: Point2(x: 80, y: 90), seconds: 0.1),
             .up(finger: 2), .wait(0.3), .up(), .look],
            [.pinch(at: Point2(x: 195, y: 400), scale: 1.5, rotation: 30, seconds: 0.3, pan: Point2(x: 40, y: -20)), .look],
        ]
        for steps in scripts {
            let exact = ViewerSnapshot.beats(for: steps), paced = ViewerSnapshot.beats(for: steps, paced: true)
            // The same things, at the same moments of the prototype's time.
            #expect(timeline(exact) == timeline(paced))
            #expect(frames(exact).allSatisfy { $0.ticks == 1 })
            // A frame in which the prototype stands still sends it nothing.
            #expect(frames(paced).allSatisfy { $0.ticks > 0 || $0.events.isEmpty })
        }
    }

    @Test func aLongWaitIsHurriedThroughNotCutShort() {
        let paced = frames(ViewerSnapshot.beats(for: [.tap(.zero), .wait(20), .look], paced: true))
        // Twenty seconds of the prototype's time, shown in about two.
        #expect(paced.map(\.ticks).reduce(0, +) >= 20 * 60)
        #expect(Double(paced.count) * frame < 3.5)
        // A short one is shown as it is.
        let short = frames(ViewerSnapshot.beats(for: [.wait(1)], paced: true))
        #expect(short.filter { $0.ticks == 1 }.count == 60 && !short.contains { $0.ticks > 1 })
    }

    @Test func theFingerTravelsDuringAWaitRatherThanHoldingThePrototypeUp() {
        let far = Point2(x: 300, y: 600)
        let paced = frames(ViewerSnapshot.beats(for: [.tap(.zero), .wait(1), .tap(far), .look], paced: true))
        let second = paced.firstIndex { $0.events.contains(.touchDown(far)) }!
        // The frames before the second touch are the wait's own, with the finger on its way.
        let before = paced[(second - 18)..<second]
        #expect(before.allSatisfy { $0.ticks == 1 && $0.resting != nil })
        #expect(before.last?.resting == far)
        // Only the very first touch, with nothing before it, makes the prototype wait.
        #expect(paced[..<second].filter { $0.ticks == 0 }.count <= 8)
    }

    @Test func fingersAreWhereTheStepsPutThem() throws {
        let point = Point2(x: 100, y: 200)
        let paced = frames(ViewerSnapshot.beats(for: [.tap(point), .look], paced: true))
        // It arrives without touching, touches, and lifts.
        #expect(paced.first?.resting == point && paced.first?.fingers.isEmpty == true)
        let down = try #require(paced.firstIndex { $0.events == [.touchDown(point)] })
        #expect(paced[down].fingers == [point])
        let up = try #require(paced.firstIndex { $0.events == [.touchUp(point)] })
        #expect(up == down + 1 && paced[up].fingers.isEmpty)

        // Straight from one touch to the next, the prototype stands still while it travels.
        let two = frames(ViewerSnapshot.beats(for: [.tap(Point2(x: 0, y: 0)), .tap(Point2(x: 100, y: 0))], paced: true))
        #expect(two.contains { $0.ticks == 0 && ($0.resting?.x ?? 0) > 10 && ($0.resting?.x ?? 0) < 90 })

        let pinch = ViewerSnapshot.pinchFingers(at: Point2(x: 100, y: 100), scale: 2, rotation: 90)
        #expect(abs(pinch[0].x - 100) < 0.001 && abs(pinch[1].y - pinch[0].y) > 150)
    }

    @Test func aReplayNeverSendsAnAIRequest() throws {
        let button = Layer(name: "Button", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 0)), .size: .size(Size2(width: 300, height: 300)),
        ])
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [button]
        let touch = PatchNode(kind: PatchKind.interaction, layerID: button.id)
        let ai = PatchNode(kind: "aiText", inputs: ["prompt": .text("Hi")])
        var graph = Graph(nodes: [touch, ai])
        graph.connect(from: PortRef(node: touch.id, port: "tap"), to: PortRef(node: ai.id, port: "send"))
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(screen: screen, graph: graph)))
        let view = ViewerView(store: store, sendsRequests: true)
        view.fillsWindow = true
        view.frame = NSRect(x: 0, y: 0, width: 402, height: 874)
        view.replay([.tap(Point2(x: 100, y: 100)), .wait(0.5)])
        var frames = 0
        while view.isReplaying, frames < 600 {
            view.advance(by: frame)
            frames += 1
        }
        view.advance(by: frame)
        #expect(view.runtime.outputValue(PortRef(node: ai.id, port: "error")) == .text(ViewerView.notSentDuringReplay))
        #expect(view.runtime.outputValue(PortRef(node: ai.id, port: "loading")) == .bool(false))
    }

    @Test func aReplayedTapOpensTheCardAndShowsTheFinger() throws {
        let store = cardStore()
        let view = viewer(store)
        let closed = cardHeight(view)
        let card = try #require(view.runtime.resolved.children.first { $0.name == "Card" })
        let middle = Point2(x: card.position.x + card.size.width / 2, y: card.position.y + card.size.height / 2)
        #expect(!view.isReplaying && !view.showsAgentBadge)

        view.replay([.tap(middle), .wait(1), .look])
        #expect(view.isReplaying)
        var sawFinger = false
        var frames = 0
        while view.isReplaying, frames < 600 {
            view.advance(by: frame)
            frames += 1
            if let finger = view.agentFingerPositions.first {
                sawFinger = true
                #expect(view.showsAgentBadge)
                // View coordinates have y going up; the screen fills this view.
                #expect(abs(finger.x - middle.x) < 0.5 && abs(finger.y - (view.bounds.height - middle.y)) < 0.5)
            }
        }
        #expect(sawFinger && frames > 60)
        #expect(cardHeight(view) > closed + 100)
        // Once it is over nothing of the assistant's is left on screen.
        for _ in 0..<30 { view.advance(by: frame) }
        #expect(view.agentFingerPositions.isEmpty && !view.showsAgentBadge)
    }

    @Test func aReplayPlaysAtTheSameSpeedOnAFasterDisplay() {
        let steps: [ViewerSnapshot.Step] = [.tap(Point2(x: 10, y: 10)), .wait(0.5)]
        func seconds(dt: Double) -> Double {
            let view = viewer(DocumentStore())
            view.replay(steps)
            var time = 0.0
            while view.isReplaying, time < 30 {
                view.advance(by: dt)
                time += dt
            }
            return time
        }
        #expect(abs(seconds(dt: 1.0 / 60) - seconds(dt: 1.0 / 120)) < 0.1)
    }

    @Test func theToolsHandTheirStepsToTheViewer() throws {
        let store = cardStore()
        var replayed: [[ViewerSnapshot.Step]] = []
        store.onReplay = { steps, _ in replayed.append(steps) }
        let toolbox = AssistantToolbox(store: store)

        // A look alone would only start the prototype over under the person.
        _ = toolbox.call("view_prototype", input: [:])
        #expect(replayed.isEmpty)

        _ = toolbox.call("view_prototype", input: ["tap": ["x": 200, "y": 400], "seconds": 1])
        #expect(replayed == [[.tap(Point2(x: 200, y: 400)), .wait(1), .look]])

        let result = toolbox.call("interact_prototype", input: ["steps": [
            ["do": "drag", "from": ["x": 10, "y": 10], "to": ["x": 10, "y": 90]], ["do": "look"],
        ]])
        #expect(!result.isError && result.images.count == 1)
        #expect(replayed.last == [.drag(from: Point2(x: 10, y: 10), to: Point2(x: 10, y: 90), seconds: 0.3), .look])

        // Steps that are refused are not shown.
        _ = toolbox.call("interact_prototype", input: ["steps": [["do": "fly"]]])
        #expect(replayed.count == 2)

        // Nor is anything while the Viewer is closed.
        store.showsViewer = false
        _ = toolbox.call("view_prototype", input: ["tap": ["x": 1, "y": 1]])
        #expect(replayed.count == 2)
    }

    @Test func theLiveViewerPlaysWhatTheToolsDid() {
        let store = cardStore()
        let view = viewer(store)
        _ = AssistantToolbox(store: store).call("view_prototype", input: ["tap": ["x": 200, "y": 400]])
        #expect(view.isReplaying)
    }

    @Test func thePersonTouchingThePrototypeEndsTheReplay() {
        let store = cardStore()
        let view = viewer(store)
        view.replay([.down(Point2(x: 200, y: 400)), .wait(2)])
        view.replay([.tap(Point2(x: 5, y: 5))])
        for _ in 0..<40 { view.advance(by: frame) }
        #expect(view.isReplaying && !view.agentFingerPositions.isEmpty)

        view.mouseDown(with: event(.leftMouseDown, 20, 20))
        #expect(!view.isReplaying && view.agentFingerPositions.isEmpty && !view.showsAgentBadge)
        // The waiting replay is gone too, and the assistant's finger was lifted for it.
        view.mouseUp(with: event(.leftMouseUp, 20, 20))
        for _ in 0..<30 { view.advance(by: frame) }
        #expect(!view.isReplaying)
    }

    @Test func aReplayAskedForDuringAnotherWaitsAndOnlyTheNewestIsKept() {
        let view = viewer(DocumentStore())
        view.replay([.tap(Point2(x: 10, y: 10))])
        view.replay([.tap(Point2(x: 20, y: 20))])
        view.replay([.tap(Point2(x: 300, y: 30))])
        var xs: Set<Int> = []
        var frames = 0
        while view.isReplaying, frames < 600 {
            view.advance(by: frame)
            frames += 1
            if let finger = view.agentFingerPositions.first { xs.insert(Int(finger.x.rounded())) }
        }
        #expect(xs == [10, 300])
    }

    // MARK: QA

    private func play(_ view: ViewerView, limit: Int = 60 * 120) -> Int {
        var frames = 0
        while view.isReplaying, frames < limit {
            view.advance(by: frame)
            frames += 1
        }
        return frames
    }

    /// A screen with a button at 100...300 both ways that counts its taps and knows when a
    /// finger or a pointer is on it, and a text field under it.
    private func playground() -> DocumentStore {
        let store = DocumentStore()
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_view", "kind": "view", "name": "Button", "ref": "button", "properties": [
                "x": 100, "y": 100, "width": 200, "height": 200,
            ]],
            ["op": "add_view", "kind": "textField", "name": "Field", "properties": [
                "x": 100, "y": 400, "width": 200, "height": 44,
            ]],
            ["op": "add_patch", "kind": "interaction", "view": "button", "ref": "touch"],
            ["op": "add_patch", "kind": "hover", "view": "button"],
            ["op": "add_patch", "kind": "counter", "ref": "count"],
            ["op": "connect", "from": "touch", "output": "tap", "to": "count", "input": "increase"],
        ]])
        #expect(!result.isError, "\(result.text)")
        return store
    }

    private func output(_ kind: String, _ port: String, in view: ViewerView, _ store: DocumentStore) -> Value {
        let node = store.document.graph.patches.first { $0.kind == kind }
        return node.flatMap { view.runtime.outputValue(PortRef(node: $0.id, port: port)) } ?? .number(-1)
    }

    /// A mouse event at a point of the screen, for a Viewer the screen fills.
    private func mouse(_ type: NSEvent.EventType, at point: Point2, in view: ViewerView) -> NSEvent {
        event(type, point.x, view.bounds.height - point.y)
    }

    @Test func aPressThatPicksAViewSendsNoTouchAtAll() {
        let store = playground()
        store.setViewMode(.agent)
        let view = viewer(store)
        let at = Point2(x: 200, y: 200)
        func commandMouse(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: at.x, y: view.bounds.height - at.y), modifierFlags: [.command],
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )!
        }
        // Command-Click in Agent mode references the Button; its drag and release are not touches.
        view.mouseDown(with: commandMouse(.leftMouseDown))
        #expect(view.isPressPicking)
        #expect(store.assistantReferences.contains { $0.target == .view(store.document.screen.children[0].id) })
        view.mouseDragged(with: commandMouse(.leftMouseDragged))
        view.mouseUp(with: commandMouse(.leftMouseUp))
        for _ in 0..<4 { view.advance(by: frame) }
        #expect(!view.isPressPicking)
        #expect(!output("interaction", "down", in: view, store).boolValue)
        #expect(output("counter", "value", in: view, store).numberValue == 0)

        // The next plain click is a touch again.
        view.mouseDown(with: mouse(.leftMouseDown, at: at, in: view))
        view.mouseUp(with: mouse(.leftMouseUp, at: at, in: view))
        for _ in 0..<4 { view.advance(by: frame) }
        #expect(output("counter", "value", in: view, store).numberValue == 1)
    }

    @Test func aFingerLeftDownByTheStepsIsLiftedWhenTheReplayEnds() {
        let store = playground()
        let view = viewer(store)
        view.replay([.down(Point2(x: 200, y: 200)), .look])
        _ = play(view)
        for _ in 0..<40 { view.advance(by: frame) }
        #expect(!output("interaction", "down", in: view, store).boolValue)
        #expect(view.agentFingerPositions.isEmpty && !view.showsAgentBadge)
    }

    @Test func twoFingersAreTwoTouchesAndBothAreShown() throws {
        let steps: [ViewerSnapshot.Step] = [
            .pinch(at: Point2(x: 195, y: 400), scale: 2, rotation: 0, seconds: 0.2, pan: Point2(x: 0, y: 60)), .look,
        ]
        let all = frames(ViewerSnapshot.beats(for: steps))
        // They land 88 points apart, either side of the middle, each with a number.
        let down = try #require(all.first { !$0.events.isEmpty })
        #expect(down.events == [.touchBegan(id: 0, Point2(x: 151, y: 400)), .touchBegan(id: 1, Point2(x: 239, y: 400))])
        #expect(down.fingers.count == 2)
        // And lift twice as far apart, 60 points further down.
        let up = try #require(all.last { !$0.events.isEmpty })
        #expect(up.events == [.touchEnded(id: 0, Point2(x: 107, y: 460)), .touchEnded(id: 1, Point2(x: 283, y: 460))])
        #expect(all.allSatisfy { $0.fingers.count == 2 || $0.fingers.isEmpty })

        // A second finger beside the first stays where it is while the first moves.
        let held = frames(ViewerSnapshot.beats(for: [
            .down(Point2(x: 10, y: 10)), .down(Point2(x: 90, y: 10), finger: 2), .move(to: Point2(x: 10, y: 80), seconds: 0.1),
        ]))
        #expect(held.last?.fingers == [Point2(x: 10, y: 80), Point2(x: 90, y: 10)])
        #expect(held.contains { $0.events == [.touchBegan(id: 1, Point2(x: 90, y: 10))] })
    }

    @Test func overlappingHoldsSurviveShortcutGesturesAndLiftIndependently() throws {
        let store = cardStore()
        var replay: [ViewerSnapshot.Step] = []
        store.onReplay = { steps, _ in replay = steps }
        let steps: [[String: Any]] = [
            ["do": "down", "finger": 10, "view": "Card"],
            ["do": "down", "at": ["x": 20, "y": 30]],
            ["do": "down", "finger": 3, "at": ["x": 60, "y": 30]],
            ["do": "tap", "at": ["x": 40, "y": 30]],
            ["do": "drag", "from": ["x": 40, "y": 30], "to": ["x": 40, "y": 60], "seconds": 0.05],
            ["do": "pinch", "at": ["x": 150, "y": 100], "scale": 2, "seconds": 0.05],
            ["do": "move", "finger": 10, "to": ["x": 110, "y": 40], "seconds": 0.05],
            ["do": "up", "finger": 3], ["do": "look"],
            ["do": "up"], ["do": "up", "finger": 10],
        ]
        let result = AssistantToolbox(store: store).call("interact_prototype", input: ["steps": steps])
        #expect(!result.isError, "\(result.text)")
        let exact = ViewerSnapshot.beats(for: replay)
        #expect(timeline(exact) == timeline(ViewerSnapshot.beats(for: replay, paced: true)))
        let all = frames(exact)
        let ten = try #require(all.first?.fingers.first)
        let one = Point2(x: 20, y: 30), three = Point2(x: 60, y: 30), moved = Point2(x: 110, y: 40)
        #expect(all.first?.events == [.touchBegan(id: 9, ten)])
        #expect(all.contains { $0.fingers == [one, Point2(x: 40, y: 30), three, ten] })
        #expect(all.contains { $0.fingers == [one, Point2(x: 40, y: 60), three, ten] })
        #expect(all.contains { $0.fingers == [one, Point2(x: 62, y: 100), three, Point2(x: 238, y: 100), ten] })
        #expect(all.contains { $0.events == [.touchChanged(id: 9, moved)] && $0.fingers == [one, three, moved] })
        #expect(all.contains { $0.events == [.touchEnded(id: 2, three)] && $0.fingers == [one, moved] })
        #expect(all.contains { $0.events == [.touchUp(one), .touchEnded(id: 9, moved)] && $0.fingers.isEmpty })
        #expect(all.last?.fingers.isEmpty == true)
    }

    @Test func simulatedForceChangesOnlyTheHeldFingerAndClearsOnLift() throws {
        let touches = PatchNode(kind: "origamiTouches")
        var document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen))
        document.graph.add(touches)
        let store = DocumentStore(package: DocumentPackage(document: document))
        let steps: [[String: Any]] = [
            ["do": "down", "at": ["x": 20, "y": 30]],
            ["do": "down", "at": ["x": 50, "y": 60], "finger": 3],
            ["do": "force", "finger": 3, "value": 1.5],
            ["do": "move", "finger": 3, "to": ["x": 80, "y": 60], "seconds": 0.05],
            ["do": "look"],
            ["do": "force", "value": 0], ["do": "force", "finger": 3, "value": 10],
            ["do": "look"],
            ["do": "up", "finger": 3], ["do": "down", "finger": 3, "at": ["x": 50, "y": 60]],
        ]
        let parsed = try AssistantToolbox(store: store).interactionSteps(steps)
        var playback = ViewerSnapshot.Playback(steps: parsed.steps, limit: 1)
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        var samples: [[Value?]] = []
        while let beat = playback.next(in: runtime.resolved) {
            switch beat {
            case let .frame(input):
                for event in input.events { runtime.send(event) }
                runtime.tick(dt: frame)
            case .look:
                guard case let .array(entries)? = runtime.outputValue(.init(node: touches.id, port: "touches")) else {
                    Issue.record("Missing touch list")
                    return
                }
                samples.append(entries.map { entry -> Value? in
                    guard case let .object(fields) = entry else { return nil }
                    return fields["force"]
                })
            }
        }
        #expect(samples == [[nil, .number(1.5)], [.number(0), .number(10)], [.number(0), nil]])
        #expect(events(ViewerSnapshot.beats(for: playback.resolved, paced: true)).contains(.touchForce(id: 2, 1.5)))
    }

    @Test func forceRejectsInvalidPressureAndMissingHolds() {
        let store = cardStore()
        let toolbox = AssistantToolbox(store: store)
        let down: [String: Any] = ["do": "down", "at": ["x": 10, "y": 20]]
        for value in [-0.1, 10.01, Double.nan, Double.infinity, true, "1.5", "bad", NSNull()] as [Any] {
            let result = toolbox.call("interact_prototype", input: ["steps": [down, ["do": "force", "value": value]]])
            #expect(result.isError && result.text.contains("0 to 10"))
        }
        for steps in [
            [down, ["do": "force"]],
            [down, ["do": "force", "finger": 3, "value": 1.5]],
            [down, ["do": "up"], ["do": "force", "value": 1.5]],
        ] as [[[String: Any]]] {
            #expect(toolbox.call("interact_prototype", input: ["steps": steps]).isError)
        }
    }

    @Test func shortcutGesturesCannotDisplaceAnyOfTenHolds() throws {
        let store = cardStore()
        let toolbox = AssistantToolbox(store: store)
        let holds: [[String: Any]] = (1...10).map { ["do": "down", "finger": $0, "at": ["x": $0, "y": 50]] }
        let parsed = try toolbox.interactionSteps(holds)
        var playback = ViewerSnapshot.Playback(steps: parsed.steps, limit: 1)
        let tree = Runtime(document: store.runtimeDocument).resolved
        var last: [Point2] = []
        while let beat = playback.next(in: tree) {
            if case let .frame(frame) = beat { last = frame.fingers }
        }
        #expect(last == (1...10).map { Point2(x: Double($0), y: 50) })
        let view = viewer(store)
        defer { view.stop() }
        view.replay(playback.resolved)
        for _ in 0..<60 where view.agentFingerPositions.count < 10 { view.advance(by: frame) }
        #expect(view.agentFingerPositions.map(\.x) == (1...10).map { CGFloat($0) })
        view.cancelReplay()
        #expect(view.agentFingerPositions.isEmpty)
        #expect(throws: (any Error).self) {
            try toolbox.interactionSteps(holds + [["do": "tap", "view": "Card"]])
        }
        #expect(throws: (any Error).self) {
            try toolbox.interactionSteps(Array(holds.dropLast()) + [["do": "pinch", "view": "Card"]])
        }
    }

    @Test func aReplayedPinchMovesThePictureAndLeavesNoFingerOnIt() {
        let example = SampleDocuments.pinchZoom()
        let store = DocumentStore(package: DocumentPackage(document: example.document))
        let view = viewer(store)
        func on(_ node: NodeID, _ port: String) -> Bool {
            view.runtime.outputValue(PortRef(node: node, port: port))?.boolValue ?? false
        }
        // Stopped short of the lift: two fingers are down when the steps run out.
        view.replay([.down(Point2(x: 150, y: 400)), .down(Point2(x: 250, y: 400), finger: 2),
                     .move(to: Point2(x: 330, y: 400), seconds: 0.3, finger: 2), .look])
        var pinched = false, most = 0
        while view.isReplaying {
            view.advance(by: frame)
            pinched = pinched || on(example.pinch, "pinching")
            most = max(most, view.agentFingerPositions.count)
        }
        #expect(pinched && most == 2)
        // The replay lifts both itself, and the picture springs back.
        for _ in 0..<120 { view.advance(by: frame) }
        #expect(!on(example.pinch, "pinching") && !on(example.pan, "panning"))
        #expect(abs((view.runtime.resolved.find(example.photo)?.scale ?? 0) - 1) < 0.01)
        #expect(view.agentFingerPositions.isEmpty)
    }

    @Test func aHoverLeftByTheStepsEndsWithTheReplay() {
        let store = playground()
        let view = viewer(store)
        view.replay([.hover(Point2(x: 200, y: 200)), .wait(0.2)])
        for _ in 0..<8 { view.advance(by: frame) }
        #expect(output("hover", "hovering", in: view, store).boolValue)
        _ = play(view)
        for _ in 0..<10 { view.advance(by: frame) }
        #expect(!output("hover", "hovering", in: view, store).boolValue)
    }

    @Test func aReplayDoesNotStartUnderThePersonsFinger() {
        let store = playground()
        let view = viewer(store)
        view.mouseDown(with: mouse(.leftMouseDown, at: Point2(x: 200, y: 200), in: view))
        view.advance(by: frame)
        view.advance(by: frame)
        #expect(output("interaction", "down", in: view, store).boolValue)
        view.replay([.tap(Point2(x: 5, y: 5))])
        #expect(!view.isReplaying)
        view.advance(by: frame)
        #expect(output("interaction", "down", in: view, store).boolValue)
    }

    @Test func thePersonsTapAfterCancellingAReplayStillCounts() {
        let store = playground()
        let view = viewer(store)
        view.replay([.down(Point2(x: 200, y: 250)), .wait(2)])
        for _ in 0..<40 { view.advance(by: frame) }
        #expect(output("interaction", "down", in: view, store).boolValue)
        let point = Point2(x: 150, y: 150)
        view.mouseDown(with: mouse(.leftMouseDown, at: point, in: view))
        view.advance(by: frame)
        view.advance(by: frame)
        view.mouseUp(with: mouse(.leftMouseUp, at: point, in: view))
        for _ in 0..<5 { view.advance(by: frame) }
        #expect(output("counter", "value", in: view, store).numberValue == 1)
        #expect(!output("interaction", "down", in: view, store).boolValue)
    }

    @Test func aReplayedTapCountsOnceAndTwoCountTwice() {
        let store = playground()
        let view = viewer(store)
        // Steps that stop before the lift: the replay lifts the finger itself when it ends.
        view.replay([.tap(Point2(x: 200, y: 200))])
        _ = play(view)
        view.advance(by: frame)
        #expect(output("counter", "value", in: view, store).numberValue == 1)
        #expect(!output("interaction", "down", in: view, store).boolValue)
        // Each replay starts the prototype over, like the run it shows.
        view.replay([.tap(Point2(x: 200, y: 200)), .tap(Point2(x: 200, y: 200)), .wait(0.2)])
        _ = play(view)
        #expect(output("counter", "value", in: view, store).numberValue == 2)
    }

    @Test func theReplayEndsWhereTheHiddenRunDid() {
        // What the person is left looking at is what the assistant's last picture showed.
        let store = cardStore()
        let view = viewer(store)
        let steps: [ViewerSnapshot.Step] = [.tap(Point2(x: 200, y: 400)), .wait(1.5), .look]
        view.replay(steps)
        _ = play(view)
        for _ in 0..<60 { view.advance(by: frame) }
        let hidden = ViewerSnapshot.bitmaps(of: store.runtimeDocument, steps: steps).first
        let shown = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width), pixelsHigh: Int(view.bounds.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        view.layer?.render(in: NSGraphicsContext(bitmapImageRep: shown)!.cgContext)
        // The pixels, not the files: the hidden run's picture is sRGB, this one the device's.
        #expect(hidden.flatMap(pixels) == pixels(shown))
    }

    /// A picture's pixels as sRGB bytes, whatever space it is in.
    private func pixels(_ bitmap: NSBitmapImageRep) -> Data? {
        guard let image = bitmap.cgImage, let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()?.dataProvider?.data as Data?
    }

    @Test func theReplayIsInStepWithTheHiddenRunEvenMidAnimation() throws {
        // Stopped a fifth of a second into the card's spring, after a delay longer than is
        // shown: every value must be the one the assistant's picture was drawn from.
        let steps: [ViewerSnapshot.Step] = [
            .wait(4), .tap(Point2(x: 200, y: 400)), .wait(0.2), .look,
        ]
        let hidden = viewer(cardStore())
        hidden.advance(by: frame)
        for beat in ViewerSnapshot.beats(for: steps) {
            guard case let .frame(step) = beat else { continue }
            for event in step.events { hidden.runtime.send(event) }
            hidden.advance(by: frame)
        }
        let shown = viewer(cardStore())
        shown.replay(steps)
        // An uneven display: the prototype's own time must not care.
        var odd = false
        while shown.isReplaying {
            shown.advance(by: odd ? 1.0 / 50 : 1.0 / 144)
            odd.toggle()
        }
        func card(_ view: ViewerView) -> ResolvedLayer? { view.runtime.resolved.children.first { $0.name == "Card" } }
        let height = try #require(card(shown)?.size.height)
        #expect(height > SampleDocuments.Card.collapsedSize.height && height < SampleDocuments.Card.expandedSize.height)
        #expect(height == card(hidden)?.size.height)
        #expect(card(shown)?.position == card(hidden)?.position)
    }

    @Test func aDoubleTapIsADoubleTapInTheReplayToo() {
        let store = playground()
        _ = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_patch", "kind": "counter", "ref": "doubles", "name": "Doubles"],
            ["op": "connect", "from": "Interaction", "output": "doubleTap", "to": "doubles", "input": "increase"],
        ]])
        let view = viewer(store)
        // Two taps a finger's travel apart: the travel must not come between them.
        view.replay([.tap(Point2(x: 120, y: 120)), .tap(Point2(x: 280, y: 280)), .wait(0.2), .look])
        _ = play(view)
        let doubles = store.document.graph.patches.first { $0.name == "Doubles" }!
        #expect(view.runtime.outputValue(PortRef(node: doubles.id, port: "value"))?.numberValue == 1)
    }

    @Test func aVeryLongRunIsNotReplayedForMinutes() {
        let view = viewer(DocumentStore())
        view.replay(Array(repeating: ViewerSnapshot.Step.tap(Point2(x: 10, y: 10)), count: 1500))
        #expect(Double(play(view)) * frame <= 61)
        // Nor is a list of a great many steps laid out whole.
        let many = Array(repeating: ViewerSnapshot.Step.tap(Point2(x: 10, y: 10)), count: 300_000)
        #expect(ViewerSnapshot.beats(for: many, paced: true).count <= ViewerSnapshot.longestPacedRun + 1)
        for _ in 0..<40 { view.advance(by: frame) }
        #expect(view.agentFingerPositions.isEmpty && !view.showsAgentBadge)
    }

    @Test func aReplayRunsTheDocumentAsItIsNow() throws {
        let store = playground()
        let view = viewer(store)
        // An edit the Viewer has not been handed yet, as when one tool call follows another at once.
        _ = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "set_properties", "view": "Button", "properties": ["y": 600]],
        ]])
        view.replay([.wait(0.1)])
        _ = play(view)
        #expect(view.runtime.resolved.children.first { $0.name == "Button" }?.position.y == 600)
    }

    @Test func desktopButtonsMoveTogetherShareForceAndReleaseWithoutTouching() throws {
        let mouse = PatchNode(kind: "origamiMouse"), touches = PatchNode(kind: "origamiTouches")
        let document = PaperModel.Document(graph: Graph(nodes: [mouse, touches]))
        let store = DocumentStore(package: .init(document: document))
        let parsed = try AssistantToolbox(store: store).interactionSteps([
            ["do": "mouseButtons", "buttons": ["middle", "right", "left"], "at": ["x": 20, "y": 10]],
            ["do": "mouseForce", "value": 2.5],
            ["do": "mouseMove", "view": "screen", "seconds": 2 * frame], ["do": "look"],
            ["do": "mouseButtons", "buttons": ["right", "middle"], "at": ["x": 40, "y": 50]], ["do": "look"],
            ["do": "mouseButtons", "buttons": ["middle"], "view": "screen"], ["do": "look"],
            ["do": "mouseButtons", "buttons": [], "at": ["x": 20, "y": 10]], ["do": "look"],
            ["do": "mouseButtons", "buttons": ["left"], "view": "screen"],
        ])
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        let center = Point2(x: runtime.resolved.size.width / 2, y: runtime.resolved.size.height / 2)
        var playback = ViewerSnapshot.Playback(steps: parsed.steps, limit: 1)
        var samples: [[String]] = [], positions: [Value?] = [], pressures: [[Value?]] = []
        var firstButtons: [[String]] = []
        var inputs: [[InputEvent]] = []
        while let beat = playback.next(in: runtime.resolved) {
            switch beat {
            case let .frame(input):
                inputs.append(input.events)
                #expect(input.fingers.isEmpty)
                for event in input.events { runtime.send(event) }
                runtime.tick(dt: frame)
                if inputs.count == 3 {
                    #expect(input.resting == Point2(x: 10 + center.x / 2, y: 5 + center.y / 2))
                }
            case .look:
                guard case let .array(entries)? = runtime.outputValue(.init(node: touches.id, port: "touches")) else {
                    Issue.record("Missing desktop touches")
                    return
                }
                let rows = entries.compactMap { entry -> [String: Value]? in
                    guard case let .object(fields) = entry else { return nil }
                    return fields
                }
                samples.append(rows.compactMap { $0["button"]?.textValue })
                pressures.append(rows.map { $0["force"] })
                firstButtons.append(["left", "right", "middle"].filter {
                    runtime.outputValue(.init(node: mouse.id, port: $0)) == .bool(true)
                })
                positions.append(runtime.outputValue(.init(node: mouse.id, port: "position")))
            }
        }
        #expect(samples == [["Left", "Right", "Middle"], ["Right", "Middle"], ["Middle"], [], ["Left"]])
        #expect(firstButtons == [["left"], ["right"], ["middle"], [], ["left"]])
        let force: Value = .number(2.5)
        #expect(pressures == [[force, force, force], [force, force], [force], [], [nil]])
        #expect(positions == [.point(.zero), .point(Point2(x: 40, y: 50) - center), .point(.zero),
                              .point(Point2(x: 20, y: 10) - center), .point(.zero)])
        #expect(timeline(ViewerSnapshot.beats(for: playback.resolved, paced: true)) == inputs)
    }

    @Test func locatedWheelReachesMouseForOneFrameAndPansOnlyTheMapUnderIt() throws {
        let store = DocumentStore()
        let map = store.addPatch(OrigamiMapView.kind)
        let mouse = store.addPatch("origamiMouse")
        let parsed = try AssistantToolbox(store: store).interactionSteps([
            ["do": "scrollWheel", "view": "Map View", "dx": -3.5, "dy": 12], ["do": "look"],
            ["do": "wait", "seconds": frame], ["do": "look"],
            ["do": "scrollWheel", "at": ["x": -10, "y": -10], "dx": 0, "dy": -4],
        ])
        let runtime = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        func center() -> Value? { runtime.outputValue(.init(node: map, port: "visibleCenter")) }
        let prior = try #require(center())
        var playback = ViewerSnapshot.Playback(steps: parsed.steps, limit: 1)
        var centers: [Value] = [], velocities: [Value?] = []
        while let beat = playback.next(in: runtime.resolved) {
            switch beat {
            case let .frame(input):
                for event in input.events { runtime.send(event) }
                runtime.tick(dt: frame)
            case .look:
                centers.append(try #require(center()))
                velocities.append(runtime.outputValue(.init(node: mouse, port: "scrollVelocity")))
            }
        }
        let moved = try #require(centers.first)
        #expect(moved.pointValue.x > prior.pointValue.x)
        #expect(centers == [moved, moved, moved])
        #expect(velocities == [.point(Point2(x: -3.5, y: 12)), .point(.zero), .point(Point2(x: 0, y: -4))])
        #expect(events(ViewerSnapshot.beats(for: playback.resolved)).contains(.scrollWheel(dx: 0, dy: -4, at: Point2(x: -10, y: -10))))

        let layer = try #require(store.document.screen.children.first { $0.name == "Map View" })
        store.setProperty(.enabled, of: layer.id, to: .bool(false))
        runtime.update(document: store.runtimeDocument)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        let disabled = try #require(center())
        var replay = ViewerSnapshot.Playback(steps: parsed.steps, limit: 1)
        while let beat = replay.next(in: runtime.resolved) {
            guard case let .frame(input) = beat else { break }
            for event in input.events { runtime.send(event) }
            runtime.tick(dt: frame)
        }
        #expect(center() == disabled)
        #expect(runtime.outputValue(.init(node: mouse, port: "scrollVelocity")) == .point(Point2(x: -3.5, y: 12)))
    }

    @Test func rawLeftButtonHoversButDoesNotTapOrStartAFinger() {
        let store = playground()
        let view = viewer(store)
        defer { view.stop() }
        let steps: [[String: Any]] = [
            ["do": "mouseButtons", "buttons": ["left"], "view": "Button"],
            ["do": "mouseButtons", "buttons": [], "view": "Button"],
        ]
        let result = AssistantToolbox(store: store).call("interact_prototype", input: ["steps": steps])
        #expect(!result.isError)
        for _ in 0..<2 {
            view.advance(by: frame)
            #expect(output("hover", "hovering", in: view, store).boolValue)
            #expect(!output("interaction", "down", in: view, store).boolValue)
            #expect(!output("interaction", "tap", in: view, store).pulseValue)
        }
        view.cancelReplay()
        view.advance(by: frame)
        #expect(!output("hover", "hovering", in: view, store).boolValue)
    }

    @Test func replayClearsDesktopInputAndDoesNotTakeOverHeldButtons() {
        let mouse = PatchNode(kind: "origamiMouse"), touches = PatchNode(kind: "origamiTouches")
        let store = DocumentStore(package: .init(document: .init(graph: .init(nodes: [mouse, touches]))))
        let view = viewer(store)
        defer { view.stop() }
        let steps: [ViewerSnapshot.Step] = [.mouseButtons([.left, .middle], at: .zero), .mouseForce(3), .look]
        func value(_ port: String) -> Value? { view.runtime.outputValue(.init(node: mouse.id, port: port)) }
        for cancel in [true, false] {
            view.replay(steps)
            view.advance(by: frame)
            view.advance(by: frame)
            #expect(value("left") == .bool(true))
            if cancel { view.cancelReplay() } else { _ = play(view) }
            view.advance(by: frame)
            #expect(!view.isReplaying && value("position") == .point(.zero))
            #expect(view.runtime.outputValue(.init(node: touches.id, port: "touches")) == .array([]))
        }
        view.pressedMouseButtons = { 2 }
        view.rightMouseDown(with: event(.rightMouseDown, 20, 30))
        view.advance(by: frame)
        view.replay(steps)
        #expect(!view.isReplaying && value("right") == .bool(true))
        view.rightMouseUp(with: event(.rightMouseUp, 20, 30))
        view.receiveMirrored(.mouseButtons(.middle, .zero), onScreenOf: view.bounds.size)
        view.advance(by: frame)
        view.replay(steps)
        #expect(!view.isReplaying && value("middle") == .bool(true))
        view.receiveMirrored(.mouseButtons([], .zero), onScreenOf: view.bounds.size)
    }

    @Test func desktopStepsRejectBadValuesBeforeReplayOrRecording() {
        let store = cardStore()
        let toolbox = AssistantToolbox(store: store)
        let held: [String: Any] = ["do": "mouseButtons", "buttons": ["left"], "view": "Card"]
        let force: [String: Any] = ["do": "mouseForce", "value": 1]
        let invalid: [[[String: Any]]] = [
            [force], [held, ["do": "mouseButtons", "buttons": [], "view": "Card"], force],
            [["do": "mouseButtons", "buttons": ["right", "right"], "view": "Card"]],
            [["do": "mouseButtons", "buttons": ["other"], "view": "Card"]],
            [["do": "mouseButtons", "buttons": ["left"], "at": ["x": Double.nan, "y": 5]]],
            [["do": "mouseMove", "view": "Card"]], [held, ["do": "mouseMove", "view": "Card", "seconds": -1]],
            [held, ["do": "mouseForce", "value": 11]], [held, ["do": "mouseForce", "value": true]],
            [["do": "scrollWheel", "dx": 0, "dy": 2]],
            [["do": "scrollWheel", "view": "Card", "dx": "3", "dy": 1]],
            [["do": "scrollWheel", "view": "Card", "dx": 0, "dy": Double.infinity]],
        ]
        for steps in invalid {
            #expect(toolbox.call("interact_prototype", input: ["steps": steps]).isError)
            #expect(throws: (any Error).self) { try AssistantRecording(store: store, input: ["steps": steps]) }
        }
        #expect(throws: (any Error).self) { try AssistantRecording(store: store, input: ["live": true, "steps": [held]]) }
    }

    @Test func prototypeKeysTakeSeparateFramesAndDoNotReplaceTextCommands() throws {
        let steps = try AssistantToolbox(store: DocumentStore()).interactionSteps([
            ["do": "keyDown", "key": " "], ["do": "keyUp", "key": " "],
            ["do": "keyDown", "key": "return"], ["do": "keyUp", "key": "return"],
            ["do": "press", "key": "return"], ["do": "press", "key": "delete"],
        ])
        let runtime = Runtime(document: PaperModel.Document())
        var playback = ViewerSnapshot.Playback(steps: steps.steps, limit: 1)
        var inputs: [[InputEvent]] = []
        while let beat = playback.next(in: runtime.resolved) {
            if case let .frame(frame) = beat { inputs.append(frame.events) }
        }
        #expect(inputs.filter { !$0.isEmpty } == [
            [.keyDown(" ")], [.keyUp(" ")], [.keyDown("return")], [.keyUp("return")], [.submit], [.deleteBackward],
        ])
        #expect(timeline(ViewerSnapshot.beats(for: playback.resolved, paced: true)) == inputs)
    }

    @Test func overlappingKeyboardHoldsKeepExactSpellingsUntilCancellationOrEnd() throws {
        let native = PatchNode(kind: "keyboard", inputs: ["key": .text("a")])
        let raw = ["A", "a", " ", "é", "e\u{301}"].map { PatchNode(kind: "origamiKeyboard", inputs: ["key": .text($0)]) }
        let document = PaperModel.Document(graph: Graph(nodes: [native] + raw))
        let store = DocumentStore(package: DocumentPackage(document: document))
        let view = viewer(store)
        let parsed = try AssistantToolbox(store: store).interactionSteps([
            ["do": "keyDown", "key": "A"], ["do": "keyDown", "key": "a"], ["do": "keyUp", "key": "A"],
            ["do": "keyDown", "key": " "], ["do": "keyDown", "key": "é"],
            ["do": "keyDown", "key": "e\u{301}"], ["do": "keyUp", "key": "é"],
        ])
        var playback = ViewerSnapshot.Playback(steps: parsed.steps, limit: 1)
        while playback.next(in: view.runtime.resolved) != nil {}
        func down() -> [Value?] {
            ([native] + raw).map { view.runtime.outputValue(.init(node: $0.id, port: "down")) }
        }
        for cancel in [true, false] {
            view.replay(playback.resolved)
            view.advance(by: frame)
            #expect(down() == [.bool(true), .bool(true), .bool(false), .bool(false), .bool(false), .bool(false)])
            #expect(view.runtime.outputValue(.init(node: native.id, port: "pressed")) == .pulse(true))
            for _ in 0..<5 { view.advance(by: frame) }
            #expect(down() == [.bool(true), .bool(false), .bool(true), .bool(true), .bool(true), .bool(true)])
            view.advance(by: frame)
            #expect(down() == [.bool(true), .bool(false), .bool(true), .bool(true), .bool(false), .bool(true)])
            if cancel { view.cancelReplay() } else { _ = play(view) }
            view.advance(by: frame)
            #expect(!view.isReplaying)
            #expect(down().allSatisfy { $0 == .bool(false) })
        }
    }

    @Test func replayNeverRestartsUnderAHeldKey() throws {
        let keyboard = PatchNode(kind: "keyboard", inputs: ["key": .text("a")])
        let view = viewer(DocumentStore(package: .init(document: .init(graph: .init(nodes: [keyboard])))))
        defer { view.stop() }
        let size = view.bounds.size
        func checkHeld() {
            view.advance(by: frame)
            view.replay([.keyDown("b"), .look])
            #expect(!view.isReplaying)
            #expect(view.runtime.outputValue(.init(node: keyboard.id, port: "down")) == .bool(true))
        }
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        }
        view.keyDown(with: try event(.keyDown))
        checkHeld()
        view.keyUp(with: try event(.keyUp))
        view.receiveMirrored(.keyDown("a"), onScreenOf: size)
        checkHeld()
        view.receiveMirrored(.keyUp("a"), onScreenOf: size)
        view.receivePhone(.keyDown("a"), onScreenOf: size)
        checkHeld()
        view.receivePhone(.keyUp("a"), onScreenOf: size)
        view.replay([.keyDown("b"), .look])
        #expect(view.isReplaying)
    }

    @Test func keyboardStepsRejectInvalidKeysAndUnmatchedReleases() {
        let toolbox = AssistantToolbox(store: DocumentStore())
        let down = ["do": "keyDown", "key": "é"]
        let up = ["do": "keyUp", "key": "é"]
        let invalid: [[[String: Any]]] = [
            [["do": "keyDown"]], [["do": "keyDown", "key": ""]], [["do": "keyDown", "key": 1]],
            [["do": "keyDown", "key": String(repeating: "é", count: 33)]],
            [up], [down, up, up], [down, ["do": "keyUp", "key": "e\u{301}"]],
            [down, ["do": "keyUp", "key": "É"]], [["do": "press", "key": "a"]],
        ]
        for steps in invalid {
            #expect(throws: (any Error).self) { try toolbox.interactionSteps(steps) }
        }
    }

    @Test func typingIsReplayedIntoTheField() {
        let store = playground()
        let view = viewer(store)
        view.replay([.tap(Point2(x: 150, y: 420)), .type("ada"), .deleteBackward, .wait(0.2), .look])
        _ = play(view)
        #expect(view.runtime.resolved.children.first { $0.name == "Field" }?.value(.text).textValue == "ad")
    }

    @Test func aSmallerViewerPutsTheFingerWhereTheScreenPointIs() {
        let store = playground()
        let screen = store.document.screen.value(.size).sizeValue
        let view = ViewerView(store: store, sendsRequests: false)
        view.fillsWindow = true
        view.frame = NSRect(x: 0, y: 0, width: screen.width / 2, height: screen.height / 2)
        view.layoutSubtreeIfNeeded()
        view.replay([.down(Point2(x: 200, y: 200)), .wait(0.5)])
        for _ in 0..<30 { view.advance(by: frame) }
        #expect(view.agentFingerPositions == [CGPoint(x: 100, y: screen.height / 2 - 100)])
        #expect(output("interaction", "down", in: view, store).boolValue)
    }

    @Test func restartingEndsTheReplay() {
        let store = playground()
        let view = viewer(store)
        view.replay([.down(Point2(x: 200, y: 200)), .wait(2)])
        for _ in 0..<40 { view.advance(by: frame) }
        store.restartPrototype()
        view.update(document: store.runtimeDocument, restartToken: store.restartToken)
        view.advance(by: frame)
        #expect(!view.isReplaying && view.agentFingerPositions.isEmpty && !view.showsAgentBadge)
        #expect(!output("interaction", "down", in: view, store).boolValue)
    }

    @Test func turningTheSettingOffShowsNothing() {
        let store = cardStore()
        var replayed = 0
        store.onReplay = { _, _ in replayed += 1 }
        UserDefaults.standard.set(false, forKey: ViewerView.showsAssistantTouchesKey)
        defer { UserDefaults.standard.removeObject(forKey: ViewerView.showsAssistantTouchesKey) }
        store.replayInViewer([.tap(.zero)])
        store.replayInViewer([.mouseButtons(.left, at: .zero)])
        #expect(replayed == 0)
        UserDefaults.standard.removeObject(forKey: ViewerView.showsAssistantTouchesKey)
        store.replayInViewer([.tap(.zero)])
        #expect(replayed == 1)
    }
}
