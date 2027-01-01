import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Screens that are already presented when a prototype opens, as Origami's Screens whose
/// Start State is on: stacked over the first at rest, and taken away by Navigate Back.
@Suite struct NavigationStartPresentedTests {
    let frame = 1.0 / 60.0
    let size = Size2(width: 400, height: 800)

    func screens(_ presented: [Bool]) -> [Layer] {
        presented.enumerated().map { index, starts in
            var page = Layer.newPage(name: "Screen \(index)")
            if starts { page.startsPresented = true }
            return page
        }
    }

    func navigate(_ page: Layer, _ inputs: [String: Value]) -> PatchNode {
        PatchNode(kind: PatchKind.navigate, inputs: inputs, layerID: page.id)
    }

    @Test func startPresentedScreensStackAtRestOverTheFirst() {
        let pages = screens([true, true, true])
        var navigation = Navigation()
        navigation.settle(pages: pages.map(\.id))
        let push = navigate(pages[1], ["style": .text("Push"), "origamiTiming": .bool(true), "edgeSwipe": .bool(false)])
        let modal = navigate(pages[2], ["style": .text("Modal"), "origamiTiming": .bool(true)])
        navigation.start(at: nil, screens: pages, navigates: [push, modal])

        #expect(navigation.stack.map(\.page) == pages.map(\.id))
        #expect(navigation.stack.map(\.style) == [.replace, .push, .modal])
        #expect(navigation.stack[1].source == push.id && !navigation.stack[1].edgeSwipe)
        #expect(navigation.current == pages[2].id && navigation.canGoBack)
        // Nothing moves and nothing arrives: they were there from the start.
        #expect(navigation.move == nil && navigation.event == nil)
        #expect(pages.allSatisfy { navigation.importedPresence(of: $0.id) == 1 && navigation.presented(of: $0.id) })
        #expect(navigation.placement(of: pages[2].id, in: size) == Navigation.Placement(visible: true))
        #expect(navigation.placement(of: pages[0].id, in: size).visible)
        #expect(navigation.placement(of: pages[1].id, in: size).visible)
        #expect(navigation.coversEverything(pages[2].id))
        let animating = navigation.step(dt: frame)
        #expect(!animating)

        // The modal on top drops away with its own spring, uncovering the pushed one.
        navigation.back()
        #expect(navigation.current == pages[1].id)
        _ = navigation.step(dt: frame)
        let leaving = navigation.placement(of: pages[2].id, in: size)
        #expect(leaving.visible && leaving.offset.y > 0 && leaving.offset.y < size.height)
        #expect(navigation.placement(of: pages[1].id, in: size).visible)
        var frames = 0
        while navigation.step(dt: frame), frames < 600 { frames += 1 }
        #expect(navigation.importedPresence(of: pages[2].id) == 0 && !navigation.presented(of: pages[2].id))
        #expect(!navigation.placement(of: pages[2].id, in: size).visible)

        navigation.back()
        frames = 0
        while navigation.step(dt: frame), frames < 600 { frames += 1 }
        #expect(navigation.stack.map(\.page) == [pages[0].id])
        #expect(navigation.placement(of: pages[0].id, in: size) == Navigation.Placement(visible: true))
    }

    @Test func aScreenChosenToPreviewFromStartsAloneAndTheFirstKeepsItsStack() {
        let pages = screens([false, true, true])
        var navigation = Navigation()
        navigation.settle(pages: pages.map(\.id))
        navigation.start(at: pages[1].id, screens: pages, navigates: [])
        #expect(navigation.stack.map(\.page) == [pages[1].id])

        navigation.start(at: pages[0].id, screens: pages, navigates: [])
        #expect(navigation.stack.map(\.page) == pages.map(\.id))
        // With no Navigate patch, a screen comes and goes as a native push.
        #expect(navigation.stack[1].style == .push && navigation.stack[1].source == nil)

        // A screen that is not there is ignored, as `start(at:)` ignores it.
        navigation.start(at: LayerID(), screens: pages, navigates: [])
        #expect(navigation.stack.map(\.page) == pages.map(\.id))
    }

    @Test func screensWithoutATransitionLeaveAtOnce() {
        let pages = screens([false, true, true])
        var navigation = Navigation()
        navigation.settle(pages: pages.map(\.id))
        let desktop = navigate(pages[1], ["style": .text("Instant"), "origamiTiming": .bool(true)])
        let material = navigate(pages[2], ["style": .text("Instant"), "origamiTiming": .bool(true), "material": .bool(true)])
        navigation.start(at: nil, screens: pages, navigates: [desktop, material])
        #expect(navigation.stack.map(\.page) == pages.map(\.id))

        navigation.back()
        #expect(navigation.move == nil && navigation.event == .wentBack(to: pages[1].id))
        #expect(navigation.placement(of: pages[1].id, in: size) == Navigation.Placement(visible: true))
        navigation.back()
        #expect(navigation.move == nil && navigation.event == .wentBack(to: pages[0].id))
        #expect(navigation.stack.map(\.page) == [pages[0].id])
    }

    // MARK: In a running prototype

    struct Opened {
        var document: Document
        var home: Layer
        var detail: Layer
        var go: NodeID
        var back: NodeID
    }

    func opened() -> Opened {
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
        detail.startsPresented = true
        let tapOpen = PatchNode(kind: PatchKind.tap, layerID: open.id)
        let tapClose = PatchNode(kind: PatchKind.tap, layerID: close.id)
        let go = navigate(detail, ["style": .text("Push"), "origamiTiming": .bool(true)])
        let back = PatchNode(kind: PatchKind.navigateBack)
        var graph = Graph(nodes: [tapOpen, tapClose, go, back])
        graph.connect(from: PortRef(node: tapOpen.id, port: "tapped"), to: PortRef(node: go.id, port: "go"))
        graph.connect(from: PortRef(node: tapClose.id, port: "tapped"), to: PortRef(node: back.id, port: "go"))
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(size)], children: [home, detail])
        return Opened(document: Document(screen: screen, graph: graph), home: home, detail: detail, go: go.id, back: back.id)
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

    @Test func importedScreensPassTouchesThroughOnlyWhereNothingListens() {
        var pages = screens([false, true])
        let button = Layer(name: "Button", kind: .view, properties: [
            .position: .point(Point2(x: 100, y: 100)), .size: .size(Size2(width: 100, height: 60)),
        ])
        pages[1].origamiTransform = true
        pages[1].children = [button]
        let underlying = PatchNode(kind: PatchKind.interaction, layerID: pages[0].id)
        let top = PatchNode(kind: PatchKind.tap, layerID: button.id)
        let show = navigate(pages[1], ["style": .text("Push"), "origamiTiming": .bool(true)])
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(size)], children: pages)
        let runtime = Runtime(document: Document(screen: screen, graph: Graph(nodes: [underlying, top, show])))
        runtime.tick(dt: frame)

        tap(runtime, 150, 300)
        #expect(out(runtime, underlying.id, "tap").pulseValue)
        tap(runtime, 150, 120)
        #expect(out(runtime, top.id, "tapped").pulseValue)
        #expect(!out(runtime, underlying.id, "tap").pulseValue)
    }

    @Test func emptyNativeSheetBlocksTheBarBeneathIt() {
        let pages = screens([false, true])
        let bar = Layer(name: "Bar", kind: .view, properties: [.size: .size(Size2(width: 400, height: 60))])
        let press = PatchNode(kind: PatchKind.interaction, layerID: bar.id)
        let show = navigate(pages[1], ["style": .text("Modal")])
        let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(size)], children: pages + [bar])
        let runtime = Runtime(document: Document(screen: screen, graph: Graph(nodes: [press, show])))
        runtime.tick(dt: frame)
        tap(runtime, 150, 30)
        #expect(out(runtime, press.id, "tap") == .pulse(false))
    }

    @Test func aReopenedPrototypeOpensOnThePresentedScreenAndGoesBack() throws {
        let made = opened()
        let reopened = try Document.decode(from: made.document.encoded())
        #expect(reopened.screen.pages.map(\.startsPresented) == [nil, true])
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: frame)
        #expect(runtime.navigation.stack.map(\.page) == [made.home.id, made.detail.id])
        #expect(runtime.navigation.move == nil)
        #expect(runtime.resolved.children.map(\.id) == [made.home.id, made.detail.id])
        #expect(runtime.resolved.children.last?.frame == CGRect(x: 0, y: 0, width: 400, height: 800))
        #expect(out(runtime, made.go, "progress") == .number(1))
        #expect(out(runtime, made.go, "showing") == .bool(true))
        #expect(!out(runtime, made.go, "arrived").pulseValue)
        #expect(out(runtime, made.go, "xOffset") == .number(-Navigation.parallax * 400))
        #expect(out(runtime, made.back, "canGoBack") == .bool(true))

        tap(runtime, 60, 720)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        // The screen that started presented slides away over the one it uncovers.
        #expect(runtime.resolved.children.map(\.id) == [made.home.id, made.detail.id])
        #expect(runtime.resolved.children[1].frame.minX > 0)
        rest(runtime)
        #expect(runtime.resolved.children.map(\.id) == [made.home.id])
        #expect(out(runtime, made.go, "progress") == .number(0))
        #expect(out(runtime, made.go, "showing") == .bool(false))
        #expect(out(runtime, made.back, "canGoBack") == .bool(false))

        tap(runtime, 150, 120)
        rest(runtime)
        #expect(runtime.resolved.children.map(\.id) == [made.home.id, made.detail.id])
        #expect(out(runtime, made.go, "progress") == .number(1))

        // Starting over puts it back as it opened, with nothing moving.
        runtime.restart()
        runtime.tick(dt: frame)
        #expect(runtime.navigation.stack.map(\.page) == [made.home.id, made.detail.id])
        #expect(runtime.navigation.move == nil)
    }

    @Test func onlyScreensInTheRootKeepStartsPresented() throws {
        var nested = Layer(name: "Nested", kind: .view)
        nested.startsPresented = true
        var page = Layer.newPage(name: "Page")
        page.startsPresented = true
        page.children = [nested]
        var screen = Layer(name: "Screen", kind: .screen, children: [Layer.newPage(name: "First"), page])
        screen.settlePages(inRoot: true)
        #expect(screen.children[1].startsPresented == true)
        #expect(screen.children[1].children[0].startsPresented == nil)
        let decoded = try Document.decode(from: Document(screen: screen).encoded())
        #expect(decoded.screen.children.map(\.startsPresented) == [nil, true])
    }
}
