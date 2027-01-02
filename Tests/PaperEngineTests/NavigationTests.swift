import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery
import PaperFixtures

/// Which screen shows and how one gives way to another: `Navigation` alone, then the
/// Navigate patches in a running prototype.
@Suite struct NavigationTests {
    let frame = 1.0 / 60.0
    let size = Size2(width: 400, height: 800)

    func settled(_ navigation: inout Navigation) {
        var frames = 0
        while navigation.move != nil, frames < 600 {
            _ = navigation.step(dt: frame)
            frames += 1
        }
    }

    func three() -> (Navigation, [LayerID]) {
        let pages = [LayerID(), LayerID(), LayerID()]
        var navigation = Navigation()
        navigation.settle(pages: pages)
        return (navigation, pages)
    }

    // MARK: The stack

    @Test func itStartsOnTheFirstScreen() {
        let (navigation, pages) = three()
        #expect(navigation.current == pages[0])
        #expect(!navigation.canGoBack)
        #expect(navigation.placement(of: pages[0], in: size) == Navigation.Placement(visible: true))
        #expect(!navigation.placement(of: pages[1], in: size).visible)
    }

    @Test func aPushSlidesInFromTheRightAndTheOldScreenDrifts() {
        var (navigation, pages) = three()
        navigation.go(to: pages[1], style: .push)
        #expect(navigation.placement(of: pages[1], in: size).offset.x == 400)
        #expect(navigation.front == pages[1])
        for _ in 0..<6 { _ = navigation.step(dt: frame) }
        let arriving = navigation.placement(of: pages[1], in: size)
        let leaving = navigation.placement(of: pages[0], in: size)
        #expect(arriving.visible && leaving.visible)
        #expect(arriving.offset.x > 0 && arriving.offset.x < 400)
        #expect(leaving.offset.x < 0 && leaving.offset.x > -400 * Navigation.parallax)
        settled(&navigation)
        #expect(navigation.current == pages[1])
        #expect(navigation.event == .arrived(pages[1]))
        #expect(navigation.placement(of: pages[1], in: size) == Navigation.Placement(visible: true))
        #expect(!navigation.placement(of: pages[0], in: size).visible)
    }

    @Test func importedScreensUsePopIncludingTheFasterModalDismissal() throws {
        for style in [Navigation.Style.push, .modal] {
            var (navigation, pages) = three()
            navigation.go(to: pages[1], style: style, origamiTiming: true)
            var pop = try OrigamiAnimationTests.Driver("origamiPopAnimation")
            pop.frame([.number(0), .number(0), .number(10)], dt: frame)
            for _ in 0..<16 {
                _ = navigation.step(dt: frame)
                let reference = pop.frame([.number(1), .number(0), .number(10)], dt: frame)
                #expect(navigation.move?.shown == reference.numberValue)
                let placed = navigation.placement(of: pages[1], in: size)
                let extent = style == .push ? size.width : size.height
                let offset = style == .push ? placed.offset.x : placed.offset.y
                #expect(abs(offset - 1.4 * extent * (1 - reference.numberValue)) < 1e-9)
                #expect(navigation.placement(of: pages[0], in: size).offset == .zero)
            }
            // One Pop Animation for the screen's whole life, as in ios.Screen: it stops being
            // evaluated when it settles, keeping the velocity it reached, and turns round with it.
            var frames = 0
            while navigation.move != nil, frames < 600 {
                _ = navigation.step(dt: frame)
                let reference = pop.frame([.number(1), .number(0), .number(10)], dt: frame)
                #expect(navigation.importedPresence(of: pages[1]) == reference.numberValue)
                frames += 1
            }
            #expect(navigation.importedPresence(of: pages[1]) == 1)
            for _ in 0..<5 {
                _ = navigation.step(dt: frame)
                pop.frame([.number(1), .number(0), .number(10)], dt: frame)
            }
            navigation.back()
            let speed = style == .modal ? 11.5 : 10.0
            var fresh = try OrigamiAnimationTests.Driver("origamiPopAnimation")
            fresh.frame([.number(1), .number(0), .number(speed)], dt: frame)
            for index in 0..<16 {
                _ = navigation.step(dt: frame)
                let reference = pop.frame([.number(0), .number(0), .number(speed)], dt: frame)
                let restarted = fresh.frame([.number(0), .number(0), .number(speed)], dt: frame)
                // The velocity kept from arrival moves the first frames off a spring from rest.
                if index == 0 { #expect(reference.numberValue != restarted.numberValue) }
                #expect(navigation.move?.shown == reference.numberValue)
                let placed = navigation.placement(of: pages[1], in: size)
                let extent = style == .push ? size.width : size.height
                let offset = style == .push ? placed.offset.x : placed.offset.y
                #expect(abs(offset - extent * (1 - reference.numberValue)) < 1e-9)
            }
            settled(&navigation)
            #expect(navigation.current == pages[0])
        }
    }

    @Test(arguments: [30.0, 60.0, 120.0])
    func importedModalVisibilityFollowsPushRatherThanFasterDismissal(hz: Double) {
        var (push, pages) = three()
        var modal = push
        push.go(to: pages[1], style: .push, origamiTiming: true)
        modal.go(to: pages[1], style: .modal, origamiTiming: true)
        for _ in 0..<Int(hz) {
            _ = push.step(dt: 1 / hz)
            _ = modal.step(dt: 1 / hz)
        }
        push.back()
        modal.back()
        var sawLastVisibleFrame = false
        for _ in 0..<Int(hz) {
            _ = push.step(dt: 1 / hz)
            _ = modal.step(dt: 1 / hz)
            let visible = modal.placement(of: pages[1], in: size).visible
            #expect(visible == push.placement(of: pages[1], in: size).visible)
            if visible && modal.importedPresence(of: pages[1]) < 0.001 { sawLastVisibleFrame = true }
        }
        if hz == 60 { #expect(sawLastVisibleFrame) }
        #expect(!modal.placement(of: pages[1], in: size).visible)
    }

    @Test func importedScreensKeepTheirOwnProgressAndPresentation() throws {
        var (navigation, pages) = three()
        // Each screen is one Pop Animation for its whole life, as in Origami's ios.Screen.
        var pushPop = try OrigamiAnimationTests.Driver("origamiPopAnimation")
        var modalPop = try OrigamiAnimationTests.Driver("origamiPopAnimation")
        var pushTarget = 1.0
        var modalTarget: Double?
        var modalSpeed = 10.0
        func step() {
            _ = navigation.step(dt: frame)
            let push = pushPop.frame([.number(pushTarget), .number(0), .number(10)], dt: frame)
            #expect(navigation.importedPresence(of: pages[1]) == push.numberValue)
            if let modalTarget {
                let modal = modalPop.frame([.number(modalTarget), .number(0), .number(modalSpeed)], dt: frame)
                #expect(navigation.importedPresence(of: pages[2]) == modal.numberValue)
            }
        }
        pushPop.frame([.number(0), .number(0), .number(10)], dt: frame)
        navigation.go(to: pages[1], style: .push, origamiTiming: true)
        step()
        #expect(navigation.presented(of: pages[1]))
        #expect(navigation.importedPresence(of: pages[1]) > 0.031 && navigation.importedPresence(of: pages[1]) < 0.032)
        #expect(navigation.presented(of: pages[0]))
        #expect(navigation.importedPresence(of: pages[0]) == 1)

        // A modal presented over a screen that is still arriving does not cut its spring short.
        for _ in 0..<27 { step() }
        let pushBefore = navigation.importedPresence(of: pages[1])
        #expect(pushBefore > 0.99 && pushBefore < 1)
        modalPop.frame([.number(0), .number(0), .number(10)], dt: frame)
        modalTarget = 1
        navigation.go(to: pages[2], style: .modal, origamiTiming: true)
        step()
        let pushCovered = navigation.importedPresence(of: pages[1])
        let modalFirst = navigation.importedPresence(of: pages[2])
        #expect(pushCovered > pushBefore && pushCovered < 1)
        #expect(modalFirst > 0.031 && modalFirst < 0.032)
        #expect(navigation.presented(of: pages[1]) && navigation.presented(of: pages[2]))
        #expect(navigation.placement(of: pages[1], in: size).visible)
        #expect(navigation.placement(of: pages[2], in: size).visible)

        // The push finishes its spring under the modal, and both are presented.
        for _ in 0..<80 { step() }
        #expect(navigation.importedPresence(of: pages[1]) == 1)
        #expect(navigation.importedPresence(of: pages[2]) == 1)
        #expect(navigation.presented(of: pages[1]) && navigation.presented(of: pages[2]))

        // Dismissing the modal stops presenting it at once and springs it away, at the
        // faster speed, from the velocity its spring kept when it arrived.
        navigation.back()
        #expect(!navigation.presented(of: pages[2]))
        #expect(navigation.presented(of: pages[1]))
        modalTarget = 0
        modalSpeed = 11.5
        step()
        let modalDismiss = navigation.importedPresence(of: pages[2])
        #expect(navigation.importedPresence(of: pages[1]) == 1)

        // Dismissing the push while the modal is still leaving advances both springs independently.
        navigation.back()
        #expect(!navigation.presented(of: pages[1]))
        pushTarget = 0
        step()
        let modalNext = navigation.importedPresence(of: pages[2])
        #expect(modalNext < modalDismiss && modalNext > 0)
        #expect(navigation.placement(of: pages[1], in: size).visible)
        #expect(navigation.placement(of: pages[2], in: size).visible)

        for _ in 0..<300 { step() }
        #expect(navigation.importedPresence(of: pages[1]) == 0)
        #expect(navigation.importedPresence(of: pages[2]) == 0)
        #expect(!navigation.presented(of: pages[1]) && !navigation.presented(of: pages[2]))
        #expect(navigation.current == pages[0])
    }

    @Test func anImportedScreenStartedOverOrRemovedSpringsFromRest() throws {
        for reset in [true, false] {
            var (navigation, pages) = three()
            navigation.go(to: pages[1], style: .push, origamiTiming: true)
            settled(&navigation)
            if reset {
                navigation.start(at: pages[0])
            } else {
                navigation.settle(pages: [pages[0], pages[2]])
                navigation.settle(pages: pages)
            }
            #expect(navigation.current == pages[0])
            // The velocity its last spring kept went with it: this arrival starts from rest.
            navigation.go(to: pages[1], style: .push, origamiTiming: true)
            var fresh = try OrigamiAnimationTests.Driver("origamiPopAnimation")
            fresh.frame([.number(0), .number(0), .number(10)], dt: frame)
            for _ in 0..<8 {
                _ = navigation.step(dt: frame)
                #expect(navigation.move?.shown == fresh.frame([.number(1), .number(0), .number(10)], dt: frame).numberValue)
            }
        }
    }

    @Test func goingBackReplaysTheArrivalInReverse() {
        var (navigation, pages) = three()
        navigation.go(to: pages[1], style: .modal)
        settled(&navigation)
        navigation.back()
        #expect(navigation.current == pages[0])
        #expect(navigation.front == pages[1])
        for _ in 0..<6 { _ = navigation.step(dt: frame) }
        let leaving = navigation.placement(of: pages[1], in: size)
        #expect(leaving.offset.y > 0 && leaving.offset.x == 0)
        #expect(navigation.placement(of: pages[0], in: size).offset == .zero)
        settled(&navigation)
        #expect(navigation.event == .wentBack(to: pages[0]))
        #expect(!navigation.canGoBack)
        // Nothing to go back to: nothing happens.
        navigation.back()
        #expect(navigation.move == nil)
    }

    @Test func aFadeChangesOnlyOpacity() {
        var (navigation, pages) = three()
        navigation.go(to: pages[2], style: .fade)
        for _ in 0..<6 { _ = navigation.step(dt: frame) }
        let arriving = navigation.placement(of: pages[2], in: size)
        #expect(arriving.offset == .zero)
        #expect(arriving.opacity > 0 && arriving.opacity < 1)
        #expect(navigation.placement(of: pages[0], in: size).opacity == 1)
    }

    @Test func aSwitchChangesAtOnceAndLeavesNothingToGoBackTo() {
        var (navigation, pages) = three()
        navigation.go(to: pages[2], style: .replace)
        #expect(navigation.current == pages[2])
        #expect(navigation.move == nil)
        #expect(!navigation.canGoBack)
        #expect(navigation.event == .arrived(pages[2]))
        // The event lasts through the frame after the one it happened in, and no longer.
        let wantsAFrame = navigation.step(dt: frame)
        #expect(wantsAFrame)
        #expect(navigation.event == .arrived(pages[2]))
        let wantsAnother = navigation.step(dt: frame)
        #expect(!wantsAnother)
        #expect(navigation.event == nil)
    }

    @Test func aScreenStillArrivingTurnsRoundWhereItIs() {
        var (navigation, pages) = three()
        navigation.go(to: pages[1], style: .push)
        for _ in 0..<8 { _ = navigation.step(dt: frame) }
        let before = navigation.placement(of: pages[1], in: size).offset.x
        navigation.back()
        #expect(navigation.placement(of: pages[1], in: size).offset.x == before)
        #expect(navigation.current == pages[0])
        settled(&navigation)
        #expect(navigation.event == .wentBack(to: pages[0]))
        #expect(navigation.stack.count == 1)
    }

    @Test func goingWhereItAlreadyIsOrNowhereDoesNothing() {
        var (navigation, pages) = three()
        navigation.go(to: pages[0], style: .push)
        navigation.go(to: LayerID(), style: .push)
        #expect(navigation.move == nil)
        #expect(navigation.stack.count == 1)
    }

    @Test func aScreenThatIsDeletedLeavesTheStack() {
        var (navigation, pages) = three()
        navigation.go(to: pages[1], style: .push)
        settled(&navigation)
        navigation.settle(pages: [pages[0], pages[2]])
        #expect(navigation.current == pages[0])
        navigation.settle(pages: [])
        #expect(navigation.current == nil && !navigation.hasPages)
    }

    // MARK: Swiping back

    @Test func aPushedScreenIsDraggedBackFromTheEdge() {
        var (navigation, pages) = three()
        navigation.go(to: pages[1], style: .push)
        settled(&navigation)
        #expect(navigation.canSwipeBack)
        navigation.dragBack(0.3)
        // It follows the finger and the stack is not changed yet.
        #expect(abs(navigation.placement(of: pages[1], in: size).offset.x - 120) < 0.001)
        #expect(navigation.current == pages[1])
        for _ in 0..<5 { _ = navigation.step(dt: frame) }
        #expect(abs(navigation.placement(of: pages[1], in: size).offset.x - 120) < 0.001)
        navigation.dragBack(0.7)
        navigation.endDragBack(velocity: 0)
        #expect(navigation.current == pages[0])
        settled(&navigation)
        #expect(navigation.event == .wentBack(to: pages[0]))
        #expect(!navigation.canGoBack)
    }

    @Test func letGoTooEarlyItSlidesHomeAndNothingHappened() {
        var (navigation, pages) = three()
        navigation.go(to: pages[1], style: .push)
        settled(&navigation)
        navigation.dragBack(0.2)
        navigation.endDragBack(velocity: 0)
        #expect(navigation.current == pages[1])
        var events: [Navigation.Event] = []
        for _ in 0..<300 where navigation.move != nil || navigation.event != nil {
            _ = navigation.step(dt: frame)
            if let event = navigation.event { events.append(event) }
        }
        #expect(events.isEmpty)
        #expect(navigation.placement(of: pages[1], in: size) == Navigation.Placement(visible: true))
        // A flick goes back however short it was.
        navigation.dragBack(0.1)
        navigation.endDragBack(velocity: 2)
        #expect(navigation.current == pages[0])
    }

    @Test func onlyAPushedScreenSwipesBack() {
        var (navigation, pages) = three()
        #expect(!navigation.canSwipeBack)
        navigation.go(to: pages[2], style: .modal)
        settled(&navigation)
        #expect(!navigation.canSwipeBack)
        navigation.dragBack(0.6)
        #expect(navigation.move == nil)
    }

    @Test func edgeSwipeCanBeTurnedOffAndChangedWhileShowing() {
        var (navigation, pages) = three()
        navigation.go(to: pages[1], style: .push, edgeSwipe: false)
        settled(&navigation)
        #expect(!navigation.canSwipeBack)
        navigation.dragBack(0.6)
        #expect(navigation.move == nil)
        // A live Edge Swipe input can allow it again while the screen is showing.
        navigation.setEdgeSwipe(true, for: pages[1])
        #expect(navigation.canSwipeBack)
        navigation.dragBack(0.6)
        navigation.endDragBack(velocity: 0)
        #expect(navigation.current == pages[0])
        settled(&navigation)
        // And a modal never swipes back, even with Edge Swipe on.
        navigation.go(to: pages[2], style: .modal, edgeSwipe: true)
        settled(&navigation)
        #expect(!navigation.canSwipeBack)
    }

    // MARK: In a prototype

    struct Flow {
        var runtime: Runtime
        var home: Layer
        var detail: Layer
        var go: NodeID
        var back: NodeID
    }

    /// Two screens: a button on the first pushes the second, a button there goes back.
    func flow(
        style: Navigation.Style = .push, edgeSwipe: Bool? = nil, origamiTiming: Bool = false,
        material: Bool = false, inactiveNavigate: Bool = false, extra: [PatchNode] = [], cables: [Connection] = []
    ) -> Flow {
        let open = Layer(name: "Open", kind: .view, properties: [
            .position: .point(Point2(x: 100, y: 100)), .size: .size(Size2(width: 200, height: 60)),
        ])
        let close = Layer(name: "Close", kind: .view, properties: [
            .position: .point(Point2(x: 20, y: 700)), .size: .size(Size2(width: 100, height: 60)),
        ])
        var home = Layer.newPage(name: "Home")
        home.children = [open]
        var detail = Layer.newPage(name: "Detail")
        detail.children = [close]
        let tapOpen = PatchNode(kind: PatchKind.tap, layerID: open.id)
        let tapClose = PatchNode(kind: PatchKind.tap, layerID: close.id)
        var navigateInputs: [String: Value] = ["style": .text(style.rawValue)]
        if let edgeSwipe { navigateInputs["edgeSwipe"] = .bool(edgeSwipe) }
        if origamiTiming { navigateInputs["origamiTiming"] = .bool(true) }
        if material { navigateInputs["material"] = .bool(true) }
        let go = PatchNode(kind: PatchKind.navigate, inputs: navigateInputs, layerID: detail.id)
        let back = PatchNode(kind: PatchKind.navigateBack)
        var nodes = [tapOpen, tapClose, go, back] + extra
        if inactiveNavigate {
            nodes.append(PatchNode(
                kind: PatchKind.navigate,
                inputs: ["style": .text(style.rawValue), "edgeSwipe": .bool(true)],
                layerID: detail.id))
        }
        var graph = Graph(nodes: nodes)
        graph.connect(from: PortRef(node: tapOpen.id, port: "tapped"), to: PortRef(node: go.id, port: "go"))
        graph.connect(from: PortRef(node: tapClose.id, port: "tapped"), to: PortRef(node: back.id, port: "go"))
        for cable in cables { graph.connect(from: cable.from, to: cable.to) }
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(size)], children: [home, detail])
        let runtime = Runtime(document: Document(screen: screen, graph: graph))
        runtime.tick(dt: frame)
        return Flow(runtime: runtime, home: home, detail: detail, go: go.id, back: back.id)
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

    func out(_ runtime: Runtime, _ node: NodeID, _ port: String) -> Value {
        runtime.outputValue(PortRef(node: node, port: port)) ?? .number(.nan)
    }

    /// Home and Detail, with an imported Push onto Detail whose Progress a Value patch reads.
    /// The reader is listed first, as the Origami importer lists consumers before the
    /// patches it generates. `paired` marks the Navigate Back as the screen's Dismiss.
    func importedDismiss(paired: Bool, backOnArrival: Bool = false)
        -> (document: Document, go: NodeID, back: NodeID, reader: NodeID) {
        let open = Layer(name: "Open", kind: .view, properties: [
            .position: .point(Point2(x: 100, y: 100)), .size: .size(Size2(width: 200, height: 60)),
        ])
        let close = Layer(name: "Close", kind: .view, properties: [
            .position: .point(Point2(x: 20, y: 700)), .size: .size(Size2(width: 100, height: 60)),
        ])
        var home = Layer.newPage(name: "Home")
        home.children = [open]
        var detail = Layer.newPage(name: "Detail")
        detail.children = [close]
        let reader = PatchNode(kind: "value", valueType: .number)
        let tapOpen = PatchNode(kind: PatchKind.tap, layerID: open.id)
        let tapClose = PatchNode(kind: PatchKind.tap, layerID: close.id)
        var go = PatchNode(kind: PatchKind.navigate, inputs: [
            "style": .text("Push"), "origamiTiming": .bool(true), "edgeSwipe": .bool(false),
        ], layerID: detail.id)
        let back = PatchNode(kind: PatchKind.navigateBack)
        if paired { go.origamiDismiss = back.id }
        var graph = Graph(nodes: [reader, tapOpen, tapClose, go, back])
        graph.connect(from: PortRef(node: tapOpen.id, port: "tapped"), to: PortRef(node: go.id, port: "go"))
        graph.connect(from: PortRef(node: go.id, port: "progress"), to: PortRef(node: reader.id, port: "value"))
        if backOnArrival {
            graph.connect(from: PortRef(node: go.id, port: "arrived"), to: PortRef(node: back.id, port: "go"))
        } else {
            graph.connect(from: PortRef(node: tapClose.id, port: "tapped"), to: PortRef(node: back.id, port: "go"))
        }
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(size)], children: [home, detail])
        return (Document(screen: screen, graph: graph), go.id, back.id, reader.id)
    }

    @Test func anImportedDismissReachesWhatReadsItsScreenInTheSameFrame() throws {
        let made = importedDismiss(paired: true)
        // The pairing is saved with the document and comes back with it.
        let reopened = try Document.decode(from: made.document.encoded())
        #expect(reopened.graph.node(made.go)?.origamiDismiss == made.back)
        for document in [made.document, reopened] {
            let runtime = Runtime(document: document)
            runtime.tick(dt: frame)
            tap(runtime, 150, 120)
            rest(runtime)
            #expect(out(runtime, made.reader, "value") == .number(1))
            // The release frame's Dismiss already moves the Progress the reader sees, as it
            // does in Origami, where Dismiss is an input of the screen patch itself.
            tap(runtime, 60, 720)
            let progress = out(runtime, made.go, "progress").numberValue
            #expect(progress > 0.96 && progress < 0.98)
            #expect(out(runtime, made.reader, "value").numberValue == progress)
            #expect(out(runtime, made.go, "xOffset").numberValue == -Navigation.parallax * (size.width * progress))
        }

        // A Navigate Back that is not the screen's Dismiss keeps the order it had: the
        // reader, listed first, sees the Dismiss a frame later.
        let unpaired = importedDismiss(paired: false)
        let runtime = Runtime(document: unpaired.document)
        runtime.tick(dt: frame)
        tap(runtime, 150, 120)
        rest(runtime)
        tap(runtime, 60, 720)
        #expect(out(runtime, unpaired.go, "progress").numberValue < 1)
        #expect(out(runtime, unpaired.reader, "value") == .number(1))
    }

    /// Buttons outside the pages can still send a hidden screen its own pulses.
    private struct ScreenControls {
        let present: NodeID
        let dismiss: NodeID
        let navigate: NodeID
        let back: NodeID
        let progress: NodeID

        init(_ graph: inout Graph, page: LayerID, style: Navigation.Style, material: Bool = false) {
            progress = graph.add(PatchNode(kind: "value", valueType: .number))
            present = graph.add(PatchNode(kind: PatchKind.button))
            dismiss = graph.add(PatchNode(kind: PatchKind.button))
            back = graph.add(PatchNode(kind: PatchKind.navigateBack))
            var show = PatchNode(kind: PatchKind.navigate, inputs: [
                "style": .text(style.rawValue), "origamiTiming": .bool(true), "material": .bool(material),
            ], layerID: page)
            show.origamiDismiss = back
            navigate = graph.add(show)
            graph.connect(from: .init(node: present, port: "pressed"), to: .init(node: navigate, port: "go"))
            graph.connect(from: .init(node: dismiss, port: "pressed"), to: .init(node: back, port: "go"))
            graph.connect(from: .init(node: navigate, port: "progress"), to: .init(node: progress, port: "value"))
        }
    }

    private func reopenedScreens(middle: Navigation.Style, material: Bool = false) throws
        -> (Runtime, [LayerID], ScreenControls, ScreenControls) {
        let pages = ["Home", "Detail", "Cover"].map { Layer.newPage(name: $0) }
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(size)], children: pages)
        var graph = Graph()
        let detail = ScreenControls(&graph, page: pages[1].id, style: middle, material: material)
        let cover = ScreenControls(&graph, page: pages[2].id, style: .push)
        let saved = try PaperModel.Document(screen: screen, graph: graph).encoded()
        let runtime = Runtime(document: try PaperModel.Document.decode(from: saved))
        runtime.tick(dt: frame)
        return (runtime, pages.map(\.id), detail, cover)
    }

    private func press(_ runtime: Runtime, _ button: NodeID) {
        runtime.press(control: button)
        runtime.tick(dt: frame)
    }

    /// The top-level importer routes Transition through an editable number and
    /// Option Picker. Put the paired Back before both, as a reordered graph can.
    private struct LiveScreen {
        let runtime: Runtime
        let detail: LayerID
        let content: LayerID
        let controls: ScreenControls
        let other: ScreenControls
        let cover: ScreenControls
        let transition: NodeID
        let material: Bool

        init(material: Bool, native: Bool = false) throws {
            self.material = material
            var page = Layer.newPage(name: "Detail")
            var placeholder = Layer(name: "Content", kind: .view, properties: [.size: .size(Size2(width: 400, height: 800))])
            placeholder.screenContent = true
            page.children = [placeholder]
            detail = page.id
            content = placeholder.id
            let top = Layer.newPage(name: "Cover")
            let screen = Layer(name: "Device", kind: .screen, properties: [.size: .size(Size2(width: 400, height: 800))],
                               children: [Layer.newPage(name: "Home"), page, top])
            var graph = Graph()
            controls = ScreenControls(&graph, page: page.id, style: .push, material: material)
            other = ScreenControls(&graph, page: page.id, style: .modal)
            cover = ScreenControls(&graph, page: top.id, style: .push)
            if native {
                graph.update(controls.navigate) {
                    $0.inputs["origamiTiming"] = .bool(false)
                    $0.origamiDismiss = nil
                }
            }
            let choices: [Navigation.Style] = material ? [.modal, .push, .replace] : [.push, .modal, .replace]
            transition = graph.add(PatchNode(kind: "value", inputs: ["value": .number(material ? 1 : 0)], valueType: .number))
            var picker = PatchNode(kind: "origamiOptionPicker", valueType: .text)
            picker.inputCount = choices.count
            for (index, style) in choices.enumerated() { picker.inputs["value\(index)"] = .text(style.rawValue) }
            let selector = graph.add(picker)
            graph.connect(from: .init(node: transition, port: "value"), to: .init(node: selector, port: "option"))
            graph.connect(from: .init(node: selector, port: "value"), to: .init(node: controls.navigate, port: "style"))
            let inactive = graph.add(PatchNode(kind: "value", inputs: ["value": .text("Modal")], valueType: .text))
            graph.connect(from: .init(node: inactive, port: "value"), to: .init(node: other.navigate, port: "style"))
            let backID = controls.back
            let first = try #require(graph.nodes.firstIndex { $0.id == backID })
            let back = graph.nodes.remove(at: first)
            graph.nodes.insert(back, at: 0)
            let saved = try PaperModel.Document(screen: screen, graph: graph).encoded()
            runtime = Runtime(document: try PaperModel.Document.decode(from: saved))
            runtime.tick(dt: 1 / 60)
        }

        func select(_ style: Navigation.Style) {
            let option = style == .replace ? 2.0 : (style == .push) == material ? 1.0 : 0.0
            var edited = runtime.document
            edited.graph.update(transition) { $0.inputs["value"] = .number(option) }
            runtime.update(document: edited)
        }
    }

    @Test(arguments: [false, true])
    func liveTransitionChangesCoverageAndUsesTheDismissFramesChoice(material: Bool) throws {
        let screen = try LiveScreen(material: material)
        let runtime = screen.runtime, controls = screen.controls
        press(runtime, controls.present)
        rest(runtime)
        #expect(runtime.navigation.stack.last?.style == .push)
        #expect((runtime.resolved.find(screen.detail)?.importedPush != nil) == !material)
        screen.select(.modal)
        runtime.tick(dt: frame)
        #expect(runtime.navigation.coversEverything(screen.detail))
        #expect(runtime.resolved.find(screen.detail)?.importedPush == nil)
        #expect(runtime.navigation.move == nil)
        #expect(out(runtime, controls.progress, "value") == .number(1))
        #expect(!out(runtime, controls.navigate, "arrived").pulseValue)
        // Neither an inactive selector nor its Dismiss owns this entry.
        screen.select(.push)
        press(runtime, screen.other.dismiss)
        #expect(runtime.navigation.current == screen.detail)
        #expect(!runtime.navigation.coversEverything(screen.detail))
        screen.select(.modal)
        press(runtime, controls.dismiss)
        #expect(runtime.navigation.move?.style == .modal)
        #expect(!out(runtime, controls.navigate, "showing").boolValue)
        runtime.tick(dt: frame)
        let leaving = try #require(runtime.resolved.find(screen.content))
        #expect(leaving.origin.x == 0 && leaving.origin.y > 0)
        #expect((leaving.opacity < 1) == material)
        rest(runtime)

        screen.select(.push)
        press(runtime, controls.present)
        rest(runtime)
        screen.select(.replace)
        runtime.tick(dt: frame)
        #expect(runtime.navigation.stack.last?.style == .replace)
        #expect(runtime.navigation.canGoBack)
        #expect(runtime.resolved.children.map(\.id) == [screen.detail])
        press(runtime, controls.dismiss)
        #expect(runtime.navigation.move == nil)
        #expect(runtime.resolved.find(screen.detail) == nil)
        #expect(out(runtime, controls.progress, "value") == .number(0))
        #expect(out(runtime, controls.back, "arrived").pulseValue)
        #expect(!out(runtime, screen.other.back, "arrived").pulseValue)
        rest(runtime)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test(arguments: [false, true])
    func liveTransitionSelectsParallelTracksThroughInstantAndBack(material: Bool) throws {
        let screen = try LiveScreen(material: material)
        let runtime = screen.runtime, controls = screen.controls
        var push = try OrigamiAnimationTests.Driver("origamiPopAnimation")
        var modal = try OrigamiAnimationTests.Driver(material ? "origamiClassicAnimation" : "origamiPopAnimation")
        let speed: Value = .number(material ? 20 : 10)
        let bounce: Value = .number(material ? 1 : 0)
        push.frame([.number(0), bounce, speed], dt: frame)
        modal.frame([.number(0), .number(0), .number(10)], dt: frame)
        var delayed = Array(repeating: 0.0, count: 6)
        // The animated tracks run from the very first pulse even if Instant
        // is selected. On dismissal the two iOS speeds diverge.
        for presenting in [true, false] {
            let target: Value = .number(presenting ? 1 : 0)
            let modalInputs: [Value] = material
                ? [target, .number(presenting ? 0.4 : 0.25), .number(presenting ? 8 : 7)]
                : [target, .number(0), .number(presenting ? 10 : 11.5)]
            let styles: [Navigation.Style] = [.replace, .modal, .push, .modal, .replace, .modal, .push, .modal, .push, .push]
            for (index, style) in styles.enumerated() {
                screen.select(style)
                if index == 0 { runtime.press(control: presenting ? controls.present : controls.dismiss) }
                runtime.tick(dt: frame)
                let pop = push.frame([target, bounce, speed], dt: frame).numberValue
                delayed.append(pop)
                let past = delayed.removeFirst()
                let vertical = modal.frame(modalInputs, dt: frame).numberValue
                let expected = style == .replace ? target.numberValue : style == .modal ? vertical : material ? past : pop
                let progress = out(runtime, controls.progress, "value").numberValue
                #expect(abs(progress - expected) < 1e-10)
                #expect(out(runtime, controls.navigate, "showing") == .bool(presenting))
                #expect(out(runtime, controls.navigate, "xOffset") == .number(-0.3 * (400 * progress)))
                if style == .replace {
                    #expect(runtime.navigation.move == nil)
                    #expect((runtime.resolved.find(screen.content) != nil) == presenting)
                } else {
                    #expect(runtime.navigation.move?.style == style)
                    if progress != 0 {
                        let content = try #require(runtime.resolved.find(screen.content))
                        #expect((content.origin.x == 0) == (style == .modal || progress == 1))
                        #expect((content.origin.y == 0) == (style == .push || progress == 1))
                    }
                }
            }
            rest(runtime)
            #expect(!runtime.needsAnotherFrame)
            // Let the reference patches reach the same resting velocities.
            for _ in 0..<120 where push.wants || modal.wants {
                push.frame([target, bounce, speed], dt: frame)
                modal.frame(modalInputs, dt: frame)
            }
            delayed = Array(repeating: target.numberValue, count: 6)
        }
    }

    @Test func materialReversalsKeepTheHiddenClassicValueAndQueuedPushSamples() throws {
        let screen = try LiveScreen(material: true)
        let runtime = screen.runtime, controls = screen.controls
        var pop = try OrigamiAnimationTests.Driver("origamiPopAnimation")
        pop.frame([.number(0), .number(1), .number(20)], dt: frame)
        let first = pop.frame([.number(1), .number(1), .number(20)], dt: frame)
        press(runtime, controls.present)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        #expect(out(runtime, controls.progress, "value") == .number(0))
        // The hidden Classic Animation, unlike the delayed Push, has already
        // travelled for two frames. Reversing holds its last value for one tick.
        screen.select(.modal)
        press(runtime, controls.dismiss)
        let peak = OrigamiAnimation.ease(8, 0, 1, 2 * frame / 0.4)
        #expect(abs(out(runtime, controls.progress, "value").numberValue - peak) < 1e-12)
        runtime.tick(dt: frame)
        let reversed = OrigamiAnimation.ease(7, peak, 0, frame / 0.25)
        #expect(abs(out(runtime, controls.progress, "value").numberValue - reversed) < 1e-12)
        press(runtime, controls.present)
        #expect(abs(out(runtime, controls.progress, "value").numberValue - reversed) < 1e-12)
        screen.select(.push)
        runtime.tick(dt: frame)
        #expect(out(runtime, controls.progress, "value") == first)
        #expect(runtime.navigation.current == screen.detail)
    }

    @Test func liveTransitionGatesTheCurrentEdgeSampleAndKeepsNativeStyleLatched() throws {
        let screen = try LiveScreen(material: false)
        let runtime = screen.runtime
        press(runtime, screen.controls.present)
        rest(runtime)
        runtime.send(.touchDown(.init(x: 6, y: 300)))
        runtime.tick(dt: frame)
        screen.select(.modal)
        runtime.send(.touchMoved(.init(x: 12, y: 300)))
        runtime.tick(dt: frame)
        #expect(!runtime.navigation.isDraggingBack(screen.detail))
        screen.select(.push)
        runtime.send(.touchMoved(.init(x: 20, y: 300)))
        runtime.tick(dt: frame)
        runtime.send(.touchMoved(.init(x: 60, y: 300)))
        runtime.tick(dt: frame)
        #expect(runtime.navigation.isDraggingBack(screen.detail))
        #expect(out(runtime, screen.controls.progress, "value") == .number(0.9))
        screen.select(.replace)
        runtime.tick(dt: frame)
        #expect(!runtime.navigation.isDraggingBack(screen.detail))
        #expect(out(runtime, screen.controls.progress, "value") == .number(1))
        #expect(runtime.resolved.find(screen.detail)?.importedPush == nil)

        let native = try LiveScreen(material: false, native: true)
        press(native.runtime, native.controls.present)
        rest(native.runtime)
        native.select(.modal)
        native.runtime.tick(dt: frame)
        #expect(native.runtime.navigation.canSwipeBack)
        press(native.runtime, native.controls.dismiss)
        #expect(native.runtime.navigation.move?.style == .push)
    }

    @Test func selectingInstantDuringAnExitDoesNotFinishTheScreenAboveIt() throws {
        let screen = try LiveScreen(material: true)
        let runtime = screen.runtime
        press(runtime, screen.controls.present)
        rest(runtime)
        press(runtime, screen.cover.present)
        press(runtime, screen.controls.dismiss)
        let first = out(runtime, screen.cover.progress, "value").numberValue
        screen.select(.replace)
        runtime.tick(dt: frame)
        #expect(runtime.navigation.move?.over == runtime.navigation.current)
        #expect(runtime.resolved.find(screen.detail) == nil)
        #expect(out(runtime, screen.controls.back, "arrived").pulseValue)
        let second = out(runtime, screen.cover.progress, "value").numberValue
        #expect(second > first && second < 1)
        screen.select(.modal)
        runtime.tick(dt: frame)
        let detail = try #require(runtime.resolved.find(screen.content))
        #expect(detail.origin.y > 0 && detail.opacity < 1)
        #expect(runtime.resolved.children.last?.id == runtime.navigation.current)
        #expect(!out(runtime, screen.controls.back, "arrived").pulseValue)
        #expect(out(runtime, screen.cover.progress, "value").numberValue > second)
    }

    @Test func dismissBeneathAnArrivingPushKeepsBothScreensMovingIndependently() throws {
        let (runtime, pages, detail, cover) = try reopenedScreens(middle: .modal)
        press(runtime, detail.present)
        rest(runtime)
        press(runtime, cover.present)
        press(runtime, detail.present)
        #expect(runtime.navigation.stack.map(\.page) == pages)
        let arriving = out(runtime, cover.navigate, "progress").numberValue
        press(runtime, detail.dismiss)
        #expect(runtime.navigation.current == pages[2])
        #expect(runtime.resolved.children.map(\.id) == pages)
        #expect(out(runtime, detail.navigate, "showing") == .bool(false))
        #expect(out(runtime, cover.navigate, "showing") == .bool(true))
        #expect(out(runtime, cover.navigate, "progress").numberValue > arriving)
        let leaving = out(runtime, detail.progress, "value").numberValue
        #expect(leaving > 0 && leaving < 1)
        #expect(out(runtime, detail.navigate, "xOffset") == .number(-Navigation.parallax * (size.width * leaving)))
        press(runtime, detail.dismiss)
        #expect(out(runtime, detail.progress, "value").numberValue < leaving)
        #expect(runtime.navigation.current == pages[2])
        rest(runtime)
        #expect(runtime.resolved.children.map(\.id) == [pages[0], pages[2]])
        #expect(out(runtime, detail.progress, "value") == .number(0))
        press(runtime, detail.dismiss)
        #expect(runtime.navigation.current == pages[2])
        press(runtime, cover.dismiss)
        rest(runtime)
        #expect(runtime.resolved.children.map(\.id) == [pages[0]])
    }

    @Test(arguments: [false, true])
    func importedInstantIsDismissibleEvenWhileAnotherScreenMoves(material: Bool) throws {
        let (runtime, pages, detail, cover) = try reopenedScreens(middle: .replace, material: material)
        press(runtime, detail.present)
        #expect(runtime.resolved.children.map(\.id) == [pages[1]])
        #expect(runtime.navigation.canGoBack)
        press(runtime, cover.present)
        press(runtime, detail.dismiss)
        #expect(runtime.navigation.current == pages[2])
        #expect(out(runtime, detail.progress, "value") == .number(0))
        #expect(out(runtime, detail.navigate, "showing") == .bool(false))
        #expect(out(runtime, detail.back, "arrived") == .pulse(true))
        #expect(out(runtime, cover.back, "arrived") == .pulse(false))
        #expect(runtime.resolved.children.map(\.id) == [pages[0], pages[2]])
        let progress = out(runtime, cover.progress, "value").numberValue
        #expect(progress > 0 && progress < 1)
        press(runtime, detail.dismiss)
        #expect(out(runtime, cover.progress, "value").numberValue > progress)
        #expect(out(runtime, detail.back, "arrived") == .pulse(false))
        press(runtime, cover.dismiss)
        rest(runtime)
        #expect(runtime.navigation.current == pages[0])
        press(runtime, detail.present)
        press(runtime, detail.dismiss)
        #expect(runtime.resolved.children.map(\.id) == [pages[0]])
    }

    @Test func aMaterialDismissCanRepeatUnderASettledScreenWithoutRestartingItsExit() throws {
        let (runtime, pages, detail, cover) = try reopenedScreens(middle: .modal, material: true)
        press(runtime, detail.present)
        rest(runtime)
        press(runtime, cover.present)
        rest(runtime)
        for _ in 0..<20 {
            press(runtime, detail.dismiss)
            #expect(runtime.navigation.current == pages[2])
            #expect(out(runtime, cover.navigate, "showing") == .bool(true))
            #expect(out(runtime, cover.progress, "value") == .number(1))
            #expect(out(runtime, cover.back, "arrived") == .pulse(false))
        }
        #expect(out(runtime, detail.progress, "value") == .number(0))
        #expect(runtime.resolved.children.map(\.id) == [pages[0], pages[2]])
    }

    @Test func aRewiredDismissTargetsItsNewPageAndCanInterruptAnArrival() throws {
        let (runtime, pages, detail, cover) = try reopenedScreens(middle: .push)
        press(runtime, cover.present)
        press(runtime, detail.dismiss)
        #expect(runtime.navigation.current == pages[2])
        var edited = runtime.document
        edited.graph.update(detail.navigate) { $0.origamiDismiss = cover.back }
        edited.graph.update(cover.navigate) { $0.origamiDismiss = detail.back }
        runtime.update(document: edited)
        press(runtime, cover.dismiss)
        #expect(runtime.navigation.current == pages[2])
        press(runtime, detail.dismiss)
        #expect(runtime.navigation.current == pages[0])
        #expect(out(runtime, cover.navigate, "showing") == .bool(false))
        let interrupted = out(runtime, cover.progress, "value").numberValue
        #expect(interrupted > 0 && interrupted < 1)
        press(runtime, cover.present)
        #expect(out(runtime, cover.navigate, "showing") == .bool(true))
        #expect(out(runtime, cover.progress, "value").numberValue > interrupted)
        rest(runtime)
        #expect(runtime.navigation.stack.map(\.page) == [pages[0], pages[2]])
    }

    @Test func aDismissThatReadsItsOwnScreenMakesNoCycle() {
        // Going back on arrival reads the Navigate: ordering the Navigate Back first would
        // turn that cable into one that reads the last frame. The pairing is then ignored.
        func run(paired: Bool) -> [[Value]] {
            let made = importedDismiss(paired: paired, backOnArrival: true)
            let runtime = Runtime(document: made.document)
            runtime.tick(dt: frame)
            tap(runtime, 150, 120)
            var frames: [[Value]] = []
            for _ in 0..<150 {
                runtime.tick(dt: frame)
                frames.append([out(runtime, made.go, "progress"), out(runtime, made.go, "arrived"),
                               out(runtime, made.back, "canGoBack"), out(runtime, made.reader, "value")])
            }
            #expect(runtime.navigation.current != made.document.screen.pages.last?.id)
            return frames
        }
        #expect(run(paired: true) == run(paired: false))
    }

    @Test func onlyTheFirstScreenIsThereAtTheStartAndItFillsTheDevice() {
        let made = flow()
        #expect(made.runtime.resolved.children.map(\.id) == [made.home.id])
        #expect(made.runtime.resolved.children[0].frame == CGRect(x: 0, y: 0, width: 400, height: 800))
        rest(made.runtime)
        #expect(!made.runtime.needsAnotherFrame)
    }

    @Test func aTapPushesTheNextScreenAndATapThereGoesBack() {
        let made = flow()
        let runtime = made.runtime
        tap(runtime, 150, 120)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        // Both are there while one gives way, the arriving one on top.
        #expect(runtime.resolved.children.map(\.id) == [made.home.id, made.detail.id])
        #expect(runtime.resolved.children[1].frame.minX > 0)
        #expect(runtime.resolved.children[0].frame.minX < 0)
        #expect(out(runtime, made.go, "progress").numberValue > 0)
        var arrived = 0
        for _ in 0..<300 where runtime.needsAnotherFrame {
            runtime.tick(dt: frame)
            if out(runtime, made.go, "arrived").pulseValue { arrived += 1 }
        }
        #expect(arrived == 1)
        #expect(!runtime.needsAnotherFrame)
        #expect(runtime.resolved.children.map(\.id) == [made.detail.id])
        #expect(runtime.resolved.children[0].frame == CGRect(x: 0, y: 0, width: 400, height: 800))
        #expect(out(runtime, made.go, "showing").boolValue)
        #expect(out(runtime, made.back, "canGoBack").boolValue)

        tap(runtime, 60, 720)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        // Going back, the leaving screen stays on top of the one it uncovers.
        #expect(runtime.resolved.children.map(\.id) == [made.home.id, made.detail.id])
        rest(runtime)
        #expect(runtime.resolved.children.map(\.id) == [made.home.id])
        #expect(!out(runtime, made.back, "canGoBack").boolValue)
        #expect(out(runtime, made.go, "progress").numberValue == 0)
    }

    @Test func aNavigatePatchWithEdgeSwipeOffKeepsAPushedScreen() {
        let made = flow(edgeSwipe: false)
        let runtime = made.runtime
        tap(runtime, 150, 120)
        rest(runtime)
        #expect(runtime.navigation.current == made.detail.id)
        #expect(!runtime.navigation.canSwipeBack)
        runtime.send(.touchBegan(id: 0, Point2(x: 6, y: 400)))
        runtime.tick(dt: frame)
        for x in stride(from: 40.0, through: 280, by: 40) {
            runtime.send(.touchChanged(id: 0, Point2(x: x, y: 400)))
            runtime.tick(dt: frame)
        }
        runtime.send(.touchEnded(id: 0, Point2(x: 280, y: 400)))
        rest(runtime)
        #expect(runtime.navigation.current == made.detail.id)
        #expect(runtime.resolved.children.map(\.id) == [made.detail.id])
    }

    @Test func aLiveEdgeSwipeCableCanLockAndUnlockAPushedScreen() {
        let open = Layer(name: "Open", kind: .view, properties: [
            .position: .point(Point2(x: 100, y: 100)), .size: .size(Size2(width: 200, height: 60)),
        ])
        let toggle = Layer(name: "Toggle", kind: .view, properties: [
            .position: .point(Point2(x: 100, y: 200)), .size: .size(Size2(width: 200, height: 60)),
        ])
        var home = Layer.newPage(name: "Home")
        home.children = [open]
        var detail = Layer.newPage(name: "Detail")
        detail.children = [toggle]
        let tapOpen = PatchNode(kind: PatchKind.tap, layerID: open.id)
        let tapToggle = PatchNode(kind: PatchKind.tap, layerID: toggle.id)
        let lock = PatchNode(kind: "switch", inputs: ["start": .bool(true)])
        let go = PatchNode(kind: PatchKind.navigate, inputs: ["style": .text("Push")], layerID: detail.id)
        var graph = Graph(nodes: [tapOpen, tapToggle, lock, go])
        graph.connect(from: PortRef(node: tapOpen.id, port: "tapped"), to: PortRef(node: go.id, port: "go"))
        graph.connect(from: PortRef(node: tapToggle.id, port: "tapped"), to: PortRef(node: lock.id, port: "flip"))
        graph.connect(from: PortRef(node: lock.id, port: "on"), to: PortRef(node: go.id, port: "edgeSwipe"))
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(size)], children: [home, detail])
        let runtime = Runtime(document: Document(screen: screen, graph: graph))
        runtime.tick(dt: frame)
        tap(runtime, 150, 120)
        rest(runtime)
        #expect(runtime.navigation.current == detail.id)
        #expect(runtime.navigation.canSwipeBack)
        // Flip Edge Swipe off while the pushed screen is showing.
        tap(runtime, 150, 220)
        runtime.tick(dt: frame)
        rest(runtime)
        #expect(!runtime.navigation.canSwipeBack)
        runtime.send(.touchBegan(id: 0, Point2(x: 6, y: 400)))
        runtime.tick(dt: frame)
        runtime.send(.touchChanged(id: 0, Point2(x: 300, y: 400)))
        runtime.tick(dt: frame)
        runtime.send(.touchEnded(id: 0, Point2(x: 300, y: 400)))
        rest(runtime)
        #expect(runtime.navigation.current == detail.id)
        // Flip it back on and the same swipe goes back.
        tap(runtime, 150, 220)
        runtime.tick(dt: frame)
        rest(runtime)
        #expect(runtime.navigation.canSwipeBack)
        runtime.send(.touchBegan(id: 0, Point2(x: 6, y: 400)))
        runtime.tick(dt: frame)
        for x in stride(from: 40.0, through: 280, by: 40) {
            runtime.send(.touchChanged(id: 0, Point2(x: x, y: 400)))
            runtime.tick(dt: frame)
        }
        runtime.send(.touchEnded(id: 0, Point2(x: 280, y: 400)))
        rest(runtime)
        #expect(runtime.navigation.current == home.id)
    }

    @Test func nativeNavigateKeepsItsFrameTimingAndShowing() {
        let made = flow(origamiTiming: false)
        let runtime = made.runtime
        tap(runtime, 150, 120)
        #expect(out(runtime, made.go, "progress").numberValue == 0)
        #expect(!out(runtime, made.go, "showing").boolValue)
        rest(runtime)
        #expect(out(runtime, made.go, "progress").numberValue == 1)
        #expect(out(runtime, made.go, "showing").boolValue)
    }

    @Test func importedNavigateReportsProgressAndPresentedFromTheTriggerFrame() {
        func button(_ name: String, x: Double, y: Double) -> Layer {
            Layer(name: name, kind: .view, properties: [
                .position: .point(Point2(x: x, y: y)), .size: .size(Size2(width: 60, height: 40)),
            ])
        }
        let open = button("Open", x: 100, y: 200)
        let toModal = button("Modal", x: 100, y: 300)
        let pushBack = button("Push Back", x: 8, y: 4)
        let dismiss = button("Dismiss", x: 100, y: 200)
        var home = Layer.newPage(name: "Home")
        home.children = [open]
        var push = Layer.newPage(name: "Push")
        push.children = [toModal, pushBack]
        var modal = Layer.newPage(name: "Modal")
        modal.children = [dismiss]
        let tapOpen = PatchNode(kind: PatchKind.tap, layerID: open.id)
        let tapModal = PatchNode(kind: PatchKind.tap, layerID: toModal.id)
        let tapPushBack = PatchNode(kind: PatchKind.tap, layerID: pushBack.id)
        let tapDismiss = PatchNode(kind: PatchKind.tap, layerID: dismiss.id)
        let goPush = PatchNode(kind: PatchKind.navigate, inputs: [
            "style": .text("Push"), "origamiTiming": .bool(true),
        ], layerID: push.id)
        let goModal = PatchNode(kind: PatchKind.navigate, inputs: [
            "style": .text("Modal"), "origamiTiming": .bool(true),
        ], layerID: modal.id)
        let backPush = PatchNode(kind: PatchKind.navigateBack)
        let backModal = PatchNode(kind: PatchKind.navigateBack)
        var graph = Graph(nodes: [tapOpen, tapModal, tapPushBack, tapDismiss, goPush, goModal, backPush, backModal])
        graph.connect(from: PortRef(node: tapOpen.id, port: "tapped"), to: PortRef(node: goPush.id, port: "go"))
        graph.connect(from: PortRef(node: tapModal.id, port: "tapped"), to: PortRef(node: goModal.id, port: "go"))
        graph.connect(from: PortRef(node: tapPushBack.id, port: "tapped"), to: PortRef(node: backPush.id, port: "go"))
        graph.connect(from: PortRef(node: tapDismiss.id, port: "tapped"), to: PortRef(node: backModal.id, port: "go"))
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(Size2(width: 375, height: 667))],
                           children: [home, push, modal])
        let runtime = Runtime(document: Document(screen: screen, graph: graph))
        runtime.tick(dt: frame)
        func tapPoint(_ x: Double, _ y: Double) {
            runtime.send(.touchBegan(id: 0, Point2(x: x, y: y)))
            runtime.tick(dt: frame)
            runtime.send(.touchEnded(id: 0, Point2(x: x, y: y)))
            runtime.tick(dt: frame)
        }
        func visible(_ page: Layer) -> Bool {
            runtime.resolved.children.contains { $0.id == page.id }
        }

        // The release frame already carries the first Pop step and Presented.
        tapPoint(130, 220)
        let pushFirst = out(runtime, goPush.id, "progress").numberValue
        #expect(pushFirst > 0.031 && pushFirst < 0.032)
        #expect(out(runtime, goPush.id, "showing").boolValue)
        #expect(!out(runtime, goModal.id, "showing").boolValue)

        // Present a modal while the push is still springing: both stay presented,
        // and the push keeps its own progress under the modal.
        for _ in 0..<28 { runtime.tick(dt: frame) }
        let pushBeforeModal = out(runtime, goPush.id, "progress").numberValue
        #expect(pushBeforeModal > 0.99 && pushBeforeModal < 1)
        tapPoint(130, 320)
        let pushCovered = out(runtime, goPush.id, "progress").numberValue
        let modalFirst = out(runtime, goModal.id, "progress").numberValue
        #expect(pushCovered > pushBeforeModal && pushCovered < 1)
        #expect(modalFirst > 0.031 && modalFirst < 0.032)
        #expect(out(runtime, goPush.id, "showing").boolValue)
        #expect(out(runtime, goModal.id, "showing").boolValue)
        #expect(visible(push) && visible(modal))

        for _ in 0..<30 { runtime.tick(dt: frame) }
        #expect(out(runtime, goPush.id, "progress").numberValue == 1)
        #expect(out(runtime, goPush.id, "showing").boolValue)
        #expect(out(runtime, goModal.id, "showing").boolValue)
        for _ in 0..<40 { runtime.tick(dt: frame) }
        #expect(out(runtime, goModal.id, "progress").numberValue == 1)

        // Dismissing the modal stops presenting it at once and springs it away.
        tapPoint(130, 220)
        let modalDismiss = out(runtime, goModal.id, "progress").numberValue
        #expect(modalDismiss > 0.96 && modalDismiss < 0.97)
        #expect(!out(runtime, goModal.id, "showing").boolValue)
        #expect(out(runtime, goPush.id, "progress").numberValue == 1)
        #expect(out(runtime, goPush.id, "showing").boolValue)
        #expect(visible(push) && visible(modal))

        // Dismissing the push while the modal is still leaving advances both springs.
        tapPoint(28, 14)
        let pushDismiss = out(runtime, goPush.id, "progress").numberValue
        let modalAfter = out(runtime, goModal.id, "progress").numberValue
        #expect(pushDismiss > 0.96 && pushDismiss < 0.98)
        #expect(!out(runtime, goPush.id, "showing").boolValue)
        #expect(!out(runtime, goModal.id, "showing").boolValue)
        #expect(modalAfter < modalDismiss && modalAfter > 0.5)
        #expect(visible(push) && visible(modal))

        rest(runtime)
        #expect(out(runtime, goPush.id, "progress").numberValue == 0)
        #expect(out(runtime, goModal.id, "progress").numberValue == 0)
        #expect(!out(runtime, goPush.id, "showing").boolValue)
        #expect(!out(runtime, goModal.id, "showing").boolValue)
        #expect(runtime.navigation.current == home.id)
    }

    // MARK: material.Screen

    /// material.Screen's Modal is a Classic Animation: 0.4 s Exponential Out in, 0.25 s
    /// Exponential In out, rising 100 points and fading, with nothing moved underneath.
    @Test func materialModalEasesOverFourTenthsAndRisesOneHundredPoints() {
        var (navigation, pages) = three()
        navigation.go(to: pages[1], style: .modal, material: true)
        // No edge swipe, and no ios.Screen push shadow.
        #expect(!navigation.canSwipeBack)
        navigation.setEdgeSwipe(true, for: pages[1])
        #expect(!navigation.canSwipeBack)
        #expect(navigation.importedPush(of: pages[1]) == nil)

        // The frame the pulse arrives: Classic Animation starts where it is and has not moved.
        _ = navigation.step(dt: frame)
        #expect(navigation.importedPresence(of: pages[1]) == 0)
        #expect(!navigation.placement(of: pages[1], in: size).visible)
        #expect(navigation.presented(of: pages[1]))

        for step in 1...24 {
            _ = navigation.step(dt: frame)
            let percent = min(Double(step) * frame / 0.4, 1)
            let expected = percent >= 1 ? 1 : OrigamiAnimation.ease(8, 0, 1, percent)
            let progress = navigation.importedPresence(of: pages[1])
            #expect(abs(progress - expected) < 1e-12)
            let placed = navigation.placement(of: pages[1], in: size)
            #expect(placed.visible == (progress != 0))
            #expect(abs(placed.offset.y - (1 - progress) * 100) < 1e-9)
            #expect(abs(placed.opacity - progress) < 1e-9)
            #expect(placed.offset.x == 0)
            // The stationary page is culled once the modal covers it.
            #expect(navigation.placement(of: pages[0], in: size) == Navigation.Placement(visible: step < 24))
        }
        #expect(navigation.move == nil)
        #expect(navigation.importedPresence(of: pages[1]) == 1)
        #expect(navigation.event == .arrived(pages[1]))
        #expect(navigation.placement(of: pages[1], in: size) == Navigation.Placement(visible: true))

        // Dismissing takes a quarter of a second on Exponential In.
        navigation.back()
        _ = navigation.step(dt: frame)
        #expect(navigation.importedPresence(of: pages[1]) == 1)
        #expect(!navigation.presented(of: pages[1]))
        for step in 1...15 {
            _ = navigation.step(dt: frame)
            let percent = min(Double(step) * frame / 0.25, 1)
            let expected = percent >= 1 ? 0 : OrigamiAnimation.ease(7, 1, 0, percent)
            let progress = navigation.importedPresence(of: pages[1])
            #expect(abs(progress - expected) < 1e-12)
            let placed = navigation.placement(of: pages[1], in: size)
            if step == 15 {
                #expect(placed == Navigation.Placement(visible: false))
            } else {
                #expect(placed.visible)
                #expect(abs(placed.offset.y - (1 - progress) * 100) < 1e-9)
                #expect(abs(placed.opacity - progress) < 1e-9)
            }
        }
        #expect(navigation.move == nil)
        #expect(navigation.event == .wentBack(to: pages[0]))
        #expect(navigation.current == pages[0])
        #expect(!navigation.placement(of: pages[1], in: size).visible)
    }

    /// material.Screen's Push is a Pop Animation (Speed 20, Bounciness 1) behind a 0.1 s
    /// Delay: Progress stays where it was for a tenth of a second, then follows the spring.
    @Test func materialPushIsAStiffSpringBehindATenthOfASecondDelay() throws {
        var (navigation, pages) = three()
        navigation.go(to: pages[1], style: .push, material: true)
        #expect(!navigation.canSwipeBack)
        #expect(navigation.importedPush(of: pages[1]) == nil)

        var pop = try OrigamiAnimationTests.Driver("origamiPopAnimation")
        pop.frame([.number(0), .number(1), .number(20)], dt: frame)
        var stepped = [pop.frame([.number(1), .number(1), .number(20)], dt: frame).numberValue]
        // The pulse frame: the spring steps behind the Delay, which still holds 0.
        _ = navigation.step(dt: frame)
        #expect(navigation.importedPresence(of: pages[1]) == 0)
        #expect(!navigation.placement(of: pages[1], in: size).visible)
        #expect(navigation.presented(of: pages[1]))
        // Five more frames: still held, while the spring runs on out of sight.
        for _ in 0..<5 {
            stepped.append(pop.frame([.number(1), .number(1), .number(20)], dt: frame).numberValue)
            _ = navigation.step(dt: frame)
            #expect(navigation.importedPresence(of: pages[1]) == 0)
            #expect(!navigation.placement(of: pages[1], in: size).visible)
        }
        // The sixth frame releases the pulse frame's value, and one more value each frame.
        for index in 0..<16 {
            stepped.append(pop.frame([.number(1), .number(1), .number(20)], dt: frame).numberValue)
            _ = navigation.step(dt: frame)
            let progress = navigation.importedPresence(of: pages[1])
            #expect(abs(progress - stepped[index]) < 1e-12)
            let placed = navigation.placement(of: pages[1], in: size)
            #expect(placed.visible)
            #expect(abs(placed.offset.x - (1 - progress) * size.width) < 1e-9)
            #expect(placed.offset.y == 0 && placed.opacity == 1)
            // No parallax: material.Screen reports Previous Screen Scale instead.
            #expect(navigation.placement(of: pages[0], in: size) == Navigation.Placement(visible: true))
        }
        settled(&navigation)
        #expect(navigation.move == nil)
        #expect(navigation.importedPresence(of: pages[1]) == 1)
        #expect(navigation.event == .arrived(pages[1]))
        #expect(navigation.placement(of: pages[1], in: size) == Navigation.Placement(visible: true))

        // Dismissing holds at 1 for the same tenth of a second, then springs away.
        navigation.back()
        _ = navigation.step(dt: frame)
        #expect(navigation.importedPresence(of: pages[1]) == 1)
        #expect(!navigation.presented(of: pages[1]))
        for _ in 0..<5 {
            _ = navigation.step(dt: frame)
            #expect(navigation.importedPresence(of: pages[1]) == 1)
            #expect(navigation.placement(of: pages[1], in: size) == Navigation.Placement(visible: true))
        }
        _ = navigation.step(dt: frame)
        let leaving = navigation.importedPresence(of: pages[1])
        #expect(leaving < 1 && leaving > 0.9)
        #expect(abs(navigation.placement(of: pages[1], in: size).offset.x - (1 - leaving) * size.width) < 1e-9)
        settled(&navigation)
        #expect(navigation.event == .wentBack(to: pages[0]))
        #expect(navigation.current == pages[0])
        #expect(navigation.importedPresence(of: pages[1]) == 0)
        #expect(!navigation.placement(of: pages[1], in: size).visible)
    }

    /// material.Screen's None switches in place with no motion, and Dismiss switches
    /// straight back to the screen beneath.
    @Test func materialNoneSwitchesInPlaceAndGoesBackAtOnce() {
        var (navigation, pages) = three()
        navigation.go(to: pages[1], style: .replace, material: true)
        #expect(navigation.current == pages[1])
        #expect(navigation.canGoBack)
        #expect(!navigation.canSwipeBack)
        #expect(navigation.move == nil)
        #expect(navigation.event == .arrived(pages[1]))
        #expect(navigation.presented(of: pages[1]))
        #expect(navigation.importedPresence(of: pages[1]) == 1)
        #expect(navigation.placement(of: pages[1], in: size) == Navigation.Placement(visible: true))
        #expect(!navigation.placement(of: pages[0], in: size).visible)
        let reportsArrival = navigation.step(dt: frame)
        #expect(reportsArrival)
        navigation.back()
        #expect(navigation.move == nil)
        #expect(navigation.current == pages[0])
        #expect(navigation.event == .wentBack(to: pages[0]))
        #expect(!navigation.presented(of: pages[1]))
        #expect(navigation.importedPresence(of: pages[1]) == 0)
        #expect(navigation.placement(of: pages[0], in: size) == Navigation.Placement(visible: true))
        #expect(!navigation.placement(of: pages[1], in: size).visible)
    }

    /// A Navigate marked Material Screen runs that timing in a prototype, hides the page
    /// while Progress is 0, draws no iOS push shadow, and refreshes its Showing output in
    /// the frame a later Navigate Back dismisses it.
    @Test func materialNavigateDrivesThePrototypeAndRefreshesOnDismiss() throws {
        let made = flow(style: .push, material: true)
        let runtime = made.runtime
        var pop = try OrigamiAnimationTests.Driver("origamiPopAnimation")
        pop.frame([.number(0), .number(1), .number(20)], dt: frame)
        let first = pop.frame([.number(1), .number(1), .number(20)], dt: frame).numberValue

        tap(runtime, 150, 120)
        // The release frame is the pulse frame: the Delay holds the page out of sight.
        #expect(out(runtime, made.go, "progress").numberValue == 0)
        #expect(out(runtime, made.go, "showing").boolValue)
        #expect(runtime.resolved.children.map(\.id) == [made.home.id])
        for _ in 0..<5 {
            runtime.tick(dt: frame)
            #expect(out(runtime, made.go, "progress").numberValue == 0)
            #expect(runtime.resolved.children.map(\.id) == [made.home.id])
        }
        runtime.tick(dt: frame)
        let progress = out(runtime, made.go, "progress").numberValue
        #expect(abs(progress - first) < 1e-12)
        #expect(runtime.resolved.children.map(\.id) == [made.home.id, made.detail.id])
        let detail = try #require(runtime.resolved.children.first { $0.id == made.detail.id })
        #expect(abs(detail.frame.minX - (1 - progress) * size.width) < 1e-9)
        #expect(detail.importedPush == nil)
        let home = try #require(runtime.resolved.children.first { $0.id == made.home.id })
        #expect(home.frame.minX == 0 && home.importedPush == nil)
        rest(runtime)
        #expect(out(runtime, made.go, "progress").numberValue == 1)
        #expect(runtime.resolved.children.map(\.id) == [made.detail.id])

        tap(runtime, 60, 720)
        // Dismissing flips Showing on the pulse frame while the Delay holds Progress at 1.
        #expect(!out(runtime, made.go, "showing").boolValue)
        #expect(out(runtime, made.go, "progress").numberValue == 1)
        for _ in 0..<5 {
            runtime.tick(dt: frame)
            #expect(out(runtime, made.go, "progress").numberValue == 1)
            #expect(runtime.resolved.children.map(\.id) == [made.home.id, made.detail.id])
        }
        runtime.tick(dt: frame)
        let leaving = out(runtime, made.go, "progress").numberValue
        #expect(leaving < 1 && leaving > 0.9)
        rest(runtime)
        #expect(out(runtime, made.go, "progress").numberValue == 0)
        #expect(runtime.resolved.children.map(\.id) == [made.home.id])
        #expect(runtime.navigation.current == made.home.id)
    }

    @Test func importedPushUsesThirtyPointEdgeWhileNativeKeepsTwenty() {
        func swipeFrom25(_ made: Flow) -> (dragging: Bool, current: LayerID?) {
            let runtime = made.runtime
            tap(runtime, 150, 120)
            rest(runtime)
            #expect(runtime.navigation.current == made.detail.id)
            runtime.send(.touchBegan(id: 0, Point2(x: 25, y: 400)))
            runtime.tick(dt: frame)
            runtime.send(.touchChanged(id: 0, Point2(x: 80, y: 400)))
            runtime.tick(dt: frame)
            let dragging = runtime.navigation.move?.dragging == true || runtime.navigation.isDraggingBack(made.detail.id)
            for x in stride(from: 120.0, through: 320, by: 40) {
                runtime.send(.touchChanged(id: 0, Point2(x: x, y: 400)))
                runtime.tick(dt: frame)
            }
            runtime.send(.touchEnded(id: 0, Point2(x: 320, y: 400)))
            rest(runtime)
            return (dragging, runtime.navigation.current)
        }

        // Tango's own push keeps its 20-point edge: x = 25 is outside it.
        let native = flow(origamiTiming: false)
        let nativeSwipe = swipeFrom25(native)
        #expect(!nativeSwipe.dragging)
        #expect(nativeSwipe.current == native.detail.id)

        // Imported ios.Screen push uses Origami's 30-point edge: x = 25 is inside it.
        let imported = flow(origamiTiming: true)
        let importedSwipe = swipeFrom25(imported)
        #expect(importedSwipe.dragging)
        #expect(importedSwipe.current == imported.home.id)
    }

    @Test func anInactiveNavigatePatchForTheSameScreenDoesNotOverrideEdgeSwipe() {
        let made = flow(edgeSwipe: false, inactiveNavigate: true)
        let runtime = made.runtime
        tap(runtime, 150, 120)
        rest(runtime)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        #expect(runtime.navigation.current == made.detail.id)
        #expect(!runtime.navigation.canSwipeBack)
        runtime.send(.touchBegan(id: 0, Point2(x: 6, y: 400)))
        runtime.tick(dt: frame)
        runtime.send(.touchChanged(id: 0, Point2(x: 300, y: 400)))
        runtime.tick(dt: frame)
        runtime.send(.touchEnded(id: 0, Point2(x: 300, y: 400)))
        rest(runtime)
        #expect(runtime.navigation.current == made.detail.id)
    }

    @Test func aFingerAtTheLeftEdgeSwipesAPushedScreenBack() {
        let made = flow()
        let runtime = made.runtime
        tap(runtime, 150, 120)
        rest(runtime)
        #expect(runtime.navigation.current == made.detail.id)
        // Down at the edge, across most of the screen, and up.
        runtime.send(.touchBegan(id: 0, Point2(x: 6, y: 400)))
        runtime.tick(dt: frame)
        for x in stride(from: 40.0, through: 280, by: 40) {
            runtime.send(.touchChanged(id: 0, Point2(x: x, y: 400)))
            runtime.tick(dt: frame)
        }
        // Both screens are there, the pushed one where the finger is.
        #expect(runtime.resolved.children.map(\.id) == [made.home.id, made.detail.id])
        #expect(abs(runtime.resolved.children[1].frame.minX - 274) < 1)
        runtime.send(.touchEnded(id: 0, Point2(x: 280, y: 400)))
        rest(runtime)
        #expect(runtime.navigation.current == made.home.id)
        #expect(runtime.resolved.children.map(\.id) == [made.home.id])

        // Away from the edge a drag is the screen's own.
        tap(runtime, 150, 120)
        rest(runtime)
        runtime.send(.touchBegan(id: 0, Point2(x: 120, y: 400)))
        runtime.tick(dt: frame)
        runtime.send(.touchChanged(id: 0, Point2(x: 380, y: 400)))
        runtime.tick(dt: frame)
        runtime.send(.touchEnded(id: 0, Point2(x: 380, y: 400)))
        rest(runtime)
        #expect(runtime.navigation.current == made.detail.id)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func aButtonOnAScreenThatIsNotShowingCannotBeTapped() {
        let made = flow()
        // Where Close is on the second screen: nothing is there on the first.
        tap(made.runtime, 60, 720)
        rest(made.runtime)
        #expect(made.runtime.navigation.current == made.home.id)
    }

    @Test func restartGoesBackToTheFirstScreen() {
        let made = flow(style: .replace)
        tap(made.runtime, 150, 120)
        rest(made.runtime)
        #expect(made.runtime.resolved.children.map(\.id) == [made.detail.id])
        made.runtime.restart()
        made.runtime.tick(dt: frame)
        #expect(made.runtime.resolved.children.map(\.id) == [made.home.id])
    }

    @Test func aCableOnAScreenStillWins() {
        // A Value patch holds the second screen's opacity at a half, through a fade.
        let value = PatchNode(kind: "value", inputs: ["value": .number(0.5)], valueType: .number)
        var made = flow(style: .fade)
        let document = made.runtime.document
        var graph = document.graph
        graph.add(value)
        let view = graph.viewNode(layer: made.detail.id)!
        graph.connect(from: PortRef(node: value.id, port: "value"), to: PortRef(node: view.id, port: "opacity"))
        made.runtime = Runtime(document: Document(screen: document.screen, graph: graph))
        made.runtime.tick(dt: frame)
        tap(made.runtime, 150, 120)
        for _ in 0..<3 { made.runtime.tick(dt: frame) }
        #expect(made.runtime.resolved.children.last?.opacity == 0.5)
        rest(made.runtime)
        #expect(made.runtime.resolved.children.last?.opacity == 0.5)
    }

    @Test func aDocumentWithoutScreensIsLeftAlone() {
        let card = Layer(name: "Card", kind: .view, properties: [.position: .point(Point2(x: 40, y: 50))])
        let runtime = Runtime(document: Document(screen: Layer(name: "Screen", kind: .screen, children: [card])))
        runtime.tick(dt: frame)
        #expect(!runtime.navigation.hasPages)
        #expect(runtime.resolved.children[0].frame.origin == CGPoint(x: 40, y: 50))
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func theGalleryExamplePushesMorphsPresentsAndGoesBack() throws {
        let made = SampleDocuments.screenFlow()
        let runtime = Runtime(document: made.document)
        runtime.tick(dt: frame)
        func tapOn(_ layer: LayerID) {
            let box = runtime.resolved.find(layer)!.frame
            tap(runtime, box.midX, box.midY)
            rest(runtime)
        }
        func tapBarBack(_ bar: LayerID) throws {
            let nav = try #require(runtime.resolved.find(bar))
            let back = try #require(nav.children.first { $0.name == "Back" })
            tap(runtime, nav.frame.minX + back.frame.midX, nav.frame.minY + back.frame.midY)
            rest(runtime)
        }
        func tapBarAction(_ bar: LayerID) throws {
            let nav = try #require(runtime.resolved.find(bar))
            let action = try #require(nav.children.first { $0.name == "Action" })
            tap(runtime, nav.frame.minX + action.frame.midX, nav.frame.minY + action.frame.midY)
            rest(runtime)
        }

        // Push and Back via Navigation Bar.
        #expect(runtime.navigation.current == made.inbox)
        tapOn(made.row)
        #expect(runtime.navigation.current == made.message)
        try tapBarBack(made.messageBar)
        #expect(runtime.navigation.current == made.inbox)

        // Morph from Card to Story and back.
        let card = try #require(runtime.resolved.find(made.card)).frame
        tap(runtime, card.midX, card.midY)
        runtime.tick(dt: frame)
        let starting = try #require(runtime.resolved.find(made.bigCard)).frame
        #expect(abs(starting.width - card.width) < 60)
        rest(runtime)
        #expect(runtime.navigation.current == made.story)
        #expect(runtime.navigation.stack.last?.style == .morph)
        try tapBarBack(made.storyBar)
        #expect(runtime.navigation.current == made.inbox)
        #expect(runtime.resolved.find(made.card)?.frame == card)

        // Modal and Cancel via Navigation Bar Action.
        tapOn(made.write)
        #expect(runtime.navigation.current == made.compose)
        #expect(runtime.navigation.stack.last?.style == .modal)
        try tapBarAction(made.composeBar)
        #expect(runtime.navigation.current == made.inbox)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func morphMovesAViewNamedTheSameAndCrossfadesTheRest() throws {
        let card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Point2(x: 20, y: 100)), .size: .size(Size2(width: 100, height: 60)),
            .fill: .color(ColorValue(red: 1, green: 0, blue: 0)), .cornerRadius: .number(10),
        ])
        let caption = Layer(name: "Caption", kind: .view, properties: [
            .position: .point(Point2(x: 20, y: 400)), .size: .size(Size2(width: 100, height: 20)), .fill: .color(.black),
        ])
        var list = Layer.newPage(name: "List")
        list.children = [card, caption]
        let big = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 0)), .size: .size(Size2(width: 400, height: 300)),
            .fill: .color(ColorValue(red: 0, green: 0, blue: 1)), .cornerRadius: .number(30),
        ])
        let close = Layer(name: "Close", kind: .view, properties: [
            .position: .point(Point2(x: 20, y: 700)), .size: .size(Size2(width: 60, height: 40)), .fill: .color(.black),
        ])
        var detail = Layer.newPage(name: "Detail")
        detail.children = [big, close]
        let onCard = PatchNode(kind: PatchKind.tap, layerID: card.id)
        let go = PatchNode(kind: PatchKind.navigate, inputs: ["style": .text("Morph")], layerID: detail.id)
        var graph = Graph(nodes: [onCard, go])
        graph.connect(from: PortRef(node: onCard.id, port: "tapped"), to: PortRef(node: go.id, port: "go"))
        let screen = Layer(name: "Device", kind: .screen, properties: [.size: .size(size)], children: [list, detail])
        let runtime = Runtime(document: Document(screen: screen, graph: graph))
        runtime.tick(dt: frame)
        tap(runtime, 50, 120)
        // Part way: the card is between its two frames, on the screen arriving, and drawn
        // once; what the screens do not share is part faded.
        var shown = 0.0
        for _ in 0..<60 where shown < 0.35 {
            runtime.tick(dt: frame)
            shown = runtime.navigation.move?.shown ?? 1
        }
        let moving = try #require(runtime.resolved.find(big.id))
        #expect(moving.frame.width > 100 && moving.frame.width < 400)
        #expect(moving.frame.minX > 0 && moving.frame.minX < 20)
        #expect(moving.value(.cornerRadius).numberValue > 10 && moving.value(.cornerRadius).numberValue < 30)
        #expect(runtime.resolved.find(card.id)?.opacity == 0)
        let fadingIn = try #require(runtime.resolved.find(close.id)?.opacity)
        let fadingOut = try #require(runtime.resolved.find(caption.id)?.opacity)
        #expect(fadingIn > 0 && fadingIn < 1 && fadingOut > 0 && fadingOut < 1)
        #expect(abs(fadingIn + fadingOut - 1) < 0.0001)
        // Both screens stay where they rest; the arriving one on top.
        #expect(runtime.resolved.children.map(\.id) == [list.id, detail.id])
        #expect(runtime.resolved.children.allSatisfy { $0.frame.origin == .zero })
        // At the end only the detail is there, as designed.
        rest(runtime)
        #expect(runtime.resolved.children.map(\.id) == [detail.id])
        #expect(runtime.resolved.find(big.id)?.frame == CGRect(x: 0, y: 0, width: 400, height: 300))
        #expect(runtime.resolved.find(big.id)?.value(.fill) == .color(ColorValue(red: 0, green: 0, blue: 1)))
    }

    // MARK: The model

    @Test func onlyAViewDirectlyInTheRootCanBeAScreen() throws {
        var inner = Layer.newPage(name: "Inner")
        inner.children = []
        var page = Layer.newPage(name: "Page")
        page.children = [inner]
        var text = Layer(name: "Label", kind: .text)
        text.page = true
        let document = Document(screen: Layer(name: "Screen", kind: .screen, children: [page, text]))
        #expect(document.screen.pages.map(\.name) == ["Page"])
        #expect(document.screen.children[0].children[0].page == nil)
        #expect(document.screen.children[1].page == nil)
        // It is saved, and a document without screens saves nothing new.
        let data = try JSONEncoder().encode(document)
        #expect(try JSONDecoder().decode(Document.self, from: data) == document)
        let plain = try JSONEncoder().encode(Document(screen: Layer(name: "Screen", kind: .screen, children: [text])))
        #expect(!String(decoding: plain, as: UTF8.self).contains("\"page\""))
    }
}
