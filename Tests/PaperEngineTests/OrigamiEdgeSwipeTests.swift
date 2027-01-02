import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// An imported ios.Screen Push dragged back from the left edge by its own ios.EdgeSwipe.
/// The trajectories are Origami's, captured on a 375-point device at 60 frames a second
/// (Navigation_Transition): frame 0 here is the frame the finger comes down.
@Suite struct OrigamiEdgeSwipeTests {
    let frame = 1.0 / 60.0
    let size = Size2(width: 375, height: 667)

    struct Screens {
        var runtime: Runtime
        var home: LayerID
        var detail: LayerID
        var go: NodeID
        /// A Tap on a button at Detail's left edge.
        var edgeTap: NodeID
        var homeTouch: NodeID
    }

    /// Home with an Open button whose tap presents Detail as an imported Push; the P key
    /// presents it again and the B key goes back. Detail's content is its own layer, as
    /// the importer makes it, so it slides inside the screen, and holds a button at its
    /// left edge.
    func screens(edgeSwipe: Bool = true, startsPresented: Bool = false, style: Navigation.Style = .push) -> Screens {
        let open = Layer(name: "Open", kind: .view, properties: [
            .position: .point(Point2(x: 87.5, y: 243.5)), .size: .size(Size2(width: 200, height: 60)),
        ])
        let edgeButton = Layer(name: "Edge Button", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 500)), .size: .size(Size2(width: 60, height: 60)),
        ])
        var content = Layer(name: "Sublayer Placeholder", kind: .view, properties: [
            .position: .point(.zero), .size: .size(size),
        ])
        content.screenContent = true
        content.children = [edgeButton]
        var home = Layer.newPage(name: "Home")
        home.children = [open]
        var detail = Layer.newPage(name: "Detail")
        detail.origamiTransform = true
        detail.children = [content]
        if startsPresented { detail.startsPresented = true }
        let tapOpen = PatchNode(kind: PatchKind.tap, layerID: open.id)
        let tapEdge = PatchNode(kind: PatchKind.tap, layerID: edgeButton.id)
        let presentKey = PatchNode(kind: "keyboard", inputs: ["key": .text("p")])
        let backKey = PatchNode(kind: "keyboard", inputs: ["key": .text("b")])
        let inputs: [String: Value] = [
            "style": .text(style.rawValue), "origamiTiming": .bool(true), "edgeSwipe": .bool(edgeSwipe),
        ]
        let go = PatchNode(kind: PatchKind.navigate, inputs: inputs, layerID: detail.id)
        let again = PatchNode(kind: PatchKind.navigate, inputs: inputs, layerID: detail.id)
        let back = PatchNode(kind: PatchKind.navigateBack)
        let homeTouch = PatchNode.interaction(on: home.id)
        var graph = Graph(nodes: [tapOpen, tapEdge, presentKey, backKey, go, again, back, homeTouch])
        graph.connect(from: PortRef(node: tapOpen.id, port: "tapped"), to: PortRef(node: go.id, port: "go"))
        graph.connect(from: PortRef(node: presentKey.id, port: "pressed"), to: PortRef(node: again.id, port: "go"))
        graph.connect(from: PortRef(node: backKey.id, port: "pressed"), to: PortRef(node: back.id, port: "go"))
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(size)], children: [home, detail])
        let runtime = Runtime(document: Document(screen: screen, graph: graph))
        runtime.tick(dt: frame)
        return Screens(runtime: runtime, home: home.id, detail: detail.id, go: go.id,
                       edgeTap: tapEdge.id, homeTouch: homeTouch.id)
    }

    func press(_ runtime: Runtime, _ key: String) {
        runtime.send(.keyDown(key))
        runtime.tick(dt: frame)
        runtime.send(.keyUp(key))
    }

    /// Detail presented by a tap in the middle of Home, and at rest.
    func presented(edgeSwipe: Bool = true) -> Screens {
        let made = screens(edgeSwipe: edgeSwipe)
        tap(made.runtime, 187.5, 273.5)
        rest(made.runtime)
        for _ in 0..<4 { made.runtime.tick(dt: frame) }
        #expect(made.runtime.navigation.current == made.detail)
        return made
    }

    func tap(_ runtime: Runtime, _ x: Double, _ y: Double) {
        runtime.send(.touchBegan(id: 0, Point2(x: x, y: y)))
        runtime.tick(dt: frame)
        runtime.send(.touchEnded(id: 0, Point2(x: x, y: y)))
        runtime.tick(dt: frame)
    }

    func rest(_ runtime: Runtime) {
        var frames = 0
        while runtime.needsAnotherFrame, frames < 600 {
            runtime.tick(dt: frame)
            frames += 1
        }
    }

    struct Sample {
        var progress: Double
        var presented: Bool
        var xOffset: Double
        /// Where Detail's content is, nil while Detail is not drawn.
        var contentX: Double?
    }

    func sample(_ made: Screens) -> Sample {
        let runtime = made.runtime
        func out(_ port: String) -> Value { runtime.outputValue(PortRef(node: made.go, port: port)) ?? .number(.nan) }
        let page = runtime.resolved.children.first { $0.id == made.detail }
        return Sample(progress: out("progress").numberValue, presented: out("showing").boolValue,
                      xOffset: out("xOffset").numberValue,
                      contentX: page?.children.first(where: \.isScreenContent)?.origin.x)
    }

    /// Down at `xs[0]`, one move a frame through the rest, up where the last move was on
    /// the frame after it, then `after` still frames: one sample a frame from the down.
    func swipe(_ made: Screens, _ xs: [Double], after: Int, y: Double = 335) -> [Sample] {
        let runtime = made.runtime
        var samples: [Sample] = []
        runtime.send(.touchBegan(id: 1, Point2(x: xs[0], y: y)))
        runtime.tick(dt: frame)
        samples.append(sample(made))
        for x in xs.dropFirst() {
            runtime.send(.touchChanged(id: 1, Point2(x: x, y: y)))
            runtime.tick(dt: frame)
            samples.append(sample(made))
        }
        runtime.send(.touchEnded(id: 1, Point2(x: xs[xs.count - 1], y: y)))
        runtime.tick(dt: frame)
        samples.append(sample(made))
        for _ in 0..<after {
            runtime.tick(dt: frame)
            samples.append(sample(made))
        }
        return samples
    }

    func expectTrajectory(_ samples: [Sample], progress: [Double], presented: String, contentX: [Double?]) {
        #expect(samples.count == progress.count)
        for (index, sample) in samples.enumerated() where index < progress.count {
            #expect(abs(sample.progress - progress[index]) < 1e-9, "Progress, frame \(index)")
            #expect(abs(sample.xOffset - -0.3 * (375 * progress[index])) < 1e-7, "X Offset, frame \(index)")
            let on = presented[presented.index(presented.startIndex, offsetBy: index)] == "T"
            #expect(sample.presented == on, "Presented, frame \(index)")
            if let x = contentX[index] {
                #expect(sample.contentX.map { abs($0 - x) < 1e-4 } == true, "content, frame \(index)")
            } else {
                #expect(sample.contentX == nil, "drawn, frame \(index)")
            }
        }
    }

    // MARK: Origami's trajectories

    /// edge59: the first move only starts the swipe, the second moves the screen, and
    /// past half way it glides off at 0.6 of the gap a frame. Presented turns off the
    /// frame after the finger lifts, and the screen is gone once Progress is under 0.001
    /// while Progress itself keeps shrinking.
    @Test func aDragPastHalfWayGlidesOffAndPresentedTurnsOffAFrameLate() {
        let made = presented()
        let samples = swipe(made, [6, 10, 18, 30, 45, 69, 92, 120, 149, 171, 189, 205, 222], after: 15)
        expectTrajectory(samples, progress: [
            1.0, 1.0, 0.9786666666666667, 0.9466666666666667, 0.9066666666666666, 0.8426666666666667,
            0.7813333333333333, 0.7066666666666667, 0.6293333333333333, 0.5706666666666667, 0.5226666666666666,
            0.48, 0.43466666666666665, 0.30489650760908793, 0.18293790456545275, 0.10976274273927174,
            0.06585764564356304, 0.03951458738613792, 0.02370875243168272, 0.014225251459009693,
            0.008535150875405786, 0.005121090525243441, 0.0030726543151460345, 0.0018435925890876205,
            0.001106155553452633, 0.0006636933320716404, 0.0003982159992430449, 0.00023892959954582694,
            0.00014335775972752648,
        ], presented: "TTTTTTTTTTTTTTFFFFFFFFFFFFFFF", contentX: [
            0, 0, 8, 20, 35, 59, 82, 110, 139, 161, 179, 195, 212, 260.66382, 306.39828, 333.83896, 350.30338,
            360.18204, 366.10922, 369.66553, 371.79932, 373.07959, 373.84775, 374.30865, 374.58521,
            nil, nil, nil, nil,
        ])
        rest(made.runtime)
        #expect(made.runtime.navigation.current == made.home)
        #expect(sample(made).progress == 0)
        #expect(sample(made).contentX == nil)
    }

    /// flick59: let go at a fifth of the way, but moving 20 points a frame: twelve frames
    /// of that movement carry it past half way, so it goes.
    @Test func aFlickShortOfHalfWayStillGoes() {
        let made = presented()
        let samples = swipe(made, [4, 6, 13, 24, 38, 58, 78], after: 16)
        expectTrajectory(samples, progress: [
            1.0, 1.0, 0.9813333333333333, 0.952, 0.9146666666666666, 0.8613333333333333, 0.808, 0.523510272,
            0.31410616319999995, 0.18846369791999995, 0.11307821875200004, 0.06784693125120005,
            0.04070815875072003, 0.02442489525043205, 0.01465493715025923, 0.008792962290155628,
            0.005275777374093347, 0.003165466424456099, 0.0018992798546737504, 0.00113956791280422,
            0.0006837407476825016, 0.0004102444486094707, 0.0002461466691656824, 0.00014768800149947008,
        ], presented: "TTTTTTTTFFFFFFFFFFFFFFFF", contentX: [
            0, 0, 7, 18, 32, 52, 72, 178.68365, 257.21017, 304.32611, 332.59567, 349.5574, 359.73444,
            365.84067, 369.50439, 371.70264, 373.02158, 373.81296, 374.28778, 374.57266, nil, nil, nil, nil,
        ])
        rest(made.runtime)
        #expect(made.runtime.navigation.current == made.home)
    }

    /// cancel59: held still a fifth of the way across and let go, it lands home at once:
    /// the Smooth Value has no Falling Hysteresis. Progress then follows the drag (at 1)
    /// until the next Present or Dismiss.
    @Test func aHeldDragLetGoShortOfHalfWaySnapsHome() {
        let made = presented()
        let samples = swipe(made, [12, 15, 24, 39, 64, 73, 78, 80, 80, 80, 80, 80], after: 2)
        expectTrajectory(samples, progress: [
            1.0, 1.0, 0.976, 0.936, 0.8693333333333333, 0.8453333333333334, 0.832, 0.8266666666666667,
            0.8266666666666667, 0.8266666666666667, 0.8266666666666667, 0.8266666666666667, 1.0, 1.0, 1.0,
        ], presented: "TTTTTTTTTTTTTTT", contentX: [0, 0, 9, 24, 49, 58, 63, 65, 65, 65, 65, 65, 0, 0, 0])
        #expect(samples[5].contentX == 58)
        rest(made.runtime)
        #expect(made.runtime.navigation.current == made.detail)
        // Dismissed by Dragging stays on: the edge shadow reads as leaving, fully shown.
        #expect(made.runtime.navigation.importedPush(of: made.detail).map { $0.progress == 1 && !$0.presenting } == true)
    }

    /// reverse59: out past 70% and back, let go while moving left: it snaps home.
    @Test func aDragTurnedBackSnapsHome() {
        let made = presented()
        let samples = swipe(made, [6, 8, 51, 103, 167, 203, 248, 267, 242, 208, 184], after: 2)
        expectTrajectory(samples, progress: [
            1.0, 1.0, 0.8853333333333333, 0.7466666666666667, 0.576, 0.48, 0.36, 0.30933333333333335, 0.376,
            0.4666666666666667, 0.5306666666666666, 1.0, 1.0, 1.0,
        ], presented: "TTTTTTTTTTTTTT", contentX: [0, 0, 43, 95, 159, 195, 240, 259, 234, 200, 176, 0, 0, 0])
        #expect(made.runtime.navigation.current == made.detail)
    }

    // MARK: When a swipe starts

    /// Swiping needs a frame nearer the edge than 30 points followed by a move right of
    /// more than 0.2 points; the first of those moves is not the screen's.
    @Test func aSwipeStartsOnlyFromAFrameInsideTheEdgeZone() {
        let outside = presented()
        let still = swipe(outside, [30, 60, 120, 200, 280], after: 1)
        #expect(still.allSatisfy { $0.progress == 1 && $0.presented })
        #expect(outside.runtime.navigation.current == outside.detail)

        let slow = presented()
        // 0.2 points is not a move; the next one is, from a frame still in the zone.
        let samples = swipe(slow, [10, 10.2, 29.9, 60], after: 0)
        #expect(samples.map(\.progress)[0...2] == [1, 1, 1])
        #expect(abs(samples[3].progress - (1 - 30.1 / 375)) < 1e-12)
    }

    @Test func edgeSwipeOffKeepsTheScreen() {
        let made = presented(edgeSwipe: false)
        let samples = swipe(made, [6, 10, 100, 250, 300], after: 3)
        #expect(samples.allSatisfy { $0.progress == 1 && $0.presented && $0.contentX == 0 })
        #expect(made.runtime.navigation.current == made.detail)
    }

    /// The Interaction the swipe needs is enabled by Present: a screen presented from the
    /// start has none until a Present.
    @Test func aScreenPresentedAtTheStartCannotBeSwipedUntilPresented() {
        let made = screens(startsPresented: true)
        #expect(made.runtime.navigation.current == made.detail)
        let samples = swipe(made, [6, 10, 100, 250, 300], after: 3)
        #expect(samples.allSatisfy { $0.progress == 1 && $0.presented })
        #expect(made.runtime.navigation.current == made.detail)
    }

    /// A view under the finger at the edge still gets it: the edge swipe takes nothing,
    /// and Tango's own swipe (`canSwipeBack`) leaves imported screens to theirs.
    @Test func theSwipeDoesNotTakeTheTouch() {
        let made = presented()
        #expect(!made.runtime.navigation.canSwipeBack)
        let runtime = made.runtime
        runtime.send(.touchBegan(id: 1, Point2(x: 6, y: 530)))
        runtime.tick(dt: frame)
        runtime.send(.touchEnded(id: 1, Point2(x: 6, y: 530)))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(PortRef(node: made.edgeTap, port: "tapped"))?.pulseValue == true)
        #expect(runtime.navigation.current == made.detail)
        #expect(sample(made).progress == 1)
    }

    @Test func presentedContentBlocksTheHomeInteractionEvenWithEdgeSwipeOff() {
        for enabled in [false, true] {
            let made = presented(edgeSwipe: enabled)
            let runtime = made.runtime
            let down = PortRef(node: made.homeTouch, port: "down")
            runtime.send(.touchBegan(id: 1, Point2(x: 12, y: 335)))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(down)?.boolValue == false)
            runtime.send(.touchEnded(id: 1, Point2(x: 12, y: 335)))
            runtime.tick(dt: frame)
            press(runtime, "b")
            rest(runtime)
            runtime.send(.touchBegan(id: 2, Point2(x: 12, y: 335)))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(down)?.boolValue == true)
        }
    }

    @Test func presentingAnInitiallyVisibleScreenEnablesItsContentWithoutMakingModalsSwipeable() {
        for style in [Navigation.Style.push, .modal] {
            let made = screens(startsPresented: true, style: style)
            let runtime = made.runtime
            let down = PortRef(node: made.homeTouch, port: "down")
            runtime.send(.touchBegan(id: 1, Point2(x: 12, y: 335)))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(down) == .bool(true))
            runtime.send(.touchEnded(id: 1, Point2(x: 12, y: 335)))
            runtime.tick(dt: frame)
            press(runtime, "p")
            runtime.send(.touchBegan(id: 2, Point2(x: 12, y: 335)))
            runtime.tick(dt: frame)
            #expect(runtime.outputValue(down) == .bool(false))
            for x in [20.0, 200, 320] {
                runtime.send(.touchChanged(id: 2, Point2(x: x, y: 335)))
                runtime.tick(dt: frame)
            }
            #expect((sample(made).progress < 1) == (style == .push))
        }
    }

    @Test func aPresentedModalBlocksTouchesBehindItButNotItsOwnButton() {
        let made = screens(style: .modal)
        let runtime = made.runtime
        tap(runtime, 187.5, 273.5)
        rest(runtime)
        #expect(runtime.navigation.current == made.detail)
        runtime.send(.touchBegan(id: 1, Point2(x: 12, y: 335)))
        runtime.tick(dt: frame)
        #expect(runtime.outputValue(.init(node: made.homeTouch, port: "down")) == .bool(false))
        runtime.send(.touchEnded(id: 1, Point2(x: 12, y: 335)))
        runtime.tick(dt: frame)
        tap(runtime, 6, 530)
        #expect(runtime.outputValue(.init(node: made.edgeTap, port: "tapped")) == .pulse(true))
    }

    // MARK: Interruptions

    /// Navigate Back mid-drag: Presented and the Interaction turn off, the drag ends,
    /// and Progress follows the Push spring again from where it rests.
    @Test func dismissMidDragHandsProgressBackToThePushSpring() {
        let made = presented()
        let runtime = made.runtime
        runtime.send(.touchBegan(id: 1, Point2(x: 6, y: 335)))
        runtime.tick(dt: frame)
        for x in [10.0, 60, 120] {
            runtime.send(.touchChanged(id: 1, Point2(x: x, y: 335)))
            runtime.tick(dt: frame)
        }
        #expect(runtime.navigation.isDraggingBack(made.detail))
        #expect(abs(sample(made).progress - (1 - 110.0 / 375)) < 1e-12)
        press(runtime, "b")
        let after = sample(made)
        #expect(!after.presented)
        #expect(!runtime.navigation.isDraggingBack(made.detail))
        // The Push spring leaves from rest at 1, one step in.
        #expect(after.progress < 1 && after.progress > 0.9)
        // Still held, the finger moves the screen no more.
        runtime.send(.touchChanged(id: 1, Point2(x: 200, y: 335)))
        runtime.tick(dt: frame)
        #expect(sample(made).progress < after.progress)
        runtime.send(.touchEnded(id: 1, Point2(x: 200, y: 335)))
        rest(runtime)
        #expect(runtime.navigation.current == made.home)
        #expect(sample(made).progress == 0)
    }

    /// Present after a swipe let go short of half way turns Dismissed by Dragging off:
    /// the Push spring's Progress (at rest, 1) is back, and the shadow no longer reads as
    /// leaving.
    @Test func presentAgainAfterASnapBackRestoresThePushSpring() {
        let made = presented()
        _ = swipe(made, [12, 15, 24, 39, 64, 73, 78, 80, 80], after: 2)
        #expect(made.runtime.navigation.importedPush(of: made.detail)?.presenting == false)
        press(made.runtime, "p")
        #expect(made.runtime.navigation.current == made.detail)
        #expect(made.runtime.navigation.importedPush(of: made.detail) == nil)
        #expect(sample(made).progress == 1 && sample(made).presented && sample(made).contentX == 0)
        // And the next swipe drags it again, from where the finger is.
        let samples = swipe(made, [6, 10, 18], after: 0)
        #expect(abs(samples[2].progress - (1 - 8.0 / 375)) < 1e-12)
    }
}
